import 'dart:ui' as ui;
import 'guide_paint_probe.dart';
import 'package:client/playhead_api.dart';
import 'package:client/services/animation_settings.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/epg_overlay.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The border of the focused cell has to be drawn on all four sides.
///
/// The border is a stroke centred on the cell's rect, so half of it sits outside
/// the cell. When the focus lands on a program whose start the scroll aligns to
/// the left edge of the span, the cell's right edge falls on (or within a pixel
/// of) the row's clip: the outer half of the right stroke is clipped away and the
/// frame reads as open — the row looks like it runs off the screen and never
/// closes. One more arrow re-pans and the frame comes back.
///
/// Measured on the installed client under Xvfb and again on the emulator: the top,
/// left and bottom strokes are pure white while the right one is absent, in both
/// the fixed and the unfixed scroll.
void main() {
  final now = DateTime.utc(2030, 1, 1, 12);
  const ch = 'one';
  final channels = [PlayheadChannel(id: ch, number: 1, name: 'One')];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
    AnimationSettings.guideScroll.value = false;
    AnimationSettings.allAllowed.value = true;
  });

  testWidgets('the focus frame closes on the right side', (tester) async {
    final cache = SqliteScheduleCache.inMemory(clock: () => now)
      ..replaceChannels(channels);
    cache.applySnapshot({
      ch: [
        for (var n = 0; n < 8; n++)
          EpgEntry(
            id: '$ch-$n',
            kind: 'program',
            catalogItemId: 'item-$ch-$n',
            startAt: now.add(Duration(minutes: -60 + n * 60)),
            endAt: now.add(Duration(minutes: n * 60 + 60)),
            title: 'Program $n',
          ),
      ],
    }, from: now.subtract(const Duration(hours: 6)));

    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final guide = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        builder: (context, child) =>
            ClientFormFactorHost(child: UiScaleHost(child: child!)),
        home: RepaintBoundary(
          key: guide,
          child: Scaffold(
            body: EpgOverlay(
              key: const Key('epg'),
              channels: channels,
              cache: cache,
              currentChannelId: ch,
              onSelectLiveChannel: (_) {},
              onClose: () {},
              clock: () => now,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final state = tester.state<EpgOverlayState>(find.byKey(const Key('epg')));
    final rowRect = tester.getRect(find.byKey(Key('epg-row-$ch')));

    for (var step = 1; step <= 7; step++) {
      state.moveColumn(1);
      await tester.pump();
    }
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final col = state.debugFocusedCol;
    final cell = paintedCells(
      tester,
    ).where((c) => c.channelId == ch && c.col == col).first;

    final boundary =
        tester.renderObject(find.byKey(guide)) as RenderRepaintBoundary;
    final bytes = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return (data!.buffer.asUint8List(), image.width, image.height);
    });
    final data = bytes!.$1;
    final w = bytes.$2;
    final h = bytes.$3;
    bool whiteAt(int x, int y) {
      if (x < 0 || x >= w || y < 0 || y >= h) return false;
      final i = (y * w + x) * 4;
      final r = data[i], g = data[i + 1], b = data[i + 2];
      // The redesign focus frame is the ice accent (#9FD0E6), not white.
      return r >= 130 && r <= 190 && g >= 180 && g <= 235 && b >= 205 && b <= 255;
    }

    // The frame is found in the image, not from the rect the cell reports: the
    // question is what was painted. A closed frame has two long horizontal
    // strokes at the same x range and one vertical stroke at each end of them.
    final rowTop = rowRect.top.floor();
    final rowBottom = rowRect.bottom.ceil();
    final long = <(int, int, int)>[];
    for (var y = rowTop; y < rowBottom; y++) {
      var runStart = -1;
      for (var x = 0; x <= w; x++) {
        final on = x < w && whiteAt(x, y);
        if (on && runStart < 0) runStart = x;
        if (!on && runStart >= 0) {
          if (x - runStart > 150) long.add((y, runStart, x - 1));
          runStart = -1;
        }
      }
    }
    expect(
      long.length,
      greaterThanOrEqualTo(2),
      reason: 'no frame strokes found in ${cell.title}',
    );
    final top = long.first;
    final bottom = long.lastWhere(
      (r) => (r.$2 - top.$2).abs() < 10 && r.$1 > top.$1,
      orElse: () => top,
    );
    final midY = (top.$1 + bottom.$1) ~/ 2;
    // The focus frame has an 8 px corner radius: the long horizontal strokes
    // start/end inside the rounded corners, and the vertical strokes sit at the
    // cell's left/right edges, up to ~12 px outside their ends.
    bool strokeNear(int fromX, int toX, int y) =>
        [for (var x = fromX; x <= toX; x++) whiteAt(x, y)].any((v) => v);
    expect(
      strokeNear(top.$2 - 14, top.$2, midY),
      isTrue,
      reason: 'left side of the frame missing (${cell.title})',
    );
    expect(
      strokeNear(top.$3, top.$3 + 14, midY),
      isTrue,
      reason:
          'right side of the frame missing (${cell.title}); horizontal strokes '
          'span x=${top.$2}..${top.$3}, midY=$midY',
    );
  });

  testWidgets('a frame on a program that runs past the window closes on the edge', (
    tester,
  ) async {
    // The frame is the cell cut to the visible window, and the window is not
    // where the rows were built: scrolling moves the window over rows that still
    // carry the range they were built for, so a frame cut to that range stays
    // behind and lands inside the cell. On the box (2026-12-09) the last program
    // of a row showed the frame closing a quarter of the way into it.
    final films = [PlayheadChannel(id: 'long', number: 2, name: 'Films')];
    final cache = SqliteScheduleCache.inMemory(clock: () => now)
      ..replaceChannels(films);
    EpgEntry entry(String id, String title, int startMin, int endMin) => EpgEntry(
      id: id,
      kind: 'program',
      catalogItemId: 'item-$id',
      startAt: now.add(Duration(minutes: startMin)),
      endAt: now.add(Duration(minutes: endMin)),
      title: title,
      itemKind: 'movie',
    );
    cache.applySnapshot({
      'long': [
        entry('film', 'The long film', -30, 400),
        entry('c', 'After', 400, 460),
      ],
    }, from: now.subtract(const Duration(hours: 6)));

    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final guide = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        builder: (context, child) =>
            ClientFormFactorHost(child: UiScaleHost(child: child!)),
        home: RepaintBoundary(
          key: guide,
          child: Scaffold(
            body: EpgOverlay(
              key: const Key('epg'),
              channels: films,
              cache: cache,
              currentChannelId: 'long',
              onSelectLiveChannel: (_) {},
              onClose: () {},
              clock: () => now,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final state = tester.state<EpgOverlayState>(find.byKey(const Key('epg')));
    final rowRect = tester.getRect(find.byKey(const Key('epg-row-long')));
    // The film is on air, so it opens under the focus; the program runs four
    // hours past the window, so it always crosses the right edge.
    state.panTime(-60, 10);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final boundary = tester.renderObject(find.byKey(guide)) as RenderRepaintBoundary;
    final bytes = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return (data!.buffer.asUint8List(), image.width, image.height);
    });
    final data = bytes!.$1;
    final w = bytes.$2;
    final h = bytes.$3;
    bool whiteAt(int x, int y) {
      if (x < 0 || x >= w || y < 0 || y >= h) return false;
      final i = (y * w + x) * 4;
      final r = data[i], g = data[i + 1], b = data[i + 2];
      // The redesign focus frame is the ice accent (#9FD0E6), not white.
      return r >= 130 && r <= 190 && g >= 180 && g <= 235 && b >= 205 && b <= 255;
    }

    final rowTop = rowRect.top.floor();
    final rowBottom = rowRect.bottom.ceil();
    final long = <(int, int, int)>[];
    for (var y = rowTop; y < rowBottom; y++) {
      var runStart = -1;
      for (var x = 0; x <= w; x++) {
        final on = x < w && whiteAt(x, y);
        if (on && runStart < 0) runStart = x;
        if (!on && runStart >= 0) {
          if (x - runStart > 150) long.add((y, runStart, x - 1));
          runStart = -1;
        }
      }
    }
    expect(long, isNotEmpty, reason: 'no frame strokes found');
    final top = long.first;
    final bottom = long.lastWhere(
      (r) => (r.$2 - top.$2).abs() < 10 && r.$1 > top.$1,
      orElse: () => top,
    );
    final midY = (top.$1 + bottom.$1) ~/ 2;
    final rowRight = rowRect.right.round();
    final closed = [for (var d = -3; d <= 0; d++) whiteAt(rowRight + d, midY)].any(
      (v) => v,
    );
    expect(
      closed,
      isTrue,
      reason:
          'the frame does not close on the right edge of the window; its strokes '
          'end at x=${top.$3} while the window ends at $rowRight',
    );
  });
}
