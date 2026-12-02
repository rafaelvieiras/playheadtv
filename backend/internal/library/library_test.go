package library

import (
	"context"
	"strings"
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
	"github.com/rafaelvieiras/playheadtv/backend/migrations"
)

// libraryDB is a tenant, one media source, one series of three episodes (one
// without art), a movie, a clip, and the image tags the cards resolve their cover
// from.
func libraryDB(t *testing.T) *storage.SQLite {
	t.Helper()
	ctx := context.Background()
	db, err := storage.Open(t.TempDir() + "/library.db")
	if err != nil {
		t.Fatalf("storage.Open: %v", err)
	}
	t.Cleanup(func() { db.Close() })
	if err := storage.RunMigrations(ctx, db, migrations.FS); err != nil {
		t.Fatalf("RunMigrations: %v", err)
	}
	for _, q := range []string{
		`INSERT INTO tenant (id, name, tier, created_at) VALUES ('t', 'T', 'self_hosted', 1)`,
		`INSERT INTO media_source (id, tenant_id, type, name, base_url, sync_mode, created_at, updated_at)
		 VALUES ('ms', 't', 'jellyfin', 'M', 'http://source:8096', 'pull', 1, 1)`,
		`INSERT INTO channel (id, tenant_id, name, number, created_at, updated_at) VALUES ('ch1', 't', 'One', 1, 1, 1)`,
		`INSERT INTO catalog_item (id, tenant_id, kind, title, duration_ms, media_source_id, external_id, series_title,
		                          series_external_id, season_number, episode_number, genres, date_added, synced_at,
		                          image_primary_tag, series_image_primary_tag)
		 VALUES ('ep1', 't', 'episode', 'Show S01E01', 1300000, 'ms', 'x1', 'Show', 'show', 1, 1, 'Comedy,Drama', 100, 1, 'p1', 'sp'),
		        ('ep2', 't', 'episode', 'Show S01E02', 1400000, 'ms', 'x2', 'Show', 'show', 1, 2, 'Comedy,Drama', 300, 1, 'p2', 'sp'),
		        ('ep3', 't', 'episode', 'Show S01E03', 1500000, 'ms', 'x3', 'Show', 'show', 1, 3, 'Drama',     200, 1, NULL, NULL),
		        ('mv1', 't', 'movie', 'A Film', 5400000, 'ms', 'x4', NULL, NULL, NULL, NULL, 'Drama', 400, 1, 'p4', NULL),
		        ('cl1', 't', 'other', 'A Bumper', 15000, 'ms', 'x5', NULL, NULL, NULL, NULL, '', NULL, 1, 'p5', NULL)`,
		// The series has art of its own; the coverage digests say what airs.
		`INSERT INTO catalog_coverage (tenant_id, catalog_item_id, airings, next_airing_at, channels)
		 VALUES ('t', 'ep1', 8, 5000, 1), ('t', 'ep2', 4, 6000, 1), ('t', 'mv1', 2, 7000, 1)`,
		`INSERT INTO series_coverage (tenant_id, media_source_id, series_external_id, series_title, channels)
		 VALUES ('t', 'ms', 'show', 'Show', 2)`,
		`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at, generated_at)
		 VALUES ('e1', 't', 'ch1', 'program', 'ep1', 5000, 1305000, 1)`,
	} {
		if err := db.Exec(ctx, q); err != nil {
			t.Fatalf("seed: %v", err)
		}
	}
	return db
}

// publish runs Refresh with now = 0 so every digest airing counts as future.
func publish(t *testing.T, db storage.DB) {
	t.Helper()
	if err := Refresh(context.Background(), db, "t", 0); err != nil {
		t.Fatalf("Refresh: %v", err)
	}
}

func cardsByTitle(t *testing.T, db storage.DB, f Filter) map[string]Card {
	t.Helper()
	if f.TenantID == "" {
		f.TenantID = "t"
	}
	if f.Limit == 0 {
		f.Limit = 50
	}
	cards, err := List(context.Background(), db, f)
	if err != nil {
		t.Fatalf("List: %v", err)
	}
	out := make(map[string]Card, len(cards))
	for _, c := range cards {
		out[c.Title] = c
	}
	return out
}

