package materializer

import (
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// seriesCutShape is the shape issue #145 describes: a block of series items
// whose round does not close the slot, so the next episode of the rotation is
// what the block's tail policy has to work with. The slot is 60 minutes, the
// episodes are 25, and ep25's planner visible through cutOffsets puts a break
// every five minutes — the cuts the airing may end on.
func seriesCutShape(dynamic bool, policy tailPolicy, cuts fixedCuts) channelInput {
	end := t0.Add(60 * time.Minute)
	items := []domain.BlockItem{seriesBI("sa", "blk")}
	return channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{
			{ID: "s1", BlockID: "blk", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(t0.UnixMilli()), Active: true},
			{ID: "s2", BlockID: "blk2", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(end.UnixMilli()), Active: true},
		},
		BlockItems: map[string][]domain.BlockItem{
			"blk":  items,
			"blk2": {{ID: "b3", BlockID: "blk2", Position: 0, CatalogItemID: "p60"}},
		},
		CatalogDuration: map[string]int64{"p60": 60 * minMs, "filla": 5 * minMs, "fillb": 5 * minMs},
		DynamicBlockIDs: map[string]bool{"blk": dynamic},
		Series:          map[string]*seriesRun{"sa": seriesWalk("a", 4, 25*minMs, domain.SeriesAmount{Mode: domain.AmountCount, Count: 3})},
		CutPlanner:      cuts,
		FillerRules:     []domain.FillerRule{tailRule(1)},
		PoolItems: map[string][]domain.FillerPoolItem{"tailpool": {
			{ID: "x1", FillerPoolID: "tailpool", CatalogItemID: "filla"},
			{ID: "x2", FillerPoolID: "tailpool", CatalogItemID: "fillb"},
		}},
		TailPolicies: map[string]tailPolicy{"blk": policy},
	}
}

// cutOffsets are the planner's cuts for a 25-minute episode: one every five
// minutes, all of them authored boundaries.
var cutOffsets = fixedCuts{5 * minMs, 10 * minMs, 15 * minMs, 20 * minMs}

func TestTailPolicy_CutReachesASeriesItem(t *testing.T) {
	for _, dynamic := range []bool{false, true} {
		name := "manual"
		if dynamic {
			name = "dynamic"
		}
		t.Run(name, func(t *testing.T) {
			in := seriesCutShape(dynamic, tailPolicy{Kind: domain.TailPolicyCut, CutLimit: 20 * time.Minute}, cutOffsets)
			var runs []tailRun
			in.TailRuns = &runs
			entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(60*time.Minute))

			last := entries[len(entries)-1]
			if last.Kind != domain.EpgProgram || last.CatalogItemID != "a03" {
				t.Fatalf("got %+v as the last entry, want the third episode as programming", last)
			}
			if last.StartAt != t0.Add(50*time.Minute).UnixMilli() || last.EndAt != t0.Add(60*time.Minute).UnixMilli() {
				t.Fatalf("the cut airing covers %s..%s, want the leftover ending on the boundary",
					time.UnixMilli(last.StartAt).UTC().Format("15:04"), time.UnixMilli(last.EndAt).UTC().Format("15:04"))
			}
			for _, e := range entries {
				if e.Kind == domain.EpgTail {
					t.Fatalf("the cut left filler in the slot: %+v", e)
				}
			}
			if len(runs) != 0 {
				t.Fatalf("the slot still reports a tail run: %+v", runs)
			}
			if !in.Series["sa"].played["a03"] {
				t.Fatalf("the cut episode was not counted as aired, so the rotation would air it again")
			}
		})
	}
}

// The cut costs as much of the programme as the block allows, and no more: a
// limit smaller than what the boundary would cut leaves the tail to filler.
func TestTailPolicy_CutDoesNotCutMoreThanItsLimit(t *testing.T) {
	in := seriesCutShape(false, tailPolicy{Kind: domain.TailPolicyCut, CutLimit: 5 * time.Minute}, cutOffsets)
	var runs []tailRun
	in.TailRuns = &runs
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(60*time.Minute))

	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.CatalogItemID == "a03" {
			t.Fatalf("a 20-minute cut aired with a 5-minute limit: %+v", e)
		}
	}
	if len(runs) == 0 {
		t.Fatalf("the leftover was not reported as a tail run")
	}
	if in.Series["sa"].played["a03"] {
		t.Fatalf("an episode that did not air was counted as aired")
	}
}

