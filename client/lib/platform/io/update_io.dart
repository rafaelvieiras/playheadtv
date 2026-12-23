// The native environment the update notices read: how this copy of the client
// was installed, the updater's state file, the release listing and the
// `auto_update` setting from the config file.
import 'dart:io';

import '../../update/app_update.dart' show appVersion, updateStateFile;
import '../../update/install_kind.dart';
import '../../update/release_source.dart';
import '../../update/update_notices.dart';
import '../../update/updater.dart' show UpdateSettings;
import 'config_file_io.dart';
import 'update_state_io.dart';

/// [detectInstallKind] for the running process. The install root is resolved
/// through symlinks first, because the running binary's path already is.
InstallKind detectInstallKindHere() {
  final env = Map<String, String>.from(Platform.environment);
  final root = env['PLAYHEADTV_ROOT'];
  if (root != null && root.isNotEmpty) {
    try {
      env['PLAYHEADTV_ROOT'] = Directory(root).resolveSymbolicLinksSync();
    } on FileSystemException {
      // Keep the path as given.
    }
  }
  return detectInstallKind(env: env, executablePath: Platform.resolvedExecutable);
}

/// The real environment of this process for the update notices.
UpdateNoticeEnvironment buildUpdateNoticeEnvironment() {
  final env = Platform.environment;
  final config = readConfigFile(configFileLocation(env));
  final repo = env['PLAYHEADTV_UPDATE_REPO'] ??
      (config['update_repo'] is String ? config['update_repo'] as String : defaultUpdateRepo);
  final stateFile = updateStateFile(env);
  return UpdateNoticeEnvironment(
    runningVersion: appVersion,
    kind: detectInstallKindHere(),
    readState: stateFile == null ? null : () => readUpdateState(stateFile),
    releaseSource: GithubReleaseSource(repo),
    // Re-read each time: the config file may be edited while the app runs.
    autoUpdate: () => UpdateSettings.fromConfig(readConfigFile(configFileLocation(env)), env: env).autoUpdate,
  );
}
