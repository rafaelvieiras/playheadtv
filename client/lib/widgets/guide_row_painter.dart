import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../epg_guide.dart';
import '../log/diag.dart';
import '../ui/guide_palette.dart';

/// One program of a row as the row painter draws it: where it lands and which
/// entry it is. It replaces the cell widget, so the tests read this list instead
/// of looking for a widget by key.
///
/// The focus is deliberately not here. Baked in, it made the cell list change on
/// every horizontal move, so the row was rebuilt and repainted for a border that
/// moves one cell — and on a press that also crossed the built window that was
/// two repaints of a whole row of text. The painter takes the focused column as a
/// parameter instead, and the cells are the same list whatever the focus is.
@immutable
class PaintedCell {
  const PaintedCell({
    required this.channelId,
    required this.entryId,
    required this.col,
    required this.cell,
    required this.rect,
    required this.title,
    required this.showsTitle,
  });

  final String channelId;
  final String entryId;
  final int col;
  final GuideCell cell;

  /// Position in the row canvas' own coordinates, which the scroll translates.
  final Rect rect;
  final String title;

  /// Whether the title is drawn: a cell outside the rows that show titles still
  /// carries its text, it just is not painted. False when the row's titles are off.
  final bool showsTitle;

  bool isLiveAt(DateTime now) => cell.isLiveAt(now);
  bool isEndedAt(DateTime now) => !now.isBefore(cell.displayEnd);

  /// How much of the program has aired, 0 to 1, or null when it is not on air.
  double? progressAt(DateTime now) {
    if (!cell.isLiveAt(now)) return null;
    final total = cell.displayEnd.difference(cell.displayStart).inMilliseconds;
    if (total <= 0) return 1;
    return (now.difference(cell.displayStart).inMilliseconds / total).clamp(0.0, 1.0);
  }

  @override
  String toString() => 'PaintedCell($channelId/$entryId @ $rect)';
}

/// Temporary ceiling measurement: paints the rows as plain fills, with no border,
/// no title, no progress and no wash. It answers "how much of the pan is drawing
/// the contents" against "how much is moving them".
const bool plainPanProbe = bool.fromEnvironment('PLAYHEADTV_EPG_PLAIN_PAN');

/// Second ceiling: drops the per-row `RepaintBoundary`, so the whole grid is one
/// layer instead of one per row. It answers whether the layer-per-row is what the
/// raster cannot afford while the grid moves.
const bool singleLayerProbe = bool.fromEnvironment('PLAYHEADTV_EPG_SINGLE_LAYER');

/// Paints every program of one guide row.
///
/// A cell used to be a widget tree — a positioned box, a gesture detector, a focus
/// selector, a decorated container, a stack holding progress and a title — and a
/// screen of them cost about 180 ms of the opening frame on a television box.
/// Trimming three widgets off a cell changed nothing; painting a plain colour where
/// the contents were saved 80-110 ms. So the row is one render object now, and the
/// camera work (the scroll) still only translates it.
class GuideRowPainter extends CustomPainter {
  GuideRowPainter({
    required this.cells,
    required this.scale,
    required this.showTitles,
    required this.now,
    required this.titleStyle,
    required this.textScaler,
    this.generation = 0,
    this.palette = GuidePalette.tv,
    super.repaint,
  });

  /// Already positioned: the painter only draws what it is given.
  final List<PaintedCell> cells;
  final double scale;
  final bool showTitles;
  final DateTime Function() now;

  /// The style a plain `Text` would have used here, taken from the inherited
  /// default: family, line height and letter spacing decide where the second line
  /// lands and where the ellipsis cuts, and guessing them moved the text.
  final TextStyle titleStyle;

  /// The reader's text scaling, which `Text` applies and a bare `TextPainter`
  /// does not: without it the ellipsis cuts at a different place than before.
  final TextScaler textScaler;

  /// Bumped when the clock crosses an instant where a program starts or ends, which
  /// is the only moment the wash over an aired program has to move. The tick that
  /// moves the progress bar does not touch this painter at all: it paints a layer of
  /// its own, `GuideProgressPainter`.
  final int generation;

  /// The colours and strokes of the layout family this row is drawn for.
  final GuidePalette palette;

  // Paragraphs are the expensive part of text on a slow box — about a millisecond
  // each there. The same program at the same width comes back on the next row or
  // the next open, so the laid-out paragraph is kept instead of reshaped.
  static final Map<String, TextPainter> _titles = {};
  static final Map<String, double> _widths = {};

  /// The width [text] needs on one line, so a caller can ask whether a cell is
  /// wide enough for it before choosing how to break it.
  static double _widthOf(String text, TextStyle style, TextScaler scaler) {
    final key = '${style.fontSize}|${style.fontFamily}|${style.height}|'
        '${style.letterSpacing}|${scaler.scale(100)}|$text';
    final held = _widths[key];
    if (held != null) return held;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
    final width = painter.width;
    painter.dispose();
    if (_widths.length > 600) _widths.remove(_widths.keys.first);
    _widths[key] = width;
    return width;
  }

