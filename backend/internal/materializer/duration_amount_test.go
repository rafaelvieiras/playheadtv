package materializer

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/series"
)

// amtDuration is a time budget per visit (issue #122).
func amtDuration(minutes int) domain.SeriesAmount {
	return domain.SeriesAmount{Mode: domain.AmountDuration, Minutes: minutes}
}

// budgetTail and tailPool give a block the filler that closes a budgeted item:
// 4-minute bumpers, so a 30-minute budget behind a 22-minute episode takes two.
func budgetTail(blockID string) domain.FillerRule {
	return domain.FillerRule{
		ID: "tail-" + blockID, Scope: domain.ScopeBlock, ScopeID: blockID,
		Kind: domain.FillerTail, FillerPoolID: "bumpers", Selection: domain.SelectionSequential,
	}
}

var tailPool = map[string][]domain.FillerPoolItem{
	"bumpers": {
		{ID: "b1", FillerPoolID: "bumpers", CatalogItemID: "bumper1"},
		{ID: "b2", FillerPoolID: "bumpers", CatalogItemID: "bumper2"},
	},
}

// programsByID lists "item@HH:MM" for the program entries only, which is what
// a grid is judged on.
func programsByID(entries []domain.EpgEntry) []string {
	var out []string
	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.CatalogItemID != "news" {
			out = at(out, e)
		}
	}
	return out
}

// assertContinuous proves the entries cover [from, to) with no hole and no
// overlap, in order.
func assertContinuous(t *testing.T, entries []domain.EpgEntry, from, to time.Time) {
	t.Helper()
	cursor := from.UnixMilli()
	for _, e := range entries {
		if e.StartAt < from.UnixMilli() || e.StartAt >= to.UnixMilli() {
			continue
		}
		if e.StartAt != cursor {
			t.Fatalf("gap or overlap at %s: entry %s starts at %s, cursor is %s",
				time.UnixMilli(cursor).UTC().Format("15:04:05"), e.CatalogItemID,
				time.UnixMilli(e.StartAt).UTC().Format("15:04:05"),
				time.UnixMilli(cursor).UTC().Format("15:04:05"))
		}
		cursor = e.EndAt
	}
	if cursor != to.UnixMilli() {
		t.Fatalf("coverage ends at %s, want %s", time.UnixMilli(cursor).UTC().Format("15:04:05"), to.UTC().Format("15:04:05"))
	}
}

// TestAmountDuration_PadsEachItemToItsBudget is the issue's central case: a
// block of budgeted series items is a fixed grid on its own, with the block's
// tail closing each item instead of only the occurrence.
func TestAmountDuration_PadsEachItemToItsBudget(t *testing.T) {
	names := []string{"a", "b", "c"}
	runs := map[string]*seriesRun{}
	var items []domain.BlockItem
	for _, n := range names {
		runs["s"+n] = seriesWalk(n, 4, ep22, amtDuration(30))
		items = append(items, seriesBI("s"+n, "blk"))
	}
	start := time.Date(2026, 9, 30, 21, 0, 0, 0, time.UTC)
	end := start.Add(90 * time.Minute)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{onceItem("slot", "blk", start), onceItem("next", "news", end)},
		BlockItems:    map[string][]domain.BlockItem{"blk": items, "news": {{ID: "n", BlockID: "news", CatalogItemID: "news"}}},
		FillerRules:   []domain.FillerRule{budgetTail("blk")},
		PoolItems:     tailPool,
		CatalogDuration: map[string]int64{
			"bumper1": 4 * 60 * 1000, "bumper2": 4 * 60 * 1000, "news": ep22,
		},
		Series: runs,
	}
	from := time.Date(2026, 9, 30, 0, 0, 0, 0, time.UTC)
	entries := expandChannel(in, from, from, from.Add(48*time.Hour), newSelectionState())

	want := []string{"a01@21:00", "b01@21:30", "c01@22:00"}
	if got := programsByID(entries); !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v", got, want)
	}
	// Each item is its own 30-minute window: 22 minutes of episode plus two
	// 4-minute bumpers, and the next item starts on the half hour.
	assertContinuous(t, entries, start, end)
	for _, e := range entries {
		if e.Kind == domain.EpgTail && e.StartAt < start.UnixMilli() {
			t.Errorf("tail entry before the slot: %+v", e)
		}
	}
	news := 0
	for _, e := range entries {
		if e.CatalogItemID == "news" {
			news++
			if e.StartAt != end.UnixMilli() {
				t.Errorf("news starts at %s, want the slot end", time.UnixMilli(e.StartAt).UTC().Format("15:04"))
			}
		}
	}
	if news == 0 {
		t.Fatal("the occurrence after the block did not air")
	}
}

