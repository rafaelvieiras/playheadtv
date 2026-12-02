package library

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"strings"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// ErrNoCard is what Cover and Items report for a card that does not exist.
var ErrNoCard = errors.New("library: no such card")

// KindAny is the kind filter that lists everything the library holds, including
// the clips a source keeps for filler.
const KindAny = "all"

// KindBrowse is the default kind filter: series and movies, which is what the
// library screen shows until the operator asks for everything else. Clips and
// interstitial material are useful when building filler pools and noise when
// browsing.
const KindBrowse = "browse"

// Filter is what GET /library narrows the cards by.
type Filter struct {
	TenantID      string
	Query         string
	Kind          string
	MediaSourceID string
	Genre         string
	Airing        catalogsync.AiringFilter
	Sort          catalogsync.ListingSort

	Limit  int
	Offset int
	// Now is the instant next_airing_at counts from: a card whose last airing is
	// behind us airs, but has no next airing.
	Now int64
}

// Valid reports whether f names a filter the endpoint accepts.
func (f Filter) Valid() error {
	switch f.Kind {
	case "", KindBrowse, KindAny, KindSeries, KindMovie, KindOther:
	default:
		return fmt.Errorf("kind must be one of %s, %s, %s, %s, %s", KindBrowse, KindAny, KindSeries, KindMovie, KindOther)
	}
	switch f.Airing {
	case "", catalogsync.AiringAny, catalogsync.AiringAirs, catalogsync.AiringNever:
	default:
		return fmt.Errorf("airing must be one of %s, %s, %s", catalogsync.AiringAny, catalogsync.AiringAirs, catalogsync.AiringNever)
	}
	switch f.Sort {
	case "", catalogsync.SortTitle, catalogsync.SortDuration, catalogsync.SortAdded, catalogsync.SortAirings:
	default:
		return fmt.Errorf("sort must be one of %s, %s, %s, %s",
			catalogsync.SortTitle, catalogsync.SortDuration, catalogsync.SortAdded, catalogsync.SortAirings)
	}
	return nil
}

// where builds the WHERE clause and its arguments. It takes no arguments: the
// caller appends now and the tenant id first, in that order, because the
// publication uses the same order and a card row is read the same way.
func (f Filter) where() (string, []any) {
	var (
		conds []string
		args  []any
	)
	switch f.Kind {
	case KindAny:
		// Every card, clips included.
	case KindSeries, KindMovie, KindOther:
		conds = append(conds, "kind = ?")
		args = append(args, f.Kind)
	default:
		// Browse: what a person browses is a series or a film.
		conds = append(conds, "kind IN ('series', 'movie')")
	}
	if q := strings.TrimSpace(f.Query); q != "" {
		conds = append(conds, `title_norm LIKE ? ESCAPE '\'`)
		args = append(args, "%"+likeEscape(catalogsync.FoldText(q))+"%")
	}
	if f.MediaSourceID != "" {
		conds = append(conds, "media_source_id = ?")
		args = append(args, f.MediaSourceID)
	}
	if g := strings.TrimSpace(f.Genre); g != "" {
		// One whole entry of the comma-separated genres, so "Comedy" does not
		// match "Romantic Comedy" and "Drama" does not match "Melodrama".
		conds = append(conds, `(',' || REPLACE(genres, ' ', '') || ',') LIKE ?`)
		args = append(args, "%,"+strings.ReplaceAll(g, " ", "")+",%")
	}
	switch f.Airing {
	case catalogsync.AiringAirs:
		conds = append(conds, "airings > 0")
	case catalogsync.AiringNever:
		conds = append(conds, "airings = 0")
	}
	if len(conds) == 0 {
		return "", args
	}
	return " AND " + strings.Join(conds, " AND "), args
}

// orderBy is the page order. None of them is a sort of the whole table: the
// default is an index scan on the folded title, and the others are one pass over
// the ~1,700 cards with a bounded sort.
func (f Filter) orderBy() string {
	switch f.Sort {
	case catalogsync.SortDuration:
		return " ORDER BY duration_ms DESC, title_norm, group_key"
	case catalogsync.SortAdded:
		return " ORDER BY added_at DESC, title_norm, group_key"
	case catalogsync.SortAirings:
		return " ORDER BY airings DESC, title_norm, group_key"
	default:
		return " ORDER BY title_norm, group_key"
	}
}

// likeEscape turns the LIKE metacharacters of a user's search into literals, so
// that "100%" finds a title with a percent sign instead of everything.
func likeEscape(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, "%", `\%`)
	return strings.ReplaceAll(s, "_", `\_`)
}

