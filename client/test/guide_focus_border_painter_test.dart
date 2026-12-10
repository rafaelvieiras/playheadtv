import 'dart:ui' as ui;
import 'package:client/widgets/guide_row_painter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// The focus frame is a stroke centred on the cell's rect: half of it sits
/// outside the cell, and a stroke drawn on the cell's right edge is lost to
/// whatever clips the row — the frame then reads as open and the row looks like
/// it runs off the screen. The painter insets the stroke by half its width so no
/// side depends on what is outside the cell.
void main() {
  testWidgets('all four sides of the frame are painted inside the cell', (
    tester,
  ) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox(
              width: 200,
              height: 76,
              child: CustomPaint(
                painter: GuideFocusBorderPainter(col: 0, scale: 1),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final boundary =
        tester.renderObject(find.byKey(key)) as RenderRepaintBoundary;
    final result = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return (data!.buffer.asUint8List(), image.width, image.height);
    });
    final data = result!.$1;
    final w = result.$2;
    final h = result.$3;
    bool whiteAt(int x, int y) {
      final i = (y * w + x) * 4;
      return data[i] > 235 && data[i + 1] > 235 && data[i + 2] > 235;
    }

    final midY = h ~/ 2;
    final midX = w ~/ 2;
    expect(
      [for (var x = 0; x < 6; x++) whiteAt(x, midY)].any((v) => v),
      isTrue,
      reason: 'left side not painted',
    );
    expect(
      [for (var x = w - 6; x < w; x++) whiteAt(x, midY)].any((v) => v),
      isTrue,
      reason: 'right side not painted',
    );
    expect(
      [for (var y = 0; y < 6; y++) whiteAt(midX, y)].any((v) => v),
      isTrue,
      reason: 'top side not painted',
    );
    expect(
      [for (var y = h - 6; y < h; y++) whiteAt(midX, y)].any((v) => v),
      isTrue,
      reason: 'bottom side not painted',
    );
  });
}