// TestTheLibraryShowsSeriesOnceAndNotItsEpisodes is the point of the card table:
// three episodes are one card, and the episodes are what the card groups.
func TestTheLibraryShowsSeriesOnceAndNotItsEpisodes(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)

	cards := cardsByTitle(t, db, Filter{})
	if len(cards) != 2 {
		t.Fatalf("cards = %d (%v), want the series and the film; the clip is not part of browse", len(cards), keys(cards))
	}
	card, ok := cards["Show"]
	if !ok {
		t.Fatalf("no series card: %v", keys(cards))
	}
	if card.Kind != KindSeries || card.EpisodeCount != 3 {
		t.Fatalf("series card = %+v, want kind series with 3 episodes", card)
	}
	if card.GroupKey != "show" || card.SeriesExternalID == nil || *card.SeriesExternalID != "show" {
		t.Fatalf("series identity = %q / %v, want the external id", card.GroupKey, card.SeriesExternalID)
	}
	// The average episode, not the sum: a series has no single runtime.
	if card.DurationMs != 1400000 {
		t.Errorf("series duration = %d, want the average episode (1400000)", card.DurationMs)
	}
	// Genres are deduplicated across the episodes.
	if card.Genres != "Comedy,Drama" {
		t.Errorf("series genres = %q, want Comedy,Drama once each", card.Genres)
	}
	// Airings are summed and the channels come from series_coverage, which counts
	// a channel once however many episodes it airs.
	if card.Airings != 12 || card.Channels != 2 {
		t.Errorf("series airings/channels = %d/%d, want 12/2", card.Airings, card.Channels)
	}
	if card.NextAiringAt == nil || *card.NextAiringAt != 6000 {
		t.Errorf("next airing = %v, want the latest of its episodes (6000)", card.NextAiringAt)
	}
	if card.AddedAt != 300 {
		t.Errorf("added_at = %d, want the newest episode (300)", card.AddedAt)
	}
}

// TestTheCoverIsTheSeriesArtWhenTheSourceHasIt: the card shows the poster of the
// series, not the thumbnail of whichever episode happened to be first.
func TestTheCoverIsTheSeriesArtWhenTheSourceHasIt(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)

	cards := cardsByTitle(t, db, Filter{})
	cover := cards["Show"].CoverURL
	if cover == nil || !strings.Contains(*cover, "tag=sp") {
		t.Fatalf("series cover = %v, want the series image tag", cover)
	}

	// The card resolves to the series id at the source, which is what the poster
	// endpoint needs.
	ref, err := LoadCover(context.Background(), db, "t", KindSeries, "show")
	if err != nil {
		t.Fatalf("LoadCover: %v", err)
	}
	if ref.ExternalID != "show" || ref.Tag != "sp" || ref.MediaSourceID != "ms" {
		t.Fatalf("cover ref = %+v, want the series id, tag sp, source ms", ref)
	}
}

// TestASeriesWithNoSeriesArtFallsBackToAnEpisodeThumbnail: a card with the wrong
// art beats a card with none.
func TestASeriesWithNoSeriesArtFallsBackToAnEpisodeThumbnail(t *testing.T) {
	db := libraryDB(t)
	if err := db.Exec(context.Background(),
		`UPDATE catalog_item SET series_image_primary_tag = NULL WHERE kind = 'episode'`); err != nil {
		t.Fatalf("clear series tag: %v", err)
	}
	publish(t, db)

	ref, err := LoadCover(context.Background(), db, "t", KindSeries, "show")
	if err != nil {
		t.Fatalf("LoadCover: %v", err)
	}
	if ref.ExternalID != "x2" || ref.Tag != "p2" {
		t.Fatalf("cover ref = %+v, want the newest episode with art (x2 / p2)", ref)
	}
}

// TestACardWithNoArtSaysSo: the grid draws a placeholder, and the endpoint
// reports no art instead of an internal error.
func TestACardWithNoArtSaysSo(t *testing.T) {
	db := libraryDB(t)
	if err := db.Exec(context.Background(),
		`UPDATE catalog_item SET image_primary_tag = NULL, series_image_primary_tag = NULL`); err != nil {
		t.Fatalf("clear art: %v", err)
	}
	publish(t, db)

	cards := cardsByTitle(t, db, Filter{})
	if cards["Show"].CoverURL != nil || cards["A Film"].CoverURL != nil {
		t.Fatalf("cover urls = %v / %v, want none", cards["Show"].CoverURL, cards["A Film"].CoverURL)
	}
	if _, err := LoadCover(context.Background(), db, "t", KindSeries, "show"); err == nil {
		t.Fatal("LoadCover reported a cover for a card with no art")
	}
}

