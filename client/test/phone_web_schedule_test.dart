// Pure rows behind the phone-web shell: the guide, the channel list, the
// channel strip and the on-air agenda all come from the same offline schedule
// cache the television guide reads.
import 'package:client/cache/memory_schedule_store.dart';
import 'package:client/phone/phone_schedule.dart';
import 'package:client/playhead_api.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime.utc(2026, 12, 27, 18, 0);

EpgEntry _entry(
  String id,
  DateTime start,
  Duration length, {
  String? title,
  int? year,
  String? genres,
}) => EpgEntry(
  id: id,
  kind: 'program',
  catalogItemId: 'ci-$id',
  startAt: start,
  endAt: start.add(length),
  title: title ?? 'Title $id',
  durationMs: length.inMilliseconds,
  productionYear: year,
  genres: genres,
);

MemoryScheduleStore cacheWith(Map<String, List<EpgEntry>> entries) {
  final cache = MemoryScheduleStore(clock: () => _now);
  cache.replaceChannels([
    PlayheadChannel(id: 'c1', number: 304, name: 'Films'),
    PlayheadChannel(id: 'c2', number: 4, name: 'News'),
  ]);
  cache.applySnapshot(entries, from: _now.subtract(const Duration(hours: 6)));
  return cache;
}

void main() {
  test('agenda shows the live programme and the next slots with progress', () {
    final cache = cacheWith({
      'c1': [
        _entry(
          'a',
          _now.subtract(const Duration(minutes: 30)),
          const Duration(hours: 1),
          title: 'Current Film',
          year: 1989,
          genres: 'Adventure, Comedy',
        ),
        _entry('b', _now.add(const Duration(minutes: 30)), const Duration(hours: 2), title: 'Next Film'),
        _entry('c', _now.add(const Duration(hours: 2, minutes: 30)), const Duration(hours: 1), title: 'Late Film'),
      ],
    });
    addTearDown(cache.close);

    final agenda = phoneAgenda(cache, 'c1', _now, limit: 3);
    expect(agenda.map((r) => r.title), ['Current Film', 'Next Film', 'Late Film']);
    expect(agenda.first.isCurrent, isTrue);
    expect(agenda.first.progress, closeTo(0.5, 0.001));
    expect(agenda.first.meta, '1989 · Adventure · 1h');
    expect(agenda[1].isCurrent, isFalse);
    expect(agenda[1].progress, 0);

    final info = phoneChannelSchedule(cache, PlayheadChannel(id: 'c1', number: 304, name: 'Films'), _now);
    expect(info.current?.title, 'Current Film');
    expect(info.nextTitle, 'Next Film');
    expect(info.nextStart, _now.add(const Duration(minutes: 30)));
  });

  test('the next programme is reported when a channel is between slots', () {
    final cache = cacheWith({
      'c2': [
        _entry('x', _now.add(const Duration(minutes: 15)), const Duration(hours: 1), title: 'Later'),
      ],
    });
    addTearDown(cache.close);
    final info = phoneChannelSchedule(cache, PlayheadChannel(id: 'c2', number: 4, name: 'News'), _now);
    expect(info.current, isNull);
    expect(info.nextTitle, 'Later');
    expect(info.nextStart, _now.add(const Duration(minutes: 15)));
    final agenda = phoneAgenda(cache, 'c2', _now, limit: 2);
    expect(agenda.single.title, 'Later');
    expect(agenda.single.isCurrent, isFalse);
  });

  test('missing cache data degrades to empty rows, never throws', () {
    final cache = MemoryScheduleStore(clock: () => _now);
    addTearDown(cache.close);
    expect(phoneAgenda(cache, 'missing', _now), isEmpty);
    final info = phoneChannelSchedule(cache, PlayheadChannel(id: 'c', number: 1, name: 'One'), _now);
    expect(info.current, isNull);
    expect(info.nextTitle, isNull);
  });
}
