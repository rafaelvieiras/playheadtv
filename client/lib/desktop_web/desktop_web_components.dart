// Shared building blocks of the desktop-web layout. They use the admin ink/
// ice-blue palette and Geist type, are mouse and keyboard first (hover, focus
// ring, tooltips) and carry no playback state.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../playhead_api.dart';
import '../platform/platform.dart';
import '../ui/desktop_web_layout.dart';
import '../ui/desktop_web_theme.dart';
import '../ui/ui_scale.dart';
import '../widgets/app_icons.dart';
import '../widgets/channel_logo.dart';

class DesktopBackdrop extends StatelessWidget {
  const DesktopBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    final step = math.max(48.0, math.min(96.0, MediaQuery.sizeOf(context).shortestSide / 10));
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0.2, -0.35),
          radius: 0.95,
          colors: [Color(0x1A9FD0E6), Color(0x0003080F)],
          stops: [0, 0.63],
        ),
      ),
      child: CustomPaint(
        painter: _DesktopRingsPainter(ringStep: step),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _DesktopRingsPainter extends CustomPainter {
  final double ringStep;
  const _DesktopRingsPainter({required this.ringStep});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || ringStep <= 0) return;
    final center = Offset(size.width * 0.45, size.height * 0.36);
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
  bool shouldRepaint(covariant _DesktopRingsPainter old) => old.ringStep != ringStep;
}

class DesktopPressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final BorderRadius borderRadius;
  final Color? color;
  final Color? borderColor;
  final Color? hoverColor;
  final EdgeInsetsGeometry padding;
  final BoxConstraints? constraints;
  final String? semanticLabel;
  final String? tooltip;
  final bool primary;
  final bool selected;
  final bool active;

  const DesktopPressable({
    super.key,
    required this.child,
    this.onTap,
    this.borderRadius = const BorderRadius.all(Radius.circular(10)),
    this.color,
    this.borderColor,
    this.hoverColor,
    this.padding = EdgeInsets.zero,
    this.constraints,
    this.semanticLabel,
    this.tooltip,
    this.primary = false,
    this.selected = false,
    this.active = false,
  });

  @override
  State<DesktopPressable> createState() => _DesktopPressableState();
}

class _DesktopPressableState extends State<DesktopPressable> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final Color bg;
    if (!enabled) {
      bg = AdminColors.surface;
    } else if (widget.primary) {
      bg = _hovered ? const Color(0xFFE8F1F5) : AdminColors.primary;
    } else if (widget.active || widget.selected) {
      bg = _hovered ? AdminColors.surface3 : AdminColors.surface2;
    } else if (_hovered || _focused) {
      bg = widget.hoverColor ?? AdminColors.hoverSurface;
    } else {
      bg = widget.color ?? AdminColors.surface;
    }
    final Color border;
    if (_focused) {
      border = AdminColors.focus;
    } else if (widget.active || widget.selected) {
      border = AdminColors.accent;
    } else if (_hovered && enabled) {
      border = AdminColors.hoverLine;
    } else {
      border = widget.borderColor ?? AdminColors.line;
    }
    final borderWidth = _focused ? 2.0 : 1.0;
    final content = Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: widget.borderRadius,
          border: Border.all(color: border, width: borderWidth),
        ),
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: widget.borderRadius,
          onHover: enabled ? (v) => setState(() => _hovered = v) : null,
          onFocusChange: enabled ? (v) => setState(() => _focused = v) : null,
          focusColor: Colors.transparent,
          hoverColor: Colors.transparent,
          splashColor: AdminColors.accent.withValues(alpha: 0.08),
          highlightColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: widget.constraints ?? const BoxConstraints(),
            child: Padding(padding: widget.padding, child: widget.child),
          ),
        ),
      ),
    );
    final semantic = Semantics(
      button: true,
      enabled: enabled,
      selected: widget.selected || widget.active,
      label: widget.semanticLabel,
      child: content,
    );
    final message = widget.tooltip;
    if (message == null || message.isEmpty) return semantic;
    return Tooltip(
      message: message,
      waitDuration: const Duration(milliseconds: 450),
      child: semantic,
    );
  }
}

class DesktopIconButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final bool active;

  const DesktopIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.size = 36,
    this.iconSize = 18,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final s = UiScaleFactor.of(context);
    final side = math.max(36.0, size * s);
    return DesktopPressable(
      onTap: onTap,
      tooltip: label,
      semanticLabel: label,
      active: active,
      borderRadius: BorderRadius.circular(10 * s),
      constraints: BoxConstraints(minWidth: side, minHeight: side),
      child: SizedBox(
        width: side,
        height: side,
        child: Icon(
          icon,
          size: math.max(16, iconSize * s),
          color: active ? AdminColors.accent : AdminColors.text,
        ),
      ),
    );
  }
}

class DesktopActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;
  final bool selected;
  final String? tooltip;

  const DesktopActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.selected = false,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final s = UiScaleFactor.of(context);
    return DesktopPressable(
      onTap: onTap,
      selected: selected,
      active: active,
      tooltip: tooltip ?? label,
      semanticLabel: label,
      borderRadius: BorderRadius.circular(999),
      constraints: BoxConstraints(minHeight: math.max(36, 36 * s)),
      padding: EdgeInsets.symmetric(horizontal: 12 * s, vertical: 7 * s),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 16 * s,
            color: active || selected ? AdminColors.accent : AdminColors.text,
          ),
          SizedBox(width: 6 * s),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: active || selected ? AdminColors.text : AdminColors.text,
              fontSize: desktopFont(11.5, s),
              fontWeight: FontWeight.w700,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}

class DesktopPill extends StatelessWidget {
  final String label;
  final Color background;
  final Color border;
  final Color foreground;
  final Color? dot;
  final Key? textKey;

  const DesktopPill({
    super.key,
    required this.label,
    required this.background,
    required this.border,
    required this.foreground,
    this.dot,
    this.textKey,
  });

  @override
  Widget build(BuildContext context) {
    final s = UiScaleFactor.of(context);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 9 * s, vertical: 5 * s),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot != null) ...[
            Container(
              width: 5 * s,
              height: 5 * s,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            SizedBox(width: 6 * s),
          ],
          Text(
            label,
            key: textKey,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: foreground,
              fontSize: desktopFont(10, s, min: 10.5),
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
              height: 1,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class DesktopCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? color;
  final Color? borderColor;

  const DesktopCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.radius = 14,
    this.color,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    final s = UiScaleFactor.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? AdminColors.surface,
        borderRadius: BorderRadius.circular(radius * s),
        border: Border.all(color: borderColor ?? AdminColors.line),
      ),
      child: child,
    );
  }
}

class DesktopProgressBar extends StatelessWidget {
  final double value;
  final double height;

  const DesktopProgressBar({super.key, required this.value, this.height = 3});

  @override
  Widget build(BuildContext context) {
    final s = UiScaleFactor.of(context);
    final v = value.isFinite ? value.clamp(0.0, 1.0).toDouble() : 0.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: SizedBox(
        height: height * s,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: AdminColors.line),
            Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: v,
                heightFactor: 1,
                child: const ColoredBox(color: AdminColors.accent),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DesktopSectionTitle extends StatelessWidget {
  final String title;
  final String? trailing;

  const DesktopSectionTitle(this.title, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    final s = UiScaleFactor.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            title.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AdminColors.accent,
              fontSize: desktopFont(10.5, s, min: 11),
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              height: 1,
            ),
          ),
        ),
        if (trailing != null)
          Text(
            trailing!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AdminColors.muted,
              fontSize: desktopFont(11, s),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }
}

class DesktopClockPill extends StatefulWidget {
  final DateTime Function() now;

  const DesktopClockPill({super.key, this.now = DateTime.now});

  @override
  State<DesktopClockPill> createState() => _DesktopClockPillState();
}

class _DesktopClockPillState extends State<DesktopClockPill> {
  late String _label = _labelFor(widget.now());
  Timer? _timer;

