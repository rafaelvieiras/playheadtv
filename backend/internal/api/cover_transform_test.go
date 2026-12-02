package api

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/imgproxy"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// posterJPEG is a source image with the shape a poster has, big enough that a
// downscale is a real downscale.
func posterJPEG(t *testing.T, width, height int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, width, height))
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			img.Set(x, y, color.RGBA{R: uint8(x % 256), G: uint8((x + y) % 256), B: 140, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 92}); err != nil {
		t.Fatalf("encode fixture: %v", err)
	}
	return buf.Bytes()
}

// pointSourceAt serves body for any image request the cover route makes, and gives
// the fixture's series the art tag the route follows.
func pointSourceAt(t *testing.T, db *storage.SQLite, body []byte) {
	t.Helper()
	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/jpeg")
		_, _ = w.Write(body)
	}))
	t.Cleanup(source.Close)

	ctx := context.Background()
	for _, stmt := range []string{
		`UPDATE media_source SET base_url = '` + source.URL + `' WHERE tenant_id = 'default'`,
		`UPDATE catalog_item SET series_image_primary_tag = 'stag' WHERE kind = 'episode'`,
		`UPDATE library_card SET cover_tag = 'stag', cover_external_id = 'office' WHERE kind = 'series'`,
	} {
		if err := db.Exec(ctx, stmt); err != nil {
			t.Fatalf("prepare the fixture: %v\n%s", err, stmt)
		}
	}
}

