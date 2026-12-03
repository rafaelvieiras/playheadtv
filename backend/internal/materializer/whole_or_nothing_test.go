package materializer

import (
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// issue162Slot is a pinned occurrence of slot minutes holding a manual block of
// fixed items, with what an author configures around them: a preroll, a midroll
// between items, a postroll and a tail rule of one-minute bumpers.
func issue162Slot(slot time.Duration, items []string, tailMin int64) channelInput {
	next := t0.Add(slot)
	durations := map[string]int64{"pre": 1 * minMs, "mid": 1 * minMs, "post": 1 * minMs, "tail": tailMin}
	var bis []domain.BlockItem
	for i, id := range items {
		bis = append(bis, domain.BlockItem{ID: "b" + string(rune('0'+i)), BlockID: "blk", Position: i, CatalogItemID: id})
	}
	return channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{
			{ID: "s1", BlockID: "blk", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(t0.UnixMilli()), Active: true},
			{ID: "s2", BlockID: "next", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(next.UnixMilli()), Active: true},
		},
		BlockItems: map[string][]domain.BlockItem{
			"blk":  bis,
			"next": {{ID: "bn", BlockID: "next", Position: 0, CatalogItemID: "nextitem"}},
		},
		CatalogDuration: durations,
		PoolItems: map[string][]domain.FillerPoolItem{
			"prepool":  {{ID: "pp", FillerPoolID: "prepool", CatalogItemID: "pre", Weight: 1}},
			"midpool":  {{ID: "pm", FillerPoolID: "midpool", CatalogItemID: "mid", Weight: 1}},
			"postpool": {{ID: "po", FillerPoolID: "postpool", CatalogItemID: "post", Weight: 1}},
			"tailpool": {{ID: "pt", FillerPoolID: "tailpool", CatalogItemID: "tail", Weight: 1}},
		},
		FillerRules: []domain.FillerRule{
			{ID: "rpre", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerPreRoll, FillerPoolID: "prepool", Selection: domain.SelectionSequential},
			{ID: "rmid", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerMidRoll, FillerPoolID: "midpool", Selection: domain.SelectionSequential},
			{ID: "rpost", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerPostRoll, FillerPoolID: "postpool", Selection: domain.SelectionSequential},
			{ID: "rtail", Scope: domain.ScopeBlock, ScopeID: "blk", Kind: domain.FillerTail, FillerPoolID: "tailpool", Selection: domain.SelectionSequential, MaxFitAttempts: 100},
		},
	}
}

// expectedProgramDuration is how long the whole programme should last: a catalog
// item's duration, or the episode's, for a walked series.
func expectedProgramDuration(in channelInput, itemID string) int64 {
	if d, ok := in.CatalogDuration[itemID]; ok {
		return d
	}
	for _, run := range in.Series {
		for _, ep := range run.episodes {
			if ep.ID == itemID {
				return ep.DurationMs
			}
		}
	}
	return 0
}

// assertNoFragment is the acceptance criterion of issue #162 in one place: no
// program entry ever ends before its own duration, unless it is a segment of a
// split airing whose remaining segments follow in the same slot — which is why
// the segments are added up by split group before they are compared.
func assertNoFragment(t *testing.T, in channelInput, entries []domain.EpgEntry) {
	t.Helper()
	type airing struct{ aired, want int64 }
	byKey := map[string]*airing{}
	var order []string
	for _, e := range entries {
		if e.Kind != domain.EpgProgram {
			continue
		}
		key := e.CatalogItemID
		if e.SplitGroup != nil {
			key += "|" + *e.SplitGroup
		}
		a, ok := byKey[key]
		if !ok {
			want := expectedProgramDuration(in, e.CatalogItemID)
			if want == 0 {
				continue
			}
			a = &airing{want: want}
			byKey[key] = a
			order = append(order, key)
		}
		a.aired += e.EndAt - e.StartAt
	}
	for _, k := range order {
		a := byKey[k]
		if a.aired < a.want {
			t.Fatalf("%s aired %s of a %s programme: a piece of it is on the guide",
				k, time.Duration(a.aired)*time.Millisecond, time.Duration(a.want)*time.Millisecond)
		}
	}
}

