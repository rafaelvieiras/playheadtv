package materializer

import (
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// cutShape is the case #108 describes: a block whose last round cannot close the
// slot. p40 + p35 of a 100-minute slot leaves 25 minutes, and p40b is the next
// programme in the list — the one that does not fit, and that the retired 'cut'
// used to trim to the leftover (issue #162).
func cutShape(policy string) channelInput {
	next := t0.Add(100 * time.Minute)
	var poolItems []domain.FillerPoolItem
	for i := 0; i < 5; i++ {
		id := string(rune('a' + i))
		poolItems = append(poolItems, domain.FillerPoolItem{ID: "x" + id, FillerPoolID: "tailpool", CatalogItemID: "fill" + id, Weight: 1})
	}
	durations := map[string]int64{
		"p40": 40 * minMs, "p35": 35 * minMs, "p40b": 40 * minMs,
		"filla": 5 * minMs, "fillb": 5 * minMs, "fillc": 5 * minMs, "filld": 5 * minMs, "fille": 5 * minMs,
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
				{ID: "b2", BlockID: "blk", Position: 2, CatalogItemID: "p40b"},
			},
			"blk2": {{ID: "b3", BlockID: "blk2", Position: 0, CatalogItemID: "p100"}},
		},
		CatalogDuration: durations,
		DynamicBlockIDs: map[string]bool{"blk": false},
		PoolItems:       map[string][]domain.FillerPoolItem{"tailpool": poolItems},
		FillerRules:     []domain.FillerRule{tailRule(1)},
		TailPolicies:    map[string]string{"blk": policy},
	}
}

// entriesOf expands the input and returns what landed inside the block's slot.
func entriesInWindow(entries []domain.EpgEntry, from, to time.Time) []domain.EpgEntry {
	var out []domain.EpgEntry
	for _, e := range entries {
		if e.StartAt >= from.UnixMilli() && e.StartAt < to.UnixMilli() {
			out = append(out, e)
		}
	}
	return out
}

// TestExpand_ALeftoverNeverAirsAPieceOfTheNextProgramme is the rule issue #162
// establishes: a programme airs whole or does not air at all. The shape is the
// one #108 wrote the cut for — a 100-minute slot whose two whole programmes
// leave 25 minutes, with a 40-minute programme next in the list. The 25 minutes
// go to the tail filler, and no entry of p40b airs, not even the first 25
// minutes of it.
func TestExpand_ALeftoverNeverAirsAPieceOfTheNextProgramme(t *testing.T) {
	for _, tc := range []struct {
		name   string
		policy string
	}{
		{name: "the default policy", policy: domain.TailPolicyFiller},
		{name: "no policy at all", policy: ""},
		{name: "a row still storing the retired cut", policy: domain.TailPolicyCut},
	} {
		t.Run(tc.name, func(t *testing.T) {
			in := cutShape(tc.policy)
			entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(100*time.Minute))

			var tails int
			for _, e := range entries {
				if e.Kind == domain.EpgProgram && e.CatalogItemID == "p40b" {
					t.Fatalf("aired a piece of a programme: %+v", e)
				}
				if e.Kind == domain.EpgTail {
					tails++
				}
			}
			if len(entries) != 2+5 || tails != 5 {
				t.Fatalf("got %d entries (%d of them tail), want the two whole programmes and 5 tail items", len(entries), tails)
			}
		})
	}
}

func TestExpand_SkipLeavesTheHoleAndReportsIt(t *testing.T) {
	in := cutShape(domain.TailPolicySkip)
	sinks := newWarningSinks()
	in.Budget, in.Residuals, in.TailRuns = sinks.findings, &sinks.residuals, &sinks.tailRuns
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(100*time.Minute))

	if len(entries) != 2 {
		t.Fatalf("got %d entries (%+v), want the two whole programmes and nothing else", len(entries), entries)
	}
	if len(sinks.residuals) != 1 || sinks.residuals[0].Length != 25*time.Minute {
		t.Fatalf("got %+v, want the 25-minute hole reported as a residual", sinks.residuals)
	}
	if len(sinks.tailRuns) != 0 {
		t.Fatalf("got %+v, want no tail run when the policy leaves the slot empty", sinks.tailRuns)
	}
}

// TestTailSkipped_OnlySkipLeavesTheHole: the retired 'cut' reads as filler, and
// a block with no policy at all keeps the default, which fills.
func TestTailSkipped_OnlySkipLeavesTheHole(t *testing.T) {
	in := channelInput{}
	if in.tailSkipped("blk") {
		t.Fatalf("a block with no policy kept the hole, want the filler default")
	}
	in.TailPolicies = map[string]string{"blk": domain.TailPolicySkip}
	if !in.tailSkipped("blk") {
		t.Fatalf("the skip policy did not leave the hole")
	}
	// The loader resolves 'cut' to filler, but the expansion has to read the raw
	// value the same way: only 'skip' leaves a hole (issue #162).
	in.TailPolicies = map[string]string{"blk": domain.TailPolicyCut}
	if in.tailSkipped("blk") {
		t.Fatalf("the retired cut left a hole, want the filler it reads as")
	}
}

// TestExpand_ARetiredCutLeavesTheHoleFreeOnTheLoopingPath: the rule holds on the
// path where the next programme comes from the rotation cursor rather than from
// a list position, which is where #145 had to add the policy by hand.
func TestExpand_ARetiredCutLeavesTheHoleFreeOnTheLoopingPath(t *testing.T) {
	in := tailShape(true, 5*minMs, 5*minMs, 5*minMs, 5*minMs, 5*minMs)
	in.TailPolicies = map[string]string{"blk": domain.TailPolicyCut}
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(100*time.Minute), newSelectionState()), t0, t0.Add(100*time.Minute))

	for _, e := range entries {
		if e.Kind != domain.EpgProgram {
			continue
		}
		if dur := e.EndAt - e.StartAt; dur < in.CatalogDuration[e.CatalogItemID] {
			t.Fatalf("aired %s ms of a %s ms programme: %+v", time.Duration(dur)*time.Millisecond,
				time.Duration(in.CatalogDuration[e.CatalogItemID])*time.Millisecond, e)
		}
	}
}
