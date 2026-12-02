package coverage

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage/digest"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
	"github.com/rafaelvieiras/playheadtv/backend/migrations"
)

// digestDB is a tenant, two channels and a catalogue with three episodes of one
// series and one movie, in the shape the digest reads: no materialized grid, just
// catalog_item and epg_entry.
func digestDB(t *testing.T) *storage.SQLite {
	t.Helper()
	ctx := context.Background()
	db, err := storage.Open(t.TempDir() + "/coverage.db")
	if err != nil {
		t.Fatalf("storage.Open: %v", err)
	}
	t.Cleanup(func() { db.Close() })
	if err := storage.RunMigrations(ctx, db, migrations.FS); err != nil {
		t.Fatalf("RunMigrations: %v", err)
	}
	for _, q := range []string{
		`INSERT INTO tenant (id, name, tier, created_at) VALUES ('t', 'T', 'self_hosted', 1)`,
		`INSERT INTO media_source (id, tenant_id, type, name, sync_mode, created_at, updated_at)
		 VALUES ('ms', 't', 'jellyfin', 'M', 'pull', 1, 1)`,
		`INSERT INTO channel (id, tenant_id, name, number, created_at, updated_at) VALUES ('ch1', 't', 'One', 1, 1, 1)`,
		`INSERT INTO channel (id, tenant_id, name, number, created_at, updated_at) VALUES ('ch2', 't', 'Two', 2, 1, 1)`,
		`INSERT INTO catalog_item (id, tenant_id, kind, title, duration_ms, media_source_id, external_id, series_title, series_external_id, synced_at)
		 VALUES ('ep1', 't', 'episode', 'Show S01E01', 1300000, 'ms', 'x1', 'Show', 'show', 1),
		        ('ep2', 't', 'episode', 'Show S01E02', 1300000, 'ms', 'x2', 'Show', 'show', 1),
		        ('ep3', 't', 'episode', 'Show S01E03', 1300000, 'ms', 'x3', 'Show', 'show', 1),
		        ('mv1', 't', 'movie', 'Never Airs', 5400000, 'ms', 'x4', NULL, NULL, 1)`,
	} {
		if err := db.Exec(ctx, q); err != nil {
			t.Fatalf("seed: %v", err)
		}
	}
	return db
}

// airing writes one entry of an item on a channel, starting at start.
func airing(t *testing.T, db storage.DB, id, channel, item string, start int64) {
	t.Helper()
	if err := db.Exec(context.Background(),
		`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at, generated_at)
		 VALUES (?, 't', ?, 'program', ?, ?, ?, 1)`, id, channel, item, start, start+1_300_000); err != nil {
		t.Fatalf("seed airing %s: %v", id, err)
	}
}

// row is one digest row, read straight out of the table.
type row struct {
	CatalogItemID string
	Airings       int64
	NextAiringAt  *int64
	Channels      int64
}

func itemRows(t *testing.T, db storage.DB) map[string]row {
	t.Helper()
	var rows []struct {
		CatalogItemID string
		Airings       int64
		NextAiringAt  *int64
		Channels      int64
	}
	if err := db.Query(context.Background(), &rows,
		`SELECT catalog_item_id, airings, next_airing_at, channels FROM catalog_coverage WHERE tenant_id = 't'`); err != nil {
		t.Fatalf("read digest: %v", err)
	}
	out := make(map[string]row, len(rows))
	for _, r := range rows {
		out[r.CatalogItemID] = row{r.CatalogItemID, r.Airings, r.NextAiringAt, r.Channels}
	}
	return out
}

// TestRefreshPublishesWhatAirs: the digest carries, per item, how many entries
// name it, when the next one starts and on how many channels — and only for what
// airs, which is what makes airing=never a missing row.
func TestRefreshPublishesWhatAirs(t *testing.T) {
	db := digestDB(t)
	ctx := context.Background()
	now := int64(1_000_000)

	airing(t, db, "a1", "ch1", "ep1", now+1_000)
	airing(t, db, "a2", "ch2", "ep1", now+2_000)
	airing(t, db, "a3", "ch1", "ep2", now+3_000)
	// An episode whose only entry is behind the run's now: it airs, but it has no
	// next airing.
	airing(t, db, "a4", "ch1", "ep3", now-5_000)

	if err := Refresh(ctx, db, "t", now); err != nil {
		t.Fatalf("Refresh: %v", err)
	}

	rows := itemRows(t, db)
	if len(rows) != 3 {
		t.Fatalf("digest has %d items, want 3 (the movie never airs and has no row)", len(rows))
	}
	if _, ok := rows["mv1"]; ok {
		t.Errorf("the movie never airs but has a digest row")
	}
	ep1 := rows["ep1"]
	if ep1.Airings != 2 || ep1.Channels != 2 {
		t.Errorf("ep1 = %d airings on %d channels, want 2 on 2", ep1.Airings, ep1.Channels)
	}
	if ep1.NextAiringAt == nil || *ep1.NextAiringAt != now+1_000 {
		t.Errorf("ep1 next_airing_at = %v, want the first of the two", ep1.NextAiringAt)
	}
	ep3 := rows["ep3"]
	if ep3.Airings != 1 || ep3.NextAiringAt != nil {
		t.Errorf("ep3 = %d airings, next %v: it aired once and has nothing ahead", ep3.Airings, ep3.NextAiringAt)
	}

	// The series reaches two channels through ep1 alone; a per-episode sum would
	// have counted ep1's channel twice.
	var srows []struct {
		SeriesTitle      string
		SeriesExternalID *string
		Channels         int64
	}
	if err := db.Query(ctx, &srows,
		`SELECT series_title, series_external_id, channels FROM series_coverage WHERE tenant_id = 't'`); err != nil {
		t.Fatalf("read series digest: %v", err)
	}
	if len(srows) != 1 || srows[0].Channels != 2 {
		t.Fatalf("series digest = %+v, want one series on 2 channels", srows)
	}
}

