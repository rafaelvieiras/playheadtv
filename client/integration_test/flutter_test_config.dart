// Refuses to run a suite that would reset the client installed on this machine.
//
// `shared_preferences` cannot be mocked under `integration_test -d linux`: every
// suite here talks to the real plugin, and most start with `prefs.clear()` because
// a cold boot must look like a cold boot. The plugin writes to the app's support
// directory, which is the same `shared_preferences.json` the installed client
// reads — so a single suite run on the desktop resets the machine's own server
// address, device token, Jellyfin key, scale and fullscreen. That happened on
// 2026-11-25, and again on 2026-12-07 when a suite ran while a release was being
// cut.
//
// Copying the file aside and putting it back from inside the process does not
// work: the app keeps its own in-memory map and writes again after this hook
// returns (tried — the file came back wiped). The store has to be somewhere else
// for the whole run, and that is `tool/e2e_desktop.sh`, which exports
// `XDG_DATA_HOME`/`XDG_CONFIG_HOME`/`XDG_CACHE_HOME` into a temp directory and sets
// `PLAYHEADTV_E2E_SANDBOX`. This hook is the tripwire for the run that skips it.
import 'dart:async';
import 'dart:io';

/// Where `path_provider` puts the app's support directory on Linux, which is where
/// `shared_preferences` keeps its file. Keep in step with `APPLICATION_ID` in
/// `linux/CMakeLists.txt`.
File _store() {
  final env = Platform.environment;
  final data = env['XDG_DATA_HOME'] ?? '${env['HOME']}/.local/share';
  return File('$data/io.github.rafaelvieiras.playheadtv.client/shared_preferences.json');
}

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final store = _store();
  final sandboxed = Platform.environment['PLAYHEADTV_E2E_SANDBOX'] != null;
  if (!sandboxed && store.existsSync()) {
    throw StateError(
      'This suite would reset the settings of the client installed on this '
      'machine: ${store.path} is the real store and the suite clears it.\n'
      'Run it through tool/e2e_desktop.sh, which keeps the store in a temp home:\n'
      '  tool/e2e_desktop.sh integration_test/<suite>.dart\n'
      'Set PLAYHEADTV_E2E_SANDBOX=1 to override when losing those settings is '
      'what you want.',
    );
  }
  await testMain();
}