// TestExpand_NoProgrammeAirsAsAPiece runs the invariant over every shape the
// package uses for a slot that cannot hold the next programme: a pinned block
// whose next item is too long (#108's case), a pinned block of series whose next
// episode does not fit (#145's), a band whose visit ends by its own amount, and
// the same shapes with the retired policy still stored.
func TestExpand_NoProgrammeAirsAsAPiece(t *testing.T) {
	for _, tc := range []struct {
		name  string
		shape func() channelInput
	}{
		{"a pinned block whose next item is too long", func() channelInput { return cutShape("") }},
		{"the same with the retired cut stored", func() channelInput { return cutShape(domain.TailPolicyCut) }},
		{"a series block whose next episode does not fit", func() channelInput {
			return seriesCutShape(false, domain.TailPolicyFiller, cutOffsets)
		}},
		{"a series block whose next episode does not fit, cut stored", func() channelInput {
			return seriesCutShape(false, domain.TailPolicyCut, cutOffsets)
		}},
		{"a band whose visit ends by its own amount", func() channelInput {
			return bandSlotInput(30*time.Minute, 21*minMs)
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			in := tc.shape()
			entries := expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState())
			assertNoFragment(t, in, entries)
		})
	}
}

// TestExpand_ShedsTheBreaksToFitTheNextItemWhole is issue #162's step two on the
// pinned path: an item that does not fit with its in-episode breaks, but does fit
// without them, airs whole and gives the breaks up — instead of being dropped and
// leaving the slot to the bumpers.
func TestExpand_ShedsTheBreaksToFitTheNextItemWhole(t *testing.T) {
	// A 68-minute slot: a 30-minute item with three 2-minute breaks of its own
	// (36 minutes), the 2-minute break between the two items, and a 24-minute item
	// whose planner puts three breaks of 2 minutes in it too. With them the second
	// item needs 30 minutes and 28 are left; without them it needs 24, which is
	// what it airs.
	in := issue162Slot(68*time.Minute, []string{"p30", "p24"}, 1*minMs)
	in.CatalogDuration["p30"] = 30 * minMs
	in.CatalogDuration["p24"] = 24 * minMs
	in.CatalogDuration["nextitem"] = 30 * minMs
	// Each in-episode break is two minutes of the midroll pool, the same break
	// the block airs between its items.
	in.CatalogDuration["mid"] = 2 * minMs
	in.CutPlanner = fixedCuts{6 * minMs, 12 * minMs, 18 * minMs}

	sinks := newWarningSinks()
	sinks.arm(&in)
	entries := expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState())
	assertNoFragment(t, in, entries)

	var airedP24 int64
	for _, e := range entries {
		if e.Kind == domain.EpgProgram && e.CatalogItemID == "p24" {
			airedP24 += e.EndAt - e.StartAt
		}
	}
	if airedP24 != 24*minMs {
		t.Fatalf("p24 aired %s, want the whole 24 minutes once its breaks were given up",
			time.Duration(airedP24)*time.Millisecond)
	}
	warnings := channelWarnings(in, sinks)
	var shed *Warning
	for i := range warnings {
		if warnings[i].Kind == WarningBreaksShed {
			shed = &warnings[i]
		}
	}
	if shed == nil {
		t.Fatalf("got %+v, want a breaks-shed warning for the item that gave its breaks up", warnings)
	}
	if !strings.Contains(shed.Message, "given up") || shed.BlockID != "blk" {
		t.Fatalf("message = %q (block %s), want it to point at blk and say the breaks were given up", shed.Message, shed.BlockID)
	}
}

