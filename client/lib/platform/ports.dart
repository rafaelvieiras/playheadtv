// The ports between the client's domain code and the platform edges.
//
// The domain (schedule sync, EPG, channel switch, pool/crossfade, playout
// state) is plain Dart. Everything that needs the operating system — files,
// SQLite, isolates, method channels, processes, the clock of a package
// installer — sits behind the members of [Platform]; `platform_io.dart`
// implements them for the native clients, `platform_web.dart` for a browser.
import 'dart:async';

import '../cache/art_store.dart';
import '../cache/schedule_cache.dart';
import '../log/session_marker.dart';
import '../services/app_exit.dart';
import '../services/app_window.dart';
import '../services/screen_awake.dart';
import '../update/update_notices.dart';

/// Runs work off the calling thread when the platform can (an isolate on the
/// VM, a worker or a plain async hop where there are none).
abstract class BackgroundRunner {
  Future<T> run<T>(FutureOr<T> Function() action);
}

/// One sample of the process CPU/RSS counters (/proc on Linux; none elsewhere).
class ProcessSample {
  final int? utime;
  final int? stime;
  final int? rssKb;
  final DateTime at;

  const ProcessSample({this.utime, this.stime, this.rssKb, required this.at});
}

/// Appends a performance-trace line, where the platform keeps a trace file.
abstract class PerfTraceSink {
  Future<void> append(String line);
}

/// Everything the native domain needs from the outside world.
abstract class Platform {
  /// The running operating system, as `dart:io`'s `Platform.operatingSystem`
  /// names it (`linux`, `android`, ...). `web` on a browser.
  String get operatingSystem;

  /// The process environment (`Platform.environment`); empty on the web, where
  /// there is none (build defines cover the same settings).
  Map<String, String> get environment;

  /// The host name, used only as the default pairing label; empty when the
  /// platform does not expose it.
  String get hostname;

  bool get isAndroid;
  bool get isIOS;
  bool get isLinux;
  bool get isWindows;
  bool get isWeb;

  BackgroundRunner get background;

  /// Opens (creating it if needed) the schedule store for one backend [key],
  /// under [dirOverride] when a test or the launcher pins a directory.
  Future<ScheduleCache> openScheduleStore({
    required String key,
    required Duration clientLimit,
    String? dirOverride,
  });

  /// Opens the artwork cache (survives a backend outage, may be reclaimed by
  /// the OS).
  Future<ArtStore> openArtStore({String? dirOverride});

  /// Reads the installation's config file; an absent or unreadable file is an
  /// empty config. [env] overrides the process environment (tests).
  Map<String, Object?> readConfig([Map<String, String>? env]);

  /// Configures [Log] for a real run: level, file sink where the platform has
  /// one, the console mirror, the platform name in the bundle header.
  Future<void> initLogging({
    required Map<String, Object?> file,
    required String appVersion,
    Iterable<String?> secrets,
  });

  /// The session marker in the log directory, or null when there is nowhere to
  /// write one (or the platform has no file system).
  SessionMarker? createSessionMarker(String? logDirectoryPath);

  /// The display wake lock, or null where the platform has none to hold.
  ScreenAwake? get screenAwake;

  /// The application window, or null where there is no resizable window.
  AppWindow? get appWindow;

  /// Terminating the app from inside, or null where the platform owns that.
  AppExit? get appExit;

  /// The device identity: an Android TV flag and model name, nothing elsewhere.
  Future<({bool isTv, String? model})> detectDeviceIdentity();

  /// A process CPU/RSS sample, or null where the platform does not expose one.
  Future<ProcessSample?> sampleProcess();

  /// The process's resident memory in bytes, or null where the platform does
  /// not expose it.
  int? currentRssBytes();

  /// Creates a fresh temporary directory and returns its path (test helpers).
  String createTempDir(String prefix);

  /// The performance-trace file, or null where none is kept.
  PerfTraceSink? get perfTraceSink;

  /// Confirms a pending update once the app has stayed up for the healthy
  /// window; null when this process was not started by a launcher/AppImage.
  Timer? scheduleHealthConfirmation();

  /// The environment the update notices read. Platforms without an updater
  /// return an environment with no state file and no release source.
  UpdateNoticeEnvironment updateNoticeEnvironment();
}
