// The platform ports tested against a fake platform and an in-memory store:
// this file imports no `dart:io`, no SQLite and no FFI, so it fails to compile
// if the domain starts depending on one of them again.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:client/cache/art_store.dart';
import 'package:client/cache/schedule_cache.dart';
import 'package:client/cache/schedule_sync.dart';
import 'package:client/log/diag.dart';
import 'package:client/log/log.dart';
import 'package:client/log/log_sink.dart';
import 'package:client/log/session_marker.dart';
import 'package:client/platform/platform.dart';
import 'package:client/playhead_api.dart';
import 'package:client/services/app_exit.dart';
import 'package:client/services/app_window.dart';
import 'package:client/services/screen_awake.dart';
import 'package:client/update/install_kind.dart';
import 'package:client/update/update_notices.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/memory_schedule_store.dart';

class _MemoryLogSink implements LogSink {
  final lines = <String>[];

  @override
  void add(String line) => lines.add(line);

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}

  @override
  Future<String?> writeBundle({String header = ''}) async => null;

  @override
  String? get directoryPath => null;

  @override
  String? get filePath => null;
}

class _MemoryMarker implements SessionMarker {
  String? contents;
  String? previous;
  int writes = 0;
  int removed = 0;

  @override
  String? takePrevious() {
    final p = previous;
    previous = null;
    return p;
  }

  @override
  void writeNow(String contents) {
    this.contents = contents;
    writes++;
  }

  @override
  Future<void> write(String contents, {required bool Function() current}) async {
    if (!current()) return;
    this.contents = contents;
    writes++;
  }

  @override
  void remove() {
    contents = null;
    removed++;
  }
}

class _MemoryArtStore implements ArtStore {
  final fetched = <String>[];
  final _cached = <String, Uint8List>{};

  @override
  ImageProvider? cachedImage(String url) => _cached.containsKey(url) ? MemoryImage(_cached[url]!) : null;

  @override
  bool isCached(String url) => _cached.containsKey(url);

  @override
  Future<bool> fetch(String url, {Map<String, String> headers = const {}}) async {
    fetched.add(url);
    _cached[url] = Uint8List.fromList([1, 2, 3]);
    return true;
  }

  @override
  Future<int> evict() async => 0;

  @override
  Future<void> clear() async => _cached.clear();

  @override
  void close() {}
}

class _CountingRunner implements BackgroundRunner {
  int calls = 0;

  @override
  Future<T> run<T>(FutureOr<T> Function() action) async {
    calls++;
    return await action();
  }
}

class _FakePlatform implements Platform {
  final runner = _CountingRunner();
  final logSink = _MemoryLogSink();
  final marker = _MemoryMarker();
  ScheduleCache? store;
  ArtStore? art;

  @override
  String get operatingSystem => 'test';

  @override
  Map<String, String> get environment => const {};

  @override
  String get hostname => 'test-host';

  @override
  bool get isAndroid => false;

  @override
  bool get isIOS => false;

  @override
  bool get isLinux => false;

  @override
  bool get isWindows => false;

  @override
  bool get isWeb => false;

  @override
  BackgroundRunner get background => runner;

  @override
  Future<ScheduleCache> openScheduleStore({
    required String key,
    required Duration clientLimit,
    String? dirOverride,
  }) async =>
      store!;

  @override
  Future<ArtStore> openArtStore({String? dirOverride}) async => art!;

  @override
  Map<String, Object?> readConfig([Map<String, String>? env]) => const {};

  @override
  Future<void> initLogging({
    required Map<String, Object?> file,
    required String appVersion,
    Iterable<String?> secrets = const [],
  }) async {
    Log.configure(level: LogLevel.debug, sink: logSink, operatingSystem: operatingSystem);
  }

  @override
  SessionMarker? createSessionMarker(String? logDirectoryPath) => marker;

  @override
  ScreenAwake? get screenAwake => null;

  @override
  AppWindow? get appWindow => null;

  @override
  AppExit? get appExit => null;

  @override
  Future<({bool isTv, String? model})> detectDeviceIdentity() async => (isTv: false, model: null);

  @override
  Future<ProcessSample?> sampleProcess() async => null;

  @override
  int? currentRssBytes() => null;

  @override
  String createTempDir(String prefix) => throw UnsupportedError('a test must not touch the disk');

  @override
  PerfTraceSink? get perfTraceSink => null;

  @override
  Timer? scheduleHealthConfirmation() => null;

  @override
  UpdateNoticeEnvironment updateNoticeEnvironment() => const UpdateNoticeEnvironment(
        runningVersion: '0.0.0-dev',
        kind: InstallKind.unknown,
        readState: null,
        releaseSource: null,
        autoUpdate: _neverAutoUpdate,
      );
}

bool _neverAutoUpdate() => false;

final _now = DateTime.utc(2026, 10, 3, 12, 20);

Map<String, dynamic> _row(String channel, String id, DateTime start, Duration length) => {
      'id': id,
      'channel_id': channel,
      'kind': 'program',
      'catalog_item_id': 'ci-$id',
      'start_at': start.millisecondsSinceEpoch,
      'end_at': start.add(length).millisecondsSinceEpoch,
      'external_id': 'ext-$id',
      'title': 'Title $id',
      'image_primary_tag': 'tag-$id',
    };

