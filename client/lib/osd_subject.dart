// What the player OSD describes while an entry is on air: the guide's program,
// never a filler. A hidden-kind entry (preroll, midroll, postroll, tail,
// fallback) is part of the program the guide attributes it to
// (`buildGuideCells`, the one attribution rule shared with the EPG), so the OSD
// keeps showing that program, over its displayed span (the program plus the
// filler absorbed by it). A tail is attributed to the previous program only for
// the capped time (`tailAttributionCap`); past it, or with no program to
// attribute it to, the OSD names the channel and shows no program details. A run
// of fallback filler too long to attribute is the same: the channel, not an
// ident. Pure.
import 'epg_guide.dart';
import 'playhead_api.dart';

class OsdSubject {
  /// The program the OSD describes. For airtime with nothing scheduled
  /// ([channelOnly]) it is the filler entry, and only its id and span are read.
  final EpgEntry program;

  /// The displayed span: the program's own span widened by its filler.
  final DateTime start;
  final DateTime end;

  /// The next visible program after this one, or null when not known yet.
  final EpgEntry? next;

  /// True when the entry on air is filler shown as the program it belongs to.
  final bool attributed;

  /// True when nothing describes the airtime but the channel itself (a tail
  /// past its capped attribution): no program details, no progress.
  final bool channelOnly;

  const OsdSubject({required this.program, required this.start, required this.end, this.next, this.attributed = false, this.channelOnly = false});

  /// Identifies what is announced: it only changes when the program does, so
  /// a filler of the same program never re-announces.
  String get key => channelOnly ? 'channel' : program.id;
}

/// The schedule instant a picture is at: the unit's [entryStart] plus how far
/// its file has played past [itemOffset] (where in the file the unit starts, so
/// a split segment or a mid-program tune-in reads true), kept within the unit's
/// own [clipDuration]. Pure.
DateTime picturePlayheadAt(DateTime entryStart, Duration itemOffset, Duration clipDuration, Duration filePosition) {
  var played = filePosition - itemOffset;
  if (played.isNegative) played = Duration.zero;
  if (played > clipDuration) played = clipDuration;
  return entryStart.add(played);
}

/// The subject for [current], one of [entries] (the known schedule of the
/// channel, any order) at [now] (needed to tell when a partly attributed tail
/// has passed its cap; null counts as inside it). A hidden entry no cell
/// absorbed (nothing to attribute it to) is described as itself, over its own
/// span, except a tail and a fallback too long to attribute, which are the
/// channel's.
OsdSubject osdSubjectFor(Iterable<EpgEntry> entries, EpgEntry current,
    {Duration tolerance = const Duration(seconds: 1), DateTime? now, Duration? tailCap, Duration? fallbackCap}) {
  final cells = buildGuideCells(entries, tolerance: tolerance, tailCap: tailCap, fallbackCap: fallbackCap);
  // The announcement's "next" is the next programme. A filler cell the guide now
  // draws (a tail nobody carried) is not one, or the OSD would announce "Tail" as
  // what comes next.
  EpgEntry? nextProgram(int from) {
    for (var j = from; j < cells.length && j >= 0; j++) {
      if (!isHiddenGuideKind(cells[j].entry.kind)) return cells[j].entry;
    }
    return null;
  }

  OsdSubject channelOnly(int nextIndex) => OsdSubject(
      program: current,
      start: current.startAt,
      end: current.endAt,
      next: nextProgram(nextIndex),
      channelOnly: true);
  for (var i = 0; i < cells.length; i++) {
    final cell = cells[i];
    final owns = cell.entry.id == current.id || cell.absorbed.any((a) => a.id == current.id);
    if (!owns) continue;
    // A run of fallback filler no program could take is the channel with
    // nothing scheduled, whichever clip of the run is on air.
    if (cell.noProgramming) return channelOnly(i + 1);
    // A tail that became a cell of its own (nothing carried it) is filler: it
    // does not say what airs, so the announcement stays the channel's, the way it
    // was when the tail was hidden. A tail carried by a program past its cap says
    // nothing either once the program's cell has ended.
    if (current.kind == 'tail' && identical(cell.entry, current)) return channelOnly(i + 1);
    if (current.kind == 'tail' && now != null && !now.isBefore(cell.displayEnd)) return channelOnly(i + 1);
    return OsdSubject(
      program: cell.entry,
      start: cell.displayStart,
      end: cell.displayEnd,
      next: nextProgram(i + 1),
      attributed: cell.entry.id != current.id,
    );
  }
  var nextIndex = cells.indexWhere((c) => !c.displayStart.isBefore(current.endAt.subtract(tolerance)));
  if (current.kind == 'tail') return channelOnly(nextIndex);
  final next = nextProgram(nextIndex);
  return OsdSubject(program: current, start: current.startAt, end: current.endAt, next: next);
}
