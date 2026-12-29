// Transport bar under the desktop-web picture card: previous/next programme,
// 10 s rewind/fast-forward, play/pause and Back to Live while off the live
// timeline.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../services/timeshift.dart';
import '../ui/desktop_web_theme.dart';
import '../ui/ui_scale.dart';
import '../widgets/app_icons.dart';
import 'desktop_web_components.dart';

class DesktopWebTransportBar extends StatefulWidget {
  final ValueListenable<TimeshiftState> timeshift;
  final VoidCallback onPreviousProgram;
  final VoidCallback onRewind;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onFastForward;
  final VoidCallback onNextProgram;
  final VoidCallback onGoLive;

  const DesktopWebTransportBar({
    super.key,
    required this.timeshift,
    required this.onPreviousProgram,
    required this.onRewind,
    required this.onTogglePlayPause,
    required this.onFastForward,
    required this.onNextProgram,
    required this.onGoLive,
  });

  @override
  State<DesktopWebTransportBar> createState() => _DesktopWebTransportBarState();
}

class _DesktopWebTransportBarState extends State<DesktopWebTransportBar> {
  late TimeshiftState _state = widget.timeshift.value;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    widget.timeshift.addListener(_onChanged);
    _handleTimer();
  }

  @override
  void didUpdateWidget(covariant DesktopWebTransportBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.timeshift != widget.timeshift) {
      oldWidget.timeshift.removeListener(_onChanged);
      widget.timeshift.addListener(_onChanged);
      _state = widget.timeshift.value;
      _handleTimer();
    }
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() => _state = widget.timeshift.value);
    _handleTimer();
  }

  void _handleTimer() {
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
    widget.timeshift.removeListener(_onChanged);
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = UiScale.of(context);
    final offLive = _state.isOffLive;
    final status = timeshiftStatusLabel(_state, DateTime.now().toUtc());
    return Container(
      key: const Key('desktop-transport'),
      padding: EdgeInsets.symmetric(horizontal: 8 * s, vertical: 4 * s),
      decoration: BoxDecoration(
        color: AdminColors.surface,
        borderRadius: BorderRadius.circular(12 * s),
        border: Border.all(color: AdminColors.line),
      ),
      child: Row(
        children: [
          _TransportButton(
            key: const Key('desktop-transport-previous'),
            icon: AppIcons.skipPrevious,
            label: 'Previous program',
            onTap: widget.onPreviousProgram,
          ),
          SizedBox(width: 6 * s),
          _TransportButton(
            key: const Key('desktop-transport-rewind'),
            icon: AppIcons.rewind,
            label: 'Rewind ${timeshiftSeekStep.inSeconds} seconds',
            onTap: widget.onRewind,
          ),
          SizedBox(width: 6 * s),
          _TransportButton(
            key: const Key('desktop-transport-play-pause'),
            icon: _state.paused ? AppIcons.play : AppIcons.pause,
            label: _state.paused ? 'Play' : 'Pause',
            primary: true,
            size: 40,
            onTap: widget.onTogglePlayPause,
          ),
          SizedBox(width: 6 * s),
          _TransportButton(
            key: const Key('desktop-transport-forward'),
            icon: AppIcons.fastForward,
            label: 'Fast-forward ${timeshiftSeekStep.inSeconds} seconds',
            onTap: widget.onFastForward,
          ),
          SizedBox(width: 6 * s),
          _TransportButton(
            key: const Key('desktop-transport-next'),
            icon: AppIcons.skipNext,
            label: 'Next program',
            onTap: widget.onNextProgram,
          ),
          if (offLive) ...[
            SizedBox(width: 8 * s),
            Expanded(
              child: Text(
                status,
                key: const Key('desktop-timeshift-status'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: AdminColors.warnText,
                  fontSize: desktopFont(11, s),
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.2,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            SizedBox(width: 8 * s),
            _GoLiveButton(onTap: widget.onGoLive),
          ] else
            const Spacer(),
        ],
      ),
    );
  }
}

class _TransportButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;
  final double size;

  const _TransportButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
    this.size = 36,
  });

  @override
  Widget build(BuildContext context) {
    final s = UiScale.of(context);
    final side = math.max(size, size * s);
    return DesktopPressable(
      onTap: onTap,
      primary: primary,
      tooltip: label,
      semanticLabel: label,
      borderRadius: BorderRadius.circular(10 * s),
      constraints: BoxConstraints(minWidth: side, minHeight: side),
      child: SizedBox(
        width: side,
        height: side,
        child: Icon(
          icon,
          size: math.max(16, (primary ? 19 : 18) * s),
          color: primary ? AdminColors.onPrimary : AdminColors.accent,
        ),
      ),
    );
  }
}

class _GoLiveButton extends StatelessWidget {
  final VoidCallback onTap;

  const _GoLiveButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final s = UiScale.of(context);
    return DesktopPressable(
      key: const Key('desktop-go-live'),
      onTap: onTap,
      tooltip: 'Back to live',
      semanticLabel: 'Go live',
      borderRadius: BorderRadius.circular(10 * s),
      color: AdminColors.warnPillBg,
      borderColor: AdminColors.warnPillLine,
      constraints: BoxConstraints(minHeight: math.max(36, 36 * s)),
      padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 7 * s),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(AppIcons.goLive, size: 15 * s, color: AdminColors.warnText),
          SizedBox(width: 5 * s),
          Text(
            'Go live',
            style: TextStyle(
              color: AdminColors.warnText,
              fontSize: desktopFont(11, s),
              fontWeight: FontWeight.w800,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}
