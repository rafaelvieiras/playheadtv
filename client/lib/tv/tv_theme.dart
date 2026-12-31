// Shared visual language of the Android TV / native desktop redesign
// (Variant C of design/android-tv-mockups): ink/ice palette, Geist type, CRT
// ring backdrop, 10-foot focus rings and the top bar / hint bar primitives.
//
// Only the television form factor (ClientFormFactor.tv, which includes the
// native desktop window) uses these widgets. Desktop web and phone keep their
// own shells.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/ui_scale.dart';
import '../widgets/app_icons.dart';
import '../widgets/channel_logo.dart';

abstract final class TvColors {
  static const Color bg = Color(0xFF050B14);
  static const Color deep = Color(0xFF03080F);
  static const Color surface = Color(0xFF0A1421);
  static const Color surface2 = Color(0xFF101C2B);
  static const Color surface3 = Color(0xFF14202F);
  static const Color line = Color(0xFF1C2B3D);
  static const Color lineStrong = Color(0xFF24374D);
  static const Color text = Color(0xFFEEF1F3);
  static const Color muted = Color(0xFF90A4B8);
  static const Color accent = Color(0xFF9FD0E6);
  static const Color accentStrong = Color(0xFF6FA9C4);
  static const Color primary = Color(0xFFD9E8EF);
  static const Color onPrimary = Color(0xFF050B14);
  static const Color danger = Color(0xFFFF5B52);
  static const Color warn = Color(0xFFFFB454);
  static const Color focus = Color(0xFF9FD0E6);
  static const Color livePillBg = Color(0x26FF5B52);
  static const Color livePillLine = Color(0x57FF5B52);
  static const Color liveText = Color(0xFFFF9B95);
  static const Color warnPillBg = Color(0x26FFB454);
  static const Color warnPillLine = Color(0x57FFB454);
  static const Color warnText = Color(0xFFFFD08A);
}

enum TvTab { home, guide, channels, settings }

String tvClockLabel(DateTime dt) {
  final local = dt.toLocal();
  return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
}

class TvBackdrop extends StatelessWidget {
  const TvBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    final step = math.max(32.0, 46.0 * context.ui(1));
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.3),
          radius: 0.95,
          colors: [Color(0x1A9FD0E6), Color(0x0005080F)],
          stops: [0, 0.63],
        ),
      ),
      child: CustomPaint(
        painter: _TvRingsPainter(ringStep: step),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _TvRingsPainter extends CustomPainter {
  final double ringStep;
  const _TvRingsPainter({required this.ringStep});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || ringStep <= 0) return;
    final center = Offset(size.width * 0.5, size.height * 0.36);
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
  bool shouldRepaint(covariant _TvRingsPainter old) => old.ringStep != ringStep;
}

/// Focus ring of the redesign: a 3 px ice border, a soft halo and a glow.
BoxDecoration tvFocusDecoration(
  BuildContext context, {
  required bool focused,
  Color? color,
  Gradient? gradient,
  BoxBorder? border,
  double radius = 14,
  bool glow = true,
}) {
  final r = BorderRadius.circular(context.ui(radius));
  final baseBorder = border ??
      Border.all(
        color: focused ? TvColors.focus : TvColors.lineStrong,
        width: context.ui(focused ? 3 : 2),
      );
  return BoxDecoration(
    color: gradient == null ? (color ?? TvColors.surface2) : null,
    gradient: gradient,
    borderRadius: r,
    border: baseBorder,
    boxShadow: focused && glow
        ? [
            BoxShadow(
              color: const Color(0x249FD0E6),
              spreadRadius: context.ui(5),
            ),
            BoxShadow(
              color: const Color(0x339FD0E6),
              blurRadius: context.ui(28),
            ),
          ]
        : null,
  );
}

/// A D-pad-focusable surface with the redesign's focus ring. Select/Enter/Space
/// activates it; arrows are left to Flutter's directional focus traversal.
class TvFocusable extends StatefulWidget {
  final Widget child;
  final Widget Function(BuildContext context, bool focused, Widget child)? builder;
  final VoidCallback? onActivate;
  final ValueChanged<bool>? onFocusChange;
  final bool autofocus;
  final bool canRequestFocus;
  final FocusNode? focusNode;
  final EdgeInsetsGeometry padding;
  final BorderRadiusGeometry? borderRadius;
  final Color? color;
  final Gradient? gradient;
  final BoxBorder? border;
  final bool applyDecoration;
  final double radius;
  final bool glow;
  final String? semanticLabel;
  final Key? focusKey;

