package catalogsync

import (
	"context"
	"fmt"
	"strings"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// AiringFilter says which side of the guide a listing is asked for: every item,
// the ones that air in the materialised window, or the ones that never do
// (issue #142).
type AiringFilter string

const (
	AiringAny   AiringFilter = "any"
	AiringAirs  AiringFilter = "airs"
	AiringNever AiringFilter = "never"
)

// ListingSort is the order GET /catalog-items returns its page in.
type ListingSort string

const (
	SortTitle    ListingSort = "title"
	SortDuration ListingSort = "duration"
	SortAdded    ListingSort = "added"
	SortAirings  ListingSort = "airings"
)

// AiredCTE aggregates the materialised window by item: how many entries each
// catalog_item has and when the next one starts. It takes (now, tenant_id) and
// yields (catalog_item_id, airings, next_airing_at).
//
// The window is aggregated once here instead of asking per item: a NOT EXISTS
// per item is the difference between a second and an hour on a production-size
// catalogue (issue #142), and migration 0035 adds the index this pass reads in
// item order.
const AiredCTE = `WITH aired AS (
	SELECT catalog_item_id,
	       COUNT(*) AS airings,
	       MIN(CASE WHEN start_at >= ? THEN start_at END) AS next_airing_at
	FROM epg_entry
	WHERE tenant_id = ?
	GROUP BY catalog_item_id
)`

// Airings is the guide summary of one item or series, as the listings return it.
// It is separate from the catalog_item columns because it does not come from the
// catalogue: it comes from the materialised window, which moves with every run.
type Airings struct {
	// Airings is how many entries of the item the materialised window holds.
	Airings int `json:"airings"`
	// NextAiringAt is the start of the next one, nil when nothing is scheduled
	// from now on.
	NextAiringAt *int64 `json:"next_airing_at"`
}

// ItemWithAirings is one row of the catalogue listing: the item itself plus how
// the materialised guide treats it. The summary is not a catalog_item column, so
// it stays out of domain.CatalogItem.
type ItemWithAirings struct {
	domain.CatalogItem
	Airings      int    `json:"airings"`
	NextAiringAt *int64 `json:"next_airing_at"`
	// TotalMatches is the COUNT(*) OVER () of the page query: how many items the
	// filters match in total. It travels in a header, not in the body, because it
	// is the same number on every row.
	TotalMatches int64 `json:"-"`
}

// LoadListingRelations fills the relations of every row in place (see
// LoadRelations), keeping the airing summary of each row.
func LoadListingRelations(ctx context.Context, db storage.DB, tenantID string, rows []ItemWithAirings, detail bool) error {
	if len(rows) == 0 {
		return nil
	}
	items := make([]domain.CatalogItem, len(rows))
	for i := range rows {
		items[i] = rows[i].CatalogItem
	}
	if err := LoadRelations(ctx, db, tenantID, items, detail); err != nil {
		return err
	}
	for i := range rows {
		rows[i].CatalogItem = items[i]
	}
	return nil
}

// ListingFilter is what GET /catalog-items (and the MCP search_catalog tool)
// narrows the catalogue by. The zero value lists everything by title, which is
// what the endpoint did before the coverage columns existed.
type ListingFilter struct {
	TenantID string

	// Query matches item titles and series titles, accent- and case-insensitive.
	Query string
	// MediaSourceID, Kind, Genre and SeriesExternalID are exact matches; Genre
	// matches one whole entry of the comma-separated genres column.
	MediaSourceID    string
	Kind             string
	Genre            string
	SeriesExternalID string
	// SeriesTitleOnly makes Query match the series title alone instead of item and
	// series titles. The series rollup sets it: listing a series because one of
	// its episodes has "pilot" in the title is not what someone searching a
	// series name asked for.
	SeriesTitleOnly bool
	// Airing selects by presence in the guide; empty means AiringAny.
	Airing AiringFilter
	// Sort is the page order; empty means SortTitle.
	Sort ListingSort

	Limit  int
	Offset int
	// Now is the instant next_airing_at counts from: an item whose last airing is
	// behind us airs, but has no next airing.
	Now int64
}

// Valid reports whether f names a filter the endpoints accept.
func (f ListingFilter) Valid() error {
	switch f.Airing {
	case "", AiringAny, AiringAirs, AiringNever:
	default:
		return fmt.Errorf("airing must be any, airs or never")
	}
	switch f.Sort {
	case "", SortTitle, SortDuration, SortAdded, SortAirings:
	default:
		return fmt.Errorf("sort must be title, duration, added or airings")
	}
	if f.TenantID == "" {
		return fmt.Errorf("tenant id is required")
	}
	return nil
}

// SQL returns the page query and its arguments: one row per item with the
// catalog_item columns and its airing summary. The count of matching items comes
// along as total_matches, a window function so that it is the count of the whole
// filtered set and not of the page.
func (f ListingFilter) SQL() (string, []any) {
	query := AiredCTE + "\nSELECT " + PrefixColumns(ListColumns, "c") +
		", COALESCE(a.airings, 0) AS airings, a.next_airing_at, COUNT(*) OVER () AS total_matches" +
		"\nFROM catalog_item c LEFT JOIN aired a ON a.catalog_item_id = c.id" +
		"\nWHERE c.tenant_id = ?"
	args := []any{f.Now, f.TenantID, f.TenantID}
	query, args = f.Where(query, args)
	query += " ORDER BY " + f.OrderBy() + " LIMIT ? OFFSET ?"
	return query, append(args, f.Limit, f.Offset)
}

// Where appends the filters both listings share, against catalog_item aliased as
// "c" and the aired CTE aliased as "a". The series rollup goes through the same
// function so that a filter cannot mean one thing for items and another for
// series.
func (f ListingFilter) Where(query string, args []any) (string, []any) {
	if f.Query != "" {
		// Same clause as SearchClause, on the aliased column. search_text is
		// "folded title \n folded series title", so matching after the newline is
		// matching the series title alone.
		pattern := "%" + FoldText(f.Query) + "%"
		if f.SeriesTitleOnly {
			pattern = "%\n%" + FoldText(f.Query) + "%"
		}
		query += " AND c.search_text LIKE ?"
		args = append(args, pattern)
	}
	if f.MediaSourceID != "" {
		query += " AND c.media_source_id = ?"
		args = append(args, f.MediaSourceID)
	}
	if f.Kind != "" {
		query += " AND c.kind = ?"
		args = append(args, f.Kind)
	}
	if f.SeriesExternalID != "" {
		query += " AND c.series_external_id = ?"
		args = append(args, f.SeriesExternalID)
	}
	if f.Genre != "" {
		clause, arg := genreClause(f.Genre)
		query += clause
		args = append(args, arg)
	}
	switch f.Airing {
	case AiringAirs:
		query += " AND a.catalog_item_id IS NOT NULL"
	case AiringNever:
		query += " AND a.catalog_item_id IS NULL"
	}
	return query, args
}

// OrderBy is the page order, with the title as the tie-break every sort keeps so
// that pagination is stable.
func (f ListingFilter) OrderBy() string {
	switch f.Sort {
	case SortDuration:
		return "c.duration_ms DESC, c.title"
	case SortAdded:
		return "c.date_added DESC, c.title"
	case SortAirings:
		return "airings DESC, c.title"
	default:
		return "c.title"
	}
}

// genreClause matches one whole genre out of the comma-separated genres column
// ("Animation, Comedy"). The separators are rebuilt around the column so that
// "Comedy" does not match "Romantic Comedy" and "Animation" does not match
// "Anime". Spaces are dropped on both sides because the source writes them
// inconsistently.
func genreClause(genre string) (string, any) {
	return " AND (',' || REPLACE(c.genres, ' ', '') || ',') LIKE ?",
		"%," + strings.ReplaceAll(genre, " ", "") + ",%"
}

// PrefixColumns qualifies a comma-and-space separated column list with a table
// alias, so catalog_item's columns stay unambiguous next to the aired CTE.
func PrefixColumns(columns, alias string) string {
	parts := strings.Split(columns, ", ")
	for i, p := range parts {
		parts[i] = alias + "." + p
	}
	return strings.Join(parts, ", ")
}
