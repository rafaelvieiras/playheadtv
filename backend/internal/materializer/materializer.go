// Package materializer expands a channel's assigned schedule (schedule +
// schedule_item) + block/block_item + filler_rule/filler_pool_item into flat
// epg_entry rows, asynchronously and ahead of "now" — see
// docs/ARCHITECTURE.md "EPG materialization". It never runs on an HTTP
// request path: internal/api only triggers it (Trigger) after a write to a
// scheduling table, and cmd/server/main.go rolls it forward on a timer
// (Start).
//
// This package does not import internal/api: it discovers tenants generically
// from the tenant table rather than assuming api.DefaultTenantID, so it keeps
// working unchanged once real multi-tenancy (the Auth roadmap item) exists.
package materializer

import (
	"context"
	"encoding/json"
	"fmt"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/blockitem"
	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/library"
	"github.com/rafaelvieiras/playheadtv/backend/internal/logging"
	"github.com/rafaelvieiras/playheadtv/backend/internal/series"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// scanLookback is how far behind "now" Run scans schedule_item for
// occurrences that might still be on the air (e.g. a long block that started
// yesterday). Fixed rather than configurable — see docs/ROADMAP.md.
const scanLookback = 24 * time.Hour

// DefaultFreezeMargin is how far ahead of "now" a channel driven by a
// continuous schedule item keeps its already-materialized programs untouched:
// a regeneration only recomputes what starts after now + margin, so the guide
// viewers have already seen does not shift under them.
const DefaultFreezeMargin = 3 * time.Hour

// triggerDebounce coalesces a burst of Trigger() calls (e.g. adding several
// block_item rows back to back) into a single regeneration.
const triggerDebounce = 200 * time.Millisecond

// tickInterval is the periodic "rolling timer" that keeps window ahead of
// "now" even with no writes at all.
const tickInterval = 5 * time.Minute

// runTimeout bounds each Run() invoked from Start's loop, so a stuck query
// can't wedge the background worker forever. It covers every tenant and
// channel of the run, so it is generous; channelTimeout is what bounds one
// channel.
//
// It used to be 5 minutes, which one pass over a few dozen channels does not
// fit: the moment the deadline expired, every channel still pending failed
// with "list schedule items: context deadline exceeded" and kept whatever the
// previous run had laid down, so the grid went stale (and its freshly expired
// rows read as holes) until the next pass got further. A full pass is the unit
// of work here, so the budget has to cover one.
const runTimeout = 20 * time.Minute

// channelTimeout is the budget of one channel's regeneration (loading,
// expansion and the transactional rewrite of its rows) inside a run, so one
// pathological channel can neither starve the others nor wedge the worker.
// A channel that exceeds it is logged and keeps its previous materialization.
const channelTimeout = 90 * time.Second

// scheduleItemColumns/fillerRuleColumns alias columns whose DB name doesn't
// spell out to the domain struct's field name, same pattern (and same
// underlying columns) as internal/api/schedules.go and internal/api/filler.go
// — duplicated here (rather than imported) because this package must not
// depend on internal/api.
const scheduleItemColumns = "id, tenant_id, schedule_id, COALESCE(block_id, '') AS block_id, COALESCE(collection_id, '') AS collection_id, COALESCE(playback_order, '') AS playback_order, recurrence_type AS recurrence, days_of_week, start_time_local, start_at, duration_minutes, active, created_at, updated_at"
const fillerRuleColumns = "id, tenant_id, scope_type AS scope, scope_id, kind, filler_pool_id, selection_strategy AS selection, position, max_fit_attempts, created_at"
const blockItemColumns = "id, block_id, position, item_type, COALESCE(catalog_item_id, '') AS catalog_item_id, trim_duration_ms, spec"
const fillerPoolItemColumns = "id, filler_pool_id, catalog_item_id, weight"
const channelColumns = "id, tenant_id, number, name, guide_art_url, logo_image_id, timezone, schedule_id, base_schedule_id, created_at, updated_at"

// Materializer owns the background EPG regeneration loop.
type Materializer struct {
	db      storage.DB
	window  time.Duration
	freeze  time.Duration
	trigger chan struct{}
	// cuts decides where programs are cut into segments (cuts.go); never
	// cuts by default.
	cuts CutPlanner
	// mu serializes Run and ResetChannel: both rewrite epg_entry rows with
	// multi-statement sequences that must not interleave.
	mu sync.Mutex
	// noticesMu guards notices, the warnings the last run found in each
	// channel's stored configuration (an empty block, a series with no
	// airable episode). They cost nothing to keep because the run already
	// loaded them, and they let a caller list the channels that cannot air
	// anything without loading every channel first.
	noticesMu sync.RWMutex
	notices   map[string][]Warning
	// warnings memoizes Warnings per channel until the configuration changes
	// (see warningsCache): the endpoint loads a channel and expands a week of
	// it, which is fine once and wasteful on every authoring edit.
	warnings *warningsCache
}

// New creates a Materializer. window is how far ahead of "now" epg_entry is
// kept populated (cmd/server reads it from PLAYHEADTV_EPG_WINDOW, 48h by
// default); callers pass it explicitly rather than relying on a package
// default.
func New(db storage.DB, window time.Duration) *Materializer {
	return &Materializer{
		db:       db,
		window:   window,
		freeze:   DefaultFreezeMargin,
		trigger:  make(chan struct{}, 1),
		notices:  make(map[string][]Warning),
		warnings: newWarningsCache(),
	}
}

// SetCutPlanner plugs in the planner that decides where programs are cut into
// segments (see CutPlanner); nil restores the default, which never cuts. Call
// before Start.
func (m *Materializer) SetCutPlanner(p CutPlanner) {
	m.cuts = p
}

// SetFreezeMargin overrides DefaultFreezeMargin; call before Start.
// Non-positive values are ignored.
func (m *Materializer) SetFreezeMargin(d time.Duration) {
	if d > 0 {
		m.freeze = d
	}
}

// Window reports how far ahead of now epg_entry is kept populated; clients
// are told about it (GET /epg/meta `window_ms`) so they know how much
// programming a local copy can hold.
func (m *Materializer) Window() time.Duration { return m.window }

// FreezeMargin reports the margin clients are told about (GET /epg/meta).
func (m *Materializer) FreezeMargin() time.Duration { return m.freeze }

// Trigger asks for a regeneration as soon as possible, without blocking the
// caller. Safe to call before Start (e.g. from tests that only exercise Run
// directly) — it just leaves a signal sitting in the buffered channel that
// nothing will ever drain, which is harmless.
func (m *Materializer) Trigger() {
	// A write is what changes a configuration, so it is also what makes a
	// cached answer to Warnings stale: drop them before the regeneration even
	// starts, so the next call reads the configuration the operator just saved
	// instead of the one before it (issue #135).
	m.warnings.dropAll()
	select {
	case m.trigger <- struct{}{}:
	default:
	}
}

// Start runs Run() once immediately, then again on every debounced Trigger()
// and on a periodic ticker, until ctx is canceled. It always runs in its own
// goroutine and never panics or calls log.Fatal — this is a background
// worker, not something that's allowed to take the server down with it.
func (m *Materializer) Start(ctx context.Context) {
	go func() {
		m.runLogged(ctx)

		ticker := time.NewTicker(tickInterval)
		defer ticker.Stop()

		for {
			select {
			case <-ctx.Done():
				return
			case <-m.trigger:
				select {
				case <-time.After(triggerDebounce):
				case <-ctx.Done():
					return
				}
				m.drainTrigger()
				m.runLogged(ctx)
			case <-ticker.C:
				m.runLogged(ctx)
			}
		}
	}()
}

// drainTrigger discards any Trigger() signals that arrived during the
// debounce wait, so a burst of writes collapses into the one Run() that
// follows instead of one per signal.
func (m *Materializer) drainTrigger() {
	for {
		select {
		case <-m.trigger:
		default:
			return
		}
	}
}

func (m *Materializer) runLogged(ctx context.Context) {
	runCtx, cancel := context.WithTimeout(ctx, runTimeout)
	defer cancel()
	if err := m.Run(runCtx); err != nil {
		logging.Errorf("materializer: run failed: %v", err)
	}
}

// Run performs one full, synchronous regeneration of every tenant/channel's
// epg_entry rows for the window ahead of "now" (plus the fixed lookback
// behind it), and bumps epg_revision once per tenant. It is idempotent: for
// the same schedule_item/block/filler_rule/filler_pool_item state and the
// same instant "now", it always produces the same epg_entry rows.
//
// Only a failure to even list tenants is returned as an error; a failure
// processing one tenant or one channel is logged and does not stop the rest
// (see docs/ROADMAP.md's EPG materializer note on this being an accepted v1
// tradeoff, not silent data loss — the previous materialization for that
// channel is left untouched until the next successful Run()).
func (m *Materializer) Run(ctx context.Context) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	now := time.Now().UTC()
	windowEnd := now.Add(m.window)
	scanFrom := now.Add(-scanLookback)

	var tenantIDs []string
	if err := m.db.Query(ctx, &tenantIDs, "SELECT id FROM tenant"); err != nil {
		return fmt.Errorf("materializer: list tenants: %w", err)
	}

	cache := newCatalogDurationCache(m.db)
	state := newSelectionState()

	for _, tenantID := range tenantIDs {
		m.runTenant(ctx, tenantID, now, scanFrom, windowEnd, cache, state)
	}
	return nil
}

