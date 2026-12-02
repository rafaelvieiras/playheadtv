// The library screen (issue #153): one card per series, per movie and per other
// item, plus the art the cards show.
//
// The cards come from library_card, which the materialization publishes (see
// internal/library): grouping the episodes of a series per request costs about
// half a second of disk, and this is the screen the operator opens first. The
// art comes straight from the media source, proxied here because the source's
// API key must never reach a browser.
package api

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/crypto"
	"github.com/rafaelvieiras/playheadtv/backend/internal/imgproxy"
	"github.com/rafaelvieiras/playheadtv/backend/internal/library"
	"github.com/rafaelvieiras/playheadtv/backend/internal/logging"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

const (
	defaultLibraryLimit = 60
	maxLibraryLimit     = 200
	// imgproxyMaxWidth mirrors internal/imgproxy's ceiling so a request is clamped
	// before it costs a decode.
	imgproxyMaxWidth = imgproxy.MaxWidth
)

// volumeCoverCache renders cover variants onto disk. It is nil until the server
// installs one (UseImageCache), which is why every use of it is guarded: a test
// that does not care about image transforms serves the source bytes.
var volumeCoverCache *imgproxy.Cache

// UseImageCache installs the disk-backed cover transform cache. The server calls
// this once at startup; nothing else may.
func UseImageCache(c *imgproxy.Cache) { volumeCoverCache = c }

func registerLibrary(mux Router, db storage.DB, encKey [32]byte) {
	mux.HandleFunc("GET /library", listLibraryCards(db))
	mux.HandleFunc("GET /library/{kind}/{group_key}/items", listLibraryCardItems(db))
	mux.HandleFunc("GET /library/{kind}/{group_key}/cover", serveLibraryCardCover(db, encKey))
}

func listLibraryCards(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()

		limit, offset, ok := parsePageWithin(w, q, defaultLibraryLimit, maxLibraryLimit)
		if !ok {
			return
		}

		filter := library.Filter{
			TenantID:      DefaultTenantID,
			Query:         q.Get("q"),
			Kind:          q.Get("kind"),
			MediaSourceID: q.Get("media_source_id"),
			Genre:         q.Get("genre"),
			Airing:        catalogsync.AiringFilter(q.Get("airing")),
			Sort:          catalogsync.ListingSort(q.Get("sort")),
			Limit:         limit,
			Offset:        offset,
			Now:           time.Now().UnixMilli(),
		}
		if err := filter.Valid(); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}

		// The size of the filtered set is its own statement: a COUNT(*) OVER () on
		// the page would force it to read every card before returning the first
		// rows (issue #142 measured that at 687 ms against 7 ms).
		total, err := library.Count(r.Context(), db, filter)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "count library cards: "+err.Error())
			return
		}
		w.Header().Set("X-Total-Count", strconv.FormatInt(total, 10))

		cards, err := library.List(r.Context(), db, filter)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "list library cards: "+err.Error())
			return
		}
		// The body is the array, like every other listing in this API; the size of
		// the set travels in X-Total-Count.
		signCoverURLs(cards, time.Now())
		writeJSON(w, http.StatusOK, cards)
	}
}

func listLibraryCardItems(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		kind := r.PathValue("kind")
		groupKey := r.PathValue("group_key")

		items, err := library.Items(r.Context(), db, DefaultTenantID, kind, groupKey, time.Now().UnixMilli())
		if errors.Is(err, library.ErrNoCard) {
			writeError(w, http.StatusNotFound, "no such card")
			return
		}
		if err != nil {
			writeError(w, http.StatusInternalServerError, "list the card's items: "+err.Error())
			return
		}
		signItemCoverURLs(items, time.Now())
		writeJSON(w, http.StatusOK, items)
	}
}

// signItemCoverURLs is the same for the episodes inside a card.
func signItemCoverURLs(items []library.CardItem, now time.Time) {
	for i := range items {
		if items[i].CoverURL == nil {
			continue
		}
		signed := SignImageURL(*items[i].CoverURL, now)
		items[i].CoverURL = &signed
	}
}

