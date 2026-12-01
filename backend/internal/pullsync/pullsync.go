// Package pullsync keeps catalog_item in sync with pull-mode Jellyfin media
// sources by querying the Jellyfin API directly (GET /Items), asynchronously
// and on a light periodic timer — see docs/ARCHITECTURE.md "Reachability:
// pull vs push". Structurally analogous to internal/materializer (background
// goroutine + debounced Trigger + ticker), but scoped to media_source rows
// instead of schedule_entry, and additionally exposes SyncOne for the
// synchronous manual "sync now" HTTP path (internal/api's pull-sync
// handler).
//
// This package does not import internal/api: it discovers tenants
// generically from the tenant table rather than assuming
// api.DefaultTenantID, and duplicates the small mediaSourceColumns constant
// it needs (same pattern internal/materializer already uses for
// scheduleEntryColumns etc.), so it keeps working unchanged once real
// multi-tenancy exists and never creates an import cycle with internal/api
// (which imports this package to wire the manual endpoint).
package pullsync

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/crypto"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/logging"
	"github.com/rafaelvieiras/playheadtv/backend/internal/materializer"
	"github.com/rafaelvieiras/playheadtv/backend/internal/pluginhost"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// mediaSourceColumns mirrors internal/api/media_sources.go's constant of the
// same name — duplicated rather than imported, see the package doc comment.
const mediaSourceColumns = "id, tenant_id, type, name, base_url, credential_cipher, sync_mode, plugin_id, plugin_min_version, plugin_config_json, last_probe_at, last_probe_ok, last_synced_at, last_sync_started_at, last_sync_error, last_full_sync_at, created_at, updated_at"

// pullInterval is the "light periodic refresh" docs/ARCHITECTURE.md's pull
// section calls for — fixed, not env-configurable (same rationale as
// materializer.tickInterval: an implementation detail, not something a
// self-hoster should need to tune). Longer than materializer's 5 minutes
// because this is network-bound against a real Jellyfin server, not a local
// recompute — the manual "sync now" endpoint covers "I need this right
// away," so the periodic tick only needs to be "eventually."
const pullInterval = 15 * time.Minute

// triggerDebounce coalesces a burst of Trigger() calls (e.g. a user editing
// a source's name right after registering it) into a single sweep.
const triggerDebounce = 2 * time.Second

// Sweep budgets and retries (issue #115). One fixed number used to bound a
// whole sweep AND produce the same "context deadline exceeded" message as a
// single slow request, so an operator could not tell the two apart, and a
// ~15,000 item library sat on the cap: it needed ~300s against a 300s budget
// and failed for good as soon as it grew, or the disks got busy.
//
// The budget now grows with the work: sweepFloor is the smallest, and once the
// first page reports TotalRecordCount the ceiling becomes the page count times
// perPageBudget. PLAYHEADTV_PULLSYNC_TIMEOUT replaces the derivation with a
// fixed value for whoever wants one.
const (
	// sweepFloor is the smallest sweep budget, and the one an incremental
	// sweep (or a plugin source, which has no page count) gets.
	sweepFloor = 5 * time.Minute
	// perPageBudget is what one page is allowed: the request, its retries and
	// the apply work behind it.
	perPageBudget = 15 * time.Second
	// pageAttempts is how many times one page is requested before the sweep
	// gives up. A single page over the old 10s limit aborted all 77.
	pageAttempts = 3
	// fullSweepInterval is how often an incremental sweep gives way to a full
	// one, which is what finds items deleted from the remote library.
	fullSweepInterval = 6 * time.Hour
	// incrementalOverlap is how far back an incremental listing reaches. The
	// remote filter is a timestamp on a server whose clock is not ours, and an
	// item saved while the previous sweep was running must not fall between
	// them; re-upserting an unchanged item is idempotent.
	incrementalOverlap = 5 * time.Minute
	// syncErrorMaxLen truncates the error stored on the row: it is read in a UI
	// cell, and the full text is in the log anyway.
	syncErrorMaxLen = 500
)

// httpTimeout bounds a single HTTP request to one Jellyfin server. It is a
// page-sized limit, not a sweep-sized one: see the sweep budget above.
const httpTimeout = 10 * time.Second

// pageRetryDelay is the first backoff between page attempts; it doubles. A
// variable only so tests can shorten it.
var pageRetryDelay = 2 * time.Second

