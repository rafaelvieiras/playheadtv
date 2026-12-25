// Settings screen: "Log level" (until restart), "Diagnostics" (see diagnostics_page.dart), "Remap controls" (see controls_mapping_page.dart), "Offline
// cache" (see offline_cache_page.dart) and, on desktop, "Start in full screen".
//
// Operable with the six baseline buttons: Up/Down move the focus between the
// rows, Select opens one (or flips the full screen row) and Back (Esc by
// default) returns to the mosaic.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform/platform.dart';

import '../channel_switch.dart';
import '../input/input_action.dart';
import '../main.dart' show AppConfig;
import '../services/animation_settings.dart';
import '../services/app_window.dart';
import '../clock.dart';
import '../dimmer.dart';
import '../epg_thumbnail.dart';
import '../preload_lead.dart';
import '../widgets/channel_banner.dart';
import '../services/audio_preamp.dart';
import '../services/loudness_service.dart';
import '../services/settings_service.dart';
import '../ui/ui_scale.dart';
import '../widgets/focus_reveal.dart';
import '../video/video_engine.dart';
import '../log/log.dart';
import 'controls_mapping_page.dart';
import 'diagnostics_page.dart';
import 'offline_cache_page.dart';
import 'plugins_page.dart';
import 'server_url_page.dart';
import 'setup_page.dart';
import '../widgets/app_icons.dart';
import '../widgets/dimmer_level_dialog.dart';
import '../services/perf_trace.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  KeyBindingsService? _keyBindings;
  SettingsService? _settings;

  @override
  void initState() {
    super.initState();
    // Perf window: the first frames of the settings list.
    PerfTrace.begin('settings_open');
    PerfTrace.endIn(const Duration(milliseconds: 600));
    unawaited(SettingsService.create().then((settings) {
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _keyBindings = KeyBindingsService(settings);
      });
    }));
  }

  // Saves the choice and applies it to the window right away.
  void _toggleFullScreen() {
    final settings = _settings;
    if (settings == null) return;
    final next = !settings.startFullScreen(AppConfig.startFullScreenDefault);
    unawaited(settings.setStartFullScreen(next).then((_) {
      if (mounted) setState(() {});
    }));
    unawaited(FullScreenController.shared.apply(next));
  }

  // Cycles Automatic, 75%, 100%, ... and applies the choice at once.
  void _cycleUiScale() {
    final settings = _settings;
    if (settings == null) return;
    final next = nextUiScaleChoice(settings.uiScaleOverride);
    unawaited(settings.setUiScaleOverride(next).then((_) {
      if (mounted) setState(() {});
    }));
    UiScaleOverride.notifier.value = next;
  }

  // Leveling: the on/off switch and the two numbers it is made of. The pre-amp
  // is the only gain above unity the app has, so it is the knob that answers
  // "everything is too quiet"; the target is what the channels are brought to.
  void _toggleLoudness() {
    final settings = _settings;
    if (settings == null) return;
    final next = !(settings.loudnessEnabled ?? AppConfig.loudnessEnabled);
    unawaited(settings.setLoudnessEnabled(next).then((_) {
      if (mounted) setState(() {});
    }));
    // The remembered gains were computed under the old setting.
    unawaited(LoudnessService.create().then((s) => s.clearItems()));
    if (!next) unawaited(const AudioPreamp().set(0));
  }

  void _cycleLoudnessTarget() {
    final settings = _settings;
    if (settings == null) return;
    final next = nextLoudnessTargetChoice(settings.loudnessTargetLufs ?? AppConfig.loudnessTargetLufs);
    unawaited(settings.setLoudnessTargetLufs(next).then((_) {
      if (mounted) setState(() {});
    }));
    unawaited(LoudnessService.create().then((s) => s.clearItems()));
  }

  void _cycleLoudnessMaxBoost() {
    final settings = _settings;
    if (settings == null) return;
    final next = nextLoudnessMaxBoostChoice(settings.loudnessMaxBoostDb ?? AppConfig.loudnessMaxBoostDb);
    unawaited(settings.setLoudnessMaxBoostDb(next).then((_) {
      if (mounted) setState(() {});
    }));
    // The remembered levels stay valid (they are measurements, not volumes), but
    // nothing is trusted from a ceiling the viewer just changed.
    unawaited(LoudnessService.create().then((s) => s.clearItems()));
  }

  // Select steps through the preload lead choices (seconds) and saves.
  void _cyclePreloadLead() {
    final settings = _settings;
    if (settings == null) return;
    final current = settings.preloadLeadSeconds ?? AppConfig.preloadLeadDefaultSeconds;
    unawaited(settings.setPreloadLeadSeconds(nextPreloadLeadChoice(current)).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Channel change: the delay before the picture changes, how long the banner
  // stays once it does, and the corner it sits in.
  void _cycleChannelSwitchDelay() {
    final settings = _settings;
    if (settings == null) return;
    final current = settings.channelSwitchDelaySeconds ?? defaultChannelSwitchDelaySeconds;
    unawaited(settings.setChannelSwitchDelaySeconds(nextChannelSwitchDelayChoice(current)).then((_) {
      if (mounted) setState(() {});
    }));
  }

  void _cycleChannelBannerSeconds() {
    final settings = _settings;
    if (settings == null) return;
    final current = settings.channelBannerSeconds ?? defaultChannelBannerSeconds;
    unawaited(settings.setChannelBannerSeconds(nextChannelBannerChoice(current)).then((_) {
      if (mounted) setState(() {});
    }));
  }

  void _cycleChannelBannerCorner() {
    final settings = _settings;
    if (settings == null) return;
    final current = BannerCorner.fromName(settings.channelBannerCorner);
    final next = BannerCorner.values[(current.index + 1) % BannerCorner.values.length];
    unawaited(settings.setChannelBannerCorner(next.name).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Which engine is saved, as it will apply at the next start. Settings only
  // offers the choice where there is one (Android).
  VideoEngineKind get _savedVideoEngine => resolveVideoEngineKind(_settings?.videoEngine, isAndroid: Platforms.current.isAndroid);

  void _toggleVideoEngine() {
    final settings = _settings;
    if (settings == null) return;
    // The order the row steps through: the default first, then the plugin's
    // ExoPlayer, then the host's own player (the one that reports dropped frames
    // and takes a read-ahead window).
    const order = [
      VideoEngineKind.mdk,
      VideoEngineKind.fvp,
      VideoEngineKind.exo,
      VideoEngineKind.media3,
    ];
    final at = order.indexOf(_savedVideoEngine);
    final next = order[(at + 1) % order.length];
    unawaited(settings.setVideoEngine(next.name).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Select steps through the log levels. Applies at once and only until the app
  // restarts (never saved): a forgotten verbose client must not keep logging.
  void _cycleLogLevel() {
    Log.setRuntimeLevel(nextLogLevelChoice(Log.level));
    setState(() {});
  }

  // Select flips whether the live picture follows the guide into its corner (off by
  // default: the picture leaves the scene instead, which is cheaper on a TV box).
  void _toggleEpgThumbnail() {
    final settings = _settings;
    if (settings == null) return;
    final next = !settings.epgThumbnail;
    EpgThumbnailSetting.enabled.value = next;
    unawaited(settings.setEpgThumbnail(next).then((_) {
      if (mounted) setState(() {});
    }));
  }

  void _toggleTranscodeUnsupported() {
    final settings = _settings;
    if (settings == null) return;
    final next = !settings.transcodeUnsupported;
    unawaited(settings.setTranscodeUnsupported(next).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Select flips whether an announced channel change commits on Select. The
  // player reads the setting when it reloads its policy, so the row only has to
  // store the choice (a channel change is not live while Settings is open).
  void _toggleZapConfirm() {
    final settings = _settings;
    if (settings == null) return;
    final next = !settings.zapConfirmSkipsDelay;
    unawaited(settings.setZapConfirmSkipsDelay(next).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Select flips whether a channel picked in the guide skips the delay.
  void _toggleGuidePick() {
    final settings = _settings;
    if (settings == null) return;
    final next = !settings.guidePickSkipsDelay;
    unawaited(settings.setGuidePickSkipsDelay(next).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Select flips the master animation switch and applies it at once: the guide
  // and the overlays read it when an animation would start, so the next key press
  // is already still.
  void _toggleAnimations() {
    final settings = _settings;
    if (settings == null) return;
    final next = !settings.animationsAllowed;
    AnimationSettings.allAllowed.value = next;
    unawaited(settings.setAnimationsAllowed(next).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Select flips the guide's glide between two positions.
  void _toggleGuideScroll() {
    final settings = _settings;
    if (settings == null) return;
    final next = !settings.guideScrollAnimation;
    AnimationSettings.guideScroll.value = next;
    unawaited(settings.setGuideScrollAnimation(next).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Select flips the channel-change fade. It takes effect on the next channel
  // change: the animation is decided when its player is built.
  void _toggleFadeChannelChange() {
    final settings = _settings;
    if (settings == null) return;
    unawaited(settings.setFadeChannelChange(!settings.fadeChannelChange).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Select flips the always-on clock and applies it at once.
  void _toggleClock() {
    final settings = _settings;
    if (settings == null) return;
    final next = !settings.clockAlwaysVisible;
    ClockOverlaySettings.alwaysVisible.value = next;
    unawaited(settings.setClockAlwaysVisible(next).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Select steps through the clock's opacity choices and saves.
  void _cycleClockOpacity() {
    final settings = _settings;
    if (settings == null) return;
    final next = nextClockOpacityChoice(settings.clockOpacityPct);
    ClockOverlaySettings.opacityPct.value = next;
    unawaited(settings.setClockOpacityPct(next).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Select steps through the clock's size choices and saves.
  void _cycleClockScale() {
    final settings = _settings;
    if (settings == null) return;
    final next = nextClockScaleChoice(settings.clockScale);
    ClockOverlaySettings.scale.value = next;
    unawaited(settings.setClockScale(next).then((_) {
      if (mounted) setState(() {});
    }));
  }

  // Opens the dim level dialog (six buttons) and saves the confirmed level.
  Future<void> _editDimLevel() async {
    final settings = _settings;
    final keyBindings = _keyBindings;
    if (settings == null || keyBindings == null) return;
    final chosen = await showDimmerLevelDialog(
      context,
      initial: AppConfig.configuredDimLevel(settings),
      resolve: keyBindings.resolve,
    );
    if (chosen == null) return;
    await settings.setDimLevelPercent(chosen);
    Dimmer.level.value = chosen;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return UiScaled(child: _buildPage(context));
  }

  Widget _buildPage(BuildContext context) {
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
        key: const Key('settings-page'),
        appBar: AppBar(title: const Text('Settings'), toolbarHeight: context.ui(kToolbarHeight)),
        body: FocusReveal(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  key: const Key('settings-connection-tile'),
                  leading: const Icon(Icons.lan),
                  title: const Text('Connection'),
                  subtitle: const Text('Media server and Playhead TV addresses'),
                  onTap: () {
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SetupPage()));
                  },
                ),
                ListTile(
                  key: const Key('settings-server-tile'),
                  leading: const Icon(Icons.dns),
                  title: const Text('Server'),
                  subtitle: const Text('Change server or pair this device again'),
                  onTap: () {
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ServerUrlPage()));
                  },
                ),
                ListTile(
                  key: const Key('settings-controls-tile'),
                  autofocus: true,
                  leading: const Icon(AppIcons.controls),
                  title: const Text('Remap controls'),
                  onTap: () {
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ControlsMappingPage()));
                  },
                ),
                ListTile(
                  key: const Key('settings-offline-tile'),
                  leading: const Icon(AppIcons.offlineCache),
                  title: const Text('Offline cache'),
                  onTap: () {
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const OfflineCachePage()));
                  },
                ),
                ListTile(
                  key: const Key('settings-plugins-tile'),
                  leading: const Icon(AppIcons.plugin),
                  title: const Text('Plugins'),
                  subtitle: const Text('Content sources outside the media server'),
                  onTap: () {
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PluginsPage()));
                  },
                ),
                if (_settings != null && transcodeChoiceAvailable.value)
                  ListTile(
                    key: const Key('settings-transcode-tile'),
                    leading: const Icon(Icons.swap_horiz),
                    title: const Text('Transcode unsupported formats'),
                    subtitle: Text(
                      _settings!.transcodeUnsupported ? 'On' : 'Off',
                      key: const Key('settings-transcode-value'),
                    ),
                    onTap: _toggleTranscodeUnsupported,
                  ),
                // The window is not the app's to resize on Android (always full
                // screen): no row there.
                if (_settings != null && FullScreenController.shared.supported)
                  ListTile(
                    key: const Key('settings-fullscreen-tile'),
                    leading: const Icon(AppIcons.fullScreen),
                    title: const Text('Start in full screen'),
                    subtitle: Text(
                      _settings!.startFullScreen(AppConfig.startFullScreenDefault) ? 'On' : 'Off',
                      key: const Key('settings-fullscreen-value'),
                    ),
                    onTap: _toggleFullScreen,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-ui-scale-tile'),
                    leading: const Icon(AppIcons.interfaceSize),
                    title: const Text('Interface size'),
                    subtitle: Text(
                      uiScaleLabel(_settings!.uiScaleOverride),
                      key: const Key('settings-ui-scale-value'),
                    ),
                    // A multiplier of what this screen asks for, never an
                    // absolute factor: the same choice then reads the same on a
                    // television, a desktop window and a phone.
                    onTap: _cycleUiScale,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-preload-lead-tile'),
                    leading: const Icon(AppIcons.preloadLead),
                    title: const Text('Preload lead'),
                    subtitle: Text(
                      preloadLeadLabel(_settings!.preloadLeadSeconds ?? AppConfig.preloadLeadDefaultSeconds),
                      key: const Key('settings-preload-lead-value'),
                    ),
                    onTap: _cyclePreloadLead,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-switch-delay-tile'),
                    leading: const Icon(AppIcons.switchDelay),
                    title: const Text('Channel switch delay'),
                    subtitle: Text(
                      channelSwitchDelayLabel(_settings!.channelSwitchDelaySeconds ?? defaultChannelSwitchDelaySeconds),
                      key: const Key('settings-switch-delay-value'),
                    ),
                    onTap: _cycleChannelSwitchDelay,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-zap-confirm-tile'),
                    leading: const Icon(AppIcons.zapConfirm),
                    title: const Text('Select tunes at once'),
                    subtitle: Text(
                      _settings!.zapConfirmSkipsDelay ? 'On' : 'Off',
                      key: const Key('settings-zap-confirm-value'),
                    ),
                    onTap: _toggleZapConfirm,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-guide-pick-tile'),
                    leading: const Icon(AppIcons.guidePick),
                    title: const Text('Guide picks at once'),
                    subtitle: Text(
                      _settings!.guidePickSkipsDelay ? 'On' : 'Off',
                      key: const Key('settings-guide-pick-value'),
                    ),
                    onTap: _toggleGuidePick,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-animations-tile'),
                    leading: const Icon(AppIcons.animations),
                    title: const Text('Animations'),
                    subtitle: Text(
                      _settings!.animationsAllowed ? 'On' : 'Off',
                      key: const Key('settings-animations-value'),
                    ),
                    onTap: _toggleAnimations,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-guide-scroll-tile'),
                    leading: const Icon(AppIcons.guideScroll),
                    title: const Text('Guide scrolls smoothly'),
                    subtitle: Text(
                      !_settings!.animationsAllowed
                          ? 'Off (animations are off)'
                          : _settings!.guideScrollAnimation
                              ? 'On'
                              : 'Off',
                      key: const Key('settings-guide-scroll-value'),
                    ),
                    onTap: _settings!.animationsAllowed ? _toggleGuideScroll : null,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-fade-change-tile'),
                    leading: const Icon(AppIcons.cutChange),
                    title: const Text('Fade between channels'),
                    subtitle: Text(
                      _settings!.fadeChannelChange
                          ? 'On — the old picture fades into the new one over '
                                '800 ms. Applies to the next change.'
                          : 'Off — a channel change cuts straight to the new '
                                'picture',
                      key: const Key('settings-fade-change-value'),
                    ),
                    onTap: _toggleFadeChannelChange,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-banner-time-tile'),
                    leading: const Icon(AppIcons.bannerTime),
                    title: const Text('Channel banner time'),
                    subtitle: Text(
                      channelBannerLabel(_settings!.channelBannerSeconds ?? defaultChannelBannerSeconds),
                      key: const Key('settings-banner-time-value'),
                    ),
                    onTap: _cycleChannelBannerSeconds,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-banner-corner-tile'),
                    leading: const Icon(AppIcons.bannerCorner),
                    title: const Text('Channel banner corner'),
                    subtitle: Text(
                      BannerCorner.fromName(_settings!.channelBannerCorner).label,
                      key: const Key('settings-banner-corner-value'),
                    ),
                    onTap: _cycleChannelBannerCorner,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-dim-level-tile'),
                    leading: const Icon(AppIcons.dimmer),
                    title: const Text('Dim level'),
                    subtitle: Text(
                      dimLevelLabel(AppConfig.configuredDimLevel(_settings!)),
                      key: const Key('settings-dim-level-value'),
                    ),
                    onTap: _editDimLevel,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-clock-tile'),
                    leading: const Icon(AppIcons.clock),
                    title: const Text('Always show the clock'),
                    subtitle: Text(
                      _settings!.clockAlwaysVisible ? 'On' : 'Off',
                      key: const Key('settings-clock-value'),
                    ),
                    onTap: _toggleClock,
                  ),
                // The two looks only matter while the clock is on: no rows when it
                // is off, so Settings does not offer knobs for something the player
                // never draws.
                if (_settings != null && _settings!.clockAlwaysVisible)
                  ListTile(
                    key: const Key('settings-clock-opacity-tile'),
                    leading: const Icon(AppIcons.clock),
                    title: const Text('Clock opacity'),
                    subtitle: Text(
                      clockOpacityLabel(_settings!.clockOpacityPct),
                      key: const Key('settings-clock-opacity-value'),
                    ),
                    onTap: _cycleClockOpacity,
                  ),
                if (_settings != null && _settings!.clockAlwaysVisible)
                  ListTile(
                    key: const Key('settings-clock-scale-tile'),
                    leading: const Icon(AppIcons.clock),
                    title: const Text('Clock size'),
                    subtitle: Text(
                      clockScaleLabel(_settings!.clockScale),
                      key: const Key('settings-clock-scale-value'),
                    ),
                    onTap: _cycleClockScale,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-epg-thumbnail-tile'),
                    leading: const Icon(AppIcons.epgThumbnail),
                    title: const Text('Live picture in the guide'),
                    subtitle: Text(
                      _settings!.epgThumbnail
                          ? 'On — it shrinks into the corner, and the guide costs more'
                          : 'Off — the picture leaves the screen while the guide is open',
                      key: const Key('settings-epg-thumbnail-value'),
                    ),
                    onTap: _toggleEpgThumbnail,
                  ),
                if (_settings != null)
                  ListTile(
                    key: const Key('settings-loudness-tile'),
                    leading: const Icon(AppIcons.volume),
                    title: const Text('Level the channels'),
                    subtitle: Text(
                      (_settings!.loudnessEnabled ?? AppConfig.loudnessEnabled) ? 'On' : 'Off',
                      key: const Key('settings-loudness-value'),
                    ),
                    onTap: _toggleLoudness,
                  ),
                if (_settings != null && (_settings!.loudnessEnabled ?? AppConfig.loudnessEnabled))
                  ListTile(
                    key: const Key('settings-loudness-target-tile'),
                    leading: const Icon(AppIcons.volume),
                    title: const Text('Leveling target'),
                    subtitle: Text(
                      loudnessTargetLabel(_settings!.loudnessTargetLufs ?? AppConfig.loudnessTargetLufs),
                      key: const Key('settings-loudness-target-value'),
                    ),
                    onTap: _cycleLoudnessTarget,
                  ),
                if (_settings != null && (_settings!.loudnessEnabled ?? AppConfig.loudnessEnabled))
                  ListTile(
                    key: const Key('settings-loudness-preamp-tile'),
                    leading: const Icon(AppIcons.volume),
                    title: const Text('Max boost'),
                    subtitle: Text(
                      loudnessMaxBoostLabel(_settings!.loudnessMaxBoostDb ?? AppConfig.loudnessMaxBoostDb),
                      key: const Key('settings-loudness-preamp-value'),
                    ),
                    onTap: _cycleLoudnessMaxBoost,
                  ),
                if (_settings != null && Platforms.current.isAndroid)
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
                ListTile(
                  key: const Key('settings-log-level-tile'),
                  leading: const Icon(AppIcons.logLevel),
                  title: const Text('Log level'),
                  subtitle: Text(logLevelLabel(Log.level, Log.configuredLevel), key: const Key('settings-log-level-value')),
                  onTap: _cycleLogLevel,
                ),
                ListTile(
                  key: const Key('settings-diagnostics-tile'),
                  leading: const Icon(AppIcons.diagnostics),
                  title: const Text('Diagnostics'),
                  subtitle: Text(
                    Platforms.current.isWeb || (Log.ring != null && Log.filePath == null)
                        ? 'Recent log in memory and log level'
                        : 'Log file location and a shareable log bundle',
                  ),
                  onTap: () {
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DiagnosticsPage()));
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
