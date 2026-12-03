package domain

import (
	"encoding/json"
	"time"
)

type Channel struct {
	ID          string  `json:"id"`
	TenantID    string  `json:"tenant_id"`
	Number      int     `json:"number"`
	Name        string  `json:"name"`
	GuideArtURL *string `json:"guide_art_url"`
	// LogoImageID names the logo uploaded for this channel (nil: none). The
	// bytes are at GET /channel-logos/{image_id}/image, and the id changes on
	// every upload, so a client-cached copy never goes stale. The client draws
	// it in place of the channel name in the guide and the OSD. It is set and
	// cleared only through PUT/DELETE /channels/{id}/logo, never through a
	// channel update (which leaves it alone).
	LogoImageID *string `json:"logo_image_id"`
	// Timezone is an IANA name, used to resolve ScheduleItem.StartTimeLocal
	// into absolute instants during EPG materialization.
	Timezone string `json:"timezone"`
	// ScheduleID is which Schedule (if any) drives this channel — the same
	// Schedule may also be assigned to other channels (issue #7's
	// Schedule/Playout split), each materializing its own epg_entry rows
	// independently. Nil for a channel with no schedule (e.g. one relying
	// only on a channel-scoped fallback filler rule).
	ScheduleID *string `json:"schedule_id"`
	// BaseScheduleID is an optional second Schedule that plays real
	// programming (its own blocks and its own preroll/midroll/postroll/tail
	// filler) in every gap the pinned ScheduleID leaves uncovered, in place of
	// the continuous item and plain fallback filler. It is resolved as if it
	// ran all the time underneath the pinned layer: a pinned occurrence only
	// covers it, and the base continues at the position it would have had
	// anyway. It can not be the same Schedule as ScheduleID.
	BaseScheduleID *string `json:"base_schedule_id"`
	CreatedAt      int64   `json:"created_at"`
	UpdatedAt      int64   `json:"updated_at"`
}