// ErrNotPullSource is returned by SyncOne when called with a media source that
// this sweeper does not pull: only jellyfin and plugin sources that are in pull
// mode are listable from the backend. It is the single source of truth for this
// guard, so internal/api's manual endpoint doesn't duplicate the condition
// informally (it maps this error to 409).
var ErrNotPullSource = errors.New("pullsync: media source is not a pull-mode jellyfin or plugin source")

// Syncer owns the background pull-sync loop, mirroring
// materializer.Materializer's shape.
type Syncer struct {
	db      storage.DB
	encKey  [32]byte
	client  *http.Client
	trigger chan struct{}
	mat     *materializer.Materializer
	// host lists plugin-backed sources. It is never nil in a real deployment;
	// a nil host (tests that only exercise Jellyfin) makes those sources
	// report ErrNotInstalled instead of panicking.
	host *pluginhost.Host
	// fixedTimeout is a sweep budget fixed by PLAYHEADTV_PULLSYNC_TIMEOUT, or 0
	// to derive one from the size of the catalog (the default).
	fixedTimeout time.Duration
}

// New creates a Syncer. encKey decrypts media_source.credential_cipher —
// the same key cmd/server/main.go resolves via crypto.LoadOrGenerateKey and
// already threads through to api.Register/mcpserver.Register. mat is
// triggered after every SyncOne resolves dynamic filler pools, so a channel
// built on a dynamic pool's fallback picks up newly pulled content without a
// separate manual step — see internal/materializer, no import cycle since it
// only imports domain/storage.
func New(db storage.DB, encKey [32]byte, mat *materializer.Materializer, host *pluginhost.Host) *Syncer {
	return &Syncer{
		db:           db,
		encKey:       encKey,
		client:       &http.Client{Timeout: httpTimeout},
		trigger:      make(chan struct{}, 1),
		mat:          mat,
		host:         host,
		fixedTimeout: sweepTimeoutFromEnv(),
	}
}

// sweepTimeoutFromEnv reads PLAYHEADTV_PULLSYNC_TIMEOUT, the escape hatch for
// an operator who would rather fix the ceiling by hand. Anything unparsable is
// reported and ignored: a typo must not turn every sweep into an instant
// failure, which is what a zero budget would do.
func sweepTimeoutFromEnv() time.Duration {
	raw := strings.TrimSpace(os.Getenv("PLAYHEADTV_PULLSYNC_TIMEOUT"))
	if raw == "" {
		return 0
	}
	d, err := time.ParseDuration(raw)
	if err != nil || d <= 0 {
		logging.Warnf("pullsync: ignoring PLAYHEADTV_PULLSYNC_TIMEOUT=%q: want a positive duration such as 10m; deriving the budget from the catalog size instead", raw)
		return 0
	}
	return d
}

// Trigger asks for a sweep as soon as possible, without blocking the caller
// — identical contract to materializer.Trigger (safe to call before Start;
// buffered cap 1).
func (s *Syncer) Trigger() {
	select {
	case s.trigger <- struct{}{}:
	default:
	}
}

// Start runs Run() once immediately, then again on every debounced Trigger()
// and on a periodic ticker, until ctx is canceled — same loop shape as
// materializer.Start, including "never panics, never log.Fatal's, always
// its own goroutine."
func (s *Syncer) Start(ctx context.Context) {
	go func() {
		s.runLogged(ctx)

		ticker := time.NewTicker(pullInterval)
		defer ticker.Stop()

		for {
			select {
			case <-ctx.Done():
				return
			case <-s.trigger:
				select {
				case <-time.After(triggerDebounce):
				case <-ctx.Done():
					return
				}
				s.drainTrigger()
				s.runLogged(ctx)
			case <-ticker.C:
				s.runLogged(ctx)
			}
		}
	}()
}

// drainTrigger discards any Trigger() signals that arrived during the
// debounce wait, so a burst of writes collapses into the one Run() that
// follows instead of one per signal.
func (s *Syncer) drainTrigger() {
	for {
		select {
		case <-s.trigger:
		default:
			return
		}
	}
}

func (s *Syncer) runLogged(ctx context.Context) {
	// No deadline on the context: the budget is per source and grows once its
	// catalog size is known (see sweepBudget), which a context deadline set
	// here cannot express. Each SyncOne enforces its own, and context
	// cancellation still reaches every request.
	if err := s.Run(ctx); err != nil {
		logging.Errorf("pullsync: run failed: %v", err)
	}
}

