// The mosaic's frame: 4x4 grid, the featured video in the central 2x2 block and
// the other tiles around it (see mosaic_nav.dart for the cell order). Purely
// presentational: the page owns the data, the focus and the preview
// controller and hands in the featured tile's background as a ready widget.
//
// Geometry comes from `computeMosaicLayout` off the LayoutBuilder constraints
// (the frame fills the height); text, icons and focus rings scale with the
// app-wide UiScale. Nothing here calls setState, and the featured background
// keeps its place in the tree across resizes, so the preview's texture is only
// ever re-laid-out, never recreated (AGENTS.md, GL-texture gotcha).
//
// Variant C (design/android-tv-mockups): the featured block is just its picture
// with a focus border, and the outer cells are compact cards with the channel
// logo (or initials), the end of the current programme and its title.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../mosaic_layout.dart';
import '../mosaic_nav.dart';
import '../tv/tv_theme.dart';
import '../ui/ui_scale.dart';
import 'app_icons.dart';
import 'art_image.dart';
import 'channel_logo.dart';

/// What the frame needs to draw one tile.
class MosaicTileSpec {
  /// Key of the tile's container (tests find a tile by it).
  final Key key;
  final bool isSettings;
  final int number;
  final String name;
  final String? artUrl;

  /// The channel's uploaded logo, when it has one. It replaces the number and
  /// the name wherever the tile prints them (the placeholder of a tile with no
  /// art, and the phone column's rows); the art itself is never replaced, and
  /// the featured tile keeps its name in text (see [featuredLabel]).
  final String? logoUrl;

  /// Key of the logo image (tests find it by it; a logo that cannot be loaded
  /// leaves the label instead, so the key disappears with it).
  final Key? logoKey;

  /// What the channel is showing now, when the caller knows it: the ring tile
  /// prints it under the logo and the phone's column under the name.
  final String? nowTitle;

  /// When the current programme ends, for the ring tile's end time. Null when
  /// the cache has nothing on air for the channel.
  final DateTime? nowEndAt;

  const MosaicTileSpec.channel({required this.key, required this.number, required this.name, this.artUrl,
      this.logoUrl, this.logoKey, this.nowTitle, this.nowEndAt})
      : isSettings = false;
  const MosaicTileSpec.settings()
      : key = const Key('mosaic-tile-settings'),
        isSettings = true,
        number = 0,
        name = '',
        artUrl = null,
        logoUrl = null,
        logoKey = null,
        nowTitle = null,
        nowEndAt = null;

  /// `number — name`, the way a channel is named when it has no logo.
  String get label => '$number — $name';
}

class MosaicFrameView extends StatelessWidget {
  /// Tile 0 is the featured one; the rest fill `mosaicRingSlots` in order.
  final List<MosaicTileSpec> tiles;
  final List<FocusNode> focusNodes;
  final int focusedIndex;
  /// Live focus, when the caller keeps the page still: each tile listens for
  /// its own bool, so moving the ring rebuilds and repaints one tile, not the
  /// whole mosaic. Null keeps the static [focusedIndex] used by tests/goldens.
  final ValueListenable<int>? focus;

  /// The featured tile's picture (the preview video, or its art/placeholder).
  final Widget featuredBackground;
  final double safeMargin;

  /// Gives the featured tile the initial focus when the frame mounts (the
  /// television page has no focusable wrapper of its own).
  final bool autofocusFeatured;

  const MosaicFrameView({
    super.key,
    required this.tiles,
    required this.focusNodes,
    required this.focusedIndex,
    this.focus,
    required this.featuredBackground,
    this.safeMargin = defaultMosaicSafeMargin,
    this.autofocusFeatured = false,
  });

