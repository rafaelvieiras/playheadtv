// Package series resolves series block items: it validates their stored spec,
// lists the series a catalog holds, and loads the episodes a series item
// expands to. Playback order itself (which episode airs next) lives in the
// materializer; this package only reads the catalog.
package series

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"sort"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// Episode is the slice of a catalog episode the materializer needs.
type Episode struct {
	ID            string
	Title         string
	DurationMs    int64
	SeasonNumber  *int64
	EpisodeNumber *int64
	// EpisodeNumberEnd is the last episode of a multi-episode file.
	EpisodeNumberEnd *int64
	PremiereDate     *int64
	// GroupKey and GroupTitle identify the series an item belongs to for an
	// interleaved walk (see blockitem.Episodes); empty for the episodes of a
	// series item, which have no use for them.
	GroupKey   string
	GroupTitle string
}

// Summary is one series of the catalog, as GET /series lists it: the episodes
// the source holds and, since issue #142, how much of the series the
// materialised guide actually shows.
type Summary struct {
	MediaSourceID    string  `json:"media_source_id"`
	SeriesExternalID *string `json:"series_external_id"`
	SeriesTitle      string  `json:"series_title"`
	EpisodeCount     int     `json:"episode_count"`
	TotalDurationMs  int64   `json:"total_duration_ms"`

	// EpisodesAiring is how many distinct episodes of the series have an entry
	// in the materialised window: the unit that matters, since a long series in
	// rotation cannot show every episode in a week.
	EpisodesAiring int `json:"episodes_airing"`
	// Airings is how many entries those episodes add up to.
	Airings int `json:"airings"`
	// NextAiringAt is the start of the next entry of any episode, nil when the
	// series is not scheduled from now on.
	NextAiringAt *int64 `json:"next_airing_at"`
	// Channels is how many channels air at least one episode of the series.
	Channels int `json:"channels"`
	// TotalMatches is the number of series the filters match, carried by every
	// row of a page (COUNT(*) OVER ()) so a listing can page without a second
	// call.
	TotalMatches int64 `json:"-"`
}

// NewAmount validates a client-supplied amount. No amount (nil) means one
// episode per visit. An empty mode with a count means "count"; mode "count"
// without a count means 1. A count is only valid with mode "count" and must
// be a positive integer; "duration" requires minutes and refuses a count.
func NewAmount(in *domain.SeriesAmountInput) (domain.SeriesAmount, error) {
	if in == nil {
		return domain.SeriesAmount{Mode: domain.AmountCount, Count: 1}, nil
	}
	mode := in.Mode
	if mode == "" {
		mode = domain.AmountCount
	}
	switch mode {
	case domain.AmountCount:
		n := 1
		if in.Count != nil {
			n = *in.Count
		}
		if n < 1 {
			return domain.SeriesAmount{}, errors.New("series.amount.count must be a positive integer")
		}
		if in.Minutes != nil {
			return domain.SeriesAmount{}, errors.New("series.amount.minutes is only valid with mode duration")
		}
		return domain.SeriesAmount{Mode: mode, Count: n}, nil
	case domain.AmountSlotEnd, domain.AmountSeriesEnd:
		if in.Count != nil {
			return domain.SeriesAmount{}, errors.New("series.amount.count is only valid with mode count")
		}
		if in.Minutes != nil {
			return domain.SeriesAmount{}, errors.New("series.amount.minutes is only valid with mode duration")
		}
		return domain.SeriesAmount{Mode: mode}, nil
	case domain.AmountDuration:
		if in.Count != nil {
			return domain.SeriesAmount{}, errors.New("series.amount.count is only valid with mode count")
		}
		if in.Minutes == nil {
			return domain.SeriesAmount{}, errors.New("series.amount.minutes is required with mode duration")
		}
		if *in.Minutes < domain.AmountMinutesMin || *in.Minutes > domain.AmountMinutesMax {
			return domain.SeriesAmount{}, fmt.Errorf("series.amount.minutes must be between %d and %d", domain.AmountMinutesMin, domain.AmountMinutesMax)
		}
		return domain.SeriesAmount{Mode: mode, Minutes: *in.Minutes}, nil
	}
	return domain.SeriesAmount{}, errors.New("series.amount.mode must be one of count, slot_end, series_end, duration")
}

