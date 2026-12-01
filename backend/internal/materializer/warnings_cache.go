package materializer

import (
	"context"
	"slices"
	"sync"
)

// warningsCache holds one answer per channel, so the read the admin UI makes
// after every authoring edit does not re-simulate the channel (issue #135: a save
// invalidates the guide, the guide asks for the warnings again, and the answer
// only changes when the configuration does).
//
// Normally nothing misses: a materialization pass fills the entries as it goes
// (publishWarnings), because it already loads the channel and already knows what
// its expansion had to cut, skip or leave open. A read is then a map hit. The
// entries are invalidated two ways, on purpose:
//   - Trigger drops every entry, since a write is what changes a configuration
//     and every authoring handler retriggers the materializer. This is the
//     precise one: the next read recomputes, so a save that breaks a budget shows
//     up immediately instead of after the cache expires.
//   - Each entry carries the tenant's epg_revision.revision it was published
//     under, and a hit requires it to be unchanged. The materializer bumps that
//     revision on every run (5-minute tick included), so a channel the pass did
//     not reach — it failed, or the run budget cut it off — is recomputed on the
//     next read instead of served from a stale entry; a change that somehow
//     misses Trigger is picked up within one tick for the same reason.
//
// The cost of a miss is one channel load plus one residual expansion, which the
// store keeps as small as it can (see the query-plan note in
// series.AllEpisodes), so a miss is cheap; the cache is a way not to pay it
// repeatedly, not a way to hide it.
type warningsCache struct {
	mu      sync.Mutex
	entries map[string]cachedWarnings
}

type cachedWarnings struct {
	revision int64
	warnings []Warning
}

func newWarningsCache() *warningsCache {
	return &warningsCache{entries: make(map[string]cachedWarnings)}
}

func warningsKey(tenantID, channelID string) string {
	return tenantID + "\x00" + channelID
}

// get returns the cached answer when it was computed under revision rev.
func (c *warningsCache) get(tenantID, channelID string, rev int64) ([]Warning, bool) {
	if c == nil {
		return nil, false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	e, ok := c.entries[warningsKey(tenantID, channelID)]
	if !ok || e.revision != rev {
		return nil, false
	}
	// Cloned: callers own what they get back and must not be able to rewrite
	// the copy of the next caller through the shared backing array.
	return slices.Clone(e.warnings), true
}

func (c *warningsCache) put(tenantID, channelID string, rev int64, warnings []Warning) {
	if c == nil {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.entries[warningsKey(tenantID, channelID)] = cachedWarnings{revision: rev, warnings: slices.Clone(warnings)}
}

// dropAll forgets every channel: a write landed somewhere it may affect any of
// them, and the trigger has no channel to be precise about.
func (c *warningsCache) dropAll() {
	if c == nil {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	clear(c.entries)
}

// warningsRevision is the tenant's EPG revision, the value a cached Warnings
// answer is keyed on. The bool is false when there is no row yet (nothing was
// ever materialized), in which case the cache is bypassed — a bare 0 would make
// the first answer look current forever.
func (m *Materializer) warningsRevision(ctx context.Context, tenantID string) (int64, bool) {
	var rev []int64
	if err := m.db.Query(ctx, &rev, "SELECT revision FROM epg_revision WHERE tenant_id = ?", tenantID); err != nil || len(rev) == 0 {
		return 0, false
	}
	return rev[0], true
}
