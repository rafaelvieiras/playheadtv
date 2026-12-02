package api

import (
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

func registerCatalogItems(mux Router, db storage.DB, encKey [32]byte) {
	mux.HandleFunc("GET /catalog-items", listCatalogItems(db))
	mux.HandleFunc("POST /catalog-items/preview-criteria", previewCriteria(db))
	mux.HandleFunc("GET /catalog-items/{id}", getCatalogItem(db))
	mux.HandleFunc("GET /catalog-items/{id}/airings", listCatalogItemAirings(db))
	mux.HandleFunc("GET /catalog-items/{id}/cover", serveCatalogItemCover(db, encKey))
}

const (
	defaultCatalogItemLimit = 50
	maxCatalogItemLimit     = 200
)

// parsePage reads the limit/offset of a listing request, applying the default
// and the cap. It writes the error itself and reports whether the caller may go
// on.
func parsePage(w http.ResponseWriter, q url.Values) (limit, offset int, ok bool) {
	return parsePageWithin(w, q, defaultCatalogItemLimit, maxCatalogItemLimit)
}

// parsePageWithin is parsePage with the default and the cap of the caller, for
// listings whose natural page is a different size.
func parsePageWithin(w http.ResponseWriter, q url.Values, def, max int) (limit, offset int, ok bool) {
	limit = def
	if v := q.Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n <= 0 {
			writeError(w, http.StatusBadRequest, "limit must be a positive integer")
			return 0, 0, false
		}
		limit = n
	}
	if limit > max {
		limit = max
	}
	if v := q.Get("offset"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 0 {
			writeError(w, http.StatusBadRequest, "offset must be a non-negative integer")
			return 0, 0, false
		}
		offset = n
	}
	return limit, offset, true
}

func listCatalogItems(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()

		limit, offset, ok := parsePage(w, q)
		if !ok {
			return
		}

		filter := catalogsync.ListingFilter{
			TenantID:         DefaultTenantID,
			Query:            q.Get("q"),
			MediaSourceID:    q.Get("media_source_id"),
			Kind:             q.Get("kind"),
			Genre:            q.Get("genre"),
			SeriesExternalID: q.Get("series_external_id"),
			Airing:           catalogsync.AiringFilter(q.Get("airing")),
			Sort:             catalogsync.ListingSort(q.Get("sort")),
			Limit:            limit,
			Offset:           offset,
			Now:              time.Now().UnixMilli(),
		}
		if err := filter.Valid(); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}

		total, err := catalogsync.Count(r.Context(), db, filter)
		if err != nil {
			handleDBError(w, err)
			return
		}
		query, args := filter.SQL()
		var rows []catalogsync.ItemWithAirings
		if err := db.Query(r.Context(), &rows, query, args...); err != nil {
			handleDBError(w, err)
			return
		}
		if err := catalogsync.LoadListingRelations(r.Context(), db, DefaultTenantID, rows, false); err != nil {
			handleDBError(w, err)
			return
		}
		// The total is the count of the filtered set, not of the page, so a
		// listing can page without a second call. It is its own query: carrying it
		// on the page cost the page its ability to stop at the first fifty rows.
		w.Header().Set("X-Total-Count", strconv.FormatInt(total, 10))
		if rows == nil {
			rows = []catalogsync.ItemWithAirings{}
		}
		writeJSON(w, http.StatusOK, rows)
	}
}

// criteriaPreviewSampleSize is how many matching items POST
// /catalog-items/preview-criteria returns as a sample.
const criteriaPreviewSampleSize = 20

// previewCriteria takes a condition tree (the body is the query itself, same
// shape stored in a collection) and reports what it would currently match:
// match_count, total_duration_ms and a sample of the first items by title,
// persisting nothing. It is what the collection editor's live preview calls.
// The body may instead be {"collection_id": "..."} to preview a stored
// collection (same as GET /collections/{id}/preview).
func previewCriteria(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(io.LimitReader(r.Body, maxQueryBodyBytes))
		if err != nil {
			writeError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		var q *catalogsync.Query
		var probe struct {
			CollectionID *string `json:"collection_id"`
			Version      *int    `json:"version"`
		}
		if json.Unmarshal(body, &probe) == nil && probe.CollectionID != nil && probe.Version == nil {
			if q, err = catalogsync.LoadCollectionQuery(r.Context(), db, DefaultTenantID, *probe.CollectionID); err != nil {
				if errors.Is(err, catalogsync.ErrCollectionNotFound) {
					writeError(w, http.StatusNotFound, "not found")
				} else {
					handleDBError(w, err)
				}
				return
			}
		} else if q, err = catalogsync.ParseQuery(body); err != nil {
			if errors.Is(err, catalogsync.ErrLegacyCriteria) {
				writeError(w, http.StatusBadRequest, err.Error())
			} else {
				writeError(w, http.StatusBadRequest, "query: "+err.Error())
			}
			return
		}
		res, err := catalogsync.PreviewQuery(r.Context(), db, DefaultTenantID, q, criteriaPreviewSampleSize)
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}
}

