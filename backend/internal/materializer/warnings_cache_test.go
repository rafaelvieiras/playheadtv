package materializer

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
	"github.com/rafaelvieiras/playheadtv/backend/internal/storage"
)

// countingDB counts the statements a caller sends to the store, so a test can
// tell "asked the database again" from "answered from memory" without timing
// anything.
type countingDB struct {
	storage.DB
	queries int
}

func (c *countingDB) Query(ctx context.Context, dest any, query string, args ...any) error {
	c.queries++
	return c.DB.Query(ctx, dest, query, args...)
}

func (c *countingDB) Exec(ctx context.Context, query string, args ...any) error {
	c.queries++
	return c.DB.Exec(ctx, query, args...)
}

// warningsFixture is a channel whose every visit squeezes its budget, so
// computing the warnings always does real work (a load plus an expansion) and a
// cached answer is visibly different from a computed one.
func warningsFixture(t *testing.T) (*testFixture, *countingDB, *Materializer) {
	t.Helper()
	f := newFixture(t)
	for i := 1; i <= 3; i++ {
		f.createEpisode(t, fmt.Sprintf("s%d", i), "Show", 1, i, 40*60*1000)
	}
	f.createChannel(t, "chan1", "UTC")
	f.createBlock(t, "blk")
	f.addSeriesBlockItemWithAmount(t, "sbi", "blk", 0, `{"mode":"duration","minutes":30}`)
	f.createSchedule(t, "sched1")
	f.assignChannelSchedule(t, "chan1", "sched1")
	f.createWeeklyScheduleItem(t, "w1", "sched1", "blk", 0, "21:00")
	f.setScheduleItemDuration(t, "w1", 240)
	// The materializer keys its answers on the tenant's revision, which a run
	// creates. Seeding it here keeps the test about the cache.
	if err := f.db.Exec(context.Background(),
		"INSERT INTO epg_revision (tenant_id, revision, valid_until, updated_at) VALUES (?, 7, 0, 0)", f.tenantID,
	); err != nil {
		t.Fatal(err)
	}
	counter := &countingDB{DB: f.db}
	return f, counter, New(counter, 7*24*time.Hour)
}

func channelByID(t *testing.T, f *testFixture, id string) domain.Channel {
	t.Helper()
	var ch domain.Channel
	if err := f.db.Query(context.Background(), &ch, "SELECT "+channelColumns+" FROM channel WHERE id = ?", id); err != nil {
		t.Fatal(err)
	}
	return ch
}

// TestWarningsIsServedFromTheCacheUntilTheConfigurationChanges pins the whole
// point of the cache (issue #135): the admin UI asks for the warnings again
// after every authoring edit, and the answer only changes when the
// configuration does.
func TestWarningsIsServedFromTheCacheUntilTheConfigurationChanges(t *testing.T) {
	f, counter, mat := warningsFixture(t)
	ctx := context.Background()
	ch := channelByID(t, f, "chan1")

	first, err := mat.Warnings(ctx, f.tenantID, ch)
	if err != nil {
		t.Fatal(err)
	}
	computed := counter.queries
	if computed < 5 {
		t.Fatalf("the first call made %d queries, expected a real load", computed)
	}
	if len(first) == 0 {
		t.Fatal("no warnings to cache")
	}

	counter.queries = 0
	second, err := mat.Warnings(ctx, f.tenantID, ch)
	if err != nil {
		t.Fatal(err)
	}
	// One statement: reading the revision the answer is keyed on.
	if counter.queries != 1 {
		t.Fatalf("the second call made %d queries, want 1 (the revision lookup)", counter.queries)
	}
	if len(second) != len(first) || second[0].Kind != first[0].Kind || second[0].Message != first[0].Message {
		t.Fatalf("cached answer differs: %+v vs %+v", second, first)
	}

	// A caller owns what it gets back: mutating it must not rewrite the copy
	// the next caller receives.
	second[0].Message = "tampered"
	third, err := mat.Warnings(ctx, f.tenantID, ch)
	if err != nil {
		t.Fatal(err)
	}
	if third[0].Message != first[0].Message {
		t.Fatalf("the cache served a mutated slice: %q", third[0].Message)
	}

	// A run bumps the revision: a configuration change that missed Trigger is
	// still picked up within one tick.
	if err := f.db.Exec(ctx, "UPDATE epg_revision SET revision = revision + 1 WHERE tenant_id = ?", f.tenantID); err != nil {
		t.Fatal(err)
	}
	counter.queries = 0
	if _, err := mat.Warnings(ctx, f.tenantID, ch); err != nil {
		t.Fatal(err)
	}
	if counter.queries <= 1 {
		t.Fatalf("a new revision made %d queries, want a recompute", counter.queries)
	}

	// A write drops it, so the answer the operator sees after saving is the one
	// about the configuration they just saved.
	mat.Trigger()
	counter.queries = 0
	if _, err := mat.Warnings(ctx, f.tenantID, ch); err != nil {
		t.Fatal(err)
	}
	if counter.queries <= 1 {
		t.Fatalf("after Trigger the call made %d queries, want a recompute", counter.queries)
	}
}