// signCoverURLs rewrites each card's cover URL with a signature, so the browser can
// load the art with an `<img srcset>` instead of fetching it through JavaScript
// (see imagesig.go for why).
func signCoverURLs(cards []library.Card, now time.Time) {
	for i := range cards {
		if cards[i].CoverURL == nil {
			continue
		}
		signed := SignImageURL(*cards[i].CoverURL, now)
		cards[i].CoverURL = &signed
	}
}

// serveLibraryCardCover proxies one card's art from its media source.
//
// The backend is a proxy and not a mirror: the source's API key stays here (a
// browser cannot hold it), and the bytes are cached in memory for the life of the
// process, because a grid asks for sixty posters at once and the source would
// otherwise be hit on every scroll. The response is cacheable by the browser for
// a day; a poster that changes at the source changes its tag, and the card's
// cover URL carries the tag.
func serveLibraryCardCover(db storage.DB, encKey [32]byte) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		cover, err := library.LoadCover(r.Context(), db, DefaultTenantID, r.PathValue("kind"), r.PathValue("group_key"))
		switch {
		case errors.Is(err, library.ErrNoCard):
			writeError(w, http.StatusNotFound, "no such card")
			return
		case errors.Is(err, library.ErrNoArt):
			writeError(w, http.StatusNotFound, "the source holds no art for it")
			return
		case err != nil:
			writeError(w, http.StatusInternalServerError, "resolve the card's art: "+err.Error())
			return
		}
		serveSourceImage(w, r, db, encKey, cover)
	}
}

// serveSourceImage fetches one image from the media source and streams it back.
func serveSourceImage(w http.ResponseWriter, r *http.Request, db storage.DB, encKey [32]byte, cover library.Cover) {
	var row struct {
		Type             string
		BaseURL          *string
		CredentialCipher []byte
	}
	err := db.Query(r.Context(), &row,
		`SELECT type, base_url, credential_cipher FROM media_source WHERE id = ? AND tenant_id = ?`,
		cover.MediaSourceID, DefaultTenantID)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusNotFound, "the media source is gone")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "read the media source: "+err.Error())
		return
	}
	if row.BaseURL == nil || *row.BaseURL == "" || row.Type != "jellyfin" {
		// A plugin or local-folder source has no HTTP surface to fetch art from.
		writeError(w, http.StatusNotFound, "the media source serves no art")
		return
	}

	key := cover.MediaSourceID + "/" + cover.ExternalID + "/" + cover.Tag
	if cached := imageCacheGet(key); cached != nil {
		// The bytes came from memory, but the size the page asked for is still the
		// size it must get: this path used to answer with the source and skip the
		// proxy entirely, which made every width after the first one a 47 KB JPEG.
		writeCoverImage(w, r, key, cached.body, cached.contentType, "hit")
		return
	}

	apiKey, err := crypto.Decrypt(encKey, row.CredentialCipher)
	if err != nil {
		logging.Errorf("api: decrypt credential of media source %s: %v", cover.MediaSourceID, err)
		writeError(w, http.StatusInternalServerError, "the media source credential is unreadable")
		return
	}

	imageURL := fmt.Sprintf("%s/Items/%s/Images/Primary?tag=%s&maxHeight=400&quality=90",
		trimmedBaseURL(*row.BaseURL), url.PathEscape(cover.ExternalID), url.QueryEscape(cover.Tag))
	ctx, cancel := context.WithTimeout(r.Context(), 8*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, imageURL, nil)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "build the image request: "+err.Error())
		return
	}
	req.Header.Set("Authorization", `MediaBrowser Token="`+string(apiKey)+`"`)

	resp, err := coverClient.Do(req)
	if err != nil {
		writeError(w, http.StatusBadGateway, "fetch the image from the media source: "+err.Error())
		return
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode == http.StatusNotFound {
		writeError(w, http.StatusNotFound, "the source no longer holds that image")
		return
	}
	if resp.StatusCode != http.StatusOK {
		writeError(w, http.StatusBadGateway, fmt.Sprintf("the media source answered %d", resp.StatusCode))
		return
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxCoverBytes))
	if err != nil {
		writeError(w, http.StatusBadGateway, "read the image: "+err.Error())
		return
	}
	contentType := resp.Header.Get("Content-Type")
	if contentType == "" {
		contentType = "image/jpeg"
	}
	imageCachePut(key, cachedImage{body: body, contentType: contentType})
	writeCoverImage(w, r, key, body, contentType, "miss")
}

