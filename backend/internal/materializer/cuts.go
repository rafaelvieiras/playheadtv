package materializer

import (
	"fmt"
	"math"
	"sort"
	"time"

	"github.com/google/uuid"
	"github.com/rafaelvieiras/playheadtv/backend/internal/domain"
)

// Cutting an item into segments.
//
// A program can be played in segments: one catalog item cut at some offsets,
// with a break (the midroll of its block or channel, a plain rule or a break
// template) between consecutive segments. Two independent pieces make that
// work:
//
//   - WHERE to cut is the CutPlanner's business (the seam below). The default
//     planner never cuts, so nothing changes until a planner is plugged in.
//   - HOW a cut becomes entries is segmenter.split: segments of kind program
//     (each with its own start/end and item_offset_ms), the midroll break
//     between them, and the space the breaks add is taken from the slot like
//     any other break (every call site checks the whole span against its
//     limit, and counts every part toward its entry cap).

// CutItem is what a CutPlanner is asked about: one airing of a catalog item.
// It is a struct so the seam can grow (kind, chapters, ...) without breaking
// planners already written.
type CutItem struct {
	CatalogItemID string
	// DurationMs is how long the airing lasts: the catalog item's length, or
	// the trimmed length of a block item that plays only part of it.
	DurationMs int64
	// ChannelID and BlockID say where the item airs, for a planner whose rules
	// are scoped to a channel or a block. BlockID is the block the occurrence,
	// continuous item or dynamic block plays from.
	ChannelID string
	BlockID   string
}

// CutPlanner decides where an item is cut. PlanCuts returns the offsets, in
// milliseconds from the start of the item, at which a break goes; none (nil or
// empty) plays the item whole. The result must be deterministic for the same
// item, so a regenerated guide cuts where the previous one did.
//
// Offsets are normalized by the materializer (sorted, de-duplicated, anything
// outside (0, DurationMs) or closer than minSegmentMs to a neighbour or to an
// end dropped, at most maxCutsPerItem kept), and a cut at which the break
// resolves to nothing (no midroll configured, empty pool) is skipped, so a
// planner can be naive.
type CutPlanner interface {
	PlanCuts(item CutItem) []int64
}

// noCuts is the default planner: it never cuts.
type noCuts struct{}

func (noCuts) PlanCuts(CutItem) []int64 { return nil }

// NoCuts returns the planner that never cuts (the default).
func NoCuts() CutPlanner { return noCuts{} }

const (
	// minSegmentMs is the shortest segment (and so the closest a cut may sit to
	// the start or the end of the item, or to another cut) the materializer
	// accepts.
	minSegmentMs = 1000
	// maxCutsPerItem bounds the breaks one item gets, a guard against a planner
	// that returns a cut every few milliseconds.
	maxCutsPerItem = 20
)

// normalizeCuts applies the rules documented on CutPlanner.
func normalizeCuts(cuts []int64, durMs int64) []int64 {
	if len(cuts) == 0 {
		return nil
	}
	sorted := append([]int64(nil), cuts...)
	sort.Slice(sorted, func(i, j int) bool { return sorted[i] < sorted[j] })
	var out []int64
	last := int64(0)
	for _, c := range sorted {
		if c-last < minSegmentMs || durMs-c < minSegmentMs {
			continue
		}
		out = append(out, c)
		last = c
		if len(out) == maxCutsPerItem {
			break
		}
	}
	return out
}

// segmenter turns a planned program entry into segments with breaks.
type segmenter struct {
	planner CutPlanner
	mid     *midrollSource
	// channelID and blockID are passed on to the planner (see CutItem).
	channelID, blockID string
}

// split cuts prog (a whole airing of an item, offset 0) where the planner says
// and returns the entries that replace it, in order: the first segment keeps
// prog's id and every other field, and each later segment copies them with a
// fresh id, its own span and its offset; the midroll break entries between
// them carry prog's schedule item, generation time and rotation position and
// none of its series bookkeeping. All segments of one airing share a
// split_group derived from the airing itself (channel, item and its start, see
// splitGroupFor) and not from prog's id: a pass that re-plans an airing from a
// point inside it (a reset, a head that stopped between two segments) builds a
// new prog, and deriving the group from it would leave the segments it writes
// unmergeable with the ones already aired. When there is nothing to cut, prog
// comes back alone, untouched.
func (s segmenter) split(prog domain.EpgEntry) []domain.EpgEntry {
	return s.splitSegments(prog, time.Time{}, false, false).entries
}

// splitResult is what splitting under a deadline reports about the airing.
type splitResult struct {
	entries []domain.EpgEntry
	// skipped counts the midrolls left out to keep the airing inside the
	// deadline: the episode plays on through those cuts instead of breaking.
	skipped int
	// cutShort is how much of the item the deadline trimmed off its end.
	cutShort time.Duration
	// aired is false when nothing of the item fits before the deadline, so the
	// caller ends the visit and its tail fills what is left.
	aired bool
}

// splitWithin is split with a deadline: the airing, breaks included, must end by
// deadline. A duration visit's budget is a hard end and a visit that overruns it
// moves every item after it, which is what makes a fixed grid drift (issue
// #127).
//
// It gives up the breaks before it gives up the programme. A midroll is skipped
// when airing it would push the earliest possible end — the rest of the item,
// with no further break — past the deadline; the cuts after that one fail the
// same test, so a tight visit simply stops breaking.
//
// With cut, an item that still does not fit is cut short at the deadline, and a
// remainder too small to air (minSegmentMs) is dropped instead of aired as a
// sliver; without it, an item that does not fit is not aired at all (aired
// false) and the caller applies its own overrun policy. The first airing of a
// visit is the one that gets cut: dropping it would hand the whole budget to
// filler and push every following item late, which is the drift this exists to
// stop. A later episode is still dropped rather than aired as a sliver of a
// show, which is what issue #122 chose.
func (s segmenter) splitWithin(prog domain.EpgEntry, deadline time.Time, cut bool) splitResult {
	return s.splitSegments(prog, deadline, true, cut)
}

