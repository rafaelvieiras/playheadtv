// The guide's hardest rows, as a picture: a music channel whose programs are
// three minutes long, next to ordinary ones.
//
// This is the case that broke when the cells started being painted. A three-minute
// program leaves a cell a few pixels wide, and the title's layout width went
// negative — which is not a narrow paragraph: the whole title was laid out at its
// natural width and painted across the neighbouring cells, two lines deep. On a
// television it looked like cells climbing over each other. No other golden had a
// row like this, so nothing caught it.
//
// Regenerate with
// `flutter test --update-goldens test/epg_music_cells_golden_test.dart`.
import 'package:client/playhead_api.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/epg_overlay.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('music_channel_cells_1280x720', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final now = DateTime.utc(2030, 1, 1, 12, 10);
    final channels = [
      PlayheadChannel(id: 'music', number: 501, name: 'Music Videos'),
      PlayheadChannel(id: 'talk', number: 502, name: 'Talk'),
    ];
    final cache = SqliteScheduleCache.inMemory(clock: () => now);
    addTearDown(cache.close);
    cache.replaceChannels(channels);

    EpgEntry entry(String channel, String id, Duration from, Duration length, String title) => EpgEntry(
      id: id,
      kind: 'program',
      catalogItemId: 'item-$id',
      startAt: now.add(from),
      endAt: now.add(from + length),
      title: title,
    );

    // Twenty three-minute clips, which is what a music channel is: at this scale
    // each one is a sliver, and none of them may show a title.
    cache.applySnapshot({
      'music': [
        for (var i = 0; i < 20; i++)
          entry(
            'music',
            'm$i',
            Duration(minutes: -30 + 3 * i),
            const Duration(minutes: 3),
            'A Rather Long Music Video Title $i',
          ),
      ],
      'talk': [
        entry('talk', 't0', const Duration(minutes: -20), const Duration(minutes: 90), 'A Long Interview About Television'),
        entry('talk', 't1', const Duration(minutes: 70), const Duration(minutes: 45), 'Late Night Panel'),
      ],
    }, from: now.subtract(const Duration(hours: 3)));

    final preview = ValueNotifier<Rect?>(null);
    addTearDown(preview.dispose);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        builder: (context, child) => UiScaleHost(child: child!),
        home: Scaffold(
          backgroundColor: Colors.indigo.shade900,
          body: EpgOverlay(
            key: const Key('epg'),
            channels: channels,
            cache: cache,
            currentChannelId: 'talk',
            previewRect: preview,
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
    expect(tester.takeException(), isNull);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/epg_music_cells_1280x720.png'));
    await tester.pumpWidget(const SizedBox());
  });
}