// writeCoverImage answers with the source bytes, or with a variant at the width
// the page asked for. The variant comes from the disk cache in internal/imgproxy,
// so a poster is decoded once and then served as a file.
//
// The client opts in: without ?w= and an Accept that mentions WebP it gets exactly
// what the source holds. That keeps the proxy honest for anything that is not a
// browser (the MCP tools, the measurement scripts) and stops a JPEG the source
// already optimised from being re-encoded into a bigger one.
func writeCoverImage(w http.ResponseWriter, r *http.Request, key string, body []byte, contentType string, memoryStatus string) {
	width := parseImageWidth(r)
	if volumeCoverCache != nil && width > 0 && acceptsWebP(r) {
		rendered, err := volumeCoverCache.Render(r.Context(), key, body, width)
		switch {
		case err == nil:
			w.Header().Set("Content-Type", rendered.ContentType)
			w.Header().Set("Cache-Control", imageCacheControl)
			w.Header().Set("Vary", "Accept")
			w.Header().Set("ETag", `"`+rendered.Key+`"`)
			w.Header().Set("X-Cover-Cache", ternary(rendered.FromCache, "hit", "miss"))
			w.Header().Set("X-Cover-Width", strconv.Itoa(rendered.Width))
			_, _ = w.Write(rendered.Body)
			return
		case errors.Is(err, imgproxy.ErrTooLarge):
			// Serve the source rather than nothing: the browser can still scale it.
			logging.Warnf("api: cover %s is too large to resize", key)
		default:
			logging.Errorf("api: resize cover %s: %v", key, err)
		}
	}

	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Cache-Control", imageCacheControl)
	w.Header().Set("X-Cover-Cache", memoryStatus)
	_, _ = w.Write(body)
}

func ternary(cond bool, whenTrue, whenFalse string) string {
	if cond {
		return whenTrue
	}
	return whenFalse
}

// coverClient is a short-timeout client for art: a poster is a nicety, and a
// source that takes ten seconds to answer must not pin a handler.
var coverClient = &http.Client{Timeout: 8 * time.Second}

const (
	maxCoverBytes     = 4 << 20 // 4 MiB: a Jellyfin poster at 400px is well under this
	imageCacheControl = "public, max-age=86400"
	// imageCacheEntries bounds the in-memory cache. Sixty cards a page, so a few
	// pages stay warm and the rest is evicted in arrival order.
	imageCacheEntries = 600
)

type cachedImage struct {
	body        []byte
	contentType string
}

// trimmedBaseURL removes a trailing slash so the image path does not double it.
func trimmedBaseURL(base string) string {
	for len(base) > 0 && base[len(base)-1] == '/' {
		base = base[:len(base)-1]
	}
	return base
}

// serveCatalogItemCover serves one catalogue item's own art: the episode
// thumbnails inside a series card, and the poster of a film the card grid did not
// reach. It resolves the item to its source id and image tag, then reuses the
// proxy the card covers use.
func serveCatalogItemCover(db storage.DB, encKey [32]byte) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var row struct {
			MediaSourceID string
			ExternalID    string
			ImageTag      *string
		}
		err := db.Query(r.Context(), &row,
			`SELECT media_source_id, external_id, image_primary_tag AS image_tag
			 FROM catalog_item WHERE id = ? AND tenant_id = ?`,
			r.PathValue("id"), DefaultTenantID)
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, "no such item")
			return
		}
		if err != nil {
			writeError(w, http.StatusInternalServerError, "read the item: "+err.Error())
			return
		}
		if row.ImageTag == nil {
			writeError(w, http.StatusNotFound, "the source holds no art for it")
			return
		}
		serveSourceImage(w, r, db, encKey, library.Cover{
			MediaSourceID: row.MediaSourceID,
			ExternalID:    row.ExternalID,
			Tag:           *row.ImageTag,
		})
	}
}
