// Does the guide repaint while nothing about it changes?
//
// The television box draws the guide at 40-70 ms a frame while it is open, and the
// question that decides where to look next is whether the rows are being painted at
// all in the frames nobody asked for. This counts paints in the test process, which
// is the same Dart work the box does — the milliseconds differ, the structure does
// not.
import 'guide_paint_probe.dart';
import 'package:client/cache/schedule_cache.dart';
import 'package:client/playhead_api.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/epg_overlay.dart';
import 'package:client/widgets/guide_row_painter.dart';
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

    final cache = ScheduleCache.inMemory(clock: () => now);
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

    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(),
      builder: (context, child) => ClientFormFactorHost(child: UiScaleHost(child: child!)),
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
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(paintedCountWhere(tester, (_) => true), greaterThan(0), reason: 'the guide opened');

    final opened = GuideRowPainter.paints;
    // Two seconds of frames with nothing pressed. The clock ticks once a second and
    // moves the progress bar; that is the only thing allowed to paint, and it must
    // not repaint every row on every frame.
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final idle = GuideRowPainter.paints - opened;
    expect(idle, 0,
        reason: 'idle frames repainted the rows $idle times: the guide paints only when '
            'its own state changes, so a frame the box spends 40-70 ms on is not this');
  });
}