// TestWarningsIsNotCachedWithoutARevision: a tenant that was never materialized
// has no epg_revision row, and a cache keyed on a zero would never age. The
// call still answers, it just does not remember.
func TestWarningsIsNotCachedWithoutARevision(t *testing.T) {
	f, counter, mat := warningsFixture(t)
	ctx := context.Background()
	if err := f.db.Exec(ctx, "DELETE FROM epg_revision"); err != nil {
		t.Fatal(err)
	}
	ch := channelByID(t, f, "chan1")
	for i := 0; i < 2; i++ {
		if _, err := mat.Warnings(ctx, f.tenantID, ch); err != nil {
			t.Fatal(err)
		}
	}
	if counter.queries < 10 {
		t.Fatalf("%d queries for two calls, want both computed", counter.queries)
	}
}

// renderedWarnings is a stable, order-insensitive view of a list, for comparing
// two answers about the same configuration.
func renderedWarnings(warnings []Warning) []string {
	out := make([]string, 0, len(warnings))
	for _, w := range warnings {
		out = append(out, w.Kind+"|"+w.BlockID+"|"+w.BlockItemID+"|"+w.Message)
	}
	sort.Strings(out)
	return out
}

// TestTheRunPublishesTheListSoReadingItCostsNothing: the materialization pass
// already loads the channel and already knows which visits it had to squeeze, so
// it publishes what it found and the read the admin UI makes afterwards is a map
// hit (issue #135). The list is the same one a compute would produce — one
// definition, so a cached answer and a fresh one cannot drift apart.
func TestTheRunPublishesTheListSoReadingItCostsNothing(t *testing.T) {
	f, counter, mat := warningsFixture(t)
	ctx := context.Background()
	ch := channelByID(t, f, "chan1")

	if err := mat.ResetChannel(ctx, f.tenantID, ch); err != nil {
		t.Fatal(err)
	}

	counter.queries = 0
	served, err := mat.Warnings(ctx, f.tenantID, ch)
	if err != nil {
		t.Fatal(err)
	}
	if counter.queries != 1 {
		t.Fatalf("the read after a run made %d queries, want 1 (the revision lookup)", counter.queries)
	}
	if len(served) == 0 {
		t.Fatal("the run published no warnings for a channel whose visits squeeze their budget")
	}

	mat.warnings.dropAll()
	computed, err := mat.Warnings(ctx, f.tenantID, ch)
	if err != nil {
		t.Fatal(err)
	}
	got, want := renderedWarnings(served), renderedWarnings(computed)
	if len(got) != len(want) {
		t.Fatalf("the run published %d warnings, a compute produced %d:\n%v\n%v", len(got), len(want), got, want)
	}
	for i := range got {
		if got[i] != want[i] {
			t.Fatalf("published and computed lists differ:\n%v\n%v", got, want)
		}
	}
}

// TestAChannelTheRunDidNotReachIsComputedOnDemand: the revision only matches for
// channels whose list the run published, so a channel that failed or was cut off
// by the run budget still answers — it just pays for the load.
func TestAChannelTheRunDidNotReachIsComputedOnDemand(t *testing.T) {
	f, counter, mat := warningsFixture(t)
	ctx := context.Background()
	ch := channelByID(t, f, "chan1")
	if err := mat.ResetChannel(ctx, f.tenantID, ch); err != nil {
		t.Fatal(err)
	}
	// A channel created after the run: its id was never published.
	f.createChannelWithNumber(t, "chan2", 2, "UTC")
	mat.warnings.dropAll()
	counter.queries = 0
	if _, err := mat.Warnings(ctx, f.tenantID, channelByID(t, f, "chan2")); err != nil {
		t.Fatal(err)
	}
	if counter.queries <= 1 {
		t.Fatalf("%d queries, want the list computed", counter.queries)
	}
}

// TestTheRunReportsAnUnfilledSlotItLeftOpen: the empty stretches the pass leaves
// behind are collected by the expansion that produced them, so a slot the block
// cannot fill is reported by the run without a second week-long scan.
func TestTheRunReportsAnUnfilledSlotItLeftOpen(t *testing.T) {
	f, _, mat := warningsFixture(t)
	ctx := context.Background()
	// A block airing one 25-minute programme once inside a 60-minute slot, with
	// no tail and no fallback rule: 35 minutes stay empty before the next
	// occurrence.
	f.createCatalogItem(t, "movie1", 25*60*1000)
	f.createBlock(t, "blk2")
	f.addBlockItem(t, "bi2", "blk2", 0, "movie1")
	// Every day, so the occurrence after the one the residual is measured in is
	// inside the window.
	f.createMultiDayScheduleItem(t, "w2", "sched1", "blk2", domain.Weekdays{0, 1, 2, 3, 4, 5, 6}, "03:00")
	f.setScheduleItemDuration(t, "w2", 60)

	ch := channelByID(t, f, "chan1")
	if err := mat.ResetChannel(ctx, f.tenantID, ch); err != nil {
		t.Fatal(err)
	}
	served, err := mat.Warnings(ctx, f.tenantID, ch)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, w := range served {
		got = append(got, w.Kind+" "+w.BlockItemID)
	}
	if len(served) == 0 {
		t.Fatal("the run published nothing")
	}
	found := false
	for _, w := range served {
		if w.Kind == WarningUnfilledSlot && w.BlockID == "blk2" {
			found = true
			if !strings.Contains(w.Message, "35.0 min") {
				t.Errorf("message does not name the stretch: %q", w.Message)
			}
		}
	}
	if !found {
		t.Fatalf("no unfilled-slot warning for blk2: %v", got)
	}
}