  const TvFocusable({
    super.key,
    required this.child,
    this.builder,
    this.onActivate,
    this.onFocusChange,
    this.autofocus = false,
    this.canRequestFocus = true,
    this.focusNode,
    this.padding = EdgeInsets.zero,
    this.borderRadius,
    this.color,
    this.gradient,
    this.border,
    this.applyDecoration = true,
    this.radius = 14,
    this.glow = true,
    this.semanticLabel,
    this.focusKey,
  });

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  bool _focused = false;

  bool _isActivateKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.space ||
      key == LogicalKeyboardKey.gameButtonA;

  @override
  Widget build(BuildContext context) {
    final content = widget.builder == null
        ? widget.child
        : widget.builder!(context, _focused, widget.child);
    final decorated = widget.applyDecoration
        ? Container(
            padding: widget.padding,
            decoration: tvFocusDecoration(
              context,
              focused: _focused,
              color: widget.color,
              gradient: widget.gradient,
              border: widget.border,
              radius: widget.radius,
              glow: widget.glow,
            ).copyWith(borderRadius: widget.borderRadius),
            child: content,
          )
        : Padding(
            padding: widget.padding,
            child: content,
          );
    return Semantics(
      button: widget.onActivate != null,
      label: widget.semanticLabel,
      child: Focus(
        key: widget.focusKey,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        canRequestFocus: widget.canRequestFocus,
        onFocusChange: (value) {
          if (_focused != value && mounted) setState(() => _focused = value);
          widget.onFocusChange?.call(value);
        },
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent && _isActivateKey(event.logicalKey)) {
            widget.onActivate?.call();
            return KeyEventResult.handled;
          }
          if (event is KeyUpEvent && _isActivateKey(event.logicalKey)) {
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onActivate,
          child: decorated,
        ),
      ),
    );
  }
}

class TvBrandLockup extends StatelessWidget {
  final double markHeight;
  final String sub;
  const TvBrandLockup({super.key, this.markHeight = 44, this.sub = 'Live TV'});

