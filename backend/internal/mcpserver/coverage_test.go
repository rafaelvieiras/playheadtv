package mcpserver_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/rafaelvieiras/playheadtv/backend/internal/catalogsync"
	"github.com/rafaelvieiras/playheadtv/backend/internal/coverage"
	"github.com/rafaelvieiras/playheadtv/backend/internal/series"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// coverageHarness is the MCP harness with a catalogue and a small materialised
// window behind it: one series with two episodes (one airing) and one movie that
// never airs.
func coverageHarness(t *testing.T) (*httptest.Server, *mcp.ClientSession) {
	t.Helper()
	ts, db := newHarnessWithDB(t)
	token := bootstrapSession(t, ts)

	ctx := context.Background()
	client := mcp.NewClient(&mcp.Implementation{Name: "test-client", Version: "1.0.0"}, nil)
	session, err := client.Connect(ctx, &mcp.StreamableClientTransport{
		Endpoint:   ts.URL + "/mcp",
		HTTPClient: &http.Client{Transport: &bearerTransport{token: token}},
	}, nil)
	if err != nil {
		t.Fatalf("Connect: %v", err)
	}
	t.Cleanup(func() { session.Close() })

	source := callTool[struct {
		ID string `json:"id"`
	}](t, ctx, session, "register_media_source", map[string]any{
		"type": "local_folder", "name": "Local",
	})
	doJSON(t, ts, "POST", "/media-sources/"+source.ID+"/catalog-sync", token, map[string]any{
		"items": []map[string]any{
			{"external_id": "mv1", "kind": "movie", "title": "Never Airs", "duration_ms": 5_400_000},
			{"external_id": "ep1", "kind": "episode", "title": "Show S01E01", "series_title": "Show",
				"series_external_id": "show", "duration_ms": 1_300_000, "genres": "Comedy"},
			{"external_id": "ep2", "kind": "episode", "title": "Show S01E02", "series_title": "Show",
				"series_external_id": "show", "duration_ms": 1_300_000, "genres": "Comedy"},
		},
	})

	now := time.Now().UnixMilli()
	seedWindow(t, db, now)
	return ts, session
}

// seedWindow writes one future airing of the first episode.
func seedWindow(t *testing.T, db *storage.SQLite, now int64) {
	t.Helper()
	ctx := context.Background()
	if err := db.Exec(ctx, `INSERT INTO channel (id, tenant_id, name, number, created_at, updated_at)
		VALUES ('ch1', 'default', 'One', 1, 1, 1)`); err != nil {
		t.Fatalf("seed channel: %v", err)
	}
	if err := db.Exec(ctx, `INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at, generated_at)
		SELECT 'a1', 'default', 'ch1', 'program', id, ?, ?, ? FROM catalog_item WHERE external_id = 'ep1'`,
		now+3_600_000, now+4_900_000, now); err != nil {
		t.Fatalf("seed airing: %v", err)
	}
	// The listings read the digest a materialization publishes, so the fixture
	// publishes it the same way.
	if err := coverage.Refresh(ctx, db, "default", now); err != nil {
		t.Fatalf("refresh coverage: %v", err)
	}
}

// TestMCPCatalogAiringFilter: search_catalog answers "what never airs" without a
// second tool, and a bad filter is an error instead of a silently ignored
// parameter (issue #142).
func TestMCPCatalogAiringFilter(t *testing.T) {
	_, session := coverageHarness(t)
	ctx := context.Background()

	never := callTool[struct {
		Items []catalogsync.ItemWithAirings `json:"items"`
	}](t, ctx, session, "search_catalog", map[string]any{"airing": "never"})
	if len(never.Items) != 2 {
		t.Fatalf("search_catalog(airing=never) = %d items, want 2 (Never Airs and the unaired episode)", len(never.Items))
	}
	for _, it := range never.Items {
		if it.Airings != 0 || it.NextAiringAt != nil {
			t.Errorf("%s never airs but reports airings=%d next=%v", it.Title, it.Airings, it.NextAiringAt)
		}
	}

	airs := callTool[struct {
		Items []catalogsync.ItemWithAirings `json:"items"`
	}](t, ctx, session, "search_catalog", map[string]any{"airing": "airs"})
	if len(airs.Items) != 1 || airs.Items[0].Title != "Show S01E01" {
		t.Fatalf("search_catalog(airing=airs) = %+v, want the aired episode alone", airs.Items)
	}
	if airs.Items[0].NextAiringAt == nil {
		t.Error("the aired episode has no next_airing_at")
	}

	comedy := callTool[struct {
		Items []catalogsync.ItemWithAirings `json:"items"`
	}](t, ctx, session, "search_catalog", map[string]any{"genre": "Comedy"})
	if len(comedy.Items) != 2 {
		t.Fatalf("search_catalog(genre=Comedy) = %d items, want the two episodes", len(comedy.Items))
	}

	msg := callToolExpectError(t, ctx, session, "search_catalog", map[string]any{"airing": "sometimes"})
	if msg == "" {
		t.Fatal("search_catalog(airing=sometimes) returned an error without a message")
	}
}

