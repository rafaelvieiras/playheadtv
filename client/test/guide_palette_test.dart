// The guide's visual palette seam: television keeps every literal it had, while
// desktop web draws the admin language from `phone_theme.dart`. The painters
// carry the palette, so a change of palette is a repaint and never a stale
// cached box or paragraph.
import 'dart:ui' as ui;

import 'guide_paint_probe.dart';
import 'package:client/epg_guide.dart';
import 'package:client/playhead_api.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/guide_metrics.dart';
import 'package:client/ui/guide_palette.dart';
import 'package:client/ui/phone_theme.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/epg_overlay.dart';
import 'package:client/widgets/guide_row_painter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });
  tearDown(() => ClientFormFactorState.notifier.value = ClientFormFactor.tv);

  group('GuidePalette.tv', () {
    test('uses the redesign ink/ice palette', () {
      const p = GuidePalette.tv;
      expect(p.background, const Color(0xFF03080F));
      expect(p.scrim, const Color(0xE603080F));
      expect(p.ink, const Color(0xFF03080F));
      expect(p.headerBackground, const Color(0xFF0A1421));
      expect(p.divider, const Color(0xFF1C2B3D));

      expect(p.cellBackground, const Color(0xFF101C2B));
      expect(p.cellBorder, const Color(0xFF1C2B3D));
      expect(p.cellBorderWidth, 1);
      expect(p.cellRadius, 8);
      expect(p.cellProgress, const Color(0x339FD0E6));
      expect(p.endedWash, const Color(0x9903080F));

      expect(p.focusBorder, const Color(0xFF9FD0E6));
      expect(p.focusBorderWidth, 3);
      expect(p.focusRadius, 8);

      expect(p.rowFocusBackground, const Color(0xFF14202F));
      expect(p.channelPlayingBackground, const Color(0x129FD0E6));
      expect(p.channelFocusedBackground, const Color(0x00000000));
      expect(p.activeChannelEdge, const Color(0xFF9FD0E6));
      expect(p.activeChannelEdgeWidth, 4);

      expect(p.textPrimary, const Color(0xFFEEF1F3));
      expect(p.textSecondary, const Color(0xFF90A4B8));
      expect(p.textMuted, const Color(0xFF90A4B8));
      expect(p.noProgrammingText, const Color(0xFF90A4B8));

      expect(p.detailsPanelFill, const Color(0xFF0A1421));
      expect(p.detailsPanelBorderWidth, 1);
      expect(p.detailsGradientStart, const Color(0xE603080F));
      expect(p.detailsGradientEnd, const Color(0x6603080F));
      expect(p.detailsChipBackground, const Color(0xFF101C2B));
      expect(p.detailsChipBorder, const Color(0xFF24374D));
      expect(p.detailsChipText, const Color(0xFFEEF1F3));
      expect(p.detailsChipRadius, 8);

      expect(p.progressTrack, const Color(0xFF1C2B3D));
      expect(p.progressFill, const Color(0xFF9FD0E6));
      expect(p.previewBorder, const Color(0xFF24374D));
      expect(p.previewRadius, 10);
      expect(p.nowLine, const Color(0xFFFF5B52));
      expect(p.nowLineWidth, 2);

      expect(GuidePalette.of(ClientFormFactor.tv), same(GuidePalette.tv));
    });

    test('phone keeps the legacy guide palette', () {
      const p = GuidePalette.phone;
      expect(p.background, const Color(0xFF000000));
      expect(p.scrim, const Color(0xE6000000));
      expect(p.ink, const Color(0xFF000000));
      expect(p.headerBackground, const Color(0x00000000));
      expect(p.divider, const Color(0x3DFFFFFF));
      expect(p.cellBackground, const Color(0xFF212121));
      expect(p.cellBorder, const Color(0x3DFFFFFF));
      expect(p.cellBorderWidth, 1);
      expect(p.cellRadius, 4);
      expect(p.cellProgress, const Color(0x1FFFFFFF));
      expect(p.endedWash, const Color(0x1AFFFFFF));
      expect(p.focusBorder, const Color(0xFFFFFFFF));
      expect(p.focusBorderWidth, 3);
      expect(p.focusRadius, 4);
      expect(p.rowFocusBackground, Colors.white.withValues(alpha: 0.08));
      expect(p.channelPlayingBackground, Colors.white.withValues(alpha: 0.10));
      expect(p.channelFocusedBackground, Colors.white.withValues(alpha: 0.06));
      expect(p.activeChannelEdge, const Color(0xFF4FC3F7));
      expect(p.activeChannelEdgeWidth, 4);
      expect(p.textPrimary, const Color(0xFFFFFFFF));
      expect(p.textSecondary, const Color(0xB3FFFFFF));
      expect(p.textMuted, const Color(0x62FFFFFF));
      expect(p.noProgrammingText, const Color(0xFFFFFFFF));
      expect(p.detailsPanelFill, const Color(0x73000000));
      expect(p.detailsPanelBorderWidth, 0);
      expect(p.detailsGradientStart, Colors.black.withValues(alpha: 0.93));
      expect(p.detailsGradientEnd, Colors.black.withValues(alpha: 0.62));
      expect(p.detailsChipBackground, Colors.black.withValues(alpha: 0.35));
      expect(p.detailsChipBorder, const Color(0x62FFFFFF));
      expect(p.detailsChipText, const Color(0xFFFFFFFF));
      expect(p.detailsChipRadius, 3);
      expect(p.progressTrack, const Color(0x3DFFFFFF));
      expect(p.progressFill, const Color(0xFFFFFFFF));
      expect(p.previewBorder, const Color(0x3DFFFFFF));
      expect(p.previewRadius, 6);
      expect(p.nowLine, const Color(0xFFFF5252));
      expect(p.nowLineWidth, 2);
      expect(GuidePalette.of(ClientFormFactor.phone), same(GuidePalette.phone));
    });
  });

  group('GuidePalette.desktopWeb', () {
    test('uses the admin tokens from the phone theme', () {
      const p = GuidePalette.desktopWeb;
      expect(p.background, const Color(0xFF03080F));
      expect(p.surface, const Color(0xFF0A1421));
      expect(p.surface2, const Color(0xFF14202F));
      expect(p.surface3, const Color(0xFF101C2B));
      expect(p.line, const Color(0xFF1C2B3D));
      expect(p.lineStrong, const Color(0xFF24374D));
      expect(p.text, const Color(0xFFEEF1F3));
      expect(p.muted, const Color(0xFF90A4B8));
      expect(p.accent, const Color(0xFF9FD0E6));
      expect(p.accentStrong, const Color(0xFF6FA9C4));
      expect(p.primary, const Color(0xFFD9E8EF));
      expect(p.onPrimary, const Color(0xFF050B14));
      expect(p.danger, const Color(0xFFFF5B52));

      expect(p.livePillBackground, PhoneColors.livePillBg);
      expect(p.livePillBorder, PhoneColors.livePillLine);
      expect(p.liveText, PhoneColors.liveText);
      expect(p.warnPillBackground, PhoneColors.warnPillBg);
      expect(p.warnPillBorder, PhoneColors.warnPillLine);
      expect(p.warnText, PhoneColors.warnText);
    });

    test('maps the admin palette onto the guide furniture', () {
      const p = GuidePalette.desktopWeb;
      expect(p.headerBackground, p.surface);
      expect(p.divider, p.line);
      expect(p.cellBackground, p.surface);
      expect(p.cellBorder, p.line);
      expect(p.cellRadius, 6);
      expect(p.cellBorderWidth, 1);

      expect(p.rowFocusBackground, p.surface3, reason: 'active row is surface3');
      expect(p.activeChannelEdge, p.accent);
      expect(p.activeChannelEdgeWidth, 4);
      expect(p.focusBorder, p.accent);
      expect(p.focusBorderWidth, 2);
      expect(p.focusRadius, 6);
      expect(p.nowLine, p.danger);
      expect(p.nowLineWidth, 2);

      expect(p.endedWash, const Color(0x9903080F), reason: 'ink wash over an ended cell');

      expect(p.detailsPanelFill, p.surface);
      expect(p.detailsPanelBorder, p.line);
      expect(p.detailsPanelBorderWidth, 1);
      expect(p.detailsChipBackground, p.surface2);
      expect(p.detailsChipBorder, p.lineStrong);
      expect(p.detailsChipText, p.text);
      expect(p.progressTrack, p.line);
      expect(p.progressFill, p.accent);
      expect(p.previewBorder, p.lineStrong);
      expect(p.previewRadius, 6);
      expect(p.noProgrammingText, p.muted);
      expect(p.textPrimary, p.text);
      expect(p.textSecondary, p.muted);
      expect(p.textMuted, p.muted);

      expect(
        GuidePalette.of(ClientFormFactor.desktopWeb),
        same(GuidePalette.desktopWeb),
      );
    });

    test('metrics mapping gives desktop web its own numbers', () {
      const m = GuideMetrics.desktopWeb;
      expect(GuideMetrics.of(ClientFormFactor.desktopWeb), same(m));
      expect(m.visibleSpan, const Duration(hours: 3));
      expect(m.channelColumnWidth, 236);
      expect(m.rowHeight, 76);
      expect(m.headerHeight, 44);
      expect(m.channelName, isTrue);
      expect(m.detailsSynopsisLines, 2);
      expect(m.detailsScale, 1.0);
      expect(m.detailsPaddingH, 22);
      expect(m.detailsPaddingV, 14);
      expect(m.detailsPreviewHeight, 168);
      expect(m.detailsPreviewGap, 18);
    });
  });

  group('painters carry the palette', () {
    final now = DateTime.utc(2030, 1, 1, 12, 10);
    EpgEntry program() => EpgEntry(
      id: 'e0',
      kind: 'program',
      catalogItemId: 'item',
      startAt: now.subtract(const Duration(minutes: 20)),
      endAt: now.add(const Duration(minutes: 40)),
      title: 'Program',
    );
    PaintedCell cell() {
      final entry = program();
      return PaintedCell(
        channelId: 'c0',
        entryId: entry.id,
        col: 0,
        cell: GuideCell(entry),
        rect: const Rect.fromLTWH(0, 4, 160, 32),
        title: entry.title ?? '',
        showsTitle: true,
      );
    }

    GuideRowPainter rowPainter(
      List<PaintedCell> cells, {
      GuidePalette palette = GuidePalette.tv,
    }) => GuideRowPainter(
      cells: cells,
      scale: 1,
      showTitles: true,
      now: () => now,
      titleStyle: const TextStyle(color: Colors.white, fontSize: 16),
      textScaler: TextScaler.noScaling,
      palette: palette,
    );

    void paint(CustomPainter painter) {
      final recorder = ui.PictureRecorder();
      painter.paint(Canvas(recorder), const Size(800, 48));
      recorder.endRecording().dispose();
    }

    test('row painter defaults to tv and repaints when the palette changes', () {
      final cells = [cell()];
      final tv = rowPainter(cells);
      final web = rowPainter(cells, palette: GuidePalette.desktopWeb);
      expect(tv.palette, same(GuidePalette.tv));
      expect(web.palette, same(GuidePalette.desktopWeb));
      expect(web.shouldRepaint(tv), isTrue);
      expect(tv.shouldRepaint(web), isTrue);
      expect(web.shouldRepaint(rowPainter(cells, palette: GuidePalette.desktopWeb)), isFalse);
      expect(() => paint(tv), returnsNormally);
      expect(() => paint(web), returnsNormally);
    });

    test('row cache keys include the palette', () {
      GuideRowPainter.clearTitleCache();
      final cells = [cell()];
      paint(rowPainter(cells));
      expect(GuideRowPainter.titleCacheSize, 1);
      paint(rowPainter(cells, palette: GuidePalette.desktopWeb));
      expect(
        GuideRowPainter.titleCacheSize,
        2,
        reason: 'the same title under two palettes is two laid-out paragraphs',
      );
    });

    test('progress painter accepts a palette and repaints on change', () {
      final cells = [cell()];
      final tv = GuideProgressPainter(
        cells: cells,
        scale: 1,
        now: () => now,
        palette: GuidePalette.tv,
      );
      final web = GuideProgressPainter(
        cells: cells,
        scale: 1,
        now: () => now,
        palette: GuidePalette.desktopWeb,
      );
      expect(web.shouldRepaint(tv), isTrue);
      expect(tv.shouldRepaint(web), isTrue);
      expect(() => paint(tv), returnsNormally);
      expect(() => paint(web), returnsNormally);
      expect(
        GuideProgressPainter(cells: cells, scale: 1, now: () => now).palette,
        same(GuidePalette.tv),
      );
    });

    test('focus border painter accepts a palette and repaints on change', () {
      final tv = GuideFocusBorderPainter(col: 0, scale: 1, cell: const Rect.fromLTWH(0, 4, 100, 32));
      final web = GuideFocusBorderPainter(
        col: 0,
        scale: 1,
        cell: const Rect.fromLTWH(0, 4, 100, 32),
        palette: GuidePalette.desktopWeb,
      );
      expect(tv.palette, same(GuidePalette.tv));
      expect(web.shouldRepaint(tv), isTrue);
      expect(tv.shouldRepaint(web), isTrue);
      expect(() => paint(tv), returnsNormally);
      expect(() => paint(web), returnsNormally);
    });
  });

  testWidgets('desktop web paints guide rows with the admin palette', (tester) async {
    final now = DateTime.utc(2030, 1, 1, 12, 10);
    final channels = [PlayheadChannel(id: 'c0', number: 1, name: 'Channel 1')];
    final cache = SqliteScheduleCache.inMemory(clock: () => now);
    addTearDown(cache.close);
    cache.replaceChannels(channels);
    cache.applySnapshot({
      'c0': [
        EpgEntry(
          id: 'p0',
          kind: 'program',
          catalogItemId: 'item-p0',
          startAt: now.subtract(const Duration(minutes: 30)),
          endAt: now.add(const Duration(minutes: 60)),
          title: 'Now Playing',
        ),
      ],
    }, from: now.subtract(const Duration(hours: 3)));

    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    ClientFormFactorState.notifier.value = ClientFormFactor.desktopWeb;
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        builder: (context, child) =>
            ClientFormFactorHost(child: UiScaleHost(child: child!)),
        home: Scaffold(
          body: EpgOverlay(
            key: const Key('epg'),
            channels: channels,
            cache: cache,
            currentChannelId: 'c0',
            onSelectLiveChannel: (_) {},
            onClose: () {},
            clock: () => now,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final rows = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((p) => p.painter)
        .whereType<GuideRowPainter>()
        .toList();
    expect(rows, isNotEmpty);
    expect(
      rows.every((p) => identical(p.palette, GuidePalette.desktopWeb)),
      isTrue,
      reason: 'the overlay picks the palette from the form factor, like metrics',
    );
    expect(paintedFocusedCol(tester), isNotNull);
  });
}