// NewSpec validates a series identity, order and amount and returns the spec
// to store, with a fresh random seed. An empty order defaults to original, a
// nil amount to one episode per visit. sliceIn is optional (see NormalizeSlice).
func NewSpec(mediaSourceID, externalID, title, order string, amountIn *domain.SeriesAmountInput, sliceIn *domain.SeriesSlice) (domain.SeriesSpec, error) {
	if mediaSourceID == "" {
		return domain.SeriesSpec{}, errors.New("series.media_source_id is required")
	}
	if externalID == "" && title == "" {
		return domain.SeriesSpec{}, errors.New("series.series_external_id or series.series_title is required")
	}
	if order == "" {
		order = domain.OrderOriginal
	}
	if !domain.ValidPlaybackOrder(order) {
		return domain.SeriesSpec{}, errors.New("series.playback_order must be one of original, random, shuffle, release_date")
	}
	slice, err := NormalizeSlice(sliceIn)
	if err != nil {
		return domain.SeriesSpec{}, err
	}
	sliceSeed, err := SliceSeedFor(slice, 0)
	if err != nil {
		return domain.SeriesSpec{}, err
	}
	amount, err := NewAmount(amountIn)
	if err != nil {
		return domain.SeriesSpec{}, err
	}
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		return domain.SeriesSpec{}, err
	}
	return domain.SeriesSpec{
		MediaSourceID:    mediaSourceID,
		SeriesExternalID: externalID,
		SeriesTitle:      title,
		PlaybackOrder:    order,
		Seed:             int64(binary.LittleEndian.Uint64(b[:]) >> 1),
		Slice:            slice,
		SliceSeed:        sliceSeed,
		Amount:           &amount,
	}, nil
}

// ParseSpec decodes block_item.spec of a series item.
func ParseSpec(spec *string) (domain.SeriesSpec, error) {
	var s domain.SeriesSpec
	if spec == nil {
		return s, errors.New("series block item has no spec")
	}
	if err := json.Unmarshal([]byte(*spec), &s); err != nil {
		return s, fmt.Errorf("decode series spec: %w", err)
	}
	return s, nil
}

// Encode serializes a spec for block_item.spec.
func Encode(s domain.SeriesSpec) (string, error) {
	b, err := json.Marshal(s)
	return string(b), err
}

func episodeWhere(s domain.SeriesSpec) (string, []any) {
	clause := "kind = 'episode' AND media_source_id = ? AND duration_ms > 0 AND "
	if s.SeriesExternalID != "" {
		return clause + "series_external_id = ?", []any{s.MediaSourceID, s.SeriesExternalID}
	}
	return clause + "series_title = ?", []any{s.MediaSourceID, s.SeriesTitle}
}

// NotSpecialSQL is the catalog_item condition that leaves out the season 0
// episodes of a series (what a block that does not include specials selects).
// Movies, items without a series and episodes with no season number satisfy it.
const NotSpecialSQL = "(kind != 'episode' OR series_title IS NULL OR series_title = '' OR season_number IS NULL OR season_number != 0)"

// Episodes loads the episodes the series item expands to: the series' episodes
// narrowed by the spec's slice, if any. Without a slice they come in no
// particular order; with one, in the series' original order. Items with a
// non-positive duration are left out (they cannot be scheduled). Season 0 is
// left out unless includeSpecials is set (the owning block's option) or the
// slice names season 0 (see DropSpecials); it goes before the slice, so
// positions such as "first 5" count the remaining episodes.
func Episodes(ctx context.Context, db storage.DB, tenantID string, s domain.SeriesSpec, includeSpecials bool) ([]Episode, error) {
	eps, err := AllEpisodes(ctx, db, tenantID, s)
	if err != nil {
		return nil, err
	}
	if !includeSpecials {
		eps = DropSpecials(eps, s.Slice)
	}
	return ApplySlice(eps, s.Slice, s.SliceSeed), nil
}

// episodesSQL is the statement AllEpisodes runs. It is a function of its own so
// a test can EXPLAIN it: the plan is what decides whether a series load reads
// eighty rows or the whole tenant (issue #135).
func episodesSQL(tenantID string, s domain.SeriesSpec) (string, []any) {
	where, args := episodeWhere(s)
	return "SELECT id, title, duration_ms, season_number, episode_number, episode_number_end, premiere_date FROM catalog_item WHERE tenant_id = ? AND " + where,
		append([]any{tenantID}, args...)
}

