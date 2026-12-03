package materializer

import (
	"fmt"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// fillerShareLimit is the share of a slot's airtime the filler may take before
// the block is reported (issue #162). It is a different question from
// fillerRatioLimit: that one compares the authored breaks against the shortest
// programme, before anything airs; this one measures what the slot really
// turned into, programme and filler, over one occurrence.
const fillerShareLimit = 0.4

// occupancy is what one occurrence's slot was made of: how long the slot was,
// how much of it a programme covered, how much filler did, and what the
// programmes and the filler actually were.
type occupancy struct {
	BlockID string
	Slot    time.Duration
	Program time.Duration
	Filler  time.Duration
	// Programs is how many programme entries aired in the slot, and Shortest
	// the length of the shortest of them: the two numbers that say whether
	// another one could have fitted.
	Programs int
	Shortest time.Duration
}

// noteOccupancy measures one slot for the filler-share warning (issue #162):
// span is the slot the block was given, entries what it aired in it. Only the
// slot's own span counts, so an airing that ran past its boundary is not
// counted twice by the occurrence that follows.
func noteOccupancy(dst *[]occupancy, blockID string, span time.Duration, entries []domain.EpgEntry) {
	if dst == nil || blockID == "" || span <= 0 || len(entries) == 0 {
		return
	}
	o := occupancy{BlockID: blockID, Slot: span}
	for _, e := range entries {
		d := time.Duration(e.EndAt-e.StartAt) * time.Millisecond
		if d <= 0 {
			continue
		}
		if e.Kind != domain.EpgProgram {
			o.Filler += d
			continue
		}
		o.Program += d
		o.Programs++
		if o.Shortest == 0 || d < o.Shortest {
			o.Shortest = d
		}
	}
	if o.Program == 0 && o.Filler == 0 {
		return
	}
	*dst = append(*dst, o)
}

// fillerShareWarnings reports the blocks that air mostly filler: their slots
// hold a programme and then breaks and idents take the rest, which nothing else
// says (issue #162 — a 30-minute slot with 12-minute episodes is 40% programme
// and 60% filler when the breaks do not leave room for the second episode).
//
// A slot that airs no programme at all is not reported here: that is what the
// tail-filler and unfilled-slot warnings already say, and repeating it would
// bury the case this one exists for — a block that has a programme to air and
// cannot fit the next one.
//
// It keeps the worst occurrence per block, with the numbers of that occurrence:
// a warning about a slot needs the slot's own numbers to be actionable.
func (in channelInput) fillerShareWarnings(found []occupancy) []Warning {
	worst := map[string]occupancy{}
	var order []string
	for _, o := range found {
		if o.Program == 0 {
			continue
		}
		if share := float64(o.Filler) / float64(o.Slot); share <= fillerShareLimit {
			continue
		}
		prev, ok := worst[o.BlockID]
		if !ok {
			order = append(order, o.BlockID)
			worst[o.BlockID] = o
			continue
		}
		if float64(o.Filler)/float64(o.Slot) > float64(prev.Filler)/float64(prev.Slot) {
			worst[o.BlockID] = o
		}
	}
	var out []Warning
	for _, blockID := range order {
		o := worst[blockID]
		out = append(out, Warning{
			Kind:    WarningFillerShare,
			BlockID: blockID,
			Message: in.fillerShareMessage(o),
		})
	}
	return out
}

// fillerShareMessage says what the slot was made of and what to change, with
// the numbers an author needs to decide: "too much filler" on its own gives
// them nothing to act on.
func (in channelInput) fillerShareMessage(o occupancy) string {
	programs := fmt.Sprintf("%d programme", o.Programs)
	if o.Programs != 1 {
		programs = fmt.Sprintf("%d programmes", o.Programs)
	}
	msg := fmt.Sprintf("this block's slot is %s long and airs %s of programme against %s of filler (%s of %s): its breaks and idents take more of the slot than the programmes do.",
		formatMs(o.Slot.Milliseconds()), formatMs(o.Program.Milliseconds()), formatMs(o.Filler.Milliseconds()), programs, formatMs(o.Program.Milliseconds()))
	if o.Shortest > 0 {
		perProgram := time.Duration(int64(o.Filler) / int64(o.Programs))
		msg += fmt.Sprintf(" Its shortest programme is %s, and it averages %s of filler per programme, so the next one would fit with less filler than that.",
			formatMs(o.Shortest.Milliseconds()), formatMs(perProgram.Milliseconds()))
	}
	if in.autoFit(o.BlockID) {
		msg += " Shorten the block's breaks or give the slot more room to air another programme."
		return msg
	}
	msg += " Shorten the block's breaks, turn auto fit on to let it shed them and fit another programme, or lengthen the window."
	return msg
}
