package materializer

import (
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// The tail of a slot is what is left when no whole programme fits before the
// boundary (issue #108). Two policies survive issue #162, both of them whole
// outcomes:
//
//   - filler (the default): the block's tail filler covers the stretch with
//     whole pool items, and the channel fallback takes whatever the pool cannot.
//   - skip: nothing covers it, and the guide keeps the hole (unfilled-slot).
//
// The third policy, cut, is retired. It aired a piece of the next programme and
// ended it on the boundary — two minutes of an episode, which is not television
// and which the guide could not even describe as a fragment. A stored block
// still carrying it reads as filler (domain.Block.EffectiveTailPolicy) and is
// reported once per channel with a tail-policy-retired warning, so the behaviour
// change is visible to the operator who stored it.
//
// With neither a cut nor a skipped programme, the tail has exactly one job left:
// decide between filler and a hole. Nothing here airs programming.

// tailSkipped reports whether the block's leftover is left as a hole instead of
// being covered. A block with no policy, or with the retired 'cut', is covered:
// 'skip' is the only one that does not fill.
func (in channelInput) tailSkipped(blockID string) bool {
	return in.TailPolicies[blockID] == domain.TailPolicySkip
}

// autoFit reports whether the block lets the materializer give breaks up beyond
// what fitting the current programme requires — the setting that lets one more
// whole programme into the slot (issue #162). Off unless the block says so.
func (in channelInput) autoFit(blockID string) bool {
	return in.AutoFit[blockID]
}

// nextEpisodeFitsWhole reports whether the next episode of run still fits
// whole before end. It only plans: nextRound and adoptAt move the walk, but the
// episode is spent by commit alone, so asking here costs the series nothing.
//
// It answers the question a visit that ended by its own amount leaves behind —
// "is there still a programme to air before the boundary?" — so the caller can
// hand the leftover to the block's tail instead of airing a midroll that would
// eat the time the filler needs (issue #158).
func (in channelInput) nextEpisodeFitsWhole(run *seriesRun, start, end time.Time) bool {
	slot, ok := run.plan(start.UnixMilli())
	if !ok || slot.Skip {
		return false
	}
	return !start.Add(time.Duration(slot.Episode.DurationMs) * time.Millisecond).After(end)
}
