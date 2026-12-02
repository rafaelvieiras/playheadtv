package materializer

import (
	"fmt"
	"os"
	"time"

	"github.com/google/uuid"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// The tail of a slot is what is left when no whole programme fits before the
// boundary. It used to have exactly one behaviour: the tail filler covered it
// with whole pool items, however many short ones it took, and nothing told the
// author that twenty minutes of idents were airing at midnight (issue #108).
// The warning makes that visible; this file is the choice that makes it go
// away.

// minTailCutAir is the shortest stretch of a cut programme worth airing. Below
// it the cut is not television, it is a title card, and the block keeps the
// filler behaviour.
const minTailCutAir = 2 * time.Minute

// tailPolicy is a block's answer to "no whole programme fits the end of the
// slot", resolved by the loader from block.tail_policy and
// block.tail_cut_limit_ms.
type tailPolicy struct {
	// Kind is domain.TailPolicyFiller, TailPolicyCut or TailPolicySkip.
	Kind string
	// CutLimit is how much of the programme TailPolicyCut may cut off its end
	// (default domain.DefaultTailCutMs). Ignored by the other kinds.
	CutLimit time.Duration
}

// tailPolicyOf returns the block's tail policy. A block that carries none (no
// setting, or a base layer built from a partial input) keeps the behaviour
// every block had before the setting existed.
func (in channelInput) tailPolicyOf(blockID string) tailPolicy {
	if p, ok := in.TailPolicies[blockID]; ok && p.Kind != "" {
		if p.CutLimit <= 0 {
			p.CutLimit = time.Duration(domain.DefaultTailCutMs) * time.Millisecond
		}
		return p
	}
	return tailPolicy{Kind: domain.TailPolicyFiller, CutLimit: time.Duration(domain.DefaultTailCutMs) * time.Millisecond}
}

// tailCutEntry airs bi cut at end, when the block's policy allows it: a plain
// catalog item that did not fit whole (it would have aired otherwise), whose
// cut is no longer than the block's limit and whose remaining part is worth
// airing. The entry ends exactly at end, so the boundary stays the boundary.
//
// A series item is not cut by tailCutEntry: which episode to cut and how the
// visit's budget absorbs it is a different question, answered by
// tailCutSeries (issue #145). This one keeps the filler behaviour for them.
func (in channelInput) tailCutEntry(bi domain.BlockItem, policy tailPolicy, start, end time.Time, sourceScheduleItemID *string, generatedAt int64) (domain.EpgEntry, bool) {
	if policy.Kind != domain.TailPolicyCut || bi.IsWalked() || bi.CatalogItemID == "" {
		return domain.EpgEntry{}, false
	}
	air := end.Sub(start)
	if air < minTailCutAir {
		return domain.EpgEntry{}, false
	}
	dur := time.Duration(effectiveDuration(bi, in.CatalogDuration)) * time.Millisecond
	if dur <= air {
		// It fits whole: not this policy's business.
		return domain.EpgEntry{}, false
	}
	if cut := dur - air; cut > policy.CutLimit {
		// Cutting that much would leave a fragment. The limit is what keeps
		// "cut" from becoming "air the first two minutes of a film".
		return domain.EpgEntry{}, false
	}
	return domain.EpgEntry{
		ID:                   uuid.NewString(),
		TenantID:             in.TenantID,
		ChannelID:            in.ChannelID,
		Kind:                 domain.EpgProgram,
		CatalogItemID:        bi.CatalogItemID,
		StartAt:              start.UnixMilli(),
		EndAt:                end.UnixMilli(),
		SourceScheduleItemID: sourceScheduleItemID,
		GeneratedAt:          generatedAt,
	}, true
}

// tailCutSeries airs the next episode of a series item cut at the boundary,
// when the block's tail policy allows it. It is the series half of
// tailCutEntry: a block of series items is the normal way a channel is
// authored, and until it reached them 'cut' was a no-op on the block that
// needed it most (issue #145).
//
// The episode cannot end at an arbitrary instant: it ends on the last cut its
// planner planned that still fits, so the airing stops at an authored boundary
// and never mid-scene (the shared primitive is segmenter.trimAtCuts). The
// episode counts as aired, so the next visit of the series starts after it.
//
// It refuses — and the block keeps the filler behaviour — when the policy is
// not cut, the item is not a series, the leftover is shorter than
// minTailCutAir, the cut would take more than the block's limit off the end,
// or the episode has no planned cut before the boundary.
func dbgTail(where, why string, bi domain.BlockItem, start, end time.Time, extra string) {
	if os.Getenv("PH_DEBUG_TAIL") == "" {
		return
	}
	fmt.Fprintf(os.Stderr, "DBGTAIL %s item=%q why=%s left=%v %s\n", where, func() string { if bi.Series != nil { return bi.Series.SeriesTitle }; return bi.CatalogItemID }(), why, end.Sub(start).Round(time.Second), extra)
}

func (in channelInput) tailCutSeries(bi domain.BlockItem, mid *midrollSource, rotIdx *int, start, end time.Time, policy tailPolicy, sourceScheduleItemID *string, generatedAt int64) ([]domain.EpgEntry, bool) {
	if policy.Kind != domain.TailPolicyCut || !bi.IsWalked() {
		dbgTail("series", "not-cut-or-not-walked", bi, start, end, "")
		return nil, false
	}
	run := in.Series[bi.ID]
	if run == nil || run.empty() {
		dbgTail("series", "run-empty", bi, start, end, "")
		return nil, false
	}
	if end.Sub(start) < minTailCutAir {
		dbgTail("series", "leftover-too-short", bi, start, end, "")
		return nil, false
	}
	slot, ok := run.plan(start.UnixMilli())
	if !ok || slot.Skip {
		dbgTail("series", "no-plan-or-skip", bi, start, end, "")
		return nil, false
	}
	durMs := slot.Episode.DurationMs
	if durMs <= end.Sub(start).Milliseconds() {
		// It fits whole: not this policy's business.
		dbgTail("series", "episode-fits-whole", bi, start, end, fmt.Sprintf("ep=%dms title=%q", durMs, slot.Episode.Title))
		return nil, false
	}
	cycle := slot.Cycle
	var round *int
	if run.il != nil {
		rd := slot.Round
		round = &rd
	}
	itemID := bi.ID
	prog := domain.EpgEntry{
		ID:                   uuid.NewString(),
		TenantID:             in.TenantID,
		ChannelID:            in.ChannelID,
		Kind:                 domain.EpgProgram,
		CatalogItemID:        slot.Episode.ID,
		StartAt:              start.UnixMilli(),
		EndAt:                start.Add(time.Duration(durMs) * time.Millisecond).UnixMilli(),
		SourceScheduleItemID: sourceScheduleItemID,
		GeneratedAt:          generatedAt,
		SourceBlockItemID:    &itemID,
		SeriesCycle:          &cycle,
		SeriesRound:          round,
	}
	if rotIdx != nil {
		r := *rotIdx
		prog.RotationNext = &r
	}
	// The airing has to end on the boundary, not as early as a break allows:
	// ending on the last planned cut leaves up to a segment plus a break of the
	// slot uncovered, which the filler then covers — the seam this policy
	// exists to close. splitWithin gives the breaks up first and cuts the item
	// only when even a break-free airing would run past the boundary, which is
	// exactly what the same policy does to a catalog item (issue #108/#144).
	seg := segmenter{planner: in.CutPlanner, mid: mid, channelID: in.ChannelID, blockID: bi.BlockID}
	res := seg.splitWithin(prog, end, true)
	if !res.aired || len(res.entries) == 0 {
		dbgTail("series", "split-aired-nothing", bi, start, end, "")
		return nil, false
	}
	if spanEnd(res.entries).Sub(start) < minTailCutAir {
		dbgTail("series", "cut-airing-too-short", bi, start, end, "")
		return nil, false
	}
	if res.cutShort > policy.CutLimit {
		dbgTail("series", "over-the-limit", bi, start, end, fmt.Sprintf("cutShort=%v limit=%v", res.cutShort, policy.CutLimit))
		return nil, false
	}
	run.commit(start.UnixMilli(), slot)
	return res.entries, true
}

// loopTail is what a looping block's tail policy airs at the boundary: the
// entries, and where the rotation stands after them.
type loopTail struct {
	entries []domain.EpgEntry
	// next is the rotation position the next pass resumes from. A cut catalog
	// item has aired, so the loop moves past it; a cut episode leaves the loop
	// on its item (the episode-level rotation advanced on its own, through the
	// rows this airing writes).
	next int
}

// cutLoopTail is tailCutEntry for a looping block, which knows the next
// programme by its rotation cursor rather than by a list position. It returns
// false when the policy, the item or the cut does not qualify, and the caller
// falls back to whatever covers the leftover otherwise.
func (in channelInput) cutLoopTail(items []domain.BlockItem, cursorIdx int, mid *midrollSource, start, end time.Time, policy tailPolicy, sourceScheduleItemID *string, generatedAt int64) (loopTail, bool) {
	if policy.Kind != domain.TailPolicyCut || len(items) == 0 || cursorIdx < 0 {
		return loopTail{}, false
	}
	// The rotation cursor is stored unwrapped (a one-item block has to tell a
	// finished visit from a running one), so it wraps here, exactly as
	// fillLoopingBlock reads it.
	idx := cursorIdx % len(items)
	bi := items[idx]
	fmt.Fprintf(os.Stderr, "DBGTAIL cursor idx=%d of %d item=%q left=%v policy=%s limit=%v\n", idx, len(items), func() string { if bi.Series != nil { return bi.Series.SeriesTitle }; return bi.CatalogItemID }(), end.Sub(start).Round(time.Second), policy.Kind, policy.CutLimit)
	if bi.IsWalked() {
		rot := idx
		if entries, ok := in.tailCutSeries(bi, mid, &rot, start, end, policy, sourceScheduleItemID, generatedAt); ok {
			return loopTail{entries: entries, next: cursorIdx}, true
		}
		return loopTail{}, false
	}
	entry, ok := in.tailCutEntry(bi, policy, start, end, sourceScheduleItemID, generatedAt)
	if !ok {
		return loopTail{}, false
	}
	return loopTail{entries: []domain.EpgEntry{entry}, next: cursorIdx + 1}, true
}
