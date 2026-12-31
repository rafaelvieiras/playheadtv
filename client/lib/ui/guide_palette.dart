// The guide's visual palette, one const object per layout family.
//
// Same seam as `GuideMetrics`: the overlay asks for a palette instead of
// holding colour and stroke literals. Television (and native desktop) draws the
// redesign ink/ice language from `tv_theme.dart`: deep background, surface
// cards with hairline borders, ice accent and a 3 px accent focus frame.
//
// Desktop web draws the admin language the phone layout already uses
// (`phone_theme.dart`): ink background, surface cards with a hairline border,
// ice-blue accent, and a 2 px accent focus frame. The phone keeps the palette
// it has always drawn with.
import 'package:flutter/material.dart';

import '../tv/tv_theme.dart';
import 'form_factor.dart';
import 'phone_theme.dart';

@immutable
class GuidePalette {
  // Admin/shared theme tokens. On television these are the closest existing
  // literals (there is no admin theme); on desktop web they are the AdminColors
  // aliases from `phone_theme.dart`.
  final Color background;
  final Color surface;
  final Color surface2;
  final Color surface3;
  final Color line;
  final Color lineStrong;
  final Color text;
  final Color muted;
  final Color accent;
  final Color accentStrong;
  final Color primary;
  final Color onPrimary;
  final Color danger;

  // Live / warning pill tokens (the same values as the phone/admin theme).
  final Color livePillBackground;
  final Color livePillBorder;
  final Color liveText;
  final Color warnPillBackground;
  final Color warnPillBorder;
  final Color warnText;

  // Backdrop and general ink.
  final Color scrim;
  final Color ink;
  final Color transparent;

  // Header and separators.
  final Color headerBackground;
  final Color divider;

  // Program cells.
  final Color cellBackground;
  final Color cellBorder;
  final double cellBorderWidth;
  final double cellRadius;
  final Color focusBorder;
  final double focusBorderWidth;
  final double focusRadius;

  /// Translucent progress wash painted over a program that is on air.
  final Color cellProgress;

  /// Wash painted over a program that already aired.
  final Color endedWash;

  // Rows and the channel column.
  final Color rowFocusBackground;
  final Color channelPlayingBackground;
  final Color channelFocusedBackground;
  final Color activeChannelEdge;
  final double activeChannelEdgeWidth;

  // Text hierarchy.
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;

  /// Text colour for the "No programming" label a filler cell carries.
  final Color noProgrammingText;

  // Details panel.
  final Color detailsPanelFill;
  final Color detailsPanelBorder;
  final double detailsPanelBorderWidth;
  final Color detailsGradientStart;
  final Color detailsGradientEnd;

  // Details chips.
  final Color detailsChipBackground;
  final Color detailsChipBorder;
  final Color detailsChipText;
  final double detailsChipRadius;

  // Details time bar / progress track.
  final Color progressTrack;
  final Color progressFill;

  // Preview slot.
  final Color previewBorder;
  final double previewRadius;

  // Now line.
  final Color nowLine;
  final double nowLineWidth;

  const GuidePalette({
    required this.background,
    required this.surface,
    required this.surface2,
    required this.surface3,
    required this.line,
    required this.lineStrong,
    required this.text,
    required this.muted,
    required this.accent,
    required this.accentStrong,
    required this.primary,
    required this.onPrimary,
    required this.danger,
    required this.livePillBackground,
    required this.livePillBorder,
    required this.liveText,
    required this.warnPillBackground,
    required this.warnPillBorder,
    required this.warnText,
    required this.scrim,
    required this.ink,
    required this.transparent,
    required this.headerBackground,
    required this.divider,
    required this.cellBackground,
    required this.cellBorder,
    required this.cellBorderWidth,
    required this.cellRadius,
    required this.focusBorder,
    required this.focusBorderWidth,
    required this.focusRadius,
    required this.cellProgress,
    required this.endedWash,
    required this.rowFocusBackground,
    required this.channelPlayingBackground,
    required this.channelFocusedBackground,
    required this.activeChannelEdge,
    required this.activeChannelEdgeWidth,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.noProgrammingText,
    required this.detailsPanelFill,
    required this.detailsPanelBorder,
    required this.detailsPanelBorderWidth,
    required this.detailsGradientStart,
    required this.detailsGradientEnd,
    required this.detailsChipBackground,
    required this.detailsChipBorder,
    required this.detailsChipText,
    required this.detailsChipRadius,
    required this.progressTrack,
    required this.progressFill,
    required this.previewBorder,
    required this.previewRadius,
    required this.nowLine,
    required this.nowLineWidth,
  });

