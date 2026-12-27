// Settings -> Picture & overlays: everything that changes how the picture,
// the guide, the banner, the clock and the dimmer look. The keys and the
// on-screen values are the ones the old flat Settings screen used.
import 'dart:async';

import 'package:flutter/material.dart';

import '../channel_switch.dart';
import '../clock.dart';
import '../dimmer.dart';
import '../epg_thumbnail.dart';
import '../main.dart' show AppConfig;
import '../services/animation_settings.dart';
import '../ui/ui_scale.dart';
import '../widgets/app_icons.dart';
import '../widgets/channel_banner.dart';
import '../widgets/dimmer_level_dialog.dart';
import 'settings_common.dart';

class PictureSettingsPage extends StatefulWidget {
  const PictureSettingsPage({super.key});

  @override
  State<PictureSettingsPage> createState() => _PictureSettingsPageState();
}

class _PictureSettingsPageState extends State<PictureSettingsPage>
    with SettingsPageState {
  // Cycles Automatic, 85%, 100%, ... and applies the choice at once.
  void _cycleUiScale() {
    final settings = this.settings;
    if (settings == null) return;
    final next = nextUiScaleChoice(settings.uiScaleOverride);
    unawaited(
      settings.setUiScaleOverride(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
    UiScaleOverride.notifier.value = next;
  }

  // Select flips whether the live picture follows the guide into its corner
  // (off by default: the picture leaves the scene instead, which is cheaper on
  // a box).
  void _toggleEpgThumbnail() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.epgThumbnail;
    EpgThumbnailSetting.enabled.value = next;
    unawaited(
      settings.setEpgThumbnail(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  // Select flips the master animation switch and applies it at once.
  void _toggleAnimations() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.animationsAllowed;
    AnimationSettings.allAllowed.value = next;
    unawaited(
      settings.setAnimationsAllowed(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  // Select flips the guide's glide between two positions.
  void _toggleGuideScroll() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.guideScrollAnimation;
    AnimationSettings.guideScroll.value = next;
    unawaited(
      settings.setGuideScrollAnimation(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  // Select flips the channel-change fade (applies to the next change).
  void _toggleFadeChannelChange() {
    final settings = this.settings;
    if (settings == null) return;
    unawaited(
      settings.setFadeChannelChange(!settings.fadeChannelChange).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  void _cycleChannelBannerSeconds() {
    final settings = this.settings;
    if (settings == null) return;
    final current =
        settings.channelBannerSeconds ?? defaultChannelBannerSeconds;
    unawaited(
      settings.setChannelBannerSeconds(nextChannelBannerChoice(current)).then((
        _,
      ) {
        if (mounted) setState(() {});
      }),
    );
  }

  void _cycleChannelBannerCorner() {
    final settings = this.settings;
    if (settings == null) return;
    final current = BannerCorner.fromName(settings.channelBannerCorner);
    final next =
        BannerCorner.values[(current.index + 1) % BannerCorner.values.length];
    unawaited(
      settings.setChannelBannerCorner(next.name).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  // Opens the dim level dialog (six buttons) and saves the confirmed level.
  Future<void> _editDimLevel() async {
    final settings = this.settings;
    final keyBindings = this.keyBindings;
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

  void _toggleClock() {
    final settings = this.settings;
    if (settings == null) return;
    final next = !settings.clockAlwaysVisible;
    ClockOverlaySettings.alwaysVisible.value = next;
    unawaited(
      settings.setClockAlwaysVisible(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  void _cycleClockOpacity() {
    final settings = this.settings;
    if (settings == null) return;
    final next = nextClockOpacityChoice(settings.clockOpacityPct);
    ClockOverlaySettings.opacityPct.value = next;
    unawaited(
      settings.setClockOpacityPct(next).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  void _cycleClockScale() {
    final settings = this.settings;
    if (settings == null) return;
    final next = nextClockScaleChoice(settings.clockScale);
    ClockOverlaySettings.scale.value = next;
    unawaited(
      settings.setClockScale(next).then((_) {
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
          key: const Key('settings-ui-scale-tile'),
          autofocus: true,
          leading: const Icon(AppIcons.interfaceSize),
          title: const Text('Interface size'),
          subtitle: Text(
            uiScaleLabel(settings.uiScaleOverride),
            key: const Key('settings-ui-scale-value'),
          ),
          onTap: _cycleUiScale,
        ),
        ListTile(
          key: const Key('settings-epg-thumbnail-tile'),
          leading: const Icon(AppIcons.epgThumbnail),
          title: const Text('Live picture in the guide'),
          subtitle: Text(
            settings.epgThumbnail
                ? 'On — it shrinks into the corner, and the guide costs more'
                : 'Off — the picture leaves the screen while the guide is open',
            key: const Key('settings-epg-thumbnail-value'),
          ),
          onTap: _toggleEpgThumbnail,
        ),
        ListTile(
          key: const Key('settings-animations-tile'),
          leading: const Icon(AppIcons.animations),
          title: const Text('Animations'),
          subtitle: Text(
            settings.animationsAllowed ? 'On' : 'Off',
            key: const Key('settings-animations-value'),
          ),
          onTap: _toggleAnimations,
        ),
        ListTile(
          key: const Key('settings-guide-scroll-tile'),
          leading: const Icon(AppIcons.guideScroll),
          title: const Text('Guide scrolls smoothly'),
          subtitle: Text(
            !settings.animationsAllowed
                ? 'Off (animations are off)'
                : settings.guideScrollAnimation
                ? 'On'
                : 'Off',
            key: const Key('settings-guide-scroll-value'),
          ),
          onTap: settings.animationsAllowed ? _toggleGuideScroll : null,
        ),
        ListTile(
          key: const Key('settings-fade-change-tile'),
          leading: const Icon(AppIcons.cutChange),
          title: const Text('Fade between channels'),
          subtitle: Text(
            settings.fadeChannelChange
                ? 'On — the old picture fades into the new one over 800 ms. Applies to the next change.'
                : 'Off — a channel change cuts straight to the new picture',
            key: const Key('settings-fade-change-value'),
          ),
          onTap: _toggleFadeChannelChange,
        ),
        ListTile(
          key: const Key('settings-banner-time-tile'),
          leading: const Icon(AppIcons.bannerTime),
          title: const Text('Channel banner time'),
          subtitle: Text(
            channelBannerLabel(
              settings.channelBannerSeconds ?? defaultChannelBannerSeconds,
            ),
            key: const Key('settings-banner-time-value'),
          ),
          onTap: _cycleChannelBannerSeconds,
        ),
        ListTile(
          key: const Key('settings-banner-corner-tile'),
          leading: const Icon(AppIcons.bannerCorner),
          title: const Text('Channel banner corner'),
          subtitle: Text(
            BannerCorner.fromName(settings.channelBannerCorner).label,
            key: const Key('settings-banner-corner-value'),
          ),
          onTap: _cycleChannelBannerCorner,
        ),
        ListTile(
          key: const Key('settings-dim-level-tile'),
          leading: const Icon(AppIcons.dimmer),
          title: const Text('Dim level'),
          subtitle: Text(
            dimLevelLabel(AppConfig.configuredDimLevel(settings)),
            key: const Key('settings-dim-level-value'),
          ),
          onTap: _editDimLevel,
        ),
        ListTile(
          key: const Key('settings-clock-tile'),
          leading: const Icon(AppIcons.clock),
          title: const Text('Always show the clock'),
          subtitle: Text(
            settings.clockAlwaysVisible ? 'On' : 'Off',
            key: const Key('settings-clock-value'),
          ),
          onTap: _toggleClock,
        ),
        // The two looks only matter while the clock is on: no rows when it is
        // off, so Settings does not offer knobs for something never drawn.
        if (settings.clockAlwaysVisible)
          ListTile(
            key: const Key('settings-clock-opacity-tile'),
            leading: const Icon(AppIcons.clock),
            title: const Text('Clock opacity'),
            subtitle: Text(
              clockOpacityLabel(settings.clockOpacityPct),
              key: const Key('settings-clock-opacity-value'),
            ),
            onTap: _cycleClockOpacity,
          ),
        if (settings.clockAlwaysVisible)
          ListTile(
            key: const Key('settings-clock-scale-tile'),
            leading: const Icon(AppIcons.clock),
            title: const Text('Clock size'),
            subtitle: Text(
              clockScaleLabel(settings.clockScale),
              key: const Key('settings-clock-scale-value'),
            ),
            onTap: _cycleClockScale,
          ),
      ]);
    }
    return SettingsScaffold(
      pageKey: 'settings-picture-page',
      title: 'Picture & overlays',
      keyBindings: keyBindings,
      children: rows,
    );
  }
}