// A budget is anchored at the visit's own start, not at the slot's: an item
// that begins late still owns its full window.
func TestAmountDuration_MixedWithCountStartsFromWhereTheVisitStarts(t *testing.T) {
	runs := map[string]*seriesRun{
		"sa": seriesWalk("a", 4, ep22, amtCount1),
		"sb": seriesWalk("b", 4, ep22, amtDuration(30)),
		"sc": seriesWalk("c", 4, ep22, amtCount1),
	}
	start := time.Date(2026, 9, 30, 21, 0, 0, 0, time.UTC)
	end := start.Add(2 * time.Hour)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{onceItem("slot", "blk", start), onceItem("next", "news", end)},
		BlockItems: map[string][]domain.BlockItem{
			"blk":  {seriesBI("sa", "blk"), seriesBI("sb", "blk"), seriesBI("sc", "blk")},
			"news": {{ID: "n", BlockID: "news", CatalogItemID: "news"}},
		},
		FillerRules:     []domain.FillerRule{budgetTail("blk")},
		PoolItems:       tailPool,
		CatalogDuration: map[string]int64{"bumper1": 4 * 60 * 1000, "bumper2": 4 * 60 * 1000, "news": ep22},
		Series:          runs,
	}
	from := time.Date(2026, 9, 30, 0, 0, 0, 0, time.UTC)
	entries := expandChannel(in, from, from, from.Add(48*time.Hour), newSelectionState())
	// count 1 of a (22 min) hands over at 21:22; the budget runs to 21:52 and
	// the tail closes 21:44-21:52; c then starts on 21:52, not on the hour.
	want := []string{"a01@21:00", "b01@21:22", "c01@21:52"}
	if got := programsByID(entries); !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v", got, want)
	}
	assertContinuous(t, entries, start, end)
}

// An episode longer than its budget is not aired at all, and the tail filler
// covers the budget: a slip moves every following item, so a 30-minute budget
// that gave a 45-minute show 45 minutes stopped being a grid at all (issue
// #127) — and cutting it at the budget end is the fragment issue #162 retired.
// The grid holds either way; what changed is that no piece of the show airs.
// The warning names the show so whoever authored the block can give it a budget
// that fits its episodes.
func TestAmountDuration_AnEpisodeLongerThanItsBudgetDoesNotAir(t *testing.T) {
	logs := captureLog(t)
	runs := map[string]*seriesRun{
		"sa": seriesWalk("a", 1, 45*60*1000, amtDuration(30)),
		"sb": seriesWalk("b", 4, ep22, amtDuration(30)),
	}
	start := time.Date(2026, 9, 30, 21, 0, 0, 0, time.UTC)
	end := start.Add(2 * time.Hour)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{onceItem("slot", "blk", start), onceItem("next", "news", end)},
		BlockItems: map[string][]domain.BlockItem{
			"blk":  {seriesBI("sa", "blk"), seriesBI("sb", "blk")},
			"news": {{ID: "n", BlockID: "news", CatalogItemID: "news"}},
		},
		FillerRules:     []domain.FillerRule{budgetTail("blk")},
		PoolItems:       tailPool,
		CatalogDuration: map[string]int64{"bumper1": 4 * 60 * 1000, "bumper2": 4 * 60 * 1000, "news": ep22},
		Series:          runs,
	}
	from := time.Date(2026, 9, 30, 0, 0, 0, 0, time.UTC)
	entries := expandChannel(in, from, from, from.Add(48*time.Hour), newSelectionState())
	// a01 never airs: its 45 minutes do not fit a 30-minute budget even with no
	// break, so the filler covers the budget and b01 starts on the half hour.
	want := []string{"b01@21:30"}
	if got := programsByID(entries); !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v", got, want)
	}
	assertContinuous(t, entries, start, end)

	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.CatalogItemID == "a01" {
			t.Fatalf("aired a piece of the overrun episode: %+v", e)
		}
	}
	if !strings.Contains(logs.String(), "so it is not aired and the filler covers the budget") {
		t.Errorf("log = %q, want the warning saying the episode does not air", logs.String())
	}
	// The episode is not spent: it did not air, so the next visit of the block
	// tries it again — that is what makes fixing the budget enough to air it.
	if runs["sa"].played["a01"] {
		t.Errorf("an episode that did not air was counted as aired, so it would never air")
	}
}

