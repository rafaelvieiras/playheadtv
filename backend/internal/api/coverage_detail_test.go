package api

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
)

func itemIDByExternalID(t *testing.T, db interface {
	Query(context.Context, any, string, ...any) error
}, externalID string) string {
	t.Helper()
	var ids []string
	if err := db.Query(context.Background(), &ids,
		"SELECT id FROM catalog_item WHERE tenant_id = 'default' AND external_id = ?", externalID); err != nil {
		t.Fatalf("look up %s: %v", externalID, err)
	}
	if len(ids) != 1 {
		t.Fatalf("item %s = %d rows, want 1", externalID, len(ids))
	}
	return ids[0]
}

// TestCatalogItemAirings is the phase 2 question: how and when does this item
// appear (issue #142).
func TestCatalogItemAirings(t *testing.T) {
	db, mux := coverageFixture(t)
	matrix := itemIDByExternalID(t, db, "mv1")

	rec := doRequest(t, mux, "GET", "/catalog-items/"+matrix+"/airings", "")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("X-Total-Count"); got != "3" {
		t.Errorf("X-Total-Count = %q, want 3", got)
	}
	var out struct {
		CatalogItemID string               `json:"catalog_item_id"`
		Summary       coverage.ItemSummary `json:"summary"`
		Total         int64                `json:"total"`
		Airings       []coverage.Airing    `json:"airings"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if out.CatalogItemID != matrix || out.Total != 3 || len(out.Airings) != 3 {
		t.Fatalf("response = %+v, want the Matrix and its three airings", out)
	}
	if out.Summary.Airings != 3 || out.Summary.Channels != 2 {
		t.Errorf("summary = %+v, want 3 airings on 2 channels", out.Summary)
	}
	channels := map[string]bool{}
	for _, a := range out.Airings {
		channels[a.Channel.Name] = true
		if a.Kind != "program" || a.EndAt <= a.StartAt {
			t.Errorf("airing = %+v, want a program with a positive span", a)
		}
	}
	if len(channels) != 2 {
		t.Errorf("channels = %v, want both", channels)
	}

	// A filter narrows the list and the header follows the filter, not the item.
	rec = doRequest(t, mux, "GET", "/catalog-items/"+matrix+"/airings?channel_id=ch1", "")
	var one struct {
		Total   int64             `json:"total"`
		Airings []coverage.Airing `json:"airings"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &one); err != nil {
		t.Fatalf("decode filtered: %v", err)
	}
	if one.Total != 2 || len(one.Airings) != 2 {
		t.Errorf("channel_id=ch1 = %+v, want two airings", one)
	}
	if got := rec.Header().Get("X-Total-Count"); got != "2" {
		t.Errorf("X-Total-Count = %q, want 2", got)
	}

	// An item that never airs is an empty list, not a 404.
	silent := itemIDByExternalID(t, db, "mv3")
	rec = doRequest(t, mux, "GET", "/catalog-items/"+silent+"/airings", "")
	if rec.Code != http.StatusOK {
		t.Fatalf("never-aired item: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var empty struct {
		Total   int64             `json:"total"`
		Airings []coverage.Airing `json:"airings"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &empty); err != nil {
		t.Fatalf("decode empty: %v", err)
	}
	if empty.Total != 0 || empty.Airings == nil {
		t.Errorf("never-aired item = %+v, want an empty list", empty)
	}

	if rec := doRequest(t, mux, "GET", "/catalog-items/"+silent+"/airings?kind=nonsense", ""); rec.Code != http.StatusBadRequest {
		t.Errorf("bad kind: status = %d, want 400", rec.Code)
	}
	if rec := doRequest(t, mux, "GET", "/catalog-items/nope/airings", ""); rec.Code != http.StatusNotFound {
		t.Errorf("unknown item: status = %d, want 404", rec.Code)
	}
}

// TestSeriesCoverageEndpoint is the other half of phase 2: how much of the
// series the guide shows, and when the rotation will have shown all of it.
func TestSeriesCoverageEndpoint(t *testing.T) {
	db, mux := coverageFixture(t)
	var sources []string
	if err := db.Query(context.Background(), &sources, "SELECT id FROM media_source WHERE tenant_id = 'default'"); err != nil {
		t.Fatalf("media source: %v", err)
	}
	ms := sources[0]

	rec := doRequest(t, mux, "GET", fmt.Sprintf("/series/%s/office/coverage", ms), "")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var out coverage.SeriesCoverage
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if out.MatchedBy != "external_id" || out.SeriesTitle != "The Office" {
		t.Errorf("identity = %q/%q, want external_id/The Office", out.MatchedBy, out.SeriesTitle)
	}
	if out.EpisodeCount != 2 || out.EpisodesAiring != 1 {
		t.Errorf("episodes = %d airing of %d, want 1 of 2", out.EpisodesAiring, out.EpisodeCount)
	}
	if out.ShareShown != 0.5 {
		t.Errorf("share_shown = %v, want 0.5", out.ShareShown)
	}
	if out.Airings != 2 || out.Channels != 2 {
		t.Errorf("airings/channels = %d/%d, want 2/2", out.Airings, out.Channels)
	}
	if len(out.Episodes) != 2 {
		t.Errorf("episodes = %+v, want both listed", out.Episodes)
	}
	// Nothing in the fixture puts the series in a block, so the honest answer is
	// that no rotation carries it — not a made up date.
	if len(out.Occurrences) != 0 || out.ShownBy != nil || out.ShownBySource != coverage.ShownByUnscheduled {
		t.Errorf("occurrences = %+v shown_by = %v (%s), want none (unscheduled)", out.Occurrences, out.ShownBy, out.ShownBySource)
	}

	// A source that keys series by title only passes "-" and the title.
	rec = doRequest(t, mux, "GET", fmt.Sprintf("/series/%s/-/coverage?title=The%%20Office", ms), "")
	if rec.Code != http.StatusOK {
		t.Fatalf("by title: status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var byTitle coverage.SeriesCoverage
	if err := json.Unmarshal(rec.Body.Bytes(), &byTitle); err != nil {
		t.Fatalf("decode by title: %v", err)
	}
	if byTitle.MatchedBy != "title" || byTitle.EpisodeCount != 2 {
		t.Errorf("by title = %q/%d, want title/2", byTitle.MatchedBy, byTitle.EpisodeCount)
	}

	if rec := doRequest(t, mux, "GET", fmt.Sprintf("/series/%s/nope/coverage", ms), ""); rec.Code != http.StatusNotFound {
		t.Errorf("unknown series: status = %d, want 404", rec.Code)
	}
	if rec := doRequest(t, mux, "GET", fmt.Sprintf("/series/%s/-/coverage", ms), ""); rec.Code != http.StatusBadRequest {
		t.Errorf("neither id nor title: status = %d, want 400", rec.Code)
	}
}