// Run sweeps every tenant's pull-mode jellyfin media sources once. Only a
// failure to list tenants is returned as an error; a failure syncing one
// source is logged and does not stop the rest (same tradeoff as
// materializer.Run's per-channel error isolation).
func (s *Syncer) Run(ctx context.Context) error {
	var tenantIDs []string
	if err := s.db.Query(ctx, &tenantIDs, "SELECT id FROM tenant"); err != nil {
		return fmt.Errorf("pullsync: list tenants: %w", err)
	}
	for _, tenantID := range tenantIDs {
		s.runTenant(ctx, tenantID)
	}
	return nil
}

func (s *Syncer) runTenant(ctx context.Context, tenantID string) {
	var sources []domain.MediaSource
	if err := s.db.Query(ctx, &sources,
		"SELECT "+mediaSourceColumns+" FROM media_source WHERE tenant_id = ? AND sync_mode = ? AND type IN (?, ?)",
		tenantID, string(domain.SyncPull), string(domain.SourceJellyfin), string(domain.SourcePlugin),
	); err != nil {
		logging.Errorf("pullsync: tenant %s: list media sources: %v", tenantID, err)
		return
	}
	for _, ms := range sources {
		if _, err := s.SyncOne(ctx, ms); err != nil {
			logging.Errorf("pullsync: media source %s (%s): %v", ms.ID, ms.Name, err)
		}
	}
}

// SyncResult is returned to the manual "sync now" HTTP handler — a compact
// summary, not the full catalog (GET /catalog-items already serves that).
type SyncResult struct {
	MediaSourceID string `json:"media_source_id"`
	// Mode is what this sweep listed: "full" (the whole remote catalog, so
	// deletions were checked) or "incremental" (only what changed since the
	// last sweep, so nothing was deleted).
	Mode          string `json:"mode"`
	ItemsUpserted int    `json:"items_upserted"`
	ItemsDeleted  int    `json:"items_deleted"`
	SyncedAt      int64  `json:"synced_at"`
}

// SyncOne synchronizes exactly one media source, synchronously, and returns a
// result. This is what POST /media-sources/{id}/pull-sync calls (an HTTP caller
// sees real success/failure, not fire-and-forget); Run() also calls it once per
// eligible source, swallowing its error into a log line as shown above.
//
// A sweep lists the whole remote catalog or only what changed since the last
// successful one, whichever the source's state calls for (see scopeFor), and
// it records how it went on the row either way (issue #115): the start time
// before the listing, the failure reason on the way out, and the timestamp that
// clears it on success.
func (s *Syncer) SyncOne(ctx context.Context, ms domain.MediaSource) (SyncResult, error) {
	return s.syncOne(ctx, ms, false)
}

// SyncOneFull is SyncOne with a full listing, for an operator who wants the
// catalog to be right now: an incremental sweep never deletes, so only a full
// one removes items that left the remote library.
func (s *Syncer) SyncOneFull(ctx context.Context, ms domain.MediaSource) (SyncResult, error) {
	return s.syncOne(ctx, ms, true)
}

func (s *Syncer) syncOne(ctx context.Context, ms domain.MediaSource, forceFull bool) (SyncResult, error) {
	if ms.SyncMode != domain.SyncPull {
		return SyncResult{}, ErrNotPullSource
	}
	if ms.Type != domain.SourceJellyfin && ms.Type != domain.SourcePlugin {
		return SyncResult{}, ErrNotPullSource
	}

	// Stamped before the listing, so a sweep that never finishes is
	// distinguishable from one that has not started.
	if err := s.markSyncStart(ctx, ms); err != nil {
		logging.Warnf("pullsync: media source %s: record the sweep start: %v", ms.ID, err)
	}

	result, err := s.syncScoped(ctx, ms, forceFull)
	if err != nil {
		if markErr := s.markSyncError(ctx, ms, err); markErr != nil {
			logging.Warnf("pullsync: media source %s: record the sweep failure: %v", ms.ID, markErr)
		}
		return SyncResult{}, err
	}
	return result, nil
}

