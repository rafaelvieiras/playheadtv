package materializer

// warningSinks is what a single expansion pass collects about its own work, so
// the warnings can be rendered from what really aired instead of from a second
// simulation of it (issues #132, #135, #108). The three sinks are different
// questions about the same walk:
//
//   - findings: the duration budgets the pass had to squeeze (budget-fit).
//   - residuals: the stretches a slot ends with nothing in them (unfilled-slot).
//   - tailRuns: the stretches a slot's leftover was covered by tail filler
//     (tail-filler) — the opposite of a residual, and invisible to it.
//
// A nil sink collects nothing, so the normal materialization can arm only what
// the caller reads. arm() points a channelInput at the whole set at once, which
// keeps a new kind of finding from needing another parameter everywhere.
type warningSinks struct {
	findings  *budgetFindings
	residuals []residual
	tailRuns  []tailRun
}

func newWarningSinks() *warningSinks {
	return &warningSinks{findings: newBudgetFindings()}
}

// arm points in's collectors at the sinks. dot must be the address of the copy
// the expansion will run on (channelInput is passed by value).
func (s *warningSinks) arm(dot *channelInput) {
	dot.Budget = s.findings
	dot.Residuals = &s.residuals
	dot.TailRuns = &s.tailRuns
}