// TestTheFiltersAreWhatTheScreenOffers walks the filters a person uses: search
// without accents, kind, genre as a whole word, and airing.
func TestTheFiltersAreWhatTheScreenOffers(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)

	cases := []struct {
		name  string
		f     Filter
		want  []string
		total int64
	}{
		{"search ignores case and accents", Filter{Query: "FILM"}, []string{"A Film"}, 1},
		{"search matches a substring", Filter{Query: "HOW"}, []string{"Show"}, 1},
		{"search with no match", Filter{Query: "zzz"}, []string{}, 0},
		{"kind series", Filter{Kind: KindSeries}, []string{"Show"}, 1},
		{"kind movie", Filter{Kind: KindMovie}, []string{"A Film"}, 1},
		{"kind all includes the clip", Filter{Kind: KindAny}, []string{"A Bumper", "A Film", "Show"}, 3},
		{"genre is a whole entry", Filter{Genre: "Comedy"}, []string{"Show"}, 1},
		{"genre does not match a fragment", Filter{Genre: "Dram"}, []string{}, 0},
		{"airing airs", Filter{Airing: catalogsync.AiringAirs}, []string{"A Film", "Show"}, 2},
		{"airing never (browse leaves the clip out)", Filter{Airing: catalogsync.AiringNever}, []string{}, 0},
		{"airing never, everything", Filter{Kind: KindAny, Airing: catalogsync.AiringNever}, []string{"A Bumper"}, 1},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			cards := cardsByTitle(t, db, tc.f)
			if len(cards) != len(tc.want) {
				t.Fatalf("cards = %v, want %v", keys(cards), tc.want)
			}
			for _, w := range tc.want {
				if _, ok := cards[w]; !ok {
					t.Fatalf("missing %q in %v", w, keys(cards))
				}
			}
			f := tc.f
			f.TenantID = "t"
			total, err := Count(context.Background(), db, f)
			if err != nil {
				t.Fatalf("Count: %v", err)
			}
			if total != tc.total {
				t.Fatalf("count = %d, want %d", total, tc.total)
			}
		})
	}
}

// TestTheNeverAiringFilterIsStaleDigestSafe: a card whose last airing is behind
// the query's now airs, but must not claim a next airing.
func TestTheNeverAiringFilterIsStaleDigestSafe(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)

	cards := cardsByTitle(t, db, Filter{Now: 60000})
	if got := cards["Show"].NextAiringAt; got != nil {
		t.Fatalf("next airing = %d, want none: every airing of it is in the past", *got)
	}
	if cards["Show"].Airings != 12 {
		t.Fatalf("airings = %d, want 12: the past airings still happened", cards["Show"].Airings)
	}
}

// TestTheOrderIsWhatTheSortAsksFor covers the four orders the screen offers.
func TestTheOrderIsWhatTheSortAsksFor(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)

	order := func(sort catalogsync.ListingSort) []string {
		t.Helper()
		cards, err := List(context.Background(), db, Filter{TenantID: "t", Sort: sort, Kind: KindAny, Limit: 50})
		if err != nil {
			t.Fatalf("List: %v", err)
		}
		out := make([]string, len(cards))
		for i, c := range cards {
			out[i] = c.Title
		}
		return out
	}

	if got := strings.Join(order(catalogsync.SortTitle), ","); got != "A Bumper,A Film,Show" {
		t.Errorf("title order = %s", got)
	}
	if got := strings.Join(order(catalogsync.SortDuration), ","); got != "A Film,Show,A Bumper" {
		t.Errorf("duration order = %s", got)
	}
	if got := strings.Join(order(catalogsync.SortAdded), ","); got != "A Film,Show,A Bumper" {
		t.Errorf("added order = %s", got)
	}
	if got := strings.Join(order(catalogsync.SortAirings), ","); got != "Show,A Film,A Bumper" {
		t.Errorf("airings order = %s", got)
	}
}

// TestPagingStopsAtTheLimit: the page is the page, and Count is the size of the
// whole filtered set (a window function on the page would read every card).
func TestPagingStopsAtTheLimit(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)

	cards, err := List(context.Background(), db, Filter{TenantID: "t", Kind: KindAny, Limit: 1, Offset: 1})
	if err != nil {
		t.Fatalf("List: %v", err)
	}
	if len(cards) != 1 || cards[0].Title != "A Film" {
		t.Fatalf("page = %v, want the second card only", cards)
	}
	total, err := Count(context.Background(), db, Filter{TenantID: "t", Kind: KindAny})
	if err != nil {
		t.Fatalf("Count: %v", err)
	}
	if total != 3 {
		t.Fatalf("total = %d, want 3", total)
	}
}