// syncScoped lists what the scope asks for and applies it, holding one budget
// for both halves so a sweep cannot spend its time twice.
func (s *Syncer) syncScoped(ctx context.Context, ms domain.MediaSource, forceFull bool) (SyncResult, error) {
	started := time.Now()
	scope, since, err := s.scopeFor(ctx, ms, forceFull)
	if err != nil {
		return SyncResult{}, err
	}
	budget := newSweepBudget(s.fixedTimeout)

	// A plugin lists its own catalog in one call: there is no remote filter to
	// hand it, so its sweeps are always full (and therefore always delete).
	if ms.Type == domain.SourcePlugin {
		scope, since = scopeFull, nil
	}

	var items []catalogsync.Item
	switch ms.Type {
	case domain.SourceJellyfin:
		items, err = s.listJellyfin(ctx, ms, since, budget)
	case domain.SourcePlugin:
		items, err = s.listPlugin(ctx, ms)
	}
	if err != nil {
		return SyncResult{}, err
	}
	logListed(ms, scope, since, len(items), s.catalogSize(ctx, ms), time.Since(started))
	return s.apply(ctx, ms, items, scope, budget)
}

// catalogSize is how many items this source has locally, read before the apply
// so the sweep's log line can say whether an incremental listing came back with
// everything (0 when it cannot be read — the line is diagnostic, not a reason
// to fail a sweep).
func (s *Syncer) catalogSize(ctx context.Context, ms domain.MediaSource) int {
	var rows []struct {
		ItemCount int
	}
	if err := s.db.Query(ctx, &rows,
		"SELECT COUNT(*) AS item_count FROM catalog_item WHERE media_source_id = ?", ms.ID,
	); err != nil || len(rows) == 0 {
		return 0
	}
	return rows[0].ItemCount
}

// logListed says what a sweep asked the remote for and what it got back, in one
// line. Without it the only way to tell a working incremental sweep from a
// remote that ignores MinDateLastSaved was to time the run and count rows in
// the database afterwards — a server answering the whole catalog takes as long
// as before and looks like success (measured on a ~15,000 item library, issue
// #115).
func logListed(ms domain.MediaSource, scope listScope, since *int64, listed, local int, took time.Duration) {
	asked := "the whole catalog"
	if since != nil {
		asked = "everything saved since " + time.UnixMilli(*since).UTC().Format(time.RFC3339)
	}
	line := fmt.Sprintf("pullsync: media source %s (%s): %s sweep asked for %s and listed %d item(s) in %s",
		ms.ID, ms.Name, scope, asked, listed, took.Round(time.Second))
	if since != nil && local > 0 && listed >= local {
		// The filter reduced nothing: the remote answered the whole library, so
		// this sweep cost what a full one costs. Deletions still wait for the
		// six-hour cadence, so nothing is wrong — it is just not faster, and a
		// reader of the log should not conclude the filter works here.
		line += " (the remote ignored the filter: it answered the whole library)"
	}
	logging.Infof("%s", line)
}

// listScope is how much of a remote catalog one sweep lists.
type listScope int

const (
	// scopeFull lists everything, so an item that is no longer remote can be
	// deleted locally.
	scopeFull listScope = iota
	// scopeIncremental lists only what was saved after the last successful
	// sweep, so an unchanged library costs one empty page. Never deletes.
	scopeIncremental
)

func (s listScope) String() string {
	if s == scopeIncremental {
		return "incremental"
	}
	return "full"
}

// scopeFor decides what a sweep of this source should list, and from when when
// it is incremental.
//
// Full when the operator asked for it, when the source has never synced, when
// it has never completed a full sweep, or when the last one is older than
// fullSweepInterval — because an incremental sweep never deletes, that cadence
// is what keeps the local catalog from accumulating rows that are gone
// remotely. Incremental otherwise, reaching back incrementalOverlap so an item
// saved while the previous sweep was running is not missed.
func (s *Syncer) scopeFor(ctx context.Context, ms domain.MediaSource, forceFull bool) (listScope, *int64, error) {
	if forceFull {
		return scopeFull, nil, nil
	}
	// Read the two watermarks from the row instead of trusting the caller's
	// copy: every sweep used to be full because the decision could be made from
	// an ms loaded before the previous sweep wrote them.
	var watermarks []struct {
		LastSyncedAt   *int64
		LastFullSyncAt *int64
	}
	if err := s.db.Query(ctx, &watermarks,
		"SELECT last_synced_at, last_full_sync_at FROM media_source WHERE tenant_id = ? AND id = ?",
		ms.TenantID, ms.ID,
	); err != nil || len(watermarks) == 0 {
		// No watermark, or it could not be read: a full sweep is always
		// correct, so a failed read must never become a silent incremental.
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			logging.Warnf("pullsync: media source %s: read the sweep watermarks: %v; sweeping in full", ms.ID, err)
		}
		return scopeFull, nil, nil
	}
	w := watermarks[0]
	if w.LastSyncedAt == nil || w.LastFullSyncAt == nil {
		return scopeFull, nil, nil
	}
	if time.Now().UnixMilli()-*w.LastFullSyncAt >= fullSweepInterval.Milliseconds() {
		return scopeFull, nil, nil
	}
	since := *w.LastSyncedAt - incrementalOverlap.Milliseconds()
	return scopeIncremental, &since, nil
}

