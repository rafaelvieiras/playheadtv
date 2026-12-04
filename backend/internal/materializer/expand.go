package materializer

import (
	"encoding/binary"
	"encoding/json"
	"hash/fnv"
	"sort"
	"time"

	"github.com/google/uuid"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/logging"
)

// occurrence is one nominal airing of a schedule_item's block, resolved to
// an absolute UTC instant (see buildOccurrences).
type occurrence struct {
	ScheduleItemID string
	BlockID        string
	NominalStart   time.Time
	// NominalEnd is the end the item imposes on itself (issue #120:
	// schedule_item.duration_minutes). The zero value means "no self-imposed
	// end", so the occurrence only stops at the next one.
	NominalEnd time.Time
}

// channelInput bundles everything expandChannel needs for one channel,
// pre-fetched by the orchestrator (materializer.go) so this file stays free
// of storage.DB and is trivial to unit test with hand-built data.
type channelInput struct {
	// Warnings are the configuration problems the loader met (see Warning).
	Warnings []Warning

	ChannelID     string
	TenantID      string
	Timezone      string // IANA name; see domain.Channel.Timezone
	ScheduleItems []domain.ScheduleItem
	// HasBase is set when the channel references a base schedule (see
	// domain.Channel.BaseScheduleID), whose active items are
	// BaseScheduleItems. The base layer is expanded as if it ran all the time
	// underneath ScheduleItems, and the gaps the pinned layer leaves are
	// filled from it (see baseGapFiller) instead of by the continuous item
	// and the fallback rule alone; a pinned schedule's own continuous item
	// does not air then, the base schedule owns those gaps.
	HasBase           bool
	BaseScheduleItems []domain.ScheduleItem
	BlockItems        map[string][]domain.BlockItem      // blockID -> ordered by position
	FillerRules       []domain.FillerRule                // every rule scoped to this channel or one of its blocks
	BreakTemplates    []domain.BreakTemplate             // every break template scoped to this channel or one of its blocks, steps in order
	PoolItems         map[string][]domain.FillerPoolItem // filler_pool_id -> ordered by rowid (insertion order)
	CatalogDuration   map[string]int64                   // catalog_item_id -> duration_ms
	// CatalogSeries is the series identity of every catalogue item the channel
	// can air, keyed by catalog_item_id, for the subject filter of break
	// templates (issue #163). An item the loader did not read is simply absent,
	// and a break template that names series never matches it.
	CatalogSeries map[string]domain.SeriesRef
	// CutPlanner decides where a program is cut into segments (cuts.go); nil
	// never cuts.
	CutPlanner      CutPlanner
	DynamicBlockIDs map[string]bool // blockID -> true iff block.criteria is non-NULL
	// RepeatBlockIDs holds the manual blocks whose list repeats (list_mode
	// "repeat"). A manual block missing from it plays its list once; a dynamic
	// block always loops and is never consulted.
	RepeatBlockIDs map[string]bool
	// Series holds the walk of every series block item the channel's blocks
	// contain, keyed by block_item.id (and, for a collection schedule item,
	// by its own id). Expansion mutates the runs.
	Series map[string]*seriesRun
	// ScheduleCollectionRuns marks the walked items that belong to a
	// collection schedule item rather than to a block item: their cursor lives
	// in schedule_item_cursor (series_cursor and block_cursor both key on a
	// block or a block item).
	ScheduleCollectionRuns map[string]bool

	// ContinuousStart is the persisted rotation position the continuous
	// schedule item (if any) resumes from: the block-item index its next
	// program takes. Zero starts the rotation from the beginning.
	ContinuousStart int
	// ContinuousVisitStart is when the series visit a kept head cut short began
	// (zero when the head ended between two visits). A duration budget is
	// anchored there, so regenerating does not move the visit's boundary.
	ContinuousVisitStart time.Time
	// ContinuousVisitDone is how many episodes of the series visit under way
	// the kept head already aired, when the head ends in the middle of a
	// "count" visit (see materializeChannel). Zero otherwise.
	ContinuousVisitDone int
	// ContinuousStage is how far the program unit (preroll, program,
	// postroll, then the midroll before the next one) the kept head ends in
	// had got, so the generation resuming right after it owes only the rest.
	ContinuousStage breakStage
	// KeptUntil is non-zero when the channel's already-materialized head is
	// being kept (grid stability): it is the end of the last kept entry.
	// Nothing is generated for the continuous item before it, and any
	// generated entry starting before it is dropped, since the kept rows
	// already cover that span.
	KeptUntil time.Time
	// Residuals, when non-nil, collects the spans a timed slot (or the
	// continuous item's stretch) ends with nothing in them after items, tail
	// and fallback, for the unfilled-slot warning. Collection is off in the
	// normal materialization.
	Residuals *[]residual
	// Budget, when non-nil, collects what a duration budget did to the
	// programmes it holds — the breaks it gave up, the seconds it cut, the
	// unit it let slip — for the budget warning. Collection is off in the
	// normal materialization, as Residuals is.
	Budget *budgetFindings
	// TailRuns, when non-nil, collects the stretches a slot's leftover was
	// covered by tail filler, for the tail-filler warning (issue #108): the
	// filler does fill them, so Residuals cannot see them. Collection is off in
	// the normal materialization too.
	TailRuns *[]tailRun
	// Shed, when non-nil, collects the units that gave up breaks to fit before
	// the boundary of their slot, for the breaks-shed warning (issue #147).
	// Collection is off in the normal materialization as well.
	Shed *shedFindings
	// Occupancy, when non-nil, collects what each block's slot was made of —
	// programme, filler, the slot itself — for the filler-share warning (issue
	// #162). Collection is off in the normal materialization.
	Occupancy *[]occupancy
	// TailPolicies is what each block does with a slot leftover no whole
	// programme fits (issue #108), by block id: TailPolicyFiller or
	// TailPolicySkip, with the retired TailPolicyCut already resolved to
	// filler by the loader. A block missing from the map keeps the default,
	// TailPolicyFiller: the tail covers the leftover with whole pool items.
	TailPolicies map[string]string
	// AutoFit lists the blocks that let the materializer shed breaks below the
	// authored set to fit one more whole programme in a slot (issue #162).
	// Missing means off, which is the default and the behaviour every block had
	// before the setting existed.
	AutoFit map[string]bool
}

// residual is a stretch of a slot that no entry covers although a real
// boundary (the next timed item) follows it, and no channel fallback rule
// applies to take it over.
type residual struct {
	BlockID string
	Length  time.Duration
}

// tailRun is a stretch of a slot that tail filler covered because no whole
// programme fitted it (issue #108): Length is the whole stretch, Items how
// many filler entries went into it. A run of many short items reads as a loop
// of idents; one long item reads as a break that overstayed. Both are filler
// where a programme was supposed to be, and the guide does not say so.
type tailRun struct {
	BlockID string
	Length  time.Duration
	Items   int
}

// selectionState carries the mutable, ephemeral bookkeeping a single Run()
// pass needs across every channel it processes. The sequential cursor is
// intentionally NOT persisted anywhere else: restarting the process, or
// simply running Run() again, resets it to the start of every pool. This is
// documented as an accepted v1 limitation (see docs/ROADMAP.md).
type selectionState struct {
	seqCursor map[string]int // filler_rule.ID -> next pool index
}

func newSelectionState() *selectionState {
	return &selectionState{seqCursor: make(map[string]int)}
}

// parseHHMM parses a "HH:MM" string (the format schedule_item.start_time_local
// is validated against by the API layer) into hour/minute components.
func parseHHMM(s string) (hour, minute int, err error) {
	t, err := time.Parse("15:04", s)
	if err != nil {
		return 0, 0, err
	}
	return t.Hour(), t.Minute(), nil
}

// onceOccurrenceTime resolves a RecurrenceOnce schedule_item's single
// occurrence, reporting whether it lands inside [scanFrom, windowEnd).
func onceOccurrenceTime(startAtMs int64, scanFrom, windowEnd time.Time) (time.Time, bool) {
	t := time.UnixMilli(startAtMs).UTC()
	if !t.Before(scanFrom) && t.Before(windowEnd) {
		return t, true
	}
	return time.Time{}, false
}

// weeklyOccurrenceTimes resolves every UTC instant, within [scanFrom,
// windowEnd), at which a RecurrenceWeekly schedule_item (daysOfWeek 0=Sunday,
// one occurrence per listed day; startTimeLocal "HH:MM") nominally starts, per
// loc (channel.timezone).
//
// It walks every calendar day (in loc) touching the window, padded by one day
// on each side to stay correct even for large UTC offsets where a local
// calendar day can straddle the UTC window boundary; the final UTC-window
// check filters out anything the padding over-generates.
func weeklyOccurrenceTimes(daysOfWeek domain.Weekdays, startTimeLocal string, loc *time.Location, scanFrom, windowEnd time.Time) ([]time.Time, error) {
	hour, minute, err := parseHHMM(startTimeLocal)
	if err != nil {
		return nil, err
	}

	localStart := scanFrom.In(loc)
	localEnd := windowEnd.In(loc)
	dayCursor := time.Date(localStart.Year(), localStart.Month(), localStart.Day(), 0, 0, 0, 0, loc).AddDate(0, 0, -1)
	lastDay := time.Date(localEnd.Year(), localEnd.Month(), localEnd.Day(), 0, 0, 0, 0, loc).AddDate(0, 0, 1)

	var out []time.Time
	for !dayCursor.After(lastDay) {
		if daysOfWeek.Contains(int(dayCursor.Weekday())) {
			candidate := time.Date(dayCursor.Year(), dayCursor.Month(), dayCursor.Day(), hour, minute, 0, 0, loc).UTC()
			if !candidate.Before(scanFrom) && candidate.Before(windowEnd) {
				out = append(out, candidate)
			}
		}
		dayCursor = dayCursor.AddDate(0, 0, 1)
	}
	return out, nil
}

