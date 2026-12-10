// The guide paints its cells, so the things a widget used to guarantee for free
// have to be held here: text that cannot fit is not drawn, and the progress bar
// follows the clock instead of freezing at the value it was built with.
import 'dart:ui' as ui;

import 'package:client/epg_guide.dart';
import 'package:client/playhead_api.dart';
import 'package:client/widgets/guide_row_painter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2030, 1, 1, 12, 10);

  EpgEntry program(DateTime start, Duration length, {String title = 'Program'}) => EpgEntry(
    id: 'e-${start.millisecondsSinceEpoch}',
    kind: 'program',
    catalogItemId: 'item',
    startAt: start,
    endAt: start.add(length),
    title: title,
  );

  PaintedCell cellOf(EpgEntry entry, Rect rect) => PaintedCell(
    channelId: 'c0',
    entryId: entry.id,
    col: 0,
    cell: GuideCell(entry),
    rect: rect,
    title: entry.title ?? '',
    showsTitle: true,
  );

  GuideRowPainter painterOf(List<PaintedCell> cells) => GuideRowPainter(
    cells: cells,
    scale: 1,
    showTitles: true,
    now: () => now,
    titleStyle: const TextStyle(color: Colors.white, fontSize: 16),
    textScaler: TextScaler.noScaling,
  );

  void paint(GuideRowPainter painter) {
    final recorder = ui.PictureRecorder();
    painter.paint(Canvas(recorder), const Size(1280, 48));
    recorder.endRecording().dispose();
  }

  test('a cell too narrow for a title draws none of it', () {
    GuideRowPainter.clearTitleCache();
    // A three-minute program on a television is a few pixels wide. Its title used
    // to be laid out at a negative width, which is not a narrow paragraph: it laid
    // the whole title out and painted it across the neighbouring cells.
    final narrow = cellOf(program(now, const Duration(minutes: 3), title: 'A Long Program Title'), const Rect.fromLTWH(0, 4, 6, 32));
    final wide = cellOf(program(now, const Duration(minutes: 60), title: 'A Long Program Title'), const Rect.fromLTWH(10, 4, 200, 32));
    expect(() => paint(painterOf([narrow, wide])), returnsNormally);
    expect(GuideRowPainter.titleCacheSize, 1, reason: 'only the cell that can show a title pays for it');
  });

  test('every cell of a row paints even when one of them cannot show its title', () {
    final cells = [
      cellOf(program(now, const Duration(minutes: 3)), const Rect.fromLTWH(0, 4, 5, 32)),
      cellOf(program(now.add(const Duration(minutes: 3)), const Duration(minutes: 3)), const Rect.fromLTWH(5, 4, 5, 32)),
      cellOf(program(now.add(const Duration(minutes: 6)), const Duration(minutes: 60)), const Rect.fromLTWH(10, 4, 190, 32)),
    ];
    expect(() => paint(painterOf(cells)), returnsNormally);
  });

  test('the progress of a program on air follows the clock', () {
    // Eleven twenty to twelve forty, and it is twelve ten: three fifths of it has
    // aired. The widget version painted the value captured when the cell was
    // built, which is how a golden ended up recording a fifth.
    final entry = program(DateTime.utc(2030, 1, 1, 11, 20), const Duration(minutes: 80));
    final cell = cellOf(entry, const Rect.fromLTWH(0, 4, 200, 32));
    expect(cell.progressAt(now), closeTo(0.625, 0.001));
    expect(cell.progressAt(DateTime.utc(2030, 1, 1, 11, 0)), isNull, reason: 'not started yet');
    expect(cell.progressAt(DateTime.utc(2030, 1, 1, 13, 0)), isNull, reason: 'already over');
  });

  test('a program that already aired is marked ended, one ahead is not', () {
    final aired = cellOf(program(DateTime.utc(2030, 1, 1, 10, 0), const Duration(minutes: 30)), Rect.zero);
    final ahead = cellOf(program(DateTime.utc(2030, 1, 1, 13, 0), const Duration(minutes: 30)), Rect.zero);
    expect(aired.isEndedAt(now), isTrue);
    expect(ahead.isEndedAt(now), isFalse);
  });
  test('a "No programming" cell breaks at its space instead of inside the word', () {
    GuideRowPainter.clearTitleCache();
    // Twelve minutes across a television's guide leaves about 35 logical pixels
    // of text: "programming" alone does not fit, and the two-line layout broke it
    // where the room ran out ("No progr" over "amming"). The label breaks at its
    // own space instead, so the second line is cut at its end like any long word.
    final start = now.subtract(const Duration(minutes: 5));
    final filler = EpgEntry(
      id: 'np',
      kind: 'fallback',
      catalogItemId: 'ident',
      startAt: start,
      endAt: start.add(const Duration(seconds: 5)),
    );
    final nothingScheduled = GuideCell(filler)
      ..noProgramming = true
      ..displayEnd = start.add(const Duration(minutes: 12));
    final cell = PaintedCell(
      channelId: 'c0',
      entryId: filler.id,
      col: 0,
      cell: nothingScheduled,
      rect: const Rect.fromLTWH(0, 4, 51, 40),
      title: nothingScheduled.displayTitle,
      showsTitle: true,
    );
    expect(cell.title, noProgrammingLabel);
    expect(() => paint(painterOf([cell])), returnsNormally);
    expect(
      GuideRowPainter.titleCacheTexts,
      contains('No\nprogramming'),
      reason: 'the label is broken at its space, not inside the word',
    );

    // A cell wide enough for the whole label keeps it on one line: a long block
    // of airtime with nothing scheduled is not an excuse for a broken one.
    final wideCell = PaintedCell(
      channelId: 'c0',
      entryId: filler.id,
      col: 1,
      cell: nothingScheduled,
      rect: const Rect.fromLTWH(60, 4, 400, 40),
      title: nothingScheduled.displayTitle,
      showsTitle: true,
    );
    GuideRowPainter.clearTitleCache();
    expect(() => paint(painterOf([wideCell])), returnsNormally);
    expect(GuideRowPainter.titleCacheTexts, [noProgrammingLabel]);

    final long = cellOf(
      program(now, const Duration(minutes: 12), title: 'A Program Title That Does Not Fit'),
      const Rect.fromLTWH(0, 4, 51, 40),
    );
    GuideRowPainter.clearTitleCache();
    expect(() => paint(painterOf([long])), returnsNormally);
    expect(
      GuideRowPainter.titleCacheTexts,
      ['A Program Title That Does Not Fit'],
      reason: 'a program keeps its own text and is ellipsized',
    );
  });
}
