// Settings root: the groups the client's settings live in. Each group has its
// own page so the root stays short and every page is a familiar ListView-like
// column operated with the six baseline buttons (Up/Down move focus, Select
// opens a page or changes a row, Back leaves).
import 'package:flutter/material.dart';

import '../widgets/app_icons.dart';
import '../ui/app_routes.dart';
import 'controls_mapping_page.dart';
import 'offline_cache_page.dart';
import 'plugins_page.dart';
import 'server_url_page.dart';
import 'settings_common.dart';
import 'settings_picture_page.dart';
import 'settings_playback_page.dart';
import 'settings_sound_page.dart';
import 'settings_system_page.dart';
import 'setup_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> with SettingsPageState {
  void _open(Widget page) {
    Navigator.of(context).push(playheadRoute(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      pageKey: 'settings-page',
      title: 'Settings',
      keyBindings: keyBindings,
      children: [
        const SettingsSectionHeader('Connection'),
        ListTile(
          key: const Key('settings-connection-tile'),
          autofocus: true,
          leading: const Icon(Icons.lan),
          title: const Text('Connection'),
          subtitle: const Text('Media server and Playhead TV addresses'),
          onTap: () => _open(const SetupPage()),
        ),
        ListTile(
          key: const Key('settings-server-tile'),
          leading: const Icon(Icons.dns),
          title: const Text('Server'),
          subtitle: const Text('Change server or pair this device again'),
          onTap: () => _open(const ServerUrlPage()),
        ),
        ListTile(
          key: const Key('settings-plugins-tile'),
          leading: const Icon(AppIcons.plugin),
          title: const Text('Plugins'),
          subtitle: const Text('Content sources outside the media server'),
          onTap: () => _open(const PluginsPage()),
        ),
        ListTile(
          key: const Key('settings-offline-tile'),
          leading: const Icon(AppIcons.offlineCache),
          title: const Text('Offline cache'),
          subtitle: const Text('Saved guide and images for offline playback'),
          onTap: () => _open(const OfflineCachePage()),
        ),
        const SettingsSectionHeader('Player'),
        ListTile(
          key: const Key('settings-playback-tile'),
          leading: const Icon(AppIcons.play),
          title: const Text('Playback'),
          subtitle: const Text(
            'Preload, channel change, guide picks and browser playback',
          ),
          onTap: () => _open(const PlaybackSettingsPage()),
        ),
        ListTile(
          key: const Key('settings-picture-tile'),
          leading: const Icon(AppIcons.interfaceSize),
          title: const Text('Picture & overlays'),
          subtitle: const Text(
            'Interface size, banner, clock, dimmer and animations',
          ),
          onTap: () => _open(const PictureSettingsPage()),
        ),
        ListTile(
          key: const Key('settings-sound-tile'),
          leading: const Icon(AppIcons.volume),
          title: const Text('Sound'),
          subtitle: const Text('Level the channels and loudness limits'),
          onTap: () => _open(const SoundSettingsPage()),
        ),
        const SettingsSectionHeader('Device'),
        ListTile(
          key: const Key('settings-controls-tile'),
          leading: const Icon(AppIcons.controls),
          title: const Text('Remap controls'),
          subtitle: const Text('Keyboard, remote and gamepad bindings'),
          onTap: () => _open(const ControlsMappingPage()),
        ),
        ListTile(
          key: const Key('settings-system-tile'),
          leading: const Icon(AppIcons.settings),
          title: const Text('System'),
          subtitle: const Text('Full screen, log level and diagnostics'),
          onTap: () => _open(const SystemSettingsPage()),
        ),
      ],
    );
  }
}