// buildOccurrences expands every schedule item into its nominal occurrences
// within [scanFrom, windowEnd), sorted ascending by NominalStart. Callers are
// expected to have already filtered items to active=1 for this channel's
// assigned schedule.
func buildOccurrences(items []domain.ScheduleItem, loc *time.Location, scanFrom, windowEnd time.Time) []occurrence {
	var out []occurrence
	// airing stamps one nominal start with the item's self-imposed end, if it
	// has one (issue #120). The duration is a plain offset from the resolved
	// instant, so a DST change cannot stretch or shorten the window.
	airing := func(e domain.ScheduleItem, t time.Time) occurrence {
		occ := occurrence{ScheduleItemID: e.ID, BlockID: e.RunKey(), NominalStart: t}
		if e.DurationMinutes != nil {
			occ.NominalEnd = t.Add(time.Duration(*e.DurationMinutes) * time.Minute)
		}
		return occ
	}
	for _, e := range items {
		switch e.Recurrence {
		case domain.RecurrenceOnce:
			if e.StartAt == nil {
				continue
			}
			if t, ok := onceOccurrenceTime(*e.StartAt, scanFrom, windowEnd); ok {
				out = append(out, airing(e, t))
			}
		case domain.RecurrenceWeekly:
			if len(e.DaysOfWeek) == 0 || e.StartTimeLocal == nil {
				continue
			}
			times, err := weeklyOccurrenceTimes(e.DaysOfWeek, *e.StartTimeLocal, loc, scanFrom, windowEnd)
			if err != nil {
				// The API layer already validates start_time_local as HH:MM;
				// this only defends against bad data written some other way.
				logging.Warnf("materializer: schedule_item %s: invalid start_time_local %q: %v", e.ID, *e.StartTimeLocal, err)
				continue
			}
			for _, t := range times {
				out = append(out, airing(e, t))
			}
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].NominalStart.Before(out[j].NominalStart) })
	return out
}

// effectiveDuration is CatalogItem.DurationMs, unless BlockItem.TrimDurationMs
// overrides it.
func effectiveDuration(bi domain.BlockItem, catalogDuration map[string]int64) int64 {
	if bi.TrimDurationMs != nil {
		return *bi.TrimDurationMs
	}
	return catalogDuration[bi.CatalogItemID]
}

// resolveFillerRule picks the applicable rule for kind, preferring a
// block-scoped rule (scope_id == blockID) over a channel-scoped one
// (scope_id == channelID); ties within a scope are broken by the lowest
// Position. Returns nil if no rule of that kind applies.
func resolveFillerRule(rules []domain.FillerRule, kind domain.FillerKind, blockID, channelID string) *domain.FillerRule {
	var blockCandidates, channelCandidates []domain.FillerRule
	for _, r := range rules {
		if r.Kind != kind {
			continue
		}
		switch {
		case r.Scope == domain.ScopeBlock && blockID != "" && r.ScopeID == blockID:
			blockCandidates = append(blockCandidates, r)
		case r.Scope == domain.ScopeChannel && r.ScopeID == channelID:
			channelCandidates = append(channelCandidates, r)
		}
	}
	if best := lowestPosition(blockCandidates); best != nil {
		return best
	}
	return lowestPosition(channelCandidates)
}

func lowestPosition(candidates []domain.FillerRule) *domain.FillerRule {
	if len(candidates) == 0 {
		return nil
	}
	best := candidates[0]
	for _, c := range candidates[1:] {
		if c.Position < best.Position {
			best = c
		}
	}
	return &best
}

// fillerHash maps one filler placement to a stable 64-bit value: the rule (or
// template step) that draws it, the absolute instant it airs and which attempt
// of that draw it is. Filler selection must not use math/rand: every
// regeneration would pick different clips, and since a clip's duration decides
// where the next program starts, the whole guide would re-time itself on each
// run (issue #105). With this, two expansions of the same window produce the
// same rows — the same placement always draws the same item, no matter where
// the expansion started or how many draws came before it.
func fillerHash(ruleID string, atMs int64, attempt int) uint64 {
	var buf [16]byte
	h := fnv.New64a()
	_, _ = h.Write([]byte(ruleID))
	binary.LittleEndian.PutUint64(buf[0:8], uint64(atMs))
	binary.LittleEndian.PutUint32(buf[8:12], uint32(attempt))
	_, _ = h.Write(buf[:12])
	return h.Sum64()
}

// selectFillerItem picks one item from pool per rule.Selection, mutating
// state for the "sequential" strategy. Reports ok=false iff pool is empty.
//
// Only "sequential" depends on the order the draws happen in (see
// selectionState): "random" and "weighted" derive from at and attempt, so the
// same placement always draws the same item.
//
// For "sequential", the pick-then-check-fit loop in fillGap always commits
// this call's advance even when the picked item ends up not fitting and the
// gap-fill loop stops without inserting it — the cursor is per-Run()-call
// state anyway (see selectionState), so a burned rotation slot on a
// gap-fill's last, rejected candidate is not worth the extra bookkeeping a
// peek/commit split would add.
func selectFillerItem(rule domain.FillerRule, pool []domain.FillerPoolItem, state *selectionState, at time.Time, attempt int) (domain.FillerPoolItem, bool) {
	if len(pool) == 0 {
		return domain.FillerPoolItem{}, false
	}
	switch rule.Selection {
	case domain.SelectionSequential:
		idx := state.seqCursor[rule.ID] % len(pool)
		state.seqCursor[rule.ID]++
		return pool[idx], true
	case domain.SelectionWeighted:
		total := 0
		for _, it := range pool {
			total += it.Weight
		}
		if total <= 0 {
			return pool[0], true
		}
		roll := int(fillerHash(rule.ID, at.UnixMilli(), attempt) % uint64(total))
		acc := 0
		for _, it := range pool {
			acc += it.Weight
			if roll < acc {
				return it, true
			}
		}
		return pool[len(pool)-1], true
	default: // SelectionRandom, or any unrecognized value
		return pool[int(fillerHash(rule.ID, at.UnixMilli(), attempt)%uint64(len(pool)))], true
	}
}

// pickFiller selects the item a filler rule would insert next, without
// emitting an entry — split out from insertFiller (expandChannel) so
// postroll can be picked once, up front, to learn its duration before
// deciding where program items must stop (issue #10's overrun policy).
// ok is false for exactly the same reasons insertFiller used to silently
// no-op: a nil rule, an empty pool, or a non-positive duration.
func pickFiller(rule *domain.FillerRule, poolItems map[string][]domain.FillerPoolItem, catalogDuration map[string]int64, state *selectionState, at time.Time) (domain.FillerPoolItem, int64, bool) {
	if rule == nil {
		return domain.FillerPoolItem{}, 0, false
	}
	item, ok := selectFillerItem(*rule, poolItems[rule.FillerPoolID], state, at, 0)
	if !ok {
		return domain.FillerPoolItem{}, 0, false
	}
	dur := catalogDuration[item.CatalogItemID]
	if dur <= 0 {
		return domain.FillerPoolItem{}, 0, false
	}
	return item, dur, true
}

// maxFitAttemptsLimit is the largest max_fit_attempts a filler rule may carry
// (validated by the API and MCP on write). Each failed attempt costs one more
// look at the pool, so the bound keeps a full-window regeneration cheap.
const maxFitAttemptsLimit = domain.MaxFitAttemptsLimit

// fitAttempts is how many candidates a fit-seeking fill (tail, fallback) may
// reject in a row before it gives up: the rule's max_fit_attempts, 1 (the
// pre-attempts behavior) when unset.
func fitAttempts(rule *domain.FillerRule) int {
	if rule.MaxFitAttempts < 1 {
		return 1
	}
	if rule.MaxFitAttempts > maxFitAttemptsLimit {
		return maxFitAttemptsLimit
	}
	return rule.MaxFitAttempts
}

// fitPicker draws the candidates of one fillGap call. Unlike
// selectFillerItem it can look at several candidates for one stretch of time
// (up to attempts of them, each at most once per round) and it only commits a
// "sequential" rotation position for an item that actually airs: a candidate
// skipped because it did not fit never uses up a slot, and a round in which
// nothing fits leaves the rotation where it was.
type fitPicker struct {
	rule     *domain.FillerRule
	pool     []domain.FillerPoolItem
	durMs    map[string]int64
	attempts int
	state    *selectionState
	// minDur is the shortest positive item of the pool: a residual below it can
	// never be filled, whatever the attempts.
	minDur int64
	// totalWeight is the pool's weight sum, for the weighted strategy.
	totalWeight int
	tried       []int // scratch: pool indexes rejected in the current round
}

func newFitPicker(rule *domain.FillerRule, pool []domain.FillerPoolItem, durMs map[string]int64, state *selectionState) *fitPicker {
	p := &fitPicker{rule: rule, pool: pool, durMs: durMs, attempts: fitAttempts(rule), state: state}
	if p.attempts > len(pool) {
		p.attempts = len(pool)
	}
	for _, it := range pool {
		if d := durMs[it.CatalogItemID]; d > 0 && (p.minDur == 0 || d < p.minDur) {
			p.minDur = d
		}
		p.totalWeight += it.Weight
	}
	return p
}

func (p *fitPicker) wasTried(idx int) bool {
	for _, t := range p.tried {
		if t == idx {
			return true
		}
	}
	return false
}

// candidate returns the pool index of the k-th candidate of a round (k counts
// from 0), or false when the strategy has nothing left to offer.
func (p *fitPicker) candidate(k, seqStart int, at time.Time) (int, bool) {
	n := len(p.pool)
	switch p.rule.Selection {
	case domain.SelectionSequential:
		return (seqStart + k) % n, true
	case domain.SelectionWeighted:
		remaining := p.totalWeight
		for _, t := range p.tried {
			remaining -= p.pool[t].Weight
		}
		if remaining <= 0 {
			// Same fallback as selectFillerItem: unusable weights, first item
			// still on offer.
			for i := range p.pool {
				if !p.wasTried(i) {
					return i, true
				}
			}
			return 0, false
		}
		roll := int(fillerHash(p.rule.ID, at.UnixMilli(), k) % uint64(remaining))
		acc := 0
		for i, it := range p.pool {
			if p.wasTried(i) {
				continue
			}
			acc += it.Weight
			if roll < acc {
				return i, true
			}
		}
		return 0, false
	default: // SelectionRandom, or any unrecognized value
		if k >= n {
			return 0, false
		}
		// Start at a hashed offset and probe forward, so the deterministic
		// draw still never offers a candidate this round already rejected.
		base := int(fillerHash(p.rule.ID, at.UnixMilli(), 0) % uint64(n))
		for step := 0; step < n; step++ {
			idx := (base + step) % n
			if !p.wasTried(idx) {
				return idx, true
			}
		}
		return 0, false
	}
}

// pick returns an item that ends within remaining milliseconds, trying up to
// attempts candidates; ok is false when none fit.
func (p *fitPicker) pick(remaining int64, at time.Time) (domain.FillerPoolItem, int64, bool) {
	if p.minDur == 0 || remaining < p.minDur {
		return domain.FillerPoolItem{}, 0, false
	}
	seqStart := 0
	if p.rule.Selection == domain.SelectionSequential {
		seqStart = p.state.seqCursor[p.rule.ID] % len(p.pool)
	}
	p.tried = p.tried[:0]
	for k := 0; k < p.attempts; k++ {
		idx, ok := p.candidate(k, seqStart, at)
		if !ok {
			break
		}
		item := p.pool[idx]
		// A non-positive duration (bad catalog data) never fits, so it cannot
		// loop forever either.
		if d := p.durMs[item.CatalogItemID]; d > 0 && d <= remaining {
			if p.rule.Selection == domain.SelectionSequential {
				p.state.seqCursor[p.rule.ID] += k + 1
			}
			return item, d, true
		}
		p.tried = append(p.tried, idx)
	}
	return domain.FillerPoolItem{}, 0, false
}

