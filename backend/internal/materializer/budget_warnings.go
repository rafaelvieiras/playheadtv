package materializer

import (
	"fmt"
	"time"
)

// blockOfBlockItem maps a block item to the block it belongs to, for the
// warnings' block_id: a series item is airing through its block, and the
// warning has to point at the thing to edit.
func (in channelInput) blockOfBlockItem() map[string]string {
	out := make(map[string]string)
	for blockID, items := range in.BlockItems {
		for _, bi := range items {
			out[bi.ID] = blockID
		}
	}
	return out
}

// budgetFindings collects what a duration budget did to the programmes it
// holds, so whoever authored the block sees it on
// GET /channels/{id}/epg-warnings instead of only in the server log
// (issue #132). It is the operator-facing half of the budget policy: once a
// visit is squeezed to fit, the guide shows a shorter programme than the
// author wrote and nothing on the page says why.
//
// Collection is keyed by block item and keeps the worst case. The warning
// path expands a week at a time, so the same item is seen once per occurrence;
// what matters is that the slot is too short, not how many times it was hit.
type budgetFindings struct {
	byItem map[string]*budgetFinding
	order  []string
}

// budgetFinding is the worst a budget did to one block item: how many midrolls
// it gave up, whether it ended up not airing an episode at all, and how far a
// unit slipped past the boundary. budget is the largest budget the item was
// given, which is the one the message names.
type budgetFinding struct {
	budget  time.Duration
	skipped int
	dropped bool
	slip    time.Duration
}

func newBudgetFindings() *budgetFindings {
	return &budgetFindings{byItem: map[string]*budgetFinding{}}
}

func (f *budgetFindings) finding(blockItemID string, budget time.Duration) *budgetFinding {
	fd, ok := f.byItem[blockItemID]
	if !ok {
		fd = &budgetFinding{budget: budget}
		f.byItem[blockItemID] = fd
		f.order = append(f.order, blockItemID)
		return fd
	}
	if budget > fd.budget {
		fd.budget = budget
	}
	return fd
}

// squeeze records that an episode gave up breaks (skipped) to stay inside its
// budget.
func (f *budgetFindings) squeeze(blockItemID string, budget time.Duration, skipped int) {
	if f == nil {
		return
	}
	fd := f.finding(blockItemID, budget)
	if skipped > fd.skipped {
		fd.skipped = skipped
	}
}

// drop records that an episode did not fit its budget even without its breaks,
// so it did not air and the block's filler covered the budget instead
// (issue #162: a piece of an episode is not aired).
func (f *budgetFindings) drop(blockItemID string, budget time.Duration) {
	if f == nil {
		return
	}
	f.finding(blockItemID, budget).dropped = true
}

// slip records that a unit — a programme with its preroll and postroll, which
// cannot be cut — did not fit its budget and aired whole, moving whatever
// follows it.
func (f *budgetFindings) slip(blockItemID string, budget, over time.Duration) {
	if f == nil {
		return
	}
	fd := f.finding(blockItemID, budget)
	if over > fd.slip {
		fd.slip = over
	}
}

// warnings renders one warning per affected block item, in the order the items
// were first seen, so the list is stable between calls. blockOf maps a block
// item to its block (a series item is walked through the block it belongs to).
func (f *budgetFindings) warnings(blockOf map[string]string) []Warning {
	if f == nil {
		return nil
	}
	var out []Warning
	for _, id := range f.order {
		fd := f.byItem[id]
		out = append(out, Warning{
			Kind:        WarningBudgetFit,
			BlockID:     blockOf[id],
			BlockItemID: id,
			Message:     fd.message(),
		})
	}
	return out
}

// message says what the budget took and what to change, in that order: an
// operator reading it has to be able to act on it without reading the code.
func (f *budgetFinding) message() string {
	minutes := int(f.budget.Minutes())
	var gave []string
	switch {
	case f.skipped > 0 && f.dropped:
		gave = append(gave, fmt.Sprintf("an episode does not fit its %d-minute budget even without some of its breaks: %d midroll(s) are skipped, and the episode that still did not fit does not air — the block's filler covers that budget instead (give the item a longer budget, or shorter breaks, to air whole programmes)", minutes, f.skipped))
	case f.skipped > 0:
		gave = append(gave, fmt.Sprintf("an episode does not fit its %d-minute budget with its breaks: %d midroll(s) are skipped, so it airs with fewer breaks than authored (give the item a longer budget, or shorter breaks, to air it whole)", minutes, f.skipped))
	case f.dropped:
		gave = append(gave, fmt.Sprintf("an episode does not fit its %d-minute budget: it does not air, and the block's filler covers that budget instead (give the item a longer budget, or shorter breaks, to air whole programmes)", minutes))
	}
	if f.slip > 0 {
		gave = append(gave, fmt.Sprintf("a programme with its preroll and postroll does not fit its %d-minute budget and airs whole, so the grid slips %d s (give the item a longer budget, or shorten the programme, to keep the grid)", minutes, int(f.slip.Seconds())))
	}
	msg := ""
	for i, part := range gave {
		if i > 0 {
			msg += "; "
		}
		msg += part
	}
	return msg
}
