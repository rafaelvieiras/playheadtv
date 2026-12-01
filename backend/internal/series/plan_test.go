package series

import (
	"context"
	"fmt"
	"strings"
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
	"github.com/rafaelvieiras/playheadtv/backend/migrations"
)

// planDB seeds a catalog big enough for the planner to have a real choice: the
// cost of a full scan of the tenant has to be worse than the cost of the
// partial index for this test to mean anything.
func planDB(t *testing.T, seriesCount, episodesPerSeries int) *storage.SQLite {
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
		`INSERT INTO media_source (id, tenant_id, type, name, sync_mode, created_at, updated_at)
		 VALUES ('ms', 't', 'jellyfin', 'M', 'pull', 1, 1)`,
	} {
		if err := db.Exec(ctx, q); err != nil {
			t.Fatalf("seed: %v", err)
		}
	}
	if err := db.Transact(ctx, func(tx storage.DB) error {
		for s := 0; s < seriesCount; s++ {
			for e := 0; e < episodesPerSeries; e++ {
				if err := tx.Exec(ctx,
					`INSERT INTO catalog_item (id, tenant_id, kind, title, duration_ms, media_source_id, external_id,
					   series_title, series_external_id, season_number, episode_number, synced_at)
					 VALUES (?, 't', 'episode', 'ep', 1500000, 'ms', ?, ?, ?, 1, ?, 1)`,
					fmt.Sprintf("s%02de%03d", s, e), fmt.Sprintf("x%d-%d", s, e),
					fmt.Sprintf("Show %d", s), fmt.Sprintf("ext%d", s), e,
				); err != nil {
					return err
				}
			}
		}
		return nil
	}); err != nil {
		t.Fatalf("seed catalog: %v", err)
	}
	return db
}

// planFor returns the query plan SQLite picks for the statement AllEpisodes
// runs, one row per step.
func planFor(t *testing.T, db storage.DB, spec domain.SeriesSpec) string {
	t.Helper()
	query, args := episodesSQL("t", spec)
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
	var steps []string
	for _, r := range rows {
		steps = append(steps, r.Detail)
	}
	return strings.Join(steps, "\n")
}

// TestEpisodesQueryUsesTheSeriesIndex is the regression test for issue #135:
// with an ORDER BY id the planner satisfies the ordering from
// idx_catalog_item_tenant_id (tenant_id, id) and reads every row of the tenant
// — 15,554 rows and ~440 ms per series item on a network filesystem, which is
// what made GET /channels/{id}/epg-warnings take minutes. The rows are sorted
// in memory instead (AllEpisodes), so the query stays on the partial index.
func TestEpisodesQueryUsesTheSeriesIndex(t *testing.T) {
	db := planDB(t, 10, 200)

	cases := []struct {
		name  string
		spec  domain.SeriesSpec
		index string
	}{
		{
			name:  "byExternalID",
			spec:  domain.SeriesSpec{MediaSourceID: "ms", SeriesExternalID: "ext3"},
			index: "idx_catalog_item_series_ext",
		},
		{
			name:  "byTitle",
			spec:  domain.SeriesSpec{MediaSourceID: "ms", SeriesTitle: "Show 3"},
			index: "idx_catalog_item_series_title",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			plan := planFor(t, db, tc.spec)
			if !strings.Contains(plan, tc.index) {
				t.Fatalf("the plan does not use %s:\n%s", tc.index, plan)
			}
			if strings.Contains(plan, "idx_catalog_item_tenant_id") {
				t.Fatalf("the plan falls back to scanning the tenant:\n%s", plan)
			}
		})
	}
}

// TestAllEpisodesOrderIsStable: dropping the ORDER BY moved the ordering into
// Go, so it has to stay what the query used to return — the same input has to
// expand to the same episodes in the same order, or a series rotation would
// change on deploy.
func TestAllEpisodesOrderIsStable(t *testing.T) {
	db := planDB(t, 2, 12)
	ctx := context.Background()
	eps, err := AllEpisodes(ctx, db, "t", domain.SeriesSpec{MediaSourceID: "ms", SeriesExternalID: "ext1"})
	if err != nil {
		t.Fatal(err)
	}
	if len(eps) != 12 {
		t.Fatalf("%d episodes, want 12", len(eps))
	}
	for i := 1; i < len(eps); i++ {
		if eps[i-1].ID >= eps[i].ID {
			t.Fatalf("episode %d (%s) is not after %s", i, eps[i].ID, eps[i-1].ID)
		}
	}
}