// markSyncStart stamps media_source.last_sync_started_at. Best effort: a sweep
// that cannot record its own start is still worth running, and the caller logs
// the failure rather than turning it into the sync's error.
func (s *Syncer) markSyncStart(ctx context.Context, ms domain.MediaSource) error {
	now := time.Now().UnixMilli()
	return s.db.Exec(ctx,
		"UPDATE media_source SET last_sync_started_at = ?, updated_at = ? WHERE tenant_id = ? AND id = ?",
		now, now, ms.TenantID, ms.ID,
	)
}

// markSyncError stores why the sweep failed, truncated. It is deliberately not
// cleared here and not cleared at the start of the next sweep: an operator
// looking at a source that is failing again should see the previous reason
// while the new attempt runs. catalogsync.TouchLastSynced clears it.
func (s *Syncer) markSyncError(ctx context.Context, ms domain.MediaSource, syncErr error) error {
	msg := syncErr.Error()
	if len(msg) > syncErrorMaxLen {
		msg = msg[:syncErrorMaxLen]
	}
	return s.db.Exec(ctx,
		"UPDATE media_source SET last_sync_error = ?, updated_at = ? WHERE tenant_id = ? AND id = ?",
		msg, time.Now().UnixMilli(), ms.TenantID, ms.ID,
	)
}

// listPlugin asks the installed plugin behind a plugin-backed source for its
// whole catalog. Everything site-specific happens in the plugin
// (docs/PLUGINS.md): this side only knows the protocol.
func (s *Syncer) listPlugin(ctx context.Context, ms domain.MediaSource) ([]catalogsync.Item, error) {
	if s.host == nil {
		return nil, fmt.Errorf("pullsync: plugin sources need a plugin host")
	}
	return s.host.ListSource(ctx, ms)
}

// listJellyfin fetches a Jellyfin source's library — everything, or only what
// changed after since — and maps it to the source-agnostic item shape,
// resolving series-level metadata and cut segments.
func (s *Syncer) listJellyfin(ctx context.Context, ms domain.MediaSource, since *int64, budget *sweepBudget) ([]catalogsync.Item, error) {
	if ms.BaseURL == nil || *ms.BaseURL == "" {
		return nil, fmt.Errorf("pullsync: media source %s has no base_url", ms.ID)
	}
	apiKey, err := s.decryptCredential(ms)
	if err != nil {
		return nil, err
	}

	remote, err := fetchAllItems(ctx, s.client, *ms.BaseURL, apiKey, since, budget)
	if err != nil {
		if errors.Is(err, ErrJellyfinAuth) {
			return nil, fmt.Errorf("pullsync: %w", err)
		}
		return nil, fmt.Errorf("pullsync: fetch jellyfin items: %w", err)
	}

	// Collect each episode's unique SeriesId up front so genre and other
	// series-level metadata for episodes can be resolved with one request per
	// series, not one per episode — see fetchSeriesInfo's doc comment.
	var episodeSeriesIDs []string
	seriesIDSeen := make(map[string]bool)
	for _, ri := range remote {
		if ri.Type == "Episode" && ri.SeriesId != nil && !seriesIDSeen[*ri.SeriesId] {
			seriesIDSeen[*ri.SeriesId] = true
			episodeSeriesIDs = append(episodeSeriesIDs, *ri.SeriesId)
		}
	}
	series := fetchSeriesInfo(ctx, s.client, *ms.BaseURL, apiKey, episodeSeriesIDs)

	now := time.Now().UnixMilli()
	segments := s.resolveSegments(ctx, ms, apiKey, remote, now)
	items := make([]catalogsync.Item, 0, len(remote))
	for _, ri := range remote {
		item, ok := mapJellyfinItem(ri, series)
		if !ok {
			continue // unsupported/malformed item — skip, don't fail the whole sync
		}
		item.Segments = segments[item.ExternalID]
		items = append(items, item)
	}
	return items, nil
}

