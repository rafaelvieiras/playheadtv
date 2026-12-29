// Geometry of the desktop-web layout. Pure numbers so the shell, the guide and
// the player agree on where the picture is without sharing layout passes.
//
// Desktop web is the browser at a wide viewport (shortest side >= 500 dp). The
// phone and television layouts never build this object. The shell is a three
// region app: a fixed nav rail on the left, a top bar over the content, and a
// stage with an optional right context rail. Breakpoints are evaluated on the
// effective width (logical width / ui scale) so a larger Interface size
// degrades the layout earlier instead of squeezing it.
import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

import 'package:flutter/widgets.dart' show EdgeInsets;

class DesktopWebGeometry {
  static const double railBreakpoint = 1200;
  static const double expandedNavBreakpoint = 1440;
  static const double wideRailBreakpoint = 1680;

  final double scale;
  final double effectiveWidth;
  final double width;
  final double height;

  final bool navExpanded;
  final double navWidth;
  final double topBarHeight;
  final double padding;
  final bool showRail;
  final double railWidth;
  final bool showStrip;

  final Rect navRect;
  final Rect topBarRect;
  final Rect bodyRect;
  final Rect guideRect;
  final Rect stageRect;
  final Rect? railRect;
  final Rect videoRect;
  final Rect transportRect;
  final Rect actionsRect;
  final Rect? stripRect;

  const DesktopWebGeometry({
    required this.scale,
    required this.effectiveWidth,
    required this.width,
    required this.height,
    required this.navExpanded,
    required this.navWidth,
    required this.topBarHeight,
    required this.padding,
    required this.showRail,
    required this.railWidth,
    required this.showStrip,
    required this.navRect,
    required this.topBarRect,
    required this.bodyRect,
    required this.guideRect,
    required this.stageRect,
    required this.railRect,
    required this.videoRect,
    required this.transportRect,
    required this.actionsRect,
    required this.stripRect,
  });

