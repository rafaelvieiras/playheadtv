package materializer

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// TestBudgetFindings_OneWarningPerItemWithTheWorstCase pins the collector the
// warning path reads (issue #132): the same block item is seen once per
// occurrence of the expanded week, and it must produce one warning that names
// the worst thing the budget did, not one warning per occurrence.
func TestBudgetFindings_OneWarningPerItemWithTheWorstCase(t *testing.T) {
	f := newBudgetFindings()
	f.squeeze("sbi", 30*time.Minute, 1)
	f.squeeze("sbi", 30*time.Minute, 3)
	f.drop("unit", 30*time.Minute)
	f.slip("unit", 30*time.Minute, 20*time.Second)
	f.slip("unit", 30*time.Minute, 41*time.Second)

	blockOf := map[string]string{"sbi": "blk", "unit": "blk"}
	got := f.warnings(blockOf)
	if len(got) != 2 {
		t.Fatalf("%d warnings, want one per block item: %+v", len(got), got)
	}
	if got[0].Kind != WarningBudgetFit || got[0].BlockID != "blk" || got[0].BlockItemID != "sbi" {
		t.Fatalf("first warning = %+v", got[0])
	}
	// The worst case is the one reported: 3 midrolls, not the first visit's 1.
	// The item that lost its episode says so, and the episode is not aired
	// shorter than authored any more (issue #162).
	for _, want := range []string{"3 midroll(s) are skipped", "30-minute budget"} {
		if !strings.Contains(got[0].Message, want) {
			t.Errorf("squeeze message %q does not say %q", got[0].Message, want)
		}
	}
	if strings.Contains(got[0].Message, "grid slips") {
		t.Errorf("a squeezed episode does not slip the grid: %q", got[0].Message)
	}
	if !strings.Contains(got[1].Message, "does not air") || !strings.Contains(got[1].Message, "filler covers that budget") {
		t.Errorf("second message = %q, want the dropped episode to be named", got[1].Message)
	}
	if !strings.Contains(got[1].Message, "the grid slips 41 s") {
		t.Errorf("second message = %q, want the worst slip of 41 s", got[1].Message)
	}

	// The sink is optional everywhere it is used: a normal run passes nil and
	// must not care.
	var off *budgetFindings
	off.squeeze("sbi", time.Minute, 1)
	off.drop("sbi", time.Minute)
	off.slip("sbi", time.Minute, time.Second)
	if w := off.warnings(blockOf); len(w) != 0 {
		t.Fatalf("a disabled collector produced %+v", w)
	}
}

// budgetGridInput is the deployed shape one more time (issue #132): eight
// duration items, each with one episode of epLen and a 30-minute budget, in a
// four-hour weekly strand with a midroll rule and a tail rule.
func budgetGridInput(epLen int64, names []string) channelInput {
	runs := map[string]*seriesRun{}
	var items []domain.BlockItem
	for _, n := range names {
		runs["s"+n] = seriesWalk(n, 7, epLen, amtDuration(30))
		items = append(items, seriesBI("s"+n, "blk"))
	}
	slot := domain.ScheduleItem{
		ID: "night", BlockID: "blk", Recurrence: domain.RecurrenceWeekly,
		DaysOfWeek: domain.Weekdays{0, 1, 2, 3, 4, 5, 6}, StartTimeLocal: strPtr("21:00"),
		DurationMinutes: intPtr(240), Active: true,
	}
	return channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{slot},
		BlockItems:    map[string][]domain.BlockItem{"blk": items},
		FillerRules:   []domain.FillerRule{budgetTail("blk"), midrollRule("blk", "short")},
		PoolItems:     map[string][]domain.FillerPoolItem{"bumpers": tailPool["bumpers"], "short": shortBreakPool["short"]},
		CatalogDuration: map[string]int64{
			"bumper1": 2 * 60 * 1000, "bumper2": 4 * 60 * 1000,
		},
		CutPlanner: FixedCuts(7*60*1000, 12*60*1000, 19*60*1000),
		Series:     runs,
	}
}

