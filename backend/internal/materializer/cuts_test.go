package materializer

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// segs renders entries as "kind:item@offset" so a test reads the whole layout.
func segs(entries []domain.EpgEntry) string {
	parts := make([]string, len(entries))
	for i, e := range entries {
		parts[i] = fmt.Sprintf("%s:%s@%d", e.Kind, e.CatalogItemID, e.ItemOffsetMs/minMs)
	}
	return strings.Join(parts, " ")
}

func TestNormalizeCuts(t *testing.T) {
	dur := 60 * minMs
	cases := []struct {
		name string
		in   []int64
		want []int64
	}{
		{"none", nil, nil},
		{"sorted and deduplicated", []int64{40 * minMs, 20 * minMs, 20 * minMs}, []int64{20 * minMs, 40 * minMs}},
		{"outside the item", []int64{-5, 0, dur, dur + minMs}, nil},
		{"too close to the ends", []int64{minSegmentMs - 1, dur - minSegmentMs + 1}, nil},
		{"too close to a neighbour", []int64{20 * minMs, 20*minMs + 10}, []int64{20 * minMs}},
	}
	for _, c := range cases {
		got := normalizeCuts(c.in, dur)
		if fmt.Sprint(got) != fmt.Sprint(c.want) {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
	many := make([]int64, 0, 100)
	for i := int64(1); i < 100; i++ {
		many = append(many, i*5000)
	}
	if got := normalizeCuts(many, 1000*5000); len(got) != maxCutsPerItem {
		t.Errorf("got %d cuts, want the cap of %d", len(got), maxCutsPerItem)
	}
}

func TestCuts_DefaultPlannerChangesNothing(t *testing.T) {
	base := runEndless(endlessInput(domain.FillerMidRoll), 5*time.Hour)
	with := endlessInput(domain.FillerMidRoll)
	with.CutPlanner = NoCuts()
	if got, want := segs(runEndless(with, 5*time.Hour)), segs(base); got != want {
		t.Fatalf("got %s, want %s", got, want)
	}
	for _, e := range base {
		if e.ItemOffsetMs != 0 || e.SplitGroup != nil {
			t.Fatalf("entry %s carries segment data without a planner", e.CatalogItemID)
		}
	}
}

func TestCuts_ContinuousItemSplitsWithMidrollBetweenSegments(t *testing.T) {
	in := endlessInput(domain.FillerMidRoll)
	in.CutPlanner = FixedCuts(20*minMs, 40*minMs)
	entries := runEndless(in, 3*time.Hour)
	// m0 is 60 min: three 20 min segments and two 2 min breaks (64 min), then
	// the break between programs, then m1.
	want := "program:m0@0 midroll:mid@0 program:m0@20 midroll:mid@0 program:m0@40 midroll:mid@0 program:m1@0 midroll:mid@0 program:m1@20 midroll:mid@0 program:m1@40"
	if got := segs(entries); got != want {
		t.Fatalf("got  %s\nwant %s", got, want)
	}
	assertTight(t, entries)
	for i, e := range entries {
		if e.Kind == domain.EpgProgram {
			if e.EndAt-e.StartAt != 20*minMs {
				t.Errorf("segment %d lasts %d ms", i, e.EndAt-e.StartAt)
			}
			if e.SplitGroup == nil {
				t.Errorf("segment %d has no split group", i)
			}
		} else if e.SplitGroup != nil {
			t.Errorf("break %d carries a split group", i)
		}
	}
	// One group per airing, shared by its three segments, never by two airings.
	groups := map[string]int{}
	for _, e := range entries {
		if e.SplitGroup != nil {
			groups[*e.SplitGroup]++
		}
	}
	if len(groups) != 2 {
		t.Fatalf("got %d groups, want 2: %v", len(groups), groups)
	}
	for g, n := range groups {
		if n != 3 {
			t.Errorf("group %s has %d segments, want 3", g, n)
		}
	}
	if want := splitGroupFor(entries[0]); *entries[0].SplitGroup != want {
		t.Errorf("group is %q, want the airing's own key %q", *entries[0].SplitGroup, want)
	}
}

// TestSplitGroup_IdentifiesTheAiringNotThePass is the invariant issue #119
// needed: two passes that plan the same airing (a reset re-plans it from a
// point inside it, so it invents new entry ids) must stamp the same group,
// and two airings of the same item must not share one.
func TestSplitGroup_IdentifiesTheAiringNotThePass(t *testing.T) {
	run := func() []domain.EpgEntry {
		in := endlessInput(domain.FillerMidRoll)
		in.CutPlanner = FixedCuts(20*minMs, 40*minMs)
		return runEndless(in, 3*time.Hour)
	}
	first, second := run(), run()
	if len(first) != len(second) || len(first) < 6 {
		t.Fatalf("the two passes disagree on the layout: %d and %d entries", len(first), len(second))
	}
	ids := map[string]bool{}
	for i := range first {
		if first[i].ID == second[i].ID {
			t.Fatalf("entry %d kept its id across passes: the test cannot tell the passes apart", i)
		}
		if first[i].Kind != domain.EpgProgram {
			continue
		}
		a, b := first[i].SplitGroup, second[i].SplitGroup
		if a == nil || b == nil {
			t.Fatalf("segment %d carries no group", i)
		}
		if *a != *b {
			t.Errorf("segment %d of the same airing: pass 1 stamped %q, pass 2 stamped %q", i, *a, *b)
		}
		if *a == first[i].ID {
			t.Errorf("segment %d: the group is still the pass' entry id", i)
		}
		ids[*a] = true
	}
	// Two airings in the window, two groups.
	if len(ids) != 2 {
		t.Errorf("got %d groups, want 2 (one per airing)", len(ids))
	}
}

func TestCuts_NoMidrollMeansNoCut(t *testing.T) {
	in := endlessInput()
	in.CutPlanner = FixedCuts(20 * minMs)
	entries := runEndless(in, 3*time.Hour)
	if got, want := seq(entries), "m0 m1 m2"; got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestCuts_SpanTakenFromTheSlotAndUnitMustFit(t *testing.T) {
	in := endlessInput(domain.FillerMidRoll)
	in.CutPlanner = FixedCuts(30 * minMs)
	// m0 plus its inner break is 62 minutes: the break does not fit in 61, so
	// the break is what goes and the film airs whole (issue #147).
	if got := seq(runEndless(in, 61*time.Minute)); got != "m0" {
		t.Fatalf("got %q, want the film with no inner break", got)
	}
	// The film itself does not fit in 59: shedding breaks is not permission to
	// air a fragment, so nothing airs.
	if got := seq(runEndless(in, 59*time.Minute)); got != "" {
		t.Fatalf("got %q, want nothing", got)
	}
	if got := seq(runEndless(in, 62*time.Minute)); got != "m0 mid m0" {
		t.Fatalf("got %q", got)
	}
}

func TestCuts_ManualBlockSplitAndOverrunPolicy(t *testing.T) {
	in := channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		BlockItems:      map[string][]domain.BlockItem{"blk": {{ID: "b0", BlockID: "blk", CatalogItemID: "x"}, {ID: "b1", BlockID: "blk", CatalogItemID: "y"}}},
		CatalogDuration: map[string]int64{"x": 20 * minMs, "y": 20 * minMs, "mid": 2 * minMs},
		PoolItems:       map[string][]domain.FillerPoolItem{"mp": {{ID: "pm", FillerPoolID: "mp", CatalogItemID: "mid", Weight: 1}}},
		RepeatBlockIDs:  map[string]bool{},
		FillerRules: []domain.FillerRule{{
			ID: "r", Scope: domain.ScopeChannel, ScopeID: "chan1", Kind: domain.FillerMidRoll, FillerPoolID: "mp", Selection: domain.SelectionSequential,
		}},
		CutPlanner: FixedCuts(10 * minMs),
	}
	for _, s := range []int64{0, 50} {
		in.ScheduleItems = append(in.ScheduleItems, domain.ScheduleItem{
			ID: fmt.Sprintf("s%d", s), BlockID: "blk", Recurrence: domain.RecurrenceOnce,
			StartAt: int64Ptr(t0.Add(time.Duration(s) * time.Minute).UnixMilli()), Active: true,
		})
	}
	got := expandChannel(in, t0, t0, t0.Add(3*time.Hour), newSelectionState())
	var first []domain.EpgEntry
	for _, e := range got {
		if e.StartAt < t0.Add(50*time.Minute).UnixMilli() {
			first = append(first, e)
		}
	}
	// x (10 + 2 + 10), the break between items (2), y (10 + 2 + 10): 46 min.
	want := "program:x@0 midroll:mid@0 program:x@10 midroll:mid@0 program:y@0 midroll:mid@0 program:y@10"
	if got := segs(first); got != want {
		t.Fatalf("got  %s\nwant %s", got, want)
	}
	assertTight(t, first)
	// A 40 minute slot holds x and its inner break (22) but not y (24 more).
	in.ScheduleItems[1].StartAt = int64Ptr(t0.Add(40 * time.Minute).UnixMilli())
	got = expandChannel(in, t0, t0, t0.Add(3*time.Hour), newSelectionState())
	var tight []domain.EpgEntry
	for _, e := range got {
		if e.StartAt < t0.Add(40*time.Minute).UnixMilli() {
			tight = append(tight, e)
			if e.EndAt > t0.Add(40*time.Minute).UnixMilli() {
				t.Fatalf("%s overran the next slot", e.CatalogItemID)
			}
		}
	}
	if got, want := segs(tight), "program:x@0 midroll:mid@0 program:x@10 midroll:mid@0"; got != want {
		t.Fatalf("got  %s\nwant %s", got, want)
	}
}

func TestCuts_DeterministicRegeneration(t *testing.T) {
	in := endlessInput(domain.FillerMidRoll)
	in.CutPlanner = FixedCuts(15*minMs, 45*minMs)
	if a, b := segs(runEndless(in, 6*time.Hour)), segs(runEndless(in, 6*time.Hour)); a != b {
		t.Fatalf("two regenerations differ:\n%s\n%s", a, b)
	}
}

func TestCuts_EntryCapStaysBounded(t *testing.T) {
	in := endlessInput(domain.FillerMidRoll)
	in.CatalogDuration["m0"] = 100 * 1000 * 20
	in.CutPlanner = FixedCuts(func() []int64 {
		var c []int64
		for i := int64(1); i <= 200; i++ {
			c = append(c, i*10000)
		}
		return c
	}()...)
	entries := runEndless(in, 20*24*time.Hour)
	if len(entries) > maxLoopEntries+maxCutsPerItem*4 {
		t.Fatalf("%d entries exceed the cap", len(entries))
	}
}

func TestCuts_ResumeAfterKeptHead(t *testing.T) {
	f := continuousSetup(t)
	f.createCatalogItem(t, "mid", 3*60*1000)
	f.createFillerPool(t, "midpool")
	f.addFillerPoolItem(t, "midpi", "midpool", "mid")
	f.createFillerRule(t, "midrule", "channel", "chan1", "midroll", "midpool", "sequential")
	ctx := context.Background()
	newMat := func() *Materializer {
		mat := New(f.db, 4*time.Hour)
		mat.SetFreezeMargin(30 * time.Minute)
		mat.SetCutPlanner(FixedCuts(20*minMs, 40*minMs))
		return mat
	}
	if err := newMat().Run(ctx); err != nil {
		t.Fatal(err)
	}
	first := queryEntries(t, f)
	// m0: three 20 min segments and two 3 min breaks (66 min). The freeze
	// margin (30 min) falls inside it: the second segment starts at minute 23
	// and the second inner break at 43.
	if len(first) < 8 {
		t.Fatalf("entries: %s", segs(first))
	}
	if err := newMat().Run(ctx); err != nil {
		t.Fatal(err)
	}
	second := queryEntries(t, f)
	assertTight(t, second)
	// The whole first airing of m0, third segment included, was kept as it was.
	for i := 0; i < 5; i++ {
		if second[i].ID != first[i].ID {
			t.Fatalf("entry %d (%s) was regenerated inside a kept split item", i, segs(second[i:i+1]))
		}
	}
	if got, want := segs(second[:8]), "program:m0@0 midroll:mid@0 program:m0@20 midroll:mid@0 program:m0@40 midroll:mid@0 program:m1@0 midroll:mid@0"; got != want {
		t.Fatalf("got  %s\nwant %s", got, want)
	}
	// No airing is left without its first segment, and offsets always grow
	// inside a group.
	var prevGroup string
	var prevOffset int64
	for _, e := range second {
		if e.Kind != domain.EpgProgram {
			continue
		}
		if e.SplitGroup != nil && *e.SplitGroup == prevGroup && e.ItemOffsetMs <= prevOffset {
			t.Fatalf("offset does not grow inside a group: %s", segs(second))
		}
		if e.SplitGroup != nil {
			prevGroup, prevOffset = *e.SplitGroup, e.ItemOffsetMs
		}
	}
}

// recordingCuts remembers what the planner was asked about.
type recordingCuts struct{ asked []CutItem }

func (r *recordingCuts) PlanCuts(item CutItem) []int64 {
	r.asked = append(r.asked, item)
	return nil
}

func TestCuts_PlannerIsToldWhereTheItemAirs(t *testing.T) {
	rec := &recordingCuts{}
	in := endlessInput(domain.FillerMidRoll)
	in.CutPlanner = rec
	runEndless(in, 3*time.Hour)
	if len(rec.asked) == 0 {
		t.Fatal("the planner was never asked")
	}
	first := rec.asked[0]
	if first.CatalogItemID != "m0" || first.DurationMs != 60*minMs || first.ChannelID != "chan1" || first.BlockID != "rot" {
		t.Fatalf("asked %+v, want m0 / 60 min / chan1 / rot", first)
	}
}

// fixedCuts cuts every item at the same offsets.
type fixedCuts []int64

func (f fixedCuts) PlanCuts(CutItem) []int64 { return f }

// FixedCuts returns a planner that cuts every item at the given offsets (those
// outside an item's length are dropped by the normalization).
func FixedCuts(offsetsMs ...int64) CutPlanner { return fixedCuts(offsetsMs) }

// TestHealSplitGroups_RewritesTheGroupsOfAnOlderGrid covers grids written before
// split_group was derived from the airing (issue #119): an airing whose segments
// carry one group per pass is repaired in place by the next pass, without
// touching starts, ids or cursors. The segments are moved into the past so the
// pass that repairs them is not the one that writes them.
func TestHealSplitGroups_RewritesTheGroupsOfAnOlderGrid(t *testing.T) {
	f := bigMovieSetup(t)
	f.createCutRuleSet(t, "channel", "chan1", movieEveryHour)
	mat := newRuleCutsMat(f, 12*time.Hour, 30*time.Minute)
	ctx := context.Background()
	if err := mat.Run(ctx); err != nil {
		t.Fatal(err)
	}
	entries := queryEntries(t, f)
	var segments []domain.EpgEntry
	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.SplitGroup != nil && e.CatalogItemID == "big" {
			segments = append(segments, e)
		}
		if len(segments) == 4 {
			break
		}
	}
	if len(segments) < 2 {
		t.Fatalf("the movie was not split: %s", segs(entries[:4]))
	}
	// Rebuild the shape an older pass left behind: the whole airing in the
	// past, and one group per segment.
	shift := int64(-6 * hourMs)
	for i, seg := range segments {
		if err := f.db.Exec(ctx,
			"UPDATE epg_entry SET start_at = start_at + ?, end_at = end_at + ?, split_group = ? WHERE id = ?",
			shift, shift, fmt.Sprintf("group-of-pass-%d", i), seg.ID,
		); err != nil {
			t.Fatal(err)
		}
	}
	if err := mat.Run(ctx); err != nil {
		t.Fatal(err)
	}
	healed := queryEntries(t, f)
	groups := map[string]bool{}
	var seen int
	for _, e := range healed {
		if e.Kind != domain.EpgProgram || e.SplitGroup == nil || e.CatalogItemID != "big" {
			continue
		}
		if e.StartAt >= segments[0].StartAt+shift-1000 && e.StartAt <= segments[0].StartAt+shift+1000 {
			seen++
			groups[*e.SplitGroup] = true
			if want := splitGroupFor(domain.EpgEntry{ChannelID: "chan1", CatalogItemID: "big", StartAt: segments[0].StartAt + shift}); *e.SplitGroup != want {
				t.Errorf("segment at %d carries %q, want the airing's key %q", e.StartAt, *e.SplitGroup, want)
			}
		}
	}
	if seen == 0 {
		t.Fatalf("the airing disappeared: %s", segs(healed[:4]))
	}
	if len(groups) != 1 {
		t.Errorf("got %d groups after the repair, want 1: %v", len(groups), groups)
	}
}

// TestHealSplitGroups_MidAiringRunKeepsOneGroup covers the fragments an older
// grid can still hold: the airing's first segments are gone, so its start (and
// therefore its key) cannot be derived, but the rest of that airing must still
// merge in the guide — the group of the run's first segment wins.
func TestHealSplitGroups_MidAiringRunKeepsOneGroup(t *testing.T) {
	f := bigMovieSetup(t)
	f.createCutRuleSet(t, "channel", "chan1", movieEveryHour)
	mat := newRuleCutsMat(f, 12*time.Hour, 30*time.Minute)
	ctx := context.Background()
	if err := mat.Run(ctx); err != nil {
		t.Fatal(err)
	}
	entries := queryEntries(t, f)
	var segments []domain.EpgEntry
	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.SplitGroup != nil && e.CatalogItemID == "big" {
			segments = append(segments, e)
		}
		if len(segments) == 4 {
			break
		}
	}
	if len(segments) < 3 {
		t.Fatalf("the movie was not split in enough segments: %s", segs(entries[:4]))
	}
	// Keep the airing in the past, drop its first segments, and give the
	// survivors one group each — the shape of a fragment left by an old build.
	shift := int64(-6 * hourMs)
	for i, seg := range segments {
		if i < 2 {
			if err := f.db.Exec(ctx, "DELETE FROM epg_entry WHERE channel_id = ? AND start_at >= ? AND start_at < ?", "chan1", seg.StartAt, segments[i+1].StartAt); err != nil {
				t.Fatal(err)
			}
			continue
		}
		if err := f.db.Exec(ctx,
			"UPDATE epg_entry SET start_at = start_at + ?, end_at = end_at + ?, split_group = ? WHERE id = ?",
			shift, shift, fmt.Sprintf("group-of-pass-%d", i), seg.ID,
		); err != nil {
			t.Fatal(err)
		}
	}
	if err := mat.Run(ctx); err != nil {
		t.Fatal(err)
	}
	from, to := segments[2].StartAt+shift, segments[len(segments)-1].EndAt+shift
	var groups []string
	for _, e := range queryEntries(t, f) {
		if e.Kind == domain.EpgProgram && e.SplitGroup != nil && e.CatalogItemID == "big" &&
			e.StartAt >= from-1000 && e.StartAt <= to {
			groups = append(groups, *e.SplitGroup)
		}
	}
	if len(groups) < 2 {
		t.Fatalf("the fragment did not survive the pass: %d segments", len(groups))
	}
	for _, g := range groups {
		if g != groups[0] {
			t.Fatalf("the fragment split into groups %v", groups)
		}
	}
}

