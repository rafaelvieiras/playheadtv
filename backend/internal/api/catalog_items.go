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
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

func registerCatalogItems(mux Router, db storage.DB) {
	mux.HandleFunc("GET /catalog-items", listCatalogItems(db))
	mux.HandleFunc("POST /catalog-items/preview-criteria", previewCriteria(db))
	mux.HandleFunc("GET /catalog-items/{id}", getCatalogItem(db))
}

const (
	defaultCatalogItemLimit = 50
	maxCatalogItemLimit     = 200
)

// parsePage reads the limit/offset of a listing request, applying the default
// and the cap. It writes the error itself and reports whether the caller may go
// on.
func parsePage(w http.ResponseWriter, q url.Values) (limit, offset int, ok bool) {
	limit = defaultCatalogItemLimit
	if v := q.Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n <= 0 {
			writeError(w, http.StatusBadRequest, "limit must be a positive integer")
			return 0, 0, false
		}
		limit = n
	}
	if limit > maxCatalogItemLimit {
		limit = maxCatalogItemLimit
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
