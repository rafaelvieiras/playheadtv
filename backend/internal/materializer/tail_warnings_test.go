package materializer

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// tailShape builds the case issue #108 was written from: one 100-minute slot of
// two whole programmes (40 and 35 minutes) and a tail rule over a pool of
// short bumpers. The next slot belongs to another block, so the leftover is
// closed by a real boundary instead of running to the end of the window.
func tailShape(dynamic bool, poolDurations ...int64) channelInput {
	next := t0.Add(100 * time.Minute)
	items := []domain.FillerPoolItem{}
	durations := map[string]int64{"p40": 40 * minMs, "p35": 35 * minMs, "p100": 100 * minMs}
	for i, d := range poolDurations {
		id := string(rune('a' + i))
		durations[id] = d
		items = append(items, domain.FillerPoolItem{ID: "x" + id, FillerPoolID: "tailpool", CatalogItemID: id, Weight: 1})
	}
	return channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{
			{ID: "s1", BlockID: "blk", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(t0.UnixMilli()), Active: true},
			{ID: "s2", BlockID: "blk2", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(next.UnixMilli()), Active: true},
		},
		BlockItems: map[string][]domain.BlockItem{
			"blk": {
				{ID: "b0", BlockID: "blk", Position: 0, CatalogItemID: "p40"},
				{ID: "b1", BlockID: "blk", Position: 1, CatalogItemID: "p35"},
			},
			"blk2": {{ID: "b2", BlockID: "blk2", Position: 0, CatalogItemID: "p100"}},
		},
		CatalogDuration: durations,
		DynamicBlockIDs: map[string]bool{"blk": dynamic},
		PoolItems:       map[string][]domain.FillerPoolItem{"tailpool": items},
		FillerRules:     []domain.FillerRule{tailRule(1)},
	}
}

// collectTailRuns expands the input and returns what the tail collector saw.
func collectTailRuns(in channelInput) []tailRun {
	sinks := newWarningSinks()
	sinks.arm(&in)
	expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState())
	return sinks.tailRuns
}

func TestExpand_RecordsTheStretchTheTailFillerCovers(t *testing.T) {
	// 40+35 of a 100-minute slot leaves 25 minutes: five one-minute bumpers,
	// the run the issue reports as "the channel turns into a loop of idents".
	// Both the dynamic block and the manual one reach the boundary the same way.
	for _, tc := range []struct {
		name    string
		dynamic bool
	}{
		{"dynamic block", true},
		{"manual block", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			runs := collectTailRuns(tailShape(tc.dynamic, 5*minMs, 5*minMs, 5*minMs, 5*minMs, 5*minMs))
			if len(runs) != 1 {
				t.Fatalf("got %d tail runs (%+v), want 1", len(runs), runs)
			}
			if runs[0].BlockID != "blk" || runs[0].Length != 25*time.Minute || runs[0].Items != 5 {
				t.Fatalf("got %+v, want 25 min of blk covered by 5 items", runs[0])
			}
		})
	}
}

func TestExpand_DoesNotRecordATailRunUnderTheThreshold(t *testing.T) {
	// 40+35 of a 79-minute slot leaves 4 minutes, under tailRunMin: a break
	// between programmes, not a run worth a warning.
	in := tailShape(true, minMs, minMs, minMs, minMs)
	in.ScheduleItems[1].StartAt = int64Ptr(t0.Add(79 * time.Minute).UnixMilli())
	in.CatalogDuration["p100"] = 79 * minMs
	if runs := collectTailRuns(in); len(runs) != 0 {
		t.Fatalf("got %+v, want no tail run under %s", runs, tailRunMin)
	}
}

func TestExpand_DoesNotRecordATailRunTheFillerCouldNotFill(t *testing.T) {
	// An empty tail pool leaves the residual to unfilled-slot, not to this
	// warning: nothing was covered by filler.
	in := tailShape(true)
	in.PoolItems = nil
	if runs := collectTailRuns(in); len(runs) != 0 {
		t.Fatalf("got %+v, want none", runs)
	}
}

func TestTailRunWarnings_OnePerBlockWithTheLongestRun(t *testing.T) {
	ws := tailRunWarnings([]tailRun{
		{BlockID: "blk", Length: 9 * time.Minute, Items: 18},
		{BlockID: "blk", Length: 22 * time.Minute, Items: 44},
		{BlockID: "other", Length: 6 * time.Minute, Items: 3},
	})
	if len(ws) != 2 {
		t.Fatalf("got %d warnings (%+v), want one per block", len(ws), ws)
	}
	if ws[0].Kind != WarningTailFiller || ws[0].BlockID != "blk" {
		t.Fatalf("got %+v", ws[0])
	}
	for _, want := range []string{"22.0 min", "44 filler items", "2 slots"} {
		if !strings.Contains(ws[0].Message, want) {
			t.Errorf("message does not say %q: %q", want, ws[0].Message)
		}
	}
	if !strings.Contains(ws[1].Message, "1 slot") {
		t.Errorf("a single slot is not named: %q", ws[1].Message)
	}
}