// AllEpisodes loads every schedulable episode of the series, slice ignored.
func AllEpisodes(ctx context.Context, db storage.DB, tenantID string, s domain.SeriesSpec) ([]Episode, error) {
	query, args := episodesSQL(tenantID, s)
	type row struct {
		ID               string
		Title            string
		DurationMs       int64
		SeasonNumber     *int64
		EpisodeNumber    *int64
		EpisodeNumberEnd *int64
		PremiereDate     *int64
	}
	var rows []row
	if err := db.Query(ctx, &rows, query, args...); err != nil {
		return nil, err
	}
	// Sorted here rather than by the query: an ORDER BY id is satisfied for
	// free by idx_catalog_item_tenant_id (tenant_id, id), so the planner picks
	// that index and reads every row of the tenant — 15k rows and ~440 ms on a
	// network filesystem, per series item, against ~1 ms for the partial index
	// on (tenant_id, media_source_id, series_external_id). A series has a few
	// hundred episodes at most; sorting them in memory costs microseconds
	// (issue #135).
	sort.Slice(rows, func(i, j int) bool { return rows[i].ID < rows[j].ID })
	out := make([]Episode, len(rows))
	for i, r := range rows {
		out[i] = Episode{ID: r.ID, Title: r.Title, DurationMs: r.DurationMs, SeasonNumber: r.SeasonNumber, EpisodeNumber: r.EpisodeNumber, EpisodeNumberEnd: r.EpisodeNumberEnd, PremiereDate: r.PremiereDate}
	}
	return out, nil
}

// Stats counts the schedulable episodes the series item expands to (after its
// slice, and without season 0 unless includeSpecials or the slice names it)
// and their total duration.
func Stats(ctx context.Context, db storage.DB, tenantID string, s domain.SeriesSpec, includeSpecials bool) (int, int64, error) {
	if s.Slice != nil {
		eps, err := Episodes(ctx, db, tenantID, s, includeSpecials)
		if err != nil {
			return 0, 0, err
		}
		var total int64
		for _, e := range eps {
			total += e.DurationMs
		}
		return len(eps), total, nil
	}
	where, args := episodeWhere(s)
	if !includeSpecials {
		where += " AND (season_number IS NULL OR season_number != 0)"
	}
	var rows []struct {
		EpisodeCount    int
		TotalDurationMs int64
	}
	err := db.Query(ctx, &rows,
		"SELECT COUNT(*) AS episode_count, COALESCE(SUM(duration_ms), 0) AS total_duration_ms FROM catalog_item WHERE tenant_id = ? AND "+where,
		append([]any{tenantID}, args...)...)
	if err != nil || len(rows) == 0 {
		return 0, 0, err
	}
	return rows[0].EpisodeCount, rows[0].TotalDurationMs, nil
}

// Decorate fills Series on every series item of items (episode count and total
// duration are read live from the catalog, as the owning block's
// includeSpecials option would schedule them). A series item whose spec cannot
// be decoded is left without a view.
func Decorate(ctx context.Context, db storage.DB, tenantID string, items []domain.BlockItem, includeSpecials bool) error {
	for i := range items {
		if !items[i].IsSeries() {
			continue
		}
		spec, err := ParseSpec(items[i].Spec)
		if err != nil {
			continue
		}
		count, total, err := Stats(ctx, db, tenantID, spec, includeSpecials)
		if err != nil {
			return err
		}
		items[i].Series = &domain.SeriesItemView{
			MediaSourceID:    spec.MediaSourceID,
			SeriesExternalID: spec.SeriesExternalID,
			SeriesTitle:      spec.SeriesTitle,
			PlaybackOrder:    spec.PlaybackOrder,
			Amount:           spec.EffectiveAmount(),
			Slice:            spec.Slice,
			EpisodeCount:     count,
			TotalDurationMs:  total,
		}
	}
	return nil
}

