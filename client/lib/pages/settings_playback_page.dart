// Settings -> Playback: the choices that affect what plays and when the
// picture changes. Each row keeps the key it had in the old flat Settings
// screen, so the remote/touch tests and the keys stay stable.
import 'dart:async';

import 'package:flutter/material.dart';

import '../channel_switch.dart';
import '../platform/platform.dart';
import '../preload_lead.dart';
import '../services/settings_service.dart';
import '../video/video_engine.dart';
import '../widgets/app_icons.dart';
import 'settings_common.dart';

class PlaybackSettingsPage extends StatefulWidget {
  const PlaybackSettingsPage({super.key});

  @override
  State<PlaybackSettingsPage> createState() => _PlaybackSettingsPageState();
}

class _PlaybackSettingsPageState extends State<PlaybackSettingsPage>
    with SettingsPageState {
  // Select steps through the preload lead choices (seconds) and saves.
  void _cyclePreloadLead() {
    final settings = this.settings;
    if (settings == null) return;
    final current = settings.preloadLeadSeconds ?? defaultPreloadLeadSeconds;
    unawaited(
      settings.setPreloadLeadSeconds(nextPreloadLeadChoice(current)).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  // Channel change: the delay before the picture changes.
  void _cycleChannelSwitchDelay() {
    final settings = this.settings;
    if (settings == null) return;
    final current =
        settings.channelSwitchDelaySeconds ?? defaultChannelSwitchDelaySeconds;
    unawaited(
      settings
          .setChannelSwitchDelaySeconds(nextChannelSwitchDelayChoice(current))
          .then((_) {
            if (mounted) setState(() {});
          }),
    );
  }

  // Select flips whether an announced channel change commits on Select.
  void _toggleZapConfirm() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.zapConfirmSkipsDelay;
    unawaited(
      settings.setZapConfirmSkipsDelay(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  // Select flips whether a channel picked in the guide skips the delay.
  void _toggleGuidePick() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.guidePickSkipsDelay;
    unawaited(
      settings.setGuidePickSkipsDelay(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  void _toggleTranscodeUnsupported() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.transcodeUnsupported;
    unawaited(
      settings.setTranscodeUnsupported(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  // Which engine is saved, as it will apply at the next start. Settings only
  // offers the choice where there is one (Android).
  VideoEngineKind get _savedVideoEngine => resolveVideoEngineKind(
    settings?.videoEngine,
    isAndroid: Platforms.current.isAndroid,
  );

  void _toggleVideoEngine() {
    final settings = this.settings;
    if (settings == null) return;
    // The order the row steps through: the default first, then the plugin's
    // ExoPlayer, then the host's own player (which reports dropped frames and
    // takes a read-ahead window), then the host Media3 player.
    const order = [
      VideoEngineKind.mdk,
      VideoEngineKind.fvp,
      VideoEngineKind.exo,
      VideoEngineKind.media3,
    ];
    final at = order.indexOf(_savedVideoEngine);
    final next = order[(at + 1) % order.length];
    unawaited(
      settings.setVideoEngine(next.name).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  void _toggleBackgroundPlayback() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.backgroundPlaybackEnabled;
    unawaited(
      settings.setBackgroundPlaybackEnabled(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  void _togglePictureInPicture() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.pictureInPictureEnabled;
    unawaited(
      settings.setPictureInPictureEnabled(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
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
      rows.addAll([
        ListTile(
          key: const Key('settings-preload-lead-tile'),
          autofocus: true,
          leading: const Icon(AppIcons.preloadLead),
          title: const Text('Preload lead'),
          subtitle: Text(
            preloadLeadLabel(
              settings.preloadLeadSeconds ?? defaultPreloadLeadSeconds,
            ),
            key: const Key('settings-preload-lead-value'),
          ),
          onTap: _cyclePreloadLead,
        ),
        ListTile(
          key: const Key('settings-switch-delay-tile'),
          leading: const Icon(AppIcons.switchDelay),
          title: const Text('Channel switch delay'),
          subtitle: Text(
            channelSwitchDelayLabel(
              settings.channelSwitchDelaySeconds ??
                  defaultChannelSwitchDelaySeconds,
            ),
            key: const Key('settings-switch-delay-value'),
          ),
          onTap: _cycleChannelSwitchDelay,
        ),
        ListTile(
          key: const Key('settings-zap-confirm-tile'),
          leading: const Icon(AppIcons.zapConfirm),
          title: const Text('Select tunes at once'),
          subtitle: Text(
            settings.zapConfirmSkipsDelay ? 'On' : 'Off',
            key: const Key('settings-zap-confirm-value'),
          ),
          onTap: _toggleZapConfirm,
        ),
        ListTile(
          key: const Key('settings-guide-pick-tile'),
          leading: const Icon(AppIcons.guidePick),
          title: const Text('Guide picks at once'),
          subtitle: Text(
            settings.guidePickSkipsDelay ? 'On' : 'Off',
            key: const Key('settings-guide-pick-value'),
          ),
          onTap: _toggleGuidePick,
        ),
        if (transcodeChoiceAvailable.value)
          ListTile(
            key: const Key('settings-transcode-tile'),
            leading: const Icon(Icons.swap_horiz),
            title: const Text('Transcode unsupported formats'),
            subtitle: Text(
              settings.transcodeUnsupported ? 'On' : 'Off',
              key: const Key('settings-transcode-value'),
            ),
            onTap: _toggleTranscodeUnsupported,
          ),
        if (Platforms.current.isAndroid)
          ListTile(
            key: const Key('settings-video-engine-tile'),
            leading: const Icon(AppIcons.videoEngine),
            title: const Text('Video player'),
            subtitle: Text(
              videoEngineLabel(_savedVideoEngine, running: videoEngine),
              key: const Key('settings-video-engine-value'),
            ),
            onTap: _toggleVideoEngine,
          ),
        if (Platforms.current.isWeb) ...[
          ListTile(
            key: const Key('settings-background-playback-tile'),
            leading: const Icon(AppIcons.play),
            title: const Text('Continue in the background'),
            subtitle: Text(
              settings.backgroundPlaybackEnabled ? 'On' : 'Off',
              key: const Key('settings-background-playback-value'),
            ),
            onTap: _toggleBackgroundPlayback,
          ),
          ListTile(
            key: const Key('settings-picture-in-picture-tile'),
            leading: const Icon(AppIcons.epgThumbnail),
            title: const Text('Picture-in-picture'),
            subtitle: Text(
              settings.pictureInPictureEnabled ? 'On' : 'Off',
              key: const Key('settings-picture-in-picture-value'),
            ),
            onTap: _togglePictureInPicture,
          ),
        ],
      ]);
    }
    return SettingsScaffold(
      pageKey: 'settings-playback-page',
      title: 'Playback',
      keyBindings: keyBindings,
      children: rows,
    );
  }
}
