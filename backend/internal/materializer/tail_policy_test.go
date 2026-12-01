package materializer

import (
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// cutShape is the case #108 describes: a block whose last round cannot close the
// slot. p40 + p35 of a 100-minute slot leaves 25 minutes, and p40b is the next
// programme in the list — the one that does not fit and that 'cut' trims.
func cutShape(policy tailPolicy) channelInput {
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
		TailPolicies:    map[string]tailPolicy{"blk": policy},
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

func TestExpand_CutAirsTheNextProgrammeAtTheBoundary(t *testing.T) {
	in := cutShape(tailPolicy{Kind: domain.TailPolicyCut, CutLimit: 20 * time.Minute})
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(100*time.Minute))

	if len(entries) != 3 {
		t.Fatalf("got %d entries (%+v), want the two whole programmes and the cut one", len(entries), entries)
	}
	last := entries[2]
	if last.Kind != domain.EpgProgram || last.CatalogItemID != "p40b" {
		t.Fatalf("got %+v, want p40b as programming", last)
	}
	if last.StartAt != t0.Add(75*time.Minute).UnixMilli() || last.EndAt != t0.Add(100*time.Minute).UnixMilli() {
		t.Fatalf("the cut entry covers %s..%s, want the leftover ends exactly at the boundary",
			time.UnixMilli(last.StartAt), time.UnixMilli(last.EndAt))
	}
	for _, e := range entries {
		if e.Kind == domain.EpgTail {
			t.Fatalf("the cut left filler in the slot: %+v", e)
		}
	}
}

func TestExpand_CutFallsBackToTheTailWhenTheCutIsTooLong(t *testing.T) {
	// The leftover is 25 minutes and the next programme 40: cutting it would
	// throw away 15. With a limit of 5 that is a fragment, not television, so
	// the block keeps the filler behaviour.
	in := cutShape(tailPolicy{Kind: domain.TailPolicyCut, CutLimit: 5 * time.Minute})
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(100*time.Minute))

	tails := 0
	for _, e := range entries {
		if e.Kind == domain.EpgTail {
			tails++
		}
		if e.Kind == domain.EpgProgram && e.CatalogItemID == "p40b" {
			t.Fatalf("cut a programme it should have refused: %+v", e)
		}
	}
	if tails != 5 {
		t.Fatalf("got %d tail entries (%+v), want 5 of 5 minutes", tails, entries)
	}
}

func TestExpand_SkipLeavesTheHoleAndReportsIt(t *testing.T) {
	in := cutShape(tailPolicy{Kind: domain.TailPolicySkip, CutLimit: 20 * time.Minute})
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

func TestTailPolicyOf_DefaultsToFiller(t *testing.T) {
	in := channelInput{}
	if got := in.tailPolicyOf("blk"); got.Kind != domain.TailPolicyFiller || got.CutLimit != time.Duration(domain.DefaultTailCutMs)*time.Millisecond {
		t.Fatalf("got %+v, want the filler default with the default limit", got)
	}
	in.TailPolicies = map[string]tailPolicy{"blk": {Kind: domain.TailPolicyCut}}
	if got := in.tailPolicyOf("blk"); got.CutLimit <= 0 {
		t.Fatalf("got %+v, want a positive default limit for a policy stored without one", got)
	}
}

// TestExpand_CutClosesADynamicBlockToo: the same policy has to work on the
// looping path, where the next programme comes from the rotation cursor rather
// than from a list position.
func TestExpand_CutClosesADynamicBlockToo(t *testing.T) {
	in := tailShape(true, 5*minMs, 5*minMs, 5*minMs, 5*minMs, 5*minMs)
	in.TailPolicies = map[string]tailPolicy{"blk": {Kind: domain.TailPolicyCut, CutLimit: 20 * time.Minute}}
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(100*time.Minute), newSelectionState()), t0, t0.Add(100*time.Minute))

	if len(entries) != 3 {
		t.Fatalf("got %d entries (%+v), want two whole programmes and the cut one", len(entries), entries)
	}
	last := entries[2]
	if last.Kind != domain.EpgProgram || last.CatalogItemID != "p40" || last.EndAt != t0.Add(100*time.Minute).UnixMilli() {
		t.Fatalf("got %+v, want the rotation's next programme cut at the boundary", last)
	}
}