// minTrimmedFillMs is the shortest stretch of a slot worth filling by cutting
// a filler item short, and maxTrimmedFillMs the longest. The tail filler only
// fits whole items, so a slot that ends on a round clock boundary is otherwise
// left with whatever the last item could not cover (0.1-14 s in practice),
// which the client shows as a seam in the guide. Above the cap the stretch is
// a real hole worth reporting (see unfilledSlotWarnings) rather than hiding
// behind a clip cut in half.
const (
	minTrimmedFillMs = 1000
	maxTrimmedFillMs = 240000
)

// fillGap inserts, starting at cursor, as many whole items selected from
// rule's pool as fit before target, advancing the cursor after each one. It
// never cuts an item short. When a picked item does not fit it tries other
// candidates, up to the rule's max_fit_attempts in a row (1 gives up at the
// first miss), and keeps going with whatever does fit while the residual is
// not filled: the attempts bound consecutive misses, not the number of items
// aired. Skipped candidates do not use up a sequential rotation slot (see
// fitPicker). What no candidate can fill is left without an epg_entry, for the
// caller's next layer (the fallback rule, then a gap). It is a no-op
// (returns cursor unchanged) when rule is nil or its pool is empty.
//
// trimToTarget makes the last resort one cut item instead of a hole: when no
// whole item fits the residual and it is between minTrimmedFillMs and
// maxTrimmedFillMs, the shortest item longer than the residual is emitted
// ending exactly at target.
// The client plays that entry for its duration, so a short entry plays a short
// piece of the item — which is what keeps a slot boundary seam-free (issue
// #105). Only the tail uses it: it ends on a scheduled boundary, unlike a
// fallback fill that just runs until the next thing starts.
func fillGap(
	rule *domain.FillerRule,
	poolItemsByPool map[string][]domain.FillerPoolItem,
	catalogDuration map[string]int64,
	cursor, target time.Time,
	kind domain.EpgEntryKind,
	tenantID, channelID string,
	generatedAt int64,
	sourceScheduleItemID *string,
	state *selectionState,
	trimToTarget bool,
) ([]domain.EpgEntry, time.Time) {
	if rule == nil {
		return nil, cursor
	}
	pool := poolItemsByPool[rule.FillerPoolID]
	if len(pool) == 0 {
		return nil, cursor
	}

	picker := newFitPicker(rule, pool, catalogDuration, state)
	var entries []domain.EpgEntry
	for len(entries) < maxLoopEntries {
		remaining := target.Sub(cursor).Milliseconds()
		item, durMs, ok := picker.pick(remaining, cursor)
		if !ok {
			break
		}
		end := cursor.Add(time.Duration(durMs) * time.Millisecond)
		entries = append(entries, domain.EpgEntry{
			ID:                   uuid.NewString(),
			TenantID:             tenantID,
			ChannelID:            channelID,
			Kind:                 kind,
			CatalogItemID:        item.CatalogItemID,
			StartAt:              cursor.UnixMilli(),
			EndAt:                end.UnixMilli(),
			SourceScheduleItemID: sourceScheduleItemID,
			GeneratedAt:          generatedAt,
		})
		cursor = end
	}
	if trimToTarget {
		entries, cursor = trimFill(pool, catalogDuration, entries, cursor, target, kind, tenantID, channelID, generatedAt, sourceScheduleItemID)
	}
	if len(entries) >= maxLoopEntries {
		warnLoopCap(channelID, sourceScheduleItemID)
	}
	return entries, cursor
}

// trimFill closes the last stretch of a gap by cutting one pool item short:
// the shortest item longer than the gap, appended ending exactly at target.
// A residual outside [minTrimmedFillMs, maxTrimmedFillMs], or a pool whose
// items are all shorter than it (they would have fitted whole), is left as it
// is.
func trimFill(
	pool []domain.FillerPoolItem,
	catalogDuration map[string]int64,
	entries []domain.EpgEntry,
	cursor, target time.Time,
	kind domain.EpgEntryKind,
	tenantID, channelID string,
	generatedAt int64,
	sourceScheduleItemID *string,
) ([]domain.EpgEntry, time.Time) {
	remaining := target.Sub(cursor).Milliseconds()
	if remaining < minTrimmedFillMs || remaining > maxTrimmedFillMs {
		return entries, cursor
	}
	var chosen *domain.FillerPoolItem
	var chosenDur int64
	for i := range pool {
		dur := catalogDuration[pool[i].CatalogItemID]
		if dur <= remaining {
			continue
		}
		if chosen == nil || dur < chosenDur {
			chosen, chosenDur = &pool[i], dur
		}
	}
	if chosen == nil {
		return entries, cursor
	}
	entries = append(entries, domain.EpgEntry{
		ID:                   uuid.NewString(),
		TenantID:             tenantID,
		ChannelID:            channelID,
		Kind:                 kind,
		CatalogItemID:        chosen.CatalogItemID,
		StartAt:              cursor.UnixMilli(),
		EndAt:                target.UnixMilli(),
		SourceScheduleItemID: sourceScheduleItemID,
		GeneratedAt:          generatedAt,
	})
	return entries, target
}

// seriesVisit describes one visit of a series item: how much it airs, how
// much of that already aired (a visit resumed after a regeneration), and the
// rotation indexes its entries store.
type seriesVisit struct {
	Amount domain.SeriesAmount
	// Done is the number of episodes of this visit already on the air, for a
	// "count" visit that a regeneration resumes midway.
	Done int
	// RotIdx is stored on every entry of a continuous block's visit (the
	// rotation stays on the item while the visit is under way); RotNext
	// replaces it on the entry that completes the visit, so the rotation moves
	// on. Both nil for a manual block, which has no rotation.
	RotIdx, RotNext *int
	// Mid, when set, puts a midroll break between two consecutive episodes
	// (see midrollSource). PrevEpisode says the entry right before the visit's
	// cursor is itself an episode of a series walk, so a break also goes
	// before the visit's first episode.
	Mid         *midrollSource
	PrevEpisode bool
	// Cuts, with Mid, splits an episode into segments with a midroll between
	// them (see segmenter); nil plays episodes whole. Unit carries its own.
	Cuts CutPlanner
	// BlockID is the block the visit's item belongs to, for the planner.
	BlockID string
	// Shed, when non-nil, collects the breaks a visit gave up to fit its
	// boundary (issue #147), including the in-episode midrolls an episode gives
	// up rather than not airing at all (issue #162).
	Shed *shedFindings
	// Unit, when set, replaces Mid/PrevEpisode: every episode is a unit with
	// its own preroll and postroll and the midroll between episodes (see
	// breakLoop). Used by the endless sequences (continuous items, dynamic
	// blocks), where a unit must fit whole before the limit.
	Unit *breakLoop
	// Series is the series identity of the visit's episodes, for the subject
	// filter of the break templates resolved between them (issue #163). The
	// episodes of one walk are one series, so this is the whole visit's subject.
	Series domain.SeriesRef
	// BudgetEnd is where a duration visit ends (issue #122): the visit's own
	// start plus its budget, never past the hard boundary. The caller sets it
	// because only the caller knows when the visit started — a resumed visit
	// in an endless walk started before the kept head ends. Zero for every
	// other amount.
	BudgetEnd time.Time
	// Report, when set, collects what the budget did to this visit's programme
	// for the channel's warnings (issue #132). Nil in the normal run, where
	// the same facts only reach the log.
	Report *budgetFindings
}

// midrollSource is what a midroll break needs: the resolved midroll rule and
// the data to pick from its pool. The very same pickFiller serves the breaks
// between catalog items of a manual block and the ones between series
// episodes, so rule resolution, pool selection and weights have no special
// case for either. A nil source or a nil rule never breaks.
//
// When a break template governs the boundary (tmpl, see resolveBreak) the
// source airs the template's steps instead of the rule's single item
// (pickBreak); the rule is then nil.
// midrollSource airs the break at one boundary kind of one block. It resolves
// which break template or plain rule applies at the boundary itself, so one
// source built for a whole occurrence still follows the clock: a template may
// carry a daypart window (issue #121), and the airing instant is what decides
// between it and the template that covers the rest of the day.
type midrollSource struct {
	rules     []domain.FillerRule
	templates []domain.BreakTemplate
	kind      domain.FillerKind
	blockID   string
	channelID string
	loc       *time.Location // the channel's timezone, for the daypart windows
	pools     map[string][]domain.FillerPoolItem
	durations map[string]int64
	// series is the series identity of every catalogue item the channel can
	// air, keyed by catalog_item.id, for the subject filter of break templates
	// (issue #163).
	series map[string]domain.SeriesRef
	state  *selectionState

	// steps holds the step sources of each template that has aired, keyed by
	// template id: the window can send one source back and forth between two
	// templates, and neither may lose its fill pickers (or its sequential
	// rotation) in the process.
	steps map[string][]*stepSource
}

// seriesOfItem returns the series identity a block item airs under (issue
// #163): the series a walked item names, whose episodes are not chosen until the
// walk runs, or the catalogue series of a fixed item. The zero ref means the
// item names no series, which only unfiltered break templates match.
func seriesOfItem(catalogSeries map[string]domain.SeriesRef, bi domain.BlockItem) domain.SeriesRef {
	if bi.Series != nil {
		return domain.SeriesRef{ExternalID: bi.Series.SeriesExternalID, Title: bi.Series.SeriesTitle}
	}
	// The materialiser reads block_item rows straight from the table
	// (blockItemColumns, materializer.go:79), where the series lives in the Spec
	// JSON and the Series view stays nil — that view is filled by the authoring
	// queries only. Decoding here is what gives a series item a subject at all;
	// without it every subject-filtered template was inert on the one kind of
	// item that uses them (issue #166).
	if bi.IsSeries() && bi.Spec != nil {
		var spec domain.SeriesSpec
		if err := json.Unmarshal([]byte(*bi.Spec), &spec); err == nil {
			return domain.SeriesRef{ExternalID: spec.SeriesExternalID, Title: spec.SeriesTitle}
		}
	}
	return catalogSeries[bi.CatalogItemID]
}

// seriesOf is seriesOfItem against the channel input.
func (in channelInput) seriesOf(bi domain.BlockItem) domain.SeriesRef {
	return seriesOfItem(in.CatalogSeries, bi)
}

// budgetEndFor is where a duration visit ends: where the visit started (anchor,
// or start when the visit is beginning now) plus its budget, clamped by the
// hard boundary of the occurrence. It reports false for every other amount.
func budgetEndFor(amount domain.SeriesAmount, start, anchor, hardLimit time.Time) (time.Time, bool) {
	budget, ok := amount.Budget()
	if !ok {
		return time.Time{}, false
	}
	if anchor.IsZero() {
		anchor = start
	}
	end := anchor.Add(budget)
	if end.After(hardLimit) {
		end = hardLimit
	}
	return end, true
}