/// A backend serving the four shapes the syncer uses.
http.Client _backendClient(List<Map<String, dynamic>> schedule, {required List<String> requests}) => MockClient((request) async {
      requests.add(request.url.path);
      final query = request.url.queryParameters;
      List<Map<String, dynamic>> overlapping() {
        final start = int.tryParse(query['start'] ?? '') ?? 0;
        final end = int.tryParse(query['end'] ?? '') ?? (1 << 62);
        final ids = (query['channels'] ?? '').split(',').where((s) => s.isNotEmpty).toSet();
        return [
          for (final e in schedule)
            if ((e['end_at'] as int) >= start && (e['start_at'] as int) <= end && (ids.isEmpty || ids.contains(e['channel_id']))) e,
        ];
      }

      switch (request.url.path) {
        case '/channels':
          return http.Response(
            jsonEncode([
              {'id': 'c1', 'number': 1, 'name': 'One'},
            ]),
            200,
          );
        case '/epg/meta':
          return http.Response(
            jsonEncode({'revision': 1, 'valid_until': 0, 'freeze_margin_ms': const Duration(hours: 3).inMilliseconds, 'window_ms': const Duration(hours: 48).inMilliseconds}),
            200,
          );
        case '/epg/changes':
          final rows = overlapping();
          final hash = <String, int>{};
          for (final r in rows) {
            final id = r['channel_id'] as String;
            hash[id] = (hash[id] ?? 0) + 1;
          }
          final horizon = rows.fold<int>(0, (a, r) => (r['end_at'] as int) > a ? r['end_at'] as int : a);
          return http.Response(
            jsonEncode({
              'revision': 1,
              'horizon_ms': horizon,
              'channels': {for (final e in hash.entries) e.key: '${e.value}:'},
            }),
            200,
          );
        case '/epg':
          return http.Response(
            jsonEncode(overlapping()),
            200,
            headers: {'etag': 'e1', 'x-epg-revision': '1'},
          );
      }
      return http.Response('not found', 404);
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakePlatform fake;

  setUp(() {
    fake = _FakePlatform();
    Platforms.install(fake);
  });

  tearDown(() {
    Platforms.install(null);
    Diag.stop();
  });

  test('the fakes route logging, the session marker and the background run', () async {
    await Platforms.current.initLogging(file: const {}, appVersion: '1.2.3', secrets: const ['secret']);
    Log.info('t', 'token=secret');
    await Log.flush();
    expect(fake.logSink.lines, hasLength(1));
    expect(fake.logSink.lines.single, isNot(contains('secret')));

    fake.marker.previous = jsonEncode({
      'version': '1.2.2',
      'renewed_at': '2026-10-03T12:00:00Z',
      'uptime_ms': 10,
      'freezes': 0,
      'state': 'background',
      'context': const <String, Object?>{},
    });
    await Diag.start(version: '1.2.3', marker: Platforms.current.createSessionMarker('/logs'));
    expect(fake.marker.writes, 1, reason: 'the run marker is written at start');
    expect(fake.marker.takePrevious(), isNull, reason: 'the previous marker was consumed');
    Diag.stop();
    expect(fake.marker.removed, greaterThanOrEqualTo(1));

    final api = PlayheadApi(
      baseUrl: 'http://backend.test',
      client: MockClient((request) async => http.Response(
            jsonEncode([_row('c1', 'r1', _now, const Duration(hours: 1))]),
            200,
            headers: {'etag': 'v1'},
          )),
    );
    final snapshot = await api.getEpgSnapshot(start: _now, end: _now.add(const Duration(hours: 2)));
    expect(snapshot!.byChannel['c1']!.single.id, 'r1');
    expect(fake.runner.calls, 1, reason: 'the response is parsed through the BackgroundRunner port');
  });

  test('a full sync runs against the in-memory store with no SQLite, disk or FFI', () async {
    final requests = <String>[];
    final store = MemoryScheduleStore(clock: () => _now);
    final art = _MemoryArtStore();
    fake
      ..store = store
      ..art = art;
    final schedule = [
      _row('c1', 'a', _now.subtract(const Duration(minutes: 10)), const Duration(hours: 1)),
      _row('c1', 'b', _now.add(const Duration(minutes: 50)), const Duration(hours: 1)),
    ];
    final syncer = ScheduleSyncer(
      api: PlayheadApi(baseUrl: 'http://backend.test', deviceToken: 'tok', client: _backendClient(schedule, requests: requests)),
      cache: store,
      interval: const Duration(minutes: 15),
      art: art,
      artUrlOf: (id, tag) => 'http://media.test/$id/$tag',
    );
    addTearDown(syncer.stop);

    expect(await syncer.syncNow(), SyncOutcome.updated);
    expect(store.channels().map((c) => c.id), ['c1']);
    expect(store.entries('c1', _now, _now.add(const Duration(hours: 6))).map((e) => e.id), ['a', 'b']);
    expect(store.revision, 1);
    expect(store.lastSyncAt, _now);
    expect(store.channelSync().keys, ['c1']);
    expect(store.storedEnds()['c1'], DateTime.fromMillisecondsSinceEpoch(schedule[1]['end_at'] as int, isUtc: true));
    await syncer.artIdle;
    expect(art.fetched, contains('http://media.test/ext-a/tag-a'));
    expect(store.replaceChannels(store.channels()), isFalse, reason: 'the same list does not emit a change');

    final epgBefore = requests.where((p) => p == '/epg').length;
    expect(await syncer.syncNow(), SyncOutcome.unchanged);
    expect(requests.where((p) => p == '/epg').length, epgBefore, reason: 'an unchanged guide is not downloaded again');
  });
}
