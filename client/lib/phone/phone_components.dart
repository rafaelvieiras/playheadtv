// Building blocks of the phone-web redesign (variant E, "Guide first"). They
// draw the admin palette and Geist type, are touch-first and carry no playback
// state: the player page owns everything that plays.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../platform/platform.dart';
import '../ui/phone_layout.dart';
import '../ui/phone_theme.dart';
import '../ui/ui_scale.dart';
import '../widgets/app_icons.dart';

double phoneFont(double base, double scale, {double min = 12}) =>
    math.max(min, base * scale);

class PhoneBackdrop extends StatelessWidget {
  const PhoneBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.sizeOf(context).shortestSide / 420;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.24),
          radius: 0.9,
          colors: [Color(0x1A9FD0E6), Color(0x0003080F)],
          stops: [0, 0.63],
        ),
      ),
      child: CustomPaint(
        painter: _CrtRingsPainter(ringStep: math.max(32, 46 * scale)),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _CrtRingsPainter extends CustomPainter {
  final double ringStep;
  const _CrtRingsPainter({required this.ringStep});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || ringStep <= 0) return;
    final center = Offset(size.width * 0.5, size.height * 0.38);
    final maxRadius = math.sqrt(
      center.dx * center.dx +
          center.dy * center.dy +
          (size.width * size.width + size.height * size.height) * 0.25,
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0x14D6EAF5);
    for (var r = ringStep; r <= maxRadius; r += ringStep) {
      canvas.drawCircle(center, r, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CrtRingsPainter old) =>
      old.ringStep != ringStep;
}

String phoneClockLabel(DateTime dt) {
  final l = dt.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

/// Local time pill for the top bar. Rebuilds once a minute.
class PhoneClock extends StatefulWidget {
  final DateTime Function() now;
  const PhoneClock({super.key, this.now = DateTime.now});

  @override
  State<PhoneClock> createState() => _PhoneClockState();
}

class _PhoneClockState extends State<PhoneClock> {
  late String _label = phoneClockLabel(widget.now());
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = phoneClockLabel(widget.now());
      if (next == _label) return;
      setState(() => _label = next);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = PhoneGeometryScale.of(context);
    return Container(
      key: const Key('phone-clock'),
      padding: EdgeInsets.symmetric(
        horizontal: 10 * scale,
        vertical: 6 * scale,
      ),
      decoration: BoxDecoration(
        color: const Color(0x0F9FD0E6),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: PhoneColors.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(AppIcons.clock, size: 16 * scale, color: PhoneColors.text),
          SizedBox(width: 5 * scale),
          Text(
            _label,
            style: TextStyle(
              color: PhoneColors.text,
              fontSize: phoneFont(12, scale),
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// The phone scale in force (the shared interface-size factor).
abstract final class PhoneGeometryScale {
  static double of(BuildContext context) => UiScale.of(context);
}

class PhoneTopBar extends StatelessWidget {
  final PhoneGeometry geometry;
  final VoidCallback onSettings;
  final DateTime Function() now;

  const PhoneTopBar({
    super.key,
    required this.geometry,
    required this.onSettings,
    this.now = DateTime.now,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    return SizedBox(
      key: const Key('phone-topbar'),
      height: geometry.topBarHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: geometry.horizontalPadding),
        child: Row(
          children: [
            Image.asset(
              'assets/phone/brand-mark.png',
              key: const Key('phone-brand-mark'),
              height: math.max(28, 32 * s),
              filterQuality: FilterQuality.medium,
            ),
            SizedBox(width: 9 * s),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Playhead TV',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: PhoneColors.text,
                      fontSize: phoneFont(12.5, s),
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      height: 1.0,
                    ),
                  ),
                  SizedBox(height: 3 * s),
                  Text(
                    Platforms.current.isWeb ? 'WEB' : 'APP',
                    style: TextStyle(
                      color: PhoneColors.muted,
                      fontSize: phoneFont(10, s, min: 10.5),
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.6,
                      height: 1.0,
                    ),
                  ),
                ],
              ),
            ),
            PhoneClock(now: now),
            SizedBox(width: 8 * s),
            _PhoneIconButton(
              key: const Key('phone-settings-button'),
              icon: AppIcons.settings,
              label: 'Settings',
              onTap: onSettings,
            ),
          ],
        ),
      ),
    );
  }
}

class _PhoneIconButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _PhoneIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = PhoneGeometryScale.of(context);
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: const Color(0x0F9FD0E6),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(13 * s),
          side: const BorderSide(color: PhoneColors.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: math.max(44, 42 * s),
            height: math.max(44, 42 * s),
            child: Icon(icon, color: PhoneColors.text, size: 20 * s),
          ),
        ),
      ),
    );
  }
}

