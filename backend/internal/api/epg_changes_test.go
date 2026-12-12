package api

import (
	"encoding/json"
	"net/http"
	"testing"
)

// A client that already holds the guide asks which channels moved, not for the
// guide. The answer has to be stable while nothing moves, because a token that
// drifts forces a full refetch of a channel that never changed.
func TestEPGChangesTokenIsStableForAnUnchangedRange(t *testing.T) {
	db, mux := newTestDB(t)
	s := newEPGSeed(t, db)
	s.entry(t, "e1", "c1", "program", "ep", 1000, 1801000)
	s.entry(t, "e2", "c1", "program", "mov", 1801000, 3601000)
	s.entry(t, "e3", "c2", "program", "mov", 1000, 5401000)

	first := getEPGChangesJSON(t, mux, "/epg/changes?start=0&end=4000000")
	second := getEPGChangesJSON(t, mux, "/epg/changes?start=0&end=4000000")
	if len(first.Channels) != 2 {
		t.Fatalf("channels = %d, want 2: %+v", len(first.Channels), first.Channels)
	}
	for id, token := range first.Channels {
		if second.Channels[id] != token {
			t.Fatalf("%s token moved with nothing changed: %q then %q", id, token, second.Channels[id])
		}
	}
	if first.HorizonMs != 5401000 {
		t.Fatalf("horizon_ms = %d, want the last end 5401000", first.HorizonMs)
	}
}

func TestEPGChangesTokenMovesWhenARowInsideTheRangeDoes(t *testing.T) {
	db, mux := newTestDB(t)
	s := newEPGSeed(t, db)
	s.entry(t, "e1", "c1", "program", "ep", 1000, 1801000)
	s.entry(t, "e2", "c2", "program", "mov", 1000, 5401000)

	before := getEPGChangesJSON(t, mux, "/epg/changes?start=0&end=4000000")

	// An author edit moves one entry of c1: c1's token has to change and c2's
	// must not, or the client refetches a channel that did not move.
	if err := s.db.Exec(t.Context(), `UPDATE epg_entry SET start_at = 2000, end_at = 1802000 WHERE id = 'e1'`); err != nil {
		t.Fatal(err)
	}
	after := getEPGChangesJSON(t, mux, "/epg/changes?start=0&end=4000000")

	if after.Channels["c1"] == before.Channels["c1"] {
		t.Fatalf("c1 token did not move after an edit: %q", after.Channels["c1"])
	}
	if after.Channels["c2"] != before.Channels["c2"] {
		t.Fatalf("c2 token moved although only c1 changed: %q then %q",
			before.Channels["c2"], after.Channels["c2"])
	}
}

func TestEPGChangesIgnoresRowsOutsideTheRange(t *testing.T) {
	db, mux := newTestDB(t)
	s := newEPGSeed(t, db)
	s.entry(t, "inside", "c1", "program", "ep", 1000, 1801000)
	s.entry(t, "outside", "c2", "program", "mov", 9000000, 9400000)

	got := getEPGChangesJSON(t, mux, "/epg/changes?start=0&end=4000000")
	if _, ok := got.Channels["c2"]; ok {
		t.Fatalf("c2 has nothing inside the range but got a token: %+v", got.Channels)
	}
	if _, ok := got.Channels["c1"]; !ok {
		t.Fatalf("c1 missing from %+v", got.Channels)
	}
}

func TestEPGAcceptsSeveralChannelsInOneRequest(t *testing.T) {
	db, mux := newTestDB(t)
	s := newEPGSeed(t, db)
	s.entry(t, "e1", "c1", "program", "ep", 1000, 1801000)
	s.entry(t, "e2", "c2", "program", "mov", 1000, 5401000)
	s.entry(t, "e3", "c1", "program", "mov", 1801000, 1901000)

	got := getEPGJSON(t, mux, "/epg?channels=c1,c2&start=0&end=4000000")
	if len(got) != 3 {
		t.Fatalf("entries = %d, want 3", len(got))
	}
	only := getEPGJSON(t, mux, "/epg?channels=c1&start=0&end=4000000")
	if len(only) != 2 {
		t.Fatalf("entries for c1 = %d, want 2", len(only))
	}
	for _, entry := range only {
		if entry["channel_id"] != "c1" {
			t.Fatalf("channel %v in a c1-only request", entry["channel_id"])
		}
	}
}

func TestEPGChangesRejectsAnInvertedRange(t *testing.T) {
	_, mux := newTestDB(t)
	rec := doRequest(t, mux, "GET", "/epg/changes?start=5000&end=1000", "")
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d, want 400: %s", rec.Code, rec.Body.String())
	}
}

type epgChangesFixture struct {
	Revision  int64             `json:"revision"`
	HorizonMs int64             `json:"horizon_ms"`
	Channels  map[string]string `json:"channels"`
}

func getEPGChangesJSON(t *testing.T, mux *http.ServeMux, path string) epgChangesFixture {
	t.Helper()
	rec := doRequest(t, mux, "GET", path, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("GET %s = %d: %s", path, rec.Code, rec.Body.String())
	}
	var out epgChangesFixture
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode: %v", err)
	}
	return out
}