// The cut ends on the boundary, which is what the slot needs: it gives the
// breaks up first, and a plan with a single cut still closes the slot instead
// of leaving a segment's worth of it to the filler (the rule 0.6.9 had — end on
// the last planned cut — left up to twelve minutes uncovered on the channel
// this was written for).
func TestTailPolicy_CutRunsToTheBoundaryWithoutAPlannedCutThere(t *testing.T) {
	in := seriesCutShape(false, tailPolicy{Kind: domain.TailPolicyCut, CutLimit: 30 * time.Minute}, fixedCuts{20 * minMs})
	var runs []tailRun
	in.TailRuns = &runs
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(60*time.Minute))

	last := entries[len(entries)-1]
	if last.Kind != domain.EpgProgram || last.CatalogItemID != "a03" {
		t.Fatalf("got %+v as the last entry, want the third episode closing the slot", last)
	}
	if last.StartAt != t0.Add(50*time.Minute).UnixMilli() || last.EndAt != t0.Add(60*time.Minute).UnixMilli() {
		t.Fatalf("the cut airing covers %s..%s, want it to end on the boundary",
			time.UnixMilli(last.StartAt).UTC().Format("15:04"), time.UnixMilli(last.EndAt).UTC().Format("15:04"))
	}
	if len(runs) != 0 {
		t.Fatalf("the slot still reports a tail run: %+v", runs)
	}
}

// A leftover too short to be television is not cut either: the floor is the
// two-minute minimum, so 'cut' never turns a slot into a title card.
func TestTailPolicy_CutRefusesAStretchShorterThanTheFloor(t *testing.T) {
	// The block is 46 minutes long: two whole episodes leave one minute.
	end := t0.Add(46 * time.Minute)
	in := seriesCutShape(false, tailPolicy{Kind: domain.TailPolicyCut, CutLimit: 30 * time.Minute}, cutOffsets)
	in.ScheduleItems[1].StartAt = int64Ptr(end.UnixMilli())
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, end)

	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.CatalogItemID == "a03" {
			t.Fatalf("a one-minute leftover aired as a programme: %+v", e)
		}
	}
}

// The default policy keeps 0.6.8 behaviour exactly: the leftover is filler, and
// the episode that did not fit is not aired and not counted.
func TestTailPolicy_FillerStillCoversASeriesTail(t *testing.T) {
	in := seriesCutShape(false, tailPolicy{Kind: domain.TailPolicyFiller}, cutOffsets)
	var runs []tailRun
	in.TailRuns = &runs
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(60*time.Minute))

	tails := 0
	for _, e := range entries {
		if e.Kind == domain.EpgTail {
			tails++
		}
		if e.Kind == domain.EpgProgram && e.CatalogItemID == "a03" {
			t.Fatalf("the default policy aired the next episode: %+v", e)
		}
	}
	if tails == 0 {
		t.Fatalf("the leftover aired nothing")
	}
	if len(runs) == 0 {
		t.Fatalf("the filler run was not reported")
	}
	if in.Series["sa"].played["a03"] {
		t.Fatalf("an episode that did not air was counted as aired")
	}
}

// trimAtCuts is the primitive both triggers use: it airs the segments up to the
// last cut that fits, airs the breaks before it, and airs no break after it (the
// airing ends where the segment does).
func TestTrimAtCuts_EndsOnTheLastCutThatFits(t *testing.T) {
	in := channelInput{
		ChannelID: "chan1", TenantID: "t",
		FillerRules: []domain.FillerRule{{
			ID: "mid", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerMidRoll,
			FillerPoolID: "mids", Selection: domain.SelectionSequential,
		}},
		PoolItems:       map[string][]domain.FillerPoolItem{"mids": {{ID: "m1", FillerPoolID: "mids", CatalogItemID: "ad"}}},
		CatalogDuration: map[string]int64{"ad": minMs},
	}
	mid := in.breakSource(domain.FillerMidRoll, "blk", time.UTC, newSelectionState())
	seg := segmenter{planner: cutOffsets, mid: mid, channelID: "chan1", blockID: "blk"}
	prog := domain.EpgEntry{
		ID: "x", TenantID: "t", ChannelID: "chan1", Kind: domain.EpgProgram, CatalogItemID: "ep",
		StartAt: t0.UnixMilli(), EndAt: t0.Add(25 * time.Minute).UnixMilli(),
	}

	// A 12-minute deadline: the cut at 5 fits, its one-minute break pushes the
	// cut at 10 to minute 11, which still fits; the cut at 15 lands on 17.
	res := seg.trimAtCuts(prog, t0.Add(12*time.Minute))
	if !res.aired || len(res.entries) != 3 {
		t.Fatalf("got aired=%v with %d entries, want a segment, its break and the next segment", res.aired, len(res.entries))
	}
	if res.cutShort != 15*time.Minute {
		t.Fatalf("cutShort = %s, want 15m (the item ends at its 10-minute cut)", res.cutShort)
	}
	last := res.entries[len(res.entries)-1]
	if last.EndAt != t0.Add(11*time.Minute).UnixMilli() {
		t.Fatalf("the airing ends at %s, want 12:11", time.UnixMilli(last.EndAt).UTC().Format("15:04"))
	}
	if res.entries[1].Kind != domain.EpgMidRoll {
		t.Fatalf("the break before the last cut did not air: %+v", res.entries)
	}
}

