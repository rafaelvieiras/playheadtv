package materializer

import (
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

// seriesTail is one series airing the policy could put at the boundary: the
// entries, and what the airing costs the series in dropped programme.
//
// commit is the walk advancing, kept apart from the planning because the policy
// looks at every item of the block before it spends one: probing must not
// consume an episode of a series that does not air.
type seriesTail struct {
	entries []domain.EpgEntry
	loss    time.Duration
	run     *seriesRun
	slot    seriesSlot
}

// planTailCutSeries is tailCutSeries without the commit: it says what airing
// the series would produce at the boundary and what that airing throws away,
// leaving the walk where it is until the caller picks the airing it wants.
//
// The episode cannot end at an arbitrary instant: it ends on the boundary, cut
// through the last break that still fits, so the airing never stops mid-scene
// (the shared primitive is segmenter.splitWithin, the one the budget uses).
//
// It refuses — and the block keeps the filler behaviour — when the policy is
// not cut, the item is not a series, the leftover is shorter than
// minTailCutAir, the episode fits whole (the loop's business, not this
// policy's), or the cut would take more than the block's limit off the end.
func (in channelInput) planTailCutSeries(bi domain.BlockItem, mid *midrollSource, rotIdx *int, start, end time.Time, policy tailPolicy, sourceScheduleItemID *string, generatedAt int64) (seriesTail, bool) {
	if policy.Kind != domain.TailPolicyCut || !bi.IsWalked() {
		return seriesTail{}, false
	}
	run := in.Series[bi.ID]
	if run == nil || run.empty() {
		return seriesTail{}, false
	}
	if end.Sub(start) < minTailCutAir {
		return seriesTail{}, false
	}
	slot, ok := run.plan(start.UnixMilli())
	if !ok || slot.Skip {
		return seriesTail{}, false
	}
	durMs := slot.Episode.DurationMs
	// An episode that fits the leftover is still this policy's business when the
	// unit did not: the callers only ask after the block failed to air it, and a
	// 29-minute episode in a 30-minute slot fails on its breaks, not on its
	// length. The airing below then returns the whole programme (cutShort zero),
	// which the scan prefers over any cut. Refusing here is what left a
	// half-hour of a Fox Kids slot to the bumpers with the episode barely too
	// long by its own breaks (issue #147).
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
		return seriesTail{}, false
	}
	if spanEnd(res.entries).Sub(start) < minTailCutAir {
		return seriesTail{}, false
	}
	if res.cutShort > policy.CutLimit {
		return seriesTail{}, false
	}
	return seriesTail{entries: res.entries, loss: res.cutShort, run: run, slot: slot}, true
}

// nextEpisodeFitsWhole reports whether the next episode of run still fits
// whole before end. It only plans: nextRound and adoptAt move the walk, but the
// episode is spent by commit alone, so asking here costs the series nothing.
//
// It answers the question a visit that ended by its own amount leaves behind —
// "is there still a programme to air before the boundary?" — so the caller can
// hand the leftover to the block's tail policy instead of airing a midroll that
// would eat the time the policy needs (issue #153).
func (in channelInput) nextEpisodeFitsWhole(run *seriesRun, start, end time.Time) bool {
	slot, ok := run.plan(start.UnixMilli())
	if !ok || slot.Skip {
		return false
	}
	return !start.Add(time.Duration(slot.Episode.DurationMs) * time.Millisecond).After(end)
}

// tailCutSeries is planTailCutSeries for a caller that has already decided this
// is the airing it wants: a timed occurrence's leftover, where the item is
// fixed by the schedule and there is no rotation to look further along. It
// spends the episode the plan holds.
func (in channelInput) tailCutSeries(bi domain.BlockItem, mid *midrollSource, rotIdx *int, start, end time.Time, policy tailPolicy, sourceScheduleItemID *string, generatedAt int64) ([]domain.EpgEntry, bool) {
	cand, ok := in.planTailCutSeries(bi, mid, rotIdx, start, end, policy, sourceScheduleItemID, generatedAt)
	if !ok {
		return nil, false
	}
	cand.run.commit(start.UnixMilli(), cand.slot)
	return cand.entries, true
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
//
// The item the cursor stopped on does not get the first and only chance: what
// the boundary needs is a programme that fits, and the rotation is a set of
// them. A 44-minute episode facing an eight-minute leftover loses 37 minutes of
// itself to the cut while the next item of the same block may lose three, so
// every walked item of the block is planned and the least expensive airing is
// the one that airs — the leftover stays covered by programming and the series
// that does not air keeps its episode for the next pass (issue #147).
func (in channelInput) cutLoopTail(items []domain.BlockItem, cursorIdx int, mid *midrollSource, start, end time.Time, policy tailPolicy, sourceScheduleItemID *string, generatedAt int64) (loopTail, bool) {
	if policy.Kind != domain.TailPolicyCut || len(items) == 0 || cursorIdx < 0 {
		return loopTail{}, false
	}
	// The rotation cursor is stored unwrapped (a one-item block has to tell a
	// finished visit from a running one), so it wraps here, exactly as
	// fillLoopingBlock reads it.
	cursor := cursorIdx % len(items)

	var best *seriesTail
	for k := 0; k < len(items); k++ {
		bi := items[(cursor+k)%len(items)]
		if !bi.IsWalked() {
			continue
		}
		// Whatever airs, the loop resumes on the item it stopped on: the
		// episodes this airing does not touch were only planned, never spent.
		rot := cursor
		cand, ok := in.planTailCutSeries(bi, mid, &rot, start, end, policy, sourceScheduleItemID, generatedAt)
		if !ok {
			continue
		}
		if best == nil || cand.loss < best.loss {
			chosen := cand
			best = &chosen
		}
	}
	if best != nil {
		best.run.commit(start.UnixMilli(), best.slot)
		return loopTail{entries: best.entries, next: cursorIdx}, true
	}

	// Nothing in the rotation survives the cut: a fixed item at the cursor still
	// gets the chance the loop always gave it.
	bi := items[cursor]
	if bi.IsWalked() {
		return loopTail{}, false
	}
	entry, ok := in.tailCutEntry(bi, policy, start, end, sourceScheduleItemID, generatedAt)
	if !ok {
		return loopTail{}, false
	}
	return loopTail{entries: []domain.EpgEntry{entry}, next: cursorIdx + 1}, true
}