// closeBudget ends a budgeted visit (issue #122): the block's tail rule fills
// what the episodes left, up to the visit's own boundary, and the cursor is
// that boundary — the next item starts exactly there, which is what keeps a
// fixed grid from drifting whatever lengths the episodes have. hardLimit is the
// occurrence's boundary: a budget that runs past it is clamped to it, exactly
// as the overrun policy already drops an item that does not fit (issue #10).
// An episode that ran past the budget (the one overrun the visit tolerates, see
// emitSeries) is where the cursor stays: the grid slips once instead of cutting
// content.
func closeBudget(
	entries *[]domain.EpgEntry,
	tailRule *domain.FillerRule,
	pools map[string][]domain.FillerPoolItem,
	catalogDuration map[string]int64,
	tenantID, channelID string,
	generatedAt int64,
	sourceScheduleItemID *string,
	state *selectionState,
	end, budgetEnd, hardLimit time.Time,
) time.Time {
	if budgetEnd.After(hardLimit) {
		budgetEnd = hardLimit
	}
	if !end.Before(budgetEnd) {
		return end
	}
	tailEntries, _ := fillGap(tailRule, pools, catalogDuration, end, budgetEnd, domain.EpgTail, tenantID, channelID, generatedAt, sourceScheduleItemID, state, true)
	*entries = append(*entries, tailEntries...)
	// A tail rule that cannot fill the remainder leaves the usual short gap;
	// the boundary is still where the next item starts.
	return budgetEnd
}

// emitSeries expands one visit of a series block item into consecutive
// episodes starting at cursor, following the run's playback order, for as
// long as a slot starts before limit and the visit's amount is not reached:
// "count" stops after that many episodes, "series_end" when every episode of
// the cycle in progress has aired (a random series, which has no cycles, airs
// as many episodes as it holds), "slot_end" only at limit. completed reports
// that the amount was reached (never for slot_end), as opposed to the visit
// being cut by limit. With strict, an episode that would end after limit is
// not aired (it and everything after it is dropped, the overrun policy);
// without it the last episode may run past limit, like the last occurrence of
// a window does. Every entry remembers the block item and cycle it came from,
// which is how a later run rebuilds the cursor.
func emitSeries(
	run *seriesRun,
	blockItemID string,
	visit seriesVisit,
	cursor, limit time.Time,
	strict bool,
	kind domain.EpgEntryKind,
	tenantID, channelID string,
	generatedAt int64,
	sourceScheduleItemID *string,
) (entries []domain.EpgEntry, end time.Time, completed bool) {
	aired := visit.Done
	prevEpisode := visit.PrevEpisode
	// A duration amount is a hard end of the visit's own (issue #122): the
	// budget starts where the visit started, and the occurrence boundary still
	// wins when it comes first. Whatever the episodes leave is the block's tail
	// to close, and the next item starts on budgetEnd — that is what turns one
	// block into a fixed grid.
	budget, budgeted := visit.Amount.Budget()
	budgetEnd := visit.BudgetEnd
	if budgeted && budgetEnd.IsZero() {
		budgetEnd = cursor.Add(budget)
	}
	if budgeted && budgetEnd.After(limit) {
		budgetEnd = limit
	}
	// slipped reports the one overrun the budget tolerates: the first airing of
	// a unit, which is a whole programme with its own filler and cannot be cut.
	slipped := false
	reached := func() bool {
		switch visit.Amount.Mode {
		case domain.AmountCount:
			if aired >= visit.Amount.Count {
				return true
			}
			// An interleaved walk set to drop treats the end of the playback
			// cycle as the end of the list: a visit stops there instead of
			// rolling into the next cycle.
			return run.il != nil && run.il.OnExhaustion == domain.OnExhaustionDrop && aired > 0 && run.cycleDone()
		case domain.AmountSeriesEnd:
			if run.order == domain.OrderRandom {
				return aired >= len(run.episodes)
			}
			return aired > 0 && run.cycleDone()
		}
		return false
	}
	if reached() {
		return nil, cursor, true
	}
	for run.emitted < maxSeriesEntries && run.skipped < maxSeriesSkips && cursor.Before(limit) {
		startMs := cursor.UnixMilli()
		slot, ok := run.plan(startMs)
		if !ok {
			break
		}
		// epLimit is what this episode (and the break before it) must fit in. A
		// budgeted visit's end is a boundary of its own and is honoured exactly:
		// an episode that does not fit it loses the midrolls it cannot pay for,
		// and the visit's first airing is cut short instead of allowed to
		// overrun, because a slip moves every item after it (issue #127). A unit
		// is a programme with its preroll and postroll and cannot be cut, so its
		// first airing keeps the one tolerated overrun instead of leaving the
		// window to the tail.
		epLimit := limit
		if budgeted && (visit.Unit == nil || aired > 0) {
			epLimit = budgetEnd
		}
		if visit.Unit != nil {
			if slot.Skip {
				run.skipped++
				cursor = cursor.Add(time.Duration(slot.Episode.DurationMs) * time.Millisecond)
				continue
			}
			rotBefore := 0
			if visit.RotIdx != nil {
				rotBefore = *visit.RotIdx
			}
			var planned seriesSlot
			var plannedStartMs int64
			unitEntries, unitEnd, progIdx, unitOK := visit.Unit.unit(cursor, epLimit, rotBefore, visit.Series, func(start time.Time) (domain.EpgEntry, bool) {
				sl, planOK := run.plan(start.UnixMilli())
				if !planOK || sl.Skip {
					return domain.EpgEntry{}, false
				}
				planned, plannedStartMs = sl, start.UnixMilli()
				cycle := sl.Cycle
				var round *int
				if run.il != nil {
					rd := sl.Round
					round = &rd
				}
				itemID := blockItemID
				return domain.EpgEntry{
					ID:                   uuid.NewString(),
					TenantID:             tenantID,
					ChannelID:            channelID,
					Kind:                 kind,
					CatalogItemID:        sl.Episode.ID,
					StartAt:              plannedStartMs,
					EndAt:                plannedStartMs + sl.Episode.DurationMs,
					SourceScheduleItemID: sourceScheduleItemID,
					GeneratedAt:          generatedAt,
					SourceBlockItemID:    &itemID,
					SeriesCycle:          &cycle,
					SeriesRound:          round,
				}, true
			})
			if !unitOK {
				// A unit that does not fit the budget ends the visit; one that
				// does not fit the occurrence boundary ends the block's airing.
				completed = budgeted && epLimit.Equal(budgetEnd)
				break
			}
			run.commit(plannedStartMs, planned)
			aired++
			completed = reached()
			if visit.RotIdx != nil {
				r := *visit.RotIdx
				if completed && visit.RotNext != nil {
					r = *visit.RotNext
				}
				setRotation(unitEntries, progIdx, r)
			}
			entries = append(entries, unitEntries...)
			cursor = unitEnd
			if budgeted && !slipped && cursor.After(budgetEnd) {
				slipped = true
				warnBudgetSlip(visit.Report, blockItemID, channelID, budget, cursor.Sub(budgetEnd))
			}
			if completed {
				break
			}
			if budgeted && !cursor.Before(budgetEnd) {
				completed = true
				break
			}
			continue
		}
		// A midroll break between two episodes, exactly like the one a manual
		// block puts between two catalog items: it must fit before limit when
		// strict (a break that fits followed by an episode that does not
		// leaves the break last, as it does for catalog items). Breaks carry
		// no block item id, so they are never mistaken for episodes when a
		// later run rebuilds the cursor.
		if prevEpisode && !slot.Skip {
			if parts := visit.Mid.pickBreak(cursor, visit.Series, visit.Series); len(parts) > 0 {
				midEnd := cursor.Add(time.Duration(parts.total()) * time.Millisecond)
				if strict && midEnd.After(epLimit) {
					// A break that does not fit the budget ends the visit: the
					// tail closes what is left instead.
					completed = budgeted && epLimit.Equal(budgetEnd)
					break
				}
				at := cursor
				for _, part := range parts {
					partEnd := at.Add(time.Duration(part.dur) * time.Millisecond)
					mid := domain.EpgEntry{
						ID:                   uuid.NewString(),
						TenantID:             tenantID,
						ChannelID:            channelID,
						Kind:                 domain.EpgMidRoll,
						CatalogItemID:        part.item.CatalogItemID,
						StartAt:              at.UnixMilli(),
						EndAt:                partEnd.UnixMilli(),
						SourceScheduleItemID: sourceScheduleItemID,
						GeneratedAt:          generatedAt,
					}
					if visit.RotIdx != nil {
						r := *visit.RotIdx
						mid.RotationNext = &r
					}
					entries = append(entries, mid)
					at = partEnd
				}
				cursor = midEnd
				startMs = cursor.UnixMilli()
				if slot, ok = run.plan(startMs); !ok {
					break
				}
			}
		}
		epEnd := cursor.Add(time.Duration(slot.Episode.DurationMs) * time.Millisecond)
		if slot.Skip {
			if strict && epEnd.After(epLimit) {
				completed = budgeted && epLimit.Equal(budgetEnd)
				break
			}
			run.skipped++
			cursor = epEnd
			continue
		}
		cycle := slot.Cycle
		var round *int
		if run.il != nil {
			rd := slot.Round
			round = &rd
		}
		itemID := blockItemID
		e := domain.EpgEntry{
			ID:                   uuid.NewString(),
			TenantID:             tenantID,
			ChannelID:            channelID,
			Kind:                 kind,
			CatalogItemID:        slot.Episode.ID,
			StartAt:              startMs,
			EndAt:                epEnd.UnixMilli(),
			SourceScheduleItemID: sourceScheduleItemID,
			GeneratedAt:          generatedAt,
			SourceBlockItemID:    &itemID,
			SeriesCycle:          &cycle,
			SeriesRound:          round,
		}
		if visit.RotIdx != nil {
			r := *visit.RotIdx
			e.RotationNext = &r
		}
		// An episode cut into segments (cuts.go) takes the breaks' time too.
		seg := segmenter{planner: visit.Cuts, mid: visit.Mid, channelID: channelID, blockID: visit.BlockID, subject: visit.Series}
		var epEntries []domain.EpgEntry
		if budgeted && visit.Unit == nil {
			// The budget is the visit's own end, so the episode is made to fit
			// it rather than allowed to overrun it: midrolls it cannot pay for
			// are dropped, and an episode that still does not fit is dropped
			// whole — the visit ends and the tail covers up to the budget end
			// (issue #162: a piece of an episode is not aired, whichever
			// boundary would have cut it).
			fitted := seg.splitWithin(e, epLimit)
			if !fitted.aired {
				// Not even the episode on its own fits the budget: it does not
				// air at all, and the tail covers up to the budget end (issue
				// #162 — the cut that used to air two minutes of it is gone).
				if !run.squeezeLogged {
					run.squeezeLogged = true
					warnBudgetDrop(visit.Report, blockItemID, channelID, budget)
				}
				completed = true
				break
			}
			epEntries = fitted.entries
			if fitted.skipped > 0 && !run.squeezeLogged {
				run.squeezeLogged = true
				warnBudgetSqueeze(visit.Report, blockItemID, channelID, budget, fitted.skipped)
			}
		} else {
			epEntries = seg.split(e)
			if strict && spanEnd(epEntries).After(epLimit) {
				// The episode does not fit its boundary with its in-episode
				// breaks, but it may fit alone: the breaks go — last one first —
				// and it airs whole instead of not airing at all (issue #162).
				if shed := seg.splitWithin(e, epLimit); shed.aired {
					visit.Shed.record(visit.BlockID, time.UnixMilli(startMs), shed.skipped, shed.dropped, false)
					epEntries = shed.entries
				}
			}
		}
		epEnd = spanEnd(epEntries)
		if strict && epEnd.After(epLimit) {
			// Stopping because the budget is spent is the visit ending, so the
			// block moves on to its next item; stopping because the occurrence
			// boundary came first ends the block's airing (issue #10).
			completed = budgeted && epLimit.Equal(budgetEnd)
			break
		}
		run.commit(startMs, slot)
		aired++
		cursor = epEnd
		prevEpisode = true
		if budgeted && !slipped && cursor.After(budgetEnd) {
			slipped = true
			warnBudgetSlip(visit.Report, blockItemID, channelID, budget, cursor.Sub(budgetEnd))
		}
		completed = reached()
		if completed && visit.RotIdx != nil && visit.RotNext != nil {
			r := *visit.RotNext
			for i := range epEntries {
				epEntries[i].RotationNext = &r
			}
		}
		entries = append(entries, epEntries...)
		if completed {
			break
		}
		// The budget is spent: the visit ends here and the block's tail closes
		// what the episodes left, so the next item starts on budgetEnd.
		if budgeted && !cursor.Before(budgetEnd) {
			completed = true
			break
		}
	}
	if !completed && cursor.Before(limit) && (run.emitted >= maxSeriesEntries || run.skipped >= maxSeriesSkips) && !run.capLogged {
		run.capLogged = true
		logging.Warnf("materializer: series cap hit: block item %s on channel %s stopped after %d entries (%d skipped slots), the rest of the window is not filled by it (cap %d entries / %d skips; items this short are almost certainly bad catalog data)",
			blockItemID, channelID, run.emitted, run.skipped, maxSeriesEntries, maxSeriesSkips)
	}
	return entries, cursor, completed
}

