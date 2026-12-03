package domain

import "testing"

func TestSeriesRef_MatchesSeries(t *testing.T) {
	ref := SeriesRef{ExternalID: "ext-1", Title: "Power Rangers"}
	cases := []struct {
		key  string
		want bool
	}{
		{"ext-1", true},
		{"Power Rangers", true},
		{"power rangers", true},
		{"  Power Rangers  ", true},
		{"POWER RANGERS", true},
		{"Power Ranger", false},
		{"ext-2", false},
		{"", false},
		{"   ", false},
	}
	for _, tc := range cases {
		if got := ref.MatchesSeries(tc.key); got != tc.want {
			t.Errorf("MatchesSeries(%q) = %v, want %v", tc.key, got, tc.want)
		}
	}
}

func TestSeriesRef_MatchesSeriesTitleOnly(t *testing.T) {
	// A source that sends no external id still matches by title.
	ref := SeriesRef{Title: "Dexter"}
	if !ref.MatchesSeries("dexter") {
		t.Error("a title-only ref did not match its title")
	}
	if ref.MatchesSeries("") {
		t.Error("an empty key matched a ref")
	}
	if (SeriesRef{}).MatchesSeries("Dexter") {
		t.Error("the zero ref matched a key")
	}
}

func TestBreakTemplate_MatchesSubject(t *testing.T) {
	show := SeriesRef{Title: "Power Rangers"}
	other := SeriesRef{Title: "Dexter"}

	unfiltered := BreakTemplate{}
	if unfiltered.HasSubject() {
		t.Fatal("the zero template claims a subject")
	}
	if !unfiltered.MatchesSubject(show) || !unfiltered.MatchesSubject(other) || !unfiltered.MatchesSubject(SeriesRef{}) {
		t.Error("a template without a subject must match every boundary")
	}

	filtered := BreakTemplate{SubjectSeries: []string{"Dexter", "power rangers"}}
	if !filtered.HasSubject() {
		t.Fatal("a template with series names claims no subject")
	}
	if !filtered.MatchesSubject(show) {
		t.Error("matched nothing for a named series")
	}
	if !filtered.MatchesSubject(other) {
		t.Error("matched nothing for the second named series")
	}
	if filtered.MatchesSubject(SeriesRef{Title: "Tom & Jerry"}) {
		t.Error("matched a series it does not name")
	}
	if filtered.MatchesSubject(SeriesRef{}) {
		t.Error("a filtered template matched a boundary with no series")
	}
}

func TestSubjectOn_OrIsEndedForAnEmptyValue(t *testing.T) {
	if got := SubjectOn("").Or(); got != SubjectOnEnded {
		t.Fatalf(`SubjectOn("").Or() = %q, want %q`, got, SubjectOnEnded)
	}
	if got := SubjectOn("next").Or(); got != SubjectOnNext {
		t.Fatalf(`SubjectOn("next").Or() = %q, want %q`, got, SubjectOnNext)
	}
	for _, tc := range []struct {
		in   SubjectOn
		want bool
	}{
		{"", true}, {SubjectOnEnded, true}, {SubjectOnNext, true},
		{"Next", false}, {"before", false}, {" next", false},
	} {
		if got := ValidSubjectOn(tc.in); got != tc.want {
			t.Fatalf("ValidSubjectOn(%q) = %v, want %v", tc.in, got, tc.want)
		}
	}
}

// The two programmes of a boundary are read independently, and a template
// without a subject applies whichever side it would have read.
func TestBreakTemplate_MatchesBoundary(t *testing.T) {
	ended := SeriesRef{Title: "Ended Show"}
	next := SeriesRef{Title: "Next Show"}
	for _, tc := range []struct {
		name    string
		subject []string
		on      SubjectOn
		want    bool
	}{
		{"no subject matches the ended side", nil, SubjectOnEnded, true},
		{"no subject matches the next side", nil, SubjectOnNext, true},
		{"ended names the programme that aired", []string{"Ended Show"}, SubjectOnEnded, true},
		{"ended does not read the next programme", []string{"Next Show"}, SubjectOnEnded, false},
		{"next names the programme about to air", []string{"Next Show"}, SubjectOnNext, true},
		{"next does not read the ended programme", []string{"Ended Show"}, SubjectOnNext, false},
		{"an empty subject_on reads the ended side", []string{"Ended Show"}, "", true},
		{"an empty subject_on does not read the next side", []string{"Next Show"}, "", false},
	} {
		tmpl := BreakTemplate{SubjectSeries: tc.subject, SubjectOn: tc.on}
		if got := tmpl.MatchesBoundary(ended, next); got != tc.want {
			t.Fatalf("%s: MatchesBoundary = %v, want %v", tc.name, got, tc.want)
		}
	}
}

// An unknown side is the zero ref, which no named series matches — that is what
// makes a next-side filter fall through instead of matching the wrong bumper.
func TestBreakTemplate_MatchesBoundaryWithAnUnknownSide(t *testing.T) {
	tmpl := BreakTemplate{SubjectSeries: []string{"Next Show"}, SubjectOn: SubjectOnNext}
	if tmpl.MatchesBoundary(SeriesRef{Title: "Next Show"}, SeriesRef{}) {
		t.Fatal("a next-side filter matched a boundary with no next programme")
	}
	generic := BreakTemplate{}
	if !generic.MatchesBoundary(SeriesRef{Title: "Next Show"}, SeriesRef{}) {
		t.Fatal("an unfiltered template did not match a boundary with no next programme")
	}
}