  /// Television and native desktop: the redesign ink/ice palette (Variant C of
  /// the mockups, reusing Variant B's Guide). Flat dark cells with a hairline
  /// line border and an ice accent focus frame, surface-style details panel and
  /// a danger-red now line.
  static const tv = GuidePalette(
    background: TvColors.deep,
    surface: TvColors.surface,
    surface2: TvColors.surface2,
    surface3: TvColors.surface3,
    line: TvColors.line,
    lineStrong: TvColors.lineStrong,
    text: TvColors.text,
    muted: TvColors.muted,
    accent: TvColors.accent,
    accentStrong: TvColors.accentStrong,
    primary: TvColors.primary,
    onPrimary: TvColors.onPrimary,
    danger: TvColors.danger,
    livePillBackground: TvColors.livePillBg,
    livePillBorder: TvColors.livePillLine,
    liveText: TvColors.liveText,
    warnPillBackground: TvColors.warnPillBg,
    warnPillBorder: TvColors.warnPillLine,
    warnText: TvColors.warnText,
    scrim: Color(0xE603080F),
    ink: TvColors.deep,
    transparent: Color(0x00000000),
    headerBackground: TvColors.surface,
    divider: TvColors.line,
    cellBackground: TvColors.surface2,
    cellBorder: TvColors.line,
    cellBorderWidth: 1,
    cellRadius: 8,
    focusBorder: TvColors.accent,
    focusBorderWidth: 3,
    focusRadius: 8,
    cellProgress: Color(0x339FD0E6),
    endedWash: Color(0x9903080F),
    rowFocusBackground: TvColors.surface3,
    channelPlayingBackground: Color(0x129FD0E6),
    channelFocusedBackground: Color(0x00000000),
    activeChannelEdge: TvColors.accent,
    activeChannelEdgeWidth: 4,
    textPrimary: TvColors.text,
    textSecondary: TvColors.muted,
    textMuted: TvColors.muted,
    noProgrammingText: TvColors.muted,
    detailsPanelFill: TvColors.surface,
    detailsPanelBorder: TvColors.line,
    detailsPanelBorderWidth: 1,
    detailsGradientStart: Color(0xE603080F),
    detailsGradientEnd: Color(0x6603080F),
    detailsChipBackground: TvColors.surface2,
    detailsChipBorder: TvColors.lineStrong,
    detailsChipText: TvColors.text,
    detailsChipRadius: 8,
    progressTrack: TvColors.line,
    progressFill: TvColors.accent,
    previewBorder: TvColors.lineStrong,
    previewRadius: 10,
    nowLine: TvColors.danger,
    nowLineWidth: 2,
  );