// TestTheRunPublishesTheStretchTheTailFilled: the warning reaches the operator
// through the same published list as the others (#140), so the web UI and the
// MCP tool see it without a second expansion.
func TestTheRunPublishesTheStretchTheTailFilled(t *testing.T) {
	f, _, mat := warningsFixture(t)
	ctx := context.Background()
	// A 25-minute programme once in a 60-minute slot, and a tail pool of
	// 5-minute items: 35 minutes of filler, every night.
	f.createCatalogItem(t, "movie1", 25*60*1000)
	f.createCatalogItem(t, "bumper", 5*60*1000)
	f.createBlock(t, "blk2")
	f.addBlockItem(t, "bi2", "blk2", 0, "movie1")
	f.createFillerPool(t, "pool1")
	f.addFillerPoolItem(t, "pi1", "pool1", "bumper")
	f.createFillerRule(t, "rule1", "block", "blk2", "tail", "pool1", "sequential")
	f.createMultiDayScheduleItem(t, "w2", "sched1", "blk2", domain.Weekdays{0, 1, 2, 3, 4, 5, 6}, "03:00")
	f.setScheduleItemDuration(t, "w2", 60)

	ch := channelByID(t, f, "chan1")
	if err := mat.ResetChannel(ctx, f.tenantID, ch); err != nil {
		t.Fatal(err)
	}
	served, err := mat.Warnings(ctx, f.tenantID, ch)
	if err != nil {
		t.Fatal(err)
	}
	for _, w := range served {
		if w.Kind == WarningTailFiller && w.BlockID == "blk2" {
			if !strings.Contains(w.Message, "35.0 min") || !strings.Contains(w.Message, "7 filler items") {
				t.Fatalf("message does not describe the run: %q", w.Message)
			}
			return
		}
	}
	t.Fatalf("no %s warning for blk2: %+v", WarningTailFiller, served)
}

// TestTheRunPublishesTheCoverageDigest: the listings of issue #142 read a digest
// of the guide, and the run that writes the guide is the only thing that can
// change it, so the run publishes it. The check is the item that airs and the item
// that does not: one has a digest row, the other must not.
func TestTheRunPublishesTheCoverageDigest(t *testing.T) {
	f, _, mat := warningsFixture(t)
	ctx := context.Background()
	f.createCatalogItem(t, "movie1", 25*60*1000)
	f.createCatalogItem(t, "movie2", 25*60*1000)
	f.createBlock(t, "blk2")
	f.addBlockItem(t, "bi2", "blk2", 0, "movie1")
	f.createMultiDayScheduleItem(t, "w2", "sched1", "blk2", domain.Weekdays{0, 1, 2, 3, 4, 5, 6}, "03:00")
	f.setScheduleItemDuration(t, "w2", 60)

	if err := mat.ResetChannel(ctx, f.tenantID, channelByID(t, f, "chan1")); err != nil {
		t.Fatal(err)
	}

	var aired []struct {
		CatalogItemID string
		Airings       int64
		Channels      int64
	}
	if err := f.db.Query(ctx, &aired,
		`SELECT catalog_item_id, airings, channels FROM catalog_coverage WHERE tenant_id = ? ORDER BY catalog_item_id`,
		f.tenantID); err != nil {
		t.Fatalf("read digest: %v", err)
	}
	byID := make(map[string]int64, len(aired))
	for _, r := range aired {
		byID[r.CatalogItemID] = r.Airings
		if r.Channels != 1 {
			t.Errorf("%s airs on %d channels, want 1", r.CatalogItemID, r.Channels)
		}
	}
	if byID["movie1"] == 0 {
		t.Errorf("the scheduled movie has no digest row: %+v", aired)
	}
	if _, ok := byID["movie2"]; ok {
		t.Errorf("the movie that never airs has a digest row: %+v", aired)
	}

	// The catalogue still holds the movie that never airs, and the digest does not.
	var missing []string
	if err := f.db.Query(ctx, &missing, `SELECT id FROM catalog_item WHERE id = 'movie2'`); err != nil {
		t.Fatalf("read catalogue: %v", err)
	}
	if len(missing) != 1 {
		t.Fatalf("movie2 is not in the catalogue")
	}
}
