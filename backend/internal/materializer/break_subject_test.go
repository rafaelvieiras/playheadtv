package materializer

import (
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// subjectInput is the endless rotation (m0, m1, m2, 60 min each) with a series
// on every item: m0 is Show A, m1 and m2 are Show B.
func subjectInput() channelInput {
	in := endlessInput()
	in.CatalogSeries = map[string]domain.SeriesRef{
		"m0": {Title: "Show A"},
		"m1": {Title: "Show B"},
		"m2": {Title: "Show B"},
	}
	return in
}

// addPool registers one-item pool poolID holding catalog item itemID.
func addPool(in channelInput, poolID, itemID string, durMs int64) channelInput {
	if in.PoolItems == nil {
		in.PoolItems = map[string][]domain.FillerPoolItem{}
	}
	in.CatalogDuration[itemID] = durMs
	in.PoolItems[poolID] = []domain.FillerPoolItem{{ID: "pi-" + itemID, FillerPoolID: poolID, CatalogItemID: itemID, Weight: 1}}
	return in
}

// singleStepTemplate is a template whose one step airs the item of poolID.
func singleStepTemplate(id string, kind domain.FillerKind, position int, poolID string, subject []string) domain.BreakTemplate {
	return domain.BreakTemplate{
		ID: id, Scope: domain.ScopeChannel, ScopeID: "chan1", Kind: kind, Position: position,
		SubjectSeries: subject,
		Steps: []domain.BreakTemplateStep{{
			ID: id + "-s1", StepType: domain.BreakStepSingle, FillerPoolID: poolID,
			Selection: domain.SelectionSequential, MaxFitAttempts: 1,
		}},
	}
}

func TestBreakTemplate_SubjectPicksTheSeriesBumperAndKeepsTheGenericOne(t *testing.T) {
	in := addPool(subjectInput(), "generic", "mid", 2*minMs)
	in = addPool(in, "showb", "bumperB", 1*minMs)
	// The generic template is the lower position on purpose: a template that
	// names the series must win over it anyway (issue #163). The subject is
	// written in another case than the catalogue title, since the match is
	// case-insensitive.
	in.BreakTemplates = []domain.BreakTemplate{
		singleStepTemplate("generic-mid", domain.FillerMidRoll, 0, "generic", nil),
		singleStepTemplate("showb-mid", domain.FillerMidRoll, 5, "showb", []string{"show b"}),
	}
	entries := runEndless(in, 6*time.Hour+30*time.Minute)

	// The midroll after m0 (Show A) is the generic bumper; the ones after m1 and
	// m2 (Show B) are the series bumper, positions ignored.
	want := "m0 mid m1 bumperB m2 bumperB m0 mid m1 bumperB m2"
	if got := seq(entries); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestBreakTemplate_SubjectMatchesTheExternalIDToo(t *testing.T) {
	in := subjectInput()
	in.CatalogSeries["m1"] = domain.SeriesRef{ExternalID: "ext-show-b", Title: "Show B"}
	in.CatalogSeries["m2"] = domain.SeriesRef{ExternalID: "ext-show-b", Title: "Show B"}
	in = addPool(in, "generic", "mid", 2*minMs)
	in = addPool(in, "showb", "bumperB", 1*minMs)
	in.BreakTemplates = []domain.BreakTemplate{
		singleStepTemplate("generic-mid", domain.FillerMidRoll, 0, "generic", nil),
		singleStepTemplate("showb-mid", domain.FillerMidRoll, 0, "showb", []string{"ext-show-b"}),
	}
	entries := runEndless(in, 6*time.Hour+30*time.Minute)
	want := "m0 mid m1 bumperB m2 bumperB m0 mid m1 bumperB m2"
	if got := seq(entries); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestBreakTemplate_SubjectOnThePrerollNamesTheProgramAboutToAir(t *testing.T) {
	in := subjectInput()
	in = addPool(in, "generic", "pre", 1*minMs)
	in = addPool(in, "showb", "preB", 30*sec)
	in.BreakTemplates = []domain.BreakTemplate{
		singleStepTemplate("generic-pre", domain.FillerPreRoll, 0, "generic", nil),
		singleStepTemplate("showb-pre", domain.FillerPreRoll, 0, "showb", []string{"Show B"}),
	}
	entries := runEndless(in, 4*time.Hour)

	// Show A gets the generic preroll, Show B its own.
	want := "pre m0 preB m1 preB m2"
	if got := seq(entries); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestBreakTemplate_SubjectOnThePostrollNamesTheProgramThatAired(t *testing.T) {
	in := subjectInput()
	in = addPool(in, "generic", "post", 1*minMs)
	in = addPool(in, "showb", "postB", 30*sec)
	in.BreakTemplates = []domain.BreakTemplate{
		singleStepTemplate("generic-post", domain.FillerPostRoll, 0, "generic", nil),
		singleStepTemplate("showb-post", domain.FillerPostRoll, 0, "showb", []string{"Show B"}),
	}
	entries := runEndless(in, 4*time.Hour)
	want := "m0 post m1 postB m2 postB"
	if got := seq(entries); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// A filtered template that matches nothing at a boundary must leave the
// boundary to the unfiltered template of the same scope, not to nothing: an
// empty break is a hole in the grid the author never asked for.
func TestBreakTemplate_SubjectMissFallsBackToTheGenericTemplate(t *testing.T) {
	in := subjectInput()
	in = addPool(in, "generic", "mid", 2*minMs)
	in = addPool(in, "showz", "bumperZ", 1*minMs)
	in.BreakTemplates = []domain.BreakTemplate{
		singleStepTemplate("generic-mid", domain.FillerMidRoll, 0, "generic", nil),
		singleStepTemplate("showz-mid", domain.FillerMidRoll, 0, "showz", []string{"Show Z"}),
	}
	entries := runEndless(in, 4*time.Hour)
	want := "m0 mid m1 mid m2"
	if got := seq(entries); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
	if strings.Contains(seq(entries), "bumperZ") {
		t.Fatalf("a template for another series aired: %q", seq(entries))
	}
}

// The in-episode break of a split programme is the programme's own: a midroll
// filtered to its series airs inside it (cuts.go reuses the midroll source).
func TestBreakTemplate_SubjectMatchesInsideASplitProgram(t *testing.T) {
	templates := []domain.BreakTemplate{
		singleStepTemplate("generic-mid", domain.FillerMidRoll, 0, "generic", nil),
		singleStepTemplate("showb-mid", domain.FillerMidRoll, 0, "showb", []string{"Show B"}),
	}
	at := t0.Add(time.Hour)
	if _, tm := resolveBreak(nil, templates, domain.FillerMidRoll, "rot", "chan1", at, time.UTC, domain.SeriesRef{Title: "Show B"}, domain.SeriesRef{}); tm == nil || tm.ID != "showb-mid" {
		t.Fatalf("a Show B boundary picked %v, want showb-mid", tm)
	}
	if _, tm := resolveBreak(nil, templates, domain.FillerMidRoll, "rot", "chan1", at, time.UTC, domain.SeriesRef{Title: "Show A"}, domain.SeriesRef{}); tm == nil || tm.ID != "generic-mid" {
		t.Fatalf("a Show A boundary picked %v, want generic-mid", tm)
	}
}
