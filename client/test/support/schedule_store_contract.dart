// The one contract suite every ScheduleCache implementation has to pass: the
// native SQLite store on the VM (`schedule_store_contract_sqlite_test.dart`)
// and the IndexedDB store of the web client, run against idb_shim's in-memory
// factory on the VM (`web_schedule_store_test.dart`) and against the browser's
// real IndexedDB under `flutter test --platform chrome`
// (`web_schedule_store_chrome_test.dart`).
//
// Pure Dart plus http mocking and flutter_test: this file imports no dart:io,
// so it compiles for the web.
import 'dart:convert';

import 'package:client/cache/schedule_cache.dart';
import 'package:client/cache/schedule_sync.dart';
import 'package:client/playhead_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The driver under test: a store, its clock, and a way to wait for writes and
/// to reopen the same backing store (to prove the copy was persisted).
abstract class StoreHarness {
  ScheduleCache get store;

  DateTime get now;
  set now(DateTime value);

  /// Waits until every write the store queued has settled.
  Future<void> flush();

  /// Closes the store and opens it again on the same backing storage, with the
  /// same clock.
  Future<void> reopen();

  /// Closes the store and deletes the backing storage.
  Future<void> dispose();
}

final _t0 = DateTime.utc(2026, 10, 3, 12, 20);

/// A scripted backend serving the four shapes the syncer uses: `/epg/meta`,
/// `/channels`, `/epg/changes` (per-channel tokens over a range) and `/epg`
/// (the rows overlapping a range).
class _ContractBackend {
  _ContractBackend(this.start) {
    schedule.addAll([
      row('c1', 'a', const Duration(minutes: -10), const Duration(hours: 1)),
      row('c1', 'b', const Duration(minutes: 50), const Duration(hours: 1)),
      row('c2', 'x', Duration.zero, const Duration(hours: 2), requires: [
        {'id': 'yt_dlp', 'min_version': '2.0.0', 'config': {'url': 'https://example.test/list'}},
      ]),
    ]);
  }

  final DateTime start;
  final schedule = <Map<String, dynamic>>[];
  int revision = 1;
  int? failStatus;
  final requests = <http.Request>[];

  Map<String, dynamic> row(
    String channel,
    String id,
    Duration offset,
    Duration length, {
    String title = 'T',
    List<Map<String, dynamic>>? requires,
  }) {
    final at = start.add(offset);
    return {
      'id': id,
      'channel_id': channel,
      'kind': 'program',
      'catalog_item_id': 'ci-$id',
      'start_at': at.millisecondsSinceEpoch,
      'end_at': at.add(length).millisecondsSinceEpoch,
      'external_id': 'ext-$id',
      'title': '$title $id',
      'requires': ?requires,
    };
  }

  /// A program in the guide was swapped (a new item, a new title): the token
  /// moved because the catalog item changed, as the backend's token does.
  void editRow(String id, String title) {
    for (final r in schedule) {
      if (r['id'] == id) {
        r['title'] = title;
        r['catalog_item_id'] = '${r['catalog_item_id']}-edited';
      }
    }
  }

  List<Map<String, dynamic>> _overlapping(Map<String, String> query, {bool ignoreChannels = false}) {
    final from = int.tryParse(query['start'] ?? '') ?? 0;
    final to = int.tryParse(query['end'] ?? '') ?? (1 << 62);
    final ids = ignoreChannels ? <String>{} : (query['channels'] ?? '').split(',').where((s) => s.isNotEmpty).toSet();
    return [
      for (final e in schedule)
        if ((e['end_at'] as int) >= from &&
            (e['start_at'] as int) <= to &&
            (ids.isEmpty || ids.contains(e['channel_id'])))
          e,
    ];
  }

  int _fnv(int seed, String payload) {
    var value = seed;
    for (final byte in utf8.encode(payload)) {
      value ^= byte;
      value = (value * 0x01000193) & 0xffffffff;
    }
    return value;
  }