// maxRepeatEntries bounds the entries one repeating block occurrence emits, as
// maxSeriesEntries does for a series item: a list of near-zero-length items
// would otherwise fill a whole window with millions of rows.
const maxRepeatEntries = maxSeriesEntries

// warnBudgetSlip names the one overrun a duration amount tolerates: a unit
// (a programme with its preroll and postroll) longer than the whole budget,
// aired whole instead of cut, which pushes every following item of that
// occurrence late (issue #122). The next item budgets from its own start, so
// the slip does not accumulate. Episodes, which can be cut, no longer slip:
// see warnBudgetSqueeze.
func warnBudgetSlip(report *budgetFindings, blockItemID, channelID string, budget time.Duration, over time.Duration) {
	logging.Warnf("materializer: block item %s on channel %s: an episode does not fit its %d-minute budget and airs whole, so the grid slips %d s (the next item realigns to its own budget)",
		blockItemID, channelID, int(budget.Minutes()), int(over.Seconds()))
	report.slip(blockItemID, budget, over)
}

// warnBudgetSqueeze tells whoever authored the block what the budget did to the
// programme it holds: the midrolls it gave up. It is the author-facing half of
// issue #127 — the grid no longer says anything about a show that does not fit
// its slot, so the log has to.
func warnBudgetSqueeze(report *budgetFindings, blockItemID, channelID string, budget time.Duration, skipped int) {
	logging.Warnf("materializer: block item %s on channel %s: an episode does not fit its %d-minute budget with its breaks, so %d midroll(s) are skipped (give the item a budget that fits its own length, or shorten its breaks, to air it whole)",
		blockItemID, channelID, int(budget.Minutes()), skipped)
	report.squeeze(blockItemID, budget, skipped)
}

// warnBudgetDrop tells whoever authored the block that an episode does not fit
// its budget even without its breaks, so it does not air and the filler covers
// the budget instead (issue #162).
func warnBudgetDrop(report *budgetFindings, blockItemID, channelID string, budget time.Duration) {
	logging.Warnf("materializer: block item %s on channel %s: an episode does not fit its %d-minute budget even without its breaks, so it is not aired and the filler covers the budget (give the item a budget that fits its own length)",
		blockItemID, channelID, int(budget.Minutes()))
	report.drop(blockItemID, budget)
}

// fillLoopingBlock inserts, starting at cursor, entries drawn from a
// continuous, wrapping walk over items (a block's block_item list) until
// target — same "whole items only, never cut short" contract as fillGap, but
// keyed by cursorKey in state instead of a filler_rule's ID, and always
// sequential: an endless block has no selection_strategy of its own, it just
// rotates through everything it holds, in order, forever. This is what makes a
// "genre channel" real programming (kind=program) instead of filler: it never
// really "ends" until the next schedule_item occurrence (or the end of the
// materialized window).
//
// Every program (a catalog item, or an episode of a series/criteria item) is a
// unit with the filler rules' preroll before and postroll after it, and the
// midroll goes between two consecutive programs (see breakLoop); a unit is aired
// only whole. What is left when the next unit no longer fits is for the caller's
// tail and fallback rules. br carries the rules and, for a span resuming after
// a kept head, the stage the previous unit stopped at.
//
// cursorKey must be scoped by channelID, not just blockID (issue #7's
// point 2): a Schedule (and any dynamic Block it schedules) can be assigned
// to more than one channel, and each channel's loop position must be
// independent — two channels airing the same dynamic block must not silently
// share (and race on) one rotation cursor within a single Run().
//
// With once (a continuous item over a manual block set to play once) the
// rotation does not wrap: the position is the unwrapped index into items, the
// walk stops when it reaches len(items), and that value is what the entries
// persist, so a later run still knows the list has been played. A walk that
// goes around the list without airing anything (empty list, empty series)
// stops instead of spinning.
func fillLoopingBlock(
	items []domain.BlockItem,
	runs map[string]*seriesRun,
	catalogDuration map[string]int64,
	catalogSeries map[string]domain.SeriesRef,
	cursor, target time.Time,
	kind domain.EpgEntryKind,
	tenantID, channelID string,
	generatedAt int64,
	sourceScheduleItemID *string,
	cursorKey string,
	resumeDone int,
	br *breakLoop,
	tailRule *domain.FillerRule,
	pools map[string][]domain.FillerPoolItem,
	visitAnchor time.Time,
	once bool,
	state *selectionState,
	report *budgetFindings,
) ([]domain.EpgEntry, time.Time) {
	if len(items) == 0 {
		return nil, cursor
	}
	var entries []domain.EpgEntry
	// A kept head can end between a program and its postroll.
	if post, end, ok := br.flushPost(cursor, target, state.seqCursor[cursorKey]); !ok {
		return nil, cursor
	} else {
		entries = append(entries, post...)
		cursor = end
	}
	emptySeries := 0
	// idle counts consecutive iterations that aired nothing and did not move
	// the cursor; a whole lap of them is a zero-progress cycle.
	idle := 0
	lastLen, lastCursor := 0, cursor
	for len(entries) < maxLoopEntries {
		if len(entries) == lastLen && cursor.Equal(lastCursor) {
			idle++
			if idle > 2*len(items) {
				break
			}
		} else {
			idle = 0
		}
		lastLen, lastCursor = len(entries), cursor
		idx := state.seqCursor[cursorKey]
		next := idx + 1
		if once {
			if idx >= len(items) {
				break
			}
		} else {
			idx %= len(items)
			next = (idx + 1) % len(items)
		}
		bi := items[idx]
		if bi.IsWalked() {
			// A "slot_end" series stays on the air until target: the rotation
			// sits on it (every entry stores idx), so the next gap resumes
			// it. A "count"/"series_end" visit airs its amount and then the
			// rotation moves to the next item (the entry completing the
			// visit stores idx+1, unwrapped so a one-item block can tell a
			// finished visit from a running one); a visit cut by target
			// stays on the item. A series with no episodes is skipped; if
			// every item is one, stop.
			run := runs[bi.ID]
			if run == nil || run.empty() {
				emptySeries++
				if emptySeries >= len(items) {
					break
				}
				state.seqCursor[cursorKey] = idx + 1
				continue
			}
			emptySeries = 0
			run.catchUp(cursor.UnixMilli())
			rot, nxt := idx, idx+1
			visit := seriesVisit{Amount: run.amount, Done: resumeDone, RotIdx: &rot, RotNext: &nxt, Unit: br, Report: report, Shed: br.sheds, Series: seriesOfItem(catalogSeries, bi)}
			// The first visit of the walk is the one a kept head may have cut
			// short: its budget is anchored to the last boundary the previous
			// generation left behind, advanced to the boundary the head reaches.
			// A head that ends inside a visit means that visit still owes its
			// closing tail, so the resumed one is the next boundary, not the one
			// the head ended in (issue #122).
			anchor := visitAnchor
			visitAnchor = time.Time{}
			if budget, ok := run.amount.Budget(); ok && !anchor.IsZero() {
				if anchor.Before(cursor) {
					steps := (cursor.Sub(anchor) + budget - 1) / budget
					anchor = anchor.Add(steps * budget)
				}
				if anchor.After(cursor) {
					// The visit the head cut short still owes its closing tail:
					// the grid puts the next item on that boundary, not on the
					// head's end.
					cursor = closeBudget(&entries, tailRule, pools, catalogDuration, tenantID, channelID, generatedAt, sourceScheduleItemID, state, cursor, anchor, target)
				}
			}
			budgetEnd, budgeted := budgetEndFor(run.amount, cursor, anchor, target)
			if budgeted {
				visit.BudgetEnd = budgetEnd
			}
			resumeDone = 0
			seriesEntries, end, completed := emitSeries(run, bi.ID, visit, cursor, target, true, kind, tenantID, channelID, generatedAt, sourceScheduleItemID)
			entries = append(entries, seriesEntries...)
			// A budgeted item closes on its own boundary here too, so an
			// endless walk keeps the grid instead of drifting (issue #122).
			if budgeted {
				end = closeBudget(&entries, tailRule, pools, catalogDuration, tenantID, channelID, generatedAt, sourceScheduleItemID, state, end, budgetEnd, target)
			}
			cursor = end
			if !completed {
				break
			}
			state.seqCursor[cursorKey] = idx + 1
			continue
		}
		emptySeries = 0
		durMs := effectiveDuration(bi, catalogDuration)
		if durMs <= 0 {
			break
		}
		unitEntries, end, progIdx, ok := br.unit(cursor, target, idx, seriesOfItem(catalogSeries, bi), func(start time.Time) (domain.EpgEntry, bool) {
			return domain.EpgEntry{
				ID:                   uuid.NewString(),
				TenantID:             tenantID,
				ChannelID:            channelID,
				Kind:                 kind,
				CatalogItemID:        bi.CatalogItemID,
				StartAt:              start.UnixMilli(),
				EndAt:                start.Add(time.Duration(durMs) * time.Millisecond).UnixMilli(),
				SourceScheduleItemID: sourceScheduleItemID,
				GeneratedAt:          generatedAt,
			}, true
		})
		if !ok {
			break
		}
		setRotation(unitEntries, progIdx, next)
		entries = append(entries, unitEntries...)
		cursor = end
		state.seqCursor[cursorKey] = idx + 1
	}
	if len(entries) >= maxLoopEntries {
		warnLoopCap(channelID, sourceScheduleItemID)
	}
	return entries, cursor
}