// Block is a reusable programming template (e.g. "Sitcom Night"): an ordered
// list of catalog items, aired on one or more channels via a Schedule's
// ScheduleItems.
// A block is manual (items added/removed one at a time via POST/DELETE
// /blocks/{id}/items) or dynamic: it references a Collection, and its
// block_item rows are then fully owned by catalogsync.ResolveDynamicBlocks and
// recomputed after every catalog sync.
type Block struct {
	ID          string  `json:"id"`
	TenantID    string  `json:"tenant_id"`
	Name        string  `json:"name"`
	Description *string `json:"description"`
	// CollectionID is the collection a dynamic block plays; CollectionName is
	// read along for display.
	CollectionID   *string `json:"collection_id"`
	CollectionName *string `json:"collection_name"`
	// Dynamic is true for a block that references a collection and also for a
	// legacy row still held for review (collection_id NULL, deprecated
	// Criteria still in use, see criteria_migration_review).
	Dynamic bool `json:"dynamic"`
	// Criteria is the DEPRECATED pre-collection query column: a snapshot kept
	// as the way back from the collection migration, never sent to clients and
	// only read while CollectionID is NULL (a legacy row held for review).
	Criteria *string `json:"-"`
	// PlaybackOrder is how a dynamic block walks its matches: OrderTitle (the
	// default, and what every block did before the setting existed: all
	// matches by title, looped) or OrderInterleaved. Meaningless for a manual
	// block, whose items carry their own orders.
	PlaybackOrder string `json:"playback_order"`
	// ListMode is how a manual block plays its item list: ListModeRepeat (the
	// default: when the list ends it starts again from the first item, until
	// the next timed item or, for a continuous item, indefinitely) or
	// ListModeOnce (the list airs once). Meaningless for a dynamic block,
	// which always loops by its own rules; FillInterleave empties it there so
	// it is not served.
	ListMode string `json:"list_mode,omitempty"`
	// TailPolicy is what covers a slot leftover that no whole programme fits
	// (issue #108): TailPolicyFiller (the default: the tail filler covers it
	// with whole pool items) or TailPolicySkip (nothing covers it, and the grid
	// keeps the hole). The retired TailPolicyCut is read as filler (issue #162),
	// see FillTailPolicy.
	TailPolicy string `json:"tail_policy"`
	// TailCutLimitMs is the retired setting of TailPolicyCut (issue #108 →
	// #162): kept in the schema so a stored row and an old JSON body round-trip
	// unchanged, and read by nothing. A programme airs whole or not at all, so
	// there is no cut for it to limit.
	TailCutLimitMs int64 `json:"tail_cut_limit_ms"`
	// AutoFit lets the materializer shed breaks below the authored set when
	// doing so fits one more whole programme in the slot (issue #162). Off by
	// default: the authored breaks keep their meaning, and a block that has to
	// give them up says so with a breaks-shed warning either way.
	AutoFit bool `json:"auto_fit"`
	// IncludeSpecials lets the episodes of season 0 of a series into what the
	// block selects (dynamic matches, criteria items, series items). Off by
	// default; see series.DropSpecials for what it does and does not touch. A series
	// slice that explicitly names season 0 wins over the default.
	IncludeSpecials bool `json:"include_specials"`
	// InterleaveSpec is the stored JSON of Interleave, set iff PlaybackOrder is
	// OrderInterleaved. PlaybackSeed makes any walking order (interleaved,
	// random, shuffle) reproducible and survives a regeneration. Both are
	// internal: clients read Interleave.
	InterleaveSpec *string `json:"-"`
	PlaybackSeed   int64   `json:"-"`
	// Interleave is the decoded InterleaveSpec, filled by FillInterleave; nil
	// unless the block is interleaved.
	Interleave *Interleave `json:"interleave"`
	// UsageItems and UsageSchedules are how many schedule items air this block
	// and how many distinct schedules they belong to (read with
	// blockUsageCounts, never stored). A block still in use cannot be deleted:
	// the question "can I remove this?" has to be answerable before the button
	// is pressed, so both list and read carry the counts.
	UsageItems     int   `json:"usage_items"`
	UsageSchedules int   `json:"usage_schedules"`
	CreatedAt      int64 `json:"created_at"`
	UpdatedAt      int64 `json:"updated_at"`
}

// Playback modes of a manual block's item list (Block.ListMode).
const (
	ListModeRepeat = "repeat"
	ListModeOnce   = "once"
)

// Tail policies of a block (Block.TailPolicy).
const (
	TailPolicyFiller = "filler"
	TailPolicySkip   = "skip"
	// TailPolicyCut is RETIRED (issue #162): airing a piece of a programme is
	// not television, and the guide cannot say it is a fragment. A stored row
	// still carrying it is read as TailPolicyFiller — so the block behaves as
	// it would with the default — and reported once per channel with a
	// tail-policy-retired warning, so no operator gets a silent behaviour
	// change. The constant stays for that read, for the column's CHECK
	// constraint and so old JSON bodies still round-trip.
	TailPolicyCut = "cut"
	// DefaultTailCutMs and MaxTailCutMs are dead with TailPolicyCut: nothing
	// reads them and nothing writes them, but rows and clients still carry the
	// values, so the bounds stay for the round-trip.
	DefaultTailCutMs = 15 * 60 * 1000
	MaxTailCutMs     = 6 * 60 * 60 * 1000
)

// FillInterleave decodes InterleaveSpec into Interleave and normalizes an
// empty PlaybackOrder to OrderTitle (a row stored before the setting existed).
// It also drops ListMode from a dynamic block, where it has no meaning.
// FillTailPolicy normalizes a block read from storage: an empty policy is
// filler (every block before the column existed) and an unset cut limit is the
// default one, so a client always sees what the expansion will do. A retired
// 'cut' is left in place for the reader to report (TailPolicyRetired) while the
// expansion treats it as filler (EffectiveTailPolicy).
func (b *Block) FillTailPolicy() {
	if b.TailPolicy != TailPolicySkip && b.TailPolicy != TailPolicyCut {
		b.TailPolicy = TailPolicyFiller
	}
	if b.TailCutLimitMs <= 0 {
		b.TailCutLimitMs = DefaultTailCutMs
	}
}