  http.Client get client => MockClient((request) async {
        requests.add(request);
        if (failStatus != null) return http.Response('no', failStatus!);
        final query = request.url.queryParameters;
        switch (request.url.path) {
          case '/channels':
            return http.Response(
              jsonEncode([
                {'id': 'c1', 'number': 1, 'name': 'One'},
                {'id': 'c2', 'number': 2, 'name': 'Two'},
              ]),
              200,
            );
          case '/epg/meta':
            return http.Response(
              jsonEncode({
                'revision': revision,
                'valid_until': 0,
                'freeze_margin_ms': const Duration(hours: 3).inMilliseconds,
                'window_ms': const Duration(hours: 48).inMilliseconds,
              }),
              200,
            );
          case '/epg/changes':
            final rows = _overlapping(query)
              ..sort((a, b) {
                final byChannel = (a['channel_id'] as String).compareTo(b['channel_id'] as String);
                if (byChannel != 0) return byChannel;
                final byStart = (a['start_at'] as int).compareTo(b['start_at'] as int);
                return byStart != 0 ? byStart : (a['id'] as String).compareTo(b['id'] as String);
              });
            final hash = <String, int>{};
            final count = <String, int>{};
            for (final r in rows) {
              final channel = r['channel_id'] as String;
              hash[channel] = _fnv(
                hash[channel] ?? 0,
                '$channel|${r['id']}|${r['start_at']}|${r['end_at']}|${r['catalog_item_id']}|${r['kind']}',
              );
              count[channel] = (count[channel] ?? 0) + 1;
            }
            final horizon = schedule.fold<int>(0, (a, r) {
              final end = r['end_at'] as int;
              return end > a ? end : a;
            });
            return http.Response(
              jsonEncode({
                'revision': revision,
                'horizon_ms': horizon,
                'channels': {
                  for (final id in hash.keys) id: '${hash[id]!.toRadixString(16).padLeft(8, '0')}:${count[id]}',
                },
              }),
              200,
            );
          case '/epg':
            final rows = _overlapping(query)..sort((a, b) => (a['start_at'] as int).compareTo(b['start_at'] as int));
            return http.Response(
              jsonEncode(rows),
              200,
              headers: {'etag': 'e$revision', 'x-epg-revision': '$revision'},
            );
        }
        return http.Response('not found', 404);
      });
}

