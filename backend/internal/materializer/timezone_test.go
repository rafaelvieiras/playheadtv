package materializer

import (
	"strings"
	"testing"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// Tests for issue #126: a weekly start_time_local must air at the channel's
// wall clock, whatever the runtime knows about zones, and a channel whose zone
// cannot be resolved must say so instead of shifting the grid quietly.

// TestChannelTimezone_WeeklyStartAirsInTheChannelZone pins the contract the
// issue reports broken: 21:00 in America/Sao_Paulo is 00:00 UTC, not 21:00 UTC.
func TestChannelTimezone_WeeklyStartAirsInTheChannelZone(t *testing.T) {
	loc, err := time.LoadLocation("America/Sao_Paulo")
	if err != nil {
		t.Fatalf("LoadLocation: %v", err)
	}
	runs := map[string]*seriesRun{"sa": seriesWalk("a", 4, ep22, amtCount1)}
	in := channelInput{
		ChannelID: "chan-tz", TenantID: "t", Timezone: "America/Sao_Paulo",
		ScheduleItems: []domain.ScheduleItem{{
			ID: "night", BlockID: "blk", Recurrence: domain.RecurrenceWeekly,
			DaysOfWeek: domain.Weekdays{int(time.Monday)}, StartTimeLocal: strPtr("21:00"),
			DurationMinutes: intPtr(240), Active: true,
		}},
		BlockItems:      map[string][]domain.BlockItem{"blk": {seriesBI("sa", "blk")}},
		FillerRules:     []domain.FillerRule{budgetTail("blk")},
		PoolItems:       tailPool,
		CatalogDuration: map[string]int64{"bumper1": 4 * 60 * 1000, "bumper2": 4 * 60 * 1000},
		Series:          runs,
	}
	// Monday 30/nov/2026, an hour before the strand starts.
	from := time.Date(2026, 11, 30, 20, 0, 0, 0, loc)
	entries := expandChannel(in, from, from, from.Add(6*time.Hour), newSelectionState())

	var first *domain.EpgEntry
	for i := range entries {
		if entries[i].Kind == domain.EpgProgram {
			first = &entries[i]
			break
		}
	}
	if first == nil {
		t.Fatal("the weekly strand aired nothing")
	}
	want := time.Date(2026, 11, 30, 21, 0, 0, 0, loc) // 01/dec 00:00 UTC
	if first.StartAt != want.UnixMilli() {
		t.Errorf("first program starts at %s UTC (%s in the channel zone), want %s UTC (%s): "+
			"a start_time_local must resolve against the channel's zone, not the server's or UTC",
			time.UnixMilli(first.StartAt).UTC().Format(time.RFC3339),
			time.UnixMilli(first.StartAt).In(loc).Format("15:04"),
			want.UTC().Format(time.RFC3339), want.Format("15:04"))
	}
}

// TestChannelLocation_EmptyTimezoneWarnsAndUsesUTC covers the hole behind the
// issue: time.LoadLocation("") returns UTC without an error, so a channel with
// no timezone shifted every schedule silently.
func TestChannelLocation_EmptyTimezoneWarnsAndUsesUTC(t *testing.T) {
	buf := captureLog(t)
	if loc := channelLocation("chan-tz-empty", ""); loc != time.UTC {
		t.Fatalf("location = %v, want UTC", loc)
	}
	if !strings.Contains(buf.String(), "has no timezone") {
		t.Errorf("log = %q, want a warning naming the missing channel timezone", buf.String())
	}
	// Once per channel: a channel resolves its location on every occurrence,
	// and a line per occurrence is the same as no line at all.
	before := strings.Count(buf.String(), "has no timezone")
	channelLocation("chan-tz-empty", "")
	channelLocation("chan-tz-empty", "")
	if got := strings.Count(buf.String(), "has no timezone"); got != before {
		t.Errorf("warned %d extra times for one channel, want the warning once", got-before)
	}
}

// TestChannelLocation_UnknownZoneWarns covers the typo case: it must say the
// stored name is the problem, not the image.
func TestChannelLocation_UnknownZoneWarns(t *testing.T) {
	buf := captureLog(t)
	if loc := channelLocation("chan-tz-bad", "Mars/Olympus"); loc != time.UTC {
		t.Fatalf("location = %v, want UTC", loc)
	}
	msg := buf.String()
	if !strings.Contains(msg, "invalid timezone") || !strings.Contains(msg, "embedded in the binary") {
		t.Errorf("log = %q, want a warning naming the bad name and saying the zone database is embedded", msg)
	}
}

// TestChannelLocation_KnownZoneIsCachedAndCorrect proves the memo does not
// change what a real zone resolves to, including its offset at that date.
func TestChannelLocation_KnownZoneIsCachedAndCorrect(t *testing.T) {
	for i := 0; i < 3; i++ {
		loc := channelLocation("chan-tz-ok", "America/Sao_Paulo")
		name, offset := time.Date(2026, 11, 30, 12, 0, 0, 0, loc).Zone()
		if name != "-03" || offset != -3*60*60 {
			t.Fatalf("zone = %s (%d), want -03 (-10800)", name, offset)
		}
	}
}
