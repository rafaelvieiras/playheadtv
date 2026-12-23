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

/// Opening the guide must not parse the whole guide.
///
/// The overlay draws a window of a few hours, and it used to read each channel
/// through [ScheduleCache.entries], which parses that channel's whole 48 hour
/// guide to answer. A sync drops those parsed rows, so on a television box the
/// first guide open after a sync spent seconds parsing rows that were hours
/// outside the window: the picture stopped for seven seconds while the grid was
/// built. Reading the window keeps the parsing proportional to what is drawn.
void main() {
  final now = DateTime.utc(2030, 1, 1, 12);
  const ids = ['film', 'news'];
  final channels = [
    for (var i = 0; i < ids.length; i++) PlayheadChannel(id: ids[i], number: i + 1, name: ids[i]),
  ];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
    AnimationSettings.guideScroll.value = false;
    AnimationSettings.allAllowed.value = true;
  });

  testWidgets('the guide parses the window it draws, not every channel whole', (tester) async {
    final cache = SqliteScheduleCache.inMemory(
      clock: () => now,
      clientLimit: const Duration(hours: 49),
    )..replaceChannels(channels);
    // Forty entries per channel over the cached day: the window holds three of
    // them, so reading the channel whole is thirteen times the work of reading
    // the window.
    cache.applySnapshot({
      for (final id in ids)
        id: [
          for (var n = 0; n < 40; n++)
            EpgEntry(
              id: '$id-$n',
              kind: 'program',
              catalogItemId: 'item-$id-$n',
              startAt: now.subtract(const Duration(hours: 20)).add(Duration(minutes: n * 60)),
              endAt: now.subtract(const Duration(hours: 20)).add(Duration(minutes: (n + 1) * 60)),
              title: '$id $n',
            ),
        ],
    }, from: now.subtract(const Duration(hours: 24)));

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
            currentChannelId: ids.first,
            onSelectLiveChannel: (_) {},
            onClose: () {},
            clock: () => now,
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final painted = paintedCells(tester);
    expect(painted, isNotEmpty, reason: 'the guide drew nothing, so nothing was read');
    final onAir = cache.entriesInRange(ids.first, now.subtract(const Duration(minutes: 1)), now);
    expect(onAir, isNotEmpty, reason: 'the fixture has a program on air to draw');
    expect(painted.map((c) => c.entryId), contains(onAir.first.id), reason: 'the cell on air was drawn from the window read');
    expect(cache.decodedChannelCount, 0,
        reason: 'the guide parsed ${cache.decodedChannelCount} channel(s) whole to draw a four hour window');
  });
}
