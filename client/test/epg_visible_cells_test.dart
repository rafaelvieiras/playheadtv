// The guide builds only the cells its span can show.
//
// A row's window is four and a half hours when the guide opens and grows by
// three hours per extension, while the grid shows three. On a music channel with
// three-minute items that difference is dozens of cells per row that the viewer
// can never reach without scrolling — and they were all being rebuilt on every
// focus change, which is what stalled the guide when the focus crossed a row.
import 'guide_paint_probe.dart';
import 'package:client/cache/schedule_cache.dart';
import 'package:client/playhead_api.dart';
import 'package:client/services/animation_settings.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/epg_overlay.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime.utc(2030, 1, 1, 12);
  const music = 'music';
  const film = 'film';
  final channels = [
    PlayheadChannel(id: music, number: 1, name: 'Music'),
    PlayheadChannel(id: film, number: 2, name: 'Film'),
  ];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });
  tearDown(() => ClientFormFactorState.notifier.value = ClientFormFactor.tv);

  ScheduleCache seed() {
    final cache = SqliteScheduleCache.inMemory(clock: () => now);
    cache.replaceChannels(channels);
    EpgEntry at(String channel, int n, Duration from, Duration length) => EpgEntry(
      id: '$channel-$n',
      kind: 'program',
      catalogItemId: 'item-$channel-$n',
      startAt: now.add(from),
      endAt: now.add(from + length),
      title: 'Program $n',
    );
    cache.applySnapshot({
      // Three-minute items over eighteen hours: the shape of a music channel.
      music: [for (var n = 0; n < 360; n++) at(music, n, Duration(minutes: -360 + n * 3), const Duration(minutes: 3))],
      film: [for (var n = 0; n < 18; n++) at(film, n, Duration(minutes: -360 + n * 60), const Duration(minutes: 60))],
    }, from: now.subtract(const Duration(hours: 6)));
    return cache;
  }

  Future<void> pumpGuide(WidgetTester tester, ScheduleCache cache) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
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
            currentChannelId: music,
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
  }

  int cellsOf(WidgetTester tester, String channel) =>
      paintedCountWhere(tester, (cell) => cell.channelId == channel);

  testWidgets('a music row builds the span, not the four and a half hours of the window', (tester) async {
    await pumpGuide(tester, seed());
    // The window holds four and a half hours of three-minute items: 90 cells.
    // The span is three hours, and the range built is that span plus a tenth of
    // it on each side: 72 cells. The bound is written above the number the old
    // code produced (90), so this test fails if the filter goes away.
    expect(cellsOf(tester, music), lessThanOrEqualTo(75));
    // And it must not have thrown away what the grid does show.
    expect(cellsOf(tester, music), greaterThan(50));
  });

  testWidgets('a channel of hour-long programs keeps every cell of its window', (tester) async {
    await pumpGuide(tester, seed());
    // Four and a half hours of hour-long programs is five cells; the filter has
    // nothing to hide on a row this sparse.
    expect(cellsOf(tester, film), greaterThanOrEqualTo(4));
  });

  testWidgets('moving the focus along the time axis rebuilds only the focused row', (tester) async {
    await pumpGuide(tester, seed());
    final state = tester.state<EpgOverlayState>(find.byKey(const Key('epg')));
    final before = state.rowsRebuilt;
    expect(before, greaterThan(0), reason: 'the opening frame builds every row once');

    // One step to the right: the focus column moves, so the focused row has to be
    // rebuilt (its border and its progress leave one cell and enter another). The
    // row that is not focused has nothing new to draw and must keep its cells.
    state.moveColumn(1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Nothing to rebuild: the border the press moves is a layer of its own, and
    // the row's cells are the same list whatever the focus is. Rebuilding a row
    // here would hand the painter a new list and repaint a row of text for a
    // rectangle that moved one cell.
    expect(state.rowsRebuilt - before, 0,
        reason: 'a horizontal press moves the border and leaves the cells alone');
  });

  testWidgets('the border follows the focus along the time axis, move after move', (tester) async {
    await pumpGuide(tester, seed());
    final state = tester.state<EpgOverlayState>(find.byKey(const Key('epg')));

    // Two moves, not one: the first one also brings the row's titles in (that
    // rebuild happens to carry the new focus with it), so a single move hides
    // the bug — the second one is what the viewer sees stuck.
    final start = paintedFocusedCol(tester);
    expect(start, isNotNull, reason: 'the guide opens with a cell focused');
    for (var step = 1; step <= 2; step++) {
      state.moveColumn(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(paintedFocusedCol(tester), start! + step,
          reason: 'move $step: the border stayed on the cell it started from');
    }
  });

  // The guide's glide is a setting, and the two switches have to mean what they
  // say: fine-grained off is a jump, and the master switch cannot be undone by it.
  Future<EpgOverlayState> scrolledState(WidgetTester tester) async {
    await pumpGuide(tester, seed());
    final state = tester.state<EpgOverlayState>(find.byKey(const Key('epg')));
    for (var i = 0; i < 120 && state.timeOffsetTargetMinutes == 0; i++) {
      state.moveColumn(1);
      await tester.pump();
    }
    expect(state.timeOffsetTargetMinutes, greaterThan(0),
        reason: 'the test needs a move that actually scrolls the time axis');
    return state;
  }

  tearDown(() {
    AnimationSettings.allAllowed.value = true;
    AnimationSettings.guideScroll.value = true;
  });

  testWidgets('the guide glides into its new time when the animation is on', (tester) async {
    AnimationSettings.guideScroll.value = true;
    final state = await scrolledState(tester);
    state.moveColumn(1);
    await tester.pump();
    expect(state.timeOffsetMinutes, lessThan(state.timeOffsetTargetMinutes),
        reason: 'one frame into a glide, the span is still short of where it is going');
    await tester.pump(const Duration(milliseconds: 300));
    expect(state.timeOffsetMinutes, closeTo(state.timeOffsetTargetMinutes, 0.001));
  });

  testWidgets('turning the guide animation off makes it jump in one frame', (tester) async {
    AnimationSettings.guideScroll.value = false;
    final state = await scrolledState(tester);
    state.moveColumn(1);
    await tester.pump();
    expect(state.timeOffsetMinutes, closeTo(state.timeOffsetTargetMinutes, 0.001),
        reason: 'with the animation off the rows are in their final place on the first frame');
  });

  testWidgets('the master switch wins over the fine-grained one', (tester) async {
    AnimationSettings.allAllowed.value = false;
    AnimationSettings.guideScroll.value = true;
    final state = await scrolledState(tester);
    state.moveColumn(1);
    await tester.pump();
    expect(state.timeOffsetMinutes, closeTo(state.timeOffsetTargetMinutes, 0.001));
  });

}
