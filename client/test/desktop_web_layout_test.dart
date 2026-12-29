import 'dart:ui' show Rect, Size;

import 'package:client/ui/desktop_web_layout.dart';
import 'package:flutter/widgets.dart' show EdgeInsets;
import 'package:flutter_test/flutter_test.dart';

DesktopWebGeometry _geo(double w, double h, {double scale = 1.0}) =>
    DesktopWebGeometry.of(
      screen: Size(w, h),
      safe: EdgeInsets.zero,
      uiScale: scale,
    );

void main() {
  group('DesktopWebGeometry breakpoints', () {
    test('1440x900 expands the nav and shows the context rail', () {
      final g = _geo(1440, 900);
      expect(g.navExpanded, isTrue);
      expect(g.navWidth, 220);
      expect(g.showRail, isTrue);
      expect(g.railWidth, 304);
      expect(g.showStrip, isFalse);
      expect(g.railRect, isNotNull);
      expect(g.stageRect.width, closeTo(848, 0.01));
      expect(g.videoRect.width / g.videoRect.height, closeTo(16 / 9, 0.001));
      expect(g.videoRect.width, closeTo(848, 0.01));
      expect(g.videoRect.top, greaterThanOrEqualTo(g.topBarRect.bottom));
      expect(g.transportRect.top, closeTo(g.videoRect.bottom + 8, 0.01));
      expect(g.actionsRect.top, closeTo(g.transportRect.bottom + 8, 0.01));
      expect(g.transportRect.width, closeTo(g.videoRect.width, 0.01));
      expect(g.actionsRect.width, closeTo(g.videoRect.width, 0.01));
    });

    test('1200-1439 uses the icon nav and keeps the rail', () {
      final g = _geo(1280, 720);
      expect(g.navExpanded, isFalse);
      expect(g.navWidth, 72);
      expect(g.showRail, isTrue);
      expect(g.railWidth, 304);
      expect(g.showStrip, isFalse);
      expect(g.videoRect.width / g.videoRect.height, closeTo(16 / 9, 0.001));
    });

    test('wide screens widen the rail; ultrawide caps the video by height', () {
      final wide = _geo(1920, 1080);
      expect(wide.navExpanded, isTrue);
      expect(wide.navWidth, 220);
      expect(wide.railWidth, 360);
      expect(wide.videoRect.width, closeTo(1272, 0.01));
      expect(wide.videoRect.height, closeTo(1272 * 9 / 16, 0.01));

      final ultra = _geo(2560, 1080);
      expect(ultra.railWidth, 360);
      expect(ultra.videoRect.width, lessThan(ultra.stageRect.width));
      expect(ultra.videoRect.height, lessThanOrEqualTo(ultra.stageRect.height));
      expect(ultra.videoRect.width / ultra.videoRect.height, closeTo(16 / 9, 0.001));
      // Centered horizontally in the stage.
      expect(
        (ultra.videoRect.left - ultra.stageRect.left) -
            (ultra.stageRect.right - ultra.videoRect.right),
        closeTo(0, 0.01),
      );
    });

    test('below 1200 drops the rail and shows the channel strip', () {
      final g = _geo(1024, 768);
      expect(g.navExpanded, isFalse);
      expect(g.navWidth, 72);
      expect(g.showRail, isFalse);
      expect(g.railRect, isNull);
      expect(g.showStrip, isTrue);
      expect(g.stripRect, isNotNull);
      expect(g.stripRect!.top, closeTo(g.actionsRect.bottom + 8, 0.01));
      expect(g.stripRect!.height, 100);
      expect(g.videoRect.width / g.videoRect.height, closeTo(16 / 9, 0.001));
    });

    test('short windows keep the column inside the stage and drop the strip if needed', () {
      final g = _geo(1440, 500);
      expect(g.showRail, isTrue);
      expect(g.showStrip, isFalse);
      expect(g.videoRect.top, greaterThanOrEqualTo(g.stageRect.top));
      expect(g.actionsRect.bottom, lessThanOrEqualTo(g.stageRect.bottom + 0.01));
    });

    test('smallest desktop-web viewport and UI scale still produce finite rects', () {
      for (final scale in [1.0, 1.15, 1.3]) {
        for (final size in [
          const Size(500, 800),
          const Size(500, 500),
          const Size(800, 600),
          const Size(1440, 500),
          const Size(2560, 1080),
        ]) {
          final g = DesktopWebGeometry.of(
            screen: size,
            safe: EdgeInsets.zero,
            uiScale: scale,
          );
          for (final rect in [
            g.videoRect,
            g.transportRect,
            g.actionsRect,
            g.guideRect,
          ]) {
            expect(rect.width.isFinite && rect.width >= 0, isTrue, reason: '$size x $scale');
            expect(rect.height.isFinite && rect.height >= 0, isTrue, reason: '$size x $scale');
            expect(rect.left.isFinite && rect.top.isFinite, isTrue, reason: '$size x $scale');
          }
          expect(g.videoRect.left, greaterThanOrEqualTo(0));
          expect(g.videoRect.right, lessThanOrEqualTo(size.width + 0.01));
          expect(g.actionsRect.bottom, lessThanOrEqualTo(size.height + 0.01));
          if (g.videoRect.height > 0) {
            expect(g.videoRect.width / g.videoRect.height, closeTo(16 / 9, 0.002));
          }
        }
      }
    });

    test('narrow nav widths follow the effective width breakpoints', () {
      expect(_geo(900, 700).navWidth, 72);
      expect(_geo(899, 700).navWidth, 64);
      expect(_geo(640, 700).navWidth, 64);
      expect(_geo(639, 700).navWidth, 56);
    });
  });

  group('desktopWebVideoPlacement', () {
    final g = _geo(1440, 900);

    test('Watch shows the video at the stage rect', () {
      final p = desktopWebVideoPlacement(
        geometry: g,
        section: DesktopWebSection.watch,
        guideOpen: false,
        previewRect: null,
        thumbnailEnabled: true,
      );
      expect(p.rect, g.videoRect);
      expect(p.opacity, 1);
    });

    test('Guide with a preview moves the picture to the preview slot', () {
      final preview = const Rect.fromLTWH(12, 20, 160, 90);
      final p = desktopWebVideoPlacement(
        geometry: g,
        section: DesktopWebSection.guide,
        guideOpen: true,
        previewRect: preview,
        thumbnailEnabled: true,
      );
      expect(p.rect, preview.shift(g.guideRect.topLeft));
      expect(p.opacity, 1);
    });

    test('Guide without a preview and other sections hide the video at its place', () {
      for (final section in [
        DesktopWebSection.guide,
        DesktopWebSection.channels,
        DesktopWebSection.settings,
      ]) {
        final p = desktopWebVideoPlacement(
          geometry: g,
          section: section,
          guideOpen: section == DesktopWebSection.guide,
          previewRect: const Rect.fromLTWH(0, 0, 160, 90),
          thumbnailEnabled: false,
        );
        expect(p.rect, g.videoRect, reason: '$section');
        expect(p.opacity, 0, reason: '$section');
      }
    });
  });
}
