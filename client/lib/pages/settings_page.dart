// Settings root: the groups the client's settings live in. Each group has its
// own page so the root stays short and every page is a familiar ListView-like
// column operated with the six baseline buttons (Up/Down move focus, Select
// opens a page or changes a row, Back leaves).
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../input/input_action.dart';
import '../tv/tv_nav.dart';
import '../tv/tv_theme.dart';
import '../ui/app_routes.dart';
import '../ui/form_factor.dart';
import '../ui/ui_scale.dart';
import '../version.dart';
import '../widgets/app_icons.dart';
import '../widgets/focus_reveal.dart';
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

class _SettingsTileSpec {
  const _SettingsTileSpec({
    required this.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.page,
    required this.order,
  });

  final Key key;
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget page;
  final int order;
}

class _TvSettingsGridTraversalPolicy extends OrderedTraversalPolicy {
  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (direction == TraversalDirection.up ||
        direction == TraversalDirection.down) {
      final scope = currentNode.nearestScope;
      if (scope != null) {
        final ordered = sortDescendants(
          scope.traversalDescendants,
          currentNode,
        ).where((node) {
          return node.canRequestFocus &&
              !node.skipTraversal &&
              FocusTraversalOrder.maybeOf(node.context!) != null;
        }).toList();
        final current = ordered.indexOf(currentNode);
        if (current >= 0) {
          final nextIndex =
              current + (direction == TraversalDirection.down ? 1 : -1);
          if (nextIndex >= 0 && nextIndex < ordered.length) {
            ordered[nextIndex].requestFocus();
            return true;
          }
          return false;
        }
      }
    }
    return super.inDirection(currentNode, direction);
  }
}

class _SettingsPageState extends State<SettingsPage> with SettingsPageState {
  static const _connectionTiles = <_SettingsTileSpec>[
    _SettingsTileSpec(
      key: Key('settings-connection-tile'),
      icon: AppIcons.connection,
      title: 'Connection',
      subtitle: 'Media server and Playhead TV addresses',
      page: SetupPage(),
      order: 0,
    ),
    _SettingsTileSpec(
      key: Key('settings-server-tile'),
      icon: AppIcons.server,
      title: 'Server',
      subtitle: 'Change server or pair this device again',
      page: ServerUrlPage(),
      order: 1,
    ),
    _SettingsTileSpec(
      key: Key('settings-plugins-tile'),
      icon: AppIcons.plugin,
      title: 'Plugins',
      subtitle: 'Content sources outside the media server',
      page: PluginsPage(),
      order: 2,
    ),
    _SettingsTileSpec(
      key: Key('settings-offline-tile'),
      icon: AppIcons.offlineCache,
      title: 'Offline cache',
      subtitle: 'Saved guide and images for offline playback',
      page: OfflineCachePage(),
      order: 3,
    ),
  ];

  static const _playerTiles = <_SettingsTileSpec>[
    _SettingsTileSpec(
      key: Key('settings-playback-tile'),
      icon: AppIcons.play,
      title: 'Playback',
      subtitle: 'Preload, channel change, guide picks and browser playback',
      page: PlaybackSettingsPage(),
      order: 4,
    ),
    _SettingsTileSpec(
      key: Key('settings-picture-tile'),
      icon: AppIcons.interfaceSize,
      title: 'Picture & overlays',
      subtitle: 'Interface size, banner, clock, dimmer and animations',
      page: PictureSettingsPage(),
      order: 5,
    ),
    _SettingsTileSpec(
      key: Key('settings-sound-tile'),
      icon: AppIcons.volume,
      title: 'Sound',
      subtitle: 'Level the channels and loudness limits',
      page: SoundSettingsPage(),
      order: 6,
    ),
  ];

  static const _deviceTiles = <_SettingsTileSpec>[
    _SettingsTileSpec(
      key: Key('settings-controls-tile'),
      icon: AppIcons.controls,
      title: 'Remap controls',
      subtitle: 'Keyboard, remote and gamepad bindings',
      page: ControlsMappingPage(),
      order: 7,
    ),
    _SettingsTileSpec(
      key: Key('settings-system-tile'),
      icon: AppIcons.settings,
      title: 'System',
      subtitle: 'Full screen, log level and diagnostics',
      page: SystemSettingsPage(),
      order: 8,
    ),
  ];

  static final _tvTraversalPolicy = _TvSettingsGridTraversalPolicy();

  void _open(Widget page) {
    Navigator.of(context).push(playheadRoute(builder: (_) => page));
  }