// maxQueryBodyBytes bounds the body of a query preview.
const maxQueryBodyBytes = 64 << 10

// getCatalogItem returns one item with everything GET /catalog-items returns
// plus the detail-only fields: cast, directors, production_locations and
// chapters. It exists mainly for a playback client resolving a
// GET /epg entry's catalog_item_id into the source-native ID (ExternalID)
// and MediaSourceID it needs to build a stream URL — GET /catalog-items
// alone only supports search/browse, not a lookup by ID.
func getCatalogItem(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var rows []domain.CatalogItem
		err := db.Query(r.Context(), &rows,
			"SELECT "+catalogsync.DetailColumns+" FROM catalog_item WHERE tenant_id = ? AND id = ?",
			DefaultTenantID, r.PathValue("id"),
		)
		if err != nil {
			handleDBError(w, err)
			return
		}
		if len(rows) == 0 {
			handleDBError(w, sql.ErrNoRows)
			return
		}
		if err := catalogsync.LoadRelations(r.Context(), db, DefaultTenantID, rows, true); err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, rows[0])
	}
}

// itemAiringsResponse is the phase 2 answer of issue #142 for one catalogue
// item: every airing in the materialised window, and the digest summary so a
// caller does not have to count them itself.
type itemAiringsResponse struct {
	CatalogItemID string `json:"catalog_item_id"`
	// Summary is what the published digest says: total airings, next one, and
	// how many channels reach the item. Zeroes mean the item never airs.
	Summary coverage.ItemSummary `json:"summary"`
	// Total is the number of airings matching the filters, not of the page.
	Total   int64             `json:"total"`
	Airings []coverage.Airing `json:"airings"`
}

const (
	defaultAiringLimit = 100
	maxAiringLimit     = 500
)

// listCatalogItemAirings answers "how and when does this item appear": every
// entry of the materialised window that names it, with the channel, the block,
// the schedule item and the rotation position the materializer wrote (issue
// #142, phase 2).
//
// Filters: channel_id, kind (program, preroll, midroll, postroll, tail,
// fallback), start/end (epoch millis, overlapping the entry), limit/offset.
func listCatalogItemAirings(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		itemID := r.PathValue("id")

		limit, offset, ok := parsePageWithin(w, q, defaultAiringLimit, maxAiringLimit)
		if !ok {
			return
		}
		filter := coverage.AiringFilter{
			TenantID:  DefaultTenantID,
			ItemID:    itemID,
			ChannelID: q.Get("channel_id"),
			Kind:      q.Get("kind"),
			Limit:     limit,
			Offset:    offset,
		}
		for _, p := range []struct {
			name string
			dest **int64
		}{{"start", &filter.StartAt}, {"end", &filter.EndAt}} {
			v := q.Get(p.name)
			if v == "" {
				continue
			}
			n, err := strconv.ParseInt(v, 10, 64)
			if err != nil {
				writeError(w, http.StatusBadRequest, p.name+" must be an epoch millis integer")
				return
			}
			*p.dest = &n
		}
		if err := filter.Valid(); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		// The item has to exist even when it never airs: an empty list and an
		// unknown id are different answers.
		var ids []string
		if err := db.Query(r.Context(), &ids,
			"SELECT id FROM catalog_item WHERE tenant_id = ? AND id = ?", DefaultTenantID, itemID); err != nil {
			handleDBError(w, err)
			return
		}
		if len(ids) == 0 {
			handleDBError(w, sql.ErrNoRows)
			return
		}
		airings, total, err := coverage.ItemAirings(r.Context(), db, filter)
		if err != nil {
			handleDBError(w, err)
			return
		}
		summary, err := coverage.Summary(r.Context(), db, DefaultTenantID, itemID)
		if err != nil {
			handleDBError(w, err)
			return
		}
		if airings == nil {
			airings = []coverage.Airing{}
		}
		w.Header().Set("X-Total-Count", strconv.FormatInt(total, 10))
		writeJSON(w, http.StatusOK, itemAiringsResponse{CatalogItemID: itemID, Summary: summary, Total: total, Airings: airings})
	}
}
