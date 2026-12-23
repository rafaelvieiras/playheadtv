// Does the guide repaint while nothing about it changes?
//
// The television box draws the guide at 40-70 ms a frame while it is open, and the
// question that decides where to look next is whether the rows are being painted at
// all in the frames nobody asked for. This counts paints in the test process, which
// is the same Dart work the box does — the milliseconds differ, the structure does
// not.
import 'guide_paint_probe.dart';

import 'package:client/playhead_api.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/epg_overlay.dart';
import 'package:client/widgets/guide_row_painter.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime.utc(2030, 1, 1, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
    GuideRowPainter.paints = 0;
  });

  testWidgets('an idle guide does not repaint its rows', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final cache = SqliteScheduleCache.inMemory(clock: () => now);
    cache.replaceChannels([PlayheadChannel(id: 'c1', number: 1, name: 'One')]);
    cache.applySnapshot({
      'c1': [
        for (var n = 0; n < 12; n++)
          EpgEntry(
            id: 'e$n',
            kind: 'program',
            catalogItemId: 'i$n',
            startAt: now.add(Duration(hours: n - 2)),
            endAt: now.add(Duration(hours: n - 1)),
            title: 'Program $n',
          ),
      ],
    }, from: now.subtract(const Duration(hours: 6)));

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        builder: (context, child) =>
            ClientFormFactorHost(child: UiScaleHost(child: child!)),
        home: Scaffold(
          body: EpgOverlay(
            key: const Key('epg'),
            channels: cache.channels(),
            cache: cache,
            currentChannelId: 'c1',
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
    expect(
      paintedCountWhere(tester, (_) => true),
      greaterThan(0),
      reason: 'the guide opened',
    );

    final opened = GuideRowPainter.paints;
    // Two seconds of frames with nothing pressed. The clock ticks every ten seconds
    // and moves the progress bar; that is the only thing allowed to paint, and it
    // must not repaint every row on every frame.
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final idle = GuideRowPainter.paints - opened;
    expect(
      idle,
      0,
      reason:
          'idle frames repainted the rows $idle times: the guide paints only when '
          'its own state changes, so a frame the box spends 40-70 ms on is not this',
    );
  });

  testWidgets(
    'a clock tick moves the progress layer and leaves the rows alone',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final base = DateTime.utc(2030, 1, 1, 12);
      var now = base;
      final cache = SqliteScheduleCache.inMemory(clock: () => now);
      cache.replaceChannels([
        for (var i = 0; i < 8; i++)
          PlayheadChannel(id: 'c$i', number: i + 1, name: 'C$i'),
      ]);
      cache.applySnapshot({
        for (var i = 0; i < 8; i++)
          'c$i': [
            for (var n = 0; n < 8; n++)
              EpgEntry(
                id: 'e$i$n',
                kind: 'program',
                catalogItemId: 'i$i$n',
                startAt: base.add(Duration(hours: n - 2)),
                endAt: base.add(Duration(hours: n - 1)),
                title: 'P$i$n',
              ),
          ],
      }, from: base.subtract(const Duration(hours: 6)));

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.dark(),
          builder: (context, child) =>
              ClientFormFactorHost(child: UiScaleHost(child: child!)),
          home: Scaffold(
            body: EpgOverlay(
              key: const Key('epg'),
              channels: cache.channels(),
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
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final rows = paintedCells(tester).map((c) => c.channelId).toSet();
      expect(
        rows.length,
        greaterThan(1),
        reason: 'more than one row is on screen',
      );

      final rowPaints = GuideRowPainter.paints;
      final progressPaints = GuideProgressPainter.paints;
      // Twelve seconds of frames with nothing pressed and the clock running, as on the
      // television: at least one tick happens inside it.
      for (var i = 0; i < 720; i++) {
        now = base.add(Duration(milliseconds: 16 * i));
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(
        GuideRowPainter.paints - rowPaints,
        0,
        reason:
            'a tick repainted the rows: the clock must move only the progress layer, '
            'because a television box repaints a whole guide in 30-40 ms',
      );
      expect(
        GuideProgressPainter.paints - progressPaints,
        greaterThan(0),
        reason:
            'the tick did not move the progress layer, so it did not happen',
      );
    },
  );

  testWidgets('a horizontal press paints the rows once, not once per frame', (
    tester,
  ) async {
    // The guide glides by translating a layer it already painted, so a press is one
    // frame of work at most: the rows are painted again only when the scroll leaves
    // the range they were built for. On the box a frame costs ~25 ms whatever it
    // contains, so a second frame here would be a second 25 ms of lag behind every
    // key press.
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final base = DateTime.utc(2030, 1, 1, 12);
    final cache = SqliteScheduleCache.inMemory(clock: () => base);
    cache.replaceChannels([
      for (var i = 0; i < 8; i++)
        PlayheadChannel(id: 'c$i', number: i + 1, name: 'C$i'),
    ]);
    cache.applySnapshot({
      for (var i = 0; i < 8; i++)
        'c$i': [
          for (var n = 0; n < 10; n++)
            EpgEntry(
              id: 'e$i$n',
              kind: 'program',
              catalogItemId: 'i$i$n',
              startAt: base.add(Duration(minutes: 30 * (n - 4))),
              endAt: base.add(Duration(minutes: 30 * (n - 3))),
              title: 'P$i$n',
            ),
        ],
    }, from: base.subtract(const Duration(hours: 6)));

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        builder: (context, child) =>
            ClientFormFactorHost(child: UiScaleHost(child: child!)),
        home: Scaffold(
          body: EpgOverlay(
            key: const Key('epg'),
            channels: cache.channels(),
            cache: cache,
            currentChannelId: 'c0',
            onSelectLiveChannel: (_) {},
            onClose: () {},
            clock: () => base,
          ),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final state = tester.state<EpgOverlayState>(find.byKey(const Key('epg')));
    // A primeira tecla mostra todos os títulos de uma vez; fica fora da conta.
    state.moveColumn(1);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    for (var press = 0; press < 5; press++) {
      final rebuiltBefore = state.rowsRebuilt;
      state.moveColumn(1);
      var framesPainted = 0;
      for (var i = 0; i < 30; i++) {
        final before = GuideRowPainter.paints;
        await tester.pump(const Duration(milliseconds: 20));
        if (GuideRowPainter.paints > before) framesPainted++;
      }
      // The border of the focused cell is a layer of its own, so the focus alone
      // never paints a row. A press that also moves the window the cells were
      // built for repaints them once more, on the frame that window arrives: it is
      // a second reason, not a second frame of the same work.
      final windowMoved = state.rowsRebuilt != rebuiltBefore;
      expect(
        framesPainted,
        lessThanOrEqualTo(windowMoved ? 2 : 1),
        reason:
            'press $press painted the rows on $framesPainted frames '
            '(window moved: $windowMoved)',
      );
      expect(
        state.rowsRebuilt - rebuiltBefore,
        windowMoved ? greaterThan(1) : 0,
        reason: 'a press rebuilds the cells only when the window under them moves',
      );
    }
  });
}