class PhoneScreenHeader extends StatelessWidget {
  final PhoneGeometry geometry;
  final String title;
  final String subtitle;
  final String? badge;
  final IconData? badgeIcon;
  final VoidCallback onBack;

  const PhoneScreenHeader({
    super.key,
    required this.geometry,
    required this.title,
    required this.subtitle,
    required this.onBack,
    this.badge,
    this.badgeIcon,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    return SizedBox(
      height: geometry.topBarHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: geometry.horizontalPadding),
        child: Row(
          children: [
            Semantics(
              button: true,
              label: 'Back to player',
              child: Material(
                color: PhoneColors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(13 * s),
                  side: const BorderSide(color: PhoneColors.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const Key('phone-header-back'),
                  onTap: onBack,
                  child: SizedBox(
                    width: math.max(44, 42 * s),
                    height: math.max(44, 42 * s),
                    child: Icon(
                      AppIcons.chevronLeft,
                      color: PhoneColors.text,
                      size: 22 * s,
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(width: 10 * s),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: PhoneColors.text,
                      fontSize: phoneFont(20, s, min: 18),
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      height: 1.05,
                    ),
                  ),
                  SizedBox(height: 3 * s),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: PhoneColors.muted,
                      fontSize: phoneFont(11.5, s),
                    ),
                  ),
                ],
              ),
            ),
            if (badge != null) ...[
              SizedBox(width: 8 * s),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 9 * s,
                  vertical: 6 * s,
                ),
                decoration: BoxDecoration(
                  color: const Color(0x0F9FD0E6),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: PhoneColors.line),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (badgeIcon != null) ...[
                      Icon(badgeIcon!, size: 14 * s, color: PhoneColors.muted),
                      SizedBox(width: 4 * s),
                    ],
                    Text(
                      badge!,
                      style: TextStyle(
                        color: PhoneColors.muted,
                        fontSize: phoneFont(11, s, min: 11),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TabSpec {
  final int index;
  final String keyName;
  final IconData icon;
  final String label;
  const _TabSpec(this.index, this.keyName, this.icon, this.label);
}

const _tabs = [
  _TabSpec(0, 'tv', AppIcons.tv, 'TV'),
  _TabSpec(1, 'guide', AppIcons.guide, 'Guide'),
  _TabSpec(2, 'channels', AppIcons.channels, 'Channels'),
  _TabSpec(3, 'settings', AppIcons.settings, 'Settings'),
];

class PhoneTabBar extends StatelessWidget {
  final PhoneGeometry geometry;
  final int active;
  final ValueChanged<int> onSelect;

  const PhoneTabBar({
    super.key,
    required this.geometry,
    required this.active,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    final barHeight = math.max(0.0, geometry.tabBarHeight - geometry.bottomInset);
    return Container(
      key: const Key('phone-tab-bar'),
      decoration: const BoxDecoration(
        color: Color(0xF2050B14),
        border: Border(top: BorderSide(color: PhoneColors.line)),
      ),
      padding: EdgeInsets.only(bottom: geometry.bottomInset),
      child: SizedBox(
        height: barHeight,
        child: Row(
          children: [
            for (final tab in _tabs)
              Expanded(
                child: Semantics(
                  button: true,
                  selected: active == tab.index,
                  label: tab.label,
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      key: Key('phone-tab-${tab.keyName}'),
                      onTap: () => onSelect(tab.index),
                      borderRadius: BorderRadius.circular(13 * s),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            tab.icon,
                            size: 21 * s,
                            color: active == tab.index
                                ? PhoneColors.accent
                                : PhoneColors.muted,
                          ),
                          SizedBox(height: 3 * s),
                          Text(
                            tab.label,
                            style: TextStyle(
                              color: active == tab.index
                                  ? PhoneColors.accent
                                  : PhoneColors.muted,
                              fontSize: phoneFont(10.5, s, min: 11),
                              fontWeight: FontWeight.w700,
                              height: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class PhoneActionButton extends StatelessWidget {
  final Key? buttonKey;
  final IconData icon;
  final String label;
  final bool primary;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const PhoneActionButton({
    super.key,
    this.buttonKey,
    required this.icon,
    required this.label,
    this.primary = false,
    this.active = false,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final s = PhoneGeometryScale.of(context);
    final bg = primary
        ? PhoneColors.primary
        : active
        ? PhoneColors.surface2
        : PhoneColors.surface;
    final fg = primary ? PhoneColors.onPrimary : PhoneColors.text;
    final iconColor = primary ? PhoneColors.onPrimary : PhoneColors.accent;
    final border = primary
        ? Colors.transparent
        : active
        ? PhoneColors.accent
        : PhoneColors.line;
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(13 * s),
          side: BorderSide(color: border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: buttonKey,
          onTap: onTap,
          onLongPress: onLongPress,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: math.max(48, 46 * s)),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 12 * s,
                vertical: 9 * s,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18 * s, color: iconColor),
                  SizedBox(width: 6 * s),
                  Text(
                    label,
                    style: TextStyle(
                      color: fg,
                      fontSize: phoneFont(11.5, s),
                      fontWeight: FontWeight.w700,
                      height: 1,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PhoneChip extends StatelessWidget {
  final String? leading;
  final IconData? icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;

  const PhoneChip({
    super.key,
    this.leading,
    this.icon,
    required this.label,
    this.active = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = PhoneGeometryScale.of(context);
    final fg = active ? PhoneColors.onPrimary : PhoneColors.muted;
    final content = Container(
      constraints: BoxConstraints(minHeight: onTap == null ? 36 : 44),
      padding: EdgeInsets.symmetric(horizontal: 12 * s, vertical: 8 * s),
      decoration: BoxDecoration(
        color: active ? PhoneColors.primary : PhoneColors.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: active ? Colors.transparent : PhoneColors.line,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: 16 * s,
              color: active ? PhoneColors.onPrimary : PhoneColors.accent,
            ),
            SizedBox(width: 6 * s),
          ],
          if (leading != null) ...[
            Text(
              leading!,
              style: TextStyle(
                color: active ? fg : PhoneColors.text,
                fontSize: phoneFont(11.5, s),
                fontWeight: FontWeight.w800,
              ),
            ),
            SizedBox(width: 5 * s),
          ],
          Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: phoneFont(11.5, s),
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: content,
      ),
    );
  }
}

class PhoneProgressBar extends StatelessWidget {
  final double value;
  final double height;
  const PhoneProgressBar({super.key, required this.value, this.height = 3});

  @override
  Widget build(BuildContext context) {
    final v = value.isFinite ? value.clamp(0.0, 1.0).toDouble() : 0.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: PhoneColors.line),
            Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: v,
                heightFactor: 1,
                child: const ColoredBox(color: PhoneColors.accent),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class PhoneChannelBadge extends StatelessWidget {
  final String text;
  final double? width;
  final double? height;
  final bool active;
  const PhoneChannelBadge({
    super.key,
    required this.text,
    this.width,
    this.height,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final s = PhoneGeometryScale.of(context);
    return Container(
      width: width ?? 38 * s,
      height: height ?? 28 * s,
      alignment: Alignment.center,
      padding: EdgeInsets.symmetric(horizontal: 5 * s),
      decoration: BoxDecoration(
        color: active ? PhoneColors.accent : PhoneColors.surface2,
        borderRadius: BorderRadius.circular(8 * s),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: active ? PhoneColors.onPrimary : PhoneColors.primary,
          fontSize: phoneFont(11.5, s),
          fontWeight: FontWeight.w800,
          letterSpacing: -0.2,
        ),
      ),
    );
  }
}

class PhoneSectionTitle extends StatelessWidget {
  final String title;
  final String? trailing;
  const PhoneSectionTitle(this.title, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    final s = PhoneGeometryScale.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 2 * s),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: PhoneColors.text,
                fontSize: phoneFont(13, s),
                fontWeight: FontWeight.w800,
                letterSpacing: -0.1,
              ),
            ),
          ),
          if (trailing != null)
            Text(
              trailing!,
              style: TextStyle(
                color: PhoneColors.muted,
                fontSize: phoneFont(11, s, min: 11),
              ),
            ),
        ],
      ),
    );
  }
}

class PhoneCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Gradient? gradient;
  final Color? color;
  final double radius;
  const PhoneCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.gradient,
    this.color,
    this.radius = 12,
  });

  @override
  Widget build(BuildContext context) {
    final s = PhoneGeometryScale.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: gradient == null ? (color ?? PhoneColors.surface) : null,
        gradient: gradient,
        borderRadius: BorderRadius.circular(radius * s),
        border: Border.all(color: PhoneColors.line),
      ),
      child: child,
    );
  }
}
