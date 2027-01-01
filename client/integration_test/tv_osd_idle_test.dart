// E2E regression: the TV OSD (and its quick settings modal) must close after
// the configured idle timeout, not only in plain mode.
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

  testWidgets('the TV OSD and its quick settings modal close after idle', (tester) async {
    final backend = BackendFixture();
    final video = VideoFixture();
    await video.start(audioTracks: 2);
    await backend.start();
    final channelId = await backend.createChannel(number: 4, name: 'Idle Channel 4');
    final mediaSourceId = await backend.createLocalFolderMediaSource(name: 'Idle source 4');
    final catalogItemIds = await backend.syncCatalogItems(mediaSourceId, [
      {'external_id': 'idle-4-a', 'kind': 'episode', 'title': 'IDLE PROGRAM 4 A', 'duration_ms': 1800000},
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
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await prefs.setString('last_watched_channel_id', 'nonexistent-idle');

    Future<void> pumpUntil(
      bool Function() condition, {
      Duration timeout = const Duration(seconds: 20),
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

    bool osdVisible() {
      final finder = find.byKey(const Key('osd-clock-fade'));
      if (finder.evaluate().isEmpty) return false;
      return tester.widget<AnimatedOpacity>(finder).opacity == 1;
    }

    String? elapsed() {
      final finder = find.byKey(const Key('osd-elapsed'));
      if (finder.evaluate().isEmpty) return null;
      return tester.widget<Text>(finder).data;
    }

    await tester.pumpWidget(const PlayheadSpikeApp());
    await pumpUntil(() => find.byKey(const Key('channel-banner')).evaluate().isNotEmpty,
        failMessage: 'the channel banner never appeared at boot');
    await pumpUntil(() => !osdVisible(), timeout: const Duration(seconds: 8),
        failMessage: 'the OSD never auto-hid after boot');

    await pressKey(tester, LogicalKeyboardKey.enter);
    await tester.pump();
    await pumpUntil(() => osdVisible(), failMessage: 'Select did not show the OSD');
    await pressKey(tester, LogicalKeyboardKey.arrowDown); // focus mode -> quiet row (Dimmer here)
    await tester.pump();
    await pressKey(tester, LogicalKeyboardKey.arrowRight); // Settings, the next quiet action
    await tester.pump();
    await pressKey(tester, LogicalKeyboardKey.enter);
    await tester.pump();
    await pumpUntil(
      () => find.byKey(const Key('osd-quick-settings')).evaluate().isNotEmpty,
      failMessage: 'Select on Settings did not open the quick settings modal',
    );

    // Focus mode must leave the picture playing.
    final before = elapsed();
    await tester.pump(const Duration(seconds: 2));
    final after = elapsed();
    expect(after, isNot(before), reason: 'opening the TV OSD controls paused the picture');

    // The default OSD timeout is 5 s; inactivity must hide the OSD and close
    // the modal that was open over it.
    await pumpUntil(
      () => !osdVisible(),
      timeout: const Duration(seconds: 7),
      failMessage: 'the OSD stayed visible after the idle timeout',
    );
    expect(find.byKey(const Key('osd-quick-settings')), findsNothing,
        reason: 'the quick settings modal stayed open after the OSD closed');

    await backend.stop();
    await video.stop();
  });
}