// TestMCPSeriesCoverage: search_series carries the rollup that says how much of a
// series the guide shows, and doubles as the source of a series picker.
func TestMCPSeriesCoverage(t *testing.T) {
	_, session := coverageHarness(t)
	ctx := context.Background()

	out := callTool[struct {
		Series []series.Summary `json:"series"`
	}](t, ctx, session, "search_series", map[string]any{"query": "show"})
	if len(out.Series) != 1 {
		t.Fatalf("search_series(query=show) = %d series, want 1", len(out.Series))
	}
	s := out.Series[0]
	if s.EpisodeCount != 2 || s.EpisodesAiring != 1 || s.Airings != 1 {
		t.Errorf("Show = %d episodes, %d airing, %d airings; want 2/1/1", s.EpisodeCount, s.EpisodesAiring, s.Airings)
	}
	if s.Channels != 1 || s.NextAiringAt == nil {
		t.Errorf("Show reaches %d channels with next=%v, want 1 and a date", s.Channels, s.NextAiringAt)
	}

	never := callTool[struct {
		Series []series.Summary `json:"series"`
	}](t, ctx, session, "search_series", map[string]any{"airing": "never"})
	if len(never.Series) != 0 {
		t.Fatalf("search_series(airing=never) = %+v, want none", never.Series)
	}
}

// TestMCPItemAirings is the phase 2 tool: an agent asking where an item actually
// lands gets the channel, the authoring behind it and the digest summary in one
// call (issue #142).
func TestMCPItemAirings(t *testing.T) {
	_, session := coverageHarness(t)
	ctx := context.Background()

	item := callTool[struct {
		Item struct {
			ID string `json:"id"`
		} `json:"item"`
	}](t, ctx, session, "get_catalog_item", map[string]any{"id": itemIDByTitle(t, ctx, session, "Show S01E01")})

	out := callTool[struct {
		Summary struct {
			Airings  int `json:"airings"`
			Channels int `json:"channels"`
		} `json:"summary"`
		Total   int64             `json:"total"`
		Airings []coverage.Airing `json:"airings"`
	}](t, ctx, session, "get_catalog_item_airings", map[string]any{"id": item.Item.ID})
	if out.Total != 1 || len(out.Airings) != 1 {
		t.Fatalf("airings = %d (total %d), want the one the window holds", len(out.Airings), out.Total)
	}
	if out.Airings[0].Channel.Name != "One" || out.Airings[0].Kind != "program" {
		t.Errorf("airing = %+v, want a program on channel One", out.Airings[0])
	}
	if out.Summary.Airings != 1 || out.Summary.Channels != 1 {
		t.Errorf("summary = %+v, want one airing on one channel", out.Summary)
	}

	msg := callToolExpectError(t, ctx, session, "get_catalog_item_airings", map[string]any{"id": "nope"})
	if msg == "" {
		t.Fatal("an unknown item returned an error without a message")
	}
	msg = callToolExpectError(t, ctx, session, "get_catalog_item_airings", map[string]any{"id": item.Item.ID, "kind": "nonsense"})
	if msg == "" {
		t.Fatal("an unknown kind returned an error without a message")
	}
}

// TestMCPSeriesCoverageTool: the coverage tool answers the phase 2 question for
// a series, by external id or by title, and says which one it used.
func TestMCPSeriesCoverageTool(t *testing.T) {
	_, session := coverageHarness(t)
	ctx := context.Background()

	source := callTool[struct {
		Items []struct {
			ID string `json:"id"`
		} `json:"items"`
	}](t, ctx, session, "list_media_sources", map[string]any{})
	if len(source.Items) != 1 {
		t.Fatalf("media sources = %d, want the registered one", len(source.Items))
	}
	ms := source.Items[0].ID

	out := callTool[coverage.SeriesCoverage](t, ctx, session, "get_series_coverage", map[string]any{
		"media_source_id": ms, "series_external_id": "show",
	})
	if out.MatchedBy != "external_id" || out.SeriesTitle != "Show" {
		t.Errorf("identity = %q/%q, want external_id/Show", out.MatchedBy, out.SeriesTitle)
	}
	if out.EpisodeCount != 2 || out.EpisodesAiring != 1 || out.ShareShown != 0.5 {
		t.Errorf("coverage = %d airing of %d (share %v), want 1 of 2 (0.5)", out.EpisodesAiring, out.EpisodeCount, out.ShareShown)
	}

	byTitle := callTool[coverage.SeriesCoverage](t, ctx, session, "get_series_coverage", map[string]any{
		"media_source_id": ms, "series_title": "Show",
	})
	if byTitle.MatchedBy != "title" {
		t.Errorf("matched_by = %q, want title when no external id is passed", byTitle.MatchedBy)
	}

	if msg := callToolExpectError(t, ctx, session, "get_series_coverage", map[string]any{"media_source_id": ms}); msg == "" {
		t.Fatal("a call with neither id nor title returned an error without a message")
	}
	if msg := callToolExpectError(t, ctx, session, "get_series_coverage", map[string]any{
		"media_source_id": ms, "series_external_id": "nope",
	}); msg == "" {
		t.Fatal("an unknown series returned an error without a message")
	}
}

// itemIDByTitle finds the catalog item id of a title through the search tool.
func itemIDByTitle(t *testing.T, ctx context.Context, session *mcp.ClientSession, title string) string {
	t.Helper()
	out := callTool[struct {
		Items []struct {
			ID    string `json:"id"`
			Title string `json:"title"`
		} `json:"items"`
	}](t, ctx, session, "search_catalog", map[string]any{"query": title, "limit": 1})
	if len(out.Items) == 0 {
		t.Fatalf("search_catalog(%q) found nothing", title)
	}
	return out.Items[0].ID
}
