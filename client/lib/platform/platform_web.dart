// The web platform composition: the capabilities a browser has today.
//
// Phase 1 of the web roadmap (#188) only proves the domain compiles and the
// composition is selectable without a native package: a browser has no
// schedule store yet (IndexedDB is #190) and no web video engine is wired
// here yet (#192), so asking for those throws. Everything that is legitimately
// absent is reported as absent (no session marker, no wake lock, no window to
// resize, no updater), never as an empty implementation of a port that does
// not exist on this platform.
import 'dart:async';

import '../cache/art_store.dart';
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
  }) =>
      throw UnsupportedError('the web schedule store is not implemented yet (#190)');

  @override
  Future<ArtStore> openArtStore({String? dirOverride}) =>
      throw UnsupportedError('the web art store is not implemented yet (#190)');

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

Platform createPlatform() => const WebPlatform();