// TestRefreshReplacesTheOldDigest: publishing twice leaves one row per item, with
// the second window's numbers. The digest is replaced, not accumulated.
func TestRefreshReplacesTheOldDigest(t *testing.T) {
	db := digestDB(t)
	ctx := context.Background()
	now := int64(1_000_000)

	airing(t, db, "a1", "ch1", "ep1", now+1_000)
	airing(t, db, "a2", "ch1", "ep1", now+2_000)
	if err := Refresh(ctx, db, "t", now); err != nil {
		t.Fatalf("first Refresh: %v", err)
	}
	if got := itemRows(t, db)["ep1"]; got.Airings != 2 {
		t.Fatalf("first digest: ep1 = %d airings, want 2", got.Airings)
	}

	// A second run whose window holds one fewer entry of the item.
	if err := db.Exec(ctx, `DELETE FROM epg_entry WHERE id = 'a2'`); err != nil {
		t.Fatalf("empty part of the window: %v", err)
	}
	if err := Refresh(ctx, db, "t", now); err != nil {
		t.Fatalf("second Refresh: %v", err)
	}
	rows := itemRows(t, db)
	if len(rows) != 1 {
		t.Fatalf("digest has %d items after two refreshes, want 1", len(rows))
	}
	if got := rows["ep1"]; got.Airings != 1 {
		t.Errorf("ep1 = %d airings after the second refresh, want 1", got.Airings)
	}
}

// TestRefreshGroupsTheWindowInIndexOrder is the plan of the publication pass: the
// window is grouped by (tenant_id, catalog_item_id), which is the order
// idx_epg_entry_catalog_item (tenant_id, catalog_item_id, start_at) stores it in,
// so the pass needs no temporary B-tree. Without the index SQLite sorts the whole
// window first, which is the cost the digest exists to avoid paying per request.
func TestRefreshGroupsTheWindowInIndexOrder(t *testing.T) {
	db := digestDB(t)
	type planRow struct {
		ID      int64
		Parent  int64
		Notused int64
		Detail  string
	}
	var rows []planRow
	if err := db.Query(context.Background(), &rows, "EXPLAIN QUERY PLAN "+digest.ItemSQL, int64(0), "t"); err != nil {
		t.Fatalf("explain: %v", err)
	}
	steps := make([]string, len(rows))
	for i, r := range rows {
		steps[i] = r.Detail
	}
	plan := strings.Join(steps, "\n")
	if !strings.Contains(plan, "idx_epg_entry_catalog_item") {
		t.Fatalf("the pass does not read the window through idx_epg_entry_catalog_item:\n%s", plan)
	}
	if strings.Contains(plan, "USE TEMP B-TREE FOR GROUP BY") {
		t.Fatalf("the group is not satisfied by the index:\n%s", plan)
	}
}

// TestRefreshStaysOffTheRequestPath is the point of the whole exercise: on a
// household-size window the publication is one pass (logged, not asserted — it
// runs at the end of a materialization), and the digest it leaves makes the
// listings a lookup.
func TestRefreshStaysOffTheRequestPath(t *testing.T) {
	if testing.Short() {
		t.Skip("seeds a window the size of a production week")
	}
	db := digestDB(t)
	ctx := context.Background()
	now := int64(1_000_000)
	if err := db.Transact(ctx, func(tx storage.DB) error {
		for i := 0; i < 20000; i++ {
			item := fmt.Sprintf("ep%d", 1+i%3)
			if err := tx.Exec(ctx,
				`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at, generated_at)
				 VALUES (?, 't', ?, 'program', ?, ?, ?, 1)`,
				fmt.Sprintf("e%05d", i), fmt.Sprintf("ch%d", 1+i%2), item,
				now+int64(i)*600_000, now+int64(i)*600_000+1_300_000); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		t.Fatalf("seed window: %v", err)
	}

	start := time.Now()
	if err := Refresh(ctx, db, "t", now); err != nil {
		t.Fatalf("Refresh: %v", err)
	}
	elapsed := time.Since(start)
	t.Logf("publishing 20,000 entries: %s", elapsed)
	if elapsed > 2*time.Second {
		t.Fatalf("publishing 20,000 entries took %s, want under two seconds", elapsed)
	}
}
