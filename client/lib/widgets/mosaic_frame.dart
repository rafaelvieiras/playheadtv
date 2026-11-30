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
import 'package:flutter/material.dart';

import '../mosaic_layout.dart';
import '../mosaic_nav.dart';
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

  /// What the channel is showing now, when the caller knows it: the phone's
  /// column shows it under the name (the frame has no room and no need).
  final String? nowTitle;

  const MosaicTileSpec.channel({required this.key, required this.number, required this.name, this.artUrl,
      this.logoUrl, this.logoKey, this.nowTitle})
      : isSettings = false;
  const MosaicTileSpec.settings()
      : key = const Key('mosaic-tile-settings'),
        isSettings = true,
        number = 0,
        name = '',
        artUrl = null,
        logoUrl = null,
        logoKey = null,
        nowTitle = null;

  /// `number — name`, the way a channel is named when it has no logo.
  String get label => '$number — $name';
}

class MosaicFrameView extends StatelessWidget {
  /// Tile 0 is the featured one; the rest fill `mosaicRingSlots` in order.
  final List<MosaicTileSpec> tiles;
  final List<FocusNode> focusNodes;
  final int focusedIndex;

  /// The featured tile's picture (the preview video, or its art/placeholder).
  final Widget featuredBackground;
  final double safeMargin;

  const MosaicFrameView({
    super.key,
    required this.tiles,
    required this.focusNodes,
    required this.focusedIndex,
    required this.featuredBackground,
    this.safeMargin = defaultMosaicSafeMargin,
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
    final focused = focusedIndex == 0;
    return Focus(
      focusNode: focusNodes[0],
      child: Container(
        key: t.key,
        width: double.infinity,
        height: double.infinity,
        clipBehavior: Clip.antiAlias,
        decoration: _decoration(context, focused),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Positioned.fill (not the bare widget): a Stack child without
            // Positioned breaks the fvp/libmdk GL texture composition on some
            // GPU/driver combinations — see the comment on the EPG's
            // ValueListenableBuilder in main.dart.
            Positioned.fill(child: featuredBackground),
            Positioned(
              left: context.ui(14),
              right: context.ui(14),
              bottom: context.ui(14),
              child: Row(
                children: [
                  Flexible(child: featuredLabel(context, t)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _smallTile(BuildContext context, int idx) {
    final t = tiles[idx];
    final focused = focusedIndex == idx;
    if (t.isSettings) {
      return Focus(
        focusNode: focusNodes[idx],
        child: Container(
          key: t.key,
          width: double.infinity,
          height: double.infinity,
          alignment: Alignment.center,
          decoration: _decoration(context, focused, color: Colors.grey.shade900),
          child: FittedBox(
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
          ),
        ),
      );
    }
    return Focus(
      focusNode: focusNodes[idx],
      child: Container(
        key: t.key,
        width: double.infinity,
        height: double.infinity,
        clipBehavior: Clip.antiAlias,
        decoration: _decoration(context, focused),
        child: MosaicTileArt(spec: t),
      ),
    );
  }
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