// TestSplitWithin_GivesUpBreaksBeforeContent is the deadline contract in one
// place (issue #127): a midroll that would push the airing past its deadline is
// left out and the item plays on through that cut; the item itself is only cut
// at the deadline when it cannot fit even with no break at all.
func TestSplitWithin_GivesUpBreaksBeforeContent(t *testing.T) {
	const min = int64(60 * 1000)
	pool, dur := gapPool([]string{"ad"}, []int64{120}) // one 2-minute ad per break
	src := templateSource(fillRule("pool", 2*60*sec, 1), pool, dur)
	t0 := time.Date(2026, 9, 30, 21, 0, 0, 0, time.UTC)
	seg := segmenter{planner: FixedCuts(10*min, 20*min, 30*min), mid: src, channelID: "chan1"}
	prog := domain.EpgEntry{
		ID: "e", TenantID: "t", ChannelID: "chan1", Kind: domain.EpgProgram,
		CatalogItemID: "film", StartAt: t0.UnixMilli(), EndAt: t0.Add(40 * time.Minute).UnixMilli(),
	}

	// 40 minutes plus three breaks of 2 = 46, and the visit has 45: one break
	// goes — the last one — and the episode still airs whole.
	res := seg.splitWithin(prog, t0.Add(45*time.Minute), true)
	if !res.aired || res.skipped != 1 || res.cutShort != 0 {
		t.Fatalf("res = %+v, want aired with 1 skipped break and nothing cut", res)
	}
	if got, want := spanEnd(res.entries), t0.Add(44*time.Minute); !got.Equal(want) {
		t.Fatalf("airing ends at %s, want %s (the last break dropped)", got, want)
	}

	// A window too tight for any break at all plays the episode straight
	// through.
	res = seg.splitWithin(prog, t0.Add(41*time.Minute), true)
	if !res.aired || res.skipped != 3 || res.cutShort != 0 {
		t.Fatalf("res = %+v, want aired with 3 skipped breaks and nothing cut", res)
	}
	for _, e := range res.entries {
		if e.Kind != domain.EpgProgram {
			t.Fatalf("entry %+v: a break aired when the deadline could not pay for it", e)
		}
	}

	// The same item with room for the breaks keeps them all.
	res = seg.splitWithin(prog, t0.Add(46*time.Minute), true)
	if !res.aired || res.skipped != 0 || res.cutShort != 0 || len(res.entries) != 7 {
		t.Fatalf("res = %+v (%d entries), want the 3 breaks aired", res, len(res.entries))
	}

	// A deadline the item cannot meet without breaks trims it, and says by how
	// much.
	res = seg.splitWithin(prog, t0.Add(25*time.Minute), true)
	if !res.aired || res.cutShort != 15*time.Minute {
		t.Fatalf("res = %+v, want 15 minutes cut off the end", res)
	}
	if got, want := spanEnd(res.entries), t0.Add(25*time.Minute); !got.Equal(want) {
		t.Fatalf("airing ends at %s, want the deadline %s", got, want)
	}

	// Without cut (a later episode of the same visit) it is not aired at all,
	// which is the overrun policy issue #122 chose.
	res = seg.splitWithin(prog, t0.Add(25*time.Minute), false)
	if res.aired || len(res.entries) != 0 {
		t.Fatalf("res = %+v, want nothing aired", res)
	}

	// A sliver too small to air is dropped instead of aired.
	res = seg.splitWithin(prog, t0.Add(500*time.Millisecond), true)
	if res.aired {
		t.Fatalf("res = %+v, want nothing aired (no room for even a second)", res)
	}
}