// TestAmountDuration_SqueezeReachesTheChannelWarnings is the author-facing half
// of issue #132: the guide holding still while the log says "3 midrolls are
// skipped" is not enough, so the same facts have to reach
// GET /channels/{id}/epg-warnings.
func TestAmountDuration_SqueezeReachesTheChannelWarnings(t *testing.T) {
	names := []string{"a", "b", "c", "d", "e", "f", "g", "h"}
	in := budgetGridInput(25*60*1000, names)
	findings := newBudgetFindings()
	in.Budget = findings

	from := time.Date(2026, 9, 28, 0, 0, 0, 0, time.UTC) // a Monday
	expandChannel(in, from, from, from.AddDate(0, 0, 7), newSelectionState())

	got := findings.warnings(in.blockOfBlockItem())
	if len(got) != len(names) {
		t.Fatalf("%d warnings, want one per block item: %+v", len(got), got)
	}
	for i, w := range got {
		if w.Kind != WarningBudgetFit {
			t.Errorf("warning %d kind = %q", i, w.Kind)
		}
		if w.BlockID != "blk" || w.BlockItemID != "s"+names[i] {
			t.Errorf("warning %d points at %s/%s", i, w.BlockID, w.BlockItemID)
		}
		if !strings.Contains(w.Message, "midroll(s) are skipped") {
			t.Errorf("warning %d does not name the skipped breaks: %q", i, w.Message)
		}
		if strings.Contains(w.Message, "cut") {
			t.Errorf("warning %d says the episode was cut, but every one of them fit whole: %q", i, w.Message)
		}
	}
}

// TestAmountDuration_NoEntryCrossesAGridBoundary is the invariant the whole
// duration amount exists for (issue #132): whatever the budget did to the
// programmes inside, nothing airs across a grid boundary. A future change that
// reintroduces a tolerated overrun in a manual block fails here instead of in
// production, where it shows up as a drifting grid.
func TestAmountDuration_NoEntryCrossesAGridBoundary(t *testing.T) {
	cases := []struct {
		name  string
		epLen int64
	}{
		// The deployed shape: 25 minutes plus three midrolls does not fit the
		// budget and the breaks give way.
		{"midrollsGiveWay", 25 * 60 * 1000},
		// Ten minutes longer than the whole budget: the first airing is cut.
		{"episodeIsCut", 40 * 60 * 1000},
	}
	names := []string{"a", "b", "c", "d", "e", "f", "g", "h"}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			in := budgetGridInput(tc.epLen, names)
			from := time.Date(2026, 9, 28, 0, 0, 0, 0, time.UTC) // a Monday
			entries := expandChannel(in, from, from, from.AddDate(0, 0, 7), newSelectionState())
			// Any boundary on the 30-minute grid that starts at 21:00.
			boundaryAfter := func(ms int64) int64 {
				start := time.Date(2026, 9, 28, 21, 0, 0, 0, time.UTC)
				grid := time.Duration(30) * time.Minute
				off := time.UnixMilli(ms).Sub(start)
				// The first boundary strictly after the entry's start: an entry
				// that begins on a boundary may use its whole cell.
				steps := off/grid + 1
				return start.Add(steps * grid).UnixMilli()
			}
			checked := 0
			for _, e := range entries {
				if e.StartAt < time.Date(2026, 9, 28, 21, 0, 0, 0, time.UTC).UnixMilli() {
					continue
				}
				if limit := boundaryAfter(e.StartAt); e.EndAt > limit {
					t.Fatalf("entry %s (%s, %s) ends at +%d s, past the grid boundary at +%d s",
						e.ID, e.Kind, time.UnixMilli(e.StartAt).Format("15:04:05"),
						(e.EndAt-time.UnixMilli(e.StartAt).UnixMilli())/1000, (limit-e.StartAt)/1000)
				}
				checked++
			}
			if checked < len(names)*7 {
				t.Fatalf("%d entries checked, want at least %d", checked, len(names)*7)
			}
		})
	}
}

