// What the guide shows for one channel's entries: only programs get a cell;
// preroll, midroll, postroll, tail and fallback entries are hidden and the time
// they occupy is attributed to a neighbouring program, so the grid has no false
// holes. Pure and dependency-free; the same rules live in
// webui/src/lib/guideDisplay.ts.
//
// Attribution, per hidden entry:
//  - a preroll extends the NEXT program backwards (its displayed start moves
//    earlier);
//  - a postroll, midroll, tail or fallback extends the PREVIOUS program
//    forwards (its displayed end moves later);
//  - with no program on that side, it goes to the other neighbour; with none
//    there either, the entry stays unattributed (see the fallback rule below).
// A neighbour only absorbs an entry that touches it (within `tolerance`,
// counting what it already absorbed), so a real gap next to a filler is never
// painted over.
//
// A fallback is the channel's own filler for airtime it has nothing scheduled
// for. Consecutive fallback clips that touch are ONE run (a 90-minute hole is
// 1,080 ten-second idents), and a neighbour absorbs a run only as a whole, and
// only when the run fits in `fallbackAttributionCap` (10 minutes): filler short
// enough is the space between two programmes and belongs to the one before it.
// A longer run cannot be attributed to anything — it is the channel with nothing
// on — so it is one cell drawn as "No programming" (`GuideCell.noProgramming`),
// never a cell per clip.
//
// The segments of one split item (program entries sharing a `splitGroup`, with
// the item's midroll breaks between them) are ONE program: a single cell from
// the first segment's start to the last segment's end, the later segments and
// the breaks between them absorbed by it. The cell's entry is the first
// segment, so title, art and the OSD's announcement key come from it.
//
// A tail can last hours, so its attribution is capped: the previous program
// absorbs at most the first `tailAttributionCap` of a run of tail entries,
// measured from the start of the run. The rest of the tail is attributed to no
// program (not to the next one either) and shows as a gap; the OSD names the
// channel then (lib/osd_subject.dart). A tail with no previous program can only
// fall to the next program when it fits in the cap as a whole. The other
// hidden kinds are short and keep their rule.
import 'playhead_api.dart';

/// How much of a tail the previous program absorbs by default.
const defaultTailAttributionCap = Duration(minutes: 30);

/// The cap in force. A variable only so integration tests can shrink it to
/// seconds (`AppConfig.overrideForTest`); nothing else writes it.
Duration tailAttributionCap = defaultTailAttributionCap;

/// The longest run of fallback filler a program absorbs by default. Past it the
/// run is the channel with nothing scheduled, drawn as [noProgrammingLabel].
const defaultFallbackAttributionCap = Duration(minutes: 10);

/// The fallback cap in force. A variable only so tests can shrink it.
Duration fallbackAttributionCap = defaultFallbackAttributionCap;

/// What a guide cell says when the channel had nothing scheduled for the airtime
/// and no program it could be attributed to. UI text, so English like the rest of
/// the interface.
const noProgrammingLabel = 'No programming';

/// How far before a view's first instant the guide and the OSD both read the
/// cache, so that they attribute a tail identically. The query returns every
/// entry overlapping the span, so the previous program is found whatever its
/// length; what the span must cover is the time between that program's end and
/// the tail's start (its postroll/midroll run) plus the tail's capped
/// attribution. Two hours is that with a wide margin. Must stay below
/// `cachePastRetention` (lib/cache/schedule_cache.dart), which a unit test
/// checks.
const guideContextLookback = Duration(hours: 2);

/// How far past the window the guide reads the cache. A row is built a tenth of
/// a span past the scroll offset, which lands a few minutes beyond the window
/// itself, and an entry that starts exactly at the window's end is not returned
/// by a query that ends there (the cache's range is half-open). Without this
/// the last cell of a row could end with nothing after it while the timeline the
/// row was drawn on still had room: a hole the viewer reads as a cut program.
const guideContextLookahead = Duration(hours: 1);

/// How far before a segment of a split item the OSD reads the cache for the
/// segments before it. One item can be split across the whole of a long film,
/// and every segment is announced as the item it belongs to (see
/// [guideContextReachFor]), so this reaches the cache's retention instead of
/// the filler lookback. Must stay below `cachePastRetention`
/// (lib/cache/schedule_cache.dart), which a unit test checks.
const splitGuideLookback = Duration(hours: 6);

const _hiddenGuideKinds = {'preroll', 'midroll', 'postroll', 'tail', 'fallback'};

/// True for the entry kinds the guide never shows as a cell of their own.
bool isHiddenGuideKind(String kind) => _hiddenGuideKinds.contains(kind);

