package materializer

import (
	"testing"
	"time"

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

// TestInEpisodeMidroll_TakesTheSubjectFromTheCaller is the regression for issue
// #167: a cut inside a series airing resolves its break with the series the
// caller walked, because the episode is not in the catalogue map that fixed
// items fill. Before the fix the subject was read from that map only, so every
// in-episode midroll fell through to the unfiltered template.
func TestInEpisodeMidroll_TakesTheSubjectFromTheCaller(t *testing.T) {
	in := subjectInput()
	in = addPool(in, "generic", "mid", 2*minMs)
	in = addPool(in, "showb", "bumperB", 1*minMs)
	in.BreakTemplates = []domain.BreakTemplate{
		singleStepTemplate("generic-mid", domain.FillerMidRoll, 0, "generic", nil),
		singleStepTemplate("showb-mid", domain.FillerMidRoll, 0, "showb", []string{"Show B"}),
	}
	src := in.breakSource(domain.FillerMidRoll, "b1", time.UTC, newSelectionState())
	prog := domain.EpgEntry{
		Kind:          domain.EpgProgram,
		CatalogItemID: "episode-not-in-the-catalogue-map",
		StartAt:       t0.UnixMilli(),
		EndAt:         t0.Add(20 * time.Minute).UnixMilli(),
	}

	// No subject handed down: the unfiltered template airs.
	unfiltered := segmenter{mid: src}.planBreaks(prog, []int64{5 * minMs})
	if len(unfiltered) != 1 || len(unfiltered[0].parts) != 1 || unfiltered[0].parts[0].item.CatalogItemID != "mid" {
		t.Fatalf("without a subject the midroll should be the generic bumper, got %+v", unfiltered)
	}

	// The walk's subject makes the filtered template win inside the episode.
	filtered := segmenter{mid: src, subject: domain.SeriesRef{Title: "Show B"}}.planBreaks(prog, []int64{5 * minMs})
	if len(filtered) != 1 || len(filtered[0].parts) != 1 || filtered[0].parts[0].item.CatalogItemID != "bumperB" {
		t.Fatalf("with the walk's subject the midroll should be Show B's bumper, got %+v", filtered)
	}
}