// A budget longer than the slot is clamped by the slot: the item does not
// swallow the next occurrence.
func TestAmountDuration_BudgetPastTheSlotIsClampedByIt(t *testing.T) {
	runs := map[string]*seriesRun{"sa": seriesWalk("a", 4, ep22, amtDuration(60))}
	start := time.Date(2026, 9, 30, 21, 0, 0, 0, time.UTC)
	end := start.Add(30 * time.Minute)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{onceItem("slot", "blk", start), onceItem("next", "news", end)},
		BlockItems:    map[string][]domain.BlockItem{"blk": {seriesBI("sa", "blk")}, "news": {{ID: "n", BlockID: "news", CatalogItemID: "news"}}},
		FillerRules:   []domain.FillerRule{budgetTail("blk")},
		PoolItems:     tailPool,
		CatalogDuration: map[string]int64{
			"bumper1": 4 * 60 * 1000, "bumper2": 4 * 60 * 1000, "news": ep22,
		},
		Series: runs,
	}
	from := time.Date(2026, 9, 30, 0, 0, 0, 0, time.UTC)
	entries := expandChannel(in, from, from, from.Add(48*time.Hour), newSelectionState())
	// One 22-minute episode fits the 30-minute slot, the second does not.
	if got, want := programsByID(entries), []string{"a01@21:00"}; !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v", got, want)
	}
	assertContinuous(t, entries, start, end)
}

// An endless walk (a continuous item) keeps the cadence instead of drifting.
func TestAmountDuration_ContinuousWalkKeepsTheGrid(t *testing.T) {
	runs := map[string]*seriesRun{"sa": seriesWalk("a", 8, ep22, amtDuration(30))}
	from := time.Date(2026, 9, 30, 8, 0, 0, 0, time.UTC)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems:  []domain.ScheduleItem{{ID: "cont", BlockID: "blk", Recurrence: domain.RecurrenceContinuous, Active: true}},
		RepeatBlockIDs: map[string]bool{"blk": true},
		BlockItems:     map[string][]domain.BlockItem{"blk": {seriesBI("sa", "blk")}},
		FillerRules:    []domain.FillerRule{budgetTail("blk")},
		PoolItems:      tailPool,
		CatalogDuration: map[string]int64{
			"bumper1": 4 * 60 * 1000, "bumper2": 4 * 60 * 1000,
		},
		Series: runs,
	}
	entries := expandChannel(in, from, from, from.Add(4*time.Hour), newSelectionState())
	want := []string{"a01@08:00", "a02@08:30", "a03@09:00", "a04@09:30", "a05@10:00", "a06@10:30", "a07@11:00", "a08@11:30"}
	if got := programsByID(entries); !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v", got, want)
	}
	assertContinuous(t, entries, from, from.Add(4*time.Hour))
}

