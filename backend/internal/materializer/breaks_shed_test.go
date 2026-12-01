package materializer

import (
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// shedInput is the shape issue #147 was written from: a channel whose night is
// one continuous block of 24-minute episodes, each cut into segments with two
// 2-minute midrolls, wrapped in a 1-minute preroll and a 1-minute postroll. The
// continuous item runs from t0 until the timed block's occurrence at t0+slot.
//
//	Shedding ladder for a visit at a boundary: full unit = 32 min (the first
//	one, which owes no midroll, is 30), episode + preroll = 25, episode + mid +
//	preroll = 27, with the postroll = 28.
func shedInput(slot time.Duration) channelInput {
	next := t0.Add(slot)
	durations := map[string]int64{
		"p24": 24 * minMs, "cap": 10 * minMs,
		"pre": 1 * minMs, "mid": 2 * minMs, "post": 1 * minMs, "tail": 1 * minMs,
	}
	return channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{
			{ID: "cont", BlockID: "rot", Recurrence: domain.RecurrenceContinuous, Active: true},
			{ID: "s2", BlockID: "cap", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(next.UnixMilli()), Active: true},
		},
		BlockItems: map[string][]domain.BlockItem{
			"rot": {{ID: "b0", BlockID: "rot", Position: 0, CatalogItemID: "p24"}},
			"cap": {{ID: "b1", BlockID: "cap", Position: 0, CatalogItemID: "cap"}},
		},
		CatalogDuration: durations,
		RepeatBlockIDs:  map[string]bool{"rot": true},
		PoolItems: map[string][]domain.FillerPoolItem{
			"prepool":  {{ID: "pp", FillerPoolID: "prepool", CatalogItemID: "pre", Weight: 1}},
			"midpool":  {{ID: "pm", FillerPoolID: "midpool", CatalogItemID: "mid", Weight: 1}},
			"postpool": {{ID: "po", FillerPoolID: "postpool", CatalogItemID: "post", Weight: 1}},
			"tailpool": {{ID: "pt", FillerPoolID: "tailpool", CatalogItemID: "tail", Weight: 1}},
		},
		FillerRules: []domain.FillerRule{
			{ID: "rpre", Scope: domain.ScopeBlock, ScopeID: "rot", Kind: domain.FillerPreRoll, FillerPoolID: "prepool", Selection: domain.SelectionSequential},
			{ID: "rmid", Scope: domain.ScopeBlock, ScopeID: "rot", Kind: domain.FillerMidRoll, FillerPoolID: "midpool", Selection: domain.SelectionSequential},
			{ID: "rpost", Scope: domain.ScopeBlock, ScopeID: "rot", Kind: domain.FillerPostRoll, FillerPoolID: "postpool", Selection: domain.SelectionSequential},
			{ID: "rtail", Scope: domain.ScopeBlock, ScopeID: "rot", Kind: domain.FillerTail, FillerPoolID: "tailpool", Selection: domain.SelectionSequential},
		},
		// Two breaks inside every episode, as a 7-minute cut rule produces.
		CutPlanner: fixedCuts{7 * minMs, 14 * minMs},
	}
}

// shedRun expands the shape above with the warning sinks armed and returns
// what landed inside the span the continuous item had to fill.
func shedRun(in channelInput, slot time.Duration, sinks *warningSinks) []domain.EpgEntry {
	sinks.arm(&in)
	return entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(slot))
}

// byKind splits entries by the kinds the tests below care about.
func byKind(entries []domain.EpgEntry) (programs, midrolls, postrolls, tails []domain.EpgEntry) {
	for _, e := range entries {
		switch e.Kind {
		case domain.EpgProgram:
			programs = append(programs, e)
		case domain.EpgMidRoll:
			midrolls = append(midrolls, e)
		case domain.EpgPostRoll:
			postrolls = append(postrolls, e)
		case domain.EpgTail:
			tails = append(tails, e)
		}
	}
	return
}

