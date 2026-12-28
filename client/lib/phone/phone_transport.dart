// Compact transport bar under the phone picture. Shared by web and native
// mobile: play/pause, previous/next program, rewind and fast-forward, plus the
// Back to Live action while the viewer is off the live timeline.
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../services/timeshift.dart';
import '../ui/phone_theme.dart';
import '../widgets/app_icons.dart';
import 'phone_components.dart';

class PhoneTransportBar extends StatelessWidget {
  final ValueListenable<TimeshiftState> timeshift;
  final VoidCallback onPreviousProgram;
  final VoidCallback onRewind;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onFastForward;
  final VoidCallback onNextProgram;
  final VoidCallback onGoLive;

  const PhoneTransportBar({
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
  Widget build(BuildContext context) {
    final s = PhoneGeometryScale.of(context);
    return ValueListenableBuilder<TimeshiftState>(
      valueListenable: timeshift,
      builder: (context, state, _) {
        final offLive = state.isOffLive;
        return Row(
          children: [
            _TransportButton(
              buttonKey: const Key('phone-transport-previous'),
              icon: AppIcons.skipPrevious,
              label: 'Previous program',
              onTap: onPreviousProgram,
            ),
            SizedBox(width: 4 * s),
            _TransportButton(
              buttonKey: const Key('phone-transport-rewind'),
              icon: AppIcons.rewind,
              label: 'Rewind ${timeshiftSeekStep.inSeconds} seconds',
              onTap: onRewind,
            ),
            SizedBox(width: 4 * s),
            _TransportButton(
              buttonKey: const Key('phone-transport-play-pause'),
              icon: state.paused ? AppIcons.play : AppIcons.pause,
              label: state.paused ? 'Play' : 'Pause',
              primary: true,
              onTap: onTogglePlayPause,
            ),
            SizedBox(width: 4 * s),
            _TransportButton(
              buttonKey: const Key('phone-transport-forward'),
              icon: AppIcons.fastForward,
              label: 'Fast-forward ${timeshiftSeekStep.inSeconds} seconds',
              onTap: onFastForward,
            ),
            SizedBox(width: 4 * s),
            _TransportButton(
              buttonKey: const Key('phone-transport-next'),
              icon: AppIcons.skipNext,
              label: 'Next program',
              onTap: onNextProgram,
            ),
            if (offLive) ...[
              SizedBox(width: 8 * s),
              Expanded(
                child: _GoLiveButton(
                  timeshift: timeshift,
                  onTap: onGoLive,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _TransportButton extends StatelessWidget {
  final Key buttonKey;
  final IconData icon;
  final String label;
  final bool primary;
  final VoidCallback onTap;

  const _TransportButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    this.primary = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = PhoneGeometryScale.of(context);
    final bg = primary ? PhoneColors.primary : PhoneColors.surface;
    final fg = primary ? PhoneColors.onPrimary : PhoneColors.accent;
    final border = primary ? Colors.transparent : PhoneColors.line;
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12 * s),
          side: BorderSide(color: border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: buttonKey,
          onTap: onTap,
          child: SizedBox(
            width: math.max(44, 44 * s),
            height: math.max(48, 48 * s),
            child: Icon(icon, size: 20 * s, color: fg),
          ),
        ),
      ),
    );
  }
}

class _GoLiveButton extends StatelessWidget {
  final ValueListenable<TimeshiftState> timeshift;
  final VoidCallback onTap;

  const _GoLiveButton({required this.timeshift, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final s = PhoneGeometryScale.of(context);
    return Material(
      color: PhoneColors.warnPillBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12 * s),
        side: const BorderSide(color: PhoneColors.warnPillLine),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const Key('phone-go-live'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: math.max(48, 48 * s)),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 9 * s),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  AppIcons.goLive,
                  size: 17 * s,
                  color: PhoneColors.warnText,
                ),
                SizedBox(width: 5 * s),
                Flexible(
                  child: Text(
                    'Go live',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: PhoneColors.warnText,
                      fontSize: phoneFont(11, s),
                      fontWeight: FontWeight.w800,
                      height: 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
