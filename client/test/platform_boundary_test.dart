// The platform boundary: the domain is plain Dart, so nothing outside the
// platform implementation files may import a native package. Without this
// guard a `dart:io` or `sqlite3` import creeps back into a widget or the sync
// and the domain stops being runnable on a browser (roadmap #188, phase #189).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The native implementation files. Everything else under `lib/` is domain
/// and must stay portable (pure Dart plus Flutter, `http`,
/// `shared_preferences`, `crypto`).
const platformImplementationFiles = <String>{
  // Composition root and the native implementations of the ports.
  'lib/platform/platform_io.dart',
  'lib/platform/platform_web.dart',
  'lib/platform/web/indexeddb_art_store.dart',
  'lib/platform/web/indexeddb_schedule_cache.dart',
  'lib/platform/web/media_capability_probe.dart',
  'lib/platform/web/webcodecs_probe.dart',
  'lib/platform/web/web_services.dart',
  'lib/platform/web/web_credentials_form.dart',
  'lib/platform/web/watch_link_launcher_web.dart',
  'lib/platform/io/config_file_io.dart',
  'lib/platform/io/file_art_cache.dart',
  'lib/platform/io/file_session_marker.dart',
  'lib/platform/io/io_services.dart',
  'lib/platform/io/isolate_runner.dart',
  'lib/platform/io/perf_io.dart',
  'lib/platform/io/sqlite_schedule_cache.dart',
  'lib/platform/io/sqlite_snapshot_apply.dart',
  'lib/platform/io/update_io.dart',
  'lib/platform/io/update_state_io.dart',
  // Log files and the install directory they live in.
  'lib/log/log_file.dart',
  'lib/log/log_location.dart',
  'lib/log/log_setup.dart',
  // Update machinery (the headless updater and the state file on disk).
  'lib/update/app_update.dart',
  'lib/update/download_io.dart',
  'lib/update/install_layout.dart',
  'lib/update/install_target.dart',
  'lib/update/updater.dart',
  // Native video engine implementations behind VideoEngine.
  'lib/video/controller_playback.dart',
  'lib/video/exo_video_engine.dart',
  'lib/video/fvp_video_engine.dart',
  'lib/video/mdk_playback.dart',
  'lib/video/web_playback.dart',
  'lib/video/client_capabilities_io.dart',
  'lib/video/web_ffmpeg_transcoder.dart',
};

/// Imports of native packages or of the native platform implementation.
final _platformImport = RegExp(
  r'''^\s*(?:import|export)\s+['"](dart:(?:io|ffi|isolate|js_interop|ui_web)|package:(?:sqlite3|fvp|video_player|video_player_platform_interface|path_provider|dbus|idb_shim|web)(?:/[^'"]*)?)['"]''',
  multiLine: true,
);

/// Imports that reach around the ports into a concrete platform implementation.
final _nativeImplImport = RegExp(
  r'''^\s*(?:import|export)\s+['"]([^'"]*(?:platform_io\.dart|platform/io/[^'"]*))['"]''',
  multiLine: true,
);

/// Files allowed to name a native implementation when selecting the platform:
/// the conditional import in the composition root resolves to the web one on
/// the web, so it never pulls `dart:io` into that build.
const platformSelectorFiles = <String>{'lib/platform/platform.dart'};

/// The offenders among [sources] (path -> contents): files that import a
/// platform package or a native implementation without being allowed to.
List<String> platformBoundaryOffenders(
  Map<String, String> sources, {
  required Set<String> allowed,
}) {
  final offenders = <String>[];
  for (final entry in sources.entries) {
    if (allowed.contains(entry.key)) continue;
    if (_platformImport.hasMatch(entry.value)) {
      offenders.add('${entry.key}: imports a platform package');
      continue;
    }
    if (platformSelectorFiles.contains(entry.key)) continue;
    final impl = _nativeImplImport.firstMatch(entry.value);
    if (impl != null) {
      offenders.add(
        '${entry.key}: imports the native implementation ${impl.group(1)}',
      );
    }
  }
  offenders.sort();
  return offenders;
}

Map<String, String> _libSources() => {
  for (final file in Directory(
    'lib',
  ).listSync(recursive: true).whereType<File>())
    if (file.path.endsWith('.dart')) file.path: file.readAsStringSync(),
};

void main() {
  test('only the platform implementation files import native packages', () {
    final sources = _libSources();
    final offenders = platformBoundaryOffenders(
      sources,
      allowed: platformImplementationFiles,
    );
    expect(
      offenders,
      isEmpty,
      reason: 'go through lib/platform/ports.dart instead',
    );
    // The allowlist must not rot: every entry exists and every file that does
    // import a platform package is on it.
    final actual = {
      for (final e in sources.entries)
        if (_platformImport.hasMatch(e.value)) e.key,
    };
    expect(
      platformImplementationFiles,
      equals(actual),
      reason: 'update platformImplementationFiles in this test when a platform file moves',
    );
  });

  test('the boundary scanner catches a deliberate violation', () {
    const allowed = {'lib/platform/platform_io.dart'};
    final badImports = <String>[
      "import 'dart:io';",
      'import "dart:ffi";',
      "import 'dart:isolate';",
      "import 'dart:js_interop';",
      "import 'dart:ui_web';",
      "export 'dart:io' show File;",
      for (final pkg in [
        'sqlite3/sqlite3.dart',
        'fvp/fvp.dart',
        'video_player/video_player.dart',
        'path_provider/path_provider.dart',
        'dbus/dbus.dart',
        'idb_shim/idb.dart',
        'web/web.dart',
      ])
        "import 'package:$pkg';",
    ];
    for (final bad in badImports) {
      final offenders = platformBoundaryOffenders({
        'lib/cache/schedule_cache.dart': bad,
      }, allowed: allowed);
      expect(offenders, isNotEmpty, reason: bad);
    }
    expect(
      platformBoundaryOffenders({
        'lib/main.dart': "import '../platform/io/sqlite_schedule_cache.dart';",
      }, allowed: allowed),
      isNotEmpty,
    );
    // Comments and the allowed file are not violations.
    expect(
      platformBoundaryOffenders({
        'lib/main.dart':
            "// import 'dart:io';\nimport '../cache/schedule_cache.dart';",
        'lib/platform/platform_io.dart': "import 'dart:io';",
      }, allowed: allowed),
      isEmpty,
    );
  });
}
