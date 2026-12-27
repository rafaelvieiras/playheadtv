// Settings -> Sound: channel loudness leveling and the two numbers it is made
// of. The leveling pre-amp is the only gain above unity the app has, so it is
// the knob that answers "everything is too quiet"; the target is what the
// channels are brought to.
import 'dart:async';

import 'package:flutter/material.dart';

import '../main.dart' show AppConfig;
import '../services/audio_preamp.dart';
import '../services/loudness_service.dart';
import '../widgets/app_icons.dart';
import 'settings_common.dart';

class SoundSettingsPage extends StatefulWidget {
  const SoundSettingsPage({super.key});

  @override
  State<SoundSettingsPage> createState() => _SoundSettingsPageState();
}

class _SoundSettingsPageState extends State<SoundSettingsPage>
    with SettingsPageState {
  void _toggleLoudness() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !(settings.loudnessEnabled ?? AppConfig.loudnessEnabled);
    unawaited(
      settings.setLoudnessEnabled(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
    // The remembered gains were computed under the old setting.
    unawaited(LoudnessService.create().then((s) => s.clearItems()));
    if (!next) unawaited(const AudioPreamp().set(0));
  }

  void _cycleLoudnessTarget() {
    final settings = this.settings;
    if (settings == null) return;
    final next = nextLoudnessTargetChoice(
      settings.loudnessTargetLufs ?? AppConfig.loudnessTargetLufs,
    );
    unawaited(
      settings.setLoudnessTargetLufs(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
    unawaited(LoudnessService.create().then((s) => s.clearItems()));
  }

  void _cycleLoudnessMaxBoost() {
    final settings = this.settings;
    if (settings == null) return;
    final next = nextLoudnessMaxBoostChoice(
      settings.loudnessMaxBoostDb ?? AppConfig.loudnessMaxBoostDb,
    );
    unawaited(
      settings.setLoudnessMaxBoostDb(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
    // The remembered levels stay valid (they are measurements, not volumes),
    // but nothing is trusted from a ceiling the viewer just changed.
    unawaited(LoudnessService.create().then((s) => s.clearItems()));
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
      final enabled = settings.loudnessEnabled ?? AppConfig.loudnessEnabled;
      rows.addAll([
        ListTile(
          key: const Key('settings-loudness-tile'),
          autofocus: true,
          leading: const Icon(AppIcons.volume),
          title: const Text('Level the channels'),
          subtitle: Text(
            enabled ? 'On' : 'Off',
            key: const Key('settings-loudness-value'),
          ),
          onTap: _toggleLoudness,
        ),
        if (enabled)
          ListTile(
            key: const Key('settings-loudness-target-tile'),
            leading: const Icon(AppIcons.volume),
            title: const Text('Leveling target'),
            subtitle: Text(
              loudnessTargetLabel(
                settings.loudnessTargetLufs ?? AppConfig.loudnessTargetLufs,
              ),
              key: const Key('settings-loudness-target-value'),
            ),
            onTap: _cycleLoudnessTarget,
          ),
        if (enabled)
          ListTile(
            key: const Key('settings-loudness-preamp-tile'),
            leading: const Icon(AppIcons.volume),
            title: const Text('Max boost'),
            subtitle: Text(
              loudnessMaxBoostLabel(
                settings.loudnessMaxBoostDb ?? AppConfig.loudnessMaxBoostDb,
              ),
              key: const Key('settings-loudness-preamp-value'),
            ),
            onTap: _cycleLoudnessMaxBoost,
          ),
      ]);
    }
    return SettingsScaffold(
      pageKey: 'settings-sound-page',
      title: 'Sound',
      keyBindings: keyBindings,
      children: rows,
    );
  }
}
