// The web platform composition: the capabilities a browser has today.
//
// The schedule store is the IndexedDB implementation (#190); everything that
// is legitimately absent in a browser is reported as absent (no session
// marker, no wake lock, no window to resize, no updater), never as an empty
// implementation of a port that does not exist on this platform. The art store
// and the web video engine are not wired yet (#191, #192), so asking for them
// throws.
import 'dart:async';
import 'dart:js_interop';

import 'package:idb_shim/idb_browser.dart' show idbFactoryNative;
import 'package:web/web.dart' as web;

import '../cache/art_store.dart';
import '../cache/memory_schedule_store.dart';
import '../cache/schedule_cache.dart';
import '../log/log.dart';
import '../log/session_marker.dart';
import '../services/app_exit.dart';
import '../services/app_window.dart';
import '../services/screen_awake.dart';
import '../update/install_kind.dart';
import '../update/update_notices.dart';
import '../version.dart';
import 'ports.dart';
import 'web/indexeddb_schedule_cache.dart';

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
  String get hostname => '';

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
  Future<ArtStore> openArtStore({String? dirOverride}) =>
      throw UnsupportedError('the web art store is not implemented yet (web roadmap #188)');

  @override
  Map<String, Object?> readConfig([Map<String, String>? env]) => const {};

  @override
  Future<void> initLogging({
    required Map<String, Object?> file,
    required String appVersion,
    Iterable<String?> secrets = const [],
  }) async {
    Log.configure(level: LogLevel.debug, secrets: secrets, operatingSystem: operatingSystem);
  }

  @override
  SessionMarker? createSessionMarker(String? logDirectoryPath) => null;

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
  String createTempDir(String prefix) => throw UnsupportedError('no temporary directories in a browser');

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
