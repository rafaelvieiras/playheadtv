// E2E suite for the channel OSD (issue #16): layout elements and focus mode.
// Same harness as track_selector_test.dart (VideoFixture with 2 audio tracks).
import 'package:client/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/backend_fixture.dart';
import 'support/key_focus.dart';
import 'support/video_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('channel OSD (real e2e)', () {
    late BackendFixture backend;
    late VideoFixture video;
    late String channelId;

    setUpAll(() async {
      backend = BackendFixture();
      video = VideoFixture();
      await video.start(audioTracks: 2);
      await backend.start();

      channelId = await backend.createChannel(number: 4, name: 'Osd Channel 4');
      final mediaSourceId = await backend.createLocalFolderMediaSource(name: 'Osd source 4');
      final catalogItemIds = await backend.syncCatalogItems(mediaSourceId, [
        {'external_id': 'osd-4-a', 'kind': 'episode', 'title': 'OSD PROGRAM 4 A', 'duration_ms': 1800000},
        {'external_id': 'osd-4-b', 'kind': 'other', 'title': 'OSD COMMERCIAL 4', 'duration_ms': 1800000},
      ]);
      final blockId = await backend.createBlockWithItems(catalogItemIds);
      await backend.createScheduleOnce(
        channelId: channelId,
        blockId: blockId,
        startAt: DateTime.now().toUtc().subtract(const Duration(seconds: 3)),
      );

      final deviceToken = await backend.createDeviceToken();

      AppConfig.overrideForTest(
        jellyfinUrl: video.baseUrl,
        jellyfinApiKey: 'fake-test-key',
        playheadBaseUrl: backend.baseUrl,
        playheadDeviceToken: deviceToken,
      );
    });

    tearDownAll(() async {
      await backend.stop();
      await video.stop();
    });

    setUp(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
      // Always lands on the player (not the mosaic) with the lowest-number
      // channel, same pattern as channel_navigation_test.dart.
      await prefs.setString('last_watched_channel_id', 'nonexistent-channel-fixture-osd');
    });

    Future<void> pumpUntil(
      WidgetTester tester,
      bool Function() condition, {
      Duration timeout = const Duration(seconds: 15),
      String? failMessage,
    }) async {
      final deadline = DateTime.now().add(timeout);
      while (!condition()) {
        if (DateTime.now().isAfter(deadline)) {
          fail(failMessage ?? 'condition not met within $timeout');
        }
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    bool osdVisible(WidgetTester tester) {
      final finder = find.byKey(const Key('osd-clock-fade'));
      if (finder.evaluate().isEmpty) return false;
      return tester.widget<AnimatedOpacity>(finder).opacity == 1;
    }

    // A channel change is announced by the corner banner now, not by the OSD:
    // booting leaves the OSD hidden, and this waits until the picture is up (the
    // banner appeared) so the tests that follow start from a playing channel.
    Future<void> bootAndHideOsd(WidgetTester tester) async {
      await tester.pumpWidget(const PlayheadSpikeApp());
      await pumpUntil(tester, () => find.byKey(const Key('channel-banner')).evaluate().isNotEmpty,
          failMessage: 'the channel banner never appeared at boot');
      await pumpUntil(tester, () => !osdVisible(tester), timeout: const Duration(seconds: 8),
          failMessage: 'the OSD was up before Select');
    }

    testWidgets('OSD shows title, channel line, clock, end time, disabled transport controls and the audio button', (tester) async {
      await bootAndHideOsd(tester);
      await pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pump();
      await pumpUntil(tester, () => osdVisible(tester), failMessage: 'Enter did not show the OSD');

      expect(tester.widget<Text>(find.byKey(const Key('osd-item-title'))).data, 'OSD PROGRAM 4 A');
      expect(tester.widget<Text>(find.byKey(const Key('osd-channel-number'))).data, 'CH 4');
      expect(find.byKey(const Key('osd-clock')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('osd-ends-at'))).data, startsWith('Ends '));
      // Variant C: the compact OSD carries the play/pause shortcut; the rest
      // of the transport row expands only in focus mode (next test).
      expect(find.byKey(const Key('osd-btn-play-pause')), findsOneWidget);
      for (final k in ['previous', 'rewind', 'fast-forward', 'next']) {
        expect(find.byKey(Key('osd-btn-$k')), findsNothing,
            reason: 'expanded transport control $k should stay out of the compact OSD');
      }
      // The fixture clip has 2 audio tracks and no subtitle track; media info
      // loads asynchronously, so wait for the audio button to appear.
      await pumpUntil(
        tester,
        () => find.byKey(const Key('osd-btn-audio')).evaluate().isNotEmpty,
        failMessage: 'audio button never appeared in the OSD',
      );
      expect(find.byKey(const Key('osd-btn-audio')), findsOneWidget);
      expect(find.byKey(const Key('osd-btn-captions')), findsNothing);
      expect(find.byKey(const Key('osd-btn-channels')), findsOneWidget,
          reason: 'the Variant C OSD opens the Channels wall from its quiet actions');
      expect(find.byKey(const Key('osd-channels-title')), findsNothing, reason: 'no recent channels with a single channel');
    });

    testWidgets('in focus mode Up/Down move OSD focus instead of switching channel, and Back hides the OSD', (tester) async {
      await bootAndHideOsd(tester);
      await pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pump();
      await pumpUntil(tester, () => osdVisible(tester), failMessage: 'Enter did not show the OSD');

      // The first arrow after Select enters focus mode instead of switching
      // channel; later arrows only move focus.
      await pressKey(tester, LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await pressKey(tester, LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(tester.widget<Text>(find.byKey(const Key('osd-channel-number'))).data, 'CH 4',
          reason: 'arrow keys in focus mode must not switch channel (only one channel exists, so also check the OSD stayed)');
      for (final k in ['previous', 'rewind', 'play-pause', 'fast-forward', 'next']) {
        expect(find.byKey(Key('osd-btn-$k')), findsOneWidget,
            reason: 'expanded transport control $k missing in focus mode');
      }
      expect(osdVisible(tester), isTrue);
      expect(find.byKey(const Key('osd-btn-channels')), findsOneWidget,
          reason: 'the Variant C OSD keeps the Channels quiet action in focus mode');
      expect(find.byKey(const Key('osd-channels-title')), findsNothing, reason: 'no recent channels with a single channel');

      await pressKey(tester, LogicalKeyboardKey.escape);
      await tester.pump();
      await pumpUntil(tester, () => !osdVisible(tester), failMessage: 'Back did not hide the OSD in focus mode');
      expect(find.byKey(const Key('osd-channel-number')), findsOneWidget, reason: 'Back must not leave the player');
    });
  });
}