void runScheduleStoreContract(String label, Future<StoreHarness> Function() openHarness) {
  group('$label schedule store contract', () {
    late StoreHarness h;
    late _ContractBackend backend;
    late ScheduleSyncer syncer;

    List<String> idsOf(String channel, DateTime from, DateTime to) =>
        h.store.entriesInRange(channel, from, to).map((e) => e.id).toList();

    String? titleOf(String channel, String id) {
      for (final e in h.store.allEntries(channel)) {
        if (e.id == id) return e.title;
      }
      return null;
    }

    int epgRequests() => backend.requests.where((r) => r.url.path == '/epg').length;

    setUp(() async {
      h = await openHarness();
      h.now = _t0;
      backend = _ContractBackend(_t0);
      syncer = ScheduleSyncer(
        api: PlayheadApi(baseUrl: 'http://backend.test', deviceToken: 'tok', client: backend.client),
        cache: h.store,
        interval: const Duration(minutes: 15),
      );
    });

    tearDown(() async {
      syncer.stop();
      await h.dispose();
    });

    test('a fresh sync fills the window and records the bookkeeping', () async {
      expect(await syncer.syncNow(), SyncOutcome.updated);
      expect(h.store.channels().map((c) => c.id), ['c1', 'c2']);
      expect(idsOf('c1', _t0.subtract(const Duration(hours: 1)), _t0.add(const Duration(hours: 6))), ['a', 'b']);
      expect(idsOf('c2', _t0, _t0.add(const Duration(hours: 6))), ['x']);
      expect(h.store.revision, 1);
      expect(h.store.backendWindow, const Duration(hours: 48));
      expect(h.store.lastSyncAt, _t0);
      expect(h.store.channelSync().keys.toSet(), {'c1', 'c2'});
      // The backend's horizon is the last end of the whole schedule (c2's x).
      expect(h.store.channelSync()['c1']!.endAt, _t0.add(const Duration(hours: 2)));
      expect(h.store.channelSync()['c2']!.endAt, _t0.add(const Duration(hours: 2)));
      expect(h.store.storedEnds(), {
        'c1': _t0.add(const Duration(hours: 1, minutes: 50)),
        'c2': _t0.add(const Duration(hours: 2)),
      });
      // The requirements of what is on the guide are recorded with the guide.
      expect(h.store.storedRequirements()['c2']?.map((r) => r.id), contains('yt_dlp'));

      // The guide reads one channel's window, ordered, without decoding more.
      expect(idsOf('c1', _t0.subtract(const Duration(minutes: 20)), _t0.add(const Duration(minutes: 30))), ['a']);
      expect(idsOf('c1', _t0, _t0.add(const Duration(hours: 2))), ['a', 'b']);
      expect(h.store.entriesInRange('c1', _t0, _t0.add(const Duration(hours: 2))).every((e) => !e.startAt.isAfter(e.endAt)), isTrue);
    });

    test('an incremental refresh replaces only the channel whose mutable head moved', () async {
      expect(await syncer.syncNow(), SyncOutcome.updated);
      expect(await syncer.syncNow(), SyncOutcome.unchanged, reason: 'nothing moved: no guide request');
      final before = epgRequests();

      backend
        ..editRow('a', 'Edited a')
        ..revision = 2;
      expect(await syncer.syncNow(), SyncOutcome.updated);
      expect(epgRequests(), before + 1, reason: 'only the moved channel is fetched');
      expect(titleOf('c1', 'a'), 'Edited a');
      expect(titleOf('c1', 'b'), 'T b');
      expect(titleOf('c2', 'x'), 'T x');
      expect(idsOf('c1', _t0.subtract(const Duration(hours: 1)), _t0.add(const Duration(hours: 6))), ['a', 'b']);
      expect(h.store.revision, 2);
    });

    test('the tail appends what came after the copy and advances the frontier', () async {
      expect(await syncer.syncNow(), SyncOutcome.updated);
      backend.schedule.add(backend.row('c2', 'e', const Duration(hours: 5), const Duration(hours: 1)));
      backend.revision = 2;
      expect(await syncer.syncNow(), SyncOutcome.updated);
      expect(idsOf('c2', _t0, _t0.add(const Duration(hours: 8))), ['x', 'e']);
      expect(idsOf('c1', _t0.subtract(const Duration(hours: 1)), _t0.add(const Duration(hours: 8))), ['a', 'b']);
      expect(h.store.storedEnds()['c2'], _t0.add(const Duration(hours: 6)));
      expect(h.store.channelSync()['c2']!.endAt, _t0.add(const Duration(hours: 6)));
    });

    test('a window roll drops nothing that is still in the past retention', () async {
      expect(await syncer.syncNow(), SyncOutcome.updated);
      h.now = _t0.add(const Duration(hours: 4));
      backend.schedule.add(backend.row('c1', 'future', const Duration(hours: 10), const Duration(hours: 1)));
      backend.revision = 2;
      expect(await syncer.syncNow(), SyncOutcome.updated);
      // a, b and x all ended within the six hour past retention: nothing is
      // dropped when the window rolls forward, and the new tail is stored.
      expect(idsOf('c1', _t0.subtract(const Duration(minutes: 20)), _t0.add(const Duration(hours: 12))), ['a', 'b', 'future']);
      expect(idsOf('c2', _t0.subtract(const Duration(minutes: 20)), _t0.add(const Duration(hours: 12))), ['x']);
      expect(h.store.storedEnds()['c1'], _t0.add(const Duration(hours: 11)));
    });

    test('a failed refresh leaves the stored copy intact', () async {
      expect(await syncer.syncNow(), SyncOutcome.updated);
      backend
        ..editRow('a', 'Edited a')
        ..revision = 2
        ..failStatus = 500;
      expect(await syncer.syncNow(), SyncOutcome.failed);
      expect(titleOf('c1', 'a'), 'T a');
      expect(h.store.revision, 1);
      expect(h.store.lastSyncAt, _t0);
      expect(h.store.storedEnds(), {
        'c1': _t0.add(const Duration(hours: 1, minutes: 50)),
        'c2': _t0.add(const Duration(hours: 2)),
      });
    });

    test('the copy, the bookkeeping and the requirements survive reopening the store', () async {
      expect(await syncer.syncNow(), SyncOutcome.updated);
      backend
        ..editRow('a', 'Edited a')
        ..revision = 2;
      expect(await syncer.syncNow(), SyncOutcome.updated);
      backend.schedule.add(backend.row('c2', 'e', const Duration(hours: 5), const Duration(hours: 1)));
      backend.revision = 3;
      expect(await syncer.syncNow(), SyncOutcome.updated);

      final expectedEnds = h.store.storedEnds();
      final expectedSync = h.store.channelSync();
      final expectedReqs = h.store.storedRequirements();
      await h.flush();
      await h.reopen();

      expect(h.store.channels().map((c) => c.id), ['c1', 'c2']);
      expect(idsOf('c1', _t0.subtract(const Duration(hours: 1)), _t0.add(const Duration(hours: 8))), ['a', 'b']);
      expect(idsOf('c2', _t0, _t0.add(const Duration(hours: 8))), ['x', 'e']);
      expect(titleOf('c1', 'a'), 'Edited a');
      expect(h.store.storedEnds(), expectedEnds);
      expect(h.store.channelSync().keys, expectedSync.keys);
      for (final id in expectedSync.keys) {
        expect(h.store.channelSync()[id]!.endAt, expectedSync[id]!.endAt);
        expect(h.store.channelSync()[id]!.token, expectedSync[id]!.token);
      }
      expect(h.store.revision, 3);
      expect(h.store.lastSyncAt, _t0);
      expect(h.store.backendWindow, const Duration(hours: 48));
      expect(h.store.storedRequirements()['c2'], expectedReqs['c2']);
    });

    test('clear empties the stored copy', () async {
      expect(await syncer.syncNow(), SyncOutcome.updated);
      h.store.clear();
      await h.flush();
      expect(h.store.channels(), isEmpty);
      await h.reopen();
      expect(h.store.channels(), isEmpty);
      expect(h.store.allEntries('c1'), isEmpty);
      expect(h.store.channelSync(), isEmpty);
      expect(h.store.revision, isNull);
      expect(h.store.lastSyncAt, isNull);
    });
  });
}
