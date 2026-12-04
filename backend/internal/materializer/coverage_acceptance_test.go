package materializer

import (
	"context"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
)

// TestCoverageAgreesWithTheGrid is the acceptance criterion of issue #142 phase
// 2 on a real materialization: the coverage of a series must report the episodes
// the guide actually holds, and when the walk has already wrapped, the "shown
// by" date must be the cycle boundary the materializer wrote — not an estimate
// dressed as a fact.
func TestCoverageAgreesWithTheGrid(t *testing.T) {
	f := newFixture(t)
	// Six 25-minute episodes in a 2-hour slot, two per visit: the walk needs
	// three visits to go round, and the window holds enough visits for the wrap.
	for i := 1; i <= 6; i++ {
		f.createEpisode(t, "e"+string(rune('0'+i)), "Show", 1, i, 25*60*1000)
	}
	f.createChannel(t, "chan1", "UTC")
	f.createBlock(t, "blk")
	f.addSeriesBlockItemWithAmount(t, "sbi", "blk", 0, `{"mode":"count","count":2}`)
	f.createSchedule(t, "sched1")
	f.assignChannelSchedule(t, "chan1", "sched1")
	f.createWeeklyScheduleItem(t, "w1", "sched1", "blk", 0, "00:00")
	f.setScheduleItemDuration(t, "w1", 120)

	ctx := context.Background()
	mat := New(f.db, 30*24*time.Hour)
	if err := mat.Run(ctx); err != nil {
		t.Fatalf("Run: %v", err)
	}

	// What the grid holds, straight from the database: the truth the answer has
	// to agree with.
	var rows []struct {
		Episodes      int
		FirstCycleOne *int64
	}
	if err := f.db.Query(ctx, &rows,
		`SELECT COUNT(DISTINCT catalog_item_id) AS episodes,
		        MIN(CASE WHEN series_cycle = 1 THEN start_at END) AS first_cycle_one
FROM epg_entry WHERE tenant_id = ? AND channel_id = 'chan1' AND source_block_item_id = 'sbi'`, f.tenantID); err != nil {
		t.Fatalf("read the grid: %v", err)
	}
	// The highest cycle the grid holds and how many episodes it has in it: the
	// walk's last cycle is the one in progress, and how many of its episodes are
	// already written depends on where the window ends, which the clock decides.
	// Comparing against a fixed number made this test pass or fail with the hour
	// it ran at, so what it asserts is agreement with the grid (issue #162's
	// follow-up — the same class of defect as the MCP end-to-end test).
	var cycles []struct {
		Cycle    int
		Episodes int
	}
	if err := f.db.Query(ctx, &cycles,
		`SELECT series_cycle AS cycle, COUNT(DISTINCT catalog_item_id) AS episodes
FROM epg_entry
WHERE tenant_id = ? AND channel_id = 'chan1' AND source_block_item_id = 'sbi' AND series_cycle IS NOT NULL
GROUP BY series_cycle ORDER BY series_cycle DESC LIMIT 1`, f.tenantID); err != nil {
		t.Fatalf("read the cycles: %v", err)
	}
	if len(cycles) == 0 {
		t.Skip("the grid holds no cycle yet; nothing to compare the count with")
	}
	if len(rows) == 0 {
		t.Fatal("no rows in the grid")
	}
	grid := rows[0]

	out, err := coverage.LoadSeries(ctx, f.db, f.tenantID, f.sourceID, "", "Show", time.Now().UnixMilli())
	if err != nil {
		t.Fatalf("LoadSeries: %v", err)
	}
	if out.EpisodeCount != 6 {
		t.Errorf("episode count = %d, want the six episodes", out.EpisodeCount)
	}
	if out.EpisodesAiring != grid.Episodes {
		t.Errorf("episodes_airing = %d, the grid holds %d", out.EpisodesAiring, grid.Episodes)
	}
	if grid.FirstCycleOne == nil {
		t.Skip("the window did not reach the second cycle; nothing to compare the wrap with")
	}
	if len(out.Occurrences) == 0 {
		t.Fatal("no occurrence reported, but the grid has airings of a series block item")
	}
	o := out.Occurrences[0]
	if o.ShownBySource != coverage.ShownByGrid {
		t.Fatalf("shown_by_source = %q, want %q (cycle 1 is in the window)", o.ShownBySource, coverage.ShownByGrid)
	}
	if o.ShownBy == nil || *o.ShownBy != *grid.FirstCycleOne {
		t.Fatalf("shown_by = %v, want the cycle 1 boundary the materializer wrote (%d)", o.ShownBy, *grid.FirstCycleOne)
	}
	if o.Cycle != cycles[0].Cycle {
		t.Errorf("cycle = %d, the grid's highest is %d", o.Cycle, cycles[0].Cycle)
	}
	if o.EpisodesInCycle != cycles[0].Episodes {
		t.Errorf("episodes in the current cycle = %d, the grid holds %d in cycle %d",
			o.EpisodesInCycle, cycles[0].Episodes, cycles[0].Cycle)
	}
}
