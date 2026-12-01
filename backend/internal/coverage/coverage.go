// Package coverage publishes how the materialised guide treats the catalogue:
// per item and per series, how many entries name it, when the next one starts,
// and on how many channels it airs (issue #142).
//
// The listings could aggregate epg_entry themselves, and did: on a production
// catalogue that is one to two seconds of disk per page, and both the catalogue
// and the series screens ask for it on every request. The digest is computed
// once, at the end of a materialization, which is the only thing that can change
// it anyway — so a read costs a lookup.
package coverage

import (
	"context"

	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// itemSQL fills catalog_coverage from the window in one ordered pass: grouped by
// (tenant_id, catalog_item_id), which is exactly the order
// idx_epg_entry_catalog_item (tenant_id, catalog_item_id, start_at) stores the
// entries in, so the pass needs no temporary B-tree.
//
// It takes (now, tenant_id). next_airing_at counts from the run's now, which the
// listings re-check against their own now: a digest a few minutes old must not
// claim an airing that has already started.
const itemSQL = `INSERT INTO catalog_coverage (tenant_id, catalog_item_id, airings, next_airing_at, channels)
SELECT tenant_id, catalog_item_id, COUNT(*),
       MIN(CASE WHEN start_at >= ? THEN start_at END),
       COUNT(DISTINCT channel_id)
FROM epg_entry
WHERE tenant_id = ?
GROUP BY tenant_id, catalog_item_id`

// seriesSQL fills series_coverage: the channels a series reaches, counted over
// the series and not over the episodes, because two episodes on the same channel
// are one channel.
//
// It takes (tenant_id).
const seriesSQL = `INSERT INTO series_coverage (tenant_id, media_source_id, series_external_id, series_title, channels)
SELECT c.tenant_id, c.media_source_id, c.series_external_id, c.series_title,
       COUNT(DISTINCT e.channel_id)
FROM epg_entry e
JOIN catalog_item c ON c.id = e.catalog_item_id AND c.tenant_id = e.tenant_id
WHERE c.tenant_id = ? AND c.kind = 'episode' AND c.series_title IS NOT NULL
GROUP BY c.tenant_id, c.media_source_id, c.series_external_id, c.series_title`

// Refresh replaces the tenant's digest with one computed from the current
// window. now is the instant next_airing_at counts from.
//
// It runs at the end of a materialization, after the guide is written: the whole
// thing is one transaction, so a reader never sees the digest half replaced and
// a failed refresh leaves the previous one in place.
func Refresh(ctx context.Context, db storage.DB, tenantID string, now int64) error {
	return db.Transact(ctx, func(tx storage.DB) error {
		if err := tx.Exec(ctx, "DELETE FROM catalog_coverage WHERE tenant_id = ?", tenantID); err != nil {
			return err
		}
		if err := tx.Exec(ctx, itemSQL, now, tenantID); err != nil {
			return err
		}
		if err := tx.Exec(ctx, "DELETE FROM series_coverage WHERE tenant_id = ?", tenantID); err != nil {
			return err
		}
		return tx.Exec(ctx, seriesSQL, tenantID)
	})
}
