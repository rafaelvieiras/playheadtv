package coverage

import (
	"context"
	"errors"
	"sort"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/series"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// ErrSeriesNotFound reports a media source and series that the catalogue does
// not hold.
var ErrSeriesNotFound = errors.New("series not found in this media source")

// EpisodeCoverage is one episode of a covered series and what the guide does
// with it.
type EpisodeCoverage struct {
	ID            string `json:"id"`
	Title         string `json:"title"`
	SeasonNumber  *int64 `json:"season_number,omitempty"`
	EpisodeNumber *int64 `json:"episode_number,omitempty"`
	DurationMs    int64  `json:"duration_ms"`
	Airings       int    `json:"airings"`
	NextAiringAt  *int64 `json:"next_airing_at,omitempty"`
	Channels      int    `json:"channels"`
}

// ScheduleRef is a schedule item that puts the occurrence's block in the grid.
type ScheduleRef struct {
	ScheduleItemID  string  `json:"schedule_item_id"`
	ChannelID       string  `json:"channel_id"`
	ChannelNumber   int     `json:"channel_number"`
	ChannelName     string  `json:"channel_name"`
	Recurrence      string  `json:"recurrence"` // weekly | once | continuous
	DaysOfWeek      string  `json:"days_of_week,omitempty"`
	StartTimeLocal  *string `json:"start_time_local,omitempty"`
	StartAt         *int64  `json:"start_at,omitempty"`
	DurationMinutes *int64  `json:"duration_minutes,omitempty"`
}

// Occurrence is one place the series reaches the grid: a block item on a
// channel, with the rotation state the materializer wrote there.
type Occurrence struct {
	ChannelID   string  `json:"channel_id"`
	ChannelName string  `json:"channel_name"`
	BlockID     *string `json:"block_id"`
	BlockName   *string `json:"block_name"`
	BlockItemID string  `json:"block_item_id"`

	// Amount is what the authoring asks for per visit, and RotationSize is how
	// many episodes the walk actually includes (after the spec's slice and the
	// block's season-0 option). A slice makes the rotation shorter than the
	// series, which caps what this occurrence can ever show.
	AmountMode   string `json:"amount_mode"`
	AmountCount  int    `json:"amount_count,omitempty"`
	RotationSize int    `json:"rotation_size"`

	// Cycle is the highest rotation cycle in the window, EpisodesInCycle how
	// many distinct episodes the walk has shown in it.
	Cycle           int `json:"cycle"`
	EpisodesInCycle int `json:"episodes_in_cycle"`
	Airings         int `json:"airings"`
	Episodes        int `json:"episodes"`

	FirstAiringAt int64 `json:"first_airing_at"`
	LastAiringAt  int64 `json:"last_airing_at"`

	// ShownBy is when this walk returns to its first episode — the instant every
	// episode the rotation holds has been shown here. ShownBySource says whether
	// that instant was read off the grid (a later cycle is already materialised)
	// or extrapolated from the pace of the cycle in progress.
	ShownBy       *int64 `json:"shown_by,omitempty"`
	ShownBySource string `json:"shown_by_source"`

	Schedules []ScheduleRef `json:"schedules,omitempty"`
}

// SeriesCoverage is the phase 2 answer of issue #142 for one series: how much
// of it the window shows, and when the rotation will have shown all of it.
type SeriesCoverage struct {
	MediaSourceID    string  `json:"media_source_id"`
	SeriesExternalID *string `json:"series_external_id"`
	SeriesTitle      string  `json:"series_title"`
	// MatchedBy is "external_id" or "title": the identity the request resolved
	// to. A title match is what a block item that names a series by title gets,
	// and it can be ambiguous (see the phase 3 notes on issue #142).
	MatchedBy string `json:"matched_by"`

	EpisodeCount    int     `json:"episode_count"`
	TotalDurationMs int64   `json:"total_duration_ms"`
	EpisodesAiring  int     `json:"episodes_airing"`
	Airings         int     `json:"airings"`
	ShareShown      float64 `json:"share_shown"`
	Channels        int     `json:"channels"`
	NextAiringAt    *int64  `json:"next_airing_at,omitempty"`
	LastAiringAt    *int64  `json:"last_airing_at,omitempty"`

	// ShownBy is the "every episode will have been shown by" date: the latest
	// wrap among the occurrences, since a series is only fully shown once the
	// slowest walk that carries it has gone round. ShownBySource is the weakest
	// of the occurrences' sources.
	ShownBy       *int64 `json:"shown_by,omitempty"`
	ShownBySource string `json:"shown_by_source"`

	Occurrences []Occurrence      `json:"occurrences"`
	Episodes    []EpisodeCoverage `json:"episodes,omitempty"`
}

// Sources of a ShownBy date, weakest last.
const (
	ShownByGrid         = "grid"         // a later cycle is already materialised: exact
	ShownByEstimated    = "estimated"    // extrapolated from the cycle in progress
	ShownByUndetermined = "undetermined" // no cycle in the window: nothing to measure
	ShownByUnscheduled  = "unscheduled"  // no occurrence at all
)

func weakerShownBy(a, b string) string {
	rank := map[string]int{ShownByGrid: 0, ShownByEstimated: 1, ShownByUndetermined: 2, ShownByUnscheduled: 3}
	if rank[b] > rank[a] {
		return b
	}
	return a
}

// LoadSeries reads the coverage of one series of a media source: the episode
// rollup, the digest, and the rotation state on every channel that airs it.
//
// identity is the external id when known and the title otherwise; the answer
// says which one resolved it.
func LoadSeries(ctx context.Context, db storage.DB, tenantID, mediaSourceID, externalID, title string, now int64) (SeriesCoverage, error) {
	out := SeriesCoverage{MediaSourceID: mediaSourceID}
	where, args := seriesWhere(mediaSourceID, externalID, title)

	// The series as the catalogue holds it. Identity is (media source, external
	// id); the title is the fallback and the grouping key of the rollup.
	type head struct {
		SeriesTitle      string
		SeriesExternalID *string
		EpisodeCount     int
		TotalDurationMs  int64
	}
	var heads []head
	err := db.Query(ctx, &heads,
		`SELECT c.series_title, c.series_external_id, COUNT(*) AS episode_count,
		        COALESCE(SUM(c.duration_ms), 0) AS total_duration_ms
FROM catalog_item c
WHERE c.tenant_id = ? AND c.kind = 'episode' AND c.duration_ms > 0 AND c.series_title IS NOT NULL AND `+where+
			` GROUP BY c.series_title, c.series_external_id
ORDER BY episode_count DESC`,
		append([]any{tenantID}, args...)...)
	if err != nil {
		return out, err
	}
	if len(heads) == 0 {
		return out, ErrSeriesNotFound
	}
	out.SeriesTitle = heads[0].SeriesTitle
	out.SeriesExternalID = heads[0].SeriesExternalID
	out.EpisodeCount = heads[0].EpisodeCount
	out.TotalDurationMs = heads[0].TotalDurationMs
	out.MatchedBy = "external_id"
	if externalID == "" {
		out.MatchedBy = "title"
	}

	// The episodes and what the digest says about each. next_airing_at is
	// re-checked against this request's now, like the listings do: the digest is
	// as old as the last run.
	type ep struct {
		ID            string
		Title         string
		SeasonNumber  *int64
		EpisodeNumber *int64
		DurationMs    int64
		Airings       int
		NextAiringAt  *int64
		Channels      int
	}
	episodesWhere, episodesArgs := seriesWhere(mediaSourceID, externalID, out.SeriesTitle)
	var eps []ep
	if err := db.Query(ctx, &eps,
		`SELECT c.id, c.title, c.season_number, c.episode_number, c.duration_ms,
		        COALESCE(v.airings, 0) AS airings,
		        CASE WHEN v.next_airing_at >= ? THEN v.next_airing_at END AS next_airing_at,
		        COALESCE(v.channels, 0) AS channels
FROM catalog_item c
LEFT JOIN catalog_coverage v ON v.tenant_id = c.tenant_id AND v.catalog_item_id = c.id
WHERE c.tenant_id = ? AND c.kind = 'episode' AND c.duration_ms > 0 AND c.series_title IS NOT NULL AND `+episodesWhere+`
ORDER BY c.season_number, c.episode_number, c.id`,
		append([]any{now, tenantID}, episodesArgs...)...); err != nil {
		return out, err
	}
	for _, e := range eps {
		if e.Airings > 0 {
			out.EpisodesAiring++
		}
		out.Airings += e.Airings
		if e.Channels > out.Channels {
			out.Channels = e.Channels
		}
		if e.NextAiringAt != nil && (out.NextAiringAt == nil || *e.NextAiringAt < *out.NextAiringAt) {
			out.NextAiringAt = e.NextAiringAt
		}
		out.Episodes = append(out.Episodes, EpisodeCoverage{
			ID: e.ID, Title: e.Title, SeasonNumber: e.SeasonNumber, EpisodeNumber: e.EpisodeNumber,
			DurationMs: e.DurationMs, Airings: e.Airings, NextAiringAt: e.NextAiringAt, Channels: e.Channels,
		})
	}
	if out.EpisodeCount > 0 {
		out.ShareShown = float64(out.EpisodesAiring) / float64(out.EpisodeCount)
	}

	// The rotation: one row per (channel, block item, cycle) the materializer
	// wrote for the series' episodes.
	var rots []rotationRow
	if err := db.Query(ctx, &rots,
		`SELECT e.channel_id, ch.name AS channel_name, e.source_block_item_id, e.series_cycle,
		        COUNT(*) AS airings, COUNT(DISTINCT e.catalog_item_id) AS episodes,
		        MIN(e.start_at) AS first_airing_at, MAX(e.start_at) AS last_airing_at
FROM epg_entry e
JOIN channel ch ON ch.id = e.channel_id
JOIN catalog_item c ON c.id = e.catalog_item_id AND c.tenant_id = e.tenant_id
WHERE e.tenant_id = ? AND e.source_block_item_id IS NOT NULL AND e.series_cycle IS NOT NULL
  AND c.kind = 'episode' AND c.media_source_id = ? AND c.series_title = ?
GROUP BY e.channel_id, ch.name, e.source_block_item_id, e.series_cycle
ORDER BY e.channel_id, e.source_block_item_id, e.series_cycle`,
		tenantID, mediaSourceID, out.SeriesTitle); err != nil {
		return out, err
	}

	out.Occurrences, err = buildOccurrences(ctx, db, tenantID, rots)
	if err != nil {
		return out, err
	}

	// The series-level wrap is the latest one: a series is fully shown only when
	// the slowest walk carrying it has gone round. The source is the weakest of
	// the occurrences that have a date at all — an occurrence with none (a
	// collection walk, whose rotation size the criteria decide) contributes no
	// date, so it must not degrade the label of the date that is there either.
	switch {
	case len(out.Occurrences) == 0:
		out.ShownBySource = ShownByUnscheduled
	default:
		source := ""
		for i := range out.Occurrences {
			o := out.Occurrences[i]
			if o.LastAiringAt > 0 && (out.LastAiringAt == nil || o.LastAiringAt > *out.LastAiringAt) {
				last := o.LastAiringAt
				out.LastAiringAt = &last
			}
			if o.ShownBy == nil {
				continue
			}
			if out.ShownBy == nil || *o.ShownBy > *out.ShownBy {
				out.ShownBy = o.ShownBy
			}
			if source == "" {
				source = o.ShownBySource
				continue
			}
			source = weakerShownBy(source, o.ShownBySource)
		}
		if source == "" {
			source = ShownByUndetermined
		}
		out.ShownBySource = source
	}
	if out.Episodes == nil {
		out.Episodes = nil
	}
	return out, nil
}

// rotationRow is one (channel, block item, cycle) of the series' rotation, as
// the materializer wrote it: how many airings and distinct episodes that cycle
// has on that channel, and when it started and last aired.
type rotationRow struct {
	ChannelID         string
	ChannelName       string
	SourceBlockItemID string
	SeriesCycle       int
	Airings           int
	Episodes          int
	FirstAiringAt     int64
	LastAiringAt      int64
}

// buildOccurrences turns the rotation rows into occurrences: one per (channel,
// block item), with the block, the series spec and the schedule items that put
// it in the grid, and the date its walk returns to the first episode.
func buildOccurrences(ctx context.Context, db storage.DB, tenantID string, rots []rotationRow) ([]Occurrence, error) {
	if len(rots) == 0 {
		return nil, nil
	}
	// The block items involved, with the block they belong to: the spec carries
	// the slice (which caps how many episodes the walk can show) and the block
	// carries include_specials.
	type blockItemRow struct {
		ID              string
		BlockID         string
		BlockName       string
		Spec            *string
		IncludeSpecials bool
	}
	seen := map[string]bool{}
	ids := []any{}
	for _, r := range rots {
		if seen[r.SourceBlockItemID] {
			continue
		}
		seen[r.SourceBlockItemID] = true
		ids = append(ids, r.SourceBlockItemID)
	}
	var items []blockItemRow
	if err := db.Query(ctx, &items,
		`SELECT bi.id, bi.block_id, b.name AS block_name, bi.spec, b.include_specials
FROM block_item bi JOIN block b ON b.id = bi.block_id
WHERE bi.id IN (`+placeholders(len(ids))+`)`, ids...); err != nil {
		return nil, err
	}
	byItem := make(map[string]blockItemRow, len(items))
	for _, it := range items {
		byItem[it.ID] = it
	}

	// Group the rotation by (channel, block item), keeping every cycle.
	type key struct{ channelID, blockItemID string }
	groups := map[key][]rotationRow{}
	order := []key{}
	for _, r := range rots {
		k := key{r.ChannelID, r.SourceBlockItemID}
		if _, ok := groups[k]; !ok {
			order = append(order, k)
		}
		groups[k] = append(groups[k], r)
	}

	out := make([]Occurrence, 0, len(order))
	for _, k := range order {
		cycles := groups[k]
		sort.Slice(cycles, func(i, j int) bool { return cycles[i].SeriesCycle < cycles[j].SeriesCycle })
		cur := cycles[len(cycles)-1]
		o := Occurrence{
			ChannelID:       k.channelID,
			ChannelName:     cur.ChannelName,
			BlockItemID:     k.blockItemID,
			Cycle:           cur.SeriesCycle,
			Airings:         cur.Airings,
			Episodes:        cur.Episodes,
			EpisodesInCycle: cur.Episodes,
			FirstAiringAt:   cur.FirstAiringAt,
			LastAiringAt:    cur.LastAiringAt,
		}
		if it, ok := byItem[k.blockItemID]; ok {
			id, name := it.BlockID, it.BlockName
			o.BlockID, o.BlockName = &id, &name
			if spec, err := series.ParseSpec(it.Spec); err == nil {
				if n, err := countRotation(ctx, db, tenantID, spec, it.IncludeSpecials); err == nil {
					o.RotationSize = n
					amount := spec.EffectiveAmount()
					o.AmountMode = amount.Mode
					o.AmountCount = amount.Count
				}
			}
		}
		o.ShownBy, o.ShownBySource = shownBy(cycles, o.RotationSize)
		schedules, err := schedulesFor(ctx, db, tenantID, o.BlockID, k.channelID)
		if err != nil {
			return nil, err
		}
		o.Schedules = schedules
		out = append(out, o)
	}
	return out, nil
}

// shownBy is when the walk of these cycles returns to its first episode.
//
// A cycle that starts inside the window is exact: the boundary the materializer
// wrote is the instant the previous pass ended. Without a later cycle the date
// is extrapolated from the pace of the one in progress, which is why the source
// travels with it instead of pretending to be a fact.
func shownBy(cycles []rotationRow, rotationSize int) (*int64, string) {
	if len(cycles) == 0 {
		return nil, ShownByUndetermined
	}
	cur := cycles[len(cycles)-1]
	// A previous cycle that showed the whole rotation means the current one is
	// the wrap: exact.
	if len(cycles) >= 2 {
		prev := cycles[len(cycles)-2]
		if rotationSize > 0 && prev.Episodes >= rotationSize {
			at := cur.FirstAiringAt
			return &at, ShownByGrid
		}
	}
	if rotationSize <= 0 {
		return nil, ShownByUndetermined
	}
	pace := int64(0)
	if cur.Episodes > 1 {
		pace = (cur.LastAiringAt - cur.FirstAiringAt) / int64(cur.Episodes-1)
	}
	if pace <= 0 {
		// One episode in the cycle so far: nothing to measure a pace from.
		return nil, ShownByUndetermined
	}
	remaining := rotationSize - cur.Episodes
	if remaining < 0 {
		remaining = 0
	}
	at := cur.LastAiringAt + pace*int64(remaining+1)
	return &at, ShownByEstimated
}

// countRotation is how many episodes the walk of a series item includes: the
// series narrowed by the spec's slice, without season 0 unless the block takes
// it.
func countRotation(ctx context.Context, db storage.DB, tenantID string, spec domain.SeriesSpec, includeSpecials bool) (int, error) {
	if spec.Slice == nil {
		n, _, err := series.Stats(ctx, db, tenantID, spec, includeSpecials)
		return n, err
	}
	eps, err := series.Episodes(ctx, db, tenantID, spec, includeSpecials)
	if err != nil {
		return 0, err
	}
	return len(eps), nil
}

// schedulesFor lists the schedule items that put a block in the grid on a
// channel, which is the recurrence the projection is measured against.
func schedulesFor(ctx context.Context, db storage.DB, tenantID string, blockID *string, channelID string) ([]ScheduleRef, error) {
	if blockID == nil {
		return nil, nil
	}
	var out []ScheduleRef
	if err := db.Query(ctx, &out,
		`SELECT si.id AS schedule_item_id, ch.id AS channel_id, ch.number AS channel_number, ch.name AS channel_name,
		        si.recurrence_type AS recurrence, si.days_of_week, si.start_time_local, si.start_at, si.duration_minutes
FROM schedule_item si
JOIN channel ch ON ch.id = ? AND (ch.schedule_id = si.schedule_id OR ch.base_schedule_id = si.schedule_id)
WHERE si.tenant_id = ? AND si.block_id = ? AND si.active = 1
ORDER BY si.start_time_local, si.id`, channelID, tenantID, *blockID); err != nil {
		return nil, err
	}
	return out, nil
}

// placeholders returns "?, ?, ?" for a list of n arguments.
func placeholders(n int) string {
	if n <= 0 {
		return "NULL"
	}
	b := make([]byte, 0, n*3)
	for i := 0; i < n; i++ {
		if i > 0 {
			b = append(b, ',', ' ')
		}
		b = append(b, '?')
	}
	return string(b)
}

// seriesWhere is the catalogue condition of one series: the external id when it
// is known, the title otherwise, and both when the title is the group being
// read.
func seriesWhere(mediaSourceID, externalID, title string) (string, []any) {
	switch {
	case externalID != "" && title != "":
		return "c.media_source_id = ? AND c.series_external_id = ? AND c.series_title = ?", []any{mediaSourceID, externalID, title}
	case externalID != "":
		return "c.media_source_id = ? AND c.series_external_id = ?", []any{mediaSourceID, externalID}
	default:
		return "c.media_source_id = ? AND c.series_title = ?", []any{mediaSourceID, title}
	}
}
