// The log level a process starts with, from the build and the config file.
// Pure Dart (no dart:io): the native setup and the web platform both use it.
import 'log_level.dart';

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
