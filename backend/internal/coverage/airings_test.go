package coverage

import (
	"context"
	"strings"
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// airingsDB is digestDB plus the authoring an airing has to resolve: a block, a
// series block item, a schedule, its item and the channel's assignment.
func airingsDB(t *testing.T) *storage.SQLite {
	t.Helper()
	db := digestDB(t)
	for _, q := range []string{
		`INSERT INTO block (id, tenant_id, name, created_at, updated_at) VALUES ('b1', 't', 'Morning', 1, 1)`,
		`INSERT INTO block_item (id, block_id, position, item_type, spec) VALUES ('bi1', 'b1', 0, 'series', '{"media_source_id":"ms","series_external_id":"show"}')`,
		`INSERT INTO schedule (id, tenant_id, name, created_at, updated_at) VALUES ('s1', 't', 'Weekday', 1, 1)`,
		`INSERT INTO schedule_item (id, tenant_id, schedule_id, block_id, recurrence_type, days_of_week, start_time_local, active, created_at, updated_at)
		 VALUES ('si1', 't', 's1', 'b1', 'weekly', '1', '06:00', 1, 1, 1)`,
		`UPDATE channel SET schedule_id = 's1' WHERE id = 'ch1'`,
	} {
		if err := db.Exec(context.Background(), q); err != nil {
			t.Fatalf("seed authoring: %v", err)
		}
	}
	// Two episodes of the series, with the bookkeeping a series block item
	// writes: the block item, the cycle and the rotation cursor.
	for i, v := range []struct {
		id    string
		start int64
	}{
		{"a1", 1_000_000},
		{"a2", 2_300_000},
	} {
		if err := db.Exec(context.Background(),
			`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at,
			                        source_schedule_item_id, source_block_item_id, series_cycle, series_round, rotation_next, generated_at)
			 VALUES (?, 't', 'ch1', 'program', 'ep1', ?, ?, 'si1', 'bi1', 0, 0, ?, 1)`,
			v.id, v.start, v.start+1_300_000, i+1); err != nil {
			t.Fatalf("seed series airing %s: %v", v.id, err)
		}
	}
	return db
}

func TestItemAiringsResolvesTheAuthoring(t *testing.T) {
	db := airingsDB(t)
	ctx := context.Background()
	airing(t, db, "a3", "ch2", "ep1", 9_000_000)

	rows, total, err := ItemAirings(ctx, db, AiringFilter{TenantID: "t", ItemID: "ep1", Limit: 50})
	if err != nil {
		t.Fatalf("ItemAirings: %v", err)
	}
	if total != 3 || len(rows) != 3 {
		t.Fatalf("total = %d, rows = %d, want 3 of each", total, len(rows))
	}
	first := rows[0]
	if first.Channel.Name != "One" || first.Channel.Number != 1 {
		t.Errorf("channel = %+v, want One/1", first.Channel)
	}
	if first.BlockID == nil || *first.BlockID != "b1" || first.BlockName == nil || *first.BlockName != "Morning" {
		t.Errorf("block = %v/%v, want b1/Morning", first.BlockID, first.BlockName)
	}
	if first.BlockItemID == nil || *first.BlockItemID != "bi1" {
		t.Errorf("block item = %v, want bi1", first.BlockItemID)
	}
	if first.ScheduleItemID == nil || *first.ScheduleItemID != "si1" {
		t.Errorf("schedule item = %v, want si1", first.ScheduleItemID)
	}
	if first.SeriesCycle == nil || *first.SeriesCycle != 0 || first.SeriesRound == nil || *first.SeriesRound != 0 {
		t.Errorf("cycle/round = %v/%v, want 0/0", first.SeriesCycle, first.SeriesRound)
	}
	if first.RotationNext == nil || *first.RotationNext != 1 {
		t.Errorf("rotation_next = %v, want 1", first.RotationNext)
	}
	// The bare entry on the other channel has no authoring behind it, and the
	// answer says so instead of inventing one.
	last := rows[2]
	if last.Channel.Name != "Two" || last.BlockID != nil || last.ScheduleItemID != nil {
		t.Errorf("fallback entry reported %+v", last)
	}
}

func TestItemAiringsFiltersAndCountsWhatItShows(t *testing.T) {
	db := airingsDB(t)
	ctx := context.Background()

	rows, total, err := ItemAirings(ctx, db, AiringFilter{TenantID: "t", ItemID: "ep1", ChannelID: "ch2", Limit: 50})
	if err != nil {
		t.Fatalf("ItemAirings: %v", err)
	}
	if total != 0 || len(rows) != 0 {
		t.Fatalf("channel=ch2 returned %d airings (total %d), want none: the series airs on ch1", len(rows), total)
	}
	rows, total, err = ItemAirings(ctx, db, AiringFilter{TenantID: "t", ItemID: "ep1", Kind: "tail", Limit: 50})
	if err != nil {
		t.Fatalf("ItemAirings kind: %v", err)
	}
	if total != 0 || len(rows) != 0 {
		t.Fatalf("kind=tail returned %d airings, want none", len(rows))
	}
	if _, _, err := ItemAirings(ctx, db, AiringFilter{TenantID: "t", ItemID: "ep1", Kind: "nonsense", Limit: 50}); err == nil {
		t.Fatal("an unknown kind was accepted")
	}
	rows, total, err = ItemAirings(ctx, db, AiringFilter{TenantID: "t", ItemID: "ep1", Limit: 1, Offset: 1})
	if err != nil {
		t.Fatalf("ItemAirings page: %v", err)
	}
	if len(rows) != 1 || rows[0].ID != "a2" {
		t.Fatalf("offset page = %+v, want a2 alone", rows)
	}
	if total != 2 {
		t.Errorf("total = %d, want the whole set (2), not the page", total)
	}
}

func TestItemAiringsReadsTheWindowByItem(t *testing.T) {
	db := airingsDB(t)
	f := AiringFilter{TenantID: "t", ItemID: "ep1", Limit: 50}
	query, args := f.where(airingsSQL, []any{f.TenantID, f.ItemID})
	query += " ORDER BY e.start_at LIMIT ? OFFSET ?"

	plan := planOf(t, db, query, append(args, f.Limit, f.Offset)...)
	if !strings.Contains(plan, "idx_epg_entry_catalog_item") {
		t.Fatalf("the airings lookup does not use the catalogue index:\n%s", plan)
	}
	for _, bad := range []string{"TEMP B-TREE", "SCAN epg_entry"} {
		if strings.Contains(plan, bad) {
			t.Fatalf("the airings lookup needs %s, so it reads the window instead of the item:\n%s", bad, plan)
		}
	}
}

func TestSummaryReadsTheDigest(t *testing.T) {
	db := airingsDB(t)
	ctx := context.Background()
	if err := Refresh(ctx, db, "t", 0); err != nil {
		t.Fatalf("Refresh: %v", err)
	}
	s, err := Summary(ctx, db, "t", "ep1")
	if err != nil {
		t.Fatalf("Summary: %v", err)
	}
	if s.Airings != 2 || s.Channels != 1 {
		t.Errorf("summary = %+v, want 2 airings on 1 channel", s)
	}
	if s.FirstAiringAt == nil || *s.FirstAiringAt != 1_000_000 {
		t.Errorf("first airing = %v, want 1000000", s.FirstAiringAt)
	}
	if s.LastAiringAt == nil || *s.LastAiringAt != 2_300_000 {
		t.Errorf("last airing = %v, want 2300000", s.LastAiringAt)
	}
	// An item that never airs reads as zeroes, not as an error.
	empty, err := Summary(ctx, db, "t", "mv1")
	if err != nil {
		t.Fatalf("Summary of an item that never airs: %v", err)
	}
	if empty.Airings != 0 || empty.NextAiringAt != nil || empty.FirstAiringAt != nil {
		t.Errorf("summary of an unscheduled item = %+v, want zeroes", empty)
	}
}

// planOf is the EXPLAIN QUERY PLAN of a statement, one line per step.
func planOf(t *testing.T, db storage.DB, query string, args ...any) string {
	t.Helper()
	var rows []struct {
		Detail string
	}
	if err := db.Query(context.Background(), &rows, "EXPLAIN QUERY PLAN "+query, args...); err != nil {
		t.Fatalf("EXPLAIN: %v", err)
	}
	var b strings.Builder
	for _, r := range rows {
		b.WriteString(r.Detail)
		b.WriteByte('\n')
	}
	return b.String()
}