  @override
  Widget build(BuildContext context) {
    final h = context.ui(markHeight);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Image.asset(
          'assets/phone/brand-mark.png',
          height: h,
          filterQuality: FilterQuality.medium,
        ),
        SizedBox(width: context.ui(14)),
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Playhead TV',
              style: TextStyle(
                color: TvColors.text,
                fontSize: context.ui(22),
                fontWeight: FontWeight.w700,
                height: 1.05,
              ),
            ),
            Text(
              sub,
              style: TextStyle(
                color: TvColors.muted,
                fontSize: context.ui(13),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class TvChip extends StatelessWidget {
  final String label;
  final bool accent;
  final IconData? icon;
  const TvChip(this.label, {super.key, this.accent = false, this.icon});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: context.ui(12),
        vertical: context.ui(7),
      ),
      decoration: BoxDecoration(
        color: accent ? const Color(0x1F9FD0E6) : TvColors.surface2,
        borderRadius: BorderRadius.circular(context.ui(8)),
        border: Border.all(
          color: accent ? const Color(0x669FD0E6) : TvColors.line,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: context.ui(16), color: accent ? TvColors.accent : TvColors.muted),
            SizedBox(width: context.ui(6)),
          ],
          Text(
            label,
            style: TextStyle(
              color: accent ? TvColors.accent : TvColors.text,
              fontSize: context.ui(14),
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Local-time clock pill, optionally with the end of the current programme.
class TvClockPill extends StatefulWidget {
  final DateTime? endAt;
  final DateTime Function() now;
  final bool showTime;
  const TvClockPill({super.key, this.endAt, this.now = DateTime.now, this.showTime = true});

  @override
  State<TvClockPill> createState() => _TvClockPillState();
}

class _TvClockPillState extends State<TvClockPill> {
  late String _label = tvClockLabel(widget.now());
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = tvClockLabel(widget.now());
      if (next != _label) setState(() => _label = next);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: context.ui(16),
        vertical: context.ui(10),
      ),
      decoration: BoxDecoration(
        color: const Color(0xB30A1421),
        borderRadius: BorderRadius.circular(context.ui(999)),
        border: Border.all(color: TvColors.lineStrong),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(AppIcons.clock, size: context.ui(20), color: TvColors.muted),
          if (widget.showTime) ...[
            SizedBox(width: context.ui(8)),
            Text(
              _label,
              key: const Key('tv-clock'),
              style: TextStyle(
                color: TvColors.text,
                fontSize: context.ui(21),
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
          if (widget.endAt != null) ...[
            SizedBox(width: context.ui(10)),
            Text(
              'Ends ${tvClockLabel(widget.endAt!)}',
              key: const Key('tv-ends-at'),
              style: TextStyle(
                color: TvColors.muted,
                fontSize: context.ui(17),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class TvTopBar extends StatelessWidget {
  final TvTab active;
  final String? meta;
  final DateTime Function() now;
  final ValueChanged<TvTab> onSelect;
  final bool showBrand;
  final ValueChanged<bool>? onFocusChange;

  const TvTopBar({
    super.key,
    required this.active,
    required this.onSelect,
    this.meta,
    this.now = DateTime.now,
    this.showBrand = true,
    this.onFocusChange,
  });

  @override
  Widget build(BuildContext context) {
    final bar = Container(
      height: context.ui(116),
      padding: EdgeInsets.fromLTRB(
        context.ui(64),
        context.ui(34),
        context.ui(64),
        0,
      ),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: TvColors.line)),
      ),
      child: Row(
        children: [
          if (showBrand) ...[
            const TvBrandLockup(),
            SizedBox(width: context.ui(48)),
          ],
          Expanded(
            child: Row(
              children: [
                _tab(context, TvTab.home, 'Home', AppIcons.tv),
                SizedBox(width: context.ui(8)),
                _tab(context, TvTab.guide, 'Guide', AppIcons.guide),
                SizedBox(width: context.ui(8)),
                _tab(context, TvTab.channels, 'Channels', AppIcons.channels),
                SizedBox(width: context.ui(8)),
                _tab(context, TvTab.settings, 'Settings', AppIcons.settings),
              ],
            ),
          ),
          if (meta != null) ...[
            TvChip(meta!, accent: true),
            SizedBox(width: context.ui(14)),
          ],
          TvClockPill(now: now),
        ],
      ),
    );
    if (onFocusChange == null) return bar;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: onFocusChange,
      child: bar,
    );
  }

  Widget _tab(BuildContext context, TvTab tab, String label, IconData icon) {
    final selected = tab == active;
    return TvFocusable(
      key: Key('tv-tab-${tab.name}'),
      onActivate: () => onSelect(tab),
      padding: EdgeInsets.symmetric(horizontal: context.ui(18)),
      borderRadius: BorderRadius.circular(context.ui(10)),
      color: selected ? TvColors.surface2 : Colors.transparent,
      border: Border.all(
        color: selected ? TvColors.lineStrong : Colors.transparent,
      ),
      radius: 10,
      glow: false,
      child: SizedBox(
        height: context.ui(54),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: context.ui(22), color: selected ? TvColors.accent : TvColors.muted),
            SizedBox(width: context.ui(9)),
            Text(
              label,
              style: TextStyle(
                color: selected ? TvColors.text : TvColors.muted,
                fontSize: context.ui(20),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class TvHintBar extends StatelessWidget {
  final List<(String, String)> items;
  final EdgeInsetsGeometry padding;
  const TvHintBar({
    super.key,
    required this.items,
    this.padding = const EdgeInsets.fromLTRB(64, 12, 64, 56),
  });

  @override
  Widget build(BuildContext context) {
    final p = context.ui(1);
    return Padding(
      padding: padding,
      child: Wrap(
        spacing: 26 * p,
        runSpacing: 10 * p,
        children: [
          for (final (key, label) in items)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  constraints: BoxConstraints(minWidth: 44 * p, minHeight: 36 * p),
                  padding: EdgeInsets.symmetric(horizontal: 10 * p, vertical: 6 * p),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: TvColors.surface2,
                    borderRadius: BorderRadius.circular(7 * p),
                    border: Border.all(color: TvColors.lineStrong),
                  ),
                  child: Text(
                    key,
                    style: TextStyle(
                      color: TvColors.text,
                      fontSize: 14 * p,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                SizedBox(width: 9 * p),
                Text(
                  label,
                  style: TextStyle(color: TvColors.muted, fontSize: 18 * p),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class TvProgressTrack extends StatelessWidget {
  final double progress;
  final double buffered;
  final double height;
  const TvProgressTrack({
    super.key,
    required this.progress,
    this.buffered = 0,
    this.height = 6,
  });

  @override
  Widget build(BuildContext context) {
    final p = progress.clamp(0.0, 1.0);
    final b = buffered.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(context.ui(height)),
      child: SizedBox(
        height: context.ui(height),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0x33FFFFFF)),
            Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: b,
                child: const ColoredBox(color: Color(0x4D9FD0E6)),
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: p,
                child: const ColoredBox(color: TvColors.accent),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String tvInitials(String name, int number) {
  final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return number.toString();
  if (words.length == 1) {
    final w = words.first;
    return (w.length <= 3 ? w : w.substring(0, 3)).toUpperCase();
  }
  final letters = words.take(3).map((w) => w[0]).join();
  return letters.toUpperCase();
}

/// Channel logo with the redesign's initials fallback.
class TvChannelMark extends StatelessWidget {
  final String? logoUrl;
  final String name;
  final int number;
  final double height;
  final double? width;
  final double fallbackFontSize;
  final Key? imageKey;
  const TvChannelMark({
    super.key,
    required this.logoUrl,
    required this.name,
    required this.number,
    required this.height,
    this.width,
    this.fallbackFontSize = 24,
    this.imageKey,
  });

  @override
  Widget build(BuildContext context) {
    final fallback = Text(
      tvInitials(name, number),
      style: TextStyle(
        color: TvColors.text,
        fontSize: context.ui(fallbackFontSize),
        fontWeight: FontWeight.w800,
        letterSpacing: 0.6,
      ),
    );
    if (logoUrl == null) return fallback;
    return ChannelLogo(
      logoUrl!,
      height: height,
      width: width,
      imageKey: imageKey,
      fallback: (_) => fallback,
    );
  }
}

class TvLivePill extends StatelessWidget {
  const TvLivePill({super.key, this.label = 'Live'});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: context.ui(10), vertical: context.ui(5)),
      decoration: BoxDecoration(
        color: TvColors.livePillBg,
        borderRadius: BorderRadius.circular(context.ui(999)),
        border: Border.all(color: TvColors.livePillLine),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: context.ui(7),
            height: context.ui(7),
            decoration: const BoxDecoration(color: TvColors.liveText, shape: BoxShape.circle),
          ),
          SizedBox(width: context.ui(6)),
          Text(
            label,
            style: TextStyle(color: TvColors.liveText, fontSize: context.ui(14), fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

/// Expands a child with `context.ui`, so fixed 1080p design pixels follow the
/// app-wide UI scale on every television screen.
double tvScale(BuildContext context) => UiScale.of(context);

/// Theme used below the Navigator when the television layout is active
/// (Android TV and the native desktop window). Desktop web and phone keep
/// their own themes.
ThemeData buildTvTheme() {
  const scheme = ColorScheme.dark(
    primary: TvColors.accent,
    onPrimary: TvColors.onPrimary,
    secondary: TvColors.primary,
    onSecondary: TvColors.onPrimary,
    error: TvColors.danger,
    onError: TvColors.onPrimary,
    surface: TvColors.surface,
    onSurface: TvColors.text,
    outline: TvColors.line,
  );
  return ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'Geist',
    scaffoldBackgroundColor: TvColors.bg,
    canvasColor: TvColors.bg,
    dividerColor: TvColors.line,
    appBarTheme: const AppBarTheme(
      backgroundColor: TvColors.bg,
      foregroundColor: TvColors.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: TvColors.accent,
      textColor: TvColors.text,
      subtitleTextStyle: TextStyle(fontFamily: 'Geist', color: TvColors.muted),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: TvColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: TvColors.line),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: TvColors.surface2,
      contentTextStyle: TextStyle(color: TvColors.text),
    ),
  );
}