// The regression the issue asks for: the same block with count 1 airs the same
// episodes but is not a grid — the budget is what makes the boundaries.
func TestAmountDuration_CountingTheSameItemsHasNoBoundaries(t *testing.T) {
	runs := map[string]*seriesRun{
		"sa": seriesWalk("a", 4, ep22, amtCount1),
		"sb": seriesWalk("b", 4, ep22, amtCount1),
	}
	start := time.Date(2026, 9, 30, 21, 0, 0, 0, time.UTC)
	end := start.Add(2 * time.Hour)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{onceItem("slot", "blk", start), onceItem("next", "news", end)},
		BlockItems: map[string][]domain.BlockItem{
			"blk":  {seriesBI("sa", "blk"), seriesBI("sb", "blk")},
			"news": {{ID: "n", BlockID: "news", CatalogItemID: "news"}},
		},
		FillerRules:     []domain.FillerRule{budgetTail("blk")},
		PoolItems:       tailPool,
		CatalogDuration: map[string]int64{"bumper1": 4 * 60 * 1000, "bumper2": 4 * 60 * 1000, "news": ep22},
		Series:          runs,
	}
	from := time.Date(2026, 9, 30, 0, 0, 0, 0, time.UTC)
	entries := expandChannel(in, from, from, from.Add(48*time.Hour), newSelectionState())
	want := []string{"a01@21:00", "b01@21:22"}
	if got := programsByID(entries); !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v (count has no per-item boundary)", got, want)
	}
	assertContinuous(t, entries, start, end)
}

// Seven consecutive days of six budgeted items: the starts are exactly on the
// half hour, every day, with no drift.
func TestAmountDuration_SevenDaysOfHalfHourStarts(t *testing.T) {
	names := []string{"a", "b", "c", "d", "e", "f"}
	runs := map[string]*seriesRun{}
	var items []domain.BlockItem
	for _, n := range names {
		runs["s"+n] = seriesWalk(n, 14, ep22, amtDuration(30))
		items = append(items, seriesBI("s"+n, "blk"))
	}
	// A weekly item on every weekday at 21:00, 3 hours of grid each night, and
	// nothing after it (so the block's own last item closes on its budget).
	weekdays := domain.Weekdays{0, 1, 2, 3, 4, 5, 6}
	slot := domain.ScheduleItem{
		ID: "night", BlockID: "blk", Recurrence: domain.RecurrenceWeekly,
		DaysOfWeek: weekdays, StartTimeLocal: strPtr("21:00"), DurationMinutes: intPtr(180), Active: true,
	}
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{slot},
		BlockItems:    map[string][]domain.BlockItem{"blk": items},
		FillerRules:   []domain.FillerRule{budgetTail("blk")},
		PoolItems:     tailPool,
		CatalogDuration: map[string]int64{
			"bumper1": 4 * 60 * 1000, "bumper2": 4 * 60 * 1000,
		},
		Series: runs,
	}
	from := time.Date(2026, 9, 28, 0, 0, 0, 0, time.UTC) // a Monday
	entries := expandChannel(in, from, from, from.AddDate(0, 0, 7), newSelectionState())

	var got []string
	for _, e := range entries {
		if e.Kind != domain.EpgProgram {
			continue
		}
		got = at(got, e)
	}
	var want []string
	for day := 0; day < 7; day++ {
		base := time.Date(2026, 9, 28, 21, 0, 0, 0, time.UTC).AddDate(0, 0, day)
		for i, n := range names {
			// The series cursor is shared across days: each night airs the next
			// episode of each show, on the same half hour.
			want = append(want, fmt.Sprintf("%s%02d@%s", n, day+1, base.Add(time.Duration(i)*30*time.Minute).Format("15:04")))
		}
	}
	if !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v", got, want)
	}
}

// A criteria item's amount carries the budget into the walk.
func TestCriteriaWalkSpec_KeepsTheDurationBudget(t *testing.T) {
	spec := criteriaWalkSpec(domain.CriteriaSpec{Amount: domain.CriteriaAmount{Mode: domain.CriteriaAmountDuration, Minutes: 30}})
	if spec.Amount == nil || spec.Amount.Mode != domain.AmountDuration || spec.Amount.Minutes != 30 {
		t.Fatalf("amount = %+v, want a 30-minute duration", spec.Amount)
	}
}

// ---- end to end through the database ----

