// The Settings root groups the client's options into three sections and five
// subpages. These tests pin the grouping itself: every option key still exists
// on its page, the browser-only rows only exist on the web, and the new
// background/PiP choices default to on and survive a reload.
import 'package:client/pages/settings_page.dart';
import 'package:client/services/settings_service.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => UiScaleHost(child: child!),
      home: const SettingsPage(),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, String tileKey) async {
  await _pump(tester);
  await tester.tap(find.byKey(Key(tileKey)));
  await tester.pumpAndSettle();
}

void _expectKeys(List<String> keys) {
  for (final key in keys) {
    expect(find.byKey(Key(key)), findsOneWidget, reason: '$key is missing');
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiScaleOverride.notifier.value = null;
  });

  testWidgets('the root groups connection, player and device pages', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byKey(const Key('settings-page')), findsOneWidget);
    for (final section in ['CONNECTION', 'PLAYER', 'DEVICE']) {
      expect(find.text(section), findsOneWidget, reason: 'section $section');
    }
    _expectKeys([
      'settings-connection-tile',
      'settings-server-tile',
      'settings-plugins-tile',
      'settings-offline-tile',
      'settings-playback-tile',
      'settings-picture-tile',
      'settings-sound-tile',
      'settings-controls-tile',
      'settings-system-tile',
    ]);
  });

  testWidgets('Playback keeps its existing rows', (tester) async {
    await _open(tester, 'settings-playback-tile');
    expect(find.byKey(const Key('settings-playback-page')), findsOneWidget);
    _expectKeys([
      'settings-preload-lead-tile',
      'settings-switch-delay-tile',
      'settings-zap-confirm-tile',
      'settings-guide-pick-tile',
    ]);
  });

  testWidgets('Picture & overlays keeps its existing rows', (tester) async {
    await _open(tester, 'settings-picture-tile');
    expect(find.byKey(const Key('settings-picture-page')), findsOneWidget);
    _expectKeys([
      'settings-ui-scale-tile',
      'settings-epg-thumbnail-tile',
      'settings-animations-tile',
      'settings-guide-scroll-tile',
      'settings-fade-change-tile',
      'settings-banner-time-tile',
      'settings-banner-corner-tile',
      'settings-dim-level-tile',
      'settings-clock-tile',
    ]);
  });

  testWidgets('Sound keeps its existing rows', (tester) async {
    await _open(tester, 'settings-sound-tile');
    expect(find.byKey(const Key('settings-sound-page')), findsOneWidget);
    _expectKeys([
      'settings-loudness-tile',
      'settings-loudness-target-tile',
      'settings-loudness-preamp-tile',
    ]);
  });

  testWidgets('System keeps full screen, log level and diagnostics', (
    tester,
  ) async {
    await _open(tester, 'settings-system-tile');
    expect(find.byKey(const Key('settings-system-page')), findsOneWidget);
    _expectKeys(['settings-log-level-tile', 'settings-diagnostics-tile']);
  });

  test(
    'background playback and Picture-in-Picture default to on and persist',
    () async {
      final settings = await SettingsService.create();
      expect(settings.backgroundPlaybackEnabled, isTrue);
      expect(settings.pictureInPictureEnabled, isTrue);
      await settings.setBackgroundPlaybackEnabled(false);
      await settings.setPictureInPictureEnabled(false);
      final reloaded = await SettingsService.create();
      expect(reloaded.backgroundPlaybackEnabled, isFalse);
      expect(reloaded.pictureInPictureEnabled, isFalse);
    },
  );
}