/// How far before [entry] a reader must look for the entries it shares a cell
/// with, or null when the entry stands on its own.
///
/// A hidden entry is part of the program next to it (up to
/// [guideContextLookback] before it), and a segment of a split item is one
/// program with the segments before it ([splitGuideLookback]): a reader that
/// skips them describes a 24 minute episode as the 4 minutes left at the end
/// of its last segment, which is what the OSD showed for a cut item entered
/// mid-way.
Duration? guideContextReachFor(EpgEntry entry) {
  if (isHiddenGuideKind(entry.kind)) return guideContextLookback;
  if (entry.splitGroup != null) return splitGuideLookback;
  return null;
}

/// One visible guide cell: the entry plus the span the guide draws for it,
/// which is the entry's own span widened by the hidden entries attributed to
/// it. The entry's own `startAt`/`endAt` stay the real airtime; "on air now"
/// for a cell is [isLiveAt], so a live filler counts as its program.
class GuideCell {
  final EpgEntry entry;
  DateTime displayStart;
  DateTime displayEnd;
  final List<EpgEntry> absorbed = [];

  /// True for a run of fallback filler no program could take: the cell stands
  /// for airtime with nothing scheduled, and the guide titles it
  /// [noProgrammingLabel] instead of the clip's own title.
  bool noProgramming = false;

  GuideCell(this.entry)
      : displayStart = entry.startAt,
        displayEnd = entry.endAt;

  /// What the guide writes on the cell: the label for airtime with nothing
  /// scheduled, the item's own title otherwise.
  String get displayTitle => noProgramming ? noProgrammingLabel : entry.displayTitle;

  bool isLiveAt(DateTime now) => !now.isBefore(displayStart) && now.isBefore(displayEnd);
}

/// A run of back-to-back fallback clips: what the channel airs when it has
/// nothing scheduled. Kept whole so the guide can decide about it once.
class _FallbackRun {
  DateTime start;
  DateTime end;
  final List<EpgEntry> clips;

  _FallbackRun(this.start, this.end, this.clips);
}

/// Index of the cell in [cells] covering [t], else the next one starting at or
/// after it, else the last one (0 for an empty row).
int guideIndexForTime(List<GuideCell> cells, DateTime t) {
  if (cells.isEmpty) return 0;
  for (var i = 0; i < cells.length; i++) {
    if (cells[i].isLiveAt(t)) return i;
  }
  for (var i = 0; i < cells.length; i++) {
    if (!cells[i].displayStart.isBefore(t)) return i;
  }
  return cells.length - 1;
}

/// Where a vertical move lands in the adjacent row [target]. From a live cell
/// ([fromLive]) it is the row's live cell at [now], so Up/Down keep the user on
/// the on-air column; with no live cell there, or from a non-live cell, it is
/// the cell covering [anchor] (see [guideIndexForTime]). [landedLive] tells
/// the caller the move followed the live column, so the anchor becomes [now].
({int index, bool landedLive}) guideVerticalTarget(
  List<GuideCell> target, {
  required DateTime anchor,
  required DateTime now,
  required bool fromLive,
}) {
  if (fromLive) {
    final live = target.indexWhere((c) => c.isLiveAt(now));
    if (live >= 0) return (index: live, landedLive: true);
  }
  return (index: guideIndexForTime(target, anchor), landedLive: false);
}