// TestTheListingSignsItsCoverURLs: an `<img src>` cannot carry the session header,
// so the URL the listing hands out has to work on its own (see imagesig.go).
func TestTheListingSignsItsCoverURLs(t *testing.T) {
	db, mux := libraryFixture(t)
	pointSourceAt(t, db, posterJPEG(t, 400, 600))

	rec := doRequest(t, mux, "GET", "/library?kind=series&limit=1", "")
	if rec.Code != http.StatusOK {
		t.Fatalf("list: %d %s", rec.Code, rec.Body.String())
	}
	var cards []struct {
		CoverURL *string `json:"cover_url"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &cards); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(cards) == 0 || cards[0].CoverURL == nil {
		t.Fatal("the first card has no cover URL")
	}
	cover := *cards[0].CoverURL
	if !strings.Contains(cover, "sig=") || !strings.Contains(cover, "exp=") {
		t.Fatalf("cover URL is not signed: %q", cover)
	}

	// Without the Authorization header: the signature is the credential.
	req := httptest.NewRequest(http.MethodGet, cover, nil)
	img := httptest.NewRecorder()
	mux.ServeHTTP(img, req)
	if img.Code != http.StatusOK {
		t.Fatalf("signed cover without a session: %d %s", img.Code, img.Body.String())
	}
	if img.Body.Len() == 0 {
		t.Fatal("the signed cover came back empty")
	}

	// The same signature on another path is not an API key.
	other := strings.Replace(cover, "/library/series/", "/library/movie/", 1)
	req = httptest.NewRequest(http.MethodGet, other, nil)
	img = httptest.NewRecorder()
	mux.ServeHTTP(img, req)
	if img.Code != http.StatusUnauthorized {
		t.Fatalf("signature reused on another path: %d, want 401", img.Code)
	}

	// And an edited signature is no signature.
	req = httptest.NewRequest(http.MethodGet, strings.Replace(cover, "sig=", "sig=00", 1), nil)
	img = httptest.NewRecorder()
	mux.ServeHTTP(img, req)
	if img.Code != http.StatusUnauthorized {
		t.Fatalf("tampered signature: %d, want 401", img.Code)
	}
}

// TestAnExpiredSignatureIsRefused keeps the window honest.
func TestAnExpiredSignatureIsRefused(t *testing.T) {
	_, mux := libraryFixture(t)

	stale := SignImageURL("/library/series/office/cover", time.Now().Add(-2*imageSigTTL))
	req := httptest.NewRequest(http.MethodGet, stale, nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expired signature: %d, want 401", rec.Code)
	}
}

// TestTheCoverIsRenderedAsWebP covers the whole path a browser takes: a signed URL,
// ?w=, an Accept that takes WebP, and bytes that come back smaller.
func TestTheCoverIsRenderedAsWebP(t *testing.T) {
	cache, err := imgproxy.Open(t.TempDir(), 8<<20)
	if err != nil {
		t.Fatalf("open the transform cache: %v", err)
	}
	UseImageCache(cache)
	t.Cleanup(func() { UseImageCache(nil) })

	db, mux := libraryFixture(t)
	source := posterJPEG(t, 600, 900)
	pointSourceAt(t, db, source)

	path := SignImageURL("/library/series/office/cover?tag=stag", time.Now()) + "&w=200"
	req := httptest.NewRequest(http.MethodGet, path, nil)
	req.Header.Set("Accept", "image/avif,image/webp,*/*")
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); ct != "image/webp" {
		t.Fatalf("content type = %q, want image/webp", ct)
	}
	if got := rec.Header().Get("X-Cover-Width"); got != "200" {
		t.Fatalf("X-Cover-Width = %q, want 200", got)
	}
	if rec.Body.Len() >= len(source) {
		t.Fatalf("variant (%d bytes) is not smaller than the source (%d bytes)", rec.Body.Len(), len(source))
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(rec.Body.Bytes()))
	if err != nil {
		t.Fatalf("decode the variant: %v", err)
	}
	if format != "webp" || cfg.Width != 200 {
		t.Fatalf("variant = %s %dpx, want webp 200px", format, cfg.Width)
	}

	// The second request is answered from the disk cache, not the encoder.
	volt := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodGet, path, nil)
	req2.Header.Set("Accept", "image/webp")
	mux.ServeHTTP(volt, req2)
	if got := volt.Header().Get("X-Cover-Cache"); got != "hit" {
		t.Fatalf("second render cache = %q, want hit", got)
	}
	// A warm in-memory cache still owes the client the width it asked for: this is
	// where the source bytes used to leak through, because the memory hit answered
	// before the proxy was ever consulted.
	if got := volt.Header().Get("Content-Type"); got != "image/webp" {
		t.Fatalf("second render content type = %q, want image/webp", got)
	}
	if cfg, format, err := image.DecodeConfig(bytes.NewReader(volt.Body.Bytes())); err != nil || format != "webp" || cfg.Width != 200 {
		t.Fatalf("second render = %s %dpx (%v), want webp 200px", format, cfg.Width, err)
	}

	// And a different width asked for after the memory hit is rendered, not skipped.
	wider := httptest.NewRecorder()
	reqWide := httptest.NewRequest(http.MethodGet, strings.Replace(path, "w=200", "w=300", 1), nil)
	reqWide.Header.Set("Accept", "image/webp")
	mux.ServeHTTP(wider, reqWide)
	if got := wider.Header().Get("X-Cover-Width"); got != "300" {
		t.Fatalf("X-Cover-Width = %q, want 300", got)
	}
	if cfg, format, err := image.DecodeConfig(bytes.NewReader(wider.Body.Bytes())); err != nil || format != "webp" || cfg.Width != 300 {
		t.Fatalf("wider render = %s %dpx (%v), want webp 300px", format, cfg.Width, err)
	}
}

// TestAClientWithoutWebPKeepsTheSourceBytes: re-encoding a JPEG the source already
// optimised would make it bigger, so the proxy only transforms on request.
func TestAClientWithoutWebPKeepsTheSourceBytes(t *testing.T) {
	cache, err := imgproxy.Open(t.TempDir(), 8<<20)
	if err != nil {
		t.Fatalf("open the transform cache: %v", err)
	}
	UseImageCache(cache)
	t.Cleanup(func() { UseImageCache(nil) })

	db, mux := libraryFixture(t)
	source := posterJPEG(t, 600, 900)
	pointSourceAt(t, db, source)

	path := SignImageURL("/library/series/office/cover?tag=stag", time.Now()) + "&w=200"
	req := httptest.NewRequest(http.MethodGet, path, nil)
	req.Header.Set("Accept", "image/jpeg")
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d", rec.Code)
	}
	if ct := rec.Header().Get("Content-Type"); ct != "image/jpeg" {
		t.Fatalf("content type = %q, want the source's image/jpeg", ct)
	}
	if !bytes.Equal(rec.Body.Bytes(), source) {
		t.Fatal("the bytes are not the source's own")
	}
}