// expandChannel is the core of the materializer: schedule_item occurrences
// plus block/filler data in, a flat, gap-free (where filler rules allow),
// non-overlapping list of epg_entry rows out. It never touches storage.DB —
// all inputs are pre-fetched by the orchestrator — which is what makes it
// straightforward to unit test.
//
// now/scanFrom/windowEnd are all UTC. Entries whose EndAt <= now can appear
// in the result (an occurrence starting within the lookback window but
// ending before now); the caller (materializer.go) is responsible for
// discarding those before writing to epg_entry.
func expandChannel(in channelInput, now, scanFrom, windowEnd time.Time, state *selectionState) []domain.EpgEntry {
	entries := expandLayer(in, now, scanFrom, windowEnd, state)

	if !in.KeptUntil.IsZero() {
		keptMs := in.KeptUntil.UnixMilli()
		kept := entries[:0]
		for _, e := range entries {
			if e.StartAt >= keptMs {
				kept = append(kept, e)
			}
		}
		entries = kept
	}

	return entries
}

// baseGapFiller returns the function the pinned layer calls for a span no
// pinned occurrence claims: it lays the base layer's entries of that span down
// and hands what the base does not cover to fill (the channel's fallback
// rule). base is the base layer expanded over the whole window as if it ran
// all the time, so what airs at an instant is what the base would have aired
// there anyway, whatever the pinned layer did before:
//
//   - entries inside the span are kept as they are;
//   - a program that began before the span (a pinned occurrence covered its
//     beginning) continues from where it is: the entry starts with the span
//     and seeks into the file (ItemOffsetMs);
//   - when boundary is true, the span ends at a pinned occurrence that must
//     start on time, so a program running past it does not air at all — its
//     remainder never plays here, and a piece of it is the fragment issue #162
//     retired, so the span goes to fill instead — and anything else running
//     past it is dropped;
//   - a program with less than unfilledSlotMin of it left in the span is not
//     worth a cut and is dropped, like every other kind of entry (preroll,
//     midroll, postroll, tail, fallback) that is not wholly inside the span.
//
// What these drops leave empty goes to fill, which only lays down whole
// fillers that fit.
func baseGapFiller(base []domain.EpgEntry, emit func(domain.EpgEntry), fill func(from, to time.Time)) func(from, to time.Time, boundary bool) {
	sorted := append([]domain.EpgEntry(nil), base...)
	sort.SliceStable(sorted, func(i, j int) bool { return sorted[i].StartAt < sorted[j].StartAt })
	minPart := unfilledSlotMin.Milliseconds()
	return func(from, to time.Time, boundary bool) {
		cur := from
		toMs := to.UnixMilli()
		for _, e := range sorted {
			curMs := cur.UnixMilli()
			if e.EndAt <= curMs {
				continue
			}
			if e.StartAt >= toMs {
				break
			}
			// An entry of the base layer that runs past a pinned boundary is not
			// aired: the pinned occurrence starts on time, and what is left of
			// this airing is a piece of a programme with no remainder to play
			// (issue #162 — a fragment is not television, and the guide cannot
			// say it is one). The span goes to fill below.
			if boundary && e.EndAt > toMs {
				continue
			}
			if e.StartAt < curMs {
				// A programme that began before the span is the base layer
				// resuming mid-airing, not a cut: it keeps its full end.
				start := curMs
				if e.Kind != domain.EpgProgram || e.EndAt-start < minPart {
					continue
				}
				e.ItemOffsetMs += start - e.StartAt
				e.StartAt = start
			}
			if e.StartAt > curMs {
				fill(cur, time.UnixMilli(e.StartAt).UTC())
			}
			e.ID = uuid.NewString()
			emit(e)
			cur = time.UnixMilli(e.EndAt).UTC()
		}
		if cur.Before(to) {
			fill(cur, to)
		}
	}
}