// apply writes a freshly listed catalog into catalog_item: new and changed
// items are upserted, items no longer present are deleted (only on a full
// sweep), and dynamic collections are resolved so a channel built on a dynamic
// pool or block picks the change up without another manual step.
//
// Everything that touches the catalog runs in ONE transaction. Before this,
// each of the ~15,000 upserts committed on its own — on a single connection, so
// serialized — which was the largest cost of a sweep, and a failure halfway
// left a catalog that was neither the old one nor the new one. Rolling back
// instead keeps the property the operator assumes: a sweep either lands or
// leaves everything as it was.
func (s *Syncer) apply(ctx context.Context, ms domain.MediaSource, items []catalogsync.Item, scope listScope, budget *sweepBudget) (SyncResult, error) {
	now := time.Now().UnixMilli()
	var result SyncResult
	err := s.db.Transact(ctx, func(tx storage.DB) error {
		// The existing ids are only needed to find what left the remote
		// library, which only a full sweep can know.
		var existingExternalIDs []string
		if scope == scopeFull {
			if err := tx.Query(ctx, &existingExternalIDs,
				"SELECT external_id FROM catalog_item WHERE media_source_id = ?", ms.ID,
			); err != nil {
				return fmt.Errorf("pullsync: list existing catalog_item: %w", err)
			}
		}

		seen := make(map[string]struct{}, len(items))
		upserted := 0
		for _, item := range items {
			// Checked in batches, not per item: one expired() call per item is
			// 15,000 clock reads, and a budget overshoot of 200 items is
			// measured in milliseconds.
			if upserted%applyBatch == 0 && budget.expired() {
				budget.items = upserted
				return budget.spent("applying")
			}
			seen[item.ExternalID] = struct{}{}
			if err := catalogsync.Upsert(ctx, tx, ms.TenantID, ms.ID, item, now); err != nil {
				return fmt.Errorf("pullsync: upsert %s: %w", item.ExternalID, err)
			}
			upserted++
		}

		deleted := 0
		for i, extID := range existingExternalIDs {
			if i%applyBatch == 0 && budget.expired() {
				budget.items = upserted
				return budget.spent("applying")
			}
			if _, ok := seen[extID]; !ok {
				if err := catalogsync.Delete(ctx, tx, ms.ID, extID); err != nil {
					return fmt.Errorf("pullsync: delete %s: %w", extID, err)
				}
				deleted++
			}
		}

		// Clears last_sync_error: this sweep is the successful one.
		if err := catalogsync.TouchLastSynced(ctx, tx, ms.TenantID, ms.ID, now); err != nil {
			return err
		}
		if scope == scopeFull {
			if err := tx.Exec(ctx, "UPDATE media_source SET last_full_sync_at = ? WHERE tenant_id = ? AND id = ?",
				now, ms.TenantID, ms.ID); err != nil {
				return fmt.Errorf("pullsync: record the full sweep: %w", err)
			}
		}

		result = SyncResult{
			MediaSourceID: ms.ID,
			Mode:          scope.String(),
			ItemsUpserted: upserted,
			ItemsDeleted:  deleted,
			SyncedAt:      now,
		}
		return nil
	})
	if err != nil {
		return SyncResult{}, err
	}

	// Outside the transaction on purpose: the pool holds a single connection,
	// so touching the outer DB from inside fn would deadlock (see
	// storage.DB.Transact), and a dynamic pool that fails to resolve must not
	// undo a catalog that did land.
	if err := catalogsync.ResolveDynamic(ctx, s.db, ms.TenantID); err != nil {
		return SyncResult{}, fmt.Errorf("pullsync: resolve dynamic pools/blocks: %w", err)
	}
	s.mat.Trigger()
	return result, nil
}

// applyBatch is how many catalog writes between two budget checks.
const applyBatch = 200

// decryptCredential is the first production call site of crypto.Decrypt —
// every other reference to it in the repo is a test proving the
// encrypt/decrypt round trip. This is the one place the Jellyfin API key
// ever exists in plaintext in process memory, and only for the duration of
// building the outgoing request.
func (s *Syncer) decryptCredential(ms domain.MediaSource) (string, error) {
	if len(ms.CredentialCipher) == 0 {
		return "", fmt.Errorf("pullsync: media source %s has no credential configured", ms.ID)
	}
	plain, err := crypto.Decrypt(s.encKey, ms.CredentialCipher)
	if err != nil {
		return "", fmt.Errorf("pullsync: decrypt credential: %w", err)
	}
	return string(plain), nil
}
