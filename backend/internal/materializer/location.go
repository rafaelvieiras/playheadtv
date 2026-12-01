package materializer

import (
	"sync"
	"time"

	"github.com/rafaelvieiras/playheadtv/backend/internal/logging"
)

// locationCache memoises time.LoadLocation by zone name (nil for a name that
// does not resolve, which is what keeps a failed lookup from being retried for
// every occurrence of every channel).
var locationCache sync.Map

// warnedLocations makes the fallback warning once per channel and zone instead
// of once per expansion: a channel whose zone does not resolve is resolved on
// every occurrence, and a log line per occurrence is the same as no log line.
var warnedLocations sync.Map

// channelLocation is the channel's timezone, and UTC when the channel has none
// or the stored name is not a real zone.
//
// A stored name that cannot be resolved must never shift the grid quietly: an
// empty timezone and a typo both make every weekly start_time_local air at the
// wrong wall clock, and Go's time.LoadLocation("") returns UTC with no error —
// so the empty case is checked first and warned about explicitly (issue #126).
// It is a *stored name* problem, never a missing zone database: the backend
// embeds one (time/tzdata), so a runtime without /usr/share/zoneinfo cannot
// cause it.
func channelLocation(channelID, timezone string) *time.Location {
	if cached, ok := locationCache.Load(timezone); ok {
		loc, _ := cached.(*time.Location)
		if loc == nil {
			warnFallbackOnce(channelID, timezone)
			return time.UTC
		}
		return loc
	}
	if timezone == "" {
		locationCache.Store(timezone, (*time.Location)(nil))
		warnFallbackOnce(channelID, timezone)
		return time.UTC
	}
	loc, err := time.LoadLocation(timezone)
	if err != nil {
		locationCache.Store(timezone, (*time.Location)(nil))
		warnFallbackOnce(channelID, timezone)
		return time.UTC
	}
	locationCache.Store(timezone, loc)
	return loc
}

// warnFallbackOnce names the channel whose times air in UTC. The message for an
// empty zone says what to do; the one for a bad name says the name is the
// problem, so an operator does not go looking at the image.
func warnFallbackOnce(channelID, timezone string) {
	if _, loaded := warnedLocations.LoadOrStore(channelID+"|"+timezone, struct{}{}); loaded {
		return
	}
	if timezone == "" {
		logging.Warnf("materializer: channel %s has no timezone, so every start_time_local airs in UTC; set the channel's timezone (issue #126)", channelID)
		return
	}
	logging.Warnf("materializer: channel %s: invalid timezone %q, falling back to UTC; the zone database is embedded in the binary, so fix the stored name (issue #126)", channelID, timezone)
}

// location is the channel's timezone for this expansion (see channelLocation).
func (in channelInput) location() *time.Location {
	return channelLocation(in.ChannelID, in.Timezone)
}
