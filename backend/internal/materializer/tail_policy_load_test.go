package materializer

import (
	"context"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// TestLoadChannelInput_ReadsTheBlockTailPolicy pins the column plumbing: the
// policy is stored per block and read by the loader, and storage.scan maps a row
// by the snake case of the struct field name (it ignores struct tags). Declaring
// the field as `TailPoli` with a `db:"tail_policy"` tag scanned nothing, so
// block.tail_policy was stored, returned by the API and never seen by the
// materializer for as long as it existed.
func TestLoadChannelInput_ReadsTheBlockTailPolicy(t *testing.T) {
	f := newFixture(t)
	f.createCatalogItem(t, "m0", 24*60*1000)
	f.createChannel(t, "chan1", "UTC")
	f.createDynamicBlock(t, "blk")
	f.addBlockItem(t, "bi0", "blk", 0, "m0")
	f.createSchedule(t, "sched1")
	f.assignChannelSchedule(t, "chan1", "sched1")
	f.createContinuousScheduleItem(t, "cont", "sched1", "blk")
	if err := f.db.Exec(context.Background(),
		"UPDATE block SET tail_policy = 'cut', tail_cut_limit_ms = 1200000 WHERE id = 'blk'"); err != nil {
		t.Fatalf("set tail policy: %v", err)
	}

	mat := New(f.db, 24*time.Hour)
	ch := channelByID(t, f, "chan1")
	in, err := mat.loadChannelInput(context.Background(), ch, f.tenantID, newCatalogDurationCache(f.db), time.Now().UTC(), time.Now().UTC(), false)
	if err != nil {
		t.Fatalf("loadChannelInput: %v", err)
	}

	got, ok := in.TailPolicies["blk"]
	if !ok {
		t.Fatalf("got %+v, want the block's policy loaded", in.TailPolicies)
	}
	// The row says 'cut', which is retired: the loader resolves it to the filler
	// the expansion will really use (issue #162) and reports the row through the
	// loader's warnings, which is what an operator edits to stop the report.
	if got != domain.TailPolicyFiller {
		t.Fatalf("got %q, want the retired cut resolved to %q", got, domain.TailPolicyFiller)
	}
	var reported bool
	for _, w := range in.Warnings {
		if w.Kind == WarningTailPolicyRetired && w.BlockID == "blk" {
			reported = true
		}
	}
	if !reported {
		t.Fatalf("got %+v, want a tail-policy-retired warning naming the block", in.Warnings)
	}
}
