// Exercises the real browser platform services in Chrome: config from the URL
// query and localStorage, the in-memory log ring, the browser identity kept in
// localStorage, capability flags, and the IndexedDB art store with real bytes.
//
//   flutter test --platform chrome test/web_platform_chrome_test.dart
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:idb_shim/idb_browser.dart' show idbFactoryNative;

import 'package:client/cache/art_store.dart';
import 'package:client/config/web_config.dart';
import 'package:client/log/log.dart';
import 'package:client/log/memory_log_sink.dart';
import 'package:client/platform/platform.dart';
import 'package:client/platform/web/indexeddb_art_store.dart';
import 'package:client/update/install_kind.dart';

import 'support/web_test_dom_stub.dart'
    if (dart.library.js_interop) 'support/web_test_dom_web.dart' as dom;

const _deviceKey = 'playheadtv_device_id';
// A tiny valid 1x1 transparent PNG.
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');

void main() {
  if (!kIsWeb) {
    test('web platform tests need Chrome', () {}, skip: 'run with: flutter test --platform chrome test/web_platform_chrome_test.dart');
    return;
  }

  tearDown(() {
    try {
      dom.removeLocalStorage(webConfigStorageKey);
      dom.removeLocalStorage(_deviceKey);
      dom.setQuery('');
    } catch (_) {}
    Log.setConsoleMirror(false);
    Log.configure(level: LogLevel.error);
  });

  test('config comes from localStorage plus the URL query, and the query wins', () {
    final platform = createPlatform();
    expect(platform.isWeb, isTrue);
    dom.setLocalStorage(
      webConfigStorageKey,
      jsonEncode({'playhead_base_url': 'http://stored:9394', 'working_set_size': 3, 'auto_update': false}),
    );
    dom.setQuery('working_set_size=9&start_fullscreen=0&utm_source=x');
    final config = platform.readConfig();
    expect(config['playhead_base_url'], 'http://stored:9394');
    expect(config['working_set_size'], 9);
    expect(config['auto_update'], isFalse);
    expect(config['start_fullscreen'], isFalse);
    expect(config.containsKey('utm_source'), isFalse);
  });

  test('a browser identity is generated once and kept in localStorage', () {
    final platform = createPlatform();
    dom.removeLocalStorage(_deviceKey);
    final first = platform.hostname;
    expect(first, matches(RegExp(r'^browser-[0-9a-f]{8}$')));
    expect(platform.hostname, first);
    expect(dom.getLocalStorage(_deviceKey), first);

    dom.setLocalStorage(_deviceKey, 'browser-fixed123');
    expect(platform.hostname, 'browser-fixed123');
  });

  test('logging goes to an in-memory ring and the console mirror, never a file', () async {
    final platform = createPlatform();
    await platform.initLogging(
      file: const {'log_level': 'info'},
      appVersion: '1.2.3',
      secrets: const ['super-secret-token'],
    );
    final ring = Log.ring;
    expect(ring, isA<MemoryLogSink>());
    expect(Log.filePath, isNull);
    expect(Log.directoryPath, isNull);
    expect(Log.consoleMirrorOn, isTrue);
    expect(Log.level, LogLevel.info);
    Log.info('test', 'a line with super-secret-token in it');
    expect(ring!.lines.any((l) => l.contains('a line with')), isTrue);
    expect(ring.lines.any((l) => l.contains('super-secret-token')), isFalse);
    expect(ring.bundleText(header: '# bundle'), contains('# bundle'));
    expect(await Log.exportBundle(), isNull);
  });

  test('capability flags on the browser platform', () async {
    final platform = createPlatform();
    expect(platform.appWindow, isNull);
    expect(platform.appExit, isNull);
    expect(platform.createSessionMarker('/tmp/logs'), isNull);
    expect(await platform.sampleProcess(), isNull);
    expect(platform.currentRssBytes(), isNull);
    expect(platform.perfTraceSink, isNull);
    expect(platform.scheduleHealthConfirmation(), isNull);
    expect(await platform.detectDeviceIdentity(), (isTv: false, model: null));
    expect(platform.createTempDir('prefix_'), startsWith('web-tmp/prefix_'));
    final notices = platform.updateNoticeEnvironment();
    expect(notices.kind, InstallKind.unknown);
    expect(notices.readState, isNull);
    expect(notices.releaseSource, isNull);
    expect(notices.autoUpdate(), isFalse);
    final screen = platform.screenAwake;
    if (screen != null) {
      await screen.enable();
      await screen.disable();
    }
  });

  test('IndexedDB art store keeps real bytes in the browser database', () async {
    final factory = idbFactoryNative;
    final dbName = 'ptv_art_chrome_${DateTime.now().microsecondsSinceEpoch}';
    final store = await IndexedDbArtStore.open(
      factory: factory,
      dbName: dbName,
      client: MockClient((_) async => http.Response.bytes(_png, 200)),
    );
    const url = 'http://media.example/Items/1/Images/Primary?tag=t&ApiKey=secret';
    expect(await store.fetch(url, headers: {'X-Token': 'tok'}), isTrue);
    expect(store.isCached(url), isTrue);
    expect(store.cachedImage(url), isNotNull);
    final bytes = await store.readBytes(artKeyFor(url));
    expect(bytes, isNotNull);
    expect(bytes!.sublist(0, 8), _png.sublist(0, 8));
    expect(_looksLikePng(bytes), isTrue);

    store.close();
    final opened = await IndexedDbArtStore.open(
      factory: factory,
      dbName: dbName,
      client: MockClient((_) async => http.Response('', 500)),
    );
    expect(opened.isCached(url), isTrue, reason: 'metadata is loaded on open');
    expect(await opened.readBytes(artKeyFor(url)), isNotNull);
    await opened.clear();
    expect(opened.isCached(url), isFalse);
    opened.close();
    await factory.deleteDatabase(dbName);
  });

  test('WebPlatform.openArtStore opens a real IndexedDB cache', () async {
    final platform = createPlatform();
    final store = await platform.openArtStore();
    expect(store, isA<IndexedDbArtStore>());
    await store.clear();
    store.close();
  });
}

bool _looksLikePng(Uint8List bytes) =>
    bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47;
