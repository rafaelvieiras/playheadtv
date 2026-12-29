// Quiet video OSD of the desktop-web layout: live/off-live and quality pills
// at the top, channel identity and programme title at the bottom. Transport
// and actions live below the video card, not inside this overlay.
import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../phone/phone_player_osd.dart' show phoneQualityLabel;
import '../playhead_api.dart';
import '../services/animation_settings.dart';
import '../services/timeshift.dart';
import '../ui/desktop_web_theme.dart';
import '../ui/ui_scale.dart';
import '../video/video_engine.dart';
import '../widgets/channel_logo.dart';

class DesktopWebVideoOsd extends StatelessWidget {
  final PlayheadChannel? channel;
  final String? programTitle;
  final VideoPlayback? controller;
  final ValueListenable<bool> visible;
  final ValueListenable<TimeshiftState>? timeshift;

  const DesktopWebVideoOsd({
    super.key,
    required this.channel,
    required this.programTitle,
    required this.controller,
    required this.visible,
    this.timeshift,
  });

  @override
  Widget build(BuildContext context) {
    final ch = channel;
    if (ch == null) return const SizedBox.shrink();
    final s = UiScale.of(context);
    final quality = phoneQualityLabel(controller);
    final channelLogo = channelLogoNode(
      ch,
      height: 22 * s,
      maxWidth: 120 * s,
      imageKey: const Key('desktop-video-channel-logo'),
    );
    final duration = AnimationSettings.allAllowed.value
        ? const Duration(milliseconds: 200)
        : Duration.zero;
    return IgnorePointer(
      child: ValueListenableBuilder<bool>(
        valueListenable: visible,
        builder: (context, shown, _) => AnimatedOpacity(
          key: const Key('desktop-video-osd-fade'),
          opacity: shown ? 1 : 0,
          duration: duration,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                left: 12 * s,
                right: 12 * s,
                top: 12 * s,
                child: Row(
                  children: [
                    _DesktopLivePill(timeshift: timeshift),
                    const Spacer(),
                    if (quality != null)
                      Container(
                        key: const Key('desktop-quality-pill'),
                        padding: EdgeInsets.symmetric(
                          horizontal: 8 * s,
                          vertical: 5 * s,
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
                            fontSize: desktopFont(10, s, min: 10.5),
                            fontWeight: FontWeight.w700,
                            height: 1,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  key: const Key('desktop-video-osd'),
                  padding: EdgeInsets.fromLTRB(14 * s, 44 * s, 14 * s, 13 * s),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x0002040A), Color(0xEB02040A)],
                      stops: [0, 0.68],
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Container(
                            key: const Key('desktop-video-channel-number'),
                            padding: EdgeInsets.symmetric(
                              horizontal: 7 * s,
                              vertical: 3 * s,
                            ),
                            decoration: BoxDecoration(
                              color: AdminColors.accent,
                              borderRadius: BorderRadius.circular(6 * s),
                            ),
                            child: Text(
                              '${ch.number}',
                              style: TextStyle(
                                color: AdminColors.onPrimary,
                                fontSize: desktopFont(10.5, s, min: 11),
                                fontWeight: FontWeight.w800,
                                height: 1,
                              ),
                            ),
                          ),
                          SizedBox(width: 8 * s),
                          if (channelLogo != null) ...[
                            channelLogo,
                            SizedBox(width: 8 * s),
                          ],
                          Expanded(
                            child: Text(
                              ch.name,
                              key: const Key('desktop-video-channel-name'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: const Color(0xE6FFFFFF),
                                fontSize: desktopFont(11.5, s),
                                fontWeight: FontWeight.w700,
                                height: 1.1,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (programTitle != null && programTitle!.isNotEmpty) ...[
                        SizedBox(height: 5 * s),
                        Text(
                          programTitle!,
                          key: const Key('desktop-video-program-title'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: const Color(0xFFFAFCFF),
                            fontSize: desktopFont(15, s),
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                            height: 1.15,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopLivePill extends StatefulWidget {
  final ValueListenable<TimeshiftState>? timeshift;

  const _DesktopLivePill({this.timeshift});

  @override
  State<_DesktopLivePill> createState() => _DesktopLivePillState();
}

class _DesktopLivePillState extends State<_DesktopLivePill> {
  late TimeshiftState _state = widget.timeshift?.value ?? TimeshiftState.live;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    widget.timeshift?.addListener(_onChanged);
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant _DesktopLivePill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.timeshift != widget.timeshift) {
      oldWidget.timeshift?.removeListener(_onChanged);
      widget.timeshift?.addListener(_onChanged);
      _state = widget.timeshift?.value ?? TimeshiftState.live;
      _syncTimer();
    }
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() => _state = widget.timeshift?.value ?? TimeshiftState.live);
    _syncTimer();
  }

  void _syncTimer() {
    if (_state.isOffLive) {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    widget.timeshift?.removeListener(_onChanged);
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = UiScale.of(context);
    final offLive = _state.isOffLive;
    final label = timeshiftShortLabel(_state, DateTime.now().toUtc());
    return Container(
      key: const Key('desktop-live-pill'),
      padding: EdgeInsets.symmetric(horizontal: 9 * s, vertical: 5 * s),
      decoration: BoxDecoration(
        color: offLive ? AdminColors.warnPillBg : AdminColors.livePillBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: offLive ? AdminColors.warnPillLine : AdminColors.livePillLine,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5 * s,
            height: 5 * s,
            decoration: BoxDecoration(
              color: offLive ? AdminColors.warn : AdminColors.danger,
              shape: BoxShape.circle,
            ),
          ),
          SizedBox(width: 5 * s),
          Text(
            label,
            key: const Key('desktop-live-pill-text'),
            style: TextStyle(
              color: offLive ? AdminColors.warnText : AdminColors.liveText,
              fontSize: desktopFont(10, s, min: 10.5),
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              height: 1,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
