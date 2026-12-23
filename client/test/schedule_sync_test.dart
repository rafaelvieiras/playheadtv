// Unit test (mock HTTP client standing in for the backend, in-memory cache) for
// the background syncer.
//
// A refresh used to download and re-apply the whole guide. It can: the payload
// was anchored to "now", so its far end slid with the clock and no validator ever
// matched, and every sync walked tens of thousands of rows to find that a couple
// of them had changed. The contract now is incremental, and these tests are about
// the two requests that make it work: a small per-channel token over the part of
// the guide that can still change, and a tail of everything after what the client
// already holds.
import 'dart:convert';
import 'dart:io';

import 'package:client/platform/io/file_art_cache.dart';
import 'package:client/cache/schedule_cache.dart';
import 'package:client/cache/schedule_sync.dart';
import 'package:client/playhead_api.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _now = DateTime.utc(2026, 10, 3, 12, 20);

Map<String, dynamic> _json(String channel, String id, DateTime start, Duration length, {String title = 'T'}) => {
      'id': id,
      'image_primary_tag': 'tag-$id',
      'tenant_id': 'default',
      'channel_id': channel,
      'kind': 'program',
      'catalog_item_id': 'ci-$id',
      'start_at': start.millisecondsSinceEpoch,
      'end_at': start.add(length).millisecondsSinceEpoch,
      'external_id': 'jf-$id',
      'title': '$title $id',
    };

/// A scripted backend, faithful to the three shapes the syncer uses: the guide
/// range (`/epg`, filtered by `start`, `end` and `channels`), the per-channel
/// tokens over a range (`/epg/changes`) and the window (`/epg/meta`).
class _FakeBackend {
  List<Map<String, dynamic>> schedule;
  int revision = 1;
  Duration? window = const Duration(hours: 48);
  Duration freeze = const Duration(hours: 3);
  bool down = false;
  int? failWith; // status for every request
  final requests = <http.Request>[];

  _FakeBackend(this.schedule);

  http.Client get client => MockClient((request) async {
        requests.add(request);
        if (down) throw http.ClientException('connection refused');
        if (failWith != null) return http.Response('no', failWith!);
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
                'freeze_margin_ms': freeze.inMilliseconds,
                if (window != null) 'window_ms': window!.inMilliseconds,
              }),
              200,
            );
          case '/epg/changes':
            return http.Response(jsonEncode(_changes(query)), 200);
          case '/epg':
            return http.Response(jsonEncode(_range(query)), 200, headers: {'x-epg-revision': '$revision'});
        }
        return http.Response('not found', 404);
      });

  /// The rows overlapping [start, end], the same filter the backend applies.
  List<Map<String, dynamic>> _overlapping(Map<String, String> query) {
    final start = int.tryParse(query['start'] ?? '') ?? 0;
    final end = int.tryParse(query['end'] ?? '') ?? (1 << 62);
    final ids = (query['channels'] ?? query['channel_id'] ?? '')
        .split(',')
        .where((id) => id.isNotEmpty)
        .toSet();
    return [
      for (final entry in schedule)
        if ((entry['end_at'] as int) >= start &&
            (entry['start_at'] as int) <= end &&
            (ids.isEmpty || ids.contains(entry['channel_id'])))
          entry,
    ];
  }

  List<Map<String, dynamic>> _range(Map<String, String> query) {
    final rows = _overlapping(query)..sort((a, b) => (a['start_at'] as int).compareTo(b['start_at'] as int));
    return rows;
  }

  /// The same summary the backend builds: a chained FNV-1a over what each row is,
  /// so a swapped program with identical times still moves the token.
  Map<String, dynamic> _changes(Map<String, String> query) {
    final rows = _overlapping(query)
      ..sort((a, b) {
        final byChannel = (a['channel_id'] as String).compareTo(b['channel_id'] as String);
        if (byChannel != 0) return byChannel;
        final byStart = (a['start_at'] as int).compareTo(b['start_at'] as int);
        return byStart != 0 ? byStart : (a['id'] as String).compareTo(b['id'] as String);
      });
    final hash = <String, int>{};
    final count = <String, int>{};
    for (final row in rows) {
      final channel = row['channel_id'] as String;
      final previous = hash[channel] ?? 0;
      hash[channel] = _fnv(previous,
          '$channel|${row['id']}|${row['start_at']}|${row['end_at']}|${row['catalog_item_id']}|${row['kind']}');
      count[channel] = (count[channel] ?? 0) + 1;
    }
    final horizon = [for (final row in schedule) row['end_at'] as int].fold<int>(0, (a, b) => a > b ? a : b);
    return {
      'revision': revision,
      'horizon_ms': horizon,
      'channels': {
        for (final id in hash.keys) id: '${hash[id]!.toRadixString(16).padLeft(8, '0')}:${count[id]}',
      },
    };
  }

  int _fnv(int seed, String payload) {
    var value = seed;
    for (final byte in utf8.encode(payload)) {
      value ^= byte;
      value = (value * 0x01000193) & 0xffffffff;
    }
    return value;
  }
}

