package api

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"hash/fnv"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/materializer"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// A client that holds the guide for every channel does not need the guide again
// to learn that nothing changed. It needs one number per channel, over a range
// that does not move: with the range pinned, an unchanged channel keeps the same
// token forever, and only the channels whose programming actually moved have to
// be fetched.
//
// The token is a summary of the rows the range covers, computed by the database:
// a count, the first and last instant, the last write and the sum of the starts.
// Any row inserted, removed or moved inside the range changes at least one of
// them; an unchanged channel spends one grouped scan instead of a body.
type epgChangesResponse struct {
	Revision int64 `json:"revision"`
	// HorizonMs is how far the materialized guide reaches, so a client knows
	// where its own tail ends instead of guessing from the window alone.
	HorizonMs int64 `json:"horizon_ms"`
	// Channels maps a channel id to its token for the requested range. A channel
	// with no programming in the range is absent, not empty-tokened, so an empty
	// range stays a small body.
	Channels map[string]string `json:"channels"`
}

func registerEPGChanges(mux Router, db storage.DB, mat *materializer.Materializer) {
	mux.HandleFunc("GET /epg/changes", getEPGChanges(db, mat))
}

func getEPGChanges(db storage.DB, mat *materializer.Materializer) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		window := mat.Window().Milliseconds()
		now := time.Now().UnixMilli()
		start, end := now, now+window
		if v := q.Get("start"); v != "" {
			parsed, err := strconv.ParseInt(v, 10, 64)
			if err != nil {
				writeError(w, http.StatusBadRequest, "start must be an epoch millis integer")
				return
			}
			start = parsed
		}
		if v := q.Get("end"); v != "" {
			parsed, err := strconv.ParseInt(v, 10, 64)
			if err != nil {
				writeError(w, http.StatusBadRequest, "end must be an epoch millis integer")
				return
			}
			end = parsed
		}
		if end < start {
			writeError(w, http.StatusBadRequest, "end must not be before start")
			return
		}
		channels, horizon, err := epgChannelTokens(r.Context(), db, start, end)
		if err != nil {
			handleDBError(w, err)
			return
		}
		revision, err := currentEPGRevision(r.Context(), db)
		if err != nil {
			handleDBError(w, err)
			return
		}
		resp := epgChangesResponse{
			Revision:  revision,
			HorizonMs: horizon,
			Channels:  channels,
		}
		body, err := json.Marshal(resp)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "could not encode the guide changes")
			return
		}
		sum := sha256.Sum256(body)
		etag := `"` + hex.EncodeToString(sum[:12]) + `"`
		h := w.Header()
		h.Set("Cache-Control", "no-cache")
		h.Set("ETag", etag)
		h.Add("Vary", "Authorization")
		if etagMatches(r.Header.Get("If-None-Match"), etag) {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		writeJSON(w, http.StatusOK, resp)
	}
}

// epgChannelTokens summarizes every channel's rows overlapping [start, end] and
// reports how far the guide reaches overall.
//
// The summary is a hash of what each row *is* (id, times, item, kind), not only of
// when it airs: swapping the program that fills a slot moves no timestamp at all,
// and a token that could not see that would tell a client its copy is current
// when it is not.
func epgChannelTokens(ctx context.Context, db storage.DB, start, end int64) (map[string]string, int64, error) {
	var rows []struct {
		ChannelID string
		ID        string
		StartAt   int64
		EndAt     int64
		Item      string
		Kind      string
	}
	err := db.Query(ctx, &rows,
		`SELECT channel_id, id, start_at, end_at, catalog_item_id AS item, kind
		   FROM epg_entry
		  WHERE tenant_id = ? AND start_at <= ? AND end_at >= ?
		  ORDER BY channel_id, start_at, id`,
		DefaultTenantID, end, start)
	if err != nil {
		return nil, 0, err
	}
	type accumulator struct {
		hash  uint32
		count int64
	}
	per := make(map[string]*accumulator, 64)
	for _, row := range rows {
		acc, ok := per[row.ChannelID]
		if !ok {
			acc = &accumulator{}
			per[row.ChannelID] = acc
		}
		h := fnv.New32a()
		fmt.Fprintf(h, "%08x|%s|%s|%d|%d|%s|%s", acc.hash, row.ChannelID, row.ID, row.StartAt, row.EndAt, row.Item, row.Kind)
		acc.hash = h.Sum32()
		acc.count++
	}
	out := make(map[string]string, len(per))
	for id, acc := range per {
		out[id] = fmt.Sprintf("%08x:%d", acc.hash, acc.count)
	}
	var horizon struct{ Horizon int64 }
	if err := db.Query(ctx, &horizon,
		"SELECT COALESCE(MAX(end_at), 0) AS horizon FROM epg_entry WHERE tenant_id = ?",
		DefaultTenantID); err != nil {
		return nil, 0, err
	}
	return out, horizon.Horizon, nil
}

// channelFilter turns `channels=a,b,c` into a list. One id behaves exactly like
// the original single-channel lookup, so the parameter keeps its meaning.
func channelFilter(raw string) []string {
	if raw == "" {
		return nil
	}
	ids := make([]string, 0, strings.Count(raw, ",")+1)
	for _, id := range strings.Split(raw, ",") {
		if trimmed := strings.TrimSpace(id); trimmed != "" {
			ids = append(ids, trimmed)
		}
	}
	return ids
}
