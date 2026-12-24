// The web platform composition: the capabilities a browser has today.
//
// The schedule store and art cache are the IndexedDB implementations; the log
// is a console mirror plus an in-memory ring shown by Diagnostics; config comes
// from localStorage and the URL query; identity is a browser id kept in
// localStorage. Everything that is legitimately absent in a browser is reported
// as absent (no session marker, no resizable window, no in-app exit, no
// updater, no process sample), never as an empty implementation of a port that
// does not exist on this platform. Playback is the browser video engine
// (`lib/video/engines_web.dart`, #192), composed through the conditional import
// in `video_engine.dart`; the capability probe lives in `media_capability_probe.dart`.
import 'dart:async';
import 'dart:js_interop';
import 'dart:math';

import 'package:idb_shim/idb_browser.dart' show idbFactoryNative;
import 'package:web/web.dart' as web;

import '../cache/art_store.dart';
import '../cache/memory_art_store.dart';
import '../cache/memory_schedule_store.dart';
import '../cache/schedule_cache.dart';
import '../config/web_config.dart';
import '../log/log.dart';
import '../log/memory_log_sink.dart';
import '../log/session_marker.dart';
import '../log/startup_level.dart';
import '../services/app_exit.dart';
import '../services/app_window.dart';
import '../services/screen_awake.dart';
import '../update/install_kind.dart';
import '../update/update_notices.dart';
import '../version.dart';
import 'ports.dart';
import 'web/indexeddb_art_store.dart';
import 'web/indexeddb_schedule_cache.dart';
import 'web/web_services.dart';

const _deviceIdStorageKey = 'playheadtv_device_id';
final WebScreenAwake _webScreenAwake = WebScreenAwake();

String? _readLocal(String key) {
  try {
    return web.window.localStorage.getItem(key);
  } catch (_) {
    // localStorage can be blocked (privacy mode, sandboxed iframe): the caller
    // falls back to non-persistent values.
    return null;
  }
}

void _writeLocal(String key, String value) {
  try {
    web.window.localStorage.setItem(key, value);
  } catch (_) {}
}

/// The browser's pairing display name: a random id kept in localStorage, so
/// the approval page shows the same device across reloads and the client does
/// not rely on a hostname a browser cannot expose.
String _browserDeviceName() {
  final stored = _readLocal(_deviceIdStorageKey)?.trim();
  if (stored != null && stored.isNotEmpty && stored.length <= 64) return stored;
  final random = Random.secure();
  final hex = List<String>.generate(8, (_) => random.nextInt(16).toRadixString(16)).join();
  final name = 'browser-$hex';
  _writeLocal(_deviceIdStorageKey, name);
  return name;
}

class _InlineRunner implements BackgroundRunner {
  const _InlineRunner();

  @override
  Future<T> run<T>(FutureOr<T> Function() action) async => await action();
}

class WebPlatform implements Platform {
  const WebPlatform();

  @override
  String get operatingSystem => 'web';

  @override
  Map<String, String> get environment => const {};

  @override
  String get hostname => _browserDeviceName();

  @override
  bool get isAndroid => false;

  @override
  bool get isIOS => false;

  @override
  bool get isLinux => false;

  @override
  bool get isWindows => false;

  @override
  bool get isWeb => true;

  @override
  BackgroundRunner get background => const _InlineRunner();

  @override
  Future<ScheduleCache> openScheduleStore({
    required String key,
    required Duration clientLimit,
    String? dirOverride,
  }) async {
    unawaited(_requestPersistentStorage());
    try {
      return await IndexedDbScheduleCache.open(
        factory: idbFactoryNative,
        dbName: 'playheadtv_schedule_$key',
        clientLimit: clientLimit,
      );
    } catch (e) {
      // No IndexedDB (private mode, a browser that refuses it, a broken
      // database): the client still works while the backend is reachable.
      Log.warn('cache', 'IndexedDB unavailable, keeping the schedule in memory', error: e);
      return MemoryScheduleStore(clientLimit: clientLimit);
    }
  }