// gridOffsets returns the offset of every program start from the first one, in
// minutes, which is the grid a channel airs regardless of when "now" was.
func gridOffsets(entries []domain.EpgEntry) (ids []string, offsets []int) {
	first := int64(-1)
	for _, e := range entries {
		if e.CatalogItemID == "bumper" {
			continue
		}
		if first < 0 {
			first = e.StartAt
		}
		ids = append(ids, e.CatalogItemID)
		offsets = append(offsets, int((e.StartAt-first)/(60*1000)))
	}
	return ids, offsets
}

// Regenerating a grid of budgeted items keeps it: the same episodes in the same
// order, on the same 30-minute cadence, with the visit under way resumed instead
// of restarted.
func TestAmountEndToEnd_DurationGridRegeneratesIdentically(t *testing.T) {
	f := newFixture(t)
	ctx := context.Background()
	for i := 1; i <= 12; i++ {
		f.createEpisode(t, fmt.Sprintf("s%d", i), "Show", 1, i, ep22)
	}
	f.createCatalogItem(t, "bumper", 4*60*1000)
	f.createChannel(t, "chan1", "UTC")
	f.createBlock(t, "blk")
	f.addSeriesBlockItemWithAmount(t, "sbi", "blk", 0, `{"mode":"duration","minutes":30}`)
	f.createFillerPool(t, "bumpers")
	f.addFillerPoolItem(t, "pi", "bumpers", "bumper")
	f.createFillerRule(t, "tail", "block", "blk", "tail", "bumpers", "sequential")
	f.createSchedule(t, "sched1")
	f.assignChannelSchedule(t, "chan1", "sched1")
	f.createContinuousScheduleItem(t, "cont", "sched1", "blk")

	mat := New(f.db, 4*time.Hour)
	mat.SetFreezeMargin(45 * time.Minute)
	if err := mat.Run(ctx); err != nil {
		t.Fatal(err)
	}
	firstIDs, firstOffsets := gridOffsets(queryEntries(t, f))
	if len(firstIDs) < 4 {
		t.Fatalf("got %d programs, want several", len(firstIDs))
	}
	for i, off := range firstOffsets {
		if want := i * 30; off != want {
			t.Fatalf("program %d (%s) starts %d min into the grid, want %d", i, firstIDs[i], off, want)
		}
	}
	if err := mat.Run(ctx); err != nil {
		t.Fatal(err)
	}
	secondIDs, secondOffsets := gridOffsets(queryEntries(t, f))
	if !equalStrings(secondIDs, firstIDs) {
		t.Fatalf("after regeneration %v, want the same episodes in the same order %v", secondIDs, firstIDs)
	}
	for i, off := range secondOffsets {
		if want := i * 30; off != want {
			t.Fatalf("after regeneration program %d (%s) starts %d min into the grid, want %d", i, secondIDs[i], off, want)
		}
	}
}

// A block item whose series has no episode yet does not stall a budgeted grid:
// the next item takes the window.
func TestAmountEndToEnd_EmptySeriesLeavesTheGridAlone(t *testing.T) {
	empty := series.Episode{}
	_ = empty
	f := newFixture(t)
	ctx := context.Background()
	for i := 1; i <= 4; i++ {
		f.createEpisode(t, fmt.Sprintf("s%d", i), "Show", 1, i, ep22)
	}
	f.createCatalogItem(t, "bumper", 4*60*1000)
	f.createChannel(t, "chan1", "UTC")
	f.createBlock(t, "blk")
	// An item pointing at a series the catalog does not have.
	if err := f.db.Exec(ctx,
		"INSERT INTO block_item (id, block_id, position, item_type, catalog_item_id, spec) VALUES ('sbi-missing', 'blk', 0, 'series', NULL, ?)",
		fmt.Sprintf(`{"media_source_id":%q,"series_external_id":"ser-Gone","series_title":"Gone","playback_order":"original","seed":1,"amount":{"mode":"duration","minutes":30}}`, f.sourceID),
	); err != nil {
		t.Fatalf("seed the missing series: %v", err)
	}
	f.addSeriesBlockItemWithAmount(t, "sbi", "blk", 1, `{"mode":"duration","minutes":30}`)
	f.createSchedule(t, "sched1")
	f.assignChannelSchedule(t, "chan1", "sched1")
	f.createContinuousScheduleItem(t, "cont", "sched1", "blk")
	if err := New(f.db, 2*time.Hour).Run(ctx); err != nil {
		t.Fatal(err)
	}
	entries := queryEntries(t, f)
	if len(entries) == 0 {
		t.Fatal("nothing aired: the missing series stalled the block")
	}
}