// splitSegments is the one implementation behind split and splitWithin:
// bounded says whether deadline applies, cut whether the deadline may trim the
// item (see splitWithin).
func (s segmenter) splitSegments(prog domain.EpgEntry, deadline time.Time, bounded, cut bool) splitResult {
	whole := splitResult{entries: []domain.EpgEntry{prog}, aired: true}
	if prog.Kind != domain.EpgProgram || prog.ItemOffsetMs != 0 {
		return whole
	}
	durMs := prog.EndAt - prog.StartAt
	var cuts []int64
	if s.planner != nil {
		cuts = normalizeCuts(s.planner.PlanCuts(CutItem{CatalogItemID: prog.CatalogItemID, DurationMs: durMs, ChannelID: s.channelID, BlockID: s.blockID}), durMs)
	}
	if len(cuts) == 0 && !bounded {
		return whole
	}

	// Where the breaks would go if all of them aired. Their instant is wall
	// clock (a break template can change with the clock, issue #121), so each
	// one is resolved on that timeline and not on the one that dropping a
	// later break would rewrite.
	type plannedBreak struct {
		cut   int64
		parts breakParts
	}
	var planned []plannedBreak
	at, segFrom := prog.StartAt, int64(0)
	for _, c := range cuts {
		parts := s.mid.pickBreak(time.UnixMilli(at).UTC())
		if len(parts) == 0 {
			continue // nothing to air at this cut: the segment just goes on
		}
		planned = append(planned, plannedBreak{cut: c, parts: parts})
		at += (c - segFrom) + parts.total()
		segFrom = c
	}

	// What the airing needs, and how much the deadline refuses to give it. The
	// breaks go first, last one first: the last ad before the end is the one a
	// tight window can do without, and dropping it leaves every earlier break
	// exactly where it was planned.
	keep := len(planned)
	spanned := int64(0)
	for _, b := range planned {
		spanned += b.parts.total()
	}
	deadlineMs := int64(math.MaxInt64)
	if bounded {
		deadlineMs = deadline.UnixMilli()
	}
	need := prog.StartAt + durMs + spanned
	res := splitResult{}
	for keep > 0 && need > deadlineMs {
		keep--
		need -= planned[keep].parts.total()
		res.skipped++
	}

	var out []domain.EpgEntry
	group := splitGroupFor(prog)
	at, segFrom = prog.StartAt, int64(0)
	closeSegment := func(to int64) {
		seg := prog
		if len(out) > 0 {
			seg.ID = uuid.NewString()
		}
		seg.StartAt = at
		seg.EndAt = at + (to - segFrom)
		seg.ItemOffsetMs = segFrom
		seg.SplitGroup = &group
		out = append(out, seg)
		at = seg.EndAt
		segFrom = to
	}
	for _, b := range planned[:keep] {
		closeSegment(b.cut)
		for _, p := range b.parts {
			m := domain.EpgEntry{
				ID:                   uuid.NewString(),
				TenantID:             prog.TenantID,
				ChannelID:            prog.ChannelID,
				Kind:                 domain.EpgMidRoll,
				CatalogItemID:        p.item.CatalogItemID,
				StartAt:              at,
				EndAt:                at + p.dur,
				SourceScheduleItemID: prog.SourceScheduleItemID,
				GeneratedAt:          prog.GeneratedAt,
				RotationNext:         prog.RotationNext,
			}
			out = append(out, m)
			at = m.EndAt
		}
	}

	// The end of the item: either it fits, or the deadline takes it from here.
	if at+(durMs-segFrom) <= deadlineMs {
		if len(out) == 0 {
			return splitResult{entries: whole.entries, aired: true, skipped: res.skipped}
		}
		closeSegment(durMs)
		res.entries, res.aired = out, true
		return res
	}
	if !cut {
		// Nothing aired: the caller drops the episode instead of shortening it.
		return splitResult{skipped: res.skipped}
	}
	to := segFrom + (deadlineMs - at)
	if to-segFrom < minSegmentMs {
		// Not even the shortest segment is left: what aired stands (ending a
		// visit on a break is what a postroll does anyway), and an airing that
		// aired nothing says so.
		if len(out) == 0 {
			return splitResult{skipped: res.skipped}
		}
		res.entries, res.aired = out, true
		return res
	}
	res.cutShort = time.Duration(durMs-to) * time.Millisecond
	closeSegment(to)
	res.entries, res.aired = out, true
	return res
}

// splitGroupFor is the split_group of one airing: an opaque value every pass
// that plans that same airing computes identically, whatever entry ids it
// invents. Two airings of one item (a repeat, a block that lists it twice) have
// different starts and so different groups.
func splitGroupFor(prog domain.EpgEntry) string {
	return fmt.Sprintf("%s|%s|%d", prog.ChannelID, prog.CatalogItemID, prog.StartAt)
}

// spanEnd is the end instant of the last of entries.
func spanEnd(entries []domain.EpgEntry) time.Time {
	return time.UnixMilli(entries[len(entries)-1].EndAt)
}