// cardRow is one row of library_card as the listing reads it.
type cardRow struct {
	Kind             string
	MediaSourceID    string
	GroupKey         string
	Title            string
	EpisodeCount     int
	DurationMs       int64
	Genres           string
	AddedAt          int64
	Airings          int
	NextAiringAt     *int64
	Channels         int
	CoverTag         *string
	SeriesExternalID *string
}

const cardColumns = `kind, media_source_id, group_key, title, episode_count, duration_ms, genres,
       added_at, airings,
       CASE WHEN next_airing_at >= ? THEN next_airing_at END AS next_airing_at,
       channels, cover_tag, series_external_id`

// List returns one page of cards, and Total is what the filtered set holds (see
// Count: it is a separate statement, because a window function would make the
// page read the whole card table before returning the first rows).
func List(ctx context.Context, db storage.DB, f Filter) ([]Card, error) {
	where, args := f.where()
	query := "SELECT " + cardColumns + " FROM library_card WHERE tenant_id = ?" + where + f.orderBy() + " LIMIT ? OFFSET ?"
	full := append([]any{f.Now, f.TenantID}, args...)
	full = append(full, f.Limit, f.Offset)

	var rows []cardRow
	if err := db.Query(ctx, &rows, query, full...); err != nil {
		return nil, err
	}
	cards := make([]Card, len(rows))
	for i, r := range rows {
		card := Card{
			Kind:             r.Kind,
			MediaSourceID:    r.MediaSourceID,
			GroupKey:         r.GroupKey,
			Title:            r.Title,
			EpisodeCount:     r.EpisodeCount,
			DurationMs:       r.DurationMs,
			Genres:           r.Genres,
			AddedAt:          r.AddedAt,
			Airings:          r.Airings,
			NextAiringAt:     r.NextAiringAt,
			Channels:         r.Channels,
			SeriesExternalID: r.SeriesExternalID,
		}
		if r.CoverTag != nil {
			card.CoverURL = coverURL(r.Kind, r.GroupKey, *r.CoverTag)
		}
		cards[i] = card
	}
	return cards, nil
}

// Count is how many cards the filter selects, in its own statement.
func Count(ctx context.Context, db storage.DB, f Filter) (int64, error) {
	where, args := f.where()
	query := "SELECT COUNT(*) FROM library_card WHERE tenant_id = ?" + where
	// The scanner fills a slice of scalars, not a bare pointer.
	var rows []int64
	if err := db.Query(ctx, &rows, query, append([]any{f.TenantID}, args...)...); err != nil {
		return 0, err
	}
	if len(rows) == 0 {
		return 0, nil
	}
	return rows[0], nil
}

// Cover is where one card's art lives at the source: the item (or series) id to
// ask for, and the image tag that identifies that picture.
type Cover struct {
	MediaSourceID string
	ExternalID    string
	Tag           string
}

// LoadCover resolves the art of one card. The card stores the source id and the
// tag, so this is a primary-key read plus the media source that serves it.
func LoadCover(ctx context.Context, db storage.DB, tenantID, kind, groupKey string) (Cover, error) {
	var row struct {
		MediaSourceID string
		ExternalID    *string
		Tag           *string
	}
	err := db.Query(ctx, &row,
		`SELECT media_source_id, cover_external_id AS external_id, cover_tag AS tag
		 FROM library_card WHERE tenant_id = ? AND kind = ? AND group_key = ?`,
		tenantID, kind, groupKey)
	if errors.Is(err, sql.ErrNoRows) {
		return Cover{}, ErrNoCard
	}
	if err != nil {
		return Cover{}, err
	}
	if row.ExternalID == nil || row.Tag == nil {
		return Cover{}, fmt.Errorf("%w: %s/%s has no art", ErrNoArt, kind, groupKey)
	}
	return Cover{MediaSourceID: row.MediaSourceID, ExternalID: *row.ExternalID, Tag: *row.Tag}, nil
}

// ErrNoArt says the card exists but the source holds no picture for it, which
// the screen draws as a placeholder instead of an error.
var ErrNoArt = errors.New("library: no art")