  @override
  Future<ArtStore> openArtStore({String? dirOverride}) async {
    try {
      return await IndexedDbArtStore.open(factory: idbFactoryNative);
    } catch (e) {
      // The poster cache is reclaimable by the browser anyway: keep it in
      // memory for this session instead of failing the offline runtime.
      Log.warn('cache', 'IndexedDB art store unavailable, keeping art in memory', error: e);
      return MemoryArtStore();
    }
  }

  @override
  Map<String, Object?> readConfig([Map<String, String>? env]) {
    String query;
    String? stored;
    try {
      query = web.window.location.search;
    } catch (_) {
      query = '';
    }
    stored = _readLocal(webConfigStorageKey);
    return parseWebConfig(query: query, storedJson: stored);
  }

  @override
  Future<void> initLogging({
    required Map<String, Object?> file,
    required String appVersion,
    Iterable<String?> secrets = const [],
  }) async {
    final level = startupLogLevel(env: const {}, file: file, appVersion: appVersion);
    Log.configure(
      level: level,
      sink: MemoryLogSink(),
      secrets: secrets,
      operatingSystem: operatingSystem,
    );
    // A browser has no log file: the console is the live view and the sink's
    // ring is what the diagnostics page shows. Every level the app records is
    // mirrored so the console is not quieter than the ring.
    // ignore: avoid_print
    Log.setConsoleMirror(true, sink: (String line) => print(line), minLevel: LogLevel.trace);
    Log.info('app', 'log started: version=$appVersion level=${level.label} os=$operatingSystem (in-memory ring, browser console)');
  }

  @override
  SessionMarker? createSessionMarker(String? logDirectoryPath) => null;

  @override
  ScreenAwake? get screenAwake => webWakeLockAvailable ? _webScreenAwake : null;

  /// A browser tab has no window for the app to resize: the Settings row is
  /// hidden and the startup full-screen request is a no-op.
  @override
  AppWindow? get appWindow => null;

  /// A page cannot close its own tab (except one it opened); exit is not an
  /// action this platform owns. The exit flow hides it.
  @override
  AppExit? get appExit => null;

  @override
  Future<({bool isTv, String? model})> detectDeviceIdentity() async => (isTv: false, model: null);

  /// No /proc in a browser: CPU/RSS are absent capabilities (the debug overlay
  /// shows what the frame timings and high-resolution clock give it).
  @override
  Future<ProcessSample?> sampleProcess() async => null;

  @override
  int? currentRssBytes() => null;

  static int _tempCounter = 0;

  /// A browser has no filesystem to hand out; `AppConfig` test overrides ask
  /// for a cache directory anyway, so return a token that the web stores ignore.
  @override
  String createTempDir(String prefix) => 'web-tmp/$prefix${_tempCounter++}';

  /// There is no performance-trace file to append to; frame timing summaries
  /// still reach the console when a measurement build asks for them.
  @override
  PerfTraceSink? get perfTraceSink => null;

  @override
  Timer? scheduleHealthConfirmation() => null;

  @override
  UpdateNoticeEnvironment updateNoticeEnvironment() => const UpdateNoticeEnvironment(
        runningVersion: appVersion,
        kind: InstallKind.unknown,
        readState: null,
        releaseSource: null,
        autoUpdate: _noAutoUpdate,
      );
}

bool _noAutoUpdate() => false;

bool _persistenceRequested = false;

/// Asks the browser to keep the site's storage (the schedule store) rather
/// than evict it under pressure. Best effort: a denied request is logged and
/// changes nothing — the store still works, it may just be evicted later.
Future<void> _requestPersistentStorage() async {
  if (_persistenceRequested) return;
  _persistenceRequested = true;
  try {
    final storage = web.window.navigator.storage;
    if ((await storage.persisted().toDart).toDart) return;
    final granted = (await storage.persist().toDart).toDart;
    if (granted) {
      Log.info('cache', 'persistent browser storage granted');
    } else {
      Log.info('cache', 'persistent browser storage not granted; the browser may evict the guide');
    }
  } catch (e) {
    Log.debug('cache', 'persistent storage request unavailable', error: e);
  }
}

Platform createPlatform() => const WebPlatform();
