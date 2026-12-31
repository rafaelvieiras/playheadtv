// A film that runs past the end of the guide's window.
//
// On the box, channel 200 showed "007: Operação Skyfall" ending on the hour
// while the program ran another 38 minutes, with an empty stretch after the cell
// until the next film (2026-12-09). The backend had the row right —
// 01:15:43 → 04:38:53, 203 minutes, next film starting where it ends — so the
// cut was the guide's.
//
// A row is built for a range: the span in view plus a margin on each side. A
// program longer than that margin reaches past the row's own width, and the
// row's Stack clips at the width it was given. Nothing shows while the focus is
// elsewhere — a cell paints past its render box — but the moment the program is
// the focused one, the border is a positioned child that overflows, the Stack
// starts clipping, and the whole row is cut at that invisible line: the cell
// ends on an arbitrary minute and the row looks empty after it.
import 'guide_paint_probe.dart';
import 'package:client/cache/schedule_cache.dart';
import 'package:client/playhead_api.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/epg_overlay.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime.utc(2030, 1, 1, 22, 47);
  const films = 'films';
  final channels = [PlayheadChannel(id: films, number: 200, name: '007 24 Horas')];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });
  tearDown(() => ClientFormFactorState.notifier.value = ClientFormFactor.tv);

  // The film of the box's row: 203 minutes, starting an hour from the clock, so
  // it runs well past the four hours ahead the guide builds when it opens.
  final skyfall = (
    start: DateTime.utc(2030, 1, 1, 23, 47),
    end: DateTime.utc(2030, 1, 2, 3, 10),
  );

  ScheduleCache seed() {
    final cache = SqliteScheduleCache.inMemory(clock: () => now);
    cache.replaceChannels(channels);
    EpgEntry film(String id, String title, DateTime start, DateTime end) => EpgEntry(
      id: id,
      kind: 'program',
      catalogItemId: 'item-$id',
      startAt: start,
      endAt: end,
      title: title,
      itemKind: 'movie',
    );
    cache.applySnapshot({
      films: [
        // A half hour program to read the scale off, the long film, and the film
        // after it.
        film('short', '007: Um Novo Dia para Morrer', skyfall.start.subtract(const Duration(minutes: 30)), skyfall.start),
        film('skyfall', '007: Operação Skyfall', skyfall.start, skyfall.end),
        film('after', '007: Marcado para a Morte', skyfall.end, skyfall.end.add(const Duration(minutes: 130))),
      ],
    }, from: now.subtract(const Duration(hours: 6)));
    return cache;
  }

  Future<EpgOverlayState> pumpGuide(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final cache = seed();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        builder: (context, child) => ClientFormFactorHost(child: UiScaleHost(child: child!)),
        home: Scaffold(
          body: EpgOverlay(
            key: const Key('epg'),
            channels: channels,
            cache: cache,
            currentChannelId: films,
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
    return tester.state<EpgOverlayState>(find.byKey(const Key('epg')));
  }

  // A cell's painted width is its length in minutes times the row's pixels per
  // minute minus the two 2 px horizontal cell margins (the gap between
  // neighbours). Add the margins back before taking the ratio, or the narrower
  // television timeline makes the long film read a few minutes long. The half-hour
  // program is wholly inside the built range: it never overflows the row, so its
  // width is the honest scale.
  double minutesOf(WidgetTester tester, String id) {
    const gap = 4.0; // 2 px margin on each side, at UI scale 1.0 (1920x1080)
    final width = paintedRect(tester, 'epg-cell-$films-$id').width + gap;
    final shortWidth = paintedRect(tester, 'epg-cell-$films-short').width + gap;
    return width / shortWidth * 30;
  }

  testWidgets('the film is 203 minutes long while another cell is focused', (tester) async {
    await pumpGuide(tester);
    expect(minutesOf(tester, 'skyfall'), closeTo(203, 3),
        reason: 'a cell paints past the row it was given; nothing clips it yet');
  });

  testWidgets('the film is still 203 minutes long when it is the focused cell', (tester) async {
    final state = await pumpGuide(tester);
    expect(skyfall.end.isAfter(now.add(const Duration(hours: 4))), isTrue,
        reason: 'the film has to run past the window for this test to mean anything');
    state.moveColumn(1); // the half-hour program -> the film
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(paintedFocusedCol(tester), 1, reason: 'the film is the focused cell');
    expect(minutesOf(tester, 'skyfall'), closeTo(203, 3),
        reason: 'focusing a long program must not cut it at the edge of the row');
  });

  boxCase();
  tailCase();
}

// The box itself (2026-12-09, 22:47 local): channel 200's three films, exactly
// the rows the backend held, with the guide opened and the focus walked to the
// right the way it was walked there.
void boxCase() {
  final clock = DateTime.utc(2026, 12, 9, 1, 47); // 22:47 in UTC-3
  const films = 'box';
  final channels = [PlayheadChannel(id: films, number: 200, name: '007 24 Horas')];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });
  tearDown(() => ClientFormFactorState.notifier.value = ClientFormFactor.tv);

  ScheduleCache seed() {
    final cache = SqliteScheduleCache.inMemory(clock: () => clock);
    cache.replaceChannels(channels);
    EpgEntry film(String id, String title, DateTime start, DateTime end) => EpgEntry(
      id: id,
      kind: 'program',
      catalogItemId: 'item-$id',
      startAt: start,
      endAt: end,
      title: title,
      itemKind: 'movie',
    );
    cache.applySnapshot({
      films: [
        film('a', '007: Um Novo Dia para Morrer', DateTime.utc(2026, 12, 9, 0, 52, 34), DateTime.utc(2026, 12, 9, 4, 15, 43)),
        film('skyfall', '007: Operação Skyfall', DateTime.utc(2026, 12, 9, 4, 15, 43), DateTime.utc(2026, 12, 9, 7, 38, 53)),
        film('c', '007: Marcado para a Morte', DateTime.utc(2026, 12, 9, 7, 38, 53), DateTime.utc(2026, 12, 9, 9, 49, 47)),
      ],
    }, from: clock.subtract(const Duration(hours: 6)));
    return cache;
  }

  Future<EpgOverlayState> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final cache = seed();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        builder: (context, child) => ClientFormFactorHost(child: UiScaleHost(child: child!)),
        home: Scaffold(
          body: EpgOverlay(
            key: const Key('epg'),
            channels: channels,
            cache: cache,
            currentChannelId: films,
            onSelectLiveChannel: (_) {},
            onClose: () {},
            clock: () => clock,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return tester.state<EpgOverlayState>(find.byKey(const Key('epg')));
  }

  double widthOf(WidgetTester tester, String id) => paintedRect(tester, 'epg-cell-$films-$id').width;

  testWidgets('box case: focusing the film does not change its width', (tester) async {
    final state = await pump(tester);
    final before = widthOf(tester, 'skyfall');
    state.moveColumn(1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(widthOf(tester, 'skyfall'), closeTo(before, 1),
        reason: 'the focused cell is the same program it was a frame ago');
  });

  testWidgets('box case: walking right does not change the film width', (tester) async {
    final state = await pump(tester);
    final before = widthOf(tester, 'skyfall');
    for (var i = 0; i < 2; i++) {
      state.moveColumn(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(widthOf(tester, 'skyfall'), closeTo(before, 1),
        reason: 'the window scrolled; the program did not get shorter');
  });
}

// A cut film and its tail. A program whose airtime the schedule splits — the
// film's own run continuing as a `tail` entry — is one program to the viewer.
// The guide hides tail entries and hands them to the program before them, and a
// tail longer than the cap was left unattributed: the cell stopped where the
// program did and the rest of the film showed as a hole until the next program
// (2026-12-09, channel 200: 165 minutes of a 203-minute film, then nothing until
// the next film started at the minute the film really ended).
void tailCase() {
  final clock = DateTime.utc(2026, 12, 9, 1, 47); // 22:47 in UTC-3
  const films = 'tailch';
  final channels = [PlayheadChannel(id: films, number: 200, name: '007 24 Horas')];
  DateTime at(int minutes) => clock.add(Duration(minutes: minutes));

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });
  tearDown(() => ClientFormFactorState.notifier.value = ClientFormFactor.tv);

  ScheduleCache seed() {
    final cache = SqliteScheduleCache.inMemory(clock: () => clock);
    cache.replaceChannels(channels);
    EpgEntry entry(String id, String kind, String title, int start, int end) => EpgEntry(
      id: id,
      kind: kind,
      catalogItemId: 'item-$id',
      startAt: at(start),
      endAt: at(end),
      title: title,
      itemKind: 'movie',
    );
    cache.applySnapshot({
      films: [
        entry('a', 'program', '007: Um Novo Dia para Morrer', -120, 45),
        // The film planned 165 minutes, and the 38 minutes of tail filler the
        // block aired after it until the next one started (the shape the box had).
        entry('skyfall', 'program', '007: Operação Skyfall', 45, 210),
        entry('skyfall-tail', 'tail', 'Tail', 210, 248),
        entry('c', 'program', '007: Marcado para a Morte', 248, 378),
      ],
    }, from: clock.subtract(const Duration(hours: 6)));
    return cache;
  }

  Future<EpgOverlayState> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final cache = seed();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        builder: (context, child) => ClientFormFactorHost(child: UiScaleHost(child: child!)),
        home: Scaffold(
          body: EpgOverlay(
            key: const Key('epg'),
            channels: channels,
            cache: cache,
            currentChannelId: films,
            onSelectLiveChannel: (_) {},
            onClose: () {},
            clock: () => clock,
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
    // Walk right until the tail is on screen: it sits past the four hours the
    // guide builds when it opens, and the guide extends as the focus moves.
    for (var i = 0; i < 3; i++) {
      state.moveColumn(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    return state;
  }

  testWidgets('the tail of a cut film is shown instead of a hole', (tester) async {
    await pump(tester);
    final cells = paintedCells(tester).where((c) => c.channelId == films).toList()
      ..sort((a, b) => a.cell.displayStart.compareTo(b.cell.displayStart));
    final ids = cells.map((c) => c.entryId).toList();
    expect(ids, contains('skyfall-tail'),
        reason: 'the filler the block aired after the film is programming, not empty air: $ids');
    for (var i = 0; i + 1 < cells.length; i++) {
      expect(cells[i].cell.displayEnd, cells[i + 1].cell.displayStart,
          reason: 'nothing airs between ${cells[i].entryId} and ${cells[i + 1].entryId}');
    }
  });
}
