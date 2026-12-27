// What the phone's guide, channels list, channel strip and on-air agenda show:
// the same schedule cache the television guide reads, reduced to the rows the
// variant-E layout needs. Pure Dart so the layout widgets stay presentational.
import '../cache/schedule_cache.dart';
import '../epg_guide.dart';
import '../playhead_api.dart';

class PhoneProgramRow {
  final String title;
  final String meta;
  final DateTime start;
  final DateTime end;
  final bool isCurrent;
  final double progress;

  const PhoneProgramRow({
    required this.title,
    required this.meta,
    required this.start,
    required this.end,
    required this.isCurrent,
    required this.progress,
  });
}

class PhoneChannelSchedule {
  final PlayheadChannel channel;
  final PhoneProgramRow? current;
  final String? nextTitle;
  final DateTime? nextStart;

  const PhoneChannelSchedule({
    required this.channel,
    required this.current,
    required this.nextTitle,
    required this.nextStart,
  });
}

String phoneHhmm(DateTime dt) {
  final l = dt.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

String _durationLabel(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  if (h > 0 && m > 0) return '${h}h ${m}m';
  if (h > 0) return '${h}h';
  return '${d.inMinutes} min';
}

String _programMeta(EpgEntry entry, Duration scheduled) {
  final parts = <String>[];
  if (entry.productionYear != null) parts.add('${entry.productionYear}');
  final genres = entry.genres?.trim() ?? '';
  if (genres.isNotEmpty) parts.add(genres.split(',').first.trim());
  if (scheduled.inMinutes > 0) parts.add(_durationLabel(scheduled));
  return parts.join(' · ');
}

List<GuideCell> _cells(ScheduleCache? cache, String channelId, DateTime now) {
  if (cache == null || channelId.isEmpty) return const [];
  try {
    final horizonCandidate = now.add(const Duration(hours: 24));
    final horizon = cache.horizonEnd;
    var end = horizon.isBefore(horizonCandidate) ? horizon : horizonCandidate;
    if (!end.isAfter(now)) end = now.add(const Duration(hours: 6));
    final raw = cache.entriesInRange(
      channelId,
      now.subtract(guideContextLookback),
      end,
    );
    if (raw.isEmpty) return const [];
    return buildGuideCells(raw);
  } catch (_) {
    return const [];
  }
}

PhoneProgramRow _rowFor(
  GuideCell cell,
  DateTime now, {
  required bool current,
}) {
  final duration = cell.displayEnd.difference(cell.displayStart);
  var progress = 0.0;
  if (current && duration.inMilliseconds > 0) {
    progress =
        now.difference(cell.displayStart).inMilliseconds /
        duration.inMilliseconds;
    progress = progress.clamp(0.0, 1.0).toDouble();
  }
  return PhoneProgramRow(
    title: cell.displayTitle,
    meta: _programMeta(cell.entry, duration),
    start: cell.displayStart,
    end: cell.displayEnd,
    isCurrent: current,
    progress: progress,
  );
}

/// The current programme and the next few slots of [channelId].
List<PhoneProgramRow> phoneAgenda(
  ScheduleCache? cache,
  String channelId,
  DateTime now, {
  int limit = 4,
}) {
  final cells = _cells(cache, channelId, now);
  if (cells.isEmpty || limit <= 0) return const [];
  final index = guideIndexForTime(cells, now);
  final out = <PhoneProgramRow>[];
  for (var i = index; i < cells.length && out.length < limit; i++) {
    final current = cells[i].isLiveAt(now);
    if (out.isEmpty && !current) {
      // The schedule starts in the future: show the next slot as upcoming,
      // not as "on air now".
      out.add(_rowFor(cells[i], now, current: false));
      continue;
    }
    out.add(_rowFor(cells[i], now, current: current));
  }
  return out;
}

/// Current/next summary for one channel, used by the guide, the channel list
/// and the horizontal channel strip.
PhoneChannelSchedule phoneChannelSchedule(
  ScheduleCache? cache,
  PlayheadChannel channel,
  DateTime now,
) {
  final cells = _cells(cache, channel.id, now);
  if (cells.isEmpty) {
    return PhoneChannelSchedule(
      channel: channel,
      current: null,
      nextTitle: null,
      nextStart: null,
    );
  }
  final index = guideIndexForTime(cells, now);
  final cell = cells[index];
  final live = cell.isLiveAt(now);
  String? nextTitle;
  DateTime? nextStart;
  if (index + 1 < cells.length) {
    nextTitle = cells[index + 1].displayTitle;
    nextStart = cells[index + 1].displayStart;
  }
  return PhoneChannelSchedule(
    channel: channel,
    current: live ? _rowFor(cell, now, current: true) : null,
    nextTitle: live ? nextTitle : cell.displayTitle,
    nextStart: live ? nextStart : cell.displayStart,
  );
}