// TailPolicyRetired reports whether the stored policy is one the materializer no
// longer honours: 'cut' was retired by issue #162.
func (b Block) TailPolicyRetired() bool { return b.TailPolicy == TailPolicyCut }

// EffectiveTailPolicy is what the expansion will really do with the block's
// leftover: the stored policy, with the retired 'cut' read as filler.
func (b Block) EffectiveTailPolicy() string {
	if b.TailPolicyRetired() {
		return TailPolicyFiller
	}
	return b.TailPolicy
}

func (b *Block) FillInterleave() {
	if b.Dynamic {
		b.ListMode = ""
	} else if b.ListMode == "" {
		b.ListMode = ListModeRepeat
	}
	if b.PlaybackOrder == "" {
		b.PlaybackOrder = OrderTitle
	}
	b.Interleave = nil
	if b.InterleaveSpec == nil {
		return
	}
	var il Interleave
	if err := json.Unmarshal([]byte(*b.InterleaveSpec), &il); err == nil {
		il = il.Normalized()
		b.Interleave = &il
	}
}

// BlockItem types. A block item is one catalog item, a series, or a criteria
// (a condition tree expanded into some of its matches).
const (
	BlockItemCatalog  = "catalog"
	BlockItemSeries   = "series"
	BlockItemCriteria = "criteria"
)

// Series playback orders: how a series item walks its episodes.
const (
	// OrderOriginal plays by season, then episode number (specials, season
	// 0, first), and starts over after the last episode.
	OrderOriginal = "original"
	// OrderRandom picks any episode each time; repeats are possible.
	OrderRandom = "random"
	// OrderShuffle plays every episode once, in a shuffled order, before any
	// is repeated; each cycle is a fresh shuffle.
	OrderShuffle = "shuffle"
	// OrderReleaseDate plays by premiere date (episodes without one last).
	OrderReleaseDate = "release_date"
	// OrderTitle plays by title, accent- and case-insensitive. Criteria items
	// only; a series has season and episode order instead.
	OrderTitle = "title"
	// OrderInterleaved is round-robin across series: per round, every series
	// (an item without one counts as a one-item series) airs Interleave.PerRound
	// episodes in turn, and rounds repeat. Criteria items and dynamic blocks only.
	OrderInterleaved = "interleaved"
)

// What an interleaved walk does when a series runs out of episodes.
const (
	// OnExhaustionRestart: the series restarts from its own first episode, on
	// its own, and keeps taking its turn in the following rounds while longer
	// series continue (short series loop repeatedly; the rotation never
	// degenerates to the longest series alone).
	OnExhaustionRestart = "restart"
	// OnExhaustionDrop: a series that runs out leaves the rounds for good and
	// the others continue; once every series is done the block's own end-of-list
	// behavior applies (a dynamic block loops, starting everything over; a count
	// visit of a criteria item in a manual block ends there).
	OnExhaustionDrop = "drop"
)

// Interleave configures OrderInterleaved. PerRound is the number of episodes
// a series airs per turn (at least 1). OnExhaustion is OnExhaustionRestart (the
// default) or OnExhaustionDrop. SeriesOrder is how the series are sequenced in
// a round: title (default), release_date (earliest premiere of the series),
// random (fresh every round) or shuffle (fixed within a playback cycle).
type Interleave struct {
	PerRound     int    `json:"per_round"`
	OnExhaustion string `json:"on_exhaustion"`
	SeriesOrder  string `json:"series_order"`
}

// InterleaveInput is Interleave as a client sends it: every field optional,
// per_round a pointer so an absent value differs from an invalid 0.
type InterleaveInput struct {
	PerRound     *int   `json:"per_round"`
	OnExhaustion string `json:"on_exhaustion"`
	SeriesOrder  string `json:"series_order"`
}

