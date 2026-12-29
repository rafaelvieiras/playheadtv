// The quiet OSD of the phone-web variant E: live/quality pills at the top and
// the channel identity at the bottom, toggled by tapping the picture. The
// detailed controls live in the action row right under the picture and in the
// agenda card, so the picture stays readable.
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../playhead_api.dart';
import '../services/timeshift.dart';
import '../services/animation_settings.dart';
import '../ui/phone_theme.dart';
import '../video/video_engine.dart';
import '../widgets/app_icons.dart';
import '../widgets/channel_logo.dart';
import 'phone_components.dart';

String? phoneQualityLabelFor({required int width, required int height}) {
  if (width <= 0 && height <= 0) return null;
  // A 2.39:1 film in a 1080p frame reports 1920x816; the label names the
  // frame (the thing the viewer recognizes), not the letterboxed content
  // height.
  if (width >= 3840 || height >= 2160) return '4K';
  if (width >= 1920 || height >= 1080) return 'HD · 1080p';
  if (width >= 1280 || height >= 720) return 'HD · 720p';
  if (width > 0) return '${width}p';
  return '${height}p';
}

String? phoneQualityLabel(VideoPlayback? controller) {
  final tracks = controller == null ? null : effectiveTracksOf(controller);
  final video = tracks != null && tracks.video.isNotEmpty
      ? tracks.video.first
      : null;
  var width = video?.width ?? 0;
  var height = video?.height ?? 0;
  if (width <= 0 || height <= 0) {
    final size = controller?.state.size;
    if (size != null) {
      if (width <= 0) width = size.width.round();
      if (height <= 0) height = size.height.round();
    }
  }
  return phoneQualityLabelFor(width: width, height: height);
}

class PhoneVideoOsd extends StatelessWidget {
  final PlayheadChannel? channel;
  final VideoPlayback? controller;
  final ValueListenable<bool> visible;
  final ValueListenable<TimeshiftState>? timeshift;

  const PhoneVideoOsd({
    super.key,
    required this.channel,
    required this.controller,
    required this.visible,
    this.timeshift,
  });

  @override
  Widget build(BuildContext context) {
    final ch = channel;
    if (ch == null) return const SizedBox.shrink();
    final quality = phoneQualityLabel(controller);
    final scale = PhoneGeometryScale.of(context);
    final channelLogo = channelLogoNode(
      ch,
      height: 20 * scale,
      maxWidth: 72 * scale,
      imageKey: const Key('phone-video-channel-logo'),
    );
    final duration = AnimationSettings.allAllowed.value
        ? const Duration(milliseconds: 220)
        : Duration.zero;
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: 12,
            right: 12,
            top: 12,
            child: Row(
              children: [
                _LivePill(timeshift: timeshift),
                const Spacer(),
                if (quality != null)
                  Container(
                    key: const Key('phone-quality-pill'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x8504060C),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: const Color(0x29FFFFFF)),
                    ),
                    child: Text(
                      quality,
                      style: TextStyle(
                        color: const Color(0xEBFFFFFF),
                        fontSize: phoneFont(
                          9.5,
                          PhoneGeometryScale.of(context),
                          min: 10.5,
                        ),
                        fontWeight: FontWeight.w700,
                        height: 1,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: visible,
            builder: (context, shown, _) => Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: AnimatedOpacity(
                    opacity: shown ? 1 : 0,
                    duration: duration,
                    child: Container(
                      key: const Key('phone-video-osd'),
                      padding: const EdgeInsets.fromLTRB(13, 46, 13, 12),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x0002040A), Color(0xEB02040A)],
                          stops: [0, 0.68],
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            key: const Key('phone-video-channel-number'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: PhoneColors.accent,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '${ch.number}',
                              style: TextStyle(
                                color: PhoneColors.onPrimary,
                                fontSize: phoneFont(
                                  10.5,
                                  PhoneGeometryScale.of(context),
                                  min: 11,
                                ),
                                fontWeight: FontWeight.w800,
                                height: 1,
                              ),
                            ),
                          ),
                          const SizedBox(width: 7),
                          if (channelLogo != null) ...[
                            channelLogo,
                            const SizedBox(width: 7),
                          ],
                          Expanded(
                            child: Text(
                              ch.name,
                              key: const Key('phone-video-channel-name'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: const Color(0xD6FFFFFF),
                                fontSize: phoneFont(
                                  11.5,
                                  PhoneGeometryScale.of(context),
                                ),
                                fontWeight: FontWeight.w700,
                                height: 1.1,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 10,
                  bottom: 10,
                  child: AnimatedOpacity(
                    opacity: shown ? 0 : 1,
                    duration: duration,
                    child: Container(
                      key: const Key('phone-osd-hint'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x9E04060C),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: const Color(0x29FFFFFF)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            AppIcons.sliders,
                            size: 14,
                            color: const Color(0xE6FFFFFF),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            'Controls',
                            style: TextStyle(
                              color: const Color(0xE6FFFFFF),
                              fontSize: phoneFont(
                                10,
                                PhoneGeometryScale.of(context),
                                min: 10.5,
                              ),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}


class _LivePill extends StatelessWidget {
  final ValueListenable<TimeshiftState>? timeshift;

  const _LivePill({this.timeshift});

  @override
  Widget build(BuildContext context) {
    final listenable = timeshift;
    if (listenable == null) return _pill(context, TimeshiftState.live);
    return ValueListenableBuilder<TimeshiftState>(
      valueListenable: listenable,
      builder: (context, state, _) => _pill(context, state),
    );
  }

  Widget _pill(BuildContext context, TimeshiftState state) {
    final offLive = state.isOffLive;
    final label = timeshiftShortLabel(state, DateTime.now().toUtc());
    return Container(
      key: const Key('phone-live-pill'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: offLive ? PhoneColors.warnPillBg : PhoneColors.livePillBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: offLive ? PhoneColors.warnPillLine : PhoneColors.livePillLine,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(
              color: offLive ? PhoneColors.warn : PhoneColors.danger,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            key: const Key('phone-live-pill-text'),
            style: TextStyle(
              color: offLive ? PhoneColors.warnText : PhoneColors.liveText,
              fontSize: phoneFont(
                9.5,
                PhoneGeometryScale.of(context),
                min: 10.5,
              ),
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}