/// The cells for [entries] (any order, not mutated), sorted by start.
List<GuideCell> buildGuideCells(Iterable<EpgEntry> entries,
    {Duration tolerance = const Duration(seconds: 1), Duration? tailCap, Duration? fallbackCap}) {
  final cap = tailCap ?? tailAttributionCap;
  final fbCap = fallbackCap ?? fallbackAttributionCap;
  final sorted = [...entries]..sort((a, b) {
      final byStart = a.startAt.compareTo(b.startAt);
      return byStart != 0 ? byStart : a.endAt.compareTo(b.endAt);
    });
  final cells = <EpgEntry, GuideCell>{};
  // The cell of each split group met so far: a later segment of the group
  // joins it instead of getting a cell of its own.
  final groupCell = <String, GuideCell>{};
  for (final e in sorted) {
    if (isHiddenGuideKind(e.kind)) continue;
    final group = e.kind == 'program' ? e.splitGroup : null;
    final existing = group == null ? null : groupCell[group];
    if (existing == null) {
      final cell = GuideCell(e);
      cells[e] = cell;
      if (group != null) groupCell[group] = cell;
    } else {
      if (e.endAt.isAfter(existing.displayEnd)) existing.displayEnd = e.endAt;
      existing.absorbed.add(e);
      cells[e] = existing;
    }
  }
  final done = <EpgEntry>{};

  // Whether the nearest visible entry before each hidden one is a program: a
  // tail that has one never falls to the next program.
  final hasPreviousProgram = <EpgEntry, bool>{};
  var lastVisibleIsProgram = false;
  for (final e in sorted) {
    final cell = cells[e];
    if (cell != null) {
      lastVisibleIsProgram = e.kind == 'program';
    } else {
      hasPreviousProgram[e] = lastVisibleIsProgram;
    }
  }
  // Where the run of tail entries absorbed by a program starts.
  final tailStart = <GuideCell, DateTime>{};

  // The run of fallback clips each clip belongs to, and whether a run is short
  // enough to be attributed at all.
  final runOf = <EpgEntry, _FallbackRun>{};
  final runs = <_FallbackRun>[];
  _FallbackRun? run;
  for (final e in sorted) {
    if (e.kind != 'fallback') {
      run = null;
      continue;
    }
    if (run != null && !e.startAt.isAfter(run.end.add(tolerance))) {
      if (e.endAt.isAfter(run.end)) run.end = e.endAt;
      run.clips.add(e);
    } else {
      run = _FallbackRun(e.startAt, e.endAt, [e]);
      runs.add(run);
    }
    runOf[e] = run;
  }
  bool shortRun(EpgEntry e) {
    final r = runOf[e];
    return r == null || r.end.difference(r.start) <= fbCap;
  }

  // Walks toward `next` (from the end backwards, so the nearest following
  // visible entry is known) or `previous`, and hands every hidden entry
  // accepted by `pick` to the nearest visible entry on that side when it is a
  // program that touches it.
  void attribute(bool Function(EpgEntry) pick, {required bool next}) {
    final order = next ? sorted.reversed.toList() : sorted;
    GuideCell? neighbour;
    for (final e in order) {
      final cell = cells[e];
      if (cell != null) {
        neighbour = e.kind == 'program' ? cell : null;
        continue;
      }
      if (neighbour == null || done.contains(e) || !pick(e)) continue;
      // A fallback run is attributed whole or not at all, and only when it is
      // short enough to read as the space between two programmes.
      if (e.kind == 'fallback' && !shortRun(e)) continue;
      if (next) {
        if (e.endAt.isBefore(neighbour.displayStart.subtract(tolerance))) continue;
        if (e.kind == 'tail' && (hasPreviousProgram[e]! || neighbour.entry.startAt.difference(e.startAt) > cap)) continue;
        if (e.startAt.isBefore(neighbour.displayStart)) neighbour.displayStart = e.startAt;
        neighbour.absorbed.insert(0, e);
      } else {
        if (e.startAt.isAfter(neighbour.displayEnd.add(tolerance))) continue;
        var end = e.endAt;
        if (e.kind == 'tail') {
          final limit = (tailStart[neighbour] ?? e.startAt).add(cap);
          if (!e.startAt.isBefore(limit)) continue;
          tailStart[neighbour] ??= e.startAt;
          if (end.isAfter(limit)) end = limit;
        }
        if (end.isAfter(neighbour.displayEnd)) neighbour.displayEnd = end;
        neighbour.absorbed.add(e);
      }
      done.add(e);
    }
  }

  attribute((e) => e.kind == 'preroll', next: true);
  attribute((e) => e.kind != 'preroll', next: false);
  attribute((e) => e.kind == 'preroll', next: false);
  attribute((e) => e.kind != 'preroll', next: true);

  // Whatever part of a tail no program carried still aired: the channel was not
  // dark. Hiding it left a hole the viewer reads as the program having been cut —
  // channel 200 showed a 165-minute "007: Operação Skyfall" with an empty stretch
  // after it until the next film (2026-12-09). The cap decides how long the
  // program's cell runs; past it the tail airs as a cell of its own, so a row
  // reads as the program and then what followed it, with nothing missing.
  for (final e in sorted) {
    if (e.kind != 'tail' || cells[e] != null) continue;
    final owner = cells.values.firstWhere(
      (c) => c.absorbed.contains(e),
      orElse: () => GuideCell(e),
    );
    if (identical(owner.entry, e)) {
      cells[e] = owner; // no program took it: the whole tail is a cell
      continue;
    }
    if (!e.endAt.isAfter(owner.displayEnd)) continue; // carried whole
    final rest = GuideCell(e)
      ..displayStart = owner.displayEnd
      ..displayEnd = e.endAt;
    cells[e] = rest;
  }

  // A run of fallback clips no program could take is airtime with nothing
  // scheduled: ONE cell across the whole run, titled "No programming". Listing
  // its clips one by one is what put 1,080 cells of a ten-second ident in a
  // 90-minute hole.
  for (final r in runs) {
    if (r.clips.any(done.contains) || r.clips.any((c) => cells[c] != null)) continue;
    final first = r.clips.first;
    final cell = GuideCell(first)
      ..displayStart = r.start
      ..displayEnd = r.end
      ..noProgramming = true;
    cells[first] = cell;
    for (final c in r.clips.skip(1)) {
      cells[c] = cell;
      cell.absorbed.add(c);
    }
  }

  // A merged cell is reached through each of its segments; it is listed once,
  // at its first.
  final out = [for (final e in sorted) if (cells[e] != null && identical(cells[e]!.entry, e)) cells[e]!];
  // The absorbed entries of a merged cell (segments and breaks) read in time order.
  for (final c in out) {
    c.absorbed.sort((a, b) => a.startAt.compareTo(b.startAt));
  }
  return out;
}