// Normalized fills the defaults of unset fields: one episode per round,
// restart on exhaustion, series by title.
func (i Interleave) Normalized() Interleave {
	if i.PerRound < 1 {
		i.PerRound = 1
	}
	if i.OnExhaustion == "" {
		i.OnExhaustion = OnExhaustionRestart
	}
	if i.SeriesOrder == "" {
		i.SeriesOrder = OrderTitle
	}
	return i
}

// ValidSeriesOrder reports whether o can sequence the series of a round.
func ValidSeriesOrder(o string) bool {
	switch o {
	case OrderTitle, OrderReleaseDate, OrderRandom, OrderShuffle:
		return true
	}
	return false
}

// ValidCriteriaOrder reports whether o is a playback order a criteria item
// accepts: by title, by release date, random, shuffle without repeat, or
// interleaved by series.
func ValidCriteriaOrder(o string) bool {
	switch o {
	case OrderTitle, OrderReleaseDate, OrderRandom, OrderShuffle, OrderInterleaved:
		return true
	}
	return false
}

// ValidPlaybackOrder reports whether o is a known series playback order.
func ValidPlaybackOrder(o string) bool {
	switch o {
	case OrderOriginal, OrderRandom, OrderShuffle, OrderReleaseDate:
		return true
	}
	return false
}

// How much of a series one visit of the block rotation airs.
const (
	// AmountCount airs Count episodes, then the rotation moves on.
	AmountCount = "count"
	// AmountSlotEnd airs episodes until the end of the schedule slot (the next
	// schedule occurrence or the end of the window), so items after the series
	// never air. It is what every series item did before amounts existed.
	AmountSlotEnd = "slot_end"
	// AmountSeriesEnd airs the rest of the playback cycle in progress, then
	// the rotation moves on; the next visit starts a new cycle.
	AmountSeriesEnd = "series_end"
	// AmountDuration gives the visit a time budget of Minutes: it ends on its
	// own boundary, the block's tail closes what the episodes left, and the
	// next item starts there (issue #122). It is what makes one block a fixed
	// grid without one schedule item per slot.
	AmountDuration = "duration"
)

// AmountMinutesMin and AmountMinutesMax bound a duration amount. A day is the
// ceiling: a longer budget is a schedule item's business, not an item's.
const (
	AmountMinutesMin = 1
	AmountMinutesMax = 1440
)

// SeriesAmount is how much a series item airs per visit. Count is only set
// for AmountCount and is then at least 1; Minutes only for AmountDuration and
// is then at least 1.
type SeriesAmount struct {
	Mode    string `json:"mode"`
	Count   int    `json:"count,omitempty"`
	Minutes int    `json:"minutes,omitempty"`
}

// Budget reports the visit's time budget, or false when the amount is not a
// duration.
func (a SeriesAmount) Budget() (time.Duration, bool) {
	if a.Mode != AmountDuration || a.Minutes < AmountMinutesMin {
		return 0, false
	}
	return time.Duration(a.Minutes) * time.Minute, true
}

// SeriesAmountInput is the amount as a client sends it. Count and Minutes are
// pointers so an absent one differs from an invalid 0.
type SeriesAmountInput struct {
	Mode    string `json:"mode"`
	Count   *int   `json:"count"`
	Minutes *int   `json:"minutes"`
}

// SeriesSpec is the stored, type-specific configuration of a series block
// item (block_item.spec). A series is identified by its media source plus
// SeriesExternalID when set, else SeriesTitle. Seed makes the shuffle and
// random orders reproducible; it is never shown to clients. Slice optionally
// narrows the series to a part of its episodes (see SeriesSlice); SliceSeed
// makes the slice's random sample reproducible and is never shown either.
type SeriesSpec struct {
	MediaSourceID    string       `json:"media_source_id"`
	SeriesExternalID string       `json:"series_external_id,omitempty"`
	SeriesTitle      string       `json:"series_title,omitempty"`
	PlaybackOrder    string       `json:"playback_order"`
	Seed             int64        `json:"seed"`
	Slice            *SeriesSlice `json:"slice,omitempty"`
	SliceSeed        int64        `json:"slice_seed,omitempty"`
	// Amount is how much one visit airs. A spec stored before amounts existed
	// has none and means AmountSlotEnd (see EffectiveAmount).
	Amount *SeriesAmount `json:"amount,omitempty"`
	// Interleave configures OrderInterleaved. Only the materializer's walk of
	// a criteria item or dynamic block sets it; never stored on a series item.
	Interleave *Interleave `json:"interleave,omitempty"`
}