  static const Key frameKey = Key('mosaic-frame');

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final layout = computeMosaicLayout(constraints.biggest, safeMargin: safeMargin);
      if (layout.isEmpty) return const SizedBox.shrink();
      final ringCount = tiles.length - 1;
      return Stack(
        children: [
          Positioned.fromRect(
            rect: layout.frame,
            child: Stack(
              key: frameKey,
              children: [
                for (var i = 0; i < ringCount && i < mosaicRingSlots.length; i++)
                  Positioned.fromRect(
                    rect: layout.cell(mosaicRingSlots[i].row, mosaicRingSlots[i].col),
                    child: _smallTile(context, i + 1),
                  ),
                Positioned.fromRect(rect: layout.featured, child: _featuredTile(context)),
              ],
            ),
          ),
        ],
      );
    });
  }

  // Tests/goldens use the static [focusedIndex] and keep the single layer the
  // original frame had; the live page passes a focus notifier and gets one
  // repaint boundary per tile so moving the ring repaints two tiles, not the
  // whole mosaic. The boundary is a rasterisation hint only (a layer around a
  // fractional tile rect can round antialias coverage by a few levels), which
  // is why the static path does not carry it.
  Widget _liveBoundary({required Widget child}) => focus == null ? child : RepaintBoundary(child: child);
  BoxDecoration _decoration(BuildContext context, bool focused, {Color? color}) => BoxDecoration(
        color: color,
        border: Border.all(
          color: focused ? Colors.white : Colors.white24,
          width: context.ui(focused ? 5 : 2.5),
        ),
        borderRadius: BorderRadius.circular(context.ui(10)),
      );
  Widget _featuredTile(BuildContext context) {
    final t = tiles[0];
    // Variant C: the centre cell is only the picture (or the channel's art /
    // placeholder) with a focus border; no name plate or progress labels sit
    // over the preview.
    final content = Stack(
      fit: StackFit.expand,
      children: [
        // Positioned.fill (not the bare widget): a Stack child without
        // Positioned breaks the fvp/libmdk GL texture composition on some
        // GPU/driver combinations — see the comment on the EPG's
        // ValueListenableBuilder in main.dart.
        Positioned.fill(child: featuredBackground),
      ],
    );
    return Focus(
      focusNode: focusNodes[0],
      autofocus: autofocusFeatured,
      child: MosaicTileFocus(
        focus: focus,
        index: 0,
        focusedIndex: focusedIndex,
        child: content,
        builder: (context, focused, child) => Container(
          key: t.key,
          width: double.infinity,
          height: double.infinity,
          clipBehavior: Clip.antiAlias,
          decoration: tvFocusDecoration(
            context,
            focused: focused,
            radius: 16,
            color: TvColors.deep,
            border: Border.all(
              color: focused ? TvColors.focus : const Color(0x599FD0E6),
              width: context.ui(focused ? 3 : 2),
            ),
          ),
          child: child,
        ),
      ),
    );
  }
  Widget _smallTile(BuildContext context, int idx) {
    final t = tiles[idx];
    if (t.isSettings) {
      final content = FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: EdgeInsets.all(context.ui(6)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.settings, color: Colors.white, size: context.ui(48)),
              SizedBox(height: context.ui(6)),
              Text('Settings', style: TextStyle(color: Colors.white, fontSize: context.ui(22))),
            ],
          ),
        ),
      );
      return Focus(
        focusNode: focusNodes[idx],
        child: _liveBoundary(
          child: MosaicTileFocus(
            focus: focus,
            index: idx,
            focusedIndex: focusedIndex,
            child: content,
            builder: (context, focused, child) => Container(
              key: t.key,
              width: double.infinity,
              height: double.infinity,
              alignment: Alignment.center,
              decoration: _decoration(context, focused, color: Colors.grey.shade900),
              child: child,
            ),
          ),
        ),
      );
    }
    return Focus(
      focusNode: focusNodes[idx],
      child: _liveBoundary(
        child: MosaicTileFocus(
          focus: focus,
          index: idx,
          focusedIndex: focusedIndex,
          child: _channelTileContent(context, t),
          builder: (context, focused, child) => Container(
            key: t.key,
            width: double.infinity,
            height: double.infinity,
            clipBehavior: Clip.antiAlias,
            decoration: tvFocusDecoration(
              context,
              focused: focused,
              radius: 14,
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF14283D), Color(0xFF07121F)],
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }

  /// The outer cell of Variant C: logo/wordmark (or an initials badge), the
  /// end time, and the current programme; the channel name is only printed
  /// when the channel has no uploaded logo. A giant, faint initials watermark
  /// sits behind the copy.
  Widget _channelTileContent(BuildContext context, MosaicTileSpec t) {
    final hasLogo = t.logoUrl != null;
    final now = t.nowTitle;
    final endAt = t.nowEndAt;
    return LayoutBuilder(builder: (context, constraints) {
      // Tiny previews/goldens would overflow fixed copy; leave the card blank.
      if (constraints.maxWidth < context.ui(120) || constraints.maxHeight < context.ui(80)) {
        return const SizedBox.expand();
      }
      final mark = _channelMark(
        context,
        t,
        logoHeight: context.ui(34),
        logoWidth: context.ui(200),
        fallbackFontSize: 18,
        badgeHeight: context.ui(30),
        badgeMinWidth: context.ui(46),
        badgeFontSize: 16,
      );
      return Stack(
        children: [
          Positioned(
            right: context.ui(-10),
            bottom: context.ui(-28),
            child: ExcludeSemantics(
              child: Text(
                tvInitials(t.name, t.number),
                style: TextStyle(
                  color: const Color(0x13EEF1F3),
                  fontSize: context.ui(128),
                  fontWeight: FontWeight.w800,
                  height: 1,
                  letterSpacing: context.ui(-8),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: context.ui(16), vertical: context.ui(15)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Expanded(child: Align(alignment: Alignment.centerLeft, child: mark)),
                      if (endAt != null) ...[
                        SizedBox(width: context.ui(8)),
                        Text(
                          tvClockLabel(endAt),
                          style: TextStyle(
                            color: TvColors.muted,
                            fontSize: context.ui(16),
                            fontWeight: FontWeight.w500,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!hasLogo)
                        Text(
                          t.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: TvColors.text,
                            fontSize: context.ui(23),
                            fontWeight: FontWeight.w700,
                            height: 1.05,
                          ),
                        ),
                      if (now != null)
                        Padding(
                          padding: EdgeInsets.only(top: hasLogo ? 0 : context.ui(4)),
                          child: Text(
                            now,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: hasLogo
                                ? TextStyle(
                                    color: const Color(0xD1EEF1F3),
                                    fontSize: context.ui(17),
                                    fontWeight: FontWeight.w500,
                                  )
                                : TextStyle(
                                    color: TvColors.muted,
                                    fontSize: context.ui(16),
                                    fontWeight: FontWeight.w500,
                                  ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    });
  }

  /// The channel's uploaded logo when it has one, else its initials inside a
  /// small badge (the redesign's fallback mark).
  Widget _channelMark(
    BuildContext context,
    MosaicTileSpec t, {
    required double logoHeight,
    required double logoWidth,
    required double fallbackFontSize,
    required double badgeHeight,
    required double badgeMinWidth,
    required double badgeFontSize,
  }) {
    final mark = TvChannelMark(
      logoUrl: t.logoUrl,
      name: t.name,
      number: t.number,
      height: logoHeight,
      width: t.logoUrl != null ? logoWidth : null,
      fallbackFontSize: t.logoUrl != null ? fallbackFontSize : badgeFontSize,
      imageKey: t.logoKey,
    );
    if (t.logoUrl != null) return mark;
    return Container(
      constraints: BoxConstraints(minWidth: badgeMinWidth, minHeight: badgeHeight),
      padding: EdgeInsets.symmetric(horizontal: context.ui(8)),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0x149FD0E6),
        borderRadius: BorderRadius.circular(context.ui(8)),
        border: Border.all(color: TvColors.lineStrong),
      ),
      child: mark,
    );
  }
}

/// Rebuilds one tile's decoration only when its own focused bool changes.
class MosaicTileFocus extends StatefulWidget {
  final ValueListenable<int>? focus;
  final int index;
  final int focusedIndex;
  final Widget Function(BuildContext context, bool focused, Widget? child) builder;
  final Widget? child;

  const MosaicTileFocus({
    super.key,
    required this.focus,
    required this.index,
    required this.focusedIndex,
    required this.builder,
    this.child,
  });

  @override
  State<MosaicTileFocus> createState() => _MosaicTileFocusState();
}

class _MosaicTileFocusState extends State<MosaicTileFocus> {
  late bool _focused = _resolve();

  bool _resolve() => (widget.focus?.value ?? widget.focusedIndex) == widget.index;

  @override
  void initState() {
    super.initState();
    widget.focus?.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(MosaicTileFocus old) {
    super.didUpdateWidget(old);
    if (old.focus != widget.focus) {
      old.focus?.removeListener(_onFocus);
      widget.focus?.addListener(_onFocus);
    }
    _focused = _resolve();
  }

  @override
  void dispose() {
    widget.focus?.removeListener(_onFocus);
    super.dispose();
  }

  void _onFocus() {
    final next = _resolve();
    if (next != _focused && mounted) setState(() => _focused = next);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _focused, widget.child);
}

/// A channel tile's picture: its art, or the number and name as a placeholder.
class MosaicTileArt extends StatelessWidget {
  final MosaicTileSpec spec;
  const MosaicTileArt({super.key, required this.spec});

  /// The tile with no art: the number and the name, as it has always been.
  Widget _label(BuildContext context) => Text(
        '${spec.number}\n${spec.name}',
        textAlign: TextAlign.center,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: Colors.white, fontSize: context.ui(26)),
      );

  /// The logo of a channel that has one, filling most of the cell: a channel
  /// logo is a wordmark (2:1 to 4:1 wide, typically), and one drawn at a fixed
  /// small height reads as a speck in the middle of the tile. A logo that
  /// cannot be loaded leaves the label the tile would otherwise show.
  Widget _logo(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) => channelTitle(
          context,
          spec,
          fontSize: context.ui(26),
          logoHeight: constraints.maxHeight * 0.72,
          logoWidth: constraints.maxWidth * 0.86,
        ),
      );

  Widget _fallback(BuildContext context) => Container(
        color: Colors.grey.shade900,
        alignment: Alignment.center,
        padding: EdgeInsets.all(context.ui(6)),
        child: spec.logoUrl == null ? _label(context) : _logo(context),
      );

  @override
  Widget build(BuildContext context) {
    final url = spec.artUrl;
    return url != null ? ArtImage(url, fallback: _fallback) : _fallback(context);
  }
}

/// How the featured tile names its channel, and the one surface that never
/// draws a logo: it keeps the number and the name on their plate. The tile's
/// picture is the point of that cell, and the preview over it is the one place
/// where a logo costs something a wordmark is not worth paying (the picture's
/// own case, AGENTS.md "The mosaic's featured-tile preview"); the ring and the
/// phone's rows still trade the name for the logo, where nothing plays under it.
Widget featuredLabel(
  BuildContext context,
  MosaicTileSpec spec, {
  double fontSize = 28,
  double padH = 12,
  double padV = 5,
}) {
  return Container(
    padding: EdgeInsets.symmetric(horizontal: context.ui(padH), vertical: context.ui(padV)),
    color: Colors.black54,
    child: _titleText(spec, context.ui(fontSize)),
  );
}

/// `number — name` in the label's own type, the way every surface names a
/// channel that has no logo (and the only thing the featured tile shows).
Widget _titleText(MosaicTileSpec spec, double fontSize) => Text(
      spec.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: Colors.white, fontSize: fontSize, fontWeight: FontWeight.bold),
    );

/// How a tile names its channel: the logo when the channel has one, else the
/// number and the name it always showed. A logo that cannot be loaded falls
/// back to that same text, never to an empty space — the logo replaces the
/// name, it never hides the channel.
///
/// A logo is drawn with its own aspect ratio preserved:
///
///  * [logoWidth] null: at [logoHeight] tall, as wide as its ratio makes it (a
///    label bar or a list row, which hug their content);
///  * [logoWidth] given: inside a [logoWidth] x [logoHeight] box, centred on
///    both axes (`BoxFit.contain`), which is how a tile fills its cell with a
///    5:1 wordmark and with a 0.7:1 vertical mark alike.
Widget channelTitle(
  BuildContext context,
  MosaicTileSpec spec, {
  required double fontSize,
  required double logoHeight,
  double? logoWidth,
}) {
  if (spec.isSettings) {
    return Text('Settings',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: Colors.white, fontSize: fontSize, fontWeight: FontWeight.bold));
  }
  final text = _titleText(spec, fontSize);
  final logo = spec.logoUrl;
  if (logo == null) return text;
  return ConstrainedBox(
    constraints: BoxConstraints(maxHeight: logoHeight, maxWidth: logoWidth ?? double.infinity),
    child: ChannelLogo(logo, height: logoHeight, width: logoWidth, imageKey: spec.logoKey, fallback: (_) => text),
  );
}
