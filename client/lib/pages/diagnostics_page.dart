// Settings -> "Diagnostics": where the log file is, the log level in force, and
// an action that gathers the rotated logs into one `.txt` to attach to a bug
// report. Operable with the six baseline buttons: Up/Down move the focus,
// Select runs the action, Back leaves (see docs/ARCHITECTURE.md "Client
// logging").
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../input/input_action.dart';
import '../log/log.dart';
import '../platform/platform.dart';
import '../services/settings_service.dart';
import '../ui/ui_scale.dart';
import '../widgets/focus_reveal.dart';
import '../version.dart';
import '../video/playback_capability.dart';
import '../video/video_engine.dart';
import '../widgets/app_icons.dart';

/// One line for the engine's capabilities: what the player can do on this
/// device, read from the same seams the player reads (not a browser check).
String engineCapabilitiesLabel({
  required int maxConcurrentDecoders,
  required bool supportsPairedAudio,
  required bool opensAtPosition,
}) =>
    'players at once: $maxConcurrentDecoders · '
    'paired audio: ${supportsPairedAudio ? 'yes' : 'no'} · '
    'opens at position: ${opensAtPosition ? 'yes' : 'no'}';

class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  KeyBindingsService? _keyBindings;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(SettingsService.create().then((settings) {
      if (mounted) setState(() => _keyBindings = KeyBindingsService(settings));
    }));
  }

  Future<void> _createBundle() async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final bundle = await Log.exportBundle(appVersion: appVersion);
    if (!mounted) return;
    setState(() => _busy = false);
    final message = bundle == null
        ? 'No log file to bundle: logging to a file is not available here'
        : 'Log bundle saved: $bundle';
    messenger?.showSnackBar(
      SnackBar(key: const Key('diagnostics-toast'), content: Text(message), duration: const Duration(seconds: 6)),
    );
  }

  // Select steps through the log levels, exactly like Settings -> Log level:
  // applied at once, until the app restarts, never saved.
  void _cycleLogLevel() {
    Log.setRuntimeLevel(nextLogLevelChoice(Log.level));
    setState(() {});
  }

  Future<void> _showRecentLog() async {
    final ring = Log.ring;
    if (ring == null) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('diagnostics-ring-dialog'),
        title: const Text('Recent log'),
        content: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.6),
          child: SingleChildScrollView(
            child: SelectableText(
              ring.bundleText(
                header: '# Playhead TV log ring. Secrets are redacted; review it before sharing.\n'
                    '# version: $appVersion, level: ${Log.level.label}, os: ${Platforms.current.operatingSystem}',
              ),
              key: const Key('diagnostics-ring-text'),
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const Key('diagnostics-ring-close'),
            autofocus: true,
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => UiScaled(child: _buildPage(context));

  Widget _buildPage(BuildContext context) {
    final file = Log.filePath;
    final ring = Log.ring;
    final pathLabel = ring != null
        ? 'Kept in memory (browser console; no log file here)'
        : (file ?? 'Not written to a file in this setup');
    return Focus(
      // Only catches Back bubbling up from a row: it must never be a traversal
      // target itself (it would take focus past the last row).
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent && _keyBindings?.resolve(event.logicalKey) == InputAction.back) {
          Navigator.of(context).maybePop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        key: const Key('diagnostics-page'),
        appBar: AppBar(title: const Text('Diagnostics'), toolbarHeight: context.ui(kToolbarHeight)),
        body: FocusReveal(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  key: const Key('diagnostics-path-tile'),
                  leading: const Icon(AppIcons.diagnostics),
                  title: const Text('Log file'),
                  subtitle: Text(pathLabel, key: const Key('diagnostics-path-value')),
                ),
                ListTile(
                  key: const Key('diagnostics-engine-tile'),
                  leading: const Icon(AppIcons.videoEngine),
                  title: const Text('Video engine'),
                  subtitle: Text(
                    '${videoEngine.name} · ${videoEngine.decoderSummary}',
                    key: const Key('diagnostics-engine-value'),
                  ),
                ),
                ListTile(
                  key: const Key('diagnostics-capabilities-tile'),
                  leading: const Icon(AppIcons.videoEngine),
                  title: const Text('Player capabilities'),
                  subtitle: Text(
                    engineCapabilitiesLabel(
                      maxConcurrentDecoders: playbackCapability.maxConcurrentDecoders,
                      supportsPairedAudio: videoEngine.supportsPairedAudio,
                      opensAtPosition: videoEngine.opensAtPosition,
                    ),
                    key: const Key('diagnostics-capabilities-value'),
                  ),
                ),
                ListTile(
                  key: const Key('diagnostics-level-tile'),
                  autofocus: true,
                  onTap: _cycleLogLevel,
                  leading: const Icon(AppIcons.logLevel),
                  title: const Text('Log level'),
                  subtitle: Text(logLevelLabel(Log.level, Log.configuredLevel), key: const Key('diagnostics-level-value')),
                ),
                if (ring != null)
                  ListTile(
                    key: const Key('diagnostics-ring-tile'),
                    leading: const Icon(AppIcons.diagnostics),
                    title: const Text('Recent log'),
                    subtitle: const Text('Shows the lines kept in memory (secrets are redacted)'),
                    onTap: () => unawaited(_showRecentLog()),
                  )
                else
                  ListTile(
                    key: const Key('diagnostics-bundle-tile'),
                    leading: const Icon(AppIcons.diagnostics),
                    title: const Text('Create log bundle'),
                    subtitle: const Text(
                      'Gathers the log files into one .txt next to the log. Secrets are redacted; '
                      'review it before sharing it with a bug report.',
                    ),
                    onTap: () => unawaited(_createBundle()),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