  static String _labelFor(DateTime dt) {
    final l = dt.toLocal();
    return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = _labelFor(widget.now());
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
    final s = UiScaleFactor.of(context);
    return Container(
      key: const Key('desktop-clock'),
      padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 6 * s),
      decoration: BoxDecoration(
        color: AdminColors.pillBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AdminColors.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(AppIcons.clock, size: 16 * s, color: AdminColors.text),
          SizedBox(width: 5 * s),
          Text(
            _label,
            style: TextStyle(
              color: AdminColors.text,
              fontSize: desktopFont(12, s),
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class DesktopNavRail extends StatelessWidget {
  final DesktopWebGeometry geometry;
  final DesktopWebSection section;
  final ValueChanged<DesktopWebSection> onSelectSection;
  final PlayheadChannel? displayChannel;
  final String? programTitle;
  final bool clockVisible;

  const DesktopNavRail({
    super.key,
    required this.geometry,
    required this.section,
    required this.onSelectSection,
    this.displayChannel,
    this.programTitle,
    this.clockVisible = true,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    final expanded = geometry.navExpanded;
    final width = geometry.navWidth;
    final channel = displayChannel;
    final nowPlayingVisible =
        expanded && channel != null && geometry.height >= 440 * s;
    return Container(
      key: const Key('desktop-nav-rail'),
      width: width,
      decoration: const BoxDecoration(
        color: AdminColors.navBg,
        border: Border(right: BorderSide(color: AdminColors.line)),
      ),
      child: Column(
        children: [
          SizedBox(height: 14 * s),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: expanded ? 16 * s : 0),
            child: Row(
              mainAxisAlignment: expanded
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: [
                Image.asset(
                  'assets/phone/brand-mark.png',
                  key: const Key('desktop-brand-mark'),
                  height: math.max(26, 30 * s),
                  filterQuality: FilterQuality.medium,
                ),
                if (expanded) ...[
                  SizedBox(width: 9 * s),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Playhead TV',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AdminColors.text,
                            fontSize: desktopFont(12.5, s),
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                            height: 1.0,
                          ),
                        ),
                        SizedBox(height: 3 * s),
                        Text(
                          Platforms.current.isWeb ? 'WEB' : 'APP',
                          style: TextStyle(
                            color: AdminColors.muted,
                            fontSize: desktopFont(10, s, min: 10.5),
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.6,
                            height: 1.0,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: 18 * s),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  _NavItem(
                    key: const Key('desktop-nav-watch'),
                    icon: AppIcons.tv,
                    label: 'Watch',
                    expanded: expanded,
                    selected: section == DesktopWebSection.watch,
                    onTap: () => onSelectSection(DesktopWebSection.watch),
                  ),
                  _NavItem(
                    key: const Key('desktop-nav-guide'),
                    icon: AppIcons.guide,
                    label: 'Guide',
                    expanded: expanded,
                    selected: section == DesktopWebSection.guide,
                    onTap: () => onSelectSection(DesktopWebSection.guide),
                  ),
                  _NavItem(
                    key: const Key('desktop-nav-channels'),
                    icon: AppIcons.channels,
                    label: 'Channels',
                    expanded: expanded,
                    selected: section == DesktopWebSection.channels,
                    onTap: () => onSelectSection(DesktopWebSection.channels),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: expanded ? 16 * s : 12 * s,
                      vertical: 8 * s,
                    ),
                    child: const Divider(height: 1, thickness: 1, color: AdminColors.line),
                  ),
                  _NavItem(
                    key: const Key('desktop-nav-settings'),
                    icon: AppIcons.settings,
                    label: 'Settings',
                    expanded: expanded,
                    selected: section == DesktopWebSection.settings,
                    onTap: () => onSelectSection(DesktopWebSection.settings),
                  ),
                ],
              ),
            ),
          ),
          if (nowPlayingVisible) ...[
            Padding(
              padding: EdgeInsets.fromLTRB(12 * s, 8 * s, 12 * s, 14 * s),
              child: DesktopPressable(
                key: const Key('desktop-now-playing-card'),
                onTap: () => onSelectSection(DesktopWebSection.watch),
                semanticLabel: 'Now playing: ${channel.number} ${channel.name}',
                borderRadius: BorderRadius.circular(12 * s),
                padding: EdgeInsets.all(11 * s),
                child: Row(
                  children: [
                    Container(
                      width: 34 * s,
                      height: 34 * s,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AdminColors.surface2,
                        borderRadius: BorderRadius.circular(9 * s),
                        border: Border.all(color: AdminColors.line),
                      ),
                      child: channelLogoNode(
                            channel,
                            height: 24 * s,
                            maxWidth: 28 * s,
                            width: 28 * s,
                            imageKey: const Key('desktop-now-playing-logo'),
                            fallback: (_) => Icon(
                              AppIcons.play,
                              size: 17 * s,
                              color: AdminColors.accent,
                            ),
                          ) ??
                          Icon(AppIcons.play, size: 17 * s, color: AdminColors.accent),
                    ),
                    SizedBox(width: 9 * s),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'NOW PLAYING',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AdminColors.muted,
                              fontSize: desktopFont(9.5, s, min: 10),
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.0,
                              height: 1,
                            ),
                          ),
                          SizedBox(height: 4 * s),
                          Text(
                            '${channel.number} ${channel.name}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AdminColors.text,
                              fontSize: desktopFont(11.5, s),
                              fontWeight: FontWeight.w700,
                              height: 1.15,
                            ),
                          ),
                          if (programTitle != null && programTitle!.isNotEmpty) ...[
                            SizedBox(height: 2 * s),
                            Text(
                              programTitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AdminColors.muted,
                                fontSize: desktopFont(10.5, s),
                                height: 1.15,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool expanded;
  final bool selected;
  final VoidCallback onTap;

  const _NavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.expanded,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = UiScaleFactor.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: expanded ? 12 * s : 10 * s, vertical: 2 * s),
      child: DesktopPressable(
        onTap: onTap,
        selected: selected,
        tooltip: expanded ? null : label,
        semanticLabel: label,
        borderRadius: BorderRadius.circular(10 * s),
        constraints: BoxConstraints(
          minHeight: math.max(40, 40 * s),
          minWidth: expanded ? 0 : math.max(40, 44 * s),
        ),
        padding: EdgeInsets.symmetric(horizontal: expanded ? 12 * s : 0, vertical: 8 * s),
        child: Row(
          mainAxisAlignment:
              expanded ? MainAxisAlignment.start : MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 18 * s,
              color: selected ? AdminColors.accent : AdminColors.muted,
            ),
            if (expanded) ...[
              SizedBox(width: 10 * s),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? AdminColors.text : AdminColors.muted,
                    fontSize: desktopFont(12.5, s),
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class DesktopTopBar extends StatelessWidget {
  final DesktopWebGeometry geometry;
  final String title;
  final String subtitle;
  final PlayheadChannel? channel;
  final bool showCloseGuide;
  final VoidCallback? onCloseGuide;
  final VoidCallback? onOpenInApp;
  final DateTime Function() now;

  const DesktopTopBar({
    super.key,
    required this.geometry,
    required this.title,
    required this.subtitle,
    this.channel,
    this.showCloseGuide = false,
    this.onCloseGuide,
    this.onOpenInApp,
    this.now = DateTime.now,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    final compact = geometry.effectiveWidth < 700;
    final channel = this.channel;
    final channelLogo = channel == null || compact
        ? null
        : channelLogoNode(
            channel,
            height: 18 * s,
            maxWidth: 80 * s,
            imageKey: const Key('desktop-topbar-logo'),
          );
    return Container(
      key: const Key('desktop-topbar'),
      height: geometry.topBarHeight,
      padding: EdgeInsets.symmetric(horizontal: geometry.padding),
      decoration: const BoxDecoration(
        color: AdminColors.bg,
        border: Border(bottom: BorderSide(color: AdminColors.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  key: const Key('desktop-topbar-title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AdminColors.text,
                    fontSize: desktopFont(20, s),
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                    height: 1.05,
                  ),
                ),
                if (!compact && subtitle.isNotEmpty) ...[
                  SizedBox(height: 2 * s),
                  if (channelLogo == null)
                    Text(
                      subtitle,
                      key: const Key('desktop-topbar-subtitle'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AdminColors.muted,
                        fontSize: desktopFont(12, s),
                        fontWeight: FontWeight.w500,
                        height: 1.1,
                      ),
                    )
                  else
                    Row(
                      children: [
                        channelLogo,
                        SizedBox(width: 6 * s),
                        Expanded(
                          child: Text(
                            subtitle,
                            key: const Key('desktop-topbar-subtitle'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AdminColors.muted,
                              fontSize: desktopFont(12, s),
                              fontWeight: FontWeight.w500,
                              height: 1.1,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ],
            ),
          ),
          if (showCloseGuide) ...[
            SizedBox(width: 8 * s),
            DesktopPressable(
              key: const Key('desktop-close-guide'),
              onTap: onCloseGuide,
              tooltip: 'Close guide',
              semanticLabel: 'Close guide',
              borderRadius: BorderRadius.circular(999),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 * s : 11 * s,
                vertical: 7 * s,
              ),
              constraints: BoxConstraints(minHeight: math.max(34, 34 * s)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(AppIcons.chevronLeft, size: 16 * s, color: AdminColors.text),
                  if (!compact) ...[
                    SizedBox(width: 4 * s),
                    Text(
                      'Close guide',
                      style: TextStyle(
                        color: AdminColors.text,
                        fontSize: desktopFont(11.5, s),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (onOpenInApp != null) ...[
            SizedBox(width: 8 * s),
            DesktopPressable(
              key: const Key('desktop-open-in-app'),
              onTap: onOpenInApp,
              tooltip: 'Open in the app',
              semanticLabel: 'Open in the app',
              borderRadius: BorderRadius.circular(999),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 * s : 11 * s,
                vertical: 7 * s,
              ),
              constraints: BoxConstraints(minHeight: math.max(34, 34 * s)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(AppIcons.openInApp, size: 15 * s, color: AdminColors.accent),
                  if (!compact) ...[
                    SizedBox(width: 5 * s),
                    Text(
                      'Open in app',
                      style: TextStyle(
                        color: AdminColors.text,
                        fontSize: desktopFont(11.5, s),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          SizedBox(width: 8 * s),
          DesktopClockPill(now: now),
        ],
      ),
    );
  }
}

/// The effective UI scale in force, shared with the rest of the app.
abstract final class UiScaleFactor {
  static double of(BuildContext context) => UiScale.of(context);
}
