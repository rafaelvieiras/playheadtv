package api

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
	"github.com/rafaelvieiras/playheadtv/backend/internal/library"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// libraryFixture is a tenant with a series of three episodes (series art on
// every episode), a film, and the coverage digests, published into cards.
func libraryFixture(t *testing.T) (*storage.SQLite, *http.ServeMux) {
	t.Helper()
	db, mux := newTestDB(t)
	ctx := context.Background()

	// A Jellyfin source: the cards need somewhere to fetch art from.
	rec := doRequest(t, mux, "POST", "/media-sources",
		`{"type":"jellyfin","name":"Source","base_url":"http://source:8096","credential":"key"}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create media source: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var ms struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &ms); err != nil {
		t.Fatal(err)
	}

	body := `{"items": [
		{"external_id":"ep1","kind":"episode","title":"The Office S01E01","series_title":"The Office","series_external_id":"office","duration_ms":1300000,"genres":"Comedy"},
		{"external_id":"ep2","kind":"episode","title":"The Office S01E02","series_title":"The Office","series_external_id":"office","duration_ms":1400000,"genres":"Comedy"},
		{"external_id":"ep3","kind":"episode","title":"The Office S01E03","series_title":"The Office","series_external_id":"office","duration_ms":1500000,"genres":"Comedy"},
		{"external_id":"mv1","kind":"movie","title":"The Matrix","duration_ms":8000000,"genres":"Action, Science Fiction"}
	]}`
	if rec = doRequest(t, mux, "POST", "/media-sources/"+ms.ID+"/catalog-sync", body); rec.Code != http.StatusOK {
		t.Fatalf("catalog-sync: status = %d, body = %s", rec.Code, rec.Body.String())
	}

	now := time.Now().UnixMilli()
	hour := int64(3600_000)
	for _, q := range []string{
		`INSERT INTO channel (id, tenant_id, name, number, created_at, updated_at) VALUES ('ch1', 'default', 'One', 1, 1, 1)`,
	} {
		if err := db.Exec(ctx, q); err != nil {
			t.Fatalf("seed channel: %v", err)
		}
	}
	airings := []struct {
		id, externalID string
		start          int64
	}{
		{"e1", "ep1", now + hour},
		{"e2", "ep1", now + 2*hour},
		{"e3", "ep2", now + 3*hour},
	}
	for _, a := range airings {
		if err := db.Exec(ctx,
			`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at, generated_at)
			 SELECT ?, 'default', 'ch1', 'program', id, ?, ?, 1 FROM catalog_item WHERE external_id = ? AND tenant_id = 'default'`,
			a.id, a.start, a.start+1_300_000, a.externalID); err != nil {
			t.Fatalf("seed airing: %v", err)
		}
	}

	// The publication the materializer runs at the end of a run: digests first,
	// then the cards.
	if err := coverage.Refresh(ctx, db, "default", now); err != nil {
		t.Fatalf("refresh coverage: %v", err)
	}
	if err := library.Refresh(ctx, db, "default", now); err != nil {
		t.Fatalf("refresh library: %v", err)
	}
	return db, mux
}

// TestLibraryListsSeriesOnceAndMoviesOnce is what the screen asks for: one card
// per series, one per film, and no episode listed on its own.
func TestLibraryListsSeriesOnceAndMoviesOnce(t *testing.T) {
	_, mux := libraryFixture(t)

	rec := doRequest(t, mux, "GET", "/library", "")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("X-Total-Count"); got != "2" {
		t.Errorf("X-Total-Count = %q, want 2 (a series and a film)", got)
	}
	var cards []library.Card
	if err := json.Unmarshal(rec.Body.Bytes(), &cards); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(cards) != 2 {
		t.Fatalf("cards = %+v, want two", cards)
	}
	series := library.Card{}
	for _, c := range cards {
		if c.Title == "The Office" {
			series = c
		}
	}
	if series.Kind != library.KindSeries || series.EpisodeCount != 3 {
		t.Fatalf("series card = %+v, want the series with three episodes", series)
	}
	if series.Airings != 3 || series.Channels != 1 {
		t.Errorf("series airings/channels = %d/%d, want 3/1", series.Airings, series.Channels)
	}
	if series.SeriesExternalID == nil || *series.SeriesExternalID != "office" {
		t.Errorf("series_external_id = %v, want office", series.SeriesExternalID)
	}
}

// TestLibraryCardItems is what a series card opens.
func TestLibraryCardItems(t *testing.T) {
	_, mux := libraryFixture(t)

	rec := doRequest(t, mux, "GET", "/library/series/office/items", "")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var items []library.CardItem
	if err := json.Unmarshal(rec.Body.Bytes(), &items); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(items) != 3 {
		t.Fatalf("items = %+v, want the three episodes", items)
	}
	if items[0].Title != "The Office S01E01" || items[0].Airings != 2 {
		t.Errorf("first item = %+v, want episode 1 with two airings", items[0])
	}

	if rec := doRequest(t, mux, "GET", "/library/series/nope/items", ""); rec.Code != http.StatusNotFound {
		t.Errorf("unknown series status = %d, want 404", rec.Code)
	}
}

// TestLibraryFiltersReachTheEndpoint: the query string is the screen's filter
// bar, and a bad value is a 400 that says what it accepts.
func TestLibraryFiltersReachTheEndpoint(t *testing.T) {
	_, mux := libraryFixture(t)

	cases := []struct {
		query string
		total string
	}{
		{"?kind=series", "1"},
		{"?kind=movie", "1"},
		{"?q=office", "1"},
		{"?q=matrix%20reloaded", "0"},
		{"?airing=never", "1"},
		{"?airing=airs", "1"},
		{"?genre=Action", "1"},
		{"?sort=airings", "2"},
	}
	for _, tc := range cases {
		t.Run(tc.query, func(t *testing.T) {
			rec := doRequest(t, mux, "GET", "/library"+tc.query, "")
			if rec.Code != http.StatusOK {
				t.Fatalf("status = %d, body = %s", rec.Code, rec.Body.String())
			}
			if got := rec.Header().Get("X-Total-Count"); got != tc.total {
				t.Errorf("X-Total-Count = %q, want %q", got, tc.total)
			}
		})
	}

	if rec := doRequest(t, mux, "GET", "/library?kind=podcast", ""); rec.Code != http.StatusBadRequest {
		t.Errorf("bad kind status = %d, want 400", rec.Code)
	}
	if rec := doRequest(t, mux, "GET", "/library?sort=random", ""); rec.Code != http.StatusBadRequest {
		t.Errorf("bad sort status = %d, want 400", rec.Code)
	}
}

// TestLibraryCoverIsProxiedFromTheSource: the API key stays in the backend, the
// bytes come back cacheable, and the second request does not touch the source.
func TestLibraryCoverIsProxiedFromTheSource(t *testing.T) {
	db, mux := libraryFixture(t)
	imageCacheReset()

	var hits int32
	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		if got := r.Header.Get("Authorization"); got != `MediaBrowser Token="key"` {
			t.Errorf("source auth header = %q, want the decrypted credential", got)
		}
		if r.URL.Path != "/Items/office/Images/Primary" {
			t.Errorf("source path = %q, want the series image", r.URL.Path)
		}
		if r.URL.Query().Get("tag") == "" {
			t.Error("the request carries no image tag")
		}
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write([]byte("poster-bytes"))
	}))
	defer source.Close()

	// Point the source at the test server and give the series art.
	if err := db.Exec(context.Background(),
		`UPDATE media_source SET base_url = ? WHERE tenant_id = 'default'`, source.URL); err != nil {
		t.Fatalf("point the source: %v", err)
	}
	if err := db.Exec(context.Background(),
		`UPDATE catalog_item SET series_image_primary_tag = 'stag' WHERE kind = 'episode'`); err != nil {
		t.Fatalf("give the series art: %v", err)
	}
	if err := db.Exec(context.Background(),
		`UPDATE library_card SET cover_tag = 'stag', cover_external_id = 'office' WHERE kind = 'series'`); err != nil {
		t.Fatalf("update the card: %v", err)
	}

	rec := doRequest(t, mux, "GET", "/library/series/office/cover?tag=stag", "")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if rec.Body.String() != "poster-bytes" {
		t.Errorf("body = %q, want the source's bytes", rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); ct != "image/png" {
		t.Errorf("content type = %q, want the source's", ct)
	}
	if cc := rec.Header().Get("Cache-Control"); cc != imageCacheControl {
		t.Errorf("cache control = %q, want %q", cc, imageCacheControl)
	}
	if got := rec.Header().Get("X-Cover-Cache"); got != "miss" {
		t.Errorf("first response cache = %q, want miss", got)
	}

	// The second request is answered from memory.
	rec = doRequest(t, mux, "GET", "/library/series/office/cover?tag=stag", "")
	if got := rec.Header().Get("X-Cover-Cache"); got != "hit" {
		t.Errorf("second response cache = %q, want hit", got)
	}
	if n := atomic.LoadInt32(&hits); n != 1 {
		t.Errorf("source hits = %d, want 1: the cache must answer the second request", n)
	}
}

// TestLibraryCoverSaysWhyItCannot: a card with no art, an unknown card and a
// source with no HTTP surface are three different answers, and none of them is a
// 500.
func TestLibraryCoverSaysWhyItCannot(t *testing.T) {
	db, mux := libraryFixture(t)
	imageCacheReset()

	if err := db.Exec(context.Background(),
		`UPDATE library_card SET cover_tag = NULL, cover_external_id = NULL WHERE kind = 'movie'`); err != nil {
		t.Fatalf("clear the film's art: %v", err)
	}
	if rec := doRequest(t, mux, "GET", "/library/movie/"+movieID(t, db)+"/cover", ""); rec.Code != http.StatusNotFound {
		t.Errorf("card with no art = %d, want 404", rec.Code)
	}
	if rec := doRequest(t, mux, "GET", "/library/movie/nope/cover", ""); rec.Code != http.StatusNotFound {
		t.Errorf("unknown card = %d, want 404", rec.Code)
	}

	// A local-folder source has nothing to fetch from.
	if err := db.Exec(context.Background(),
		`UPDATE media_source SET type = 'local_folder', base_url = NULL WHERE tenant_id = 'default'`); err != nil {
		t.Fatalf("make the source local: %v", err)
	}
	if err := db.Exec(context.Background(),
		`UPDATE library_card SET cover_tag = 'stag', cover_external_id = 'office' WHERE kind = 'series'`); err != nil {
		t.Fatalf("restore the series art: %v", err)
	}
	if rec := doRequest(t, mux, "GET", "/library/series/office/cover", ""); rec.Code != http.StatusNotFound {
		t.Errorf("local source = %d, want 404", rec.Code)
	}
}

// TestCatalogItemCoverServesAnEpisodeThumbnail is the same proxy for one item:
// the episode list inside a series card shows a still per episode.
func TestCatalogItemCoverServesAnEpisodeThumbnail(t *testing.T) {
	db, mux := libraryFixture(t)
	imageCacheReset()

	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if got := r.URL.Path; got != "/Items/ep1/Images/Primary" {
			t.Errorf("source path = %q, want the episode's own image", got)
		}
		w.Header().Set("Content-Type", "image/jpeg")
		_, _ = w.Write([]byte("thumb"))
	}))
	defer source.Close()

	if err := db.Exec(context.Background(),
		`UPDATE media_source SET base_url = ? WHERE tenant_id = 'default'`, source.URL); err != nil {
		t.Fatalf("point the source: %v", err)
	}
	if err := db.Exec(context.Background(),
		`UPDATE catalog_item SET image_primary_tag = 'thumb-tag' WHERE external_id = 'ep1'`); err != nil {
		t.Fatalf("give the episode art: %v", err)
	}

	rec := doRequest(t, mux, "GET", "/catalog-items/"+itemIDByExternalID(t, db, "ep1")+"/cover?tag=thumb-tag", "")
	if rec.Code != http.StatusOK || rec.Body.String() != "thumb" {
		t.Fatalf("status = %d, body = %q", rec.Code, rec.Body.String())
	}

	// An item the source never gave art is a 404, not an empty image.
	if err := db.Exec(context.Background(),
		`UPDATE catalog_item SET image_primary_tag = NULL WHERE external_id = 'ep2'`); err != nil {
		t.Fatalf("clear the episode art: %v", err)
	}
	if rec := doRequest(t, mux, "GET", "/catalog-items/"+itemIDByExternalID(t, db, "ep2")+"/cover", ""); rec.Code != http.StatusNotFound {
		t.Errorf("item with no art = %d, want 404", rec.Code)
	}
}

// TestTheCoverCacheIsBounded: the cache is a memory bound, so it must not grow
// without limit while someone scrolls a 15,000 item library.
func TestTheCoverCacheIsBounded(t *testing.T) {
	imageCacheReset()
	for i := 0; i < imageCacheEntries+50; i++ {
		imageCachePut(string(rune('a'+i%26))+string(rune(i)), cachedImage{body: []byte("x"), contentType: "image/png"})
	}
	if got := len(imageCache.entries); got > imageCacheEntries {
		t.Fatalf("cached entries = %d, want at most %d", got, imageCacheEntries)
	}
}

// movieID is the id of the film in the fixture.
func movieID(t *testing.T, db interface {
	Query(context.Context, any, string, ...any) error
}) string {
	t.Helper()
	var ids []string
	if err := db.Query(context.Background(), &ids,
		"SELECT id FROM catalog_item WHERE tenant_id = 'default' AND external_id = 'mv1'"); err != nil {
		t.Fatalf("look up the film: %v", err)
	}
	return ids[0]
}