// Notices reports the configuration warnings the last run found for one
// channel (see Materializer.notices). Empty when the channel's configuration
// can air programming.
func (m *Materializer) Notices(channelID string) []Warning {
	m.noticesMu.RLock()
	defer m.noticesMu.RUnlock()
	return m.notices[channelID]
}

// setNotices replaces one channel's notices. Called from the run, which is the
// only writer (Run holds m.mu), while readers only ever take noticesMu.
func (m *Materializer) setNotices(channelID string, warnings []Warning) {
	m.noticesMu.Lock()
	defer m.noticesMu.Unlock()
	if len(warnings) == 0 {
		delete(m.notices, channelID)
		return
	}
	m.notices[channelID] = warnings
}

// countPending counts how many channels come at or after fromID in the run's
// order, i.e. how much of the tenant the run did not get to.
func countPending(channels []domain.Channel, fromID string) int {
	for i, ch := range channels {
		if ch.ID == fromID {
			return len(channels) - i
		}
	}
	return 0
}

// orderByCoverage moves the channels with no entry covering now to the front,
// keeping the query order inside each group. A run has a fixed budget
// (runTimeout) and every channel costs a full expansion, so the order decides
// who waits for the next run: a channel with nothing on air is the one whose
// viewers see a hole in the guide, so it must not wait behind channels that
// are already correct (issue #105).
func (m *Materializer) orderByCoverage(ctx context.Context, tenantID string, channels []domain.Channel, nowMs int64) {
	var covered []string
	if err := m.db.Query(ctx, &covered,
		"SELECT DISTINCT channel_id FROM epg_entry WHERE tenant_id = ? AND start_at <= ? AND end_at > ?",
		tenantID, nowMs, nowMs,
	); err != nil {
		// Ordering is an optimization: a failure here must not cost the run.
		logging.Errorf("materializer: tenant %s: read coverage: %v", tenantID, err)
		return
	}
	isCovered := make(map[string]bool, len(covered))
	for _, id := range covered {
		isCovered[id] = true
	}
	sort.SliceStable(channels, func(i, j int) bool {
		return !isCovered[channels[i].ID] && isCovered[channels[j].ID]
	})
}

func (m *Materializer) runTenant(ctx context.Context, tenantID string, now, scanFrom, windowEnd time.Time, cache *catalogDurationCache, state *selectionState) {
	var channels []domain.Channel
	if err := m.db.Query(ctx, &channels,
		"SELECT "+channelColumns+" FROM channel WHERE tenant_id = ?", tenantID,
	); err != nil {
		logging.Errorf("materializer: tenant %s: list channels: %v", tenantID, err)
		return
	}
	m.orderByCoverage(ctx, tenantID, channels, now.UnixMilli())

	// The warnings each channel's pass produced, published once the revision is
	// what the run leaves behind.
	collected := make(map[string][]Warning, len(channels))
	pending := 0
	for _, ch := range channels {
		if err := ctx.Err(); err != nil {
			// The run's own deadline: say how much was left instead of
			// failing every remaining channel one by one, which reads like
			// dozens of unrelated per-channel problems in the log.
			pending = countPending(channels, ch.ID)
			logging.Warnf("materializer: tenant %s: run budget exhausted with %d channel(s) still pending, they keep their previous materialization until the next run", tenantID, pending)
			break
		}
		chCtx, cancel := context.WithTimeout(ctx, channelTimeout)
		warnings, err := m.materializeChannel(chCtx, ch, tenantID, now, scanFrom, windowEnd, cache, state)
		cancel()
		if err == nil {
			collected[ch.ID] = warnings
		}
		if err != nil {
			if ctx.Err() != nil {
				pending = countPending(channels, ch.ID)
				logging.Warnf("materializer: tenant %s: run budget exhausted with %d channel(s) still pending (the last one failed: %v), they keep their previous materialization until the next run", tenantID, pending, err)
				break
			}
			logging.Errorf("materializer: channel %s: %v", ch.ID, err)
		}
	}

	if err := m.bumpRevision(ctx, tenantID, now, windowEnd); err != nil {
		logging.Errorf("materializer: tenant %s: bump epg_revision: %v", tenantID, err)
		return
	}
	m.publishWarnings(ctx, tenantID, collected)
	m.publishCoverage(ctx, tenantID, now)
}

// ResetChannel force-resets one channel's grid: it discards the channel's
// materialized future AND the entry currently on the air, restarts every
// continuous rotation from the beginning (the persisted positions are
// cleared), and regenerates immediately, synchronously. Viewers switch
// program right away. History (entries fully in the past) is kept.
func (m *Materializer) ResetChannel(ctx context.Context, tenantID string, ch domain.Channel) error {
	return m.resetChannels(ctx, tenantID, []domain.Channel{ch})
}

// ResetSchedule resets the grid of every channel currently using the given
// schedule, with the same effect as ResetChannel on each. Schedule edits
// (items created/updated/deleted) call it so the already-materialized grid
// never lingers from the previous rules. A schedule no channel uses is a
// no-op.
func (m *Materializer) ResetSchedule(ctx context.Context, tenantID, scheduleID string) error {
	var channels []domain.Channel
	if err := m.db.Query(ctx, &channels,
		"SELECT "+channelColumns+" FROM channel WHERE tenant_id = ? AND (schedule_id = ? OR base_schedule_id = ?)",
		tenantID, scheduleID, scheduleID,
	); err != nil {
		return fmt.Errorf("list channels of schedule %s: %w", scheduleID, err)
	}
	return m.resetChannels(ctx, tenantID, channels)
}

// ResetAfterScheduleEdit resets the given schedule's channels and, if that
// fails, logs the error and falls back to an asynchronous Trigger so the edit
// that already committed still ends up regenerated (just under the freeze
// margin rules). Handlers use it because the write itself has succeeded.
func (m *Materializer) ResetAfterScheduleEdit(ctx context.Context, tenantID, scheduleID string) {
	if err := m.ResetSchedule(ctx, tenantID, scheduleID); err != nil {
		logging.Errorf("materializer: reset after schedule edit: %v", err)
		m.Trigger()
	}
}

// ResetAfterChannelEdit is ResetAfterScheduleEdit for one channel whose
// schedule assignment just changed (assigned, swapped or cleared).
func (m *Materializer) ResetAfterChannelEdit(ctx context.Context, tenantID string, ch domain.Channel) {
	if err := m.ResetChannel(ctx, tenantID, ch); err != nil {
		logging.Errorf("materializer: reset after channel schedule change: %v", err)
		m.Trigger()
	}
}