// TestWarnings_BudgetSqueezeIsReportedOnTheChannel walks the same facts through
// the database path the API uses, so the wiring (sink armed by Warnings, block
// id resolved from the block item) is covered end to end.
func TestWarnings_BudgetSqueezeIsReportedOnTheChannel(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	// One 40-minute episode against a 30-minute budget: it does not fit even
	// without its breaks, so it does not air and the filler covers the budget
	// (issue #162 — the ten minutes that used to be cut off no longer air).
	for i := 1; i <= 3; i++ {
		f.createEpisode(t, fmt.Sprintf("s%d", i), "Show", 1, i, 40*60*1000)
	}
	f.createChannel(t, "chan1", "UTC")
	f.createBlock(t, "blk")
	f.addSeriesBlockItemWithAmount(t, "sbi", "blk", 0, `{"mode":"duration","minutes":30}`)
	f.createSchedule(t, "sched1")
	f.assignChannelSchedule(t, "chan1", "sched1")
	f.createWeeklyScheduleItem(t, "w1", "sched1", "blk", 0, "21:00")
	f.setScheduleItemDuration(t, "w1", 240)

	// A week of window, so the preview reaches the weekly 21:00 occurrence
	// wherever "now" falls.
	mat := New(f.db, 7*24*time.Hour)
	var ch domain.Channel
	if err := f.db.Query(ctx, &ch, "SELECT "+channelColumns+" FROM channel WHERE id = 'chan1'"); err != nil {
		t.Fatal(err)
	}
	warnings, err := mat.Warnings(ctx, f.tenantID, ch)
	if err != nil {
		t.Fatal(err)
	}
	var budget []Warning
	for _, w := range warnings {
		if w.Kind == WarningBudgetFit {
			budget = append(budget, w)
		}
	}
	if len(budget) != 1 {
		t.Fatalf("%d budget warnings, want one for the item: %+v", len(budget), warnings)
	}
	w := budget[0]
	if w.BlockID != "blk" || w.BlockItemID != "sbi" {
		t.Fatalf("warning points at %s/%s, want blk/sbi", w.BlockID, w.BlockItemID)
	}
	if !strings.Contains(w.Message, "it does not air") || !strings.Contains(w.Message, "filler covers that budget") {
		t.Errorf("message = %q, want it to say the episode does not air and the filler covers the budget", w.Message)
	}

	// The preview carries it too: an author sees the problem before resetting
	// the grid, which is where the choice of budget is made.
	_, preview, err := mat.PreviewResetWithWarnings(ctx, f.tenantID, ch, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, pw := range preview {
		if pw.Kind == WarningBudgetFit && pw.BlockItemID == "sbi" {
			found = true
		}
	}
	if !found {
		t.Fatalf("preview warnings = %+v, want the budget warning", preview)
	}
}

// The pass publishes the budget findings too (issues #132 + #140): the run is
// what an operator's read serves, so a squeeze the run performed has to be in
// the list it publishes, not only in the one computed on demand.
func TestTheRunPublishesTheBudgetFindings(t *testing.T) {
	f, _, mat := warningsFixture(t)
	ctx := context.Background()
	ch := channelByID(t, f, "chan1")
	if err := mat.ResetChannel(ctx, f.tenantID, ch); err != nil {
		t.Fatal(err)
	}
	published, err := mat.Warnings(ctx, f.tenantID, ch)
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, w := range published {
		if w.Kind == WarningBudgetFit && w.BlockItemID == "sbi" {
			found = true
		}
	}
	if !found {
		t.Fatalf("the published list lost the budget finding: %+v", published)
	}
}
