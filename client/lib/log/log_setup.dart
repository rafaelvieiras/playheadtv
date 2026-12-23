// Turns the environment, the build and the config file into a configured Log.
// Pure Dart: the app's main() and the updater CLI both call it.
import 'dart:io';

import 'log.dart';
import 'log_file.dart';
import 'log_location.dart';

/// The build's `--dart-define=PLAYHEADTV_LOG_LEVEL=`; empty when not set. A
/// local build can set it (for example from a developer's own build script) to
/// log at a high level without editing any file.
const logLevelDefine = String.fromEnvironment('PLAYHEADTV_LOG_LEVEL');

/// True when the build baked the device's pairing token: that is a build made
/// for a device its owner has in hand, and it records everything by default
/// instead of only the warnings. Only whether the define exists is read here,
/// never its value.
const ownDeviceBuild = bool.hasEnvironment('PLAYHEADTV_DEVICE_TOKEN');

/// The level this process starts at; see [resolveLogLevel] for the precedence.
LogLevel startupLogLevel({
  required Map<String, String> env,
  required Map<String, Object?> file,
  required String appVersion,
  String define = logLevelDefine,
  bool ownDevice = ownDeviceBuild,
}) =>
    resolveLogLevel(
      env: env['PLAYHEADTV_LOG_LEVEL'],
      define: define,
      file: file,
      // A device whose build carries its pairing token is the owner's, and the
      // owner wants the whole picture: every sample, every request, the trail.
      fallback: ownDevice ? LogLevel.debug : defaultLogLevelFor(appVersion),
    );

/// How much history the app keeps on disk: six files of twenty megabytes, so a
/// freeze that happened days ago is still readable when the report arrives. The
/// updater CLI keeps its own, much smaller, budget.
const appLogMaxBytes = 20 * 1024 * 1024;
const appLogRotatedFiles = 6;

/// Configures [Log] for a real run: level from [startupLogLevel], file in the
/// install's state directory ([logDirectory]). Never throws.
void initLogging({
  required Map<String, String> env,
  required Map<String, Object?> file,
  required String appVersion,
  Iterable<String?> secrets = const [],
  Directory? directory,
  int maxBytes = appLogMaxBytes,
  int rotatedFiles = appLogRotatedFiles,
}) {
  try {
    final level = startupLogLevel(env: env, file: file, appVersion: appVersion);
    final dir = directory ?? logDirectory(env);
    Log.configure(
      level: level,
      sink: dir == null ? null : LogFile(dir, maxBytes: maxBytes, rotated: rotatedFiles),
      secrets: secrets,
      operatingSystem: Platform.operatingSystem,
    );
    Log.info('app', 'log started: version=$appVersion level=${level.label} os=${Platform.operatingSystem}');
  } catch (_) {}
}