func span(tails []domain.EpgEntry) time.Duration {
	var total int64
	for _, e := range tails {
		total += e.EndAt - e.StartAt
	}
	return time.Duration(total) * time.Millisecond
}

// TestExpand_ShedsTheEpisodeBreaksBeforeTheTail is issue #147: the slot's next
// unit does not fit with its breaks, and instead of handing the end of the
// night to the tail filler the block airs the whole episode with fewer breaks.
func TestExpand_ShedsTheEpisodeBreaksBeforeTheTail(t *testing.T) {
	// 30 (first unit, whole) + 29 = 59: the second unit fits only once its two
	// midrolls are gone, and its postroll still fits.
	in := shedInput(59 * time.Minute)
	sinks := newWarningSinks()
	programs, midrolls, postrolls, tails := byKind(shedRun(in, 59*time.Minute, sinks))

	// Three segments of the first episode, then the second episode whole.
	if len(programs) != 4 {
		t.Fatalf("got %d programme entries (%+v), want three segments and one whole episode", len(programs), programs)
	}
	last := programs[len(programs)-1]
	if last.EndAt-last.StartAt != 24*minMs || last.ItemOffsetMs != 0 {
		t.Fatalf("the second unit is %+v, want the episode whole in one entry", last)
	}
	// The first unit's two in-episode breaks, plus the break between the two
	// programmes: the second unit keeps that one and gives up the in-episode
	// pair, which is what the boundary cannot pay for.
	if len(midrolls) != 3 {
		t.Fatalf("got %d midrolls (%+v), want the first unit's two and the break before the second", len(midrolls), midrolls)
	}
	if len(postrolls) != 2 {
		t.Fatalf("got %d postrolls (%+v), want both units to keep theirs", len(postrolls), postrolls)
	}
	if got := span(tails); got != time.Minute {
		t.Fatalf("the tail covers %s (%+v), want the 1-minute leftover", got, tails)
	}
	if len(sinks.tailRuns) != 0 {
		t.Fatalf("got %+v, want no tail run: a minute of filler is a break, not a run of idents", sinks.tailRuns)
	}
	fd := sinks.sheds.byBlock["rot"]
	if fd == nil || fd.midrolls != 2 || fd.dropped != 4*time.Minute || fd.post {
		t.Fatalf("got %+v, want 2 midrolls and 4 minutes of filler shed, postroll kept", fd)
	}
}

// TestExpand_ShedsThePostrollAfterTheMidrolls walks the ladder to its last
// rung: when even a break-free episode barely fits, the postroll is what goes
// and the preroll and the episode are what air.
func TestExpand_ShedsThePostrollAfterTheMidrolls(t *testing.T) {
	// 30 (first unit) + 27.5: 25 of episode and preroll, 1.5 too little for the
	// postroll (28) and 4.5 too little for the midrolls.
	slot := 57*time.Minute + 30*time.Second
	in := shedInput(slot)
	sinks := newWarningSinks()
	programs, midrolls, postrolls, tails := byKind(shedRun(in, slot, sinks))

	if len(programs) != 4 {
		t.Fatalf("got %d programme entries (%+v), want three segments and one whole episode", len(programs), programs)
	}
	if len(midrolls) != 3 {
		t.Fatalf("got %d midrolls, want the first unit's two and the break before the second", len(midrolls))
	}
	if len(postrolls) != 1 {
		t.Fatalf("got %d postrolls, want the first unit's only: the second cannot pay for one", len(postrolls))
	}
	// The 30 seconds left over are shorter than any tail item, so they stay
	// empty rather than becoming a sliver of a pool item.
	if len(tails) != 0 {
		t.Fatalf("got %+v, want no tail item in a 30-second leftover", tails)
	}
	fd := sinks.sheds.byBlock["rot"]
	if fd == nil || fd.midrolls != 2 || !fd.post {
		t.Fatalf("got %+v, want two midrolls and the postroll recorded as shed", fd)
	}
}

