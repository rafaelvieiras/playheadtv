// What a channel's guide needs from this device, answered from entries that are
// already in hand. It lives on its own (not in channel_filter.dart) because both
// halves of the app ask the question: the filter asks it of the cache, and the
// cache records the answer while it writes the guide, so the filter never has to.
import '../playhead_api.dart';
import 'plugin_manifest.dart';

/// How far ahead a channel's requirements are read.
///
/// The question this answers is "can this device play this channel", asked while
/// the app is starting, so it is about what the channel airs now — not about every
/// program the cache holds for the next two days. The whole window cost a 1.4 s
/// freeze on the box: fifty channels of a 48 h window is ~70k entries, and each one
/// is a JSON blob that has to be decoded to be asked whether it needs a plugin.
///
/// Six hours is the compromise, and it errs in the direction that hurts less: a
/// channel that plays fine now stays visible even if it needs a plugin the day
/// after tomorrow, because hiding what works is the worse of the two mistakes.
const requirementLookahead = Duration(hours: 6);

/// True when [entry] is inside the window these questions are asked about — the
/// same test the range read does in SQL (`start_at < end AND end_at > start`).
bool inRequirementWindow(EpgEntry entry, DateTime from, DateTime until) =>
    entry.startAt.isBefore(until) && entry.endAt.isAfter(from);

/// The plugins a channel's guide needs, one entry per plugin id (the strictest
/// minimum wins across the window).
Map<String, EpgRequirement> requirementsOfEntries(
  Iterable<EpgEntry> entries, {
  required DateTime from,
  required DateTime until,
}) {
  final out = <String, EpgRequirement>{};
  for (final entry in entries) {
    if (!inRequirementWindow(entry, from, until)) continue;
    for (final requirement in entry.requires) {
      final existing = out[requirement.id];
      if (existing == null) {
        out[requirement.id] = requirement;
        continue;
      }
      final oldMin = existing.minVersion;
      final newMin = requirement.minVersion;
      if (newMin != null && (oldMin == null || comparePluginVersions(newMin, oldMin) > 0)) {
        out[requirement.id] = requirement;
      }
    }
  }
  return out;
}
