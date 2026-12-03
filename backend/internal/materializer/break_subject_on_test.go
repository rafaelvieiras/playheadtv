package materializer

import (
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// subjectOnTemplate is singleStepTemplate with the side of the boundary its
// series filter reads (issue #165).
func subjectOnTemplate(id string, kind domain.FillerKind, position int, poolID string, subject []string, on domain.SubjectOn) domain.BreakTemplate {
	t := singleStepTemplate(id, kind, position, poolID, subject)
	t.SubjectOn = on
	return t
}

// A template that reads the next side airs before the series it names, which is
// what an "a seguir, X" bumper needs: the clip names the show that has not
// started yet (issue #165). The mirror of
// TestBreakTemplate_SubjectPicksTheSeriesBumperAndKeepsTheGenericOne, shifted by
// one programme: m1 and m2 are Show B, so the bumper now airs after m0 and after
// m1, and the generic one after m2.
func TestBreakTemplate_SubjectOnNextAirsBeforeTheSeriesItNames(t *testing.T) {
	in := subjectInput()
	in = addPool(in, "generic", "mid", 2*minMs)
	in = addPool(in, "showb", "bumperB", 1*minMs)
	in.BreakTemplates = []domain.BreakTemplate{
		subjectOnTemplate("generic-mid", domain.FillerMidRoll, 0, "generic", nil, domain.SubjectOnNext),
		subjectOnTemplate("showb-mid", domain.FillerMidRoll, 5, "showb", []string{"Show B"}, domain.SubjectOnNext),
	}
	entries := runEndless(in, 6*time.Hour+30*time.Minute)

	want := "m0 bumperB m1 bumperB m2 mid m0 bumperB m1 bumperB m2"
	if got := seq(entries); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// The same configuration read from the ended side (and with no subject_on at
// all, which is the same thing) keeps the behaviour it had before the column
// existed.
func TestBreakTemplate_SubjectOnEndedIsTheDefault(t *testing.T) {
	in := subjectInput()
	in = addPool(in, "generic", "mid", 2*minMs)
	in = addPool(in, "showb", "bumperB", 1*minMs)
	in.BreakTemplates = []domain.BreakTemplate{
		singleStepTemplate("generic-mid", domain.FillerMidRoll, 0, "generic", nil),
		subjectOnTemplate("showb-mid", domain.FillerMidRoll, 5, "showb", []string{"Show B"}, ""),
	}
	entries := runEndless(in, 6*time.Hour+30*time.Minute)

	want := "m0 mid m1 bumperB m2 bumperB m0 mid m1 bumperB m2"
	if got := seq(entries); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// A preroll sits before the programme about to air, so both sides of it are that
// programme: a template that reads the next side behaves exactly like the one
// that reads the ended side, which is what every preroll template has always
// been matched against.
func TestBreakTemplate_SubjectOnNextPrerollNamesTheProgramAboutToAir(t *testing.T) {
	in := subjectInput()
	in = addPool(in, "generic", "pre", 1*minMs)
	in = addPool(in, "showb", "preB", 30*sec)
	in.BreakTemplates = []domain.BreakTemplate{
		subjectOnTemplate("generic-pre", domain.FillerPreRoll, 0, "generic", nil, domain.SubjectOnNext),
		subjectOnTemplate("showb-pre", domain.FillerPreRoll, 0, "showb", []string{"Show B"}, domain.SubjectOnNext),
	}
	entries := runEndless(in, 4*time.Hour)

	want := "pre m0 preB m1 preB m2"
	if got := seq(entries); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// The postroll that closes a block is picked before the walk knows what follows
// it, so the next side is unknown there and a template that reads it matches
// nothing at all — the boundary keeps the unfiltered template (issue #165). This
// is the difference between a filter that fails closed on the grid and one that
// fails open onto the wrong bumper.
func TestBreakTemplate_SubjectOnNextPostrollFallsThroughToTheGenericOne(t *testing.T) {
	in := subjectInput()
	in = addPool(in, "generic", "post", 1*minMs)
	in = addPool(in, "showb", "postB", 30*sec)
	in.BreakTemplates = []domain.BreakTemplate{
		subjectOnTemplate("generic-post", domain.FillerPostRoll, 0, "generic", nil, domain.SubjectOnNext),
		subjectOnTemplate("showb-post", domain.FillerPostRoll, 0, "showb", []string{"Show B"}, domain.SubjectOnNext),
	}
	entries := runEndless(in, 4*time.Hour)

	want := "m0 post m1 post m2 post"
	if got := seq(entries); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// An in-episode midroll sits inside one programme, so both sides of it are that
// programme: a filter on the next side reads the show being split, never the
// item after it (issue #165).
func TestBreakTemplate_SubjectOnNextInsideASplitProgramReadsTheProgramBeingSplit(t *testing.T) {
	templates := []domain.BreakTemplate{
		subjectOnTemplate("generic-mid", domain.FillerMidRoll, 0, "generic", nil, domain.SubjectOnNext),
		subjectOnTemplate("showb-mid", domain.FillerMidRoll, 0, "showb", []string{"Show B"}, domain.SubjectOnNext),
	}
	at := t0.Add(time.Hour)

	// cuts.go hands the same programme down both sides.
	if _, tm := resolveBreak(nil, templates, domain.FillerMidRoll, "rot", "chan1", at, time.UTC, domain.SeriesRef{Title: "Show B"}, domain.SeriesRef{Title: "Show B"}); tm == nil || tm.ID != "showb-mid" {
		t.Fatalf("an in-episode Show B boundary picked %v, want showb-mid", tm)
	}
	if _, tm := resolveBreak(nil, templates, domain.FillerMidRoll, "rot", "chan1", at, time.UTC, domain.SeriesRef{Title: "Show A"}, domain.SeriesRef{Title: "Show A"}); tm == nil || tm.ID != "generic-mid" {
		t.Fatalf("an in-episode Show A boundary picked %v, want generic-mid", tm)
	}
}

// The two sides are read independently: at one boundary the ended side answers
// one template and the next side another, and only one of them airs — the two
// filters never stack.
func TestBreakTemplate_SubjectOnReadsOnlyItsOwnSide(t *testing.T) {
	templates := []domain.BreakTemplate{
		subjectOnTemplate("ended-showa", domain.FillerMidRoll, 0, "a", []string{"Show A"}, domain.SubjectOnEnded),
		subjectOnTemplate("next-showb", domain.FillerMidRoll, 0, "b", []string{"Show B"}, domain.SubjectOnNext),
	}
	at := t0.Add(time.Hour)
	// Boundary Show A -> Show B matches both templates; the ended one wins on
	// position and only one break is resolved.
	_, tm := resolveBreak(nil, templates, domain.FillerMidRoll, "rot", "chan1", at, time.UTC, domain.SeriesRef{Title: "Show A"}, domain.SeriesRef{Title: "Show B"})
	if tm == nil || tm.ID != "ended-showa" {
		t.Fatalf("boundary A->B picked %v, want ended-showa", tm)
	}

	// Boundary Show Z -> Show B matches only the next-side template.
	if _, tm := resolveBreak(nil, templates, domain.FillerMidRoll, "rot", "chan1", at, time.UTC, domain.SeriesRef{Title: "Show Z"}, domain.SeriesRef{Title: "Show B"}); tm == nil || tm.ID != "next-showb" {
		t.Fatalf("boundary Z->B picked %v, want next-showb", tm)
	}
}

// A window still wins over the subject: the ladder order is untouched by the
// side a template reads (issue #121).
func TestBreakTemplate_SubjectOnKeepsTheWindowBeforeTheSubject(t *testing.T) {
	windowed := subjectOnTemplate("windowed", domain.FillerMidRoll, 9, "b", []string{"Show B"}, domain.SubjectOnNext)
	start, end := "00:00", "23:59"
	windowed.WindowStartLocal, windowed.WindowEndLocal = &start, &end
	templates := []domain.BreakTemplate{
		subjectOnTemplate("ended-showa", domain.FillerMidRoll, 0, "a", []string{"Show A"}, domain.SubjectOnEnded),
		windowed,
	}
	at := t0.Add(time.Hour)
	if _, tm := resolveBreak(nil, templates, domain.FillerMidRoll, "rot", "chan1", at, time.UTC, domain.SeriesRef{Title: "Show A"}, domain.SeriesRef{Title: "Show B"}); tm == nil || tm.ID != "windowed" {
		t.Fatalf("picked %v, want windowed", tm)
	}
}
