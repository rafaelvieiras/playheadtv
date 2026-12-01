package api

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
	"github.com/rafaelvieiras/playheadtv/backend/internal/series"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// coverageFixture is a small catalogue with a materialised window in front of it:
//
//	The Matrix            movie     airs three times, on two channels
//	Matrix Reloaded       movie     airs once
//	Office, The S01E01    episode   airs twice, genre "Comedy"
//	Office, The S01E02    episode   never airs
//	Anime Show S01E01     episode   airs once, genre "Anime"
//	Silent Film           movie     never airs
//
// The seed is written directly instead of through the materializer so that the
// counts below are the fixture's, not a scheduling decision's.
func coverageFixture(t *testing.T) (*storage.SQLite, *http.ServeMux) {
	t.Helper()
	db, mux := newTestDB(t)
	ctx := context.Background()

	rec := doRequest(t, mux, "POST", "/media-sources", `{"type":"local_folder","name":"NAS"}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create media source: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var ms struct {
		ID string `json:"id"`
	}
	json.Unmarshal(rec.Body.Bytes(), &ms)

	body := `{"items": [
		{"external_id":"mv1","kind":"movie","title":"The Matrix","duration_ms":8000000,"genres":"Action, Science Fiction"},
		{"external_id":"mv2","kind":"movie","title":"Matrix Reloaded","duration_ms":8200000,"genres":"Action"},
		{"external_id":"mv3","kind":"movie","title":"Silent Film","duration_ms":4000000},
		{"external_id":"ep1","kind":"episode","title":"The Office S01E01","series_title":"The Office","series_external_id":"office","duration_ms":1300000,"genres":"Comedy"},
		{"external_id":"ep2","kind":"episode","title":"The Office S01E02","series_title":"The Office","series_external_id":"office","duration_ms":1400000,"genres":"Comedy"},
		{"external_id":"an1","kind":"episode","title":"Anime Show S01E01","series_title":"Anime Show","series_external_id":"anime","duration_ms":1500000,"genres":"Anime"}
	]}`
	if rec = doRequest(t, mux, "POST", "/media-sources/"+ms.ID+"/catalog-sync", body); rec.Code != http.StatusOK {
		t.Fatalf("catalog-sync: status = %d, body = %s", rec.Code, rec.Body.String())
	}

	// The window: what actually airs, in the future so next_airing_at is set.
	now := time.Now().UnixMilli()
	hour := int64(3600_000)
	for _, q := range []string{
		`INSERT INTO channel (id, tenant_id, name, number, created_at, updated_at) VALUES ('ch1', 'default', 'One', 1, 1, 1)`,
		`INSERT INTO channel (id, tenant_id, name, number, created_at, updated_at) VALUES ('ch2', 'default', 'Two', 2, 1, 1)`,
	} {
		if err := db.Exec(ctx, q); err != nil {
			t.Fatalf("seed channel: %v", err)
		}
	}
	airings := []struct {
		id, channel, externalID string
		start                   int64
	}{
		{"a1", "ch1", "mv1", now + hour},
		{"a2", "ch2", "mv1", now + 2*hour},
		{"a3", "ch1", "mv1", now + 3*hour},
		{"a4", "ch2", "mv2", now + 4*hour},
		{"a5", "ch1", "ep1", now + 5*hour},
		{"a6", "ch2", "ep1", now + 6*hour},
		{"a7", "ch1", "an1", now + 7*hour},
	}
	for _, a := range airings {
		if err := db.Exec(ctx, `INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at, generated_at)
			SELECT ?, 'default', ?, 'program', id, ?, ?, ? FROM catalog_item WHERE tenant_id = 'default' AND external_id = ?`,
			a.id, a.channel, a.start, a.start+600_000, now, a.externalID); err != nil {
			t.Fatalf("seed airing %s: %v", a.id, err)
		}
	}
	// The listings read the digest a materialization publishes, so the fixture
	// publishes it the same way.
	if err := coverage.Refresh(ctx, db, "default", now); err != nil {
		t.Fatalf("refresh coverage: %v", err)
	}
	return db, mux
}

func mustItems(t *testing.T, mux *http.ServeMux, path string) ([]catalogsync.ItemWithAirings, *http.Response) {
	t.Helper()
	rec := doRequest(t, mux, "GET", path, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("%s: status = %d, body = %s", path, rec.Code, rec.Body.String())
	}
	var items []catalogsync.ItemWithAirings
	if err := json.Unmarshal(rec.Body.Bytes(), &items); err != nil {
		t.Fatalf("%s: decode: %v", path, err)
	}
	return items, rec.Result()
}

func mustSeries(t *testing.T, mux *http.ServeMux, path string) ([]series.Summary, *http.Response) {
	t.Helper()
	rec := doRequest(t, mux, "GET", path, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("%s: status = %d, body = %s", path, rec.Code, rec.Body.String())
	}
	var out []series.Summary
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("%s: decode: %v", path, err)
	}
	return out, rec.Result()
}

// TestCatalogItemsAiringFilter is the question the issue says the operator could
// not answer: what of the catalogue never airs (issue #142).
func TestCatalogItemsAiringFilter(t *testing.T) {
	_, mux := coverageFixture(t)

	never, _ := mustItems(t, mux, "/catalog-items?airing=never")
	titles := map[string]bool{}
	for _, it := range never {
		titles[it.Title] = true
		if it.Airings != 0 || it.NextAiringAt != nil {
			t.Errorf("%s never airs but reports airings=%d next=%v", it.Title, it.Airings, it.NextAiringAt)
		}
	}
	if len(never) != 2 || !titles["Silent Film"] || !titles["The Office S01E02"] {
		t.Fatalf("airing=never = %v, want Silent Film and The Office S01E02", titles)
	}

	airs, _ := mustItems(t, mux, "/catalog-items?airing=airs")
	if len(airs) != 4 {
		t.Fatalf("airing=airs = %d items, want 4", len(airs))
	}

	all, _ := mustItems(t, mux, "/catalog-items?airing=any")
	if len(all) != 6 {
		t.Fatalf("airing=any = %d items, want the whole catalogue (6)", len(all))
	}
}

// TestCatalogItemsAiringSummary: a row has to be readable without a second call,
// so it carries how often and when the item airs.
func TestCatalogItemsAiringSummary(t *testing.T) {
	_, mux := coverageFixture(t)

	items, res := mustItems(t, mux, "/catalog-items?q=matrix%20reloaded")
	if len(items) != 1 {
		t.Fatalf("got %d items, want 1", len(items))
	}
	if items[0].Airings != 1 {
		t.Errorf("airings = %d, want 1", items[0].Airings)
	}
	if items[0].NextAiringAt == nil {
		t.Fatal("next_airing_at is empty for an item that airs")
	}
	if got := res.Header.Get("X-Total-Count"); got != "1" {
		t.Errorf("X-Total-Count = %q, want 1", got)
	}

	// The total is the filtered set, not the page.
	_, res = mustItems(t, mux, "/catalog-items?limit=2")
	if got := res.Header.Get("X-Total-Count"); got != "6" {
		t.Errorf("X-Total-Count with limit=2 = %q, want the whole catalogue (6)", got)
	}
}

// TestCatalogItemsFilters covers the other filters of the listing: genre matches
// one whole genre, series_external_id selects a series' episodes, and an unknown
// airing or sort is a client error rather than a silently ignored filter.
func TestCatalogItemsFilters(t *testing.T) {
	_, mux := coverageFixture(t)

	comedy, _ := mustItems(t, mux, "/catalog-items?genre=comedy")
	if len(comedy) != 2 {
		t.Fatalf("genre=comedy = %d items, want the two Office episodes", len(comedy))
	}

	comedy, _ = mustItems(t, mux, "/catalog-items?genre=Comedy%2C%20Action")
	if len(comedy) != 0 {
		t.Fatalf("genre matched a substring of the column: %d items", len(comedy))
	}

	anime, _ := mustItems(t, mux, "/catalog-items?genre=Ani")
	if len(anime) != 0 {
		t.Fatalf("genre=Ani matched %d items, want none (a genre must match whole)", len(anime))
	}

	office, _ := mustItems(t, mux, "/catalog-items?series_external_id=office")
	if len(office) != 2 {
		t.Fatalf("series_external_id=office = %d items, want 2", len(office))
	}

	for _, path := range []string{"/catalog-items?airing=sometimes", "/catalog-items?sort=random"} {
		if rec := doRequest(t, mux, "GET", path, ""); rec.Code != http.StatusBadRequest {
			t.Fatalf("%s: status = %d, want 400", path, rec.Code)
		}
	}
}

// TestCatalogItemsSortByAirings: the order the operator asks for when looking for
// what fills the guide and what does not.
func TestCatalogItemsSortByAirings(t *testing.T) {
	_, mux := coverageFixture(t)

	items, _ := mustItems(t, mux, "/catalog-items?sort=airings&limit=3")
	if len(items) != 3 {
		t.Fatalf("got %d items, want 3", len(items))
	}
	if items[0].Title != "The Matrix" || items[0].Airings != 3 {
		t.Fatalf("first by airings = %s (%d airings), want The Matrix (3)", items[0].Title, items[0].Airings)
	}
	for i := 1; i < len(items); i++ {
		if items[i-1].Airings < items[i].Airings {
			t.Fatalf("sort=airings is not descending: %d then %d", items[i-1].Airings, items[i].Airings)
		}
	}

	added, _ := mustItems(t, mux, "/catalog-items?sort=added")
	if len(added) != 6 {
		t.Fatalf("sort=added returned %d items, want the whole catalogue", len(added))
	}
}

// TestSeriesCoverageRollup is phase 1's per-series answer: how many episodes the
// source holds, how many of them the guide shows, and where.
func TestSeriesCoverageRollup(t *testing.T) {
	_, mux := coverageFixture(t)

	all, res := mustSeries(t, mux, "/series")
	if len(all) != 2 {
		t.Fatalf("/series = %d series, want 2", len(all))
	}
	if got := res.Header.Get("X-Total-Count"); got != "2" {
		t.Errorf("X-Total-Count = %q, want 2", got)
	}

	office := all[0]
	if office.SeriesTitle != "Anime Show" {
		// Ordered by title: Anime Show, then The Office.
		t.Fatalf("first series = %q, want Anime Show", office.SeriesTitle)
	}
	if office.EpisodeCount != 1 || office.EpisodesAiring != 1 || office.Airings != 1 {
		t.Errorf("Anime Show = %d episodes, %d airing, %d airings; want 1/1/1",
			office.EpisodeCount, office.EpisodesAiring, office.Airings)
	}
	if office.Channels != 1 || office.NextAiringAt == nil {
		t.Errorf("Anime Show reaches %d channels with next=%v, want 1 and a date", office.Channels, office.NextAiringAt)
	}

	office = all[1]
	if office.SeriesTitle != "The Office" {
		t.Fatalf("second series = %q, want The Office", office.SeriesTitle)
	}
	if office.EpisodeCount != 2 || office.EpisodesAiring != 1 || office.Airings != 2 {
		t.Errorf("The Office = %d episodes, %d airing, %d airings; want 2/1/2",
			office.EpisodeCount, office.EpisodesAiring, office.Airings)
	}
	if office.Channels != 2 {
		t.Errorf("The Office reaches %d channels, want 2", office.Channels)
	}
}

// TestSeriesCoverageFilters: the series listing takes the catalogue's filters,
// and its airing filter is a property of the group (a series airs when any of its
// episodes does).
func TestSeriesCoverageFilters(t *testing.T) {
	_, mux := coverageFixture(t)

	never, _ := mustSeries(t, mux, "/series?airing=never")
	if len(never) != 0 {
		t.Fatalf("airing=never = %d series, want none: both series have an episode airing", len(never))
	}

	airs, _ := mustSeries(t, mux, "/series?airing=airs")
	if len(airs) != 2 {
		t.Fatalf("airing=airs = %d series, want 2", len(airs))
	}

	office, _ := mustSeries(t, mux, "/series?q=office")
	if len(office) != 1 || office[0].SeriesTitle != "The Office" {
		t.Fatalf("q=office = %+v, want The Office alone", office)
	}

	if rec := doRequest(t, mux, "GET", "/series?airing=sometimes", ""); rec.Code != http.StatusBadRequest {
		t.Fatalf("airing=sometimes: status = %d, want 400", rec.Code)
	}
}
