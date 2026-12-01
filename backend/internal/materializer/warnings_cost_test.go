package materializer

import (
	"context"
	"fmt"
	"testing"
	"time"
)

// warningsCostFixture builds the shape that made GET /channels/{id}/epg-warnings
// slow in production (issue #135): two blocks, eight budgeted series items, one
// 240-minute weekly item and one continuous item that walks 24/7.
func warningsCostFixture(t *testing.T) *testFixture {
	t.Helper()
	f := newFixture(t)
	for i := 1; i <= 8; i++ {
		f.createEpisode(t, fmt.Sprintf("s%d", i), "Show", 1, i, 25*60*1000)
	}
	f.createCatalogItem(t, "bumper", 2*60*1000)
	f.createChannel(t, "chan1", "UTC")
	f.createBlock(t, "night")
	for i := 0; i < 8; i++ {
		f.addSeriesBlockItemWithAmount(t, fmt.Sprintf("sbi%d", i), "night", i, `{"mode":"duration","minutes":30}`)
	}
	f.createBlock(t, "rot")
	f.addBlockItem(t, "bi-rot", "rot", 0, "bumper")
	f.createFillerPool(t, "pool1")
	f.addFillerPoolItem(t, "fpi1", "pool1", "bumper")
	f.createFillerRule(t, "fr1", "block", "rot", "preroll", "pool1", "sequential")
	f.createSchedule(t, "sched1")
	f.assignChannelSchedule(t, "chan1", "sched1")
	f.createWeeklyScheduleItem(t, "w1", "sched1", "night", 0, "21:00")
	f.setScheduleItemDuration(t, "w1", 240)
	f.createContinuousScheduleItem(t, "cont", "sched1", "rot")
	return f
}

// TestWarningsCostsAboutAsMuchAsThePreview is the budget from issue #135: the
// warnings call loads the channel and expands it once, exactly like the
// preview, so it must not cost several times what the preview costs. It fails
// on the regression that made it 16x: a catalog query whose ORDER BY sends the
// planner to a full scan of the tenant (see series.AllEpisodes).
//
// The comparison is relative because absolute times belong to the machine; the
// floor keeps a fast machine (both calls around a millisecond) from turning
// scheduling noise into a failure.
func TestWarningsCostsAboutAsMuchAsThePreview(t *testing.T) {
	if testing.Short() {
		t.Skip("timing test")
	}
	f := warningsCostFixture(t)
	ctx := context.Background()
	mat := New(f.db, 48*time.Hour)
	ch := channelByID(t, f, "chan1")

	// Warm up: the first call pays for the file and the page cache of whichever
	// store is under it, which is not what this test is about.
	if _, _, err := mat.PreviewResetWithWarnings(ctx, f.tenantID, ch, 0, 0); err != nil {
		t.Fatal(err)
	}
	mat.warnings.dropAll()
	if _, err := mat.Warnings(ctx, f.tenantID, ch); err != nil {
		t.Fatal(err)
	}

	start := time.Now()
	if _, _, err := mat.PreviewResetWithWarnings(ctx, f.tenantID, ch, 0, 0); err != nil {
		t.Fatal(err)
	}
	preview := time.Since(start)

	mat.warnings.dropAll()
	start = time.Now()
	if _, err := mat.Warnings(ctx, f.tenantID, ch); err != nil {
		t.Fatal(err)
	}
	warnings := time.Since(start)

	budget := 3 * preview
	if budget < 50*time.Millisecond {
		budget = 50 * time.Millisecond
	}
	if warnings > budget {
		t.Fatalf("warnings took %s, preview took %s: more than 3x the preview (budget %s)", warnings, preview, budget)
	}
	t.Logf("preview %s, warnings %s", preview, warnings)
}
