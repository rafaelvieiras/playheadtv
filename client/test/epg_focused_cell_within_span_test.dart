import 'guide_paint_probe.dart';
import 'package:client/playhead_api.dart';
import 'package:client/services/animation_settings.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/epg_overlay.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The focused program must end inside the visible span.
///
/// The rows hold cells up to one hour past the loaded window (the lookahead the
/// guide keeps so a program that crosses the window end is drawn whole), but the
/// scroll was limited by that same window: a program ending after it could never
/// be brought fully into view. The focus landed on the cell and its right border
/// stayed outside the row — the row looked like it ran off the screen and never
/// closed (the bug reported against the desktop client).
///
/// The window in this test stops at 16:00 while the last film ends at 16:40, and
/// the assertion runs on the frame of the move itself, so nothing here depends on
/// the asynchronous slice the guide fetches when the view nears the window end.
void main() {
  final now = DateTime.utc(2030, 1, 1, 12);
  const film = 'film';
  final channels = [PlayheadChannel(id: film, number: 1, name: 'Film')];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
    AnimationSettings.guideScroll.value = false;
    AnimationSettings.allAllowed.value = true;
  });

  testWidgets('the focused program ends inside the visible span', (
    tester,
  ) async {
    // The window is now + 4 h = 16:00; the cache horizon is one hour further, so
    // the guide loads (and draws) the film that ends at 16:40.
    final cache = SqliteScheduleCache.inMemory(
      clock: () => now,
      clientLimit: const Duration(hours: 5),
    )..replaceChannels(channels);
    cache.applySnapshot({
      film: [
        for (var n = 0; n < 7; n++)
          EpgEntry(
            id: '$film-$n',
            kind: 'program',
            catalogItemId: 'item-$film-$n',
            startAt: now.add(Duration(minutes: -140 + n * 70)),
            endAt: now.add(Duration(minutes: -70 + n * 70)),
            title: 'Film $n',
          ),
      ],
    }, from: now.subtract(const Duration(hours: 6)));

    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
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
            currentChannelId: film,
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

    final state = tester.state<EpgOverlayState>(find.byKey(const Key('epg')));
    final rowRect = tester.getRect(find.byKey(const Key('epg-row-$film')));

    for (var step = 1; step <= 6; step++) {
      state.moveColumn(1);
      // One frame only: this is what the viewer sees when the focus lands.
      await tester.pump();
      final col = state.debugFocusedCol;
      final cells = paintedCells(
        tester,
      ).where((c) => c.channelId == film && c.col == col).toList();
      expect(cells, isNotEmpty, reason: 'step $step: no cell painted at col $col');
      final rect = paintedRect(tester, 'epg-cell-$film-${cells.first.entryId}');
      expect(
        rect.right,
        lessThanOrEqualTo(rowRect.right + 0.5),
        reason:
            'step $step (${cells.first.title}): the focused cell ends at '
            '${rect.right.toStringAsFixed(1)}, past the row end '
            '${rowRect.right.toStringAsFixed(1)}',
      );
      expect(rect.left, greaterThanOrEqualTo(rowRect.left - 0.5), reason: 'step $step: cell starts before the row');
    }
  });
}
