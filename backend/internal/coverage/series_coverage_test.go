package coverage

import (
	"context"
	"errors"
	"testing"

	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// seriesCoverageDB is airingsDB with the grid a series block item writes over
// two cycles: episodes 1..3 shown in cycle 0, and cycle 1 already started.
func seriesCoverageDB(t *testing.T) *storage.SQLite {
	t.Helper()
	db := digestDB(t)
	seedSeriesAuthoring(t, db)
	// Cycle 0: three episodes, one per slot.
	for i, id := range []string{"c0e1", "c0e2", "c0e3"} {
		seedSeriesEntry(t, db, id, []string{"ep1", "ep2", "ep3"}[i], 1_000_000+int64(i)*1_300_000, 0, i)
	}
	// Cycle 1 starts here: the wrap the answer must read off the grid.
	seedSeriesEntry(t, db, "c1e1", "ep1", 9_000_000, 1, 0)
	return db
}

func TestSeriesCoverageReadsTheWrapOffTheGrid(t *testing.T) {
	db := seriesCoverageDB(t)
	ctx := context.Background()
	if err := Refresh(ctx, db, "t", 0); err != nil {
		t.Fatalf("Refresh: %v", err)
	}

	out, err := LoadSeries(ctx, db, "t", "ms", "show", "", 0)
	if err != nil {
		t.Fatalf("LoadSeries: %v", err)
	}
	if out.MatchedBy != "external_id" {
		t.Errorf("matched_by = %q, want external_id", out.MatchedBy)
	}
	if out.EpisodeCount != 3 || out.EpisodesAiring != 3 {
		t.Errorf("episodes = %d airing of %d, want 3 of 3", out.EpisodesAiring, out.EpisodeCount)
	}
	if out.ShareShown != 1 {
		t.Errorf("share_shown = %v, want 1", out.ShareShown)
	}
	if len(out.Occurrences) != 1 {
		t.Fatalf("occurrences = %+v, want one (ch1 + bi1)", out.Occurrences)
	}
	o := out.Occurrences[0]
	if o.ChannelName != "One" || o.BlockName == nil || *o.BlockName != "Morning" {
		t.Errorf("occurrence = %+v, want channel One of block Morning", o)
	}
	if o.RotationSize != 3 {
		t.Errorf("rotation size = %d, want the series (3)", o.RotationSize)
	}
	if o.Cycle != 1 {
		t.Errorf("cycle = %d, want 1", o.Cycle)
	}
	// Cycle 0 showed the whole rotation, so cycle 1's first entry is the wrap:
	// an exact date, read off the grid.
	if o.ShownBy == nil || *o.ShownBy != 9_000_000 {
		t.Fatalf("shown_by = %v, want the cycle 1 boundary (9000000)", o.ShownBy)
	}
	if o.ShownBySource != ShownByGrid {
		t.Errorf("shown_by_source = %q, want %q", o.ShownBySource, ShownByGrid)
	}
	if len(o.Schedules) != 1 || o.Schedules[0].ScheduleItemID != "si1" || o.Schedules[0].Recurrence != "weekly" {
		t.Errorf("schedules = %+v, want the weekly item si1", o.Schedules)
	}
	if out.ShownBy == nil || *out.ShownBy != 9_000_000 || out.ShownBySource != ShownByGrid {
		t.Errorf("series shown_by = %v (%s), want 9000000 (grid)", out.ShownBy, out.ShownBySource)
	}
}

func TestSeriesCoverageEstimatesFromTheCycleInProgress(t *testing.T) {
	db := digestDB(t)
	seedSeriesAuthoring(t, db)
	// One slot per episode, but the budget only let two of the three air before
	// the window ended: cycle 0 is incomplete, so no wrap exists to read.
	seedSeriesEntry(t, db, "e1", "ep1", 1_000_000, 0, 0)
	seedSeriesEntry(t, db, "e2", "ep2", 2_300_000, 0, 1)

	out, err := LoadSeries(context.Background(), db, "t", "ms", "show", "", 0)
	if err != nil {
		t.Fatalf("LoadSeries: %v", err)
	}
	o := out.Occurrences[0]
	if o.EpisodesInCycle != 2 || o.RotationSize != 3 {
		t.Fatalf("episodes in cycle = %d of rotation %d, want 2 of 3", o.EpisodesInCycle, o.RotationSize)
	}
	// Pace is one 1300s slot per episode, one episode still to go: the walk
	// returns to the first episode two slots after the last one.
	want := int64(2_300_000 + 2*1_300_000)
	if o.ShownBy == nil || *o.ShownBy != want {
		t.Fatalf("shown_by = %v, want %d (last airing + 2 slots)", o.ShownBy, want)
	}
	if o.ShownBySource != ShownByEstimated {
		t.Errorf("shown_by_source = %q, want %q", o.ShownBySource, ShownByEstimated)
	}
	if out.ShareShown >= 1 {
		t.Errorf("share_shown = %v, want less than the whole series", out.ShareShown)
	}
}

func TestSeriesCoverageWithoutAnOccurrence(t *testing.T) {
	db := digestDB(t)
	out, err := LoadSeries(context.Background(), db, "t", "ms", "show", "", 0)
	if err != nil {
		t.Fatalf("LoadSeries: %v", err)
	}
	if out.EpisodeCount != 3 || out.EpisodesAiring != 0 {
		t.Errorf("episodes = %d airing of %d, want 0 of 3", out.EpisodesAiring, out.EpisodeCount)
	}
	if out.ShownBy != nil || out.ShownBySource != ShownByUnscheduled {
		t.Errorf("shown_by = %v (%s), want none (unscheduled)", out.ShownBy, out.ShownBySource)
	}
	if len(out.Occurrences) != 0 {
		t.Errorf("occurrences = %+v, want none", out.Occurrences)
	}
}

func TestSeriesCoverageByTitleSaysSo(t *testing.T) {
	db := seriesCoverageDB(t)
	out, err := LoadSeries(context.Background(), db, "t", "ms", "", "Show", 0)
	if err != nil {
		t.Fatalf("LoadSeries by title: %v", err)
	}
	if out.MatchedBy != "title" {
		t.Errorf("matched_by = %q, want title", out.MatchedBy)
	}
	if out.SeriesExternalID == nil || *out.SeriesExternalID != "show" {
		t.Errorf("series_external_id = %v, want the id the catalogue holds", out.SeriesExternalID)
	}
	if _, err := LoadSeries(context.Background(), db, "t", "ms", "nope", "", 0); !errors.Is(err, ErrSeriesNotFound) {
		t.Errorf("an unknown series returned %v, want ErrSeriesNotFound", err)
	}
}

func TestSeriesCoverageCountsTheSliceNotTheSeries(t *testing.T) {
	db := digestDB(t)
	seedSeriesAuthoring(t, db)
	// The block item names a slice of two episodes: the walk can never show the
	// third, so the rotation is two and the share is of the series.
	if err := db.Exec(context.Background(),
		`UPDATE block_item SET spec = '{"media_source_id":"ms","series_external_id":"show","slice":{"first":2}}' WHERE id = 'bi1'`); err != nil {
		t.Fatalf("seed slice: %v", err)
	}
	seedSeriesEntry(t, db, "e1", "ep1", 1_000_000, 0, 0)
	seedSeriesEntry(t, db, "e2", "ep2", 2_300_000, 0, 1)

	out, err := LoadSeries(context.Background(), db, "t", "ms", "show", "", 0)
	if err != nil {
		t.Fatalf("LoadSeries: %v", err)
	}
	o := out.Occurrences[0]
	if o.RotationSize != 2 {
		t.Fatalf("rotation size = %d, want the slice (2)", o.RotationSize)
	}
	// The slice is complete in the window, so the walk is one slot from wrapping
	// again — not from showing the episode the slice excludes.
	want := int64(2_300_000 + 1_300_000)
	if o.ShownBy == nil || *o.ShownBy != want {
		t.Fatalf("shown_by = %v, want %d", o.ShownBy, want)
	}
	if out.EpisodeCount != 3 {
		t.Errorf("episode count = %d, want the series (3): the slice caps the rotation, not the catalogue", out.EpisodeCount)
	}
}

// seedSeriesAuthoring writes the block, the series block item, the schedule and
// the channel assignment a series occurrence needs.
func seedSeriesAuthoring(t *testing.T, db storage.DB) {
	t.Helper()
	for _, q := range []string{
		`INSERT INTO block (id, tenant_id, name, created_at, updated_at) VALUES ('b1', 't', 'Morning', 1, 1)`,
		`INSERT INTO block_item (id, block_id, position, item_type, spec)
		 VALUES ('bi1', 'b1', 0, 'series', '{"media_source_id":"ms","series_external_id":"show","amount":{"mode":"count","count":1}}')`,
		`INSERT INTO schedule (id, tenant_id, name, created_at, updated_at) VALUES ('s1', 't', 'Weekday', 1, 1)`,
		`INSERT INTO schedule_item (id, tenant_id, schedule_id, block_id, recurrence_type, days_of_week, start_time_local, active, created_at, updated_at)
		 VALUES ('si1', 't', 's1', 'b1', 'weekly', '1', '06:00', 1, 1, 1)`,
		`UPDATE channel SET schedule_id = 's1' WHERE id = 'ch1'`,
	} {
		if err := db.Exec(context.Background(), q); err != nil {
			t.Fatalf("seed series authoring: %v", err)
		}
	}
}

// seedSeriesEntry writes one series airing at a cycle and rotation position.
func seedSeriesEntry(t *testing.T, db storage.DB, id, item string, start int64, cycle, rotIdx int) {
	t.Helper()
	if err := db.Exec(context.Background(),
		`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at,
		                        source_schedule_item_id, source_block_item_id, series_cycle, series_round, rotation_next, generated_at)
		 VALUES (?, 't', 'ch1', 'program', ?, ?, ?, 'si1', 'bi1', ?, 0, ?, 1)`,
		id, item, start, start+1_300_000, cycle, rotIdx+1); err != nil {
		t.Fatalf("seed series entry %s: %v", id, err)
	}
}

// TestSeriesCoverageIgnoresOccurrencesWithoutADate is the label of the answer: an
// occurrence the criteria decide (a collection walk, no series spec) has no
// rotation size and so no date — it must not degrade the date another occurrence
// does have, or the answer would call a projection "undetermined" while printing
// it.
func TestSeriesCoverageIgnoresOccurrencesWithoutADate(t *testing.T) {
	db := digestDB(t)
	seedSeriesAuthoring(t, db)
	// The series block item: one cycle in progress, two of three episodes shown,
	// so there is a date and it is an estimate.
	seedSeriesEntry(t, db, "e1", "ep1", 1_000_000, 0, 0)
	seedSeriesEntry(t, db, "e2", "ep2", 2_300_000, 0, 1)
	// A collection walk that happens to air the same episodes: no block item, no
	// series spec, so nothing measurable.
	for i, item := range []string{"ep3"} {
		if err := db.Exec(context.Background(),
			`INSERT INTO epg_entry (id, tenant_id, channel_id, kind, catalog_item_id, start_at, end_at,
			                        source_block_item_id, series_cycle, generated_at)
			 VALUES (?, 't', 'ch2', 'program', ?, ?, ?, 'coli', 0, 1)`,
			"c"+string(rune('1'+i)), item, 5_000_000, 6_300_000); err != nil {
			t.Fatalf("seed collection airing: %v", err)
		}
	}

	out, err := LoadSeries(context.Background(), db, "t", "ms", "show", "", 0)
	if err != nil {
		t.Fatalf("LoadSeries: %v", err)
	}
	if len(out.Occurrences) != 2 {
		t.Fatalf("occurrences = %d, want the series walk and the collection walk", len(out.Occurrences))
	}
	var estimated, undetermined int
	for _, o := range out.Occurrences {
		switch o.ShownBySource {
		case ShownByEstimated:
			estimated++
		case ShownByUndetermined:
			undetermined++
		}
	}
	if estimated != 1 || undetermined != 1 {
		t.Fatalf("occurrences = %d estimated, %d undetermined, want one of each", estimated, undetermined)
	}
	if out.ShownBy == nil {
		t.Fatal("the series has no shown_by, but one occurrence could measure it")
	}
	if out.ShownBySource != ShownByEstimated {
		t.Errorf("series shown_by_source = %q, want %q: the occurrence without a date must not degrade it",
			out.ShownBySource, ShownByEstimated)
	}
}
