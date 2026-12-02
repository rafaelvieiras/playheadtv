package series

import (
	"context"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage/digest"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// windowDB is planDB plus a materialised window in front of it: four future
// entries for every episode with a number under four, on one channel.
func windowDB(t *testing.T, seriesCount, episodesPerSeries int) *storage.SQLite {
	t.Helper()
	db := planDB(t, seriesCount, episodesPerSeries)
	ctx := context.Background()
	for _, q := range []string{
		`INSERT INTO channel (id, tenant_id, name, number, created_at, updated_at) VALUES ('ch', 't', 'C', 1, 1, 1)`,
		`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at, generated_at)
		 SELECT 'e' || c.id || '-' || n.n, 't', 'ch', 'program', c.id,
		        600000 + n.n * 60000, 1200000 + n.n * 60000, 1
		 FROM catalog_item c
		 JOIN (WITH RECURSIVE nums(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM nums WHERE n < 4) SELECT n FROM nums) n
		 WHERE c.tenant_id = 't' AND c.episode_number < 4`,
	} {
		if err := db.Exec(ctx, q); err != nil {
			t.Fatalf("seed window: %v", err)
		}
	}
	// The rollup reads the digest a materialization publishes (issue #142). It is
	// published from a subpackage, because this package cannot import the reader
	// that sizes its own rotations.
	start := time.Now()
	if err := digest.Refresh(ctx, db, "t", 1); err != nil {
		t.Fatalf("publish the digest: %v", err)
	}
	t.Logf("publishing the digest: %s", time.Since(start))
	return db
}

// TestSeriesRollupFitsTheSecondOnAProductionSizeCatalogue is phase 1's
// acceptance criterion for the series side (issue #142): the rollup of a
// production-size catalogue (500 series, 15,000 episodes, 60,000 window entries)
// has to come back in under a second, airing filter included.
func TestSeriesRollupFitsTheSecondOnAProductionSizeCatalogue(t *testing.T) {
	if testing.Short() {
		t.Skip("seeds a production-size catalogue")
	}
	db := windowDB(t, 500, 30)
	ctx := context.Background()

	for _, airing := range []catalogsync.AiringFilter{catalogsync.AiringNever, catalogsync.AiringAirs, catalogsync.AiringAny} {
		f := catalogsync.ListingFilter{TenantID: "t", Airing: airing, Limit: 50, Now: 0}
		query, args := seriesListingSQL(f)
		start := time.Now()
		var rows []Summary
		if err := db.Query(ctx, &rows, query, args...); err != nil {
			t.Fatalf("airing=%s: %v", airing, err)
		}
		elapsed := time.Since(start)
		if elapsed > time.Second {
			t.Fatalf("airing=%s took %s on a production-size catalogue, want under a second", airing, elapsed)
		}
		switch airing {
		case catalogsync.AiringNever:
			if len(rows) != 0 {
				t.Fatalf("airing=never = %d series, want none (every series has episodes in the window)", len(rows))
			}
		case catalogsync.AiringAirs:
			if len(rows) != 50 {
				t.Fatalf("airing=airs = %d series, want a full page (50)", len(rows))
			}
			if rows[0].TotalMatches != 500 {
				t.Errorf("TotalMatches = %d, want 500", rows[0].TotalMatches)
			}
			if rows[0].EpisodesAiring != 4 || rows[0].Airings != 16 || rows[0].Channels != 1 {
				t.Errorf("first series = %d airing / %d airings / %d channels, want 4 / 16 / 1",
					rows[0].EpisodesAiring, rows[0].Airings, rows[0].Channels)
			}
		}
		t.Logf("airing=%s: %s", airing, elapsed)
	}
}
