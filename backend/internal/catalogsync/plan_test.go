package catalogsync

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

// planDB seeds a catalogue and a materialised window big enough for the planner
// to have a real choice: the cost of reading the window unordered has to be
// worse than the cost of the index for this test to mean anything.
func planDB(t *testing.T, items, entriesPerItem int) *storage.SQLite {
	t.Helper()
	ctx := context.Background()
	db, err := storage.Open(t.TempDir() + "/plan.db")
	if err != nil {
		t.Fatalf("storage.Open: %v", err)
	}
	t.Cleanup(func() { db.Close() })
	if err := storage.RunMigrations(ctx, db, migrations.FS); err != nil {
		t.Fatalf("RunMigrations: %v", err)
	}
	for _, q := range []string{
		`INSERT INTO tenant (id, name, tier, created_at) VALUES ('t', 'T', 'self_hosted', 1)`,
		`INSERT INTO channel (id, tenant_id, name, number, created_at, updated_at) VALUES ('ch', 't', 'C', 1, 1, 1)`,
		`INSERT INTO media_source (id, tenant_id, type, name, sync_mode, created_at, updated_at)
		 VALUES ('ms', 't', 'jellyfin', 'M', 'pull', 1, 1)`,
	} {
		if err := db.Exec(ctx, q); err != nil {
			t.Fatalf("seed: %v", err)
		}
	}
	if err := db.Transact(ctx, func(tx storage.DB) error {
		for i := 0; i < items; i++ {
			if err := tx.Exec(ctx,
				`INSERT INTO catalog_item (id, tenant_id, kind, title, duration_ms, media_source_id, external_id, synced_at)
				 VALUES (?, 't', 'movie', ?, 6000000, 'ms', ?, 1)`,
				fmt.Sprintf("item%04d", i), fmt.Sprintf("Item %04d", i), fmt.Sprintf("x%d", i),
			); err != nil {
				return err
			}
			for e := 0; e < entriesPerItem; e++ {
				if err := tx.Exec(ctx,
					`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at, generated_at)
					 VALUES (?, 't', 'ch', 'program', ?, ?, ?, 1)`,
					fmt.Sprintf("e%04d-%03d", i, e), fmt.Sprintf("item%04d", i),
					1000*int64(i*entriesPerItem+e), 1000*int64(i*entriesPerItem+e)+600000,
				); err != nil {
					return err
				}
			}
		}
		return nil
	}); err != nil {
		t.Fatalf("seed window: %v", err)
	}
	// The listings read the published digest, so the fixture publishes it the way
	// a materialization would.
	if err := digest.Refresh(ctx, db, "t", 0); err != nil {
		t.Fatalf("refresh coverage: %v", err)
	}
	return db
}

// planFor returns the query plan SQLite picks for a statement, one row per step.
func planFor(t *testing.T, db storage.DB, query string, args ...any) string {
	t.Helper()
	type planRow struct {
		ID      int64
		Parent  int64
		Notused int64
		Detail  string
	}
	var rows []planRow
	if err := db.Query(context.Background(), &rows, "EXPLAIN QUERY PLAN "+query, args...); err != nil {
		t.Fatalf("explain: %v", err)
	}
	steps := make([]string, len(rows))
	for i, r := range rows {
		steps[i] = r.Detail
	}
	return strings.Join(steps, "\n")
}

// TestListingReadsTheDigestByItem is the regression test for the digest cache
// (issue #142): the listing joins catalog_coverage by (tenant_id,
// catalog_item_id), which is its primary key, and never touches epg_entry. The
// window itself is aggregated once per materialization, by
// internal/coverage/digest.Refresh — where migration 0035's index is the thing that
// keeps the pass ordered.
func TestListingReadsTheDigestByItem(t *testing.T) {
	db := planDB(t, 50, 40)

	f := ListingFilter{TenantID: "t", Limit: 50, Now: 5000}
	query, args := f.SQL()
	plan := planFor(t, db, query, args...)
	if !strings.Contains(plan, "catalog_coverage") {
		t.Fatalf("the listing does not read the digest:\n%s", plan)
	}
	if strings.Contains(plan, "epg_entry") {
		t.Fatalf("the listing still reads the window per request:\n%s", plan)
	}
	// The temp B-tree is the ORDER BY, and it is inherent to COUNT(*) OVER ():
	// the total of the whole filtered set cannot be known before the last row is
	// read, so no page can stop early. It sorts 15,000 rows, not the window.
	if !strings.Contains(plan, "sqlite_autoindex_catalog_coverage_1 (tenant_id=? AND catalog_item_id=?)") {
		t.Fatalf("the digest is not probed by primary key:\n%s", plan)
	}
}

// TestThePageStopsAtFiftyRows pins what the separate count buys: with the title
// order served by idx_catalog_item_title and no window function to compute, the
// planner can stop after the page and never reads the rest of the catalogue. This
// is the difference between 7 ms and 687 ms on the production catalogue.
func TestThePageStopsAtFiftyRows(t *testing.T) {
	db := planDB(t, 50, 40)

	f := ListingFilter{TenantID: "t", Limit: 50, Now: 5000}
	query, args := f.SQL()
	plan := planFor(t, db, query, args...)
	if !strings.Contains(plan, "idx_catalog_item_title") {
		t.Fatalf("the page order is not served by the title index:\n%s", plan)
	}
	for _, bad := range []string{"TEMP B-TREE", "CO-ROUTINE"} {
		if strings.Contains(plan, bad) {
			t.Fatalf("the page needs %s, so it cannot stop at the page size:\n%s", bad, plan)
		}
	}
}

