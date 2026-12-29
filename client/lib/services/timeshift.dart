// User-controlled offset from the live channel timeline. The channel stays a
// wall-clock schedule; a viewer who pauses or seeks gets a virtual now (the
// schedule instant the picture is at) that trails or leads the wall clock.
// Pure state so the player can keep the offset in a notifier and every UI can
// derive the same labels without rebuilding the player page.
import 'package:flutter/foundation.dart';

/// Step used by the rewind and fast-forward transport controls.
const timeshiftSeekStep = Duration(seconds: 10);

@immutable
class TimeshiftState {
  /// True while the viewer deliberately paused playback.
  final bool paused;

  /// Wall clock minus virtual now while playing (positive: behind live,
  /// negative: ahead of live). While paused, [frozenVirtual] is authoritative;
  /// this field keeps the last offset for display/tests.
  final Duration offset;

  /// The virtual instant frozen while paused.
  final DateTime? frozenVirtual;

  const TimeshiftState({
    this.paused = false,
    this.offset = Duration.zero,
    this.frozenVirtual,
  });

  static const live = TimeshiftState();

  bool get isLive => !paused && offset == Duration.zero;
  bool get isOffLive => !isLive;
  bool get isBehindLive => paused || offset > Duration.zero;

  /// The schedule instant the picture should be at for [wallUtc].
  DateTime virtualNow(DateTime wallUtc) {
    final wall = wallUtc.toUtc();
    if (paused) return frozenVirtual ?? wall;
    return wall.subtract(offset);
  }

  /// How far the picture is behind the live wall clock at [wallUtc]. Negative
  /// when the viewer skipped ahead of live.
  Duration behindLiveAt(DateTime wallUtc) =>
      wallUtc.toUtc().difference(virtualNow(wallUtc));

  /// Freezes the current virtual instant at [wallUtc].
  TimeshiftState pauseAt(DateTime wallUtc) {
    if (paused) return this;
    final wall = wallUtc.toUtc();
    final virtual = virtualNow(wall);
    return TimeshiftState(
      paused: true,
      offset: wall.difference(virtual),
      frozenVirtual: virtual,
    );
  }

  /// Resumes from the frozen instant; the time spent paused becomes lag.
  TimeshiftState resumeAt(DateTime wallUtc) {
    if (!paused) return this;
    final wall = wallUtc.toUtc();
    final virtual = frozenVirtual ?? wall;
    return TimeshiftState(
      paused: false,
      offset: wall.difference(virtual),
    );
  }

  /// Moves the timeline to [target], keeping the paused state. A paused seek
  /// moves the frozen instant instead of resuming playback.
  TimeshiftState seekTo(DateTime target, DateTime wallUtc) {
    final wall = wallUtc.toUtc();
    final virtual = target.toUtc();
    return TimeshiftState(
      paused: paused,
      offset: wall.difference(virtual),
      frozenVirtual: paused ? virtual : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TimeshiftState &&
      other.paused == paused &&
      other.offset == offset &&
      other.frozenVirtual == frozenVirtual;

  @override
  int get hashCode => Object.hash(paused, offset, frozenVirtual);

  @override
  String toString() =>
      'TimeshiftState(paused: $paused, offset: $offset, frozenVirtual: $frozenVirtual)';
}

/// Compact `m:ss` / `h:mm:ss`, with a leading minus when negative.
String formatTimeshift(Duration value) {
  final negative = value.isNegative;
  final abs = value.abs();
  final h = abs.inHours;
  final m = abs.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = abs.inSeconds.remainder(60).toString().padLeft(2, '0');
  final text = h > 0 ? '$h:$m:$s' : '${abs.inMinutes}:$s';
  return negative ? '-$text' : text;
}

/// Long status for the OSD, e.g. `BEHIND LIVE 0:12` or `PAUSED`.
String timeshiftStatusLabel(TimeshiftState state, DateTime wallUtc) {
  if (state.paused) {
    final behind = state.behindLiveAt(wallUtc);
    if (behind > Duration.zero) {
      return 'PAUSED · ${formatTimeshift(behind)} BEHIND LIVE';
    }
    if (behind < Duration.zero) return 'PAUSED · AHEAD OF LIVE';
    return 'PAUSED';
  }
  final behind = state.behindLiveAt(wallUtc);
  if (behind == Duration.zero) return 'LIVE';
  if (behind > Duration.zero) {
    return 'BEHIND LIVE ${formatTimeshift(behind)}';
  }
  return 'AHEAD OF LIVE ${formatTimeshift(-behind)}';
}

/// Short label for the compact phone pill.
String timeshiftShortLabel(TimeshiftState state, DateTime wallUtc) {
  if (state.paused) return 'PAUSED';
  final behind = state.behindLiveAt(wallUtc);
  if (behind == Duration.zero) return 'LIVE';
  if (behind > Duration.zero) {
    return 'BEHIND ${formatTimeshift(behind)}';
  }
  return 'AHEAD ${formatTimeshift(-behind)}';
}

/// The in-item target for a rewind/fast-forward step, bounded by the item's
/// own start and end (issue #18: seek within the current program).
Duration seekWithinEntry({
  required Duration current,
  required Duration delta,
  required Duration clipDuration,
}) {
  var clampedCurrent = current;
  if (clampedCurrent < Duration.zero) clampedCurrent = Duration.zero;
  if (clampedCurrent > clipDuration) clampedCurrent = clipDuration;
  var target = clampedCurrent + delta;
  if (target < Duration.zero) target = Duration.zero;
  if (target > clipDuration) target = clipDuration;
  return target;
}

/// Where the engine should jump to return to live inside the same channel
/// unit, or null when going live needs a fresh unit/stream (the live edge is
/// outside the current unit or before the media source's own start).
///
/// The engine position is relative to the source's start ([playbackOffset]):
/// a server transcode that starts at a wall-clock position reports zero there.
Duration? goLiveInPlaceTarget({
  required DateTime wallUtc,
  required DateTime entryStartAt,
  required Duration entryClipDuration,
  required Duration entryItemOffset,
  required Duration playbackOffset,
}) {
  final elapsed = wallUtc.toUtc().difference(entryStartAt.toUtc());
  if (elapsed.isNegative || elapsed >= entryClipDuration) return null;
  final filePosition = entryItemOffset + elapsed;
  if (filePosition < playbackOffset) return null;
  return filePosition - playbackOffset;
}