// A midroll goes between two episodes of a budgeted visit and counts against
// the budget, exactly as it does between catalog items.
func TestAmountDuration_MidrollLivesInsideTheBudget(t *testing.T) {
	runs := map[string]*seriesRun{"sa": seriesWalk("a", 4, ep22, amtDuration(60))}
	start := time.Date(2026, 9, 30, 21, 0, 0, 0, time.UTC)
	budgetEnd := start.Add(60 * time.Minute)
	end := start.Add(90 * time.Minute)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{onceItem("slot", "blk", start), onceItem("next", "news", end)},
		BlockItems:    map[string][]domain.BlockItem{"blk": {seriesBI("sa", "blk")}, "news": {{ID: "n", BlockID: "news", CatalogItemID: "news"}}},
		FillerRules: []domain.FillerRule{
			budgetTail("blk"),
			{ID: "mid", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerMidRoll, FillerPoolID: "bumpers", Selection: domain.SelectionSequential},
		},
		PoolItems:       tailPool,
		CatalogDuration: map[string]int64{"bumper1": 2 * 60 * 1000, "bumper2": 2 * 60 * 1000, "news": ep22},
		Series:          runs,
	}
	from := time.Date(2026, 9, 30, 0, 0, 0, 0, time.UTC)
	entries := expandChannel(in, from, from, from.Add(48*time.Hour), newSelectionState())

	want := []string{"a01@21:00", "a02@21:24"}
	if got := programsByID(entries); !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v (two episodes and one 2-minute break fit 60 minutes)", got, want)
	}
	var mids []string
	for _, e := range entries {
		if e.Kind == domain.EpgMidRoll {
			mids = append(mids, fmt.Sprintf("%s@%s", e.CatalogItemID, time.UnixMilli(e.StartAt).UTC().Format("15:04")))
		}
	}
	if len(mids) == 0 || mids[0] != "bumper1@21:22" {
		t.Fatalf("midrolls = %v, want one right after the first episode at 21:22", mids)
	}
	// The budget ends at 22:00 and the second episode ended at 21:46, so the
	// block's tail closes the rest of the budget and then the rest of the slot.
	assertContinuous(t, entries, start, end)
	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.CatalogItemID != "news" && e.StartAt >= budgetEnd.UnixMilli() {
			t.Fatalf("%s airs after the budget ended", e.CatalogItemID)
		}
	}
}

// A cut episode keeps its segments inside the budget: the budget ends the
// visit, it never splits a segment.
func TestAmountDuration_CutEpisodeStaysInsideTheBudget(t *testing.T) {
	runs := map[string]*seriesRun{"sa": seriesWalk("a", 4, 22*60*1000, amtDuration(30))}
	start := time.Date(2026, 9, 30, 21, 0, 0, 0, time.UTC)
	end := start.Add(30 * time.Minute)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{onceItem("slot", "blk", start), onceItem("next", "news", end)},
		BlockItems:    map[string][]domain.BlockItem{"blk": {seriesBI("sa", "blk")}, "news": {{ID: "n", BlockID: "news", CatalogItemID: "news"}}},
		FillerRules: []domain.FillerRule{
			budgetTail("blk"),
			{ID: "mid", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerMidRoll, FillerPoolID: "bumpers", Selection: domain.SelectionSequential},
		},
		PoolItems:       tailPool,
		CatalogDuration: map[string]int64{"bumper1": 2 * 60 * 1000, "bumper2": 2 * 60 * 1000, "news": ep22},
		Series:          runs,
		CutPlanner:      FixedCuts(10 * 60 * 1000),
	}
	from := time.Date(2026, 9, 30, 0, 0, 0, 0, time.UTC)
	entries := expandChannel(in, from, from, from.Add(48*time.Hour), newSelectionState())
	var segments []string
	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.CatalogItemID != "news" {
			segments = append(segments, fmt.Sprintf("%s@%s", e.CatalogItemID, time.UnixMilli(e.StartAt).UTC().Format("15:04")))
		}
	}
	// Cut at 10 minutes, a 2-minute midroll between the segments: the whole
	// airing ends at 21:24 inside the 30-minute budget.
	want := []string{"a01@21:00", "a01@21:12"}
	if !equalStrings(segments, want) {
		t.Fatalf("segments = %v, want %v", segments, want)
	}
	assertContinuous(t, entries, start, end)
}