// TestExpand_KeepsEveryBreakWhenTheUnitFits pins the other half: a block whose
// units all fit airs them as authored, and nothing is reported.
func TestExpand_KeepsEveryBreakWhenTheUnitFits(t *testing.T) {
	in := shedInput(62 * time.Minute) // 30 + 32, exactly two authored units
	sinks := newWarningSinks()
	programs, midrolls, _, tails := byKind(shedRun(in, 62*time.Minute, sinks))

	// Two episodes in three segments each, their two inner breaks each, and
	// the break between the two programmes.
	if len(programs) != 6 || len(midrolls) != 5 {
		t.Fatalf("got %d programmes and %d midrolls (%+v), want two episodes with two breaks each",
			len(programs), len(midrolls), programs)
	}
	if len(tails) != 0 {
		t.Fatalf("got %+v, want no tail when the units fit", tails)
	}
	if len(sinks.sheds.order) != 0 {
		t.Fatalf("got %+v, want nothing shed when every unit fits", sinks.sheds.byBlock)
	}
}

// TestExpand_DropsTheEpisodeThatFitsEvenWithoutBreaks is the floor of the
// ladder: shedding breaks is not permission to air a fragment, so a slot too
// short for the episode itself still goes to the tail.
func TestExpand_DropsTheEpisodeThatFitsEvenWithoutBreaks(t *testing.T) {
	in := shedInput(20 * time.Minute)
	sinks := newWarningSinks()
	programs, _, _, tails := byKind(shedRun(in, 20*time.Minute, sinks))

	if len(programs) != 0 {
		t.Fatalf("aired a programme the slot cannot hold: %+v", programs)
	}
	if got := span(tails); got != 20*time.Minute {
		t.Fatalf("the slot holds %s of filler (%+v), want all 20 minutes covered by the tail", got, tails)
	}
	if len(sinks.sheds.order) != 0 {
		t.Fatalf("got %+v, want nothing shed when the episode itself does not fit", sinks.sheds.byBlock)
	}
	if len(sinks.tailRuns) == 0 {
		t.Fatalf("got no tail run, want the 20 minutes of filler reported")
	}
}

// TestShedWarnings_NamesTheBlockAndTheCost pins the message an author reads:
// the block, what was given up and what to change.
func TestShedWarnings_NamesTheBlockAndTheCost(t *testing.T) {
	f := newShedFindings()
	f.record("rot", t0, 2, 4*time.Minute, false)
	f.record("rot", t0.Add(time.Hour), 1, 2*time.Minute, false)

	got := f.warnings()
	if len(got) != 1 {
		t.Fatalf("got %+v, want one warning per block", got)
	}
	if got[0].Kind != WarningBreaksShed || got[0].BlockID != "rot" {
		t.Fatalf("got %+v, want the breaks-shed kind on block rot", got[0])
	}
	for _, want := range []string{"up to 2 midrolls", "4.0 min", "2 slots", "fewer breaks than authored"} {
		if !strings.Contains(got[0].Message, want) {
			t.Errorf("message %q does not mention %q", got[0].Message, want)
		}
	}
}

// TestChannelWarnings_IncludesTheShed is the seam to the API: the warning the
// expansion collected reaches the list the endpoint serves.
func TestChannelWarnings_IncludesTheShed(t *testing.T) {
	in := shedInput(59 * time.Minute)
	sinks := newWarningSinks()
	shedRun(in, 59*time.Minute, sinks)

	found := false
	for _, w := range channelWarnings(in, sinks) {
		if w.Kind == WarningBreaksShed && w.BlockID == "rot" {
			found = true
		}
	}
	if !found {
		t.Fatalf("got %+v, want a breaks-shed warning for block rot", channelWarnings(in, sinks))
	}
}

