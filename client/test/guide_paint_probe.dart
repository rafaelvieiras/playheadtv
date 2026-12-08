import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:client/widgets/guide_row_painter.dart';

/// The guide paints its rows, so a program is no longer a widget to look up by
/// key. These helpers read what the rows were told to draw and answer the same
/// questions the widget keys used to: does this program exist, where is it, and
/// is it the one the tap should land on.

List<PaintedCell> paintedCells(WidgetTester tester) => [
      for (final painted in tester.widgetList<CustomPaint>(find.byType(CustomPaint)))
        if (painted.painter is GuideRowPainter) ...(painted.painter as GuideRowPainter).cells,
    ];

/// Keys a cell used to answer to as a widget, so a test reads the same names.
List<String> paintedKeysOf(PaintedCell cell, {required DateTime now}) => [
      'epg-cell-${cell.channelId}-${cell.entryId}',
      if (cell.isEndedAt(now)) 'epg-cell-dim-${cell.entryId}',
      if (cell.progressAt(now) != null) 'epg-cell-progress-${cell.entryId}',
    ];

DateTime paintedNow(WidgetTester tester) {
  for (final painted in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
    final painter = painted.painter;
    if (painter is GuideRowPainter) return painter.now();
  }
  throw StateError('no painted guide row');
}

bool paintedHas(WidgetTester tester, String key) {
  final now = paintedNow(tester);
  return paintedCells(tester).any((c) => paintedKeysOf(c, now: now).contains(key));
}

PaintedCell paintedCell(WidgetTester tester, String key) {
  final now = paintedNow(tester);
  return paintedCells(tester).firstWhere(
    (c) => paintedKeysOf(c, now: now).contains(key),
    orElse: () => throw StateError('no painted cell for $key'),
  );
}

/// The painted rect is in the row canvas' own coordinates and the canvas is
/// translated by the scroll, so the canvas' origin has to be added back.
Rect paintedRect(WidgetTester tester, String key) {
  final cell = paintedCell(tester, key);
  final canvas = find.byKey(Key('epg-row-canvas-${cell.channelId}'));
  return cell.rect.shift(tester.getTopLeft(canvas));
}

int paintedCountWhere(WidgetTester tester, bool Function(PaintedCell cell) test) =>
    paintedCells(tester).where(test).length;

/// The column the guide draws the cell border over, or null when the row it is on
/// is not the focused one. The border is a layer of its own, so the cells the row
/// painted no longer carry the focus.
int? paintedFocusedCol(WidgetTester tester) {
  for (final painted in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
    final painter = painted.painter;
    if (painter is GuideFocusBorderPainter) return painter.col;
  }
  return null;
}