// midrollRule gives a block the break that separates one item of the block from
// the next — the break that used to land outside every budget (issue #127).
func midrollRule(blockID, poolID string) domain.FillerRule {
	return domain.FillerRule{
		ID: "mid-" + blockID, Scope: domain.ScopeBlock, ScopeID: blockID,
		Kind: domain.FillerMidRoll, FillerPoolID: poolID, Selection: domain.SelectionSequential,
	}
}

// shortBreakPool is a 2-minute bumper: the real length the reported drift had.
var shortBreakPool = map[string][]domain.FillerPoolItem{
	"short": {{ID: "s1", FillerPoolID: "short", CatalogItemID: "bumper1"}},
}

// TestAmountDuration_ExitBreakLivesInsideTheBudget is issue #127: the break
// that separates two budgeted items landed after the boundary, so every visit
// overran by the break's length and the whole grid slid. Eight 30-minute visits
// in a 4-hour strand must start exactly on :00 and :30 for a week, with the
// break airing inside the visit that owns it.
func TestAmountDuration_ExitBreakLivesInsideTheBudget(t *testing.T) {
	names := []string{"a", "b", "c", "d", "e", "f", "g", "h"}
	runs := map[string]*seriesRun{}
	var items []domain.BlockItem
	for _, n := range names {
		runs["s"+n] = seriesWalk(n, 14, ep22, amtDuration(30))
		items = append(items, seriesBI("s"+n, "blk"))
	}
	slot := domain.ScheduleItem{
		ID: "night", BlockID: "blk", Recurrence: domain.RecurrenceWeekly,
		DaysOfWeek: domain.Weekdays{0, 1, 2, 3, 4, 5, 6}, StartTimeLocal: strPtr("21:00"),
		DurationMinutes: intPtr(240), Active: true,
	}
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{slot},
		BlockItems:    map[string][]domain.BlockItem{"blk": items},
		FillerRules:   []domain.FillerRule{budgetTail("blk"), midrollRule("blk", "short")},
		PoolItems:     map[string][]domain.FillerPoolItem{"bumpers": tailPool["bumpers"], "short": shortBreakPool["short"]},
		CatalogDuration: map[string]int64{
			"bumper1": 2 * 60 * 1000, "bumper2": 4 * 60 * 1000,
		},
		Series: runs,
	}
	from := time.Date(2026, 9, 28, 0, 0, 0, 0, time.UTC) // a Monday
	entries := expandChannel(in, from, from, from.AddDate(0, 0, 7), newSelectionState())

	var got []string
	for _, e := range entries {
		if e.Kind != domain.EpgProgram {
			continue
		}
		got = at(got, e)
	}
	var want []string
	for day := 0; day < 7; day++ {
		base := time.Date(2026, 9, 28, 21, 0, 0, 0, time.UTC).AddDate(0, 0, day)
		for i, n := range names {
			want = append(want, fmt.Sprintf("%s%02d@%s", n, day+1, base.Add(time.Duration(i)*30*time.Minute).Format("15:04")))
		}
	}
	if !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v", got, want)
	}

	// The break separating two visits belongs to the visit it closes: the entry
	// that ends where the next visit starts is that break, so its time was
	// reserved inside the budget instead of pushing the grid.
	endsAt := map[int64]domain.EpgEntry{}
	for _, e := range entries {
		endsAt[e.EndAt] = e
	}
	for day := 0; day < 7; day++ {
		base := time.Date(2026, 9, 28, 21, 0, 0, 0, time.UTC).AddDate(0, 0, day)
		for i := 1; i < len(names); i++ {
			boundary := base.Add(time.Duration(i) * 30 * time.Minute).UnixMilli()
			if prev, ok := endsAt[boundary]; !ok || prev.Kind != domain.EpgMidRoll {
				t.Errorf("at %s the entry before the visit is %+v, want the reserved midroll break",
					time.UnixMilli(boundary).UTC().Format("01 15:04"), prev)
			}
		}
	}
}