// TestExpand_AutoFitGivesUpTheSignoffToFitAnotherProgramme is issue #162's
// auto_fit: a 26-minute slot holding two 12-minute items and a 1-minute postroll
// fits only the first item while the sign-off is reserved. With auto_fit the
// block ends on the second item instead, and says so.
func TestExpand_AutoFitGivesUpTheSignoffToFitAnotherProgramme(t *testing.T) {
	expand := func(autoFit bool) ([]domain.EpgEntry, *shedFindings) {
		in := issue162Slot(26*time.Minute, []string{"p12", "p12b"}, 1*minMs)
		in.CatalogDuration["p12"] = 12 * minMs
		in.CatalogDuration["p12b"] = 12 * minMs
		in.CatalogDuration["nextitem"] = 30 * minMs
		if autoFit {
			in.AutoFit = map[string]bool{"blk": true}
		}
		sinks := newWarningSinks()
		sinks.arm(&in)
		return expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), sinks.sheds
	}

	// Only the slot's own span: the window expanded is a week, and the block
	// after it airs programming of its own.
	slotEnd := t0.Add(26 * time.Minute).UnixMilli()
	programmes := func(entries []domain.EpgEntry) []string {
		var out []string
		for _, e := range entries {
			if e.Kind == domain.EpgProgram && e.StartAt < slotEnd {
				out = append(out, e.CatalogItemID)
			}
		}
		return out
	}

	off, offSheds := expand(false)
	if got := programmes(off); len(got) != 1 || got[0] != "p12" {
		t.Fatalf("auto_fit off aired %v, want only the first item", got)
	}
	if len(offSheds.warnings()) != 0 {
		t.Fatalf("auto_fit off harvested %+v, want no breaks shed", offSheds.warnings())
	}

	on, onSheds := expand(true)
	if got := programmes(on); len(got) != 2 || got[0] != "p12" || got[1] != "p12b" {
		t.Fatalf("auto_fit on aired %v, want both items", got)
	}
	slot := entriesInWindow(on, t0, t0.Add(26*time.Minute))
	if _, _, postrolls, _ := byKind(slot); len(postrolls) != 0 {
		t.Fatalf("auto_fit kept %d postroll(s), want the sign-off given up", len(postrolls))
	}
	if got, want := spanEnd(slot).UnixMilli(), t0.Add(26*time.Minute).UnixMilli(); got != want {
		t.Fatalf("the block ends at %s, want the boundary %s",
			time.UnixMilli(got).Format("15:04:05"), time.UnixMilli(want).Format("15:04:05"))
	}
	sheds := onSheds.warnings()
	if len(sheds) != 1 || !strings.Contains(sheds[0].Message, "postroll") {
		t.Fatalf("got %+v, want one breaks-shed warning naming the postroll", sheds)
	}
}

// TestFillerShareWarnings_ReportsABlockThatAirsMostlyFiller pins the threshold
// and the numbers the message has to carry (issue #162): "too much filler" on its
// own gives an author nothing to act on.
func TestFillerShareWarnings_ReportsABlockThatAirsMostlyFiller(t *testing.T) {
	programme := func(ms int64) domain.EpgEntry {
		return domain.EpgEntry{Kind: domain.EpgProgram, StartAt: 0, EndAt: ms}
	}
	filler := func(ms int64) domain.EpgEntry {
		return domain.EpgEntry{Kind: domain.EpgTail, StartAt: 0, EndAt: ms}
	}

	var found []occupancy
	// 12 minutes of programme and 18 of filler in a 30-minute slot: 60%.
	noteOccupancy(&found, "blk", 30*time.Minute, []domain.EpgEntry{programme(12 * minMs), filler(18 * minMs)})
	// 18 minutes of programme and 12 of filler in the same slot: 40%, which is
	// the line, not past it.
	noteOccupancy(&found, "ok", 30*time.Minute, []domain.EpgEntry{programme(18 * minMs), filler(12 * minMs)})
	// 19 and 11: 36.7%, comfortably below.
	noteOccupancy(&found, "fine", 30*time.Minute, []domain.EpgEntry{programme(19 * minMs), filler(11 * minMs)})

	warnings := channelInput{}.fillerShareWarnings(found)
	if len(warnings) != 1 {
		t.Fatalf("got %d warnings (%+v), want one for the block above the line", len(warnings), warnings)
	}
	w := warnings[0]
	if w.Kind != WarningFillerShare || w.BlockID != "blk" {
		t.Fatalf("warning = %+v, want a filler-share warning for blk", w)
	}
	for _, want := range []string{"30.0 min long", "12.0 min of programme", "18.0 min of filler", "auto fit"} {
		if !strings.Contains(w.Message, want) {
			t.Errorf("message %q does not say %q", w.Message, want)
		}
	}
}

// A slot that airs no programme at all is not this warning's business: the
// tail-filler and unfilled-slot warnings already cover it, and duplicating them
// would bury the case this one exists for.
func TestFillerShareWarnings_IgnoresASlotWithNoProgramme(t *testing.T) {
	var found []occupancy
	noteOccupancy(&found, "blk", 30*time.Minute, []domain.EpgEntry{
		{Kind: domain.EpgTail, StartAt: 0, EndAt: 30 * minMs},
	})
	if got := (channelInput{}).fillerShareWarnings(found); len(got) != 0 {
		t.Fatalf("got %+v, want nothing for a slot with no programme", got)
	}
}
