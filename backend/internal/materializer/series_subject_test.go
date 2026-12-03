package materializer

import (
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// TestSeriesOfItem_DecodesTheStoredSeriesSpec is the regression for issue #166:
// the materialiser reads block_item rows straight from the table, where Spec
// holds the SeriesSpec JSON and the Series view is only filled by the authoring
// queries. Before the fix a series item had no subject at all, so no
// subject-filtered break template could ever match one.
func TestSeriesOfItem_DecodesTheStoredSeriesSpec(t *testing.T) {
	spec := `{"media_source_id":"src","series_title":"Pokémon","playback_order":"original","seed":1,"amount":{"mode":"slot_end"}}`
	bi := domain.BlockItem{ID: "bi1", BlockID: "b1", ItemType: domain.BlockItemSeries, Spec: &spec}

	ref := seriesOfItem(map[string]domain.SeriesRef{}, bi)
	if ref.Title != "Pokémon" {
		t.Fatalf("seriesOfItem(series item) Title = %q, want %q", ref.Title, "Pokémon")
	}
	if !(domain.BreakTemplate{SubjectSeries: []string{"pokémon"}}).MatchesSubject(ref) {
		t.Fatal("a template naming the series does not match the item's own series")
	}
}

// TestSeriesOfItem_KeepsTheCatalogueLookupForFixedItems covers the case that
// already worked: a fixed catalogue item takes its series from the catalogue.
func TestSeriesOfItem_KeepsTheCatalogueLookupForFixedItems(t *testing.T) {
	bi := domain.BlockItem{ID: "bi2", BlockID: "b1", ItemType: domain.BlockItemCatalog, CatalogItemID: "m1"}
	catalog := map[string]domain.SeriesRef{"m1": {Title: "Show B"}}
	if got := seriesOfItem(catalog, bi); got.Title != "Show B" {
		t.Fatalf("seriesOfItem(catalog item) Title = %q, want %q", got.Title, "Show B")
	}
}
