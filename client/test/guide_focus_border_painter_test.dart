import 'dart:ui' as ui;
import 'package:client/widgets/guide_row_painter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// The focus frame marks what the viewer sees of the cell, so it is the cell cut
/// to the visible window and not the cell cut to the drawn range: a cell that
/// runs past the right edge of the window would put its right stroke off the
/// screen, and the frame would read as open. The stroke is also centred on the
/// path, so half of it falls outside whatever it is cut to; the painter insets it
/// by half its width.
void main() {
  const w = 200;
  const h = 76;

  Future<({bool Function(int, int) white, int width, int height})> render(
    WidgetTester tester, {
    required Rect cell,
    required double windowStart,
    required double spanPx,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(w * 2.0, h * 2.0);
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox(
              width: w.toDouble(),
              height: h.toDouble(),
              child: CustomPaint(
                painter: GuideFocusBorderPainter(
                  col: 0,
                  scale: 1,
                  cell: cell,
                  windowStart: () => windowStart,
                  spanPx: spanPx,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final boundary = tester.renderObject(find.byKey(key)) as RenderRepaintBoundary;
    final result = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return (data!.buffer.asUint8List(), image.width, image.height);
    });
    final data = result!.$1;
    final iw = result.$2;
    final ih = result.$3;
    bool white(int x, int y) {
      final i = (y * iw + x) * 4;
      final r = data[i], g = data[i + 1], b = data[i + 2];
      // The redesign focus frame uses the ice accent (#9FD0E6), not white.
      return r >= 130 && r <= 190 && g >= 180 && g <= 235 && b >= 205 && b <= 255;
    }

    return (white: white, width: iw, height: ih);
  }

  bool anyIn(bool Function(int, int) white, Iterable<int> xs, int y) =>
      xs.any((x) => white(x, y));

  bool anyY(bool Function(int, int) white, Iterable<int> ys, int x) =>
      ys.any((y) => white(x, y));

  testWidgets('a cell inside the window has all four sides on its own edges', (
    tester,
  ) async {
    const cell = Rect.fromLTWH(20, 10, 120, 56);
    final r = await render(tester, cell: cell, windowStart: 0, spanPx: w.toDouble());
    final midY = 10 + 28;
    final midX = 20 + 60;
    expect(anyIn(r.white, [18, 19, 20, 21, 22], midY), isTrue, reason: 'left side not painted');
    expect(anyIn(r.white, [138, 139, 140, 141, 142], midY), isTrue, reason: 'right side not painted');
    expect(anyY(r.white, [8, 9, 10, 11, 12], midX), isTrue, reason: 'top side not painted');
    expect(anyY(r.white, [64, 65, 66, 67, 68], midX), isTrue, reason: 'bottom side not painted');
  });

  testWidgets('a cell that runs past the window closes on the window edge', (
    tester,
  ) async {
    // The cell is 300 wide and the window 180: 120 of it are past the edge.
    const cell = Rect.fromLTWH(20, 10, 300, 56);
    final r = await render(tester, cell: cell, windowStart: 20, spanPx: 180);
    final midY = 10 + 28;
    expect(anyIn(r.white, [18, 19, 20, 21, 22], midY), isTrue, reason: 'left side not painted');
    expect(
      anyIn(r.white, [196, 197, 198, 199], midY),
      isTrue,
      reason: 'the frame does not close on the right edge of the window (window ends at 200)',
    );
    expect(
      anyIn(r.white, [0, 1, 2], midY),
      isFalse,
      reason: 'nothing is painted before the window',
    );
  });

  testWidgets('a cell that started before the window closes on the left edge', (
    tester,
  ) async {
    const cell = Rect.fromLTWH(-60, 10, 200, 56);
    final r = await render(tester, cell: cell, windowStart: 0, spanPx: w.toDouble());
    final midY = 10 + 28;
    expect(anyIn(r.white, [0, 1, 2, 3], midY), isTrue, reason: 'left side not painted');
    expect(anyIn(r.white, [138, 139, 140, 141, 142], midY), isTrue, reason: 'right side not painted');
  });
}
