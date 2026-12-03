package materializer

import (
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// seriesCutShape is the shape issue #145 wrote the cut for: a block of series
// items whose round does not close the slot, so the next episode of the rotation
// is what the block's tail policy has to work with. The slot is 60 minutes, the
// episodes are 25 and the planner puts a break every five minutes.
func seriesCutShape(dynamic bool, policy string, cuts fixedCuts) channelInput {
	end := t0.Add(60 * time.Minute)
	return channelInput{
		ChannelID: "chan1", TenantID: "t", Timezone: "UTC",
		ScheduleItems: []domain.ScheduleItem{
			{ID: "s1", BlockID: "blk", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(t0.UnixMilli()), Active: true},
			{ID: "s2", BlockID: "blk2", Recurrence: domain.RecurrenceOnce, StartAt: int64Ptr(end.UnixMilli()), Active: true},
		},
		BlockItems: map[string][]domain.BlockItem{
			"blk":  {seriesBI("sa", "blk")},
			"blk2": {{ID: "b3", BlockID: "blk2", Position: 0, CatalogItemID: "p60"}},
		},
		CatalogDuration: map[string]int64{"p60": 60 * minMs, "filla": 5 * minMs, "fillb": 5 * minMs},
		DynamicBlockIDs: map[string]bool{"blk": dynamic},
		Series:          map[string]*seriesRun{"sa": seriesWalk("a", 4, 25*minMs, domain.SeriesAmount{Mode: domain.AmountCount, Count: 3})},
		CutPlanner:      cuts,
		FillerRules:     []domain.FillerRule{tailRule(1)},
		PoolItems: map[string][]domain.FillerPoolItem{"tailpool": {
			{ID: "x1", FillerPoolID: "tailpool", CatalogItemID: "filla"},
			{ID: "x2", FillerPoolID: "tailpool", CatalogItemID: "fillb"},
		}},
		TailPolicies: map[string]string{"blk": policy},
	}
}

// cutOffsets are the planner's cuts for a 25-minute episode: one every five
// minutes, all of them authored boundaries.
var cutOffsets = fixedCuts{5 * minMs, 10 * minMs, 15 * minMs, 20 * minMs}

// seriesLeftoverAirsNoFragment is the rule issue #162 establishes on a series
// block, manual and dynamic: the episode that does not fit is not aired, and the
// tail filler covers the leftover instead — whatever the stored policy says,
// because the only policy that changes this is 'skip', which leaves a hole.
func seriesLeftoverAirsNoFragment(t *testing.T, policy string) {
	t.Helper()
	for _, dynamic := range []bool{false, true} {
		name := "manual"
		if dynamic {
			name = "dynamic"
		}
		t.Run(name, func(t *testing.T) {
			in := seriesCutShape(dynamic, policy, cutOffsets)
			var runs []tailRun
			in.TailRuns = &runs
			entries := entriesInWindow(expandChannel(in, t0, t0, t0.Add(7*24*time.Hour), newSelectionState()), t0, t0.Add(60*time.Minute))

			tails := 0
			for _, e := range entries {
				if e.Kind == domain.EpgTail {
					tails++
				}
				if e.Kind != domain.EpgProgram {
					continue
				}
				if e.CatalogItemID == "a03" {
					t.Fatalf("aired the episode that does not fit: %+v", e)
				}
				if dur := time.Duration(e.EndAt-e.StartAt) * time.Millisecond; dur != 25*time.Minute {
					t.Fatalf("aired %s of a 25-minute episode (%+v), want the whole episode or nothing", dur, e)
				}
			}
			if tails == 0 {
				t.Fatalf("the leftover aired nothing at all: %+v", entries)
			}
			if len(runs) == 0 {
				t.Fatalf("the filler run was not reported")
			}
			if in.Series["sa"].played["a03"] {
				t.Fatalf("an episode that did not air was counted as aired")
			}
		})
	}
}

func TestTailPolicy_FillerCoversASeriesTailWithoutAiringTheNextEpisode(t *testing.T) {
	seriesLeftoverAirsNoFragment(t, domain.TailPolicyFiller)
}

// A row still storing the retired 'cut' reads as filler: the episode it used to
// trim no longer airs at all (issue #162), and the filler covers the leftover.
func TestTailPolicy_AStoredCutReadsAsFillerForSeries(t *testing.T) {
	seriesLeftoverAirsNoFragment(t, domain.TailPolicyCut)
}