// List returns the series of the catalog (episodes grouped by media source,
// external id and title), ordered by title. q matches the series title
// accent- and case-insensitively; mediaSourceID narrows to one source.
// List lists the series a page at a time, filtered and ordered the way the
// catalogue listing is (catalogsync.ListingFilter), with the coverage rollup of
// issue #142 on each row. TotalMatches carries the size of the whole filtered set.
//
// The total rides along as COUNT(*) OVER () instead of a second count query, and
// that is deliberate: the rollup already groups the whole catalogue, so the window
// function costs nothing on top (measured: 0.74 s with it, 1.32 s as a page query
// plus a separate COUNT over the same groups). A series page of a household-size
// catalogue is a few hundred groups out of ~14,000 episodes.
//
// An empty Airing counts them all; "airs" keeps the series with at least one
// episode in the materialised window, "never" the ones with none. That is a
// HAVING and not a WHERE: it is a property of the group, not of a row.
func List(ctx context.Context, db storage.DB, f catalogsync.ListingFilter) ([]Summary, error) {
	query, args := seriesListingSQL(f)
	var out []Summary
	if err := db.Query(ctx, &out, query, args...); err != nil {
		return nil, err
	}
	return out, nil
}

// seriesListingSQL builds the rollup query: the catalogue grouped by series,
// left-joined to the coverage digest the materializer publishes (issue #142).
//
// The digest aggregates before the join, so the episode count and the total
// duration stay per-episode numbers instead of multiplying by the number of
// airings. The channels of a series are their own digest row: two episodes on
// the same channel are one channel, so they cannot be summed per episode.
func seriesListingSQL(f catalogsync.ListingFilter) (string, []any) {
	// The next airing is re-checked against the query's now: the digest is as old
	// as the last run (see catalogsync.CoverageJoin).
	query := `SELECT c.media_source_id, c.series_external_id, c.series_title,
       COUNT(*) AS episode_count, SUM(c.duration_ms) AS total_duration_ms,
       COALESCE(SUM(v.airings), 0) AS airings,
       COUNT(DISTINCT CASE WHEN v.catalog_item_id IS NOT NULL THEN c.id END) AS episodes_airing,
       MIN(CASE WHEN v.next_airing_at >= ? THEN v.next_airing_at END) AS next_airing_at,
       COALESCE(MAX(s.channels), 0) AS channels,
       COUNT(*) OVER () AS total_matches
FROM catalog_item c` + catalogsync.CoverageJoin + `
LEFT JOIN series_coverage s ON s.tenant_id = c.tenant_id AND s.media_source_id = c.media_source_id
	AND s.series_title = c.series_title AND s.series_external_id IS c.series_external_id
WHERE c.tenant_id = ? AND c.kind = 'episode' AND c.series_title IS NOT NULL AND c.duration_ms > 0`
	args := []any{f.Now, f.TenantID}

	// The airing filter is the group's, so it does not go through Where; the query
	// is the series title's, not the episode's.
	shared := f
	shared.Airing = catalogsync.AiringAny
	shared.SeriesTitleOnly = true
	query, args = shared.Where(query, args)

	query += " GROUP BY c.media_source_id, c.series_external_id, c.series_title"

	switch f.Airing {
	case catalogsync.AiringAirs:
		query += " HAVING COUNT(v.catalog_item_id) > 0"
	case catalogsync.AiringNever:
		query += " HAVING COUNT(v.catalog_item_id) = 0"
	}
	query += " ORDER BY " + seriesOrderBy(f.Sort) + " LIMIT ? OFFSET ?"
	return query, append(args, f.Limit, f.Offset)
}

// seriesOrderBy is the page order, with the series title as the tie-break every
// sort keeps so that pagination is stable.
func seriesOrderBy(s catalogsync.ListingSort) string {
	switch s {
	case catalogsync.SortDuration:
		return "total_duration_ms DESC, c.series_title, c.media_source_id"
	case catalogsync.SortAdded:
		return "MAX(c.date_added) DESC, c.series_title, c.media_source_id"
	case catalogsync.SortAirings:
		return "airings DESC, c.series_title, c.media_source_id"
	default:
		return "c.series_title, c.media_source_id"
	}
}

// Exists reports whether the media source holds at least one episode of the series.
func Exists(ctx context.Context, db storage.DB, tenantID string, s domain.SeriesSpec) (bool, error) {
	where, args := episodeWhere(s)
	var ids []string
	err := db.Query(ctx, &ids, "SELECT id FROM catalog_item WHERE tenant_id = ? AND "+where+" LIMIT 1", append([]any{tenantID}, args...)...)
	return len(ids) > 0, err
}