  Widget _buildTvTile(BuildContext context, _SettingsTileSpec spec) {
    final p = context.ui(1);
    return FocusTraversalOrder(
      order: NumericFocusOrder(spec.order.toDouble()),
      child: TvFocusable(
        key: spec.key,
        autofocus: spec.order == 0,
        onActivate: () => _open(spec.page),
        radius: 12,
        color: const Color(0x9E101C2B),
        padding: EdgeInsets.all(18 * p),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 50 * p,
              height: 50 * p,
              decoration: BoxDecoration(
                color: const Color(0x149FD0E6),
                borderRadius: BorderRadius.circular(12 * p),
                border: Border.all(color: const Color(0x2E9FD0E6)),
              ),
              child: Icon(spec.icon, size: 25 * p, color: TvColors.accent),
            ),
            SizedBox(height: 12 * p),
            Text(
              spec.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: TvColors.text,
                fontSize: 24 * p,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.5 * p,
                height: 1.15,
              ),
            ),
            SizedBox(height: 4 * p),
            Text(
              spec.subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: TvColors.muted,
                fontSize: 17 * p,
                fontWeight: FontWeight.w500,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTvGroup(
    BuildContext context,
    String title,
    List<_SettingsTileSpec> tiles,
  ) {
    final p = context.ui(1);
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xD10A1421),
        borderRadius: BorderRadius.circular(14 * p),
        border: Border.all(color: TvColors.line),
      ),
      padding: EdgeInsets.all(16 * p),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(4 * p, 4 * p, 4 * p, 12 * p),
            child: Semantics(
              header: true,
              child: Text(
                title.toUpperCase(),
                style: TextStyle(
                  color: TvColors.muted,
                  fontSize: 17 * p,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 2 * p,
                  height: 1.1,
                ),
              ),
            ),
          ),
          Expanded(
            child: Column(
              children: [
                for (var i = 0; i < tiles.length; i++) ...[
                  if (i > 0) SizedBox(height: 12 * p),
                  Expanded(child: _buildTvTile(context, tiles[i])),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTvRoot(BuildContext context) {
    final p = context.ui(1);
    return Scaffold(
      key: const Key('settings-page'),
      backgroundColor: TvColors.bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned.fill(child: TvBackdrop()),
          SafeArea(
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent &&
                    keyBindings?.resolve(event.logicalKey) == InputAction.back) {
                  Navigator.of(context).maybePop();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final barWidth = math.max(
                        constraints.maxWidth,
                        1920 * p,
                      );
                      final scale = constraints.maxWidth / barWidth;
                      return SizedBox(
                        height: 116 * p * scale,
                        child: FittedBox(
                          fit: BoxFit.contain,
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: barWidth,
                            height: 116 * p,
                            child: TvTopBar(
                              active: TvTab.settings,
                              onSelect: (tab) => openTvTab(
                                context,
                                tab,
                                active: TvTab.settings,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final headerHeight = 76 * p;
                        final gridHeight = math.max(
                          740 * p,
                          constraints.maxHeight -
                              20 * p -
                              headerHeight -
                              14 * p,
                        );
                        return FocusReveal(
                          child: SingleChildScrollView(
                            padding: EdgeInsets.fromLTRB(
                              64 * p,
                              20 * p,
                              64 * p,
                              0,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(
                                  height: headerHeight,
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Expanded(
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Settings',
                                              key: const Key(
                                                'settings-page-title',
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: TvColors.text,
                                                fontSize: 42 * p,
                                                fontWeight: FontWeight.w800,
                                                letterSpacing: -1.68 * p,
                                                height: 1.0,
                                              ),
                                            ),
                                            SizedBox(height: 6 * p),
                                            Text(
                                              'Connection, player and device options.',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: TvColors.muted,
                                                fontSize: 20 * p,
                                                fontWeight: FontWeight.w500,
                                                height: 1.2,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      TvChip(
                                        'Version $appVersion',
                                        key: const Key('settings-version-chip'),
                                        accent: true,
                                      ),
                                    ],
                                  ),
                                ),
                                SizedBox(height: 14 * p),
                                SizedBox(
                                  height: gridHeight,
                                  child: FocusTraversalGroup(
                                    policy: _tvTraversalPolicy,
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Expanded(
                                          child: _buildTvGroup(
                                            context,
                                            'Connection',
                                            _connectionTiles,
                                          ),
                                        ),
                                        SizedBox(width: 18 * p),
                                        Expanded(
                                          child: _buildTvGroup(
                                            context,
                                            'Player',
                                            _playerTiles,
                                          ),
                                        ),
                                        SizedBox(width: 18 * p),
                                        Expanded(
                                          child: _buildTvGroup(
                                            context,
                                            'Device',
                                            _deviceTiles,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const TvHintBar(
                    items: [
                      ('OK', 'Open'),
                      ('D-pad', 'Move'),
                      ('Back', 'Close'),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (context.formFactor == ClientFormFactor.tv) {
      return _buildTvRoot(context);
    }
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