// continuousSeriesShape is a continuous block whose item is a series, the
// shape the channel this was written from airs: 25-minute episodes, a break
// every five minutes, and a slot shorter than the episode.
func continuousSeriesShape(slot time.Duration, policy tailPolicy) channelInput {
	next := t0.Add(slot)
	return channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{
			{ID: "cont", BlockID: "rot", Recurrence: domain.RecurrenceContinuous, Active: true},
			{ID: "s2", BlockID: "cap", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(next.UnixMilli()), Active: true},
		},
		BlockItems: map[string][]domain.BlockItem{
			"rot": {seriesBI("sa", "rot")},
			"cap": {{ID: "b1", BlockID: "cap", Position: 0, CatalogItemID: "cap"}},
		},
		CatalogDuration: map[string]int64{"cap": 10 * minMs, "fill5": 5 * minMs},
		RepeatBlockIDs:  map[string]bool{"rot": true},
		Series: map[string]*seriesRun{"sa": seriesWalk("a", 4, 25*minMs,
			domain.SeriesAmount{Mode: domain.AmountSlotEnd})},
		CutPlanner: cutOffsets,
		FillerRules: []domain.FillerRule{{
			ID: "rtail", Scope: domain.ScopeBlock, ScopeID: "rot", Kind: domain.FillerTail,
			FillerPoolID: "tailpool", Selection: domain.SelectionSequential, MaxFitAttempts: 1,
		}, {
			ID: "rmid", Scope: domain.ScopeBlock, ScopeID: "rot", Kind: domain.FillerMidRoll,
			FillerPoolID: "midpool", Selection: domain.SelectionSequential,
		}},
		PoolItems: map[string][]domain.FillerPoolItem{
			"tailpool": {{ID: "x1", FillerPoolID: "tailpool", CatalogItemID: "fill5", Weight: 1}},
			"midpool":  {{ID: "x2", FillerPoolID: "midpool", CatalogItemID: "fill5", Weight: 1}},
		},
		TailPolicies: map[string]tailPolicy{"rot": policy},
	}
}

// TestExpand_CutPolicyReachesAContinuousBlock is the other half of #145: the
// tail policy could cut the next programme of a looping *occurrence* but not of
// a continuous item, which is the shape the channel that needed it airs. A slot
// shorter than the next episode now airs it cut at a planned break instead of
// handing the night to the tail filler.
func TestExpand_CutPolicyReachesAContinuousBlock(t *testing.T) {
	slot := 22 * time.Minute
	in := continuousSeriesShape(slot, tailPolicy{Kind: domain.TailPolicyCut, CutLimit: 15 * time.Minute})
	sinks := newWarningSinks()
	programs, midrolls, _, tails := byKind(shedRun(in, slot, sinks))

	// The 25-minute episode does not fit in 22 even with no break, so it airs
	// cut at the boundary: the whole slot is programming and there is no tail.
	if len(programs) != 1 || len(midrolls) != 0 {
		t.Fatalf("got %d segments and %d midrolls (%+v), want the episode cut at the boundary",
			len(programs), len(midrolls), programs)
	}
	aired := time.Duration(programs[0].EndAt-programs[0].StartAt) * time.Millisecond
	if aired != slot {
		t.Fatalf("the cut airing is %s, want the %s slot", aired, slot)
	}
	if len(tails) != 0 {
		t.Fatalf("got %+v, want no tail once the cut closes the slot", tails)
	}

	// The same slot without the policy: nothing of the episode airs.
	plain := continuousSeriesShape(slot, tailPolicy{Kind: domain.TailPolicyFiller, CutLimit: 15 * time.Minute})
	plainPrograms, _, _, plainTails := byKind(shedRun(plain, slot, newWarningSinks()))
	if len(plainPrograms) != 0 {
		t.Fatalf("got %+v, want no programme without the policy", plainPrograms)
	}
	if got := span(plainTails); got != 20*time.Minute {
		t.Fatalf("the tail covers %s without the policy, want 20 minutes of 5-minute items", got)
	}
}