  /// [text] with its first space turned into a line break: what a
  /// "No programming" label gets when the cell is narrower than the label.
  ///
  /// A word wider than the cell does not wrap at the space it follows — the
  /// layout breaks it wherever it runs out of room, which read "No progr" over
  /// "amming" in a twelve-minute cell, and the two lines did fit, so nothing was
  /// ever reported as truncated. Forced at the space, the cell reads "No" over
  /// "progr…": the label is still a label, cut only where a label is allowed to
  /// be cut.
  static String _brokenAtSpace(String text) {
    final space = text.indexOf(' ');
    if (space <= 0) return text;
    return '${text.substring(0, space)}\n${text.substring(space + 1)}';
  }

  static TextPainter _titleOf(
    String text,
    double width,
    TextStyle style,
    TextScaler scaler,
    GuidePalette palette,
  ) {
    final key = '${identityHashCode(palette)}|${width.round()}|${style.fontSize}|${style.fontFamily}|${style.height}|'
        '${style.letterSpacing}|${style.color?.toARGB32()}|${scaler.scale(100)}|$text';
    final held = _titles[key];
    if (held != null) return held;
    assert(width > 0, 'a paragraph needs a positive width, got $width');
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 2,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout(maxWidth: width);
    if (_titles.length > 600) _titles.remove(_titles.keys.first);
    _titles[key] = painter;
    return painter;
  }

  @visibleForTesting
  static void clearTitleCache() {
    _titles.clear();
    _widths.clear();
  }

  @visibleForTesting
  static int get titleCacheSize => _titles.length;

  /// The text of every paragraph laid out since the cache was cleared, so a
  /// test can assert what a cell really wrote (not just that it painted).
  @visibleForTesting
  static List<String> get titleCacheTexts =>
      _titles.keys.map((k) => k.substring(k.lastIndexOf('|') + 1)).toList();

  /// The box painter Flutter itself used for a cell, kept per variant: the whole
  /// point of this change is that the picture did not move, and imitating
  /// `Container`'s border by hand moved it by a pixel.
  static final Map<Object, BoxPainter> _boxes = {};

  static BoxPainter _boxOf(bool focused, double scale, GuidePalette palette) {
    final key = '${identityHashCode(palette)}|${focused ? 1 : 0}|${(scale * 100).round()}';
    return _boxes[key] ??= BoxDecoration(
      color: palette.cellBackground,
      border: Border.all(
        color: focused ? palette.focusBorder : palette.cellBorder,
        width: (focused ? palette.focusBorderWidth : palette.cellBorderWidth) * scale,
      ),
      borderRadius: BorderRadius.circular(palette.cellRadius * scale),
    ).createBoxPainter(() {});
  }

  /// How many times a row was painted in this process. A test counts it to answer
  /// "does the guide repaint when nothing changed?" without a device.
  @visibleForTesting
  static int paints = 0;

  @override
  void paint(Canvas canvas, Size size) => Diag.track('guide.paint', () => _paint(canvas, size));

  void _paint(Canvas canvas, Size size) {
    paints++;
    if (cells.isEmpty) return;
    final at = now();
    final wash = Paint()..color = palette.endedWash;

    if (plainPanProbe) {
      for (final c in cells) {
        canvas.drawRect(c.rect, Paint()..color = palette.cellBackground);
      }
      return;
    }
    for (final c in cells) {
      final rect = c.rect;
      final insetPx = 1.0 * scale;
      // Same order the widget tree painted in: the decorated box, the progress
      // inside its content area, the title over that, and the wash for a program
      // that already aired last, so it sits over the text the way it used to.
      _boxOf(false, scale, palette).paint(
        canvas,
        rect.topLeft,
        ImageConfiguration(size: rect.size, devicePixelRatio: 1),
      );
      final content = rect.deflate(insetPx);
      // A three-minute program on a television leaves a cell a few pixels wide,
      // and the title's width would be negative: a negative `maxWidth` is not a
      // narrow paragraph, it lays the whole title out at its natural width and
      // paints it across its neighbours. Nothing is drawn that cannot fit.
      final titleWidth = content.width - 16 * scale;
      if (showTitles && c.showsTitle && c.title.isNotEmpty && titleWidth >= 8) {
        // A cell with nothing scheduled is labelled "No programming", and a
        // narrow cell cannot hold that label on one line: left to wrap, the
        // layout breaks "programming" wherever the room runs out ("No progr"
        // over "amming") because breaking inside the word still gives two lines
        // that fit. That label, and only that label, is measured first and
        // broken at its own space when it has to be. A program keeps its text
        // and its ellipsis.
        final titleTextStyle = c.cell.noProgramming
            ? titleStyle.copyWith(color: palette.noProgrammingText)
            : titleStyle;
        final text = c.cell.noProgramming &&
                _widthOf(c.title, titleStyle, textScaler) > titleWidth
            ? _titleOf(_brokenAtSpace(c.title), titleWidth, titleTextStyle, textScaler, palette)
            : _titleOf(c.title, titleWidth, titleTextStyle, textScaler, palette);
        text.paint(
          canvas,
          Offset(content.left + 8 * scale, content.top + (content.height - text.height) / 2),
        );
      }
      if (c.isEndedAt(at)) canvas.drawRect(content, wash);
    }
  }