void fakeChannels(ScheduleCache cache) {
  cache.replaceChannels([
    PlayheadChannel.fromJson(const {'id': 'c1', 'number': 1, 'name': 'One'}),
    PlayheadChannel.fromJson(const {'id': 'c2', 'number': 2, 'name': 'Two'}),
  ]);
}

void main() {
  late _FakeBackend backend;
  late ScheduleCache cache;
  late ScheduleSyncer syncer;

  List<Map<String, dynamic>> initial() => [
        _json('c1', 'a', _now.subtract(const Duration(minutes: 10)), const Duration(hours: 1)),
        _json('c1', 'b', _now.add(const Duration(minutes: 50)), const Duration(hours: 1)),
        _json('c2', 'x', _now, const Duration(hours: 2)),
      ];

  setUp(() {
    backend = _FakeBackend(initial());
    cache = SqliteScheduleCache.inMemory(clock: () => _now);
    syncer = ScheduleSyncer(
      api: PlayheadApi(baseUrl: 'http://backend.test', deviceToken: 'tok', client: backend.client),
      cache: cache,
      interval: const Duration(minutes: 15),
    );
  });
  tearDown(() {
    syncer.stop();
    cache.close();
  });

  List<http.Request> epgRequests() => backend.requests.where((r) => r.url.path == '/epg').toList();
  List<String> ids(String channel) =>
      cache.entries(channel, _now, _now.add(const Duration(hours: 6))).map((e) => e.id).toList();

  test('the first refresh brings the whole window in one request', () async {
    expect(await syncer.syncNow(), SyncOutcome.updated);
    expect(cache.channels().map((c) => c.id), ['c1', 'c2']);
    expect(ids('c1'), ['a', 'b']);
    expect(cache.revision, 1);
    expect(cache.backendWindow, const Duration(hours: 48));
    expect(cache.lastSyncAt, _now);
    expect(epgRequests(), hasLength(1), reason: 'nothing to compare against: no head request on a cold start');
    expect(epgRequests().single.url.queryParameters['start'], '${ScheduleSyncer.downloadStart(_now).millisecondsSinceEpoch}');
    // Every request carries the device token.
    expect(backend.requests.every((r) => r.headers['Authorization'] == 'Bearer tok'), isTrue);
  });

  test('a second refresh with nothing changed downloads no guide at all', () async {
    await syncer.syncNow();
    expect(await syncer.syncNow(), SyncOutcome.unchanged);
    expect(epgRequests(), hasLength(1), reason: 'the tokens matched and the tail was empty: no body was needed');
  });

  test('an edit inside the mutable window refetches that channel only', () async {
    await syncer.syncNow();
    backend.revision = 2;
    backend.schedule = [
      _json('c1', 'a', _now.subtract(const Duration(minutes: 10)), const Duration(hours: 1)),
      _json('c1', 'n', _now.add(const Duration(minutes: 50)), const Duration(hours: 1), title: 'New'),
      _json('c2', 'x', _now, const Duration(hours: 2)),
    ];
    expect(await syncer.syncNow(), SyncOutcome.updated);
    final request = epgRequests().last;
    expect(request.url.queryParameters['channels'], 'c1', reason: 'c2 did not move, so its body is not asked for');
    expect(ids('c1'), ['a', 'n']);
    expect(ids('c2'), ['x'], reason: 'the channel that did not move is left exactly as it was');
    expect(cache.revision, 2);
  });

  test('new programming past the tail is appended, never replacing what is held', () async {
    await syncer.syncNow();
    final before = ids('c1');
    backend.schedule = [
      ...backend.schedule,
      _json('c1', 'later', _now.add(const Duration(hours: 20)), const Duration(hours: 1)),
    ];
    expect(await syncer.syncNow(), SyncOutcome.updated);
    final request = epgRequests().last;
    expect(
      int.parse(request.url.queryParameters['start']!),
      greaterThanOrEqualTo(ScheduleSyncer.downloadStart(_now).millisecondsSinceEpoch),
      reason: 'the tail starts where the stored guide ends, not at the top of the window',
    );
    expect(int.parse(request.url.queryParameters['start']!),
        greaterThanOrEqualTo(_now.add(const Duration(hours: 2)).millisecondsSinceEpoch),
        reason: 'the request starts after the last entry this client already had');
    for (final id in before) {
      expect(ids('c1'), contains(id), reason: 'an appended tail must not drop what was stored');
    }
    expect(
      cache.allEntries('c1').map((e) => e.id),
      contains('later'),
      reason: 'the new entry arrives from the tail request',
    );
  });

  test('the tail stops at the client window, so the copy keeps rolling forward', () async {
    // The backend materialises a little past the window the client keeps: its
    // horizon is the last materialised end, now + window + the frozen head it
    // keeps on top. Recording that as the client's own end put the frontier past
    // the cap, where the apply drops every row: the guide then ended where the
    // first download ended and never rolled forward (every channel blank past
    // that hour, on a box two days old).
    var clock = _now;
    final small = SqliteScheduleCache.inMemory(clock: () => clock, clientLimit: const Duration(hours: 2));
    final smallSyncer = ScheduleSyncer(
      api: PlayheadApi(baseUrl: 'http://backend.test', deviceToken: 'tok', client: backend.client),
      cache: small,
      interval: const Duration(minutes: 15),
    );
    addTearDown(() {
      smallSyncer.stop();
      small.close();
    });
    backend.schedule = [
      for (var i = -1; i <= 8; i++)
        _json('c1', 'r$i', _now.add(Duration(minutes: 30 * i)), const Duration(minutes: 30)),
    ];

    expect(await smallSyncer.syncNow(), SyncOutcome.updated);
    expect(
      small.allEntries('c1').map((e) => e.id),
      isNot(contains('r4')),
      reason: 'a row starting at the cap is outside the window the cache keeps',
    );
    expect(
      small.channelSync()['c1']!.endAt,
      isNot(greaterThan(small.horizonEnd)),
      reason: 'the frontier must never be recorded past the window the cache holds',
    );

    // Half an hour later the window has moved: the row that was at the cap is
    // inside it now and has to arrive from the tail.
    clock = _now.add(const Duration(minutes: 30));
    await smallSyncer.syncNow();
    expect(
      small.allEntries('c1').map((e) => e.id),
      contains('r4'),
      reason: 'the window rolled forward: the tail brings the row that was past it',
    );
  });

  test('a copy whose frontier was recorded past the window recovers the rows it lost', () async {
    // The state a box that ran the broken build carries: the rows past the
    // window were dropped at apply, while the recorded end sits past it. The
    // first refresh after the fix has to lower that end to the last row the
    // channel really holds and ask for the band again; otherwise the guide
    // stays blank from that hour on forever.
    var clock = _now;
    final small = SqliteScheduleCache.inMemory(clock: () => clock, clientLimit: const Duration(hours: 2));
    final smallSyncer = ScheduleSyncer(
      api: PlayheadApi(baseUrl: 'http://backend.test', deviceToken: 'tok', client: backend.client),
      cache: small,
      interval: const Duration(minutes: 15),
    );
    addTearDown(() {
      smallSyncer.stop();
      small.close();
    });
    backend.schedule = [
      for (var i = -1; i <= 8; i++)
        _json('c1', 'r$i', _now.add(Duration(minutes: 30 * i)), const Duration(minutes: 30)),
    ];
    fakeChannels(small);
    small.applySnapshot({
      'c1': [
        EpgEntry.fromJson(_json('c1', 'r-1', _now.subtract(const Duration(minutes: 30)), const Duration(minutes: 30))),
        EpgEntry.fromJson(_json('c1', 'r0', _now, const Duration(minutes: 30))),
        EpgEntry.fromJson(_json('c1', 'r1', _now.add(const Duration(minutes: 30)), const Duration(minutes: 30))),
      ],
      'c2': const [],
    }, from: ScheduleSyncer.downloadStart(_now));
    final headStart = ScheduleSyncer.downloadStart(_now).millisecondsSinceEpoch;
    final tokens = backend._changes({
      'start': '$headStart',
      'end': '${headStart + const Duration(hours: 3).inMilliseconds}',
    })['channels'] as Map<String, dynamic>;
    final far = _now.add(const Duration(hours: 4, minutes: 30));
    small.saveChannelSync({
      'c1': ChannelSyncState(endAt: far, token: tokens['c1'] as String),
      'c2': ChannelSyncState(endAt: far, token: tokens['c2'] as String? ?? ''),
    });
    backend.requests.clear();

    await smallSyncer.syncNow();

    expect(epgRequests().where((r) => r.url.queryParameters['channels'] != null), isEmpty,
        reason: 'the tokens matched: nothing here is a head refresh');
    expect(
      small.allEntries('c1').map((e) => e.id),
      containsAll(['r2', 'r3']),
      reason: 'the rows the broken build dropped come back from the tail',
    );
  });

  test('a client that upgrades keeps its guide: the first refresh asks for the head only', () async {
    // What an upgrade from a client without the channel_sync table looks like:
    // every row is already stored, no token is. The guide must not be downloaded
    // again just because the bookkeeping arrived later than the rows.
    cache.replaceChannels([
      PlayheadChannel.fromJson(const {'id': 'c1', 'number': 1, 'name': 'One'}),
      PlayheadChannel.fromJson(const {'id': 'c2', 'number': 2, 'name': 'Two'}),
    ]);
    cache.applySnapshot({
      'c1': [
        EpgEntry.fromJson(_json('c1', 'a', _now.subtract(const Duration(minutes: 10)), const Duration(hours: 1))),
        EpgEntry.fromJson(_json('c1', 'b', _now.add(const Duration(minutes: 50)), const Duration(hours: 1))),
      ],
      'c2': [EpgEntry.fromJson(_json('c2', 'x', _now, const Duration(hours: 2)))],
    }, from: ScheduleSyncer.downloadStart(_now));
    final windowEnd =
        ScheduleSyncer.downloadStart(_now).add(const Duration(hours: 48)).millisecondsSinceEpoch;
    expect(cache.channelSync(), isEmpty, reason: 'the state an upgrade leaves behind');
    backend.requests.clear();

    await syncer.syncNow();

    final bodies = epgRequests();
    expect(bodies, isNotEmpty);
    expect(bodies.first.url.queryParameters['channels'], isNotNull,
        reason: 'without a token every channel\'s head is an open question');
    expect(int.parse(bodies.first.url.queryParameters['end']!), lessThan(windowEnd),
        reason: 'the first body stops at the mutable head, not at the horizon');
    for (final request in bodies) {
      final from = int.parse(request.url.queryParameters['start']!);
      final to = int.parse(request.url.queryParameters['end']!);
      expect(to - from, lessThan(const Duration(hours: 6).inMilliseconds),
          reason: 'no request covers the window that is already stored: ${request.url}');
    }
    expect(ids('c1'), ['a', 'b'], reason: 'the stored guide survives the refresh');
  });

  test('after an apply the poster prefetch reads the rows that arrived, not the whole guide', () async {
    // The apply empties the cache's decode, so asking it for every channel's
    // entries rebuilds the whole guide on this isolate: on a box that froze the
    // picture for six seconds every sync, to build URLs for the handful of rows
    // that actually arrived. The rows are in hand here — they must be used.
    final dir = await Directory.systemTemp.createTemp('ptv-art');
    addTearDown(() => dir.delete(recursive: true));
    final art = FileArtCache(dir: dir, client: MockClient((_) async => http.Response('no', 404)), clock: () => _now);
    final asked = <String>[];
    final withArt = ScheduleSyncer(
      api: PlayheadApi(baseUrl: 'http://backend.test', deviceToken: 'tok', client: backend.client),
      cache: cache,
      interval: const Duration(minutes: 15),
      art: art,
      artUrlOf: (itemId, tag) {
        asked.add(itemId);
        return 'http://art.test/\$itemId';
      },
    );
    addTearDown(withArt.stop);
    await withArt.syncNow();
    await withArt.artIdle;
    asked.clear();

    backend.schedule = [
      ...backend.schedule,
      _json('c1', 'later', _now.add(const Duration(hours: 20)), const Duration(hours: 1)),
    ];
    await withArt.syncNow();
    await withArt.artIdle;

    expect(asked, contains('jf-later'), reason: 'the row the tail brought needs a poster');
    expect(asked, isNot(contains('jf-a')),
        reason: 'a row stored since the first sync is not asked for again: its URL is already cached');
    expect(asked.length, lessThanOrEqualTo(2),
        reason: 'the rows that arrived, not the guide: ${asked.length} of the stored entries were read');
  });

  test('the mutable window is pinned to the hour, so two refreshes ask the same range', () async {
    await syncer.syncNow();
    await syncer.syncNow();
    final ranges = [
      for (final r in backend.requests.where((r) => r.url.path == '/epg/changes'))
        '${r.url.queryParameters['start']}-${r.url.queryParameters['end']}',
    ];
    expect(ranges, hasLength(2));
    expect(ranges.first, ranges.last, reason: 'a range anchored to "now" would slide and never match');
  });

  test('a backend that is down leaves the cache untouched and reports offline', () async {
    await syncer.syncNow();
    final before = ids('c1');
    final syncedAt = cache.lastSyncAt;

    backend.down = true;
    expect(await syncer.syncNow(), SyncOutcome.offline);
    expect(syncer.status.value.lastOutcome, SyncOutcome.offline);
    expect(syncer.status.value.lastSucceeded, isFalse);
    expect(ids('c1'), before);
    expect(cache.channels(), hasLength(2));
    expect(cache.lastSyncAt, syncedAt, reason: 'a failed refresh is not a refresh');

    // It comes back: the next refresh succeeds with nothing to download.
    backend.down = false;
    expect(await syncer.syncNow(), SyncOutcome.unchanged);
  });

  test('a rejected token keeps the cache, is reported as such and recovers on the next refresh', () async {
    await syncer.syncNow();
    final before = cache.allEntries('c1').map((e) => e.id).toList();

    backend.failWith = 401;
    expect(await syncer.syncNow(), SyncOutcome.authRejected);
    backend.failWith = 403;
    expect(await syncer.syncNow(), SyncOutcome.authRejected);
    expect(cache.allEntries('c1').map((e) => e.id), before, reason: 'never discarded on an auth error');
    expect(cache.channels(), hasLength(2));

    backend.failWith = null; // the backend accepts the credentials again
    backend.revision = 5;
    backend.schedule = [_json('c1', 'z', _now, const Duration(hours: 1)), _json('c2', 'x', _now, const Duration(hours: 2))];
    expect(await syncer.syncNow(), SyncOutcome.updated);
    expect(cache.entries('c1', _now, _now.add(const Duration(hours: 1))).map((e) => e.id), ['z']);
  });

  test('an unexpected status is a failure that keeps the cache', () async {
    await syncer.syncNow();
    backend.failWith = 500;
    expect(await syncer.syncNow(), SyncOutcome.failed);
    expect(cache.allEntries('c1'), isNotEmpty);
  });

  test('the client limit caps what is stored even when the backend sends more', () async {
    backend.window = const Duration(hours: 72);
    backend.schedule = [for (var h = 0; h < 60; h++) _json('c1', 'p$h', _now.add(Duration(hours: h)), const Duration(hours: 1))];
    cache.clientLimit = const Duration(hours: 24);
    await syncer.syncNow();
    expect(cache.window, const Duration(hours: 24));
    expect(cache.allEntries('c1').length, 24);
  });

  test('the window starts at the top of the previous hour so the range holds for the whole hour', () {
    expect(ScheduleSyncer.downloadStart(DateTime.utc(2026, 10, 3, 12, 20)), DateTime.utc(2026, 10, 3, 11));
    expect(ScheduleSyncer.downloadStart(DateTime.utc(2026, 10, 3, 12, 59, 59)), DateTime.utc(2026, 10, 3, 11));
    expect(ScheduleSyncer.downloadStart(DateTime.utc(2026, 10, 3, 13)), DateTime.utc(2026, 10, 3, 12));
  });

  test('an entry a backend left unresolved is completed once, before it is stored', () async {
    backend.schedule = [
      {
        'id': 'e1',
        'channel_id': 'c1',
        'kind': 'program',
        'catalog_item_id': 'ci-9',
        'start_at': _now.millisecondsSinceEpoch,
        'end_at': _now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      },
    ];
    final lookups = <String>[];
    final client = MockClient((request) async {
      if (request.url.path.startsWith('/catalog-items/')) {
        lookups.add(request.url.path);
        return http.Response(jsonEncode({'id': 'ci-9', 'external_id': 'jf-9', 'title': 'Legacy nine', 'duration_ms': 3600000}), 200);
      }
      return backend.client.get(request.url, headers: request.headers);
    });
    final legacy = ScheduleSyncer(
      api: PlayheadApi(baseUrl: 'http://backend.test', client: client),
      cache: cache,
      interval: const Duration(minutes: 15),
    );
    await legacy.syncNow();
    final stored = cache.entries('c1', _now, _now.add(const Duration(hours: 1))).single;
    expect(stored.externalId, 'jf-9');
    expect(stored.title, 'Legacy nine');
    expect(lookups, hasLength(1));
    legacy.stop();
  });
}
