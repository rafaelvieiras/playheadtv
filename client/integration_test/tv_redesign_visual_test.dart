// Visual smoke test for the Android TV Variant C redesign (television form
// factor on the Linux desktop runner). Boots the real app against the fixture
// backend and captures Home, Guide, Channels, Settings and the player OSD with
// the quick settings modal, so the redesign can be inspected end to end.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:client/main.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/backend_fixture.dart';
import 'support/offline_helpers.dart';
import 'support/video_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('TV Variant C screens render with the fixture backend', (tester) async {
    final env = Platform.environment;
    final shotDir = Directory(env['PLAYHEADTV_SHOT_DIR'] ?? '/tmp/ptv-tv-shots')..createSync(recursive: true);
    final backend = BackendFixture();
    final video = VideoFixture();
    await video.start();
    await backend.start();
    addTearDown(() async {
      await backend.stop();
      await video.stop();
    });
    final token = await backend.createDeviceToken();
    final chA = await seedChannel(backend, number: 111, prefix: 'TVRED', items: 4, itemMs: 60000);
    final chB = await seedChannel(backend, number: 112, prefix: 'TVGRN', items: 4, itemMs: 60000);

    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    UiScaleOverride.notifier.value = null;
    AppConfig.overrideForTest(
      jellyfinUrl: video.baseUrl,
      jellyfinApiKey: 'fake-test-key',
      playheadBaseUrl: backend.baseUrl,
      playheadDeviceToken: token,
      cacheSyncInterval: const Duration(minutes: 5),
    );
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1920, 1080);

    Future<void> settle([int ms = 450]) async {
      await tester.pump(Duration(milliseconds: ms));
      await tester.pump(Duration(milliseconds: ms));
    }

    Future<void> shot(String name, Finder anchor) async {
      await settle(250);
      RenderObject? ro = anchor.evaluate().first.renderObject;
      RenderRepaintBoundary? boundary;
      while (ro != null) {
        if (ro is RenderRepaintBoundary) boundary = ro;
        ro = ro.parent;
      }
      if (boundary == null) {
        // ignore: avoid_print
        print('[tv-shots] no boundary for $name');
        return;
      }
      await tester.runAsync(() async {
        final image = await boundary!.toImage(pixelRatio: 1.0);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${shotDir.path}/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
        image.dispose();
      });
      // ignore: avoid_print
      print('[tv-shots] wrote $name.png');
    }

    await tester.pumpWidget(const PlayheadSpikeApp());
    await pumpUntil(
      tester,
      () => find.byKey(Key('mosaic-tile-$chA')).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 30),
      failMessage: 'Home did not load',
    );
    await settle(600);
    await shot('01-home', find.byKey(const Key('mosaic-page')));

    await tester.tap(find.byKey(const Key('tv-tab-guide')));
    await pumpUntil(
      tester,
      () => find.byKey(const Key('epg-rows')).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 30),
      failMessage: 'Guide did not load',
    );
    await settle(700);
    await shot('02-guide', find.byKey(const Key('tv-guide-page')));

    await tester.tap(find.byKey(const Key('tv-tab-channels')));
    await pumpUntil(
      tester,
      () => find.byKey(const Key('tv-channels-grid')).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 30),
      failMessage: 'Channels did not load',
    );
    await settle(500);
    await shot('03-channels', find.byKey(const Key('tv-channels-page')));
    expect(find.byKey(Key('tv-channel-tile-$chB')), findsOneWidget);

    await tester.tap(find.byKey(const Key('tv-tab-settings')));
    await pumpUntil(
      tester,
      () => find.byKey(const Key('settings-page-title')).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 20),
      failMessage: 'Settings did not open',
    );
    await settle(500);
    await shot('04-settings', find.byKey(const Key('settings-page')));

    await tester.tap(find.byKey(const Key('tv-tab-home')));
    await pumpUntil(
      tester,
      () => find.byKey(const Key('mosaic-page')).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 20),
      failMessage: 'Home did not return',
    );
    await settle(500);
    await tester.tap(find.byKey(Key('mosaic-tile-$chA')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpUntil(
      tester,
      () =>
          find.byKey(const Key('mosaic-page')).evaluate().isEmpty &&
          find.byKey(const Key('channel-osd')).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 30),
      failMessage: 'Player did not open',
    );
    if (!osdVisible(tester)) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 200));
    }
    await pumpUntil(
      tester,
      () => osdVisible(tester),
      timeout: const Duration(seconds: 5),
      failMessage: 'OSD did not show',
    );
    await settle(300);
    await shot('05-player', find.byType(Scaffold).first);

    await tester.tap(find.byKey(const Key('osd-btn-settings')));
    await pumpUntil(
      tester,
      () => find.byKey(const Key('osd-quick-settings')).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 5),
      failMessage: 'Quick settings did not open',
    );
    await settle(300);
    await shot('06-player-quick-settings', find.byType(Scaffold).first);
  });
}
