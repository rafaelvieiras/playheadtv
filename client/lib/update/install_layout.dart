// The on-disk layout of an installed client and its update state. Everything
// lives under ONE user-writable root directory, so nothing needs privileges:
//
//   <root>/playheadtv            launcher script (never swapped by an update)
//   <root>/config.json           settings (backend URL, device token, ...)
//   <root>/state.json            update state (pending marker, failed versions)
//   <root>/current  -> versions/<ver>    the version the launcher starts
//   <root>/previous -> versions/<ver>    the version before the last update
//   <root>/versions/<ver>/       one extracted release package
//   <root>/staging/              download and extraction scratch space
//
// `current` is a symlink and is replaced with rename(2), which is atomic: at
// every instant it names a complete version.
import 'dart:io';

export 'update_state.dart';

import 'semver.dart';

class InstallLayout {
  final Directory root;
  const InstallLayout(this.root);

  String get _p => root.path;

  Link get currentLink => Link('$_p/current');
  Link get previousLink => Link('$_p/previous');
  Directory get versionsDir => Directory('$_p/versions');
  Directory get stagingDir => Directory('$_p/staging');
  File get stateFile => File('$_p/state.json');
  File get configFile => File('$_p/config.json');

  Directory versionDir(SemVer v) => Directory('$_p/versions/$v');

  /// The executable of version [v]: the Flutter bundle's binary.
  File executableOf(SemVer v) => File('$_p/versions/$v/bundle/client');

  /// The version `current` points at, or null when there is no (valid) link.
  SemVer? get installedVersion => _linkedVersion(currentLink);

  /// The version `previous` points at, or null.
  SemVer? get previousVersion => _linkedVersion(previousLink);

  SemVer? _linkedVersion(Link link) {
    try {
      final target = link.targetSync();
      return SemVer.tryParse(target.split('/').where((s) => s.isNotEmpty).last);
    } on FileSystemException {
      return null;
    }
  }

  /// Atomically points [link] at the version directory of [v] (a relative
  /// target, so the whole root can be moved): a temporary link is created and
  /// renamed over [link].
  void pointAt(Link link, SemVer v) {
    final tmp = Link('${link.path}.tmp');
    if (tmp.existsSync()) tmp.deleteSync();
    tmp.createSync('versions/$v');
    tmp.renameSync(link.path);
  }

  /// Removes every version directory except [keep] (current and previous).
  void prune(Set<String> keep) {
    if (!versionsDir.existsSync()) return;
    for (final entity in versionsDir.listSync(followLinks: false)) {
      final name = entity.path.split('/').last;
      if (keep.contains(name)) continue;
      try {
        entity.deleteSync(recursive: true);
      } on FileSystemException {
        // Best effort: a leftover directory is harmless and retried next time.
      }
    }
  }
}
