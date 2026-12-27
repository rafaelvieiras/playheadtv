// Settings -> System: window behavior, the runtime log level and Diagnostics.
// The rows keep the keys the old flat Settings screen used.
import 'dart:async';

import 'package:flutter/material.dart';

import '../log/log.dart';
import '../main.dart' show AppConfig;
import '../platform/platform.dart';
import '../services/app_window.dart';
import '../widgets/app_icons.dart';
import 'diagnostics_page.dart';
import 'settings_common.dart';

class SystemSettingsPage extends StatefulWidget {
  const SystemSettingsPage({super.key});

  @override
  State<SystemSettingsPage> createState() => _SystemSettingsPageState();
}

class _SystemSettingsPageState extends State<SystemSettingsPage>
    with SettingsPageState {
  // Saves the choice and applies it to the window right away.
  void _toggleFullScreen() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.startFullScreen(AppConfig.startFullScreenDefault);
    unawaited(
      settings.setStartFullScreen(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
    unawaited(FullScreenController.shared.apply(next));
  }

  // Select steps through the log levels. Applies at once and only until the app
  // restarts (never saved): a forgotten verbose client must not keep logging.
  void _cycleLogLevel() {
    Log.setRuntimeLevel(nextLogLevelChoice(Log.level));
    setState(() {});
  }

  void _openDiagnostics() {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const DiagnosticsPage()));
  }

  @override
  Widget build(BuildContext context) {
    final settings = this.settings;
    final rows = <Widget>[];
    if (settings == null) {
      rows.add(
        const SizedBox(
          height: 240,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    } else {
      final canFullScreen = FullScreenController.shared.supported;
      rows.addAll([
        // The window is not the app's to resize on Android (always full
        // screen) and a browser tab has no window for the app to resize.
        if (canFullScreen)
          ListTile(
            key: const Key('settings-fullscreen-tile'),
            autofocus: true,
            leading: const Icon(AppIcons.fullScreen),
            title: const Text('Start in full screen'),
            subtitle: Text(
              settings.startFullScreen(AppConfig.startFullScreenDefault)
                  ? 'On'
                  : 'Off',
              key: const Key('settings-fullscreen-value'),
            ),
            onTap: _toggleFullScreen,
          ),
        ListTile(
          key: const Key('settings-log-level-tile'),
          autofocus: !canFullScreen,
          leading: const Icon(AppIcons.logLevel),
          title: const Text('Log level'),
          subtitle: Text(
            logLevelLabel(Log.level, Log.configuredLevel),
            key: const Key('settings-log-level-value'),
          ),
          onTap: _cycleLogLevel,
        ),
        ListTile(
          key: const Key('settings-diagnostics-tile'),
          leading: const Icon(AppIcons.diagnostics),
          title: const Text('Diagnostics'),
          subtitle: Text(
            Platforms.current.isWeb ||
                    (Log.ring != null && Log.filePath == null)
                ? 'Recent log in memory and log level'
                : 'Log file location and a shareable log bundle',
          ),
          onTap: _openDiagnostics,
        ),
      ]);
    }
    return SettingsScaffold(
      pageKey: 'settings-system-page',
      title: 'System',
      keyBindings: keyBindings,
      children: rows,
    );
  }
}