func (m *Materializer) resetChannels(ctx context.Context, tenantID string, channels []domain.Channel) error {
	if len(channels) == 0 {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	now := time.Now().UTC()
	nowMs := now.UnixMilli()
	windowEnd := now.Add(m.window)

	collected := make(map[string][]Warning, len(channels))
	for _, ch := range channels {
		if err := m.db.Exec(ctx, "UPDATE epg_entry SET rotation_next = NULL WHERE channel_id = ?", ch.ID); err != nil {
			return fmt.Errorf("clear rotation: %w", err)
		}
		if err := m.db.Exec(ctx, "DELETE FROM epg_entry WHERE channel_id = ? AND end_at > ?", ch.ID, nowMs); err != nil {
			return fmt.Errorf("discard epg_entry: %w", err)
		}
		// A reset restarts every series item of the channel from its first
		// episode: the cursor's origin moves to now, so entries that aired
		// before it no longer count.
		if err := m.db.Exec(ctx, "UPDATE series_cursor SET origin_ms = ? WHERE tenant_id = ? AND channel_id = ?", nowMs, tenantID, ch.ID); err != nil {
			return fmt.Errorf("reset series cursor: %w", err)
		}
		if err := m.db.Exec(ctx, "UPDATE block_cursor SET origin_ms = ? WHERE tenant_id = ? AND channel_id = ?", nowMs, tenantID, ch.ID); err != nil {
			return fmt.Errorf("reset block cursor: %w", err)
		}
		if err := m.db.Exec(ctx, "UPDATE schedule_item_cursor SET origin_ms = ? WHERE tenant_id = ? AND channel_id = ?", nowMs, tenantID, ch.ID); err != nil {
			return fmt.Errorf("reset schedule item cursor: %w", err)
		}
		warnings, err := m.materializeChannel(ctx, ch, tenantID, now, now.Add(-scanLookback), windowEnd, newCatalogDurationCache(m.db), newSelectionState())
		if err != nil {
			return err
		}
		collected[ch.ID] = warnings
	}
	if err := m.bumpRevision(ctx, tenantID, now, windowEnd); err != nil {
		return err
	}
	m.publishWarnings(ctx, tenantID, collected)
	m.publishCoverage(ctx, tenantID, now)
	return nil
}

// loadChannelInput reads everything expandChannel needs for one channel from
// the stored configuration (schedule items, blocks, filler rules/pools,
// catalog durations). It is the single loader shared by the real
// materialization (materializeChannel) and the read-only dry-run
// (PreviewReset); the grid-stability fields (ContinuousStart, KeptUntil) are
// left zero for the caller to fill in.
func (m *Materializer) loadChannelInput(ctx context.Context, ch domain.Channel, tenantID string, cache *catalogDurationCache, now, scanFrom time.Time, preview bool) (channelInput, error) {
	// A channel with no Schedule assigned (ch.ScheduleID == nil) has no
	// schedule_item rows at all — it relies solely on its channel-scoped
	// fallback filler rule, exactly like today's "24/7 genre loop with no
	// Schedule at all" case (docs/ARCHITECTURE.md "Scheduling model").
	var scheduleItems []domain.ScheduleItem
	if ch.ScheduleID != nil {
		if err := m.db.Query(ctx, &scheduleItems,
			"SELECT "+scheduleItemColumns+" FROM schedule_item WHERE tenant_id = ? AND schedule_id = ? AND active = 1",
			tenantID, *ch.ScheduleID,
		); err != nil {
			return channelInput{}, fmt.Errorf("list schedule items: %w", err)
		}
	}

	// The base schedule's blocks load next to the pinned ones: its items are
	// expanded by the same code, in a layer under the pinned one.
	var baseItems []domain.ScheduleItem
	if ch.BaseScheduleID != nil {
		if err := m.db.Query(ctx, &baseItems,
			"SELECT "+scheduleItemColumns+" FROM schedule_item WHERE tenant_id = ? AND schedule_id = ? AND active = 1",
			tenantID, *ch.BaseScheduleID,
		); err != nil {
			return channelInput{}, fmt.Errorf("list base schedule items: %w", err)
		}
	}

	blockIDs := make(map[string]struct{}, len(scheduleItems)+len(baseItems))
	for _, si := range scheduleItems {
		blockIDs[si.RunKey()] = struct{}{}
	}
	for _, si := range baseItems {
		blockIDs[si.RunKey()] = struct{}{}
	}

	blockItems := make(map[string][]domain.BlockItem, len(blockIDs))
	for blockID := range blockIDs {
		var items []domain.BlockItem
		if err := m.db.Query(ctx, &items,
			"SELECT "+blockItemColumns+" FROM block_item WHERE block_id = ? ORDER BY position",
			blockID,
		); err != nil {
			return channelInput{}, fmt.Errorf("list block_item for block %s: %w", blockID, err)
		}
		blockItems[blockID] = items
	}

	dynamicBlockIDs := make(map[string]bool, len(blockIDs))
	// dynamicWalks holds the dynamic blocks set to an interleaved order: their
	// item list is replaced by one walked item that stands for the block, and
	// the walk is keyed by the block (block_cursor), not by a block_item, since
	// a dynamic block's items are recreated on every catalog change.
	dynamicWalks := make(map[string]dynamicWalk)
	// repeatBlockIDs holds the manual blocks set to repeat their list.
	repeatBlockIDs := make(map[string]bool, len(blockIDs))
	// tailPolicies holds each block's policy for a slot leftover no whole
	// programme fits (issue #108): filler or skip, with the retired 'cut'
	// already resolved to filler (issue #162).
	tailPolicies := make(map[string]string, len(blockIDs))
	// autoFit lists the blocks that let the materializer shed breaks to fit one
	// more whole programme in a slot (issue #162).
	autoFit := make(map[string]bool, len(blockIDs))
	// retiredTailPolicies collects the blocks still storing the retired 'cut'
	// policy; the loader's warning list is not built yet (see loadSeriesRuns).
	var retiredTailPolicies []Warning
	// includeSpecials holds the blocks that let season 0 episodes in.
	includeSpecials := make(map[string]bool, len(blockIDs))
	if len(blockIDs) > 0 {
		ids := make([]string, 0, len(blockIDs))
		for id := range blockIDs {
			ids = append(ids, id)
		}
		placeholders := strings.Repeat("?,", len(ids))
		placeholders = strings.TrimSuffix(placeholders, ",")
		args := make([]any, 0, len(ids)+1)
		args = append(args, tenantID)
		for _, id := range ids {
			args = append(args, id)
		}
		var dyn []struct {
			ID             string
			Criteria       string
			PlaybackOrder  string
			InterleaveSpec *string
			PlaybackSeed   int64
		}
		// The effective query is the collection's; the deprecated criteria
		// column is only read for a legacy row still held for review.
		query := fmt.Sprintf("SELECT b.id AS id, COALESCE(c.query, b.criteria) AS criteria, b.playback_order AS playback_order, b.interleave_spec AS interleave_spec, b.playback_seed AS playback_seed "+
			"FROM block b LEFT JOIN collection c ON c.tenant_id = b.tenant_id AND c.id = b.collection_id "+
			"WHERE b.tenant_id = ? AND (b.collection_id IS NOT NULL OR b.criteria IS NOT NULL) AND b.id IN (%s)", placeholders)
		if err := m.db.Query(ctx, &dyn, query, args...); err != nil {
			return channelInput{}, fmt.Errorf("list dynamic block ids: %w", err)
		}
		var repeating []string
		repeatQuery := fmt.Sprintf("SELECT id FROM block WHERE tenant_id = ? AND collection_id IS NULL AND criteria IS NULL AND list_mode = 'repeat' AND id IN (%s)", placeholders)
		if err := m.db.Query(ctx, &repeating, repeatQuery, args...); err != nil {
			return channelInput{}, fmt.Errorf("list repeating block ids: %w", err)
		}
		for _, id := range repeating {
			repeatBlockIDs[id] = true
		}
		// The fields are named for their columns: storage.scan maps a row by
		// the snake case of the field name and ignores struct tags, so a
		// `db:"…"` tag is decoration and `TailPoli` would have scanned nothing
		// — which is how block.tail_policy stayed inert from 0.6.8 to 0.6.9
		// (the policy was stored, returned by the API and never read by the
		// materializer).
		var policies []struct {
			ID         string
			Name       string
			TailPolicy string
			AutoFit    bool
		}
		policyQuery := fmt.Sprintf("SELECT id, name, tail_policy, auto_fit FROM block WHERE tenant_id = ? AND id IN (%s)", placeholders)
		if err := m.db.Query(ctx, &policies, policyQuery, args...); err != nil {
			return channelInput{}, fmt.Errorf("list block tail policies: %w", err)
		}
		for _, p := range policies {
			block := domain.Block{TailPolicy: p.TailPolicy}
			block.FillTailPolicy()
			// A stored 'cut' is read as filler and the operator is told once,
			// naming the block: the fragment it used to author no longer airs
			// (issue #162), and editing the row is what stops the warning.
			if block.TailPolicyRetired() {
				retiredTailPolicies = append(retiredTailPolicies, Warning{
					Kind:    WarningTailPolicyRetired,
					BlockID: p.ID,
					Message: fmt.Sprintf("the tail policy of this block is %q, which is retired: a programme now airs whole or does not air at all, so the leftover goes to the tail filler and then to the channel fallback. Set the policy to %q or %q to stop this warning.", domain.TailPolicyCut, domain.TailPolicyFiller, domain.TailPolicySkip),
				})
			}
			tailPolicies[p.ID] = block.EffectiveTailPolicy()
			if p.AutoFit {
				autoFit[p.ID] = true
			}
		}
		var withSpecials []string
		specialsQuery := fmt.Sprintf("SELECT id FROM block WHERE tenant_id = ? AND include_specials = 1 AND id IN (%s)", placeholders)
		if err := m.db.Query(ctx, &withSpecials, specialsQuery, args...); err != nil {
			return channelInput{}, fmt.Errorf("list blocks including specials: %w", err)
		}
		for _, id := range withSpecials {
			includeSpecials[id] = true
		}
		for _, d := range dyn {
			dynamicBlockIDs[d.ID] = true
			if d.PlaybackOrder == domain.OrderTitle {
				// The title walk plays the block_item rows resolved from its
				// collection; the season 0 episodes among them are left out
				// unless the block includes specials. (Every other order loads
				// its matches itself, below.)
				if !includeSpecials[d.ID] {
					var drop []string
					if err := m.db.Query(ctx, &drop,
						"SELECT bi.id FROM block_item bi JOIN catalog_item ci ON ci.id = bi.catalog_item_id WHERE bi.block_id = ? AND NOT "+series.NotSpecialSQL,
						d.ID,
					); err != nil {
						return channelInput{}, fmt.Errorf("list specials of block %s: %w", d.ID, err)
					}
					blockItems[d.ID] = withoutItems(blockItems[d.ID], drop)
				}
				continue
			}
			if _, err := catalogsync.ParseQuery([]byte(d.Criteria)); err != nil {
				// A legacy criteria still held for review cannot be walked.
				logging.Warnf("materializer: block %s: order %s needs a condition tree, playing by title: %v", d.ID, d.PlaybackOrder, err)
				continue
			}
			cs := domain.CriteriaSpec{
				Query:         json.RawMessage(d.Criteria),
				PlaybackOrder: d.PlaybackOrder,
				Seed:          d.PlaybackSeed,
				Amount:        domain.CriteriaAmount{Mode: domain.CriteriaAmountAll},
			}
			spec := criteriaWalkSpec(cs)
			if d.PlaybackOrder == domain.OrderInterleaved {
				var il domain.Interleave
				if d.InterleaveSpec != nil {
					if err := json.Unmarshal([]byte(*d.InterleaveSpec), &il); err != nil {
						logging.Warnf("materializer: block %s: bad interleave spec, using defaults: %v", d.ID, err)
					}
				}
				il = il.Normalized()
				cs.Interleave = &il
				// An interleaved walk airs until the slot ends; the round-robin
				// never runs out of episodes, it restarts the short series.
				amount := domain.SeriesAmount{Mode: domain.AmountSlotEnd}
				spec = domain.SeriesSpec{PlaybackOrder: domain.OrderInterleaved, Seed: d.PlaybackSeed, Amount: &amount, Interleave: &il}
			}
			dynamicWalks[d.ID] = dynamicWalk{Criteria: cs, Spec: spec}
			blockItems[d.ID] = []domain.BlockItem{{ID: d.ID, BlockID: d.ID, ItemType: domain.BlockItemCriteria}}
		}
	}

	// A schedule item that names a collection needs no block (issue #100): it
	// is walked exactly like a criteria item, with the schedule item's own id
	// as the item id and its own cursor table (schedule_item_cursor), so the
	// entries it produced survive a regeneration. "all matches" is the rest of
	// the playback cycle, which for the only item of the run is the whole
	// collection.
	scheduleCollectionRuns := make(map[string]bool)
	for _, si := range append(append([]domain.ScheduleItem(nil), scheduleItems...), baseItems...) {
		if !si.HasCollection() {
			continue
		}
		key := si.RunKey()
		encoded, err := json.Marshal(domain.CriteriaSpec{
			CollectionID:  si.CollectionID,
			PlaybackOrder: si.PlaybackOrder,
			Amount:        domain.CriteriaAmount{Mode: domain.CriteriaAmountAll},
		})
		if err != nil {
			return channelInput{}, fmt.Errorf("encode schedule item %s criteria: %w", si.ID, err)
		}
		spec := string(encoded)
		blockItems[key] = []domain.BlockItem{{ID: si.ID, BlockID: key, ItemType: domain.BlockItemCriteria, Spec: &spec}}
		// A rule loops and fills every instant up to the next item, like a
		// dynamic block.
		dynamicBlockIDs[key] = true
		scheduleCollectionRuns[si.ID] = true
	}

	// filler_rule scoped to this channel, or to any block this channel
	// actually schedules.
	query := "SELECT " + fillerRuleColumns + " FROM filler_rule WHERE tenant_id = ? AND ((scope_type = 'channel' AND scope_id = ?)"
	args := []any{tenantID, ch.ID}
	for blockID := range blockIDs {
		query += " OR (scope_type = 'block' AND scope_id = ?)"
		args = append(args, blockID)
	}
	query += ")"
	var fillerRules []domain.FillerRule
	if err := m.db.Query(ctx, &fillerRules, query, args...); err != nil {
		return channelInput{}, fmt.Errorf("list filler_rule: %w", err)
	}

	breakTemplates, err := m.loadBreakTemplates(ctx, tenantID, ch.ID, blockIDs)
	if err != nil {
		return channelInput{}, err
	}

	poolIDs := make(map[string]struct{}, len(fillerRules))
	for _, fr := range fillerRules {
		poolIDs[fr.FillerPoolID] = struct{}{}
	}
	for _, bt := range breakTemplates {
		for _, st := range bt.Steps {
			poolIDs[st.FillerPoolID] = struct{}{}
		}
	}
	poolItems := make(map[string][]domain.FillerPoolItem, len(poolIDs))
	for poolID := range poolIDs {
		var items []domain.FillerPoolItem
		// filler_pool_item has no explicit position column (unlike
		// block_item.position) — ORDER BY rowid is what "sequential"
		// selection means: the order rows were inserted in.
		if err := m.db.Query(ctx, &items,
			"SELECT "+fillerPoolItemColumns+" FROM filler_pool_item WHERE filler_pool_id = ? ORDER BY rowid",
			poolID,
		); err != nil {
			return channelInput{}, fmt.Errorf("list filler_pool_item for pool %s: %w", poolID, err)
		}
		poolItems[poolID] = items
	}

	catalogDuration := make(map[string]int64)
	catalogSeries := make(map[string]domain.SeriesRef)
	collect := func(catalogItemID string) error {
		if _, ok := catalogDuration[catalogItemID]; ok {
			return nil
		}
		row, err := cache.get(ctx, catalogItemID)
		if err != nil {
			return err
		}
		catalogDuration[catalogItemID] = row.durationMs
		catalogSeries[catalogItemID] = row.series
		return nil
	}
	for _, items := range blockItems {
		for _, it := range items {
			if it.IsWalked() {
				continue
			}
			if err := collect(it.CatalogItemID); err != nil {
				return channelInput{}, fmt.Errorf("catalog_item %s: %w", it.CatalogItemID, err)
			}
		}
	}
	for _, items := range poolItems {
		for _, it := range items {
			if err := collect(it.CatalogItemID); err != nil {
				return channelInput{}, fmt.Errorf("catalog_item %s: %w", it.CatalogItemID, err)
			}
		}
	}

	runs, warnings, err := m.loadSeriesRuns(ctx, ch, tenantID, blockItems, dynamicWalks, scheduleCollectionRuns, includeSpecials, now, scanFrom, preview)
	if err != nil {
		return channelInput{}, err
	}

	warnings = append(warnings, retiredTailPolicies...)
	warnings = append(warnings, repeatWarnings(append(append([]domain.ScheduleItem(nil), scheduleItems...), baseItems...), blockItems, repeatBlockIDs, catalogDuration, runs, warnings)...)

	in := channelInput{
		RepeatBlockIDs:         repeatBlockIDs,
		Series:                 runs,
		ScheduleCollectionRuns: scheduleCollectionRuns,
		ChannelID:              ch.ID,
		TenantID:               tenantID,
		Timezone:               ch.Timezone,
		ScheduleItems:          scheduleItems,
		HasBase:                ch.BaseScheduleID != nil,
		BaseScheduleItems:      baseItems,
		BlockItems:             blockItems,
		FillerRules:            fillerRules,
		BreakTemplates:         breakTemplates,
		PoolItems:              poolItems,
		CatalogDuration:        catalogDuration,
		CatalogSeries:          catalogSeries,
		CutPlanner:             m.cutsForPass(ctx, tenantID),
		DynamicBlockIDs:        dynamicBlockIDs,
		TailPolicies:           tailPolicies,
		AutoFit:                autoFit,
		Warnings:               warnings,
	}
	in.Warnings = append(in.Warnings, in.fillerRatioWarnings()...)
	return in, nil
}

// cutsForPass returns the planner expandChannel uses for one channel load: a
// planner that keeps per-pass state (RuleSetCuts) gets to take its snapshot
// here, so rule sets are read once per channel load and never per item.
func (m *Materializer) cutsForPass(ctx context.Context, tenantID string) CutPlanner {
	if pp, ok := m.cuts.(passCutPlanner); ok {
		return pp.BeginPass(ctx, tenantID)
	}
	return m.cuts
}

// materializeChannel loads the channel and regenerates its grid, returning the
// list of configuration problems the pass found. The run stores that list so
// reading it afterwards is a map lookup instead of a load (issue #135): the
// pass already has everything the list needs in hand.
func (m *Materializer) materializeChannel(ctx context.Context, ch domain.Channel, tenantID string, now, scanFrom, windowEnd time.Time, cache *catalogDurationCache, state *selectionState) ([]Warning, error) {
	in, err := m.loadChannelInput(ctx, ch, tenantID, cache, now, scanFrom, false)
	if err != nil {
		return nil, err
	}
	// Armed before the expansion: the budget findings, the empty stretches and the
	// stretches the tail filled are what the pass itself did, not a simulation of
	// it (issues #132, #135, #108). It collects nothing unless someone reads it.
	sinks := newWarningSinks()
	sinks.arm(&in)
	if err := m.materializeLoaded(ctx, ch, tenantID, in, now, scanFrom, windowEnd, state); err != nil {
		return nil, err
	}
	return channelWarnings(in, sinks), nil
}

// materializeLoaded is the pass itself, over an input the caller already read.
func (m *Materializer) materializeLoaded(ctx context.Context, ch domain.Channel, tenantID string, in channelInput, now, scanFrom, windowEnd time.Time, state *selectionState) error {
	m.setNotices(ch.ID, in.Warnings)
	scheduleItems := in.ScheduleItems

	// Grid stability, continuous channels only: keep the already-materialized
	// head (everything starting before now + freeze margin) and resume the
	// rotation from the position persisted on the last kept entry. A channel
	// with only timed items keeps regenerating its whole window as before.
	nowMs := now.UnixMilli()
	frozenUntilMs := now.Add(m.freeze).UnixMilli()
	var keptUntil time.Time
	continuousStart := 0
	continuousVisitDone := 0
	var continuousVisitStart time.Time
	continuousStage := stageFresh
	var continuousID, continuousBlockID string
	// The continuous item whose rotation is persisted is the one that airs in
	// the gaps: the base schedule's when the channel has one.
	continuousSource := scheduleItems
	if in.HasBase {
		continuousSource = in.BaseScheduleItems
	}
	for _, si := range continuousSource {
		if si.Recurrence == domain.RecurrenceContinuous {
			continuousID = si.ID
			continuousBlockID = si.RunKey()
			break
		}
	}
	// keptCutMs bounds what is kept: rows starting at or after it are
	// regenerated. Normally that is the freeze margin; a hole inside the kept
	// head moves it back to the hole's start so the hole gets regenerated.
	keptCutMs := frozenUntilMs
	if continuousID != "" {
		type keptRow struct {
			StartAt int64
			EndAt   int64
		}
		var kept []keptRow
		if err := m.db.Query(ctx, &kept,
			"SELECT start_at, end_at FROM epg_entry WHERE channel_id = ? AND end_at > ? AND start_at < ? ORDER BY start_at",
			ch.ID, nowMs, frozenUntilMs,
		); err != nil {
			return fmt.Errorf("read kept epg_entry: %w", err)
		}
		// Walk the kept rows: a gap before the first one (nothing on air) or
		// between two of them is not preserved. A head hole discards the
		// whole kept head; an interior hole discards from the hole onwards.
		// A stretch shorter than unfilledSlotMin does not count as a hole: the
		// tail filler only fits whole items, so every slot boundary can end
		// with a few seconds uncovered (a seam the guide has always had), and
		// rewriting the whole window because of one would move every program
		// after it for no reason (issue #105).
		seamMs := unfilledSlotMin.Milliseconds()
		contiguousEnd := nowMs
		headHole := false
		for i, k := range kept {
			if k.StartAt > contiguousEnd {
				if k.StartAt-contiguousEnd <= seamMs {
					if k.EndAt > contiguousEnd {
						contiguousEnd = k.EndAt
					}
					continue
				}
				if i == 0 {
					headHole = true
				} else {
					keptCutMs = contiguousEnd
				}
				break
			}
			if k.EndAt > contiguousEnd {
				contiguousEnd = k.EndAt
			}
		}
		if headHole {
			keptCutMs = nowMs
		} else if len(kept) > 0 {
			keptUntil = time.UnixMilli(contiguousEnd).UTC()
		}
		// A kept head that ends inside a break template's run of entries (the
		// cut falls between two parts of one break) cannot say which steps are
		// still owed, so the kept head grows to the end of the run: the
		// entries after it that the previous generation already laid down
		// stay as they were. Plain single-item breaks never need this.
		if !keptUntil.IsZero() {
			ext, err := m.extendKeptThroughBreak(ctx, in, ch.ID, continuousID, continuousBlockID, keptUntil)
			if err != nil {
				return err
			}
			if ext.After(keptUntil) {
				keptUntil = ext
				keptCutMs = ext.UnixMilli()
			}
		}
		// A kept head that ends between the segments of a split item would
		// leave a program half aired with its resume point unknown, so it
		// grows to the end of the item's last segment.
		if !keptUntil.IsZero() {
			ext, err := m.extendKeptThroughSplit(ctx, ch.ID, keptUntil)
			if err != nil {
				return err
			}
			if ext.After(keptUntil) {
				keptUntil = ext
				keptCutMs = ext.UnixMilli()
			}
		}
		var rotations []int64
		if err := m.db.Query(ctx, &rotations,
			"SELECT rotation_next FROM epg_entry WHERE channel_id = ? AND source_schedule_item_id = ? AND rotation_next IS NOT NULL AND start_at < ? ORDER BY start_at DESC LIMIT 1",
			ch.ID, continuousID, keptCutMs,
		); err != nil {
			return fmt.Errorf("read rotation position: %w", err)
		}
		if len(rotations) > 0 {
			continuousStart = int(rotations[0])
		}
		// A kept head that ends in the middle of a "count" visit: the visit's
		// entries are the trailing ones that are adjacent, belong to the item
		// the rotation sits on and still carry that item's own index (the one
		// completing a visit carries the next index). Their number is how
		// much of the visit already aired.
		if items := in.BlockItems[continuousBlockID]; len(items) > 0 && !keptUntil.IsZero() {
			idx := continuousStart % len(items)
			if run := in.Series[items[idx].ID]; items[idx].IsWalked() && run != nil && run.amount.Mode == domain.AmountCount {
				var tail []struct {
					Kind              string
					StartAt           int64
					EndAt             int64
					SourceBlockItemID *string
					RotationNext      *int64
					SourceScheduleID  *string
					ItemOffsetMs      int64
				}
				if err := m.db.Query(ctx, &tail,
					"SELECT kind, start_at, end_at, source_block_item_id, rotation_next, source_schedule_item_id AS source_schedule_id, item_offset_ms FROM epg_entry WHERE channel_id = ? AND start_at < ? ORDER BY start_at DESC LIMIT ?",
					ch.ID, keptCutMs, 4*run.amount.Count+4,
				); err != nil {
					return fmt.Errorf("read series visit: %w", err)
				}
				expectedEnd := keptUntil.UnixMilli()
				for _, row := range tail {
					// Midroll breaks between the visit's episodes are
					// transparent: they only keep the chain adjacent.
					if row.Kind == string(domain.EpgMidRoll) {
						if row.EndAt != expectedEnd {
							break
						}
						expectedEnd = row.StartAt
						continue
					}
					// A later segment of an episode is transparent too: only
					// the segment at offset 0 counts the episode.
					if row.ItemOffsetMs > 0 {
						if row.EndAt != expectedEnd {
							break
						}
						expectedEnd = row.StartAt
						continue
					}
					if continuousVisitDone >= run.amount.Count {
						break
					}
					if row.EndAt != expectedEnd || row.SourceBlockItemID == nil || *row.SourceBlockItemID != items[idx].ID ||
						row.SourceScheduleID == nil || *row.SourceScheduleID != continuousID ||
						row.RotationNext == nil || int(*row.RotationNext) != idx {
						break
					}
					continuousVisitDone++
					expectedEnd = row.StartAt
				}
			}
		}
	}

	if continuousID != "" && !keptUntil.IsZero() {
		// Where the visit under way began, for a duration budget (issue #122):
		// the boundary of the previous visit, which is where its closing tail
		// ended. That is the only anchor a kept head leaves behind, and it is
		// enough to keep the grid where the previous generation put it instead
		// of sliding it to the head's end.
		var starts []int64
		if err := m.db.Query(ctx, &starts,
			"SELECT COALESCE(MAX(end_at), 0) FROM epg_entry WHERE channel_id = ? AND kind = ? AND source_schedule_item_id = ? AND end_at <= ?",
			ch.ID, string(domain.EpgTail), continuousID, keptUntil.UnixMilli(),
		); err != nil {
			return fmt.Errorf("read the visit boundary: %w", err)
		}
		if len(starts) > 0 && starts[0] > 0 {
			continuousVisitStart = time.UnixMilli(starts[0])
		}
	}
	if continuousID != "" && !keptUntil.IsZero() {
		// How far the program unit the kept head ends in had got (see
		// breakStage): the kind of the continuous item's entry that ends
		// exactly where the head does.
		var kinds []string
		if err := m.db.Query(ctx, &kinds,
			"SELECT kind FROM epg_entry WHERE channel_id = ? AND end_at = ? AND start_at < ? AND source_schedule_item_id = ? LIMIT 1",
			ch.ID, keptUntil.UnixMilli(), keptCutMs, continuousID,
		); err != nil {
			return fmt.Errorf("read kept head end: %w", err)
		}
		if len(kinds) > 0 {
			continuousStage = stageForKind(domain.EpgEntryKind(kinds[0]))
		}
	}

	in.ContinuousStart = continuousStart
	in.ContinuousVisitDone = continuousVisitDone
	in.ContinuousVisitStart = continuousVisitStart
	in.ContinuousStage = continuousStage
	in.KeptUntil = keptUntil
	generated := expandChannel(in, now, scanFrom, windowEnd, state)

	toInsert := make([]domain.EpgEntry, 0, len(generated))
	for _, e := range generated {
		// Entries entirely in the past only exist because of the lookback
		// window (Passo A); silently drop them rather than writing rows
		// GET /epg would never return anyway.
		if e.EndAt > nowMs {
			toInsert = append(toInsert, e)
		}
	}

	// Deleting only end_at > now preserves history (anything fully in the
	// past) while safely regenerating everything still relevant, including
	// whatever is airing right now.
	deleteSQL, deleteArg := "DELETE FROM epg_entry WHERE channel_id = ? AND end_at > ?", nowMs
	if !keptUntil.IsZero() {
		// Keep the frozen head; only what starts at or after the margin goes.
		deleteSQL, deleteArg = "DELETE FROM epg_entry WHERE channel_id = ? AND start_at >= ?", keptCutMs
	}
	// Delete and re-insert in one transaction: one commit instead of one per
	// row (a capped expansion writes ~20k rows), and a failure or timeout
	// midway leaves the channel's previous materialization untouched instead
	// of half-rewritten.
	err := m.db.Transact(ctx, func(tx storage.DB) error {
		if err := tx.Exec(ctx, deleteSQL, ch.ID, deleteArg); err != nil {
			return fmt.Errorf("delete stale epg_entry: %w", err)
		}
		for _, e := range toInsert {
			if err := tx.Exec(ctx,
				`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at, source_schedule_item_id, generated_at, rotation_next, source_block_item_id, series_cycle, series_round, item_offset_ms, split_group)
				 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
				e.ID, e.TenantID, e.ChannelID, string(e.Kind), e.CatalogItemID, e.StartAt, e.EndAt, e.SourceScheduleItemID, e.GeneratedAt, e.RotationNext, e.SourceBlockItemID, e.SeriesCycle, e.SeriesRound, e.ItemOffsetMs, e.SplitGroup,
			); err != nil {
				return fmt.Errorf("insert epg_entry: %w", err)
			}
		}
		return nil
	})
	if err != nil {
		return err
	}
	// A grid written before split_group was derived from the airing (see
	// splitGroupFor) carries one group per pass instead of one per airing: a
	// reset that landed inside an airing left the segments it rewrote with a
	// new group while the ones already aired kept the old, so the guide drew one
	// program twice. The insert above can only fix what it writes; this repairs
	// the rest of the channel in place, once, without touching starts, ids or
	// cursors.
	m.healSplitGroups(ctx, ch.ID)
	return nil
}

// healSplitGroups rewrites the split_group of every segment of the channel to
// the one its airing derives, and does nothing when they already agree (the
// normal case: one read, no write). It is deliberately not part of the
// transaction above: a failure here leaves a grid that is correct except for
// the older groups it did not get to, and the next pass retries.
func (m *Materializer) healSplitGroups(ctx context.Context, channelID string) {
	type row struct {
		ID            string
		CatalogItemID string
		SplitGroup    *string
		ItemOffsetMs  int64
		StartAt       int64
		EndAt         int64
	}
	var rows []row
	if err := m.db.Query(ctx, &rows,
		"SELECT id, catalog_item_id, split_group, item_offset_ms, start_at, end_at FROM epg_entry WHERE channel_id = ? AND kind = ? ORDER BY start_at",
		channelID, string(domain.EpgProgram),
	); err != nil {
		logging.Warnf("materializer: read segments of channel %s: %v", channelID, err)
		return
	}
	// A break between two segments is minutes long, never hours, and a
	// continuation's offset is where the previous segment stopped playing.
	const maxGapMs, maxOffsetSlackMs = 10 * 60000, 2000
	var key string // the group this run of segments should carry; "" = unknown
	var ids []string
	var prev *row
	flush := func() {
		if key != "" {
			for _, id := range ids {
				if err := m.db.Exec(ctx, "UPDATE epg_entry SET split_group = ? WHERE channel_id = ? AND id = ?", key, channelID, id); err != nil {
					logging.Warnf("materializer: restamp split group of entry %s: %v", id, err)
					break
				}
			}
		}
		key, ids = "", nil
	}
	for i := range rows {
		r := &rows[i]
		continues := prev != nil && key != "" && prev.CatalogItemID == r.CatalogItemID && r.ItemOffsetMs > 0 &&
			r.StartAt >= prev.EndAt && r.StartAt-prev.EndAt <= maxGapMs &&
			abs64(r.ItemOffsetMs-(prev.ItemOffsetMs+prev.EndAt-prev.StartAt)) <= maxOffsetSlackMs
		if !continues {
			flush()
			// A segment at offset 0 names its airing: its start is the airing's
			// own start, which is what the key is built from. A run that begins
			// later (its earlier segments are gone) keeps the group it already
			// carries, so at least the guide merges the rest of that airing.
			if r.ItemOffsetMs == 0 {
				key = splitGroupFor(domain.EpgEntry{ChannelID: channelID, CatalogItemID: r.CatalogItemID, StartAt: r.StartAt})
			} else if r.SplitGroup != nil {
				key = *r.SplitGroup
			}
		}
		if key != "" && r.SplitGroup != nil && *r.SplitGroup != key {
			ids = append(ids, r.ID)
		}
		prev = r
	}
	flush()
}

func abs64(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}

// PreviewReset returns the entries a ResetChannel call made right now would
// leave on the air, in [startMs, endMs] (same overlap rule as GET /epg; a
// non-positive bound is open), without touching epg_entry or epg_revision.
// It runs the exact same loader and expansion as the real reset: stored
// configuration, rotations from the beginning, no freeze margin. Entry ids
// are fresh and not persisted; random/weighted filler selection may differ
// from what an actual reset later picks.
func (m *Materializer) PreviewReset(ctx context.Context, tenantID string, ch domain.Channel, startMs, endMs int64) ([]domain.EpgEntry, error) {
	out, _, err := m.PreviewResetWithWarnings(ctx, tenantID, ch, startMs, endMs)
	return out, err
}

// PreviewResetWithWarnings is PreviewReset plus the configuration warnings
// found while loading (see Warning).
func (m *Materializer) PreviewResetWithWarnings(ctx context.Context, tenantID string, ch domain.Channel, startMs, endMs int64) ([]domain.EpgEntry, []Warning, error) {
	now := time.Now().UTC()
	nowMs := now.UnixMilli()
	in, err := m.loadChannelInput(ctx, ch, tenantID, newCatalogDurationCache(m.db), now, now.Add(-scanLookback), true)
	if err != nil {
		return nil, nil, err
	}
	// The sinks are armed here too: the preview is what an author looks at
	// before saving, so a programme squeezed to fit the grid, a slot left empty
	// and a slot covered by tail filler all have to show up there and not only
	// after a reset (issues #132, #135, #108). The same channelWarnings renders
	// them as the run and the endpoint, so the three cannot disagree.
	sinks := newWarningSinks()
	sinks.arm(&in)
	generated := expandChannel(in, now, now.Add(-scanLookback), now.Add(m.window), newSelectionState())
	out := make([]domain.EpgEntry, 0, len(generated))
	for _, e := range generated {
		if e.EndAt <= nowMs {
			continue
		}
		if startMs > 0 && e.EndAt < startMs {
			continue
		}
		if endMs > 0 && e.StartAt > endMs {
			continue
		}
		out = append(out, e)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].StartAt < out[j].StartAt })
	return out, channelWarnings(in, sinks), nil
}

// bumpRevision upserts the tenant's epg_revision row, same ON CONFLICT
// pattern as the catalog-sync upsert in internal/api/media_sources.go.
func (m *Materializer) bumpRevision(ctx context.Context, tenantID string, now, windowEnd time.Time) error {
	return m.db.Exec(ctx,
		`INSERT INTO epg_revision (tenant_id, revision, valid_until, updated_at) VALUES (?, 1, ?, ?)
		 ON CONFLICT(tenant_id) DO UPDATE SET revision = revision + 1, valid_until = excluded.valid_until, updated_at = excluded.updated_at`,
		tenantID, windowEnd.UnixMilli(), now.UnixMilli(),
	)
}

// catalogDurationCache memoizes catalog_item.duration_ms lookups for the
// lifetime of one Run() call — shared across every tenant/channel it
// processes, per docs comment in the task brief ("simple map[string]int64,
// no need for more optimization than that").

type catalogRow struct {
	durationMs int64
	// series is the series identity of the item, read in the same query because
	// the subject filter of break templates needs it for every boundary (issue
	// #163) and a second round trip per item would cost more than the columns.
	series domain.SeriesRef
}

type catalogDurationCache struct {
	db    storage.DB
	cache map[string]catalogRow
}

func newCatalogDurationCache(db storage.DB) *catalogDurationCache {
	return &catalogDurationCache{db: db, cache: make(map[string]catalogRow)}
}

// get reads the row of one catalogue item, memoizing it.
func (c *catalogDurationCache) get(ctx context.Context, catalogItemID string) (catalogRow, error) {
	if row, ok := c.cache[catalogItemID]; ok {
		return row, nil
	}
	type catalogFields struct {
		DurationMs       int64
		Title            string
		SeriesExternalID *string
		SeriesTitle      *string
	}
	var rows []catalogFields
	if err := c.db.Query(ctx, &rows,
		"SELECT duration_ms, title, series_external_id, series_title FROM catalog_item WHERE id = ?",
		catalogItemID,
	); err != nil {
		return catalogRow{}, err
	}
	if len(rows) == 0 {
		return catalogRow{}, fmt.Errorf("catalog_item %s not found", catalogItemID)
	}
	row := catalogRow{durationMs: rows[0].DurationMs}
	if rows[0].SeriesExternalID != nil {
		row.series.ExternalID = *rows[0].SeriesExternalID
	}
	if rows[0].SeriesTitle != nil {
		row.series.Title = *rows[0].SeriesTitle
	}
	if row.series.IsZero() {
		// A film or a special belongs to no series: its own title is the only
		// identity it has, so a break template may name that instead. Nothing
		// is invented for a series item whose title the source left empty.
		row.series.Title = rows[0].Title
	}
	c.cache[catalogItemID] = row
	return row, nil
}

func (c *catalogDurationCache) Get(ctx context.Context, catalogItemID string) (int64, error) {
	row, err := c.get(ctx, catalogItemID)
	if err != nil {
		return 0, err
	}
	return row.durationMs, nil
}

// Warning kinds a channel's configuration can raise.
const (
	// WarningCriteriaError: a criteria item or dynamic block whose query could
	// not be evaluated (invalid stored query or a failing lookup).
	WarningCriteriaError = "criteria-error"
	// WarningSeriesError: a series item whose stored spec cannot be read.
	WarningSeriesError = "series-error"
	// WarningRepeatEmpty: a block set to repeat whose list airs nothing (no
	// item, only empty series or items without a positive duration), so the
	// repetition has nothing to loop and the block's time stays empty.
	WarningRepeatEmpty = "repeat-empty"
	// WarningFillerRatio: the fillers configured between two programs of an
	// endless block (continuous item, dynamic block) can exceed half of its
	// shortest program. Informational; nothing is limited.
	WarningFillerRatio = "filler-ratio"
	// WarningUnfilledSlot: a block's slot can end with a stretch of a minute or
	// more that no item, tail filler or channel fallback rule covers, so the
	// guide has a gap before the next timed item. Informational.
	WarningUnfilledSlot = "unfilled-slot"
	// WarningBudgetFit: a block item's duration budget cannot hold the
	// programme it was given, so the visit gave up breaks, ended short of the
	// authored programme, or (for a unit) slipped past the boundary. It names
	// what the budget took, because nothing else in the guide shows it: the
	// grid holds and the programme simply airs shorter than authored
	// (issue #132).
	WarningBudgetFit = "budget-fit"
	// WarningBreaksShed: the last programme of a block's slot did not fit with
	// its breaks, so the breaks were given up instead of the programme: it
	// airs whole, with fewer midrolls (or without its postroll) than authored.
	// Nothing in the guide distinguishes a visit with one break from one with
	// three, which is why it is reported (issue #147). Informational.
	WarningBreaksShed = "breaks-shed"
	// WarningTailPolicyRetired flags a block still storing tail_policy 'cut':
	// the policy is gone, the block behaves as filler, and editing the row is
	// what stops the warning (issue #162).
	WarningTailPolicyRetired = "tail-policy-retired"
	// WarningFillerShare flags a block whose airtime is mostly filler: its
	// episodes do not fit its slot with its breaks, and nothing else said so
	// (issue #162).
	WarningFillerShare = "filler-share"
	// WarningTailFiller: no whole programme fits the end of a block's slot, so
	// its tail filler covers tailRunMin or more there — a run of filler where a
	// programme was supposed to be, which the guide does not distinguish from
	// programming (issue #108). Informational.
	WarningTailFiller = "tail-filler"
)

// Warning is a problem found in a channel's stored configuration that makes
// part of its programming silently absent. BlockItemID is empty for a dynamic
// block (the block itself is the walked item).
type Warning struct {
	Kind        string `json:"kind"`
	BlockID     string `json:"block_id"`
	BlockItemID string `json:"block_item_id,omitempty"`
	Message     string `json:"message"`
}

// repeatWarnings reports the scheduled manual blocks set to repeat whose list
// cannot air anything. Expansion guards against such a list (a lap that airs
// nothing ends the block), this makes the empty time visible. A block that
// already carries a warning (an item that failed to load) is not reported
// again: that warning is the cause.
func repeatWarnings(items []domain.ScheduleItem, blockItems map[string][]domain.BlockItem, repeat map[string]bool, durations map[string]int64, runs map[string]*seriesRun, existing []Warning) []Warning {
	var out []Warning
	seen := make(map[string]bool)
	for _, w := range existing {
		seen[w.BlockID] = true
	}
	for _, si := range items {
		if si.HasCollection() || !repeat[si.BlockID] || seen[si.BlockID] {
			continue
		}
		seen[si.BlockID] = true
		airs := false
		for _, bi := range blockItems[si.BlockID] {
			if bi.IsWalked() {
				if run := runs[bi.ID]; run != nil && !run.empty() {
					airs = true
				}
			} else if effectiveDuration(bi, durations) > 0 {
				airs = true
			}
		}
		if !airs {
			logging.Warnf("materializer: WARNING block %s is set to repeat but none of its items can air (empty list, empty series or no positive duration)", si.BlockID)
			out = append(out, Warning{
				Kind: WarningRepeatEmpty, BlockID: si.BlockID,
				Message: "the block repeats its list, but none of its items can air (empty list, empty series or no positive duration). Its time stays empty until it has content.",
			})
		}
	}
	return out
}

// channelWarnings is the complete list for a channel whose input is already
// loaded: what the loader found plus what the expansion that ran collected in
// its sinks (see warningSinks). One definition, so the list a run publishes and
// the list computed on demand say the same things about the same configuration.
func channelWarnings(in channelInput, sinks *warningSinks) []Warning {
	warnings := append(slices.Clone(in.Warnings), residualWarnings(sinks.residuals)...)
	warnings = append(warnings, tailRunWarnings(sinks.tailRuns)...)
	warnings = append(warnings, sinks.sheds.warnings()...)
	warnings = append(warnings, sinks.findings.warnings(in.blockOfBlockItem())...)
	warnings = append(warnings, in.fillerShareWarnings(sinks.occupancy)...)
	if warnings == nil {
		warnings = []Warning{}
	}
	return warnings
}

// publishWarnings stores the lists a pass just produced, keyed on the revision
// the run left behind, so the next read is a map hit. A channel the pass did
// not reach keeps whatever it had; the revision it was stored under no longer
// matches, so the read computes that one on demand.
func (m *Materializer) publishWarnings(ctx context.Context, tenantID string, collected map[string][]Warning) {
	if len(collected) == 0 {
		return
	}
	rev, hasRev := m.warningsRevision(ctx, tenantID)
	if !hasRev {
		return
	}
	for channelID, warnings := range collected {
		m.warnings.put(tenantID, channelID, rev, warnings)
	}
}

// publishCoverage recomputes the catalogue coverage digest the listings read
// (issue #142). It runs after the guide is written, because that is the only
// thing that changes it, and a page that aggregated epg_entry per request paid
// one to two seconds of disk on every request instead.
//
// A failure is logged, not returned: the run already delivered the guide, and an
// empty or stale digest only makes the listings report less than what airs.
func (m *Materializer) publishCoverage(ctx context.Context, tenantID string, now time.Time) {
	started := time.Now()
	if err := coverage.Refresh(ctx, m.db, tenantID, now.UnixMilli()); err != nil {
		logging.Errorf("materializer: tenant %s: refresh catalogue coverage: %v", tenantID, err)
		return
	}
	if elapsed := time.Since(started); elapsed > time.Second {
		logging.Infof("materializer: tenant %s: catalogue coverage refreshed in %s", tenantID, elapsed.Round(time.Millisecond))
	}
	m.publishLibrary(ctx, tenantID, now)
}

// publishLibrary publishes the library screen's cards: one per series, per movie
// and per other item, built from the catalogue and the coverage digests that
// were just refreshed (issue #153).
//
// It runs here, and not per request, for the reason the coverage digest does:
// grouping 13,800 episodes into their series costs about half a second of disk,
// and the library is the screen the operator opens first. Like the digest, a
// failure is logged and not returned — a stale card list only reports a slightly
// old library, it does not break the guide.
func (m *Materializer) publishLibrary(ctx context.Context, tenantID string, now time.Time) {
	started := time.Now()
	if err := library.Refresh(ctx, m.db, tenantID, now.UnixMilli()); err != nil {
		logging.Errorf("materializer: tenant %s: publish library cards: %v", tenantID, err)
		return
	}
	if elapsed := time.Since(started); elapsed > time.Second {
		logging.Infof("materializer: tenant %s: library cards published in %s", tenantID, elapsed.Round(time.Millisecond))
	}
}

// Warnings evaluates the channel's stored configuration read-only and returns
// what would leave holes in its grid (see Warning). It runs the same loader
// as the real materialization, so it reports exactly what a run would skip.
func (m *Materializer) Warnings(ctx context.Context, tenantID string, ch domain.Channel) ([]Warning, error) {
	// Cached until the configuration changes: same tenant revision and no write
	// since. A missing revision row means nothing was ever materialized, so the
	// cache is bypassed rather than keyed on a zero that would never age.
	rev, hasRev := m.warningsRevision(ctx, tenantID)
	if hasRev {
		if cached, ok := m.warnings.get(tenantID, ch.ID, rev); ok {
			return cached, nil
		}
	}

	now := time.Now().UTC()
	in, err := m.loadChannelInput(ctx, ch, tenantID, newCatalogDurationCache(m.db), now, now.Add(-scanLookback), true)
	if err != nil {
		return nil, err
	}
	// The scan is the only expansion behind this answer, so it is also what the
	// list describes — and it consumes the loaded series runs, which nothing
	// reads afterwards. Its sinks are armed for it, which is what lets a visit
	// squeezed to fit the grid (issue #132) and a slot covered by filler (issue
	// #108) reach the operator instead of only the log.
	sinks := newWarningSinks()
	in.residualScan(now, residualScanWindow, sinks)
	warnings := channelWarnings(in, sinks)
	if hasRev {
		m.warnings.put(tenantID, ch.ID, rev, warnings)
	}
	return warnings, nil
}

// withoutItems returns items minus the ones whose id is in drop.
func withoutItems(items []domain.BlockItem, drop []string) []domain.BlockItem {
	if len(drop) == 0 {
		return items
	}
	gone := make(map[string]bool, len(drop))
	for _, id := range drop {
		gone[id] = true
	}
	out := make([]domain.BlockItem, 0, len(items))
	for _, it := range items {
		if !gone[it.ID] {
			out = append(out, it)
		}
	}
	return out
}

// dynamicWalk is the interleaved walk of a dynamic block: the query it
// matches and the spec the walk is built from.
type dynamicWalk struct {
	Criteria domain.CriteriaSpec
	Spec     domain.SeriesSpec
}

// loadSeriesRuns builds the walk of every series item in the channel's
// blocks. The cursor of each is rebuilt from the epg_entry rows the item
// already produced on this channel (see seriesRun); its origin comes from
// series_cursor, created the first time the item is met (a preview never
// writes, it just treats "now" as the origin and ignores stored rows, like
// the reset it simulates). dynamic holds the walked stand-in item of each
// interleaved dynamic block (keyed by block id, which is also the id its
// entries record), whose origin comes from block_cursor instead.
func (m *Materializer) loadSeriesRuns(ctx context.Context, ch domain.Channel, tenantID string, blockItems map[string][]domain.BlockItem, dynamic map[string]dynamicWalk, scheduleCollection map[string]bool, includeSpecials map[string]bool, now, scanFrom time.Time, preview bool) (map[string]*seriesRun, []Warning, error) {
	runs := make(map[string]*seriesRun)
	var warnings []Warning
	// skip records an item that cannot be walked: it is logged as an error and
	// reported as a warning (see Warning), and the item airs nothing, which
	// leaves a hole the fallback filler (if any) covers.
	skip := func(kind, blockID, itemID, what string, err error) {
		logging.Errorf("materializer: ERROR channel %s: block %s item %s: %s: %v (the item is skipped, its time is left to the fallback filler or a gap)", ch.ID, blockID, itemID, what, err)
		warnings = append(warnings, Warning{
			Kind: kind, BlockID: blockID, BlockItemID: itemID,
			Message: fmt.Sprintf("%s: %v. The item airs nothing until this is fixed.", what, err),
		})
	}
	for blockID, items := range blockItems {
		for _, it := range items {
			if !it.IsWalked() {
				continue
			}
			if _, done := runs[it.ID]; done {
				continue
			}
			var spec domain.SeriesSpec
			var episodes []series.Episode
			dw, isDynamic := dynamic[it.ID]
			if isDynamic {
				var err error
				spec = dw.Spec
				if episodes, err = blockitem.Episodes(ctx, m.db, tenantID, dw.Criteria, includeSpecials[blockID]); err != nil {
					skip(WarningCriteriaError, it.ID, "", "the dynamic block's query failed to evaluate", err)
					continue
				}
			} else if it.IsCriteria() {
				// A criteria item is walked exactly like a series: its matches
				// play the part of the episodes, in the item's playback order.
				cs, err := blockitem.ParseCriteriaSpec(it.Spec)
				if err != nil {
					skip(WarningCriteriaError, blockID, it.ID, "the criteria item's spec is invalid", err)
					continue
				}
				spec = criteriaWalkSpec(cs)
				if episodes, err = blockitem.Episodes(ctx, m.db, tenantID, cs, includeSpecials[blockID]); err != nil {
					skip(WarningCriteriaError, blockID, it.ID, "the criteria item's query failed to evaluate", err)
					continue
				}
			} else {
				var err error
				if spec, err = series.ParseSpec(it.Spec); err != nil {
					skip(WarningSeriesError, blockID, it.ID, "the series item's spec is invalid", err)
					continue
				}
				if episodes, err = series.Episodes(ctx, m.db, tenantID, spec, includeSpecials[blockID]); err != nil {
					return nil, nil, fmt.Errorf("list episodes of block_item %s: %w", it.ID, err)
				}
			}

			cursorTable, cursorCol := "series_cursor", "block_item_id"
			switch {
			case scheduleCollection[it.ID]:
				cursorTable, cursorCol = "schedule_item_cursor", "schedule_item_id"
			case isDynamic:
				cursorTable, cursorCol = "block_cursor", "block_id"
			}
			originMs := now.UnixMilli()
			var history, ahead []seriesRow
			if !preview {
				var origins []int64
				if err := m.db.Query(ctx, &origins,
					"SELECT origin_ms FROM "+cursorTable+" WHERE tenant_id = ? AND channel_id = ? AND "+cursorCol+" = ?",
					tenantID, ch.ID, it.ID,
				); err != nil {
					return nil, nil, fmt.Errorf("read series cursor: %w", err)
				}
				if len(origins) > 0 {
					originMs = origins[0]
				} else if err := m.db.Exec(ctx,
					"INSERT OR IGNORE INTO "+cursorTable+" (tenant_id, channel_id, "+cursorCol+", origin_ms) VALUES (?, ?, ?, ?)",
					tenantID, ch.ID, it.ID, originMs,
				); err != nil {
					return nil, nil, fmt.Errorf("create series cursor: %w", err)
				}
				var rows []struct {
					StartAt       int64
					CatalogItemID string
					SeriesCycle   *int
					SeriesRound   *int
				}
				if err := m.db.Query(ctx, &rows,
					"SELECT start_at, catalog_item_id, series_cycle, series_round FROM epg_entry WHERE tenant_id = ? AND channel_id = ? AND source_block_item_id = ? AND start_at >= ? AND item_offset_ms = 0 ORDER BY start_at",
					tenantID, ch.ID, it.ID, originMs,
				); err != nil {
					return nil, nil, fmt.Errorf("read series entries: %w", err)
				}
				for _, r := range rows {
					cycle, round := 0, 0
					if r.SeriesCycle != nil {
						cycle = *r.SeriesCycle
					}
					if r.SeriesRound != nil {
						round = *r.SeriesRound
					}
					row := seriesRow{StartAt: r.StartAt, CatalogItemID: r.CatalogItemID, Cycle: cycle, Round: round}
					if r.StartAt < scanFrom.UnixMilli() {
						history = append(history, row)
					} else {
						ahead = append(ahead, row)
					}
				}
			}
			runs[it.ID] = newSeriesRun(spec, ch.ID, episodes, originMs, history, ahead, now.UnixMilli())
		}
	}
	return runs, warnings, nil
}

// extendKeptThroughBreak returns where the kept head should end when it stops
// inside a break template's break: the end of the last break entry (preroll,
// midroll or postroll) of the continuous item in the run that starts at the
// head's end and is not interrupted by a program or a gap. It returns keptUntil
// unchanged when the head's last entry is not a break entry governed by a
// template, or when nothing follows it. The run is bounded: a break is at most
// MaxBreakSteps steps of maxFillStepParts parts per boundary kind.
func (m *Materializer) extendKeptThroughBreak(ctx context.Context, in channelInput, channelID, continuousID, blockID string, keptUntil time.Time) (time.Time, error) {
	var kinds []string
	if err := m.db.Query(ctx, &kinds,
		"SELECT kind FROM epg_entry WHERE channel_id = ? AND end_at = ? AND source_schedule_item_id = ? ORDER BY start_at DESC LIMIT 1",
		channelID, keptUntil.UnixMilli(), continuousID,
	); err != nil {
		return keptUntil, fmt.Errorf("read kept head end: %w", err)
	}
	if len(kinds) == 0 {
		return keptUntil, nil
	}
	var fk domain.FillerKind
	switch domain.EpgEntryKind(kinds[0]) {
	case domain.EpgPreRoll:
		fk = domain.FillerPreRoll
	case domain.EpgMidRoll:
		fk = domain.FillerMidRoll
	case domain.EpgPostRoll:
		fk = domain.FillerPostRoll
	default:
		return keptUntil, nil
	}
	if !hasBreakTemplate(in.BreakTemplates, fk, blockID, in.ChannelID) {
		return keptUntil, nil
	}
	var rows []struct {
		Kind    string
		StartAt int64
		EndAt   int64
	}
	limit := 3*domain.MaxBreakSteps*maxFillStepParts + 1
	if err := m.db.Query(ctx, &rows,
		"SELECT kind, start_at, end_at FROM epg_entry WHERE channel_id = ? AND source_schedule_item_id = ? AND start_at >= ? ORDER BY start_at LIMIT ?",
		channelID, continuousID, keptUntil.UnixMilli(), limit,
	); err != nil {
		return keptUntil, fmt.Errorf("read break run after kept head: %w", err)
	}
	end := keptUntil.UnixMilli()
	for _, r := range rows {
		k := domain.EpgEntryKind(r.Kind)
		if r.StartAt != end || (k != domain.EpgPreRoll && k != domain.EpgMidRoll && k != domain.EpgPostRoll) {
			break
		}
		end = r.EndAt
	}
	return time.UnixMilli(end).UTC(), nil
}

// extendKeptThroughSplit returns where the kept head should end when it stops
// inside a split item: the end of the last segment of the item whose segments
// straddle the head's end. It returns keptUntil unchanged otherwise.
func (m *Materializer) extendKeptThroughSplit(ctx context.Context, channelID string, keptUntil time.Time) (time.Time, error) {
	var groups []string
	if err := m.db.Query(ctx, &groups,
		"SELECT split_group FROM epg_entry WHERE channel_id = ? AND split_group IS NOT NULL AND start_at < ? ORDER BY start_at DESC LIMIT 1",
		channelID, keptUntil.UnixMilli(),
	); err != nil {
		return keptUntil, fmt.Errorf("read split group at kept head end: %w", err)
	}
	if len(groups) == 0 {
		return keptUntil, nil
	}
	var ends []int64
	if err := m.db.Query(ctx, &ends,
		"SELECT MAX(end_at) FROM epg_entry WHERE channel_id = ? AND split_group = ?",
		channelID, groups[0],
	); err != nil {
		return keptUntil, fmt.Errorf("read split group end: %w", err)
	}
	if len(ends) > 0 && ends[0] > keptUntil.UnixMilli() {
		return time.UnixMilli(ends[0]).UTC(), nil
	}
	return keptUntil, nil
}