// TestTheCardItemsAreTheEpisodesInOrder: what a series card opens.
func TestTheCardItemsAreTheEpisodesInOrder(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)

	items, err := Items(context.Background(), db, "t", KindSeries, "show", 0)
	if err != nil {
		t.Fatalf("Items: %v", err)
	}
	if len(items) != 3 {
		t.Fatalf("items = %d, want the three episodes", len(items))
	}
	for i, item := range items {
		if item.EpisodeNumber == nil || *item.EpisodeNumber != int64(i+1) {
			t.Fatalf("item %d = %+v, want episode %d in order", i, item, i+1)
		}
	}
	if items[0].Airings != 8 {
		t.Errorf("episode 1 airings = %d, want 8", items[0].Airings)
	}
	if items[2].CoverURL != nil {
		t.Errorf("episode 3 has no art, but got a cover url")
	}

	// A movie card groups itself.
	movie, err := Items(context.Background(), db, "t", KindMovie, "mv1", 0)
	if err != nil {
		t.Fatalf("Items(movie): %v", err)
	}
	if len(movie) != 1 || movie[0].Title != "A Film" {
		t.Fatalf("movie card items = %+v", movie)
	}

	if _, err := Items(context.Background(), db, "t", "nonsense", "x", 0); err == nil {
		t.Fatal("Items accepted a kind that is not a card")
	}
}

// TestARefreshReplacesTheCards: the publication is a replacement, not an
// accumulation — a series that loses its last episode loses its card.
func TestARefreshReplacesTheCards(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)

	if err := db.Exec(context.Background(), `DELETE FROM catalog_item WHERE kind = 'movie'`); err != nil {
		t.Fatalf("delete the film: %v", err)
	}
	publish(t, db)

	cards := cardsByTitle(t, db, Filter{})
	if _, ok := cards["A Film"]; ok {
		t.Fatalf("the film still has a card after it left the catalogue: %v", keys(cards))
	}
}

// TestTheCardsAgreeWithTheCoverageDigest is the invariant between the two
// publications: a card airs exactly as much as its items do.
func TestTheCardsAgreeWithTheCoverageDigest(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)

	digestAirings := func() int {
		t.Helper()
		var rows []int64
		if err := db.Query(context.Background(), &rows,
			`SELECT COALESCE(SUM(airings), 0) FROM catalog_coverage
			 WHERE tenant_id = 't' AND catalog_item_id IN ('ep1', 'ep2', 'ep3')`); err != nil {
			t.Fatalf("read the digest: %v", err)
		}
		return int(rows[0])
	}
	if got, want := cardsByTitle(t, db, Filter{})["Show"].Airings, digestAirings(); got != want {
		t.Fatalf("card airings = %d, digest = %d", got, want)
	}

	// The materializer publishes the digest first and the cards second: after a
	// digest that recomputes to one airing (only ep1 has an entry in this fixture)
	// the card must follow it down, which it only does if the order is respected.
	if err := coverage.Refresh(context.Background(), db, "t", 0); err != nil {
		t.Fatalf("coverage.Refresh: %v", err)
	}
	publish(t, db)
	if got, want := cardsByTitle(t, db, Filter{})["Show"].Airings, digestAirings(); got != want {
		t.Fatalf("after a digest refresh the card airings = %d, want %d", got, want)
	}
}

func keys(m map[string]Card) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	return out
}

// TestTheEpisodeListReadsTheSeriesIndex pins the plan of the query a series card
// opens. Its first version matched the card's group key with a COALESCE
// expression, which cannot use the partial index on series_external_id: the plan
// scanned every episode of the tenant and sorted them (324 ms on a
// production-sized catalogue, against a probe).
func TestTheEpisodeListReadsTheSeriesIndex(t *testing.T) {
	db := libraryDB(t)
	publish(t, db)
	ctx := context.Background()

	// The query Items runs for a series with an external id, with its arguments
	// inlined, so the planner choice is the one production gets.
	const plan = `EXPLAIN QUERY PLAN
		SELECT c.id FROM catalog_item c
		LEFT JOIN catalog_coverage v ON v.tenant_id = c.tenant_id AND v.catalog_item_id = c.id
		WHERE c.tenant_id = 't' AND c.kind = 'episode' AND c.media_source_id = 'ms' AND c.series_external_id = 'show'
		ORDER BY c.season_number, c.episode_number, c.title`
	var rows []struct {
		Detail string
	}
	if err := db.Query(ctx, &rows, plan); err != nil {
		t.Fatalf("explain: %v", err)
	}
	steps := make([]string, len(rows))
	for i, r := range rows {
		steps[i] = r.Detail
	}
	joined := strings.Join(steps, "\n")
	if !strings.Contains(joined, "idx_catalog_item_series_ext") {
		t.Fatalf("the episode list does not read the series index:\n%s", joined)
	}
	if strings.Contains(joined, "SCAN c") {
		t.Fatalf("the episode list scans the catalogue:\n%s", joined)
	}
}
