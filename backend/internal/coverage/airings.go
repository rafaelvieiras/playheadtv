package coverage

import (
	"context"
	"errors"

	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// Airing is one entry of the materialised window that names a catalog item:
// when it starts, on which channel, and which piece of authoring put it there
// (issue #142, phase 2).
type Airing struct {
	ID      string `json:"id"`
	Channel struct {
		ID     string `json:"id"`
		Number int    `json:"number"`
		Name   string `json:"name"`
	} `json:"channel"`
	Kind    string `json:"kind"`
	StartAt int64  `json:"start_at"`
	EndAt   int64  `json:"end_at"`

	// BlockID is the block the entry came from, resolved from whichever of the
	// two authors is behind it: a block item (manual and series blocks) or, for
	// a schedule item that walks a collection directly, the schedule item itself
	// (see migration 0029, which reuses source_block_item_id for that walk).
	BlockID   *string `json:"block_id"`
	BlockName *string `json:"block_name"`
	// BlockItemID is the block item that produced the entry; nil for a
	// collection walk, a filler entry and a fallback entry.
	BlockItemID *string `json:"block_item_id"`
	// ScheduleItemID is the schedule item whose occurrence put the entry in the
	// grid; nil for fallback entries, which belong to no occurrence.
	ScheduleItemID *string `json:"schedule_item_id"`

	// SeriesCycle and SeriesRound are the rotation position the materializer
	// wrote on a series entry: which pass over the series this preview came
	// from, and which interleaved round. Nil for everything else.
	SeriesCycle *int `json:"series_cycle,omitempty"`
	SeriesRound *int `json:"series_round,omitempty"`
	// RotationNext is the continuous rotation cursor the entry persisted: the
	// block-item index the next program takes. Nil unless it was written.
	RotationNext *int `json:"rotation_next,omitempty"`
	// ItemOffsetMs and SplitGroup describe a split airing: where in the item
	// this segment starts, and which airing the segments belong to.
	ItemOffsetMs int64   `json:"item_offset_ms,omitempty"`
	SplitGroup   *string `json:"split_group,omitempty"`
}

// AiringFilter narrows an item's airings. The zero value lists the whole
// window, one page at a time.
type AiringFilter struct {
	TenantID  string
	ItemID    string
	ChannelID string
	Kind      string
	StartAt   *int64
	EndAt     *int64
	Limit     int
	Offset    int
}

// ErrUnknownKind reports a kind no epg_entry can hold.
var ErrUnknownKind = errors.New("kind must be one of program, preroll, midroll, postroll, tail, fallback")

var validKinds = map[string]bool{
	"program": true, "preroll": true, "midroll": true,
	"postroll": true, "tail": true, "fallback": true,
}

// Valid reports whether the filter can be run.
func (f AiringFilter) Valid() error {
	if f.Kind != "" && !validKinds[f.Kind] {
		return ErrUnknownKind
	}
	return nil
}

// where appends the row filters and their arguments. The tenant and the item
// are not part of it: they are what makes the lookup an index probe, and both
// statements below carry them on their own.
func (f AiringFilter) where(query string, args []any) (string, []any) {
	if f.ChannelID != "" {
		query += " AND e.channel_id = ?"
		args = append(args, f.ChannelID)
	}
	if f.Kind != "" {
		query += " AND e.kind = ?"
		args = append(args, f.Kind)
	}
	if f.StartAt != nil {
		query += " AND e.end_at >= ?"
		args = append(args, *f.StartAt)
	}
	if f.EndAt != nil {
		query += " AND e.start_at <= ?"
		args = append(args, *f.EndAt)
	}
	return query, args
}

// airingsSQL is the page query. It resolves the authoring behind each entry with
// primary-key joins only, so the whole cost is the window lookup by
// (tenant_id, catalog_item_id, start_at) — idx_epg_entry_catalog_item — plus one
// row read per hit.
const airingsSQL = `SELECT e.id, e.channel_id, ch.number AS channel_number, ch.name AS channel_name,
       e.kind, e.start_at, e.end_at,
       e.series_cycle, e.series_round, e.rotation_next, e.item_offset_ms, e.split_group,
       COALESCE(bi.block_id, si.block_id, csi.block_id) AS block_id,
       COALESCE(b.name, sb.name, cb.name) AS block_name,
       bi.id AS block_item_id,
       COALESCE(si.id, csi.id) AS schedule_item_id
FROM epg_entry e
JOIN channel ch ON ch.id = e.channel_id
LEFT JOIN block_item bi ON bi.id = e.source_block_item_id
LEFT JOIN block b ON b.id = bi.block_id
LEFT JOIN schedule_item si ON si.id = e.source_schedule_item_id
LEFT JOIN block sb ON sb.id = si.block_id
LEFT JOIN schedule_item csi ON csi.id = e.source_block_item_id AND csi.collection_id IS NOT NULL
LEFT JOIN block cb ON cb.id = csi.block_id
WHERE e.tenant_id = ? AND e.catalog_item_id = ?`

// ItemAirings returns one page of the item's airings in the materialised window
// and how many there are in total.
//
// The total is its own statement, for the reason the catalogue listing learned
// the hard way (#142): a window function on the page would make it read every
// airing before returning the first one, which is the difference between a page
// and the whole window for an item that airs 400 times.
func ItemAirings(ctx context.Context, db storage.DB, f AiringFilter) ([]Airing, int64, error) {
	if err := f.Valid(); err != nil {
		return nil, 0, err
	}
	countQuery, countArgs := f.where("SELECT COUNT(*) FROM epg_entry e WHERE e.tenant_id = ? AND e.catalog_item_id = ?",
		[]any{f.TenantID, f.ItemID})
	var total []int64
	if err := db.Query(ctx, &total, countQuery, countArgs...); err != nil {
		return nil, 0, err
	}
	query, args := f.where(airingsSQL, []any{f.TenantID, f.ItemID})
	query += " ORDER BY e.start_at LIMIT ? OFFSET ?"
	args = append(args, f.Limit, f.Offset)

	type row struct {
		ID             string
		ChannelID      string
		ChannelNumber  int
		ChannelName    string
		Kind           string
		StartAt        int64
		EndAt          int64
		SeriesCycle    *int
		SeriesRound    *int
		RotationNext   *int
		ItemOffsetMs   int64
		SplitGroup     *string
		BlockID        *string
		BlockName      *string
		BlockItemID    *string
		ScheduleItemID *string
	}
	var rows []row
	if err := db.Query(ctx, &rows, query, args...); err != nil {
		return nil, 0, err
	}
	out := make([]Airing, len(rows))
	for i, r := range rows {
		out[i] = Airing{
			ID:             r.ID,
			Kind:           r.Kind,
			StartAt:        r.StartAt,
			EndAt:          r.EndAt,
			BlockID:        r.BlockID,
			BlockName:      r.BlockName,
			BlockItemID:    r.BlockItemID,
			ScheduleItemID: r.ScheduleItemID,
			SeriesCycle:    r.SeriesCycle,
			SeriesRound:    r.SeriesRound,
			RotationNext:   r.RotationNext,
			ItemOffsetMs:   r.ItemOffsetMs,
			SplitGroup:     r.SplitGroup,
		}
		out[i].Channel.ID = r.ChannelID
		out[i].Channel.Number = r.ChannelNumber
		out[i].Channel.Name = r.ChannelName
	}
	if len(total) == 0 {
		return out, 0, nil
	}
	return out, total[0], nil
}

// ItemSummary is what the digest says about one item: how often it airs, when
// next, and how many channels reach it. Nil pointers mean "nothing scheduled".
type ItemSummary struct {
	Airings      int    `json:"airings"`
	NextAiringAt *int64 `json:"next_airing_at"`
	Channels     int    `json:"channels"`
	// FirstAiringAt and LastAiringAt bracket the window's airings of the item.
	FirstAiringAt *int64 `json:"first_airing_at"`
	LastAiringAt  *int64 `json:"last_airing_at"`
}

// Summary reads the published digest for one item. An item with no row in
// catalog_coverage never airs, and reads as zeroes.
func Summary(ctx context.Context, db storage.DB, tenantID, itemID string) (ItemSummary, error) {
	var out ItemSummary
	type row struct {
		Airings      int
		NextAiringAt *int64
		Channels     int
	}
	var rows []row
	if err := db.Query(ctx, &rows,
		"SELECT airings, next_airing_at, channels FROM catalog_coverage WHERE tenant_id = ? AND catalog_item_id = ?",
		tenantID, itemID); err != nil {
		return out, err
	}
	if len(rows) > 0 {
		out.Airings = rows[0].Airings
		out.NextAiringAt = rows[0].NextAiringAt
		out.Channels = rows[0].Channels
	}
	type bounds struct {
		FirstAiringAt *int64
		LastAiringAt  *int64
	}
	var b []bounds
	if err := db.Query(ctx, &b,
		"SELECT MIN(start_at) AS first_airing_at, MAX(start_at) AS last_airing_at FROM epg_entry WHERE tenant_id = ? AND catalog_item_id = ?",
		tenantID, itemID); err != nil {
		return out, err
	}
	if len(b) > 0 {
		out.FirstAiringAt = b[0].FirstAiringAt
		out.LastAiringAt = b[0].LastAiringAt
	}
	return out, nil
}
