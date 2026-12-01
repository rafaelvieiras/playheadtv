package materializer

import (
	"fmt"
	"time"
)

// tailRunMin is how long a stretch of tail filler has to be before its author is
// told about it (issue #108). Below this it reads as a break between programmes,
// which is what a tail is for; above it the channel stops being a programme
// channel until the next slot. Five minutes is also the shortest stretch the
// proposal called visible: the case it was written from was twenty-two.
const tailRunMin = 5 * time.Minute

// tailRunWarnings flags the blocks whose slot's leftover is covered by tail
// filler for tailRunMin or more, one warning per block with the longest run it
// was seen with.
//
// This is the half of #108 that needs no policy: a leftover no whole programme
// fits is filled by the tail with whatever the pool holds — twenty minutes of
// 30-second idents, in the case the issue was written from — and nothing in the
// guide, the API or the log said so, because the filler does fill it and the
// unfilled-slot warning only speaks about empty time. Reported per block with the
// worst case and the number of slots it happened in, since the same block is
// expanded once per occurrence.
func tailRunWarnings(runs []tailRun) []Warning {
	type worst struct {
		length time.Duration
		items  int
		seen   int
	}
	byBlock := map[string]*worst{}
	var order []string
	for _, r := range runs {
		w, ok := byBlock[r.BlockID]
		if !ok {
			w = &worst{}
			byBlock[r.BlockID] = w
			order = append(order, r.BlockID)
		}
		w.seen++
		if r.Length > w.length {
			w.length, w.items = r.Length, r.Items
		}
	}

	var out []Warning
	for _, blockID := range order {
		w := byBlock[blockID]
		slots := "1 slot"
		if w.seen > 1 {
			slots = fmt.Sprintf("%d slots", w.seen)
		}
		out = append(out, Warning{
			Kind:    WarningTailFiller,
			BlockID: blockID,
			Message: fmt.Sprintf("no whole programme fits the end of its slot, so the tail filler covers up to %s there (%d filler items, in %s of the window). Give the block a programme that closes the gap, or a tail pool with longer items.",
				formatMs(w.length.Milliseconds()), w.items, slots),
		})
	}
	return out
}
