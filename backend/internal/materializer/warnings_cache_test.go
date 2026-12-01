package materializer

import (
	"context"
	"fmt"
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
