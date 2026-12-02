package materializer

import (
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// bandSlotInput is the shape channel 101's evening band has: one timed
// occurrence of slot minutes holding a manual block whose only item is a series
// with a count amount, so the visit ends by itself as soon as it airs what it
// promised. The block repeats, so the list wraps and the next lap is what meets
// the leftover.
//
//	30-minute slot, 21-minute episode, 1-minute preroll, one 2-minute midroll,
//	1-minute postroll, tail policy cut with a 30-minute limit.
func bandSlotInput(slot time.Duration, epDur int64) channelInput {
	next := t0.Add(slot)
	durations := map[string]int64{
		"pre": 1 * minMs, "mid": 2 * minMs, "post": 1 * minMs, "tail": 1 * minMs,
		"after": 30 * minMs,
	}
	return channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{
			{ID: "s1", BlockID: "blk", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(t0.UnixMilli()), Active: true},
			{ID: "s2", BlockID: "after", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(next.UnixMilli()), Active: true},
		},
		BlockItems: map[string][]domain.BlockItem{
			"blk":   {seriesBI("sa", "blk")},
			"after": {{ID: "b2", BlockID: "after", Position: 0, CatalogItemID: "after"}},
		},
		CatalogDuration: durations,
		RepeatBlockIDs:  map[string]bool{"blk": true},
		PoolItems: map[string][]domain.FillerPoolItem{
			"prepool":  {{ID: "pp", FillerPoolID: "prepool", CatalogItemID: "pre", Weight: 1}},
			"midpool":  {{ID: "pm", FillerPoolID: "midpool", CatalogItemID: "mid", Weight: 1}},
			"postpool": {{ID: "po", FillerPoolID: "postpool", CatalogItemID: "post", Weight: 1}},
			"tailpool": {{ID: "pt", FillerPoolID: "tailpool", CatalogItemID: "tail", Weight: 1}},
		},
		FillerRules: []domain.FillerRule{
			{ID: "rpre", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerPreRoll, FillerPoolID: "prepool", Selection: domain.SelectionSequential},
			{ID: "rmid", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerMidRoll, FillerPoolID: "midpool", Selection: domain.SelectionSequential},
			{ID: "rpost", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerPostRoll, FillerPoolID: "postpool", Selection: domain.SelectionSequential},
			{ID: "rtail", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerTail, FillerPoolID: "tailpool", Selection: domain.SelectionSequential},
		},
		CutPlanner: fixedCuts{7 * minMs, 14 * minMs},
		Series:     map[string]*seriesRun{"sa": seriesWalk("a", 6, epDur, domain.SeriesAmount{Mode: domain.AmountCount, Count: 1})},
		TailPolicies: map[string]tailPolicy{
			"blk": {Kind: domain.TailPolicyCut, CutLimit: 30 * time.Minute},
		},
	}
}

// A block whose visit ends by its own amount still owes the slot the tail
// policy: the leftover goes to the next episode of the series cut at the
// boundary, not to the bumpers. Cutting is filling here — the airing never
// reaches past the boundary, so the following occurrence keeps its own start.
func TestTailPolicy_CutFillsTheSlotAfterACountVisit(t *testing.T) {
	in := bandSlotInput(30*time.Minute, 21*minMs)
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(30*time.Minute))

	programs, _, _, tails := byKind(entries)
	if len(tails) != 0 {
		t.Fatalf("the slot still ends in %d tail filler entries (%s min), want the next episode cut at the boundary",
			len(tails), span(tails))
	}
	last := programs[len(programs)-1]
	if last.CatalogItemID != "a02" {
		t.Fatalf("the last programme is %s, want the second episode cut at the boundary", last.CatalogItemID)
	}
	if last.EndAt != t0.Add(29*time.Minute).UnixMilli() {
		t.Fatalf("the cut airing ends at %s, want it to stop where the postroll starts (t0+29m)",
			time.UnixMilli(last.EndAt).UTC().Format("15:04:05"))
	}
	if !in.Series["sa"].played["a02"] {
		t.Fatalf("the cut episode was not committed, so the rotation would air it again")
	}
}

// The guard must not cut what the slot can still hold whole: when the next
// episode fits, the midroll between the two laps airs as it always did and the
// episode plays in full, landing on the postroll. Two 12-minute episodes and
// their breaks fill a 30-minute slot exactly, so there is no leftover to hand to
// the policy at all.
func TestTailPolicy_TheMidrollStillAirsWhenTheNextEpisodeFits(t *testing.T) {
	in := bandSlotInput(30*time.Minute, 12*minMs)
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(30*time.Minute))

	programs, midrolls, _, tails := byKind(entries)
	if len(midrolls) < 2 {
		t.Fatalf("only %d midroll(s) aired, want the breaks inside a01 and between the two episodes", len(midrolls))
	}
	if len(tails) != 0 {
		t.Fatalf("%s of tail filler aired, want the slot closed by programming", span(tails))
	}
	// A cut rule splits an episode into segments, so the same id can repeat: what
	// matters is the order of the episodes and that the last one aired whole.
	var order []string
	for _, p := range programs {
		if len(order) == 0 || order[len(order)-1] != p.CatalogItemID {
			order = append(order, p.CatalogItemID)
		}
	}
	if len(order) != 2 || order[0] != "a01" || order[1] != "a02" {
		t.Fatalf("aired %v, want a01 then a02", order)
	}
	last := programs[len(programs)-1]
	if last.EndAt != t0.Add(29*time.Minute).UnixMilli() {
		t.Fatalf("the last episode ends at %s, want it whole up to the postroll (t0+29m)",
			time.UnixMilli(last.EndAt).UTC().Format("15:04:05"))
	}
	if d := time.Duration(last.EndAt-last.StartAt) * time.Millisecond; d != 12*time.Minute {
		t.Fatalf("the last episode aired %s, want 12 minutes", d)
	}
}

// The same shape with a block that has no tail policy keeps the old behaviour:
// the leftover is filler. The policy is the block's choice, not a default.
func TestTailPolicy_FillerCoversTheSlotAfterACountVisit(t *testing.T) {
	in := bandSlotInput(30*time.Minute, 21*minMs)
	in.TailPolicies = nil
	entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(30*time.Minute))

	_, _, _, tails := byKind(entries)
	if len(tails) == 0 {
		t.Fatalf("a block with no tail policy left no filler behind, want the bumpers to cover the leftover")
	}
}
