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
