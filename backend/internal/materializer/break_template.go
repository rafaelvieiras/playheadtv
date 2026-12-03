package materializer

import (
	"context"
	"fmt"
	"strings"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// breakTemplateColumns/breakStepColumns alias the columns whose DB name does
// not spell out to the struct field (see AGENTS.md, scan.go).
const breakTemplateColumns = "id, tenant_id, scope_type AS scope, scope_id, kind, name, position, window_start_local, window_end_local, created_at, subject_series, subject_on"
const breakStepColumns = "id, break_template_id, position, step_type, filler_pool_id, selection_strategy AS selection, target_ms, max_fit_attempts"

// loadBreakTemplates reads the break templates scoped to the channel or to any
// of the given blocks, each with its steps in order.
func (m *Materializer) loadBreakTemplates(ctx context.Context, tenantID, channelID string, blockIDs map[string]struct{}) ([]domain.BreakTemplate, error) {
	query := "SELECT " + breakTemplateColumns + " FROM break_template WHERE tenant_id = ? AND ((scope_type = 'channel' AND scope_id = ?)"
	args := []any{tenantID, channelID}
	for blockID := range blockIDs {
		query += " OR (scope_type = 'block' AND scope_id = ?)"
		args = append(args, blockID)
	}
	query += ") ORDER BY created_at, id"
	var templates []domain.BreakTemplate
	if err := m.db.Query(ctx, &templates, query, args...); err != nil {
		return nil, fmt.Errorf("list break_template: %w", err)
	}
	if len(templates) == 0 {
		return nil, nil
	}
	ids := make([]any, len(templates))
	index := make(map[string]int, len(templates))
	for i, t := range templates {
		ids[i] = t.ID
		index[t.ID] = i
	}
	var steps []domain.BreakTemplateStep
	stepQuery := "SELECT " + breakStepColumns + " FROM break_template_step WHERE break_template_id IN (" + strings.TrimSuffix(strings.Repeat("?,", len(ids)), ",") + ") ORDER BY position, rowid"
	if err := m.db.Query(ctx, &steps, stepQuery, ids...); err != nil {
		return nil, fmt.Errorf("list break_template_step: %w", err)
	}
	for _, st := range steps {
		i := index[st.BreakTemplateID]
		templates[i].Steps = append(templates[i].Steps, st)
	}
	return templates, nil
}

// maxFillStepParts bounds the items one 'fill' step of a break template airs
// in a single break, so a pool of near-zero-length items cannot turn one
// break into millions of entries. It is generous for real use (an hour of
// 4-second spots is 900 items). The looping fills' own cap (maxLoopEntries)
// counts every part a template emits, since each one is an entry.
const maxFillStepParts = 1000

// breakPart is one filler item of a break: a plain rule's break is one part, a
// template's break is the parts of all its steps in order.
type breakPart struct {
	item domain.FillerPoolItem
	dur  int64
}

// breakParts is the whole break to air at one boundary.
type breakParts []breakPart

// total is the length of the break in milliseconds.
func (b breakParts) total() int64 {
	var t int64
	for _, p := range b {
		t += p.dur
	}
	return t
}

// resolveFillerRuleAt picks the lowest-position rule of kind scoped exactly to
// (scope, scopeID), nil when there is none.
func resolveFillerRuleAt(rules []domain.FillerRule, kind domain.FillerKind, scope domain.FillerScope, scopeID string) *domain.FillerRule {
	var candidates []domain.FillerRule
	for _, r := range rules {
		if r.Kind == kind && r.Scope == scope && r.ScopeID == scopeID {
			candidates = append(candidates, r)
		}
	}
	return lowestPosition(candidates)
}

// resolveTemplateAt picks the template of kind scoped exactly to (scope,
// scopeID) that airs at the instant at (see domain.BreakTemplate.WindowContains)
// and whose subject covers the series the boundary has on the side the template
// reads (issues #163 and #165). withWindow selects the half of the ladder to look
// at: true for templates a daypart window covers at, false for the windowless
// ones. nil when nothing matches.
//
// A template that names series beats one that does not: the author who wrote a
// bumper for one show meant it for that show, while the unfiltered template is
// the one that covers the rest. Position decides among templates of the same
// specificity, so a named template at position 5 still wins over a generic one
// at position 0.
func resolveTemplateAt(templates []domain.BreakTemplate, kind domain.FillerKind, scope domain.FillerScope, scopeID string, at time.Time, loc *time.Location, withWindow bool, ended, next domain.SeriesRef) *domain.BreakTemplate {
	var best, generic *domain.BreakTemplate
	for i := range templates {
		t := &templates[i]
		if t.Kind != kind || t.Scope != scope || t.ScopeID != scopeID || len(t.Steps) == 0 {
			continue
		}
		if t.HasWindow() != withWindow || !t.WindowContains(at, loc) {
			continue
		}
		if !t.MatchesBoundary(ended, next) {
			continue
		}
		if !t.HasSubject() {
			if generic == nil || t.Position < generic.Position {
				generic = t
			}
			continue
		}
		if best == nil || t.Position < best.Position {
			best = t
		}
	}
	if best != nil {
		return best
	}
	return generic
}

// resolveBreak decides what airs at a preroll, midroll or postroll boundary:
// a break template, or a plain filler rule (the one-step case). Precedence:
//
//  1. a template whose daypart window covers the boundary (issue #121), the
//     block's own before the channel's: an open window is a presentation the
//     author turned on for that part of the day, so it outranks configuration
//     that says nothing about time — that is what lets one night template cover
//     a strand authored as one block per show, without cloning it onto each
//     block;
//  2. the rest of the ladder is the one that existed before windows, with the
//     windowless templates of each scope and then its plain rules: the block's
//     own configuration beats the channel's, and within one scope level a
//     template beats a rule of the same kind;
//  3. among several candidates at one step of the ladder, the one that names
//     the boundary's series wins, and the lowest position decides among equals
//     (issue #163) — see resolveTemplateAt. Which of the two programmes at the
//     boundary that series is read from is the template's own subject_on
//     (issue #165).
//
// at is the instant the break would air, loc is the channel's timezone, and
// ended/next are the series of the programmes the boundary sits between. A
// zero ref means that side is unknown (the end of a block, the end of the
// schedule), which a template naming series reads as "no match" and so falls
// through to the unfiltered template of the same scope; a template that names
// none matches either way. At most one of the two results is non-nil; both are
// nil when nothing applies. The plain-rule path is exactly resolveFillerRule,
// which has no window and no subject: a rule is "whatever closes the slot", and
// its pool is already scoped.
func resolveBreak(rules []domain.FillerRule, templates []domain.BreakTemplate, kind domain.FillerKind, blockID, channelID string, at time.Time, loc *time.Location, ended, next domain.SeriesRef) (*domain.FillerRule, *domain.BreakTemplate) {
	if blockID != "" {
		if t := resolveTemplateAt(templates, kind, domain.ScopeBlock, blockID, at, loc, true, ended, next); t != nil {
			return nil, t
		}
	}
	if t := resolveTemplateAt(templates, kind, domain.ScopeChannel, channelID, at, loc, true, ended, next); t != nil {
		return nil, t
	}
	if blockID != "" {
		if t := resolveTemplateAt(templates, kind, domain.ScopeBlock, blockID, at, loc, false, ended, next); t != nil {
			return nil, t
		}
		if r := resolveFillerRuleAt(rules, kind, domain.ScopeBlock, blockID); r != nil {
			return r, nil
		}
	}
	if t := resolveTemplateAt(templates, kind, domain.ScopeChannel, channelID, at, loc, false, ended, next); t != nil {
		return nil, t
	}
	return resolveFillerRuleAt(rules, kind, domain.ScopeChannel, channelID), nil
}

// templateStepRule is the filler rule a step stands for: the step's pool,
// strategy and fit attempts, keyed by the step id so a "sequential" rotation is
// per step.
func templateStepRule(s domain.BreakTemplateStep) *domain.FillerRule {
	return &domain.FillerRule{ID: s.ID, FillerPoolID: s.FillerPoolID, Selection: s.Selection, MaxFitAttempts: s.MaxFitAttempts}
}

// stepSource is the per-step state a template keeps while one materialization
// walks it: the rule and, for a fill step, its picker (built once, since
// reading the pool's shortest item costs a pass over it).
type stepSource struct {
	step   domain.BreakTemplateStep
	rule   *domain.FillerRule
	picker *fitPicker
}

// pickBreak draws the break to air at the boundary at, between a programme of
// series end and one of series next (issues #163 and #165): every step of the
// template in order, or the one item of the plain rule. A nil result airs
// nothing (no rule, empty pools). Either ref may be zero, which means that side
// of the boundary is unknown.
//
// A 'single' step airs one item exactly as a plain rule does (an empty pool or
// a non-positive duration skips the step). A 'fill' step airs whole items until
// its target is filled, through the same fit logic as the tail and fallback
// fills, so max_fit_attempts applies; what no candidate can fill stays unfilled
// (the break is just shorter), and the block's tail absorbs the difference
// at the end of the slot.
func (m *midrollSource) pickBreak(at time.Time, end, next domain.SeriesRef) breakParts {
	if m == nil {
		return nil
	}
	rule, tmpl := resolveBreak(m.rules, m.templates, m.kind, m.blockID, m.channelID, at, m.loc, m.endedSide(end, next), next)
	if tmpl == nil {
		if rule == nil {
			return nil
		}
		item, dur, ok := pickFiller(rule, m.pools, m.durations, m.state, at)
		if !ok {
			return nil
		}
		return breakParts{{item: item, dur: dur}}
	}
	var parts breakParts
	for _, ss := range m.stepsOf(tmpl) {
		switch ss.step.StepType {
		case domain.BreakStepFill:
			pool := m.pools[ss.step.FillerPoolID]
			if len(pool) == 0 {
				continue
			}
			if ss.picker == nil {
				ss.picker = newFitPicker(ss.rule, pool, m.durations, m.state)
			}
			remaining := ss.step.TargetMs
			for n := 0; n < maxFillStepParts; n++ {
				item, dur, ok := ss.picker.pick(remaining, at)
				if !ok {
					break
				}
				parts = append(parts, breakPart{item: item, dur: dur})
				remaining -= dur
			}
		default: // BreakStepSingle
			if item, dur, ok := pickFiller(ss.rule, m.pools, m.durations, m.state, at); ok {
				parts = append(parts, breakPart{item: item, dur: dur})
			}
		}
	}
	return parts
}

// stepsOf returns the step sources of tmpl, building them once per template.
func (m *midrollSource) stepsOf(tmpl *domain.BreakTemplate) []*stepSource {
	if m.steps == nil {
		m.steps = make(map[string][]*stepSource, 2)
	}
	if steps, ok := m.steps[tmpl.ID]; ok {
		return steps
	}
	steps := make([]*stepSource, len(tmpl.Steps))
	for i, s := range tmpl.Steps {
		steps[i] = &stepSource{step: s, rule: templateStepRule(s)}
	}
	m.steps[tmpl.ID] = steps
	return steps
}

// worstCase is the longest break the source can air, for the filler-ratio
// warning: the longest pool item for a plain rule; for a template the sum over
// its steps of the longest item (single) or the target (fill, when some item of
// the pool fits it).
//
// With dayparts (issue #121) more than one source can win during a day, so this
// is the worst over every candidate of the scope level that wins, which is the
// block's when it has any of this kind and the channel's otherwise — the same
// precedence resolveBreak applies when no window decides between them.
func (m *midrollSource) worstCase() int64 {
	if m == nil {
		return 0
	}
	for _, scope := range []struct {
		scope domain.FillerScope
		id    string
	}{
		{domain.ScopeBlock, m.blockID},
		{domain.ScopeChannel, m.channelID},
	} {
		if scope.id == "" {
			continue
		}
		var worst int64
		found := false
		for i := range m.templates {
			t := &m.templates[i]
			if t.Kind != m.kind || t.Scope != scope.scope || t.ScopeID != scope.id || len(t.Steps) == 0 {
				continue
			}
			found = true
			if w := m.templateWorst(t); w > worst {
				worst = w
			}
		}
		if r := resolveFillerRuleAt(m.rules, m.kind, scope.scope, scope.id); r != nil {
			found = true
			if l := m.longest(r.FillerPoolID, 0); l > worst {
				worst = l
			}
		}
		if found {
			return worst
		}
	}
	return 0
}

// longest is the longest item of a pool, ignoring items longer than limit
// (limit 0 means no limit).
func (m *midrollSource) longest(poolID string, limit int64) int64 {
	var l int64
	for _, it := range m.pools[poolID] {
		if d := m.durations[it.CatalogItemID]; d > l && (limit == 0 || d <= limit) {
			l = d
		}
	}
	return l
}

// templateWorst is the longest break one template can air.
func (m *midrollSource) templateWorst(tmpl *domain.BreakTemplate) int64 {
	var sum int64
	for _, s := range tmpl.Steps {
		if s.StepType == domain.BreakStepFill {
			if m.longest(s.FillerPoolID, s.TargetMs) > 0 {
				sum += s.TargetMs
			}
			continue
		}
		sum += m.longest(s.FillerPoolID, 0)
	}
	return sum
}

// breakSource resolves the break sources of one boundary kind for a block at the
// moment they air: the source follows the clock, so a template with a daypart
// window is picked only while its window is open (issue #121).
func (in channelInput) breakSource(kind domain.FillerKind, blockID string, loc *time.Location, state *selectionState) *midrollSource {
	return &midrollSource{
		rules:     in.FillerRules,
		templates: in.BreakTemplates,
		kind:      kind,
		blockID:   blockID,
		channelID: in.ChannelID,
		loc:       loc,
		pools:     in.PoolItems,
		durations: in.CatalogDuration,
		series:    in.CatalogSeries,
		state:     state,
	}
}

// subjectFor picks which programme's series the subject filter of a template is
// matched against (issue #163): the one about to air for a preroll, the one
// that ended for a postroll and for a midroll. A midroll with nothing behind it
// (the first programme of a span) falls back to the programme ahead, so a
// filtered template still reaches the breaks it was written for.
// endedSide is the programme the "ended" side of a boundary means for this
// source. A preroll has no programme behind it — nothing ended, the break sits
// before the programme about to air — so its ended side is that programme,
// which is what every preroll template has always been matched against. A
// postroll and a midroll read the programme that aired, and fall back to the
// next one when the caller does not know it (a midroll picked before the walk
// decides what follows).
func (m *midrollSource) endedSide(end, next domain.SeriesRef) domain.SeriesRef {
	if m.kind == domain.FillerPreRoll {
		return next
	}
	if end.IsZero() {
		return next
	}
	return end
}

// ref returns the series identity the channel input holds for one catalogue
// item, the zero ref when it holds none.
func (m *midrollSource) ref(catalogItemID string) domain.SeriesRef {
	if m == nil || catalogItemID == "" {
		return domain.SeriesRef{}
	}
	return m.series[catalogItemID]
}

// hasBreakTemplate reports whether a template of kind is configured for the
// block or the channel at all, ignoring the daypart window and the subject
// filter. It answers "can a break of this kind exist here", not "which one
// airs", and is what the kept-head continuation uses to decide whether there is
// a break run to extend (issue #163 added the subject, which must not make that
// answer depend on which programme happens to sit at the boundary).
func hasBreakTemplate(templates []domain.BreakTemplate, kind domain.FillerKind, blockID, channelID string) bool {
	for i := range templates {
		t := &templates[i]
		if t.Kind != kind || len(t.Steps) == 0 {
			continue
		}
		if blockID != "" && t.Scope == domain.ScopeBlock && t.ScopeID == blockID {
			return true
		}
		if t.Scope == domain.ScopeChannel && t.ScopeID == channelID {
			return true
		}
	}
	return false
}