// CardItem is one item of a card: an episode of a series, or the film itself.
type CardItem struct {
	ID              string  `json:"id"`
	Title           string  `json:"title"`
	DurationMs      int64   `json:"duration_ms"`
	SeasonNumber    *int64  `json:"season_number"`
	EpisodeNumber   *int64  `json:"episode_number"`
	Airings         int     `json:"airings"`
	NextAiringAt    *int64  `json:"next_airing_at"`
	CoverURL        *string `json:"cover_url"`
	ExternalID      string  `json:"external_id"`
	MediaSourceID   string  `json:"media_source_id"`
	OverviewSnippet *string `json:"overview_snippet,omitempty"`
}

// Items returns what a card groups: the episodes of a series, ordered by season
// and episode number, or the film itself. The episode list is why the catalogue
// listing no longer has to be one row per episode.
//
// A series is looked up by its external id, which is what the partial index
// idx_catalog_item_series_ext covers; only a series its source keys by title
// falls back to matching the folded title, and that expression cannot use an
// index. Measured on a production-sized catalogue: 324 ms for the expression on
// every series, against a primary-key probe.
func Items(ctx context.Context, db storage.DB, tenantID, kind, groupKey string, now int64) ([]CardItem, error) {
	// The card also says which media source it belongs to and whether the key is a
	// real series id, so the query does not have to re-derive either.
	var card struct {
		MediaSourceID    string
		SeriesExternalID *string
	}
	err := db.Query(ctx, &card,
		`SELECT media_source_id, series_external_id FROM library_card
		 WHERE tenant_id = ? AND kind = ? AND group_key = ?`, tenantID, kind, groupKey)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, fmt.Errorf("%w: %s/%s", ErrNoCard, kind, groupKey)
	}
	if err != nil {
		return nil, err
	}

	const itemColumns = `c.id, c.title, c.duration_ms, c.season_number, c.episode_number,
		       COALESCE(v.airings, 0) AS airings,
		       CASE WHEN v.next_airing_at >= ? THEN v.next_airing_at END AS next_airing_at,
		       c.image_primary_tag, c.external_id, c.media_source_id`
	const itemJoins = ` FROM catalog_item c
		 LEFT JOIN catalog_coverage v ON v.tenant_id = c.tenant_id AND v.catalog_item_id = c.id`

	var (
		query string
		args  []any
	)
	switch {
	case kind == KindSeries && card.SeriesExternalID != nil:
		query = `SELECT ` + itemColumns + itemJoins + `
		         WHERE c.tenant_id = ? AND c.kind = 'episode' AND c.media_source_id = ? AND c.series_external_id = ?
		         ORDER BY c.season_number, c.episode_number, c.title`
		args = []any{now, tenantID, card.MediaSourceID, *card.SeriesExternalID}
	case kind == KindSeries:
		// A source that keys its series by title alone: the only case that has to
		// fold the column to match the card's group key.
		query = `SELECT ` + itemColumns + itemJoins + `
		         WHERE c.tenant_id = ? AND c.kind = 'episode' AND c.media_source_id = ?
		           AND 'title:' || LOWER(TRIM(COALESCE(c.series_title, ''))) = ?
		         ORDER BY c.season_number, c.episode_number, c.title`
		args = []any{now, tenantID, card.MediaSourceID, groupKey}
	case kind == KindMovie || kind == KindOther:
		query = `SELECT ` + itemColumns + itemJoins + ` WHERE c.tenant_id = ? AND c.id = ?`
		args = []any{now, tenantID, groupKey}
	default:
		return nil, fmt.Errorf("%w: %s/%s", ErrNoCard, kind, groupKey)
	}

	var rows []struct {
		ID              string
		Title           string
		DurationMs      int64
		SeasonNumber    *int64
		EpisodeNumber   *int64
		Airings         int
		NextAiringAt    *int64
		ImagePrimaryTag *string
		ExternalID      string
		MediaSourceID   string
	}
	if err := db.Query(ctx, &rows, query, args...); err != nil {
		return nil, err
	}
	items := make([]CardItem, len(rows))
	for i, r := range rows {
		items[i] = CardItem{
			ID:            r.ID,
			Title:         r.Title,
			DurationMs:    r.DurationMs,
			SeasonNumber:  r.SeasonNumber,
			EpisodeNumber: r.EpisodeNumber,
			Airings:       r.Airings,
			NextAiringAt:  r.NextAiringAt,
			ExternalID:    r.ExternalID,
			MediaSourceID: r.MediaSourceID,
		}
		if r.ImagePrimaryTag != nil {
			tag := *r.ImagePrimaryTag
			u := "/catalog-items/" + url.PathEscape(r.ID) + "/cover?tag=" + url.QueryEscape(tag)
			items[i].CoverURL = &u
		}
	}
	return items, nil
}