// TestAmountDuration_MidrollsGiveWayToTheEpisode is what the deployed grid
// actually showed (issue #127, channel 101): a 25-minute episode split by cuts
// into 7-8 minute segments carries ~5 minutes of midrolls inside itself, so
// episode plus breaks (30 minutes) no longer fits the 28 minutes the budget has
// left after its exit break. The breaks give way, the episode still airs whole,
// and every visit stays on the half hour; the author gets told how many
// midrolls the budget could not pay for.
func TestAmountDuration_MidrollsGiveWayToTheEpisode(t *testing.T) {
	logs := captureLog(t)
	names := []string{"a", "b", "c", "d", "e", "f", "g", "h"}
	runs := map[string]*seriesRun{}
	var items []domain.BlockItem
	for _, n := range names {
		// One 25-minute episode per visit, cut at 7, 12 and 19 minutes: three
		// cuts, three midrolls of ~2 minutes each inside the episode.
		runs["s"+n] = seriesWalk(n, 7, 25*60*1000, amtDuration(30))
		items = append(items, seriesBI("s"+n, "blk"))
	}
	slot := domain.ScheduleItem{
		ID: "night", BlockID: "blk", Recurrence: domain.RecurrenceWeekly,
		DaysOfWeek: domain.Weekdays{0, 1, 2, 3, 4, 5, 6}, StartTimeLocal: strPtr("21:00"),
		DurationMinutes: intPtr(240), Active: true,
	}
	in := channelInput{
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
	from := time.Date(2026, 9, 28, 0, 0, 0, 0, time.UTC) // a Monday
	entries := expandChannel(in, from, from, from.AddDate(0, 0, 7), newSelectionState())

	var got []string
	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.ItemOffsetMs == 0 {
			got = at(got, e)
		}
	}
	var want []string
	for day := 0; day < 7; day++ {
		base := time.Date(2026, 9, 28, 21, 0, 0, 0, time.UTC).AddDate(0, 0, day)
		for i, n := range names {
			want = append(want, fmt.Sprintf("%s%02d@%s", n, day+1, base.Add(time.Duration(i)*30*time.Minute).Format("15:04")))
		}
	}
	if !equalStrings(got, want) {
		t.Fatalf("programs = %v, want %v", got, want)
	}
	// Every visit airs the whole 25 minutes: dropping midrolls is what made it
	// fit, so no segment was cut short.
	for day := 0; day < 7; day++ {
		base := time.Date(2026, 9, 28, 21, 0, 0, 0, time.UTC).AddDate(0, 0, day)
		for i, n := range names {
			visit := base.Add(time.Duration(i) * 30 * time.Minute)
			var aired int64
			for _, e := range entries {
				if e.Kind != domain.EpgProgram || e.CatalogItemID == "bumper1" || e.CatalogItemID == "bumper2" {
					continue
				}
				if e.StartAt >= visit.UnixMilli() && e.EndAt <= visit.Add(30*time.Minute).UnixMilli() {
					aired += e.EndAt - e.StartAt
				}
			}
			// The whole 25-minute episode, in segments, and nothing of it cut.
			if want := int64(25 * 60 * 1000); aired != want {
				t.Fatalf("%s%02d aired %d ms of episode, want the whole %d", n, day+1, aired, want)
			}
		}
	}
	if !strings.Contains(logs.String(), "midroll(s) are skipped") {
		t.Errorf("log = %q, want the author-facing warning about skipped midrolls", logs.String())
	}
	if strings.Contains(logs.String(), "cut") {
		t.Errorf("log = %q, the episode was cut when dropping midrolls was enough", logs.String())
	}
}
