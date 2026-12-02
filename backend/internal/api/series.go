package api

import (
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/series"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

func registerSeries(mux Router, db storage.DB) {
	mux.HandleFunc("GET /series", listSeries(db))
	mux.HandleFunc("POST /series/slice-preview", previewSeriesSlice(db))
	mux.HandleFunc("GET /series/{media_source_id}/{external_id}/coverage", seriesCoverage(db))
}

// listSeries lists the series the catalog holds (episodes grouped by media
// source, external id and title) with their episode count, total duration, and
// how much of each series the materialised guide actually shows (issue #142).
// The filters and the order are the catalogue listing's: q, media_source_id,
// genre, series_external_id, airing (any|airs|never) and
// sort (title|duration|added|airings).
func listSeries(db storage.DB) http.HandlerFunc {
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
		out, err := series.List(r.Context(), db, filter)
		if err != nil {
			handleDBError(w, err)
			return
		}
		if len(out) > 0 {
			w.Header().Set("X-Total-Count", strconv.FormatInt(out[0].TotalMatches, 10))
		}
		if out == nil {
			out = []series.Summary{}
		}
		writeJSON(w, http.StatusOK, out)
	}
}

// seriesSlicePreviewRequest is a series (media source plus external id or
// title) and the slice to try on it.
type seriesSlicePreviewRequest struct {
	MediaSourceID    string              `json:"media_source_id"`
	SeriesExternalID string              `json:"series_external_id"`
	SeriesTitle      string              `json:"series_title"`
	Slice            *domain.SeriesSlice `json:"slice"`
	// IncludeSpecials previews as a block that includes season 0 would (the
	// default, off, counts season 0 out unless the slice names it).
	IncludeSpecials bool `json:"include_specials"`
}

// previewSeriesSlice counts the episodes (and their total duration) a series
// would expand to under a slice, along with the whole series count, without
// storing anything: what the block editor shows while a slice is being edited.
// The slice is validated like a block item write; a slice that matches nothing
// is a valid answer (count 0).
func previewSeriesSlice(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req seriesSlicePreviewRequest
		if err := decodeJSON(r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid request body")
			return
		}
		if req.MediaSourceID == "" {
			writeError(w, http.StatusBadRequest, "media_source_id is required")
			return
		}
		if req.SeriesExternalID == "" && req.SeriesTitle == "" {
			writeError(w, http.StatusBadRequest, "series_external_id or series_title is required")
			return
		}
		id := domain.SeriesSpec{MediaSourceID: req.MediaSourceID, SeriesExternalID: req.SeriesExternalID, SeriesTitle: req.SeriesTitle}
		out, err := series.PreviewSlice(r.Context(), db, DefaultTenantID, id, req.Slice, req.IncludeSpecials)
		if err != nil {
			if series.IsInvalid(err) {
				writeError(w, http.StatusBadRequest, err.Error())
				return
			}
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, out)
	}
}

// seriesCoverage answers "how much of this series does the guide show, and when
// will it have shown all of it" (issue #142, phase 2).
//
// The identity in the path is (media source, series external id). A source that
// keys series by title only has no external id; pass "-" in its place and the
// title as ?title=. The answer says which one resolved it (matched_by), because
// a title match is exactly the ambiguity phase 3 has to surface.
func seriesCoverage(db storage.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		externalID := r.PathValue("external_id")
		if externalID == "-" {
			externalID = ""
		}
		title := r.URL.Query().Get("title")
		if externalID == "" && title == "" {
			writeError(w, http.StatusBadRequest, "pass the series external id in the path, or - and title as a query parameter")
			return
		}
		out, err := coverage.LoadSeries(r.Context(), db, DefaultTenantID,
			r.PathValue("media_source_id"), externalID, title, time.Now().UnixMilli())
		if errors.Is(err, coverage.ErrSeriesNotFound) {
			handleDBError(w, sql.ErrNoRows)
			return
		}
		if err != nil {
			handleDBError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, out)
	}
}