// Without a cut before the deadline the item is not aired at all, so the caller
// keeps its own behaviour (filler, or the programme whole).
func TestTrimAtCuts_ReportsNothingWhenNoCutFits(t *testing.T) {
	seg := segmenter{planner: cutOffsets, channelID: "chan1"}
	prog := domain.EpgEntry{
		ID: "x", TenantID: "t", ChannelID: "chan1", Kind: domain.EpgProgram, CatalogItemID: "ep",
		StartAt: t0.UnixMilli(), EndAt: t0.Add(25 * time.Minute).UnixMilli(),
	}
	if res := seg.trimAtCuts(prog, t0.Add(4*time.Minute)); res.aired || len(res.entries) != 0 {
		t.Fatalf("got %+v, want nothing aired", res)
	}
}

// The rotation is a set of programmes and the boundary only needs one that
// fits: the item the loop stopped on does not get the first and only chance. A
// 44-minute episode facing an eight-minute leftover loses 37 minutes of itself
// to the cut, while the next item of the block loses three — the cheap airing
// is the one that airs, and the expensive series keeps its episode (issue #147).
func TestTailPolicy_CutAirsTheProgrammeThatLosesTheLeast(t *testing.T) {
	end := t0.Add(60 * time.Minute)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{
			{ID: "s1", BlockID: "blk", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(t0.UnixMilli()), Active: true},
			{ID: "s2", BlockID: "blk2", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(end.UnixMilli()), Active: true},
		},
		BlockItems: map[string][]domain.BlockItem{
			"blk":  {seriesBI("long", "blk"), seriesBI("short", "blk")},
			"blk2": {{ID: "b3", BlockID: "blk2", Position: 0, CatalogItemID: "p60"}},
		},
		CatalogDuration: map[string]int64{"p60": 60 * minMs, "filla": 5 * minMs, "fillb": 5 * minMs},
		Series: map[string]*seriesRun{
			// 55-minute episodes: the slot holds one, and the leftover is five.
			"long": seriesWalk("lo", 2, 55*minMs, domain.SeriesAmount{Mode: domain.AmountCount, Count: 1}),
			// 8-minute episodes: the same leftover costs this one almost nothing.
			"short": seriesWalk("sh", 3, 8*minMs, domain.SeriesAmount{Mode: domain.AmountCount, Count: 1}),
		},
		CutPlanner:   cutOffsets,
		FillerRules:  []domain.FillerRule{tailRule(1)},
		PoolItems:    map[string][]domain.FillerPoolItem{"tailpool": {{ID: "x1", FillerPoolID: "tailpool", CatalogItemID: "filla"}}},
		TailPolicies: map[string]tailPolicy{"blk": {Kind: domain.TailPolicyCut, CutLimit: 30 * time.Minute}},
	}
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, end)

	var aired []string
	for _, e := range entries {
		if e.Kind == domain.EpgProgram {
			aired = append(aired, e.CatalogItemID)
		}
		if e.Kind == domain.EpgTail {
			t.Fatalf("the leftover still went to filler: %+v (programmes aired: %v)", e, aired)
		}
	}
	want := []string{"lo01", "sh01"}
	if len(aired) != len(want) || aired[0] != want[0] || aired[1] != want[1] {
		t.Fatalf("aired %v, want %v (the cheap airing, not the 55-minute episode)", aired, want)
	}
	if in.Series["long"].played["lo02"] {
		t.Fatalf("the episode that did not air was counted as aired, so the rotation would skip it")
	}
	if !in.Series["short"].played["sh01"] {
		t.Fatalf("the cut episode was not counted as aired")
	}
	last := entries[len(entries)-1]
	if last.Kind != domain.EpgProgram || last.EndAt != end.UnixMilli() {
		t.Fatalf("the airing ends on %+v, want it to close the slot on the boundary", last)
	}
}

