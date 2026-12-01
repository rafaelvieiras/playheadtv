package catalogsync

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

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

// TestListingQueryReadsTheWindowInItemOrder is the regression test for the
// index of migration 0035 (issue #142): the listing aggregates the whole window
// by catalog_item_id, and without idx_epg_entry_catalog_item SQLite builds a
// temporary B-tree for the group. With it, the pass is an ordered index scan.
func TestListingQueryReadsTheWindowInItemOrder(t *testing.T) {
	db := planDB(t, 50, 40)

	f := ListingFilter{TenantID: "t", Limit: 50, Now: 5000}
	query, args := f.SQL()
	plan := planFor(t, db, query, args...)
	if !strings.Contains(plan, "idx_epg_entry_catalog_item") {
		t.Fatalf("the plan does not read the window through idx_epg_entry_catalog_item:\n%s", plan)
	}
	if strings.Contains(plan, "USE TEMP B-TREE FOR GROUP BY") {
		t.Fatalf("the group is not satisfied by the index:\n%s", plan)
	}
}

// TestListingFiltersNeverOnlyScanTheCatalogue: `airing=never` is the expensive
// one, because it has to look at every item. It joins the pre-aggregated window,
// so it stays one pass over the window plus one over the catalogue — never a
// scan of the window per item, which is what made this an hour on production.
func TestListingFiltersNeverOnlyScanTheCatalogue(t *testing.T) {
	db := planDB(t, 50, 40)

	f := ListingFilter{TenantID: "t", Airing: AiringNever, Limit: 50, Now: 5000}
	query, args := f.SQL()
	plan := planFor(t, db, query, args...)
	// The window is aggregated once, so the CTE is scanned a single time.
	if n := strings.Count(plan, "SEARCH aired"); n > 1 {
		t.Fatalf("the window is read %d times, want 1:\n%s", n, plan)
	}
	if strings.Contains(plan, "CORRELATED") {
		t.Fatalf("the airing filter became a per-item lookup:\n%s", plan)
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

	f := ListingFilter{TenantID: "t", Limit: 2, Now: 0}
	query, args := f.SQL()
	var rows []ItemWithAirings
	if err := db.Query(ctx, &rows, query, args...); err != nil {
		t.Fatalf("query: %v", err)
	}
	if len(rows) != 2 {
		t.Fatalf("page = %d rows, want 2", len(rows))
	}
	if rows[0].TotalMatches != 5 {
		t.Errorf("TotalMatches = %d, want the whole catalogue (5)", rows[0].TotalMatches)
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
// of issue #142 phase 1 measured on a catalogue the size of production
// (15,000 items, 60,000 entries in the window): "airing=never" — the expensive
// one, since it has to look at every item — must come back in under a second.
//
// The engine is the shape of the query, not the machine: one pass over the window
// and one over the catalogue. A per-item NOT EXISTS would be 900M comparisons
// here and an hour on the box, which is why it is pinned by a measurement and not
// only by the plan.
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
