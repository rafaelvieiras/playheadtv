// Previous/next program navigation over one channel's guide entries. Pure so
// the player and its tests share the same rule: hidden filler entries are not
// programs and are skipped in both directions.
import 'epg_guide.dart';
import 'playhead_api.dart';

bool _valid(EpgEntry entry) => entry.endAt.isAfter(entry.startAt);

/// The first visible program starting at or after [current] ends.
EpgEntry? nextProgramAfter(Iterable<EpgEntry> entries, EpgEntry current) {
  final sorted = entries.where(_valid).toList()
    ..sort((a, b) => a.startAt.compareTo(b.startAt));
  for (final entry in sorted) {
    if (entry.id == current.id) continue;
    if (entry.startAt.isBefore(current.endAt)) continue;
    if (!isHiddenGuideKind(entry.kind)) return entry;
  }
  return null;
}

/// The last visible program ending at or before [current] starts.
EpgEntry? previousProgramBefore(Iterable<EpgEntry> entries, EpgEntry current) {
  final sorted = entries.where(_valid).toList()
    ..sort((a, b) => a.startAt.compareTo(b.startAt));
  for (final entry in sorted.reversed) {
    if (entry.id == current.id) continue;
    if (entry.endAt.isAfter(current.startAt)) continue;
    if (!isHiddenGuideKind(entry.kind)) return entry;
  }
  return null;
}
