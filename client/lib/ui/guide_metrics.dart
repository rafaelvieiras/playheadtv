// The guide's design units, one const object per layout family.
//
// Same seam as `OsdMetrics`: the screen asks for a metrics object instead of
// branching on the form factor, and `GuideMetrics.tv` is the numbers the overlay
// has always used, so the television baselines stay byte-identical.
//
// Why the phone needs its own: the guide's cells are proportional. A fixed 220
// design px channel column and a 3 h span put a half-hour program at 24 dp on a
// 360 dp-wide screen — narrower than any touch target and too narrow for a
// title. Shrinking the column and the span is the whole fix: the grid keeps its
// proportions and the cells come back to ~90 dp in portrait, ~230 dp in
// landscape.
import 'form_factor.dart';

class GuideMetrics {
  /// How much of the time axis is on screen at once.
  final Duration visibleSpan;

  /// The channel column: a small number, the logo when the channel has one, and
  /// the name clipped after them.
  final double channelColumnWidth;

  /// One channel row.
  final double rowHeight;

  /// Whether the channel column shows the channel's name next to its number. A
  /// phone drops it: the column is 72 px there, and a name clipped to two
  /// characters reads worse than no name at all.
  final bool channelName;

  /// The header above the grid (date label and the time ticks).
  final double headerHeight;

  /// How many lines of synopsis the details panel shows in its compact form.
  /// The panel sits above the grid, so every line it keeps costs a row of
  /// programs: a phone has far less height to spare than a television.
  final int detailsSynopsisLines;

  /// A multiplier for the details panel's own type and padding (a phone draws it
  /// smaller, for the same reason).
  final double detailsScale;

  /// The details panel's padding, in the panel's own design units (multiplied by
  /// [detailsScale] and the app's UI scale). The preview slot is measured
  /// against it, so it lives here rather than as a literal in the panel.
  final double detailsPaddingH;
  final double detailsPaddingV;

  /// Height of the live preview inside the details panel (16:9 is derived). Zero
  /// on a phone: the panel is 360 dp wide, and a 16:9 box would leave the text
  /// barely 150 dp, which reads worse than no preview at all.
  final double detailsPreviewHeight;

  /// Gap between the panel's text and the preview.
  final double detailsPreviewGap;

  /// Width of the details panel when it sits beside the grid (television and
  /// native desktop); unused by the phone layout, which places it above.
  final double detailsPanelWidth;

  const GuideMetrics({
    required this.visibleSpan,
    required this.channelColumnWidth,
    required this.rowHeight,
    required this.headerHeight,
    this.detailsSynopsisLines = 2,
    this.detailsScale = 1,
    this.channelName = true,
    this.detailsPaddingH = 22,
    this.detailsPaddingV = 14,
    this.detailsPreviewHeight = 170,
    this.detailsPreviewGap = 18,
    this.detailsPanelWidth = 380,
  });

  /// Television and native desktop: the redesign's three-column guide. A 280 px
  /// channel column and a 56 px header match the mockup; the details panel is a
  /// 380 px column beside the grid with a 16:9 preview at the top and three
  /// lines of synopsis.
  static const tv = GuideMetrics(
    visibleSpan: Duration(hours: 3),
    channelColumnWidth: 280,
    rowHeight: 84,
    headerHeight: 56,
    detailsSynopsisLines: 3,
    detailsScale: 1.0,
    channelName: true,
    detailsPaddingH: 18,
    detailsPaddingV: 18,
    detailsPreviewHeight: 160,
    detailsPreviewGap: 14,
    detailsPanelWidth: 380,
  );

  /// 90 minutes on screen at once, a 72 px channel column (number and logo), the
  /// same row height as a television — a list of channels is no more compact on
  /// a phone, and 84 px is a comfortable row.
  static const phone = GuideMetrics(
    visibleSpan: Duration(minutes: 90),
    channelColumnWidth: 72,
    rowHeight: 84,
    headerHeight: 44,
    detailsSynopsisLines: 2,
    detailsScale: 0.82,
    channelName: false,
    detailsPreviewHeight: 0,
  );

  /// Desktop web: a three-hour span and a 236 px channel column fit a wide
  /// browser viewport, and a 76 px row is a little tighter than the television's
  /// 84 px. The details panel keeps the television's typography and adds a
  /// 16:9 preview slot sized for the sidebar layout.
  static const desktopWeb = GuideMetrics(
    visibleSpan: Duration(hours: 3),
    channelColumnWidth: 236,
    rowHeight: 76,
    headerHeight: 44,
    detailsSynopsisLines: 2,
    detailsScale: 1.0,
    channelName: true,
    detailsPaddingH: 22,
    detailsPaddingV: 14,
    detailsPreviewHeight: 168,
    detailsPreviewGap: 18,
  );

  static GuideMetrics of(ClientFormFactor formFactor) => switch (formFactor) {
    ClientFormFactor.desktopWeb => desktopWeb,
    ClientFormFactor.phone => phone,
    ClientFormFactor.tv => tv,
  };
}