// TestListingFiltersNeverOnlyScansTheCatalogue: `airing=never` is the expensive
// one, because it has to look at every item. It is the catalogue scan plus a
// primary-key probe per row into the digest — never a scan of the window, which
// is what made this an hour on production before the digest existed.
func TestListingFiltersNeverOnlyScansTheCatalogue(t *testing.T) {
	db := planDB(t, 50, 40)

	f := ListingFilter{TenantID: "t", Airing: AiringNever, Limit: 50, Now: 5000}
	query, args := f.SQL()
	plan := planFor(t, db, query, args...)
	if strings.Contains(plan, "epg_entry") {
		t.Fatalf("airing=never reads the window:\n%s", plan)
	}
	if !strings.Contains(plan, "catalog_coverage") {
		t.Fatalf("airing=never does not probe the digest:\n%s", plan)
	}
}

// TestListingReturnsEveryItemWithItsSummary is the behavioural half: one row per
// item, the item's own airings, and the count of the whole filtered set even
// when the page is smaller.
func TestListingReturnsEveryItemWithItsSummary(t *testing.T) {
	db := planDB(t, 5, 3)
	ctx := context.Background()

	// Drop the window of one item: it stops airing without leaving the catalogue.
	if err := db.Exec(ctx, `DELETE FROM epg_entry WHERE catalog_item_id = 'item0002'`); err != nil {
		t.Fatal(err)
	}
	if err := digest.Refresh(ctx, db, "t", 0); err != nil {
		t.Fatalf("refresh coverage: %v", err)
	}

	f := ListingFilter{TenantID: "t", Limit: 2, Now: 0}
	query, args := f.SQL()
	var rows []ItemWithAirings
	if err := db.Query(ctx, &rows, query, args...); err != nil {
		t.Fatalf("query: %v", err)
	}
	if len(rows) != 2 {
		t.Fatalf("page = %d rows, want 2", len(rows))
	}
	if total, err := Count(ctx, db, f); err != nil {
		t.Fatalf("count: %v", err)
	} else if total != 5 {
		t.Errorf("count = %d, want the whole catalogue (5)", total)
	}
	if rows[0].Airings != 3 {
		t.Errorf("airings of %s = %d, want 3", rows[0].ID, rows[0].Airings)
	}
	if rows[0].NextAiringAt == nil {
		t.Errorf("%s has no next airing", rows[0].ID)
	}

	never := ListingFilter{TenantID: "t", Airing: AiringNever, Limit: 50}
	query, args = never.SQL()
	rows = nil
	if err := db.Query(ctx, &rows, query, args...); err != nil {
		t.Fatalf("query never: %v", err)
	}
	if len(rows) != 1 || rows[0].ID != "item0002" {
		t.Fatalf("airing=never returned %+v, want item0002 alone", rows)
	}
	if rows[0].Airings != 0 || rows[0].NextAiringAt != nil {
		t.Errorf("an item that never airs reports airings=%d next=%v", rows[0].Airings, rows[0].NextAiringAt)
	}

	airs := ListingFilter{TenantID: "t", Airing: AiringAirs, Limit: 50}
	query, args = airs.SQL()
	rows = nil
	if err := db.Query(ctx, &rows, query, args...); err != nil {
		t.Fatalf("query airs: %v", err)
	}
	if len(rows) != 4 {
		t.Fatalf("airing=airs returned %d items, want 4", len(rows))
	}
}

// TestListingFitsTheSecondOnAProductionSizeCatalogue is the acceptance criterion
// of issue #142 phase 1 measured on a catalogue the size of production (15,000
// items, 60,000 entries in the window): "airing=never" — the expensive one, since
// it has to look at every item — must come back in under a second.
//
// What it measures now is the read, because the read is what a page pays: the
// aggregate moved to the end of a materialization (the publication below, timed
// and logged rather than asserted, since it runs off the request path).
func TestListingFitsTheSecondOnAProductionSizeCatalogue(t *testing.T) {
	if testing.Short() {
		t.Skip("seeds a production-size catalogue")
	}
	db := planDB(t, 15000, 4)
	ctx := context.Background()
	// The last 3,000 items air nowhere, so "never" has a page to return.
	if err := db.Exec(ctx, `DELETE FROM epg_entry WHERE catalog_item_id >= 'item12000'`); err != nil {
		t.Fatalf("empty part of the window: %v", err)
	}

	start := time.Now()
	if err := digest.Refresh(ctx, db, "t", 0); err != nil {
		t.Fatalf("refresh coverage: %v", err)
	}
	t.Logf("publishing the digest: %s", time.Since(start))

	for _, airing := range []AiringFilter{AiringNever, AiringAirs, AiringAny} {
		f := ListingFilter{TenantID: "t", Airing: airing, Limit: 50, Now: 0}
		query, args := f.SQL()
		start := time.Now()
		var rows []ItemWithAirings
		if err := db.Query(ctx, &rows, query, args...); err != nil {
			t.Fatalf("airing=%s: %v", airing, err)
		}
		elapsed := time.Since(start)
		if len(rows) != 50 {
			t.Fatalf("airing=%s: page = %d rows, want 50", airing, len(rows))
		}
		if elapsed > time.Second {
			t.Fatalf("airing=%s took %s on a production-size catalogue, want under a second", airing, elapsed)
		}
		t.Logf("airing=%s: %s", airing, elapsed)
	}
}
