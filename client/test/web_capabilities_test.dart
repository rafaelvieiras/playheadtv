// Capability flags in the screens: a browser-like platform has no resizable
// window (the full-screen row is hidden) and logs to an in-memory ring instead
// of a file (Diagnostics shows the ring, never a file bundle action).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:client/log/log.dart';
import 'package:client/log/memory_log_sink.dart';
import 'package:client/pages/diagnostics_page.dart';
import 'package:client/pages/settings_page.dart';
import 'package:client/platform/platform.dart';
import 'package:client/services/app_exit.dart';
import 'package:client/services/app_window.dart';
import 'package:client/services/screen_awake.dart';
import 'package:client/ui/ui_scale.dart';

/// A browser-shaped platform: no window, no exit, no wake lock, no disk. Only
/// the capability getters the screens read are implemented; anything else a
/// test accidentally reaches raises through noSuchMethod.
class _WebLikePlatform implements Platform {
  @override
  String get operatingSystem => 'web';
  @override
  bool get isWeb => true;
  @override
  bool get isAndroid => false;
  @override
  bool get isIOS => false;
  @override
  bool get isLinux => false;
  @override
  bool get isWindows => false;
  @override
  Map<String, String> get environment => const {};
  @override
  String get hostname => 'browser-test';
  @override
  AppWindow? get appWindow => null;
  @override
  AppExit? get appExit => null;
  @override
  ScreenAwake? get screenAwake => null;
  @override
  Map<String, Object?> readConfig([Map<String, String>? env]) => const {};
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pump(WidgetTester tester, Widget page) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => UiScaleHost(child: child!),
    home: page,
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiScaleOverride.notifier.value = null;
    Log.configure(level: LogLevel.error);
  });
  tearDown(() async {
    Platforms.install(null);
    screenAwakeOverride = null;
    appWindowOverride = null;
    appExitOverride = null;
    await Log.close();
    Log.configure(level: LogLevel.error);
  });

  testWidgets('Settings hides native rows and shows the browser playback rows on a browser', (tester) async {
    Platforms.install(_WebLikePlatform());
    await _pump(tester, const SettingsPage());
    expect(find.byKey(const Key('settings-page')), findsOneWidget);

    await tester.tap(find.byKey(const Key('settings-playback-tile')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings-playback-page')), findsOneWidget);
    expect(find.byKey(const Key('settings-video-engine-tile')), findsNothing);
    expect(find.byKey(const Key('settings-background-playback-tile')), findsOneWidget);
    expect(find.byKey(const Key('settings-picture-in-picture-tile')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('settings-background-playback-value'))).data, 'On');
    expect(tester.widget<Text>(find.byKey(const Key('settings-picture-in-picture-value'))).data, 'On');

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-system-tile')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings-system-page')), findsOneWidget);
    expect(find.byKey(const Key('settings-fullscreen-tile')), findsNothing);
    expect(find.byKey(const Key('settings-diagnostics-tile')), findsOneWidget);
    expect(find.text('Recent log in memory and log level'), findsOneWidget);
  });

  test('the capabilities label names every engine capability', () {
    expect(
      engineCapabilitiesLabel(maxConcurrentDecoders: 2, supportsPairedAudio: false, opensAtPosition: false),
      'players at once: 2 · paired audio: no · opens at position: no',
    );
    expect(
      engineCapabilitiesLabel(maxConcurrentDecoders: 1, supportsPairedAudio: true, opensAtPosition: true),
      'players at once: 1 · paired audio: yes · opens at position: yes',
    );
  });

  testWidgets('Diagnostics shows the in-memory ring instead of a file bundle action', (tester) async {
    final sink = MemoryLogSink();
    Log.configure(level: LogLevel.info, sink: sink);
    Log.info('app', 'a line kept in the ring');
    await _pump(tester, const DiagnosticsPage());
    final path = tester.widget<Text>(find.byKey(const Key('diagnostics-path-value'))).data!;
    expect(path, contains('in memory'));
    expect(find.byKey(const Key('diagnostics-ring-tile')), findsOneWidget);
    expect(find.byKey(const Key('diagnostics-bundle-tile')), findsNothing);

    // Reach the ring row (the level row has the initial focus) and open it.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('diagnostics-ring-dialog')), findsOneWidget);
    expect(
      tester.widget<SelectableText>(find.byKey(const Key('diagnostics-ring-text'))).data,
      contains('a line kept in the ring'),
    );
    await tester.tap(find.byKey(const Key('diagnostics-ring-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('diagnostics-ring-dialog')), findsNothing);
  });
}