// EffectiveAmount is the spec's amount, with the legacy "no amount stored"
// mapped explicitly to AmountSlotEnd.
func (s SeriesSpec) EffectiveAmount() SeriesAmount {
	if s.Amount == nil || s.Amount.Mode == "" {
		return SeriesAmount{Mode: AmountSlotEnd}
	}
	a := *s.Amount
	switch a.Mode {
	case AmountCount:
		if a.Count < 1 {
			a.Count = 1
		}
	case AmountDuration:
		if a.Minutes < AmountMinutesMin {
			a.Minutes = AmountMinutesMin
		}
	}
	return a
}

// SeriesSlice narrows a series item to a part of the series' episodes. Every
// field is optional; a slice with none set is no slice. They apply in this
// order, each to what the previous ones left: the season filter (Seasons
// and/or SeasonFrom..SeasonTo, a union), ExcludeSpecials, the episode number
// range (EpisodeFrom..EpisodeTo), SkipFirst/SkipLast, First or Last, Sample.
// Season and episode ranges are inclusive and refer to real numbers (gaps in
// the library's numbering simply do not appear); an episode file covering
// several episodes (episode_number_end) is in the episode range when any of
// its numbers is. Skip, First, Last and Sample count files by position in the
// series' original order (season, episode), so a multi-episode file counts
// once. Episodes without a season number are left out of the season filter,
// and those without an episode number out of the episode range.
type SeriesSlice struct {
	Seasons    []int `json:"seasons,omitempty"`
	SeasonFrom *int  `json:"season_from,omitempty"`
	SeasonTo   *int  `json:"season_to,omitempty"`
	// ExcludeSpecials drops season 0. Superseded by Block.IncludeSpecials
	// (specials are out unless the block lets them in); still accepted, and
	// still honored when the block includes specials.
	ExcludeSpecials bool `json:"exclude_specials,omitempty"`
	EpisodeFrom     *int `json:"episode_from,omitempty"`
	EpisodeTo       *int `json:"episode_to,omitempty"`
	SkipFirst       *int `json:"skip_first,omitempty"`
	SkipLast        *int `json:"skip_last,omitempty"`
	First           *int `json:"first,omitempty"`
	Last            *int `json:"last,omitempty"`
	// Sample keeps that many randomly chosen episodes, in original order.
	Sample *int `json:"sample,omitempty"`
}

// SeriesItemView is the client-facing shape of a series block item: the
// identity and order, plus what the series currently expands to.
type SeriesItemView struct {
	MediaSourceID    string       `json:"media_source_id"`
	SeriesExternalID string       `json:"series_external_id,omitempty"`
	SeriesTitle      string       `json:"series_title,omitempty"`
	PlaybackOrder    string       `json:"playback_order"`
	Amount           SeriesAmount `json:"amount"`
	Slice            *SeriesSlice `json:"slice"`
	EpisodeCount     int          `json:"episode_count"`
	TotalDurationMs  int64        `json:"total_duration_ms"`
}

// Amounts of a criteria item per visit.
const (
	// CriteriaAmountCount airs Count items of the query, then the rotation
	// moves on. Count is required (at least 1).
	CriteriaAmountCount = "count"
	// CriteriaAmountAll airs every match once (the rest of the playback cycle
	// in progress), then the rotation moves on. It must be chosen explicitly.
	CriteriaAmountAll = "all"
	// CriteriaAmountDuration gives the visit a time budget of Minutes, like a
	// series item's AmountDuration (issue #122).
	CriteriaAmountDuration = "duration"
)

