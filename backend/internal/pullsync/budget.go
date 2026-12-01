package pullsync

import (
	"fmt"
	"time"
)

// sweepBudget is how long one sweep of one source may take, and how far it got
// when it ran out.
//
// The limit starts at sweepFloor and is raised the moment the first page
// reveals TotalRecordCount, because the size of the catalog is exactly what a
// self-hoster varies and a constant ceiling chosen for a small library fails a
// large one for good (issue #115). A budget fixed by
// PLAYHEADTV_PULLSYNC_TIMEOUT is never raised.
type sweepBudget struct {
	start time.Time
	limit time.Duration
	// fixed is true when the limit came from the environment, which turns off
	// the derivation from the remote total.
	fixed bool

	// Progress, for the error and for the log line of an expired sweep.
	pages      int
	totalPages int
	items      int
	totalItems int
}

func newSweepBudget(fixed time.Duration) *sweepBudget {
	b := &sweepBudget{start: time.Now(), limit: sweepFloor}
	if fixed > 0 {
		b.fixed = true
		b.limit = fixed
	}
	return b
}

// pageSeen records the answer to one page. A total larger than any seen before
// (the first page normally, while the library grows) can only raise the budget
// — never lower it, so a shrinking catalog does not tighten a sweep already
// under way.
func (b *sweepBudget) pageSeen(items, total int) {
	b.pages++
	b.items += items
	if total > b.totalItems {
		b.totalItems = total
		if !b.fixed {
			if need := time.Duration(pagesFor(total)) * perPageBudget; need > b.limit {
				b.limit = need
			}
		}
	}
	b.totalPages = pagesFor(b.totalItems)
}

// expired is checked between pages and between batches of writes rather than
// by a context deadline: the budget is not known when the sweep starts, so
// there is no single instant a context could carry.
func (b *sweepBudget) expired() bool { return time.Since(b.start) > b.limit }

// spent builds the error that says which budget ran out and how far the sweep
// got. Both halves of that sentence were missing from the message this used to
// surface, which was the remote call's own "context deadline exceeded".
func (b *sweepBudget) spent(phase string) error {
	return &BudgetError{
		Budget:     b.limit,
		Elapsed:    time.Since(b.start),
		Phase:      phase,
		Pages:      b.pages,
		TotalPages: b.totalPages,
		Items:      b.items,
		TotalItems: b.totalItems,
	}
}

// BudgetError reports an expired sweep budget: which one, and how far the
// sweep got before it ran out.
type BudgetError struct {
	// Budget is the limit that expired and Elapsed the time actually spent.
	Budget  time.Duration
	Elapsed time.Duration
	// Phase is what the sweep was doing: "listing" the remote catalog, or
	// "applying" it to catalog_item.
	Phase string
	// Pages/TotalPages and Items/TotalItems are the progress when it expired.
	// TotalPages is 0 when the sweep never got the remote total.
	Pages      int
	TotalPages int
	Items      int
	TotalItems int
}

func (e *BudgetError) Error() string {
	budget := e.Budget.Round(time.Second)
	if e.Phase == "applying" {
		return fmt.Sprintf("pullsync: sweep budget %s expired while applying: %s upserted after %s",
			budget, countOf(e.Items), pagesPhrase(e.Pages, e.TotalPages))
	}
	if e.TotalPages == 0 {
		return fmt.Sprintf("pullsync: sweep budget %s expired while listing: %s fetched before the remote total was known",
			budget, countOf(e.Items))
	}
	return fmt.Sprintf("pullsync: sweep budget %s expired while listing: %s, %s",
		budget, pagesPhrase(e.Pages, e.TotalPages), itemsPhrase(e.Items, e.TotalItems))
}

func countOf(n int) string { return fmt.Sprintf("%d items", n) }

func pagesPhrase(done, total int) string {
	if total == 0 {
		return fmt.Sprintf("%d pages", done)
	}
	return fmt.Sprintf("%d/%d pages", done, total)
}

func itemsPhrase(done, total int) string {
	if total == 0 {
		return countOf(done)
	}
	return fmt.Sprintf("%d/%d items", done, total)
}