  /// Phone: the palette the handheld guide has always drawn with, unchanged.
  static const phone = GuidePalette(
    background: Color(0xFF000000),
    surface: Color(0xFF212121),
    surface2: Color(0xFF212121),
    surface3: Color(0xFF212121),
    line: Color(0x3DFFFFFF),
    lineStrong: Color(0x3DFFFFFF),
    text: Color(0xFFFFFFFF),
    muted: Color(0x62FFFFFF),
    accent: Color(0xFF4FC3F7),
    accentStrong: Color(0xFF4FC3F7),
    primary: Color(0xFFFFFFFF),
    onPrimary: Color(0xFF000000),
    danger: Color(0xFFFF5252),
    livePillBackground: PhoneColors.livePillBg,
    livePillBorder: PhoneColors.livePillLine,
    liveText: PhoneColors.liveText,
    warnPillBackground: PhoneColors.warnPillBg,
    warnPillBorder: PhoneColors.warnPillLine,
    warnText: PhoneColors.warnText,
    scrim: Color(0xE6000000),
    ink: Color(0xFF000000),
    transparent: Color(0x00000000),
    headerBackground: Color(0x00000000),
    divider: Color(0x3DFFFFFF),
    cellBackground: Color(0xFF212121),
    cellBorder: Color(0x3DFFFFFF),
    cellBorderWidth: 1,
    cellRadius: 4,
    focusBorder: Color(0xFFFFFFFF),
    focusBorderWidth: 3,
    focusRadius: 4,
    cellProgress: Color(0x1FFFFFFF),
    endedWash: Color(0x1AFFFFFF),
    rowFocusBackground: Color.from(alpha: 0.08, red: 1, green: 1, blue: 1),
    channelPlayingBackground: Color.from(alpha: 0.10, red: 1, green: 1, blue: 1),
    channelFocusedBackground: Color.from(alpha: 0.06, red: 1, green: 1, blue: 1),
    activeChannelEdge: Color(0xFF4FC3F7),
    activeChannelEdgeWidth: 4,
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xB3FFFFFF),
    textMuted: Color(0x62FFFFFF),
    noProgrammingText: Color(0xFFFFFFFF),
    detailsPanelFill: Color(0x73000000),
    detailsPanelBorder: Color(0x00000000),
    detailsPanelBorderWidth: 0,
    detailsGradientStart: Color.from(alpha: 0.93, red: 0, green: 0, blue: 0),
    detailsGradientEnd: Color.from(alpha: 0.62, red: 0, green: 0, blue: 0),
    detailsChipBackground: Color.from(alpha: 0.35, red: 0, green: 0, blue: 0),
    detailsChipBorder: Color(0x62FFFFFF),
    detailsChipText: Color(0xFFFFFFFF),
    detailsChipRadius: 3,
    progressTrack: Color(0x3DFFFFFF),
    progressFill: Color(0xFFFFFFFF),
    previewBorder: Color(0x3DFFFFFF),
    previewRadius: 6,
    nowLine: Color(0xFFFF5252),
    nowLineWidth: 2,
  );

  /// Desktop web: the admin palette (ink background, surface cards with a
  /// hairline border, ice-blue accent, danger-red now line).
  static const desktopWeb = GuidePalette(
    background: PhoneColors.bg,
    surface: PhoneColors.surface,
    surface2: PhoneColors.surface2,
    surface3: PhoneColors.surface3,
    line: PhoneColors.line,
    lineStrong: PhoneColors.lineStrong,
    text: PhoneColors.text,
    muted: PhoneColors.muted,
    accent: PhoneColors.accent,
    accentStrong: PhoneColors.accentStrong,
    primary: PhoneColors.primary,
    onPrimary: PhoneColors.onPrimary,
    danger: PhoneColors.danger,
    livePillBackground: PhoneColors.livePillBg,
    livePillBorder: PhoneColors.livePillLine,
    liveText: PhoneColors.liveText,
    warnPillBackground: PhoneColors.warnPillBg,
    warnPillBorder: PhoneColors.warnPillLine,
    warnText: PhoneColors.warnText,
    scrim: Color(0xE603080F),
    ink: PhoneColors.bg,
    transparent: Color(0x00000000),
    headerBackground: PhoneColors.surface,
    divider: PhoneColors.line,
    cellBackground: PhoneColors.surface,
    cellBorder: PhoneColors.line,
    cellBorderWidth: 1,
    cellRadius: 6,
    focusBorder: PhoneColors.accent,
    focusBorderWidth: 2,
    focusRadius: 6,
    cellProgress: Color(0x339FD0E6),
    endedWash: Color(0x9903080F),
    rowFocusBackground: PhoneColors.surface3,
    channelPlayingBackground: PhoneColors.surface3,
    channelFocusedBackground: PhoneColors.surface3,
    activeChannelEdge: PhoneColors.accent,
    activeChannelEdgeWidth: 4,
    textPrimary: PhoneColors.text,
    textSecondary: PhoneColors.muted,
    textMuted: PhoneColors.muted,
    noProgrammingText: PhoneColors.muted,
    detailsPanelFill: PhoneColors.surface,
    detailsPanelBorder: PhoneColors.line,
    detailsPanelBorderWidth: 1,
    detailsGradientStart: Color(0xED0A1421),
    detailsGradientEnd: Color(0x9E0A1421),
    detailsChipBackground: PhoneColors.surface2,
    detailsChipBorder: PhoneColors.lineStrong,
    detailsChipText: PhoneColors.text,
    detailsChipRadius: 6,
    progressTrack: PhoneColors.line,
    progressFill: PhoneColors.accent,
    previewBorder: PhoneColors.lineStrong,
    previewRadius: 6,
    nowLine: PhoneColors.danger,
    nowLineWidth: 2,
  );

  /// Each layout family gets its own palette: the redesign ink/ice one on
  /// television and native desktop, the admin one on desktop web, and the
  /// unchanged legacy one on phone.
  static GuidePalette of(ClientFormFactor formFactor) => switch (formFactor) {
    ClientFormFactor.desktopWeb => desktopWeb,
    ClientFormFactor.phone => phone,
    ClientFormFactor.tv => tv,
  };
}
