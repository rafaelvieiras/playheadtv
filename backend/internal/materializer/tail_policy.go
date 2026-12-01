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
// A series item, a walked item or anything carrying its own budget is not cut:
// which episode to cut and how the visit's budget absorbs it is a question this
// setting does not answer, so it keeps the filler behaviour.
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

// cutLoopTail is tailCutEntry for a looping block, which knows the next
// programme by its rotation cursor rather than by a list position. It returns
// nil when the policy, the item or the cut does not qualify, and the caller
// falls back to whatever covers the leftover otherwise.
func (in channelInput) cutLoopTail(items []domain.BlockItem, cursorIdx int, start, end time.Time, policy tailPolicy, sourceScheduleItemID *string, generatedAt int64) *domain.EpgEntry {
	if policy.Kind != domain.TailPolicyCut || len(items) == 0 {
		return nil
	}
	if cursorIdx < 0 {
		return nil
	}
	// The rotation cursor is stored unwrapped (a one-item block has to tell a
	// finished visit from a running one), so it wraps here, exactly as
	// fillLoopingBlock reads it.
	idx := cursorIdx % len(items)
	entry, ok := in.tailCutEntry(items[idx], policy, start, end, sourceScheduleItemID, generatedAt)
	if !ok {
		return nil
	}
	return &entry
}
