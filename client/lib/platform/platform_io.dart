// The native platform composition: the `dart:io` implementation of every port
// in `ports.dart`. This file and the `platform/io/` files are the only ones in
// the client allowed to import `dart:io`, `package:sqlite3`, `package:fvp`,
// `package:video_player`, `package:path_provider` or `package:dbus` (the
// boundary test enforces it).
import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../cache/art_store.dart';
import '../cache/schedule_cache.dart';
import '../log/diag.dart';
import '../log/log.dart';
import '../log/log_location.dart';
import '../log/log_setup.dart' as setup;
import '../log/session_marker.dart';
import '../services/app_exit.dart';
import '../services/app_window.dart';
import '../services/screen_awake.dart';
import '../update/app_update.dart' as app_update;
import '../update/update_notices.dart';
import 'io/config_file_io.dart';
import 'io/file_art_cache.dart';
import 'io/file_session_marker.dart';
import 'io/io_services.dart';
import 'io/isolate_runner.dart';
import 'io/perf_io.dart';
import 'ports.dart';
import 'io/sqlite_schedule_cache.dart';
import 'io/update_io.dart';

class IoPlatform implements Platform {
  const IoPlatform();

  static final FilePerfTraceSink _perfTraceSink = FilePerfTraceSink();
  static const MethodChannel _deviceChannel = MethodChannel('playheadtv/device');

  @override
  String get operatingSystem => io.Platform.operatingSystem;

  @override
  Map<String, String> get environment => io.Platform.environment;

  @override
  String get hostname {
    try {
      return io.Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  @override
  bool get isAndroid => io.Platform.isAndroid;

  @override
  bool get isIOS => io.Platform.isIOS;

  @override
  bool get isLinux => io.Platform.isLinux;

  @override
  bool get isWindows => io.Platform.isWindows;

  @override
  bool get isWeb => false;

  @override
  BackgroundRunner get background => const IsolateRunner();

  @override
  Future<ScheduleCache> openScheduleStore({
    required String key,
    required Duration clientLimit,
    String? dirOverride,
  }) async {
    final io.Directory dataDir;
    if (dirOverride != null) {
      dataDir = io.Directory('$dirOverride/data');
    } else {
      dataDir = io.Directory('${(await getApplicationSupportDirectory()).path}/schedule_cache');
    }
    return Diag.track(
      'cache.open',
      () => SqliteScheduleCache.open('${dataDir.path}/schedule_$key.db', clientLimit: clientLimit, background: background),
    );
  }

  @override
  Future<ArtStore> openArtStore({String? dirOverride}) async {
    final io.Directory artDir;
    if (dirOverride != null) {
      artDir = io.Directory('$dirOverride/art');
    } else {
      artDir = io.Directory('${(await getApplicationCacheDirectory()).path}/art');
    }
    return FileArtCache(dir: artDir, background: background);
  }

  @override
  Map<String, Object?> readConfig([Map<String, String>? env]) =>
      readConfigFile(configFileLocation(env ?? io.Platform.environment));

  @override
  Future<void> initLogging({
    required Map<String, Object?> file,
    required String appVersion,
    Iterable<String?> secrets = const [],
  }) async {
    final mobileDir = await _mobileLogDirectory();
    setup.initLogging(
      env: io.Platform.environment,
      file: file,
      appVersion: appVersion,
      secrets: secrets,
      directory: mobileDir,
    );
    _configureConsoleMirror(mobileDir ?? logDirectory(io.Platform.environment));
  }

  /// Where the log file lives on a platform with no state directory of its own.
  /// Android and iOS have no `PLAYHEADTV_ROOT` and no XDG state dir, so the log
  /// stayed in memory and died with the process — the one moment it is wanted.
  /// The app's support directory is `files/`, which `adb shell run-as` can read
  /// while the app is still running, and which survives its death on disk.
  Future<io.Directory?> _mobileLogDirectory() async {
    if (!io.Platform.isAndroid && !io.Platform.isIOS) return null;
    // On Android the support directory is private and `run-as` needs a
    // debuggable build, so a shipped app's log could never leave the device —
    // which is why a freeze on the box left nothing behind. The app's external
    // files directory needs no permission, survives a restart and the adb shell
    // can read it:
    //   adb pull /sdcard/Android/data/<package>/files/logs
    // Its owner is the app, so nothing else on the device writes there.
    if (io.Platform.isAndroid) {
      try {
        final external = await getExternalStorageDirectory();
        if (external != null) {
          final dir = io.Directory('${external.path}/logs');
          dir.createSync(recursive: true);
          return dir;
        }
      } catch (e) {
        Log.warn('app', 'no external log directory: $e');
      }
    }
    try {
      return await getApplicationSupportDirectory();
    } catch (e) {
      Log.warn('app', 'no log directory on this device: $e');
      return null;
    }
  }

  /// Turns the `adb logcat` mirror on when the build asks for it or when the
  /// log directory carries a `console-on` file. Off is the normal state:
  /// mirroring is real I/O on the writer's thread, and a session that nobody
  /// watches pays for nothing. Warnings, errors and the ten-second heartbeat
  /// are what a live stream carries — the full detail stays in the file.
  void _configureConsoleMirror(io.Directory? dir) {
    var onFile = false;
    if (dir != null) {
      try {
        onFile = io.File('${dir.path}/console-on').existsSync();
      } catch (_) {}
    }
    if (!logPeekEnabled && !onFile) return;
    Log.setConsoleMirror(
      true,
      sink: debugPrint,
      minLevel: logPeekEnabled ? LogLevel.debug : LogLevel.warn,
    );
    Log.info(
      'app',
      'console mirror on (${logPeekEnabled ? 'peek build' : 'console-on file'})',
    );
  }

  @override
  SessionMarker? createSessionMarker(String? logDirectoryPath) =>
      logDirectoryPath == null ? null : FileSessionMarker(io.Directory(logDirectoryPath));

  @override
  ScreenAwake? get screenAwake => const WakelockPlusScreenAwake();

  @override
  AppWindow? get appWindow => const NativeAppWindow();

  @override
  AppExit? get appExit => const ProcessAppExit();

  @override
  Future<({bool isTv, String? model})> detectDeviceIdentity() async {
    if (!io.Platform.isAndroid) return (isTv: false, model: null);
    try {
      final info = await _deviceChannel.invokeMapMethod<String, Object?>('info');
      final model = info?['model'];
      final isTv = info?['tv'] == true;
      return (
        isTv: isTv,
        model: model is String && model.isNotEmpty ? model : null,
      );
    } catch (_) {
      return (isTv: false, model: null);
    }
  }

  @override
  Future<ProcessSample?> sampleProcess() => readProcessSample();

  @override
  int? currentRssBytes() => io.ProcessInfo.currentRss;

  @override
  String createTempDir(String prefix) => io.Directory.systemTemp.createTempSync(prefix).path;

  @override
  PerfTraceSink? get perfTraceSink => _perfTraceSink;

  @override
  Timer? scheduleHealthConfirmation() => app_update.scheduleHealthConfirmation(env: io.Platform.environment);

  @override
  UpdateNoticeEnvironment updateNoticeEnvironment() => buildUpdateNoticeEnvironment();
}

Platform createPlatform() => const IoPlatform();