// CriteriaAmount is how much a criteria item airs per visit. Count is only
// set for CriteriaAmountCount (and Minutes only for CriteriaAmountDuration).
type CriteriaAmount struct {
	Mode    string `json:"mode"`
	Count   int    `json:"count,omitempty"`
	Minutes int    `json:"minutes,omitempty"`
}

// CriteriaSpec is the stored configuration of a criteria block item
// (block_item.spec): the condition tree (as stored by catalogsync.Query), how
// its matches are ordered, and how much one visit airs. Seed makes the
// shuffle and random orders reproducible and is never shown to clients.
type CriteriaSpec struct {
	// CollectionID is the collection whose query the item plays: the source of
	// truth once set. Query is the DEPRECATED embedded tree of the first
	// release of criteria items: a snapshot kept as the way back from the
	// collection migration, read only while CollectionID is empty (an item held
	// for review). New items never store it.
	CollectionID  string          `json:"collection_id,omitempty"`
	Query         json.RawMessage `json:"query,omitempty"`
	PlaybackOrder string          `json:"playback_order"`
	Seed          int64           `json:"seed"`
	Amount        CriteriaAmount  `json:"amount"`
	// Interleave is set iff PlaybackOrder is OrderInterleaved.
	Interleave *Interleave `json:"interleave,omitempty"`
}

// CriteriaItemView is the client-facing shape of a criteria block item: the
// query and order, plus what the query currently matches (items with a
// positive duration, the ones that can be scheduled).
type CriteriaItemView struct {
	// CollectionID/CollectionName identify the collection the item plays (nil
	// only for an item held for review that still uses its embedded query).
	CollectionID   *string `json:"collection_id"`
	CollectionName *string `json:"collection_name"`
	// Query is the effective condition tree as a decoded JSON value (not a
	// RawMessage, so the MCP output schema accepts it): the collection's.
	Query           any            `json:"query"`
	PlaybackOrder   string         `json:"playback_order"`
	Amount          CriteriaAmount `json:"amount"`
	Interleave      *Interleave    `json:"interleave,omitempty"`
	MatchCount      int            `json:"match_count"`
	TotalDurationMs int64          `json:"total_duration_ms"`
}

// BlockItem is one entry of a block. ItemType selects what it is:
// BlockItemCatalog (CatalogItemID set, TrimDurationMs optional),
// BlockItemSeries (Spec holds the SeriesSpec JSON, Series is its view, filled
// on read) or BlockItemCriteria (Spec holds the CriteriaSpec JSON, Criteria is
// its view). An empty ItemType means a catalog item.
type BlockItem struct {
	ID       string `json:"id"`
	BlockID  string `json:"block_id"`
	Position int    `json:"position"`
	ItemType string `json:"item_type"`
	// CatalogItemID is empty for a series item.
	CatalogItemID string `json:"catalog_item_id,omitempty"`
	// TrimDurationMs optionally overrides CatalogItem.DurationMs (e.g. the
	// artificial trims used in the client crossfade spike). Catalog items only.
	TrimDurationMs *int64 `json:"trim_duration_ms"`
	// Spec is the raw type-specific JSON; internal.
	Spec     *string           `json:"-"`
	Series   *SeriesItemView   `json:"series,omitempty"`
	Criteria *CriteriaItemView `json:"criteria,omitempty"`
}

// IsSeries reports whether the item is a series item.
func (b BlockItem) IsSeries() bool { return b.ItemType == BlockItemSeries }

// IsCriteria reports whether the item is a criteria item.
func (b BlockItem) IsCriteria() bool { return b.ItemType == BlockItemCriteria }

// IsWalked reports whether the item expands into many catalog items that the
// materializer walks with a persistent cursor (series and criteria items),
// as opposed to one fixed catalog item.
func (b BlockItem) IsWalked() bool { return b.IsSeries() || b.IsCriteria() }
