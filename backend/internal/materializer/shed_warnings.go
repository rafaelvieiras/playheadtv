package materializer

import (
	"fmt"
	"time"
)

// msDuration turns a filler duration in milliseconds into a Duration.
func msDuration(ms int64) time.Duration { return time.Duration(ms) * time.Millisecond }

// shedFindings collects the units that gave breaks up to fit before the limit
// of the slot they air in (issue #147), so the author sees on
// GET /channels/{id}/epg-warnings which programmes air with fewer breaks than
// authored — and why.
//
// It is the sibling of budgetFindings: there a duration budget squeezed the
// visit, here the slot's own boundary did. Nothing in the guide shows it — the
// programme airs whole, the grid holds, and only the breaks are missing — which
// is exactly the kind of invisible decision the warnings exist for.
//
// Collection is keyed by block and keeps the worst visit, because the warning
// path expands a week at a time and the same block is seen once per occurrence.
type shedFindings struct {
	byBlock map[string]*shedFinding
	order   []string
}

// shedFinding is what the boundary took from one block: the worst visit (how
// many in-episode midrolls it gave up, how much filler that was, whether the
// postroll went too) and how many visits shed anything in the window.
type shedFinding struct {
	midrolls int
	dropped  time.Duration
	post     bool
	visits   int
}

// newShedFindings returns an empty collector.
func newShedFindings() *shedFindings {
	return &shedFindings{byBlock: map[string]*shedFinding{}}
}

// record notes that the unit starting at start gave up midrolls (with dropped
// being the filler they would have aired) and possibly its postroll, to fit
// before the limit. A nil collector records nothing, so the normal
// materialization (which arms no sinks) pays nothing for this.
func (f *shedFindings) record(blockID string, start time.Time, midrolls int, dropped time.Duration, post bool) {
	if f == nil {
		return
	}
	fd, ok := f.byBlock[blockID]
	if !ok {
		fd = &shedFinding{}
		f.byBlock[blockID] = fd
		f.order = append(f.order, blockID)
	}
	fd.visits++
	if midrolls > fd.midrolls {
		fd.midrolls = midrolls
	}
	if dropped > fd.dropped {
		fd.dropped = dropped
	}
	if post {
		fd.post = true
	}
}

// warnings renders one warning per block that shed anything, in the order the
// blocks were first seen, so the list is stable between calls.
func (f *shedFindings) warnings() []Warning {
	if f == nil {
		return nil
	}
	var out []Warning
	for _, blockID := range f.order {
		fd := f.byBlock[blockID]
		slots := "1 slot"
		if fd.visits > 1 {
			slots = fmt.Sprintf("%d slots", fd.visits)
		}
		out = append(out, Warning{
			Kind:    WarningBreaksShed,
			BlockID: blockID,
			Message: fd.message(slots),
		})
	}
	return out
}

// message says what the boundary took and what to change, in that order: an
// author reading it has to be able to act on it without reading the code.
func (fd *shedFinding) message(slots string) string {
	var gave string
	midrolls := fmt.Sprintf("%d midroll", fd.midrolls)
	if fd.midrolls != 1 {
		midrolls += "s"
	}
	switch {
	case fd.midrolls > 0 && fd.post:
		gave = fmt.Sprintf("up to %s and its postroll are given up", midrolls)
	case fd.midrolls > 1:
		gave = fmt.Sprintf("up to %s are given up", midrolls)
	case fd.midrolls == 1:
		gave = "a midroll is given up"
	default:
		gave = "its postroll is given up"
	}
	msg := fmt.Sprintf("the last programme of its slot would not fit with its breaks, so %s (%s of filler) in %s of the window: the programme airs whole, with fewer breaks than authored.",
		gave, formatMs(fd.dropped.Milliseconds()), slots)
	if fd.midrolls > 0 || fd.post {
		msg += " Shorten the block's breaks, or give the slot more room, to air them as authored."
	}
	return msg
}