// An episode that fits the leftover but not with its breaks is exactly the
// case the policy used to refuse ("it fits whole: not this policy's business"),
// because the loop could not air it either way: a 29-minute episode in a
// 30-minute slot fails on its preroll, two midrolls and postroll, not on its
// length. The tail airs it whole, with no cut, instead of handing the slot to
// the bumpers (issue #147 — the shape a Fox Kids channel of one block per show
// is made of).
func TestTailPolicy_CutAirsAWholeEpisodeWhenOnlyItsBreaksDoNotFit(t *testing.T) {
	next := t0.Add(30 * time.Minute)
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{
			{ID: "s1", BlockID: "blk", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(t0.UnixMilli()), Active: true},
			{ID: "s2", BlockID: "cap", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(next.UnixMilli()), Active: true},
		},
		BlockItems: map[string][]domain.BlockItem{
			"blk": {seriesBI("sa", "blk")},
			"cap": {{ID: "b2", BlockID: "cap", Position: 0, CatalogItemID: "cap"}},
		},
		CatalogDuration: map[string]int64{
			"cap": 30 * minMs, "pre": 1 * minMs, "mid": 2 * minMs, "post": 1 * minMs, "tail": 1 * minMs,
		},
		Series: map[string]*seriesRun{
			"sa": seriesWalk("a", 2, 29*minMs, domain.SeriesAmount{Mode: domain.AmountCount, Count: 1}),
		},
		CutPlanner: fixedCuts{7 * minMs, 14 * minMs},
		PoolItems: map[string][]domain.FillerPoolItem{
			"prepool":  {{ID: "pp", FillerPoolID: "prepool", CatalogItemID: "pre"}},
			"midpool":  {{ID: "pm", FillerPoolID: "midpool", CatalogItemID: "mid"}},
			"postpool": {{ID: "po", FillerPoolID: "postpool", CatalogItemID: "post"}},
			"tailpool": {{ID: "pt", FillerPoolID: "tailpool", CatalogItemID: "tail"}},
		},
		FillerRules: []domain.FillerRule{
			{ID: "rpre", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerPreRoll, FillerPoolID: "prepool", Selection: domain.SelectionSequential},
			{ID: "rmid", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerMidRoll, FillerPoolID: "midpool", Selection: domain.SelectionSequential},
			{ID: "rpost", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerPostRoll, FillerPoolID: "postpool", Selection: domain.SelectionSequential},
			{ID: "rtail", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerTail, FillerPoolID: "tailpool", Selection: domain.SelectionSequential},
		},
		TailPolicies: map[string]tailPolicy{"blk": {Kind: domain.TailPolicyCut, CutLimit: 30 * time.Minute}},
	}
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, next)

	programs, _, postrolls, tails := byKind(entries)
	if len(programs) != 1 || programs[0].CatalogItemID != "a01" {
		t.Fatalf("aired %d programmes, want the 29-minute episode once: %+v", len(programs), programs)
	}
	// The slot: the preroll's minute, the episode cut by the one minute the
	// preroll took, and the postroll closing on the boundary.
	if programs[0].StartAt != t0.Add(time.Minute).UnixMilli() || programs[0].EndAt != next.Add(-time.Minute).UnixMilli() {
		t.Fatalf("the airing covers %s..%s, want the slot between the preroll and the postroll",
			time.UnixMilli(programs[0].StartAt).UTC().Format("15:04"), time.UnixMilli(programs[0].EndAt).UTC().Format("15:04"))
	}
	if len(tails) != 0 {
		t.Fatalf("the slot still ends with %d filler items", len(tails))
	}
	if len(postrolls) != 1 || postrolls[0].EndAt != next.UnixMilli() {
		t.Fatalf("the postroll does not close the slot: %+v", postrolls)
	}
	if !in.Series["sa"].played["a01"] {
		t.Fatalf("the episode that aired was not counted as aired")
	}
}