  @override
  bool shouldRepaint(GuideRowPainter old) =>
      old.showTitles != showTitles ||
      old.titleStyle != titleStyle ||
      old.textScaler != textScaler ||
      old.generation != generation ||
      old.scale != scale ||
      old.palette != palette ||
      old.cells.length != cells.length ||
      // The list is rebuilt when the built window changes, so its identity is the
      // honest comparison.
      !identical(old.cells, cells);
}

/// Paints only what the clock moves while the guide sits still: the progress the
/// program on air has made, inside its own cell.
///
/// It is a render object of its own so the tick that moves it does not repaint the
/// rows. Before it existed the clock notified every row painter, and one guide on a
/// television box repainted eight rows — the whole grid — every ten seconds.
class GuideProgressPainter extends CustomPainter {
  GuideProgressPainter({
    required this.cells,
    required this.scale,
    required this.now,
    this.palette = GuidePalette.tv,
    super.repaint,
  });

  final List<PaintedCell> cells;
  final double scale;
  final DateTime Function() now;
  final GuidePalette palette;

  /// How many times the progress layer was painted. A test pairs it with
  /// `GuideRowPainter.paints`: the clock must move this one and leave the rows alone.
  @visibleForTesting
  static int paints = 0;

  @override
  void paint(Canvas canvas, Size size) => Diag.track('guide.paint', () => _paint(canvas, size));

  void _paint(Canvas canvas, Size size) {
    paints++;
    if (cells.isEmpty) return;
    final at = now();
    final bar = Paint()..color = palette.cellProgress;
    for (final c in cells) {
      final progress = c.progressAt(at);
      if (progress == null || progress <= 0) continue;
      final inset = 1.0 * scale;
      final content = c.rect.deflate(inset);
      canvas.drawRect(
        Rect.fromLTWH(content.left, content.top, content.width * progress, content.height),
        bar,
      );
    }
  }

  @override
  bool shouldRepaint(GuideProgressPainter old) =>
      old.scale != scale ||
      old.palette != palette ||
      !identical(old.cells, cells);
}

/// Draws the border of the focused cell, and nothing else.
///
/// It is its own render object for the same reason the progress bar is: the focus
/// moves one cell per key press, and painting that through the row painter meant
/// repainting a whole row of text — on a press that also crossed the built window,
/// twice. Here a press paints one rounded rectangle, and the row is left alone
/// unless the window itself changed (docs/PERFORMANCE.md).
///
/// The frame marks what the viewer sees of the cell, so it is the cell cut to the
/// visible window, not the cell cut to the drawn range. The two are not the same:
/// a cell that runs past the right edge of the window is drawn to the end of its
/// minutes, and a frame placed on that rect puts its right stroke outside the
/// window, where nobody sees it — the frame reads as open and the row looks like
/// it never closes. Cutting the frame to the window instead puts the stroke on
/// the edge of the screen, and the frame closes there. [windowStart] is read at
/// paint time because the window moves with the scroll while the cell does not.
class GuideFocusBorderPainter extends CustomPainter {
  GuideFocusBorderPainter({
    required this.col,
    required this.scale,
    this.cell,
    this.windowStart,
    this.spanPx,
    this.palette = GuidePalette.tv,
    super.repaint,
  });

  /// The column this border is drawn over. Read by the tests, which used to look
  /// for the border among the cells the row painted.
  final int col;
  final double scale;

  /// The focused cell, in the row's own coordinates. Null when nothing is
  /// focused, and then nothing is painted.
  final Rect? cell;

  /// Where the visible window starts in the row's coordinates, at paint time.
  final double Function()? windowStart;

  /// The width of the visible window.
  final double? spanPx;

  /// The colours and strokes of the layout family this frame is drawn for.
  final GuidePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = cell;
    if (rect == null) return;
    final stroke = palette.focusBorderWidth * scale;
    // The stroke is centred on the path: half of it would fall outside whatever
    // the frame is cut to. Inset by half, so a frame that ends on the edge of the
    // window still shows its whole right side instead of half of it.
    final inset = stroke / 2;
    final from = windowStart?.call() ?? 0;
    final width = spanPx ?? size.width;
    final left = math.max(rect.left, from + inset);
    final right = math.min(rect.right, from + width - inset);
    final top = rect.top + inset;
    final bottom = rect.bottom - inset;
    if (right - left < stroke || bottom - top < stroke) return;
    canvas.drawRRect(
      RRect.fromLTRBR(left, top, right, bottom, Radius.circular(palette.focusRadius * scale)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = palette.focusBorder,
    );
  }

  @override
  bool shouldRepaint(GuideFocusBorderPainter old) =>
      old.scale != scale ||
      old.col != col ||
      old.cell != cell ||
      old.spanPx != spanPx ||
      old.palette != palette;
}
