// The cells of a row are laid out along the time axis and never on top of each
// other.
//
// A program that began before the window opens is the case that broke it: only the
// part inside the window belongs on the grid, and drawing the whole duration from
// the left edge laid a two-hour film over three cells — the row read as one box
// with a title spilling out of it, on the film channel and on every other channel
// whose first program had already started.
import 'guide_paint_probe.dart';
import 'package:client/playhead_api.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/epg_overlay.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime.utc(2030, 1, 1, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });

  testWidgets('a program that began before the window does not cover the next ones', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final cache = SqliteScheduleCache.inMemory(clock: () => now);
    cache.replaceChannels([
      PlayheadChannel(id: 'film', number: 200, name: '007 24 Horas'),
      PlayheadChannel(id: 'kids', number: 108, name: 'BabyTv'),
    ]);
    EpgEntry film(String id, Duration from, Duration length) => EpgEntry(
      id: id,
      kind: 'program',
      catalogItemId: 'item-$id',
      startAt: now.add(from),
      endAt: now.add(from + length),
      title: 'Film $id',
    );
    cache.applySnapshot({
      // The shape of the guide that was wrong: the first film started two hours
      // before the window, then two-hour films back to back.
      'film': [
        film('a', const Duration(hours: -2), const Duration(hours: 2)),
        film('b', Duration.zero, const Duration(hours: 2)),
        film('c', const Duration(hours: 2), const Duration(hours: 2)),
      ],
      // And a short-program channel whose first item also straddles the window.
      'kids': [
        for (var n = 0; n < 40; n++)
          EpgEntry(
            id: 'k$n',
            kind: 'program',
            catalogItemId: 'item-k$n',
            startAt: now.add(Duration(minutes: -30 + n * 20)),
            endAt: now.add(Duration(minutes: -10 + n * 20)),
            title: 'Kids $n',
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
          currentChannelId: 'film',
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

    final cells = paintedCells(tester);
    expect(cells, isNotEmpty, reason: 'the guide opened');
    for (final channel in ['film', 'kids']) {
      final row = [for (final c in cells) if (c.channelId == channel) c]..sort((a, b) => a.rect.left.compareTo(b.rect.left));
      expect(row.length, greaterThan(1), reason: '$channel has cells to compare');
      for (var i = 1; i < row.length; i++) {
        // A cell is never allowed to reach into the next one. The four-pixel floor
        // a very short program gets is the only slack.
        expect(row[i].rect.left, greaterThanOrEqualTo(row[i - 1].rect.right - 4),
            reason: '$channel: "${row[i].title}" starts at ${row[i].rect.left} while '
                '"${row[i - 1].title}" ends at ${row[i - 1].rect.right}');
      }
    }
  });
}