// expandLayer is expandChannel without the final cut of the kept head: the
// entries of one layer, which may start before in.KeptUntil. With a base
// schedule it expands the base layer first (a recursive call on the base
// items) and fills the pinned layer's gaps from it.
func expandLayer(in channelInput, now, scanFrom, windowEnd time.Time, state *selectionState) []domain.EpgEntry {
	// The channel's own zone, not the runtime's: a weekly 21:00 aired in UTC is
	// three hours early for an author in America/Sao_Paulo (issue #126).
	loc := in.location()

	occurrences := buildOccurrences(in.ScheduleItems, loc, scanFrom, windowEnd)
	generatedAt := now.UnixMilli()

	// The continuous item (at most one per schedule, validated by the API)
	// is the base layer: it airs in every gap the timed items leave, in
	// place of the channel's fallback filler.
	var continuous *domain.ScheduleItem
	for i := range in.ScheduleItems {
		if in.ScheduleItems[i].Recurrence == domain.RecurrenceContinuous {
			continuous = &in.ScheduleItems[i]
			break
		}
	}
	// With a base schedule the gaps are the base layer's, not the pinned
	// schedule's continuous item's.
	var baseEntries []domain.EpgEntry
	if in.HasBase {
		continuous = nil
		baseIn := in
		baseIn.ScheduleItems = in.BaseScheduleItems
		baseIn.BaseScheduleItems = nil
		baseIn.HasBase = false
		baseIn.Residuals = nil
		baseIn.TailRuns = nil
		// Its own selection state: the base layer's rotations and filler
		// cursors must not start where the pinned layer's ended.
		baseEntries = expandLayer(baseIn, now, scanFrom, windowEnd, newSelectionState())
	}
	continuousKey := ""
	// Never generate the continuous item in the past or inside the kept head.
	continuousFloor := now
	if in.KeptUntil.After(continuousFloor) {
		continuousFloor = in.KeptUntil
	}
	if continuous != nil {
		continuousKey = in.ChannelID + "|continuous|" + continuous.ID
		state.seqCursor[continuousKey] = in.ContinuousStart
	}

	var entries []domain.EpgEntry
	cursor := scanFrom

	// playOnce reports a manual block that airs its list once (list_mode
	// "once"); dynamic blocks and repeating manual blocks loop.
	playOnce := func(blockID string) bool {
		return !in.DynamicBlockIDs[blockID] && !in.RepeatBlockIDs[blockID]
	}

	// noteResidual records what a slot is left with at a real boundary when no
	// fallback rule will cover it (see residual); seams under a minute are not
	// worth a warning.
	//
	// With a base schedule the base layer covers a slot's leftover, so nothing is
	// recorded there; only what the base itself leaves empty is (see baseFill),
	// attributed to the block of the slot that precedes it.
	lastSlotBlock := ""
	noteResidual := func(blockID string, from, to time.Time) {
		lastSlotBlock = blockID
		if in.HasBase {
			return
		}
		if in.Residuals == nil || to.Sub(from) < unfilledSlotMin || !to.After(now) {
			return
		}
		if resolveFillerRule(in.FillerRules, domain.FillerFallback, "", in.ChannelID) != nil {
			return
		}
		*in.Residuals = append(*in.Residuals, residual{BlockID: blockID, Length: to.Sub(from)})
	}

	// noteTailRun records a slot's leftover that the tail filler covered, so a
	// slot that turns into a run of filler is visible to its author and not only
	// to a viewer at midnight (issue #108). None of this is a gap, which is why
	// noteResidual above cannot see it: the filler fills it.
	noteTailRun := func(blockID string, from, to time.Time, filled []domain.EpgEntry) {
		if in.TailRuns == nil || len(filled) == 0 {
			return
		}
		if length := to.Sub(from); length >= tailRunMin {
			*in.TailRuns = append(*in.TailRuns, tailRun{BlockID: blockID, Length: length, Items: len(filled)})
		}
	}

	baseHoleIsResidual := false
	fillFallbackOnly := func(from, to time.Time) {
		if baseHoleIsResidual && in.Residuals != nil && lastSlotBlock != "" &&
			to.Sub(from) >= unfilledSlotMin && to.After(now) &&
			resolveFillerRule(in.FillerRules, domain.FillerFallback, "", in.ChannelID) == nil {
			*in.Residuals = append(*in.Residuals, residual{BlockID: lastSlotBlock, Length: to.Sub(from)})
		}
		rule := resolveFillerRule(in.FillerRules, domain.FillerFallback, "", in.ChannelID)
		gapEntries, _ := fillGap(rule, in.PoolItems, in.CatalogDuration, from, to, domain.EpgFallback, in.TenantID, in.ChannelID, generatedAt, nil, state, false)
		entries = append(entries, gapEntries...)
	}

	var baseFill func(from, to time.Time, boundary bool)
	if in.HasBase {
		inner := baseGapFiller(baseEntries, func(e domain.EpgEntry) { entries = append(entries, e) }, fillFallbackOnly)
		baseFill = func(from, to time.Time, boundary bool) {
			// A hole only counts when the span ends at a real next timed item.
			baseHoleIsResidual = boundary
			inner(from, to, boundary)
			baseHoleIsResidual = false
		}
	}

	// fillFallbackGap fills a span no timed item claims: with the continuous
	// item's rotation when the schedule has one (whole programs only, so a
	// residual shorter than the next program is handed to the fallback rule),
	// otherwise with the channel-scoped fallback rule alone.
	//
	// boundary says the span ends at a real next timed item, as opposed to the
	// end of the window.
	fillFallbackGap := func(from, to time.Time, boundary bool) {
		if baseFill != nil {
			baseFill(from, to, boundary)
			return
		}
		if continuous == nil {
			fillFallbackOnly(from, to)
			return
		}
		start := from
		if start.Before(continuousFloor) {
			start = continuousFloor
		}
		if !start.Before(to) {
			return
		}
		// A visit the kept head left midway resumes only if the new span
		// starts exactly where the head ends.
		resume := 0
		if !in.KeptUntil.IsZero() && start.Equal(in.KeptUntil) {
			resume = in.ContinuousVisitDone
		}
		stage := stageFresh
		if start.Equal(in.KeptUntil) {
			stage = in.ContinuousStage
		}
		pre, mid, post := in.breakSources(continuous.RunKey(), loc, state)
		br := newBreakLoop(pre, mid, post, stage, in.TenantID, in.ChannelID, generatedAt, &continuous.ID)
		br.cuts, br.blockID, br.sheds = in.CutPlanner, continuous.RunKey(), in.Shed
		// A span that starts exactly where the kept head ends may continue a
		// visit the head cut short; ContinuousVisitStart is where that visit
		// began (zero when the head ended between two visits), which is what a
		// duration budget has to be anchored to (issue #122).
		anchor := time.Time{}
		if start.Equal(in.KeptUntil) {
			anchor = in.ContinuousVisitStart
		}
		loopEntries, end := fillLoopingBlock(in.BlockItems[continuous.RunKey()], in.Series, in.CatalogDuration, in.CatalogSeries, start, to, domain.EpgProgram, in.TenantID, in.ChannelID, generatedAt, &continuous.ID, continuousKey, resume, br, resolveFillerRule(in.FillerRules, domain.FillerTail, continuous.RunKey(), in.ChannelID), in.PoolItems, anchor, playOnce(continuous.RunKey()), state, in.Budget)
		entries = append(entries, loopEntries...)
		// Whole units no longer fit: the block's tail policy decides whether the
		// leftover is covered at all, and the tail filler covers it (issue
		// #108). No programme piece airs there any more (issue #162).
		if end.Before(to) {
			// 'skip' leaves the hole, 'filler' (the default, and what the
			// retired 'cut' reads as) fills it.
			if !in.tailSkipped(continuous.RunKey()) {
				tailRule := resolveFillerRule(in.FillerRules, domain.FillerTail, continuous.RunKey(), in.ChannelID)
				tailEntries, tailEnd := fillGap(tailRule, in.PoolItems, in.CatalogDuration, end, to, domain.EpgTail, in.TenantID, in.ChannelID, generatedAt, &continuous.ID, state, false)
				entries = append(entries, tailEntries...)
				noteTailRun(continuous.RunKey(), end, tailEnd, tailEntries)
				end = tailEnd
			}
		}
		if end.Before(to) {
			if boundary {
				noteResidual(continuous.RunKey(), end, to)
			}
			fillFallbackOnly(end, to)
		}
	}

	for i, occ := range occurrences {
		actualStart := occ.NominalStart
		if cursor.After(actualStart) {
			actualStart = cursor
		}
		if actualStart.After(cursor) {
			// A gap with nothing scheduled: [cursor, actualStart). Only a
			// channel-scoped fallback rule fills this (Passo B.2) — no
			// schedule_item owns it, so SourceScheduleItemID stays nil.
			fillFallbackGap(cursor, actualStart, true)
		}
		cursor = actualStart
		slotStart := len(entries)

		scheduleItemID := occ.ScheduleItemID
		items := in.BlockItems[occ.BlockID]
		preroll := in.breakSource(domain.FillerPreRoll, occ.BlockID, loc, state)
		midSrc := in.breakSource(domain.FillerMidRoll, occ.BlockID, loc, state)
		postroll := in.breakSource(domain.FillerPostRoll, occ.BlockID, loc, state)
		tailRule := resolveFillerRule(in.FillerRules, domain.FillerTail, occ.BlockID, in.ChannelID)

		// nominalNextStart is the hard boundary this occurrence must never
		// cross (issue #10: a schedule_item's nominal start is always
		// honored, never delayed by a previous occurrence running long) —
		// but only when there IS a next occurrence. windowEnd is just how
		// far this particular materializer Run() happened to compute ahead
		// to, not a real commitment the schedule made; the last occurrence
		// in a window is free to run past it exactly as before (the next
		// Run() picks up the continuation), see hasNextOccurrence below.
		//
		// A self-imposed end (issue #120: duration_minutes) is a boundary of
		// its own and behaves exactly like a next occurrence: the trailing
		// item that does not fit is dropped, postroll is reserved for the
		// sign-off and the tail fills up to it. Whichever comes first wins,
		// so a duration longer than the distance to the next occurrence is
		// clamped by that occurrence instead of overlapping it.
		hasNextOccurrence := i+1 < len(occurrences)
		nominalNextStart := windowEnd
		if hasNextOccurrence {
			nominalNextStart = occurrences[i+1].NominalStart
		}
		hardEnd := !occ.NominalEnd.IsZero()
		if hardEnd {
			if hasNextOccurrence && occ.NominalEnd.After(nominalNextStart) {
				logging.Warnf("materializer: schedule_item %s on channel %s: duration_minutes runs past the next occurrence, clamping the window to it", occ.ScheduleItemID, in.ChannelID)
			} else {
				nominalNextStart = occ.NominalEnd
			}
			hasNextOccurrence = true
		}

		// emit appends one entry starting at cursor and advances cursor past
		// it. Every insertion in this occurrence (preroll/program/midroll/
		// postroll) goes through this so cursor is always the single source
		// of truth for "what time is it now".
		emit := func(catalogItemID string, dur int64, kind domain.EpgEntryKind) {
			end := cursor.Add(time.Duration(dur) * time.Millisecond)
			entries = append(entries, domain.EpgEntry{
				ID:                   uuid.NewString(),
				TenantID:             in.TenantID,
				ChannelID:            in.ChannelID,
				Kind:                 kind,
				CatalogItemID:        catalogItemID,
				StartAt:              cursor.UnixMilli(),
				EndAt:                end.UnixMilli(),
				SourceScheduleItemID: &scheduleItemID,
				GeneratedAt:          generatedAt,
			})
			cursor = end
		}

		// emitBreak airs every part of a break back to back: one entry for a plain
		// rule, the steps' items for a break template.
		emitBreak := func(parts breakParts, kind domain.EpgEntryKind) {
			for _, p := range parts {
				emit(p.item.CatalogItemID, p.dur, kind)
			}
		}
		insertFiller := func(src *midrollSource, kind domain.EpgEntryKind, ended, next domain.SeriesRef) {
			emitBreak(src.pickBreak(cursor, ended, next), kind)
		}
		// The preroll belongs to the first item of the block and the postroll to
		// the last one, which is the series their subject filter is matched
		// against (issue #163). The postroll is picked before the list runs
		// because its length is reserved out of the occurrence boundary, so it
		// names the last authored item even if that item is the one the cutoff
		// drops.
		firstSubject, lastSubject := domain.SeriesRef{}, domain.SeriesRef{}
		if len(items) > 0 {
			firstSubject = in.seriesOf(items[0])
			lastSubject = in.seriesOf(items[len(items)-1])
		}

		if in.DynamicBlockIDs[occ.BlockID] {
			// A dynamic block has no fixed end — it loops its (dynamically
			// resolved) item list to fill every instant up to nominalNextStart,
			// tagged as real programming. It already never crosses that
			// boundary by construction, so it needs no overrun handling of
			// its own. Like a continuous item, every program gets the block's
			// (or the channel's) preroll before and postroll after it, with the
			// midroll between two programs (breakLoop); the tail covers what is
			// left when whole programs no longer fit.
			// cursorKey includes ChannelID (see fillLoopingBlock's doc comment)
			// so two channels sharing this dynamic block via the same Schedule
			// don't share loop position.
			cursorKey := in.ChannelID + "|" + occ.BlockID
			pre, mid, post := in.breakSources(occ.BlockID, loc, state)
			br := newBreakLoop(pre, mid, post, stageFresh, in.TenantID, in.ChannelID, generatedAt, &scheduleItemID)
			br.sheds = in.Shed
			br.cuts, br.blockID = in.CutPlanner, occ.BlockID
			loopEntries, newCursor := fillLoopingBlock(items, in.Series, in.CatalogDuration, in.CatalogSeries, cursor, nominalNextStart, domain.EpgProgram, in.TenantID, in.ChannelID, generatedAt, &scheduleItemID, cursorKey, 0, br, tailRule, in.PoolItems, time.Time{}, false, state, in.Budget)
			entries = append(entries, loopEntries...)
			cursor = newCursor
			// The leftover of the last round belongs to the block's tail policy
			// (issue #108): cover it with filler (the default), or leave the
			// hole and let the guide report it. Nothing airs a piece of the
			// next programme there any more (issue #162).
			if cursor.Before(nominalNextStart) && tailRule != nil && !in.tailSkipped(occ.BlockID) {
				tailEntries, tailEnd := fillGap(tailRule, in.PoolItems, in.CatalogDuration, cursor, nominalNextStart, domain.EpgTail, in.TenantID, in.ChannelID, generatedAt, &scheduleItemID, state, true)
				entries = append(entries, tailEntries...)
				noteTailRun(occ.BlockID, cursor, tailEnd, tailEntries)
				cursor = tailEnd
			}
			if hasNextOccurrence {
				noteResidual(occ.BlockID, cursor, nominalNextStart)
			}
			noteOccupancy(in.Occupancy, occ.BlockID, nominalNextStart.Sub(occ.NominalStart), entries[slotStart:])
			continue
		}

		insertFiller(preroll, domain.EpgPreRoll, firstSubject, firstSubject)

		// Overrun policy (issue #10): "stop before end", but only when
		// hasNextOccurrence — a manual block's own nominal start is never
		// delayed by the previous one running long, so its content must
		// stop in time to let nominalNextStart happen on schedule. postroll
		// counts toward that budget (it's the block's sign-off, always
		// played in full) and is reserved for up front, which is why it's
		// picked here rather than after the items loop like preroll/midroll
		// are: program items (and any midroll between them) that don't fit
		// before nominalNextStart once postroll's own time is set aside are
		// simply dropped, in order, starting from the first one that
		// doesn't fit — down to zero items if even the first one alone
		// doesn't fit. This can end a block earlier than its full item list
		// would otherwise call for; there's no client-side support for
		// trimming a single item mid-playback, so "drop whole trailing
		// items" is the only available lever (see the issue's "Open
		// questions"). Without a next occurrence, there's nothing to
		// protect: items and postroll play in full, exactly as before this
		// issue.
		var postrollParts breakParts
		itemsCutoff := nominalNextStart
		if hasNextOccurrence {
			// The block ends here: the next programme is the next block's first
			// item, which this walk does not hold, so only the ended side is
			// known (issue #165).
			postrollParts = postroll.pickBreak(cursor, lastSubject, domain.SeriesRef{})
			if len(postrollParts) > 0 {
				itemsCutoff = nominalNextStart.Add(-time.Duration(postrollParts.total()) * time.Millisecond)
			}
		}
		repeat := !playOnce(occ.BlockID)
		fits := func(dur int64) bool {
			if !hasNextOccurrence {
				return true
			}
			return !cursor.Add(time.Duration(dur) * time.Millisecond).After(itemsCutoff)
		}

		// midBreak is the midroll between item idx and the next one of the
		// block: the same step for a catalog item and for a series visit's
		// last episode. It reports false when the block must stop (the
		// break does not fit before the boundary).
		//
		// In a repeating block the list wraps, so the last item is also
		// followed by a break (before the first item of the next lap) as
		// long as the boundary is not reached yet.
		midBreak := func(idx int) bool {
			if repeat && !cursor.Before(itemsCutoff) {
				return false
			}
			if idx == len(items)-1 && !repeat {
				return true
			}
			parts := midSrc.pickBreak(cursor, in.seriesOf(items[idx]), in.seriesOf(items[(idx+1)%len(items)]))
			if len(parts) == 0 {
				return true
			}
			if !fits(parts.total()) {
				return false
			}
			emitBreak(parts, domain.EpgMidRoll)
			return true
		}

		// exitBreakFor resolves the break that separates a budgeted visit from
		// whatever follows it in the block: the midroll picked at the visit's
		// boundary (where it airs, and where the block-scoped break templates
		// are resolved at, as they were before issue #127), or nothing when the
		// block ends there. ends reports that the walk stops after this visit,
		// so there is no break to air.
		exitBreakFor := func(idx int, at time.Time) (parts breakParts, ends bool) {
			if repeat && !at.Before(itemsCutoff) {
				return nil, true
			}
			if idx == len(items)-1 && !repeat {
				// The postroll closes the block and already sits inside the
				// occurrence boundary the caller reserved for it (issue #10).
				return nil, false
			}
			return midSrc.pickBreak(at, in.seriesOf(items[idx]), in.seriesOf(items[(idx+1)%len(items)])), false
		}

		// A manual block set to repeat starts its list over whenever it ends,
		// until the boundary (itemsCutoff: the next occurrence, reserving
		// postroll, or the window's end). Every lap starts from the first
		// item, so a regenerated occurrence is deterministic and needs no
		// persisted position (series cursors persist on their own). A lap
		// that airs nothing (empty list, empty series, no positive duration)
		// ends the block instead of spinning, and maxRepeatEntries bounds a
		// list of very short items. A block that plays once makes one lap.
		listStart := len(entries)
	listLoop:
		for {
			lapStart := cursor
			for idx, bi := range items {
				if repeat && (!cursor.Before(itemsCutoff) || len(entries)-listStart >= maxRepeatEntries) {
					break listLoop
				}
				if bi.IsWalked() {
					// A series item airs its amount per visit. "slot_end" airs
					// until the boundary (the next occurrence, reserving
					// postroll, or the window's end), so nothing after it in the
					// block gets on the air; "count" and "series_end" visits end
					// by themselves and the block moves on to its next item. A
					// visit cut by the boundary ends the block's airing. Midroll
					// breaks go between the visit's episodes (emitSeries) and
					// between the visit and the next item (midBreak), as they do
					// between catalog items.
					run := in.Series[bi.ID]
					if run == nil || run.empty() {
						continue
					}
					visit := seriesVisit{Amount: run.amount, Mid: midSrc, Cuts: in.CutPlanner, BlockID: occ.BlockID, Report: in.Budget, Shed: in.Shed, Series: in.seriesOf(bi)}
					// A duration amount gives the visit a hard end of its own
					// (issue #122): the block's tail fills what the episodes
					// left and the next item starts on that boundary, so the
					// grid holds whatever lengths the episodes have.
					budgetEnd, budgeted := budgetEndFor(run.amount, cursor, time.Time{}, itemsCutoff)
					// The break between this visit and the next item belongs to the
					// visit, not to the gap after it (issue #127): its time is taken
					// out of the budget before the episodes air, so the tail closes
					// up to where it starts and the next item still lands on
					// budgetEnd. Without the reservation the break aired after the
					// boundary and every visit overran by its length.
					contentEnd := budgetEnd
					var exitParts breakParts
					blockEnds := false
					if budgeted {
						exitParts, blockEnds = exitBreakFor(idx, budgetEnd)
						if len(exitParts) > 0 {
							reserved := budgetEnd.Add(-time.Duration(exitParts.total()) * time.Millisecond)
							if reserved.After(cursor) {
								contentEnd = reserved
							} else {
								// A budget too short to hold the break and anything
								// else: the block stops here, as it does when a break
								// does not fit before the boundary.
								exitParts, blockEnds = nil, true
							}
						}
						visit.BudgetEnd = contentEnd
					}
					seriesEntries, end, completed := emitSeries(run, bi.ID, visit, cursor, itemsCutoff, hasNextOccurrence, domain.EpgProgram, in.TenantID, in.ChannelID, generatedAt, &scheduleItemID)
					entries = append(entries, seriesEntries...)
					if budgeted {
						end = closeBudget(&entries, tailRule, in.PoolItems, in.CatalogDuration, in.TenantID, in.ChannelID, generatedAt, &scheduleItemID, state, end, contentEnd, itemsCutoff)
					}
					cursor = end
					if !completed || blockEnds {
						// The visit could not air its episodes whole before the
						// boundary: the leftover is the tail's, which fills it or
						// leaves the hole (issue #162 retired the cut that used to
						// air a piece of the next episode there).
						break listLoop
					}
					if budgeted {
						// The reserved break airs here, so the next item of the block
						// starts exactly on budgetEnd. A visit whose episode ran past
						// its budget (the one overrun emitSeries tolerates) is the
						// documented exception: the grid slips once, warned there.
						emitBreak(exitParts, domain.EpgMidRoll)
						continue
					}
					if len(seriesEntries) > 0 {
						// A visit that ended by its own amount hands the leftover
						// to the block's tail when there is no item left that
						// could air it whole — the single-item block, or the last
						// item of a block that plays once. A midroll aired here
						// would eat the time the filler needs to cover the slot
						// (issue #158). Asking the walk only plans, so the episode
						// is not spent by the question.
						endsHere := len(items) == 1 || (!repeat && idx == len(items)-1)
						if endsHere && !in.nextEpisodeFitsWhole(run, cursor, itemsCutoff) {
							break listLoop
						}
						if !midBreak(idx) {
							break listLoop
						}
					}
					continue
				}
				dur := effectiveDuration(bi, in.CatalogDuration)
				if repeat && dur <= 0 {
					continue
				}
				// auto_fit (issue #162): the block may give up its sign-off when
				// that alone is what fits one more whole programme. The preroll
				// is never dropped — it is what opens the block — so the block
				// ends on the programme instead of after it, and says so with a
				// breaks-shed warning.
				if !fits(dur) && in.autoFit(occ.BlockID) && len(postrollParts) > 0 &&
					!cursor.Add(time.Duration(dur)*time.Millisecond).After(nominalNextStart) {
					postrollParts, itemsCutoff = nil, nominalNextStart
					in.Shed.record(occ.BlockID, cursor, 0, 0, true)
				}
				if !fits(dur) {
					// Not even the programme alone fits before the boundary: the
					// leftover is the tail's, which fills it or leaves the hole
					// (issue #108; #162 retired the cut that aired a piece of the
					// next programme here).
					break listLoop
				}
				// An item cut into segments (cuts.go) takes the breaks' time
				// too, so the whole span has to fit. When the programme alone
				// fits and its in-episode breaks are what overflow, the breaks go
				// — last one first — and the programme airs whole (issue #162).
				seg := segmenter{planner: in.CutPlanner, mid: midSrc, channelID: in.ChannelID, blockID: occ.BlockID, subject: seriesOfItem(in.CatalogSeries, bi)}
				prog := domain.EpgEntry{
					ID:                   uuid.NewString(),
					TenantID:             in.TenantID,
					ChannelID:            in.ChannelID,
					Kind:                 domain.EpgProgram,
					CatalogItemID:        bi.CatalogItemID,
					StartAt:              cursor.UnixMilli(),
					EndAt:                cursor.Add(time.Duration(dur) * time.Millisecond).UnixMilli(),
					SourceScheduleItemID: &scheduleItemID,
					GeneratedAt:          generatedAt,
				}
				progEntries := seg.split(prog)
				if !fits(spanEnd(progEntries).Sub(cursor).Milliseconds()) {
					shed := seg.splitWithin(prog, itemsCutoff)
					if !shed.aired {
						break listLoop
					}
					in.Shed.record(occ.BlockID, cursor, shed.skipped, shed.dropped, false)
					progEntries = shed.entries
				}
				entries = append(entries, progEntries...)
				cursor = spanEnd(progEntries)
				if !midBreak(idx) {
					break listLoop
				}
			}
			if !repeat || !cursor.After(lapStart) {
				break
			}
		}
		if repeat && len(entries)-listStart >= maxRepeatEntries {
			logging.Warnf("materializer: repeat cap hit: block %s on channel %s stopped after %d entries in one occurrence (cap %d; items this short are almost certainly bad catalog data)", occ.BlockID, in.ChannelID, len(entries)-listStart, maxRepeatEntries)
		}

		if hasNextOccurrence {
			emitBreak(postrollParts, domain.EpgPostRoll)
		} else if !repeat || cursor.Before(windowEnd) {
			// No cutoff was reserved for this one, so pick it fresh — same
			// as preroll/midroll above. A repeating block that ran up to the
			// window's end has not ended, so it has no sign-off yet.
			insertFiller(postroll, domain.EpgPostRoll, lastSubject, domain.SeriesRef{})
		}

		postActualEnd := cursor

		if postActualEnd.Before(nominalNextStart) && tailRule != nil && !in.tailSkipped(occ.BlockID) {
			tailEntries, tailEnd := fillGap(tailRule, in.PoolItems, in.CatalogDuration, postActualEnd, nominalNextStart, domain.EpgTail, in.TenantID, in.ChannelID, generatedAt, &scheduleItemID, state, true)
			entries = append(entries, tailEntries...)
			noteTailRun(occ.BlockID, postActualEnd, tailEnd, tailEntries)
			cursor = tailEnd
		} else {
			cursor = postActualEnd
		}
		if hasNextOccurrence {
			noteResidual(occ.BlockID, cursor, nominalNextStart)
			noteOccupancy(in.Occupancy, occ.BlockID, nominalNextStart.Sub(occ.NominalStart), entries[slotStart:])
		}
	}

	if cursor.Before(windowEnd) {
		fillFallbackGap(cursor, windowEnd, false)
	}

	return entries
}