  factory DesktopWebGeometry.of({
    required Size screen,
    required EdgeInsets safe,
    required double uiScale,
  }) {
    final scale = uiScale.isFinite && uiScale > 0 ? uiScale : 1.0;
    final width = screen.width.isFinite && screen.width > 0 ? screen.width : 0.0;
    final height = screen.height.isFinite && screen.height > 0 ? screen.height : 0.0;
    final safeLeft = safe.left.isFinite ? math.max(0.0, safe.left) : 0.0;
    final safeTop = safe.top.isFinite ? math.max(0.0, safe.top) : 0.0;
    final safeRight = safe.right.isFinite ? math.max(0.0, safe.right) : 0.0;
    final safeBottom = safe.bottom.isFinite ? math.max(0.0, safe.bottom) : 0.0;
    final safeWidth = math.max(0.0, width - safeLeft - safeRight);
    final safeHeight = math.max(0.0, height - safeTop - safeBottom);
    final effectiveWidth = width / scale;

    final navExpanded = effectiveWidth >= expandedNavBreakpoint;
    final navWidth =
        (navExpanded
            ? 220.0
            : effectiveWidth >= 900
            ? 72.0
            : effectiveWidth >= 640
            ? 64.0
            : 56.0) *
        scale;
    final topBarHeight = (effectiveWidth >= 900 ? 52.0 : 44.0) * scale;
    final padding = (effectiveWidth >= railBreakpoint ? 24.0 : 16.0) * scale;
    final showRail = effectiveWidth >= railBreakpoint;
    final railWidth =
        (effectiveWidth >= wideRailBreakpoint ? 360.0 : 304.0) * scale;

    final navRect = Rect.fromLTWH(safeLeft, safeTop, navWidth, safeHeight);
    final topBarRect = Rect.fromLTWH(
      safeLeft + navWidth,
      safeTop,
      math.max(0.0, safeWidth - navWidth),
      topBarHeight,
    );
    final bodyRect = Rect.fromLTWH(
      safeLeft + navWidth,
      safeTop + topBarHeight,
      math.max(0.0, safeWidth - navWidth),
      math.max(0.0, safeHeight - topBarHeight),
    );
    final guideRect = bodyRect;

    final verticalPadding = 20.0 * scale;
    final innerRect = Rect.fromLTRB(
      bodyRect.left + padding,
      bodyRect.top + verticalPadding,
      bodyRect.right - padding,
      bodyRect.bottom - verticalPadding,
    );
    final innerWidth = math.max(0.0, innerRect.width);
    final innerHeight = math.max(0.0, innerRect.height);

    const gapUnits = 20.0;
    final gap = gapUnits * scale;
    final gapV = 8.0 * scale;
    final transportH = 48.0 * scale;
    final actionsH = 36.0 * scale;
    final stripH = 100.0 * scale;
    final minVideoH = 160.0 * scale;

    Rect? railRect;
    late final Rect stageRect;
    if (showRail) {
      final railW = math.min(railWidth, innerWidth);
      railRect = Rect.fromLTWH(
        innerRect.right - railW,
        innerRect.top,
        railW,
        innerHeight,
      );
      stageRect = Rect.fromLTWH(
        innerRect.left,
        innerRect.top,
        math.max(0.0, innerWidth - railW - gap),
        innerHeight,
      );
    } else {
      stageRect = Rect.fromLTWH(
        innerRect.left,
        innerRect.top,
        innerWidth,
        innerHeight,
      );
    }

    final chromeWithoutStrip = transportH + actionsH + gapV * 2;
    final availableForStrip =
        stageRect.height - chromeWithoutStrip - stripH - gapV;
    final showStrip =
        !showRail && availableForStrip.isFinite && availableForStrip >= minVideoH;

    final availableForVideo = math.max(
      0.0,
      stageRect.height -
          chromeWithoutStrip -
          (showStrip ? stripH + gapV : 0.0),
    );
    var videoW = math.min(
      stageRect.width,
      availableForVideo * 16 / 9,
    );
    var videoH = videoW * 9 / 16;
    if (videoH > availableForVideo) {
      videoH = availableForVideo;
      videoW = videoH * 16 / 9;
    }
    videoW = math.max(0.0, videoW);
    videoH = math.max(0.0, videoH);

    final columnHeight =
        videoH +
        gapV +
        transportH +
        gapV +
        actionsH +
        (showStrip ? gapV + stripH : 0.0);
    final top = stageRect.top + math.max(0.0, (stageRect.height - columnHeight) / 2);
    final videoLeft = stageRect.left + math.max(0.0, (stageRect.width - videoW) / 2);
    final videoRect = Rect.fromLTWH(videoLeft, top, videoW, videoH);
    final transportRect = Rect.fromLTWH(
      videoLeft,
      videoRect.bottom + gapV,
      videoW,
      transportH,
    );
    final actionsRect = Rect.fromLTWH(
      videoLeft,
      transportRect.bottom + gapV,
      videoW,
      actionsH,
    );
    final Rect? stripRect = showStrip
        ? Rect.fromLTWH(
            stageRect.left,
            actionsRect.bottom + gapV,
            stageRect.width,
            stripH,
          )
        : null;

    return DesktopWebGeometry(
      scale: scale,
      effectiveWidth: effectiveWidth,
      width: width,
      height: height,
      navExpanded: navExpanded,
      navWidth: navWidth,
      topBarHeight: topBarHeight,
      padding: padding,
      showRail: showRail,
      railWidth: railWidth,
      showStrip: showStrip,
      navRect: navRect,
      topBarRect: topBarRect,
      bodyRect: bodyRect,
      guideRect: guideRect,
      stageRect: stageRect,
      railRect: railRect,
      videoRect: videoRect,
      transportRect: transportRect,
      actionsRect: actionsRect,
      stripRect: stripRect,
    );
  }
}

enum DesktopWebSection { watch, guide, channels, settings }

class DesktopWebVideoPlacement {
  final Rect rect;
  final double opacity;

  const DesktopWebVideoPlacement({required this.rect, required this.opacity});
}

/// Where the single mounted video surface lives for a desktop-web section.
/// The surface stays mounted even when hidden (opacity 0) so switching to
/// Guide/Channels/Settings never detaches the browser <video> element.
DesktopWebVideoPlacement desktopWebVideoPlacement({
  required DesktopWebGeometry geometry,
  required DesktopWebSection section,
  required bool guideOpen,
  required Rect? previewRect,
  required bool thumbnailEnabled,
}) {
  if (section == DesktopWebSection.watch && !guideOpen) {
    return DesktopWebVideoPlacement(rect: geometry.videoRect, opacity: 1);
  }
  if ((section == DesktopWebSection.guide || guideOpen) &&
      thumbnailEnabled &&
      previewRect != null) {
    return DesktopWebVideoPlacement(
      rect: previewRect.shift(geometry.guideRect.topLeft),
      opacity: 1,
    );
  }
  return DesktopWebVideoPlacement(rect: geometry.videoRect, opacity: 0);
}
