// Geometry of the phone-web layout. Pure numbers so the shell, the video
// layer and the OSD agree on where the picture is without sharing layout
// passes.
import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

import 'package:flutter/widgets.dart' show EdgeInsets;

class PhoneGeometry {
  /// The maximum width of the phone column on a wide viewport.
  static const double maxContentWidth = 480;

  final double scale;

  /// Safe-area origin of the centred column and its height (extends under the
  /// bottom inset, which the tab bar absorbs).
  final double contentLeft;
  final double contentTop;
  final double contentWidth;
  final double contentHeight;

  /// Outer horizontal padding of the content column.
  final double horizontalPadding;

  final double topBarHeight;
  final double tabBarHeight;
  final double bottomInset;

  /// Where the picture lives, in Stack coordinates.
  final Rect videoRect;
  final double videoRadius;

  /// Gap and height of the phone transport bar under the picture.
  final double transportGap;
  final double transportHeight;

  /// Top of the action row, in Stack coordinates.
  final double actionsTop;

  const PhoneGeometry({
    required this.scale,
    required this.contentLeft,
    required this.contentTop,
    required this.contentWidth,
    required this.contentHeight,
    required this.horizontalPadding,
    required this.topBarHeight,
    required this.tabBarHeight,
    required this.bottomInset,
    required this.videoRect,
    required this.videoRadius,
    required this.transportGap,
    required this.transportHeight,
    required this.actionsTop,
  });

  factory PhoneGeometry.of({
    required Size screen,
    required EdgeInsets safe,
    required double uiScale,
  }) {
    final safeW = math.max(0.0, screen.width - safe.left - safe.right);
    final contentTop = safe.top;
    final contentHeight = math.max(0.0, screen.height - safe.top);
    final scale = uiScale.isFinite && uiScale > 0 ? uiScale : 1.0;
    final padH = math.max(12.0, 14.0 * scale);
    final topBarH = math.max(52.0, 56.0 * scale);
    final bottom = math.max(0.0, safe.bottom);
    final tabH = math.max(54.0, 60.0 * scale) + bottom;
    // A landscape phone is only ~360 dp tall while the column stays 480 wide
    // or less: cap the width by the height left after the bars and the action
    // row, so the agenda keeps a scrollable strip instead of overflowing.
    final actionsMin = math.max(48.0, 48.0 * scale);
    final transportH = math.max(48.0, 48.0 * scale);
    final transportGap = 8.0 * scale;
    final verticalChrome =
        topBarH + tabH + actionsMin + transportH + transportGap * 2 + 24 * scale;
    final availableForVideo = math.max(80.0, contentHeight - verticalChrome);
    final widthFromHeight = availableForVideo * 16 / 9 + padH * 2;
    final contentW = math.min(
      math.min(safeW, maxContentWidth),
      math.max(260.0, widthFromHeight),
    );
    final contentLeft = safe.left + (safeW - contentW) / 2;
    final videoW = math.max(0.0, contentW - padH * 2);
    final videoH = videoW * 9 / 16;
    final videoTop = contentTop + topBarH + 2 * scale;
    final videoRect = Rect.fromLTWH(
      contentLeft + padH,
      videoTop,
      videoW,
      videoH,
    );
    return PhoneGeometry(
      scale: scale,
      contentLeft: contentLeft,
      contentTop: contentTop,
      contentWidth: contentW,
      contentHeight: contentHeight,
      horizontalPadding: padH,
      topBarHeight: topBarH,
      tabBarHeight: tabH,
      bottomInset: bottom,
      videoRect: videoRect,
      videoRadius: 14 * scale,
      transportGap: transportGap,
      transportHeight: transportH,
      actionsTop: videoRect.bottom + transportGap * 2 + transportH,
    );
  }

  /// Height the home tab leaves blank between the top bar and the transport
  /// bar so the video layer can sit in it (video top gap plus picture).
  double get homeVideoPlaceholderHeight =>
      math.max(0.0, videoRect.bottom - (contentTop + topBarHeight));
}
