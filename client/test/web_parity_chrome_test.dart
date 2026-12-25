// Web playback parity in the browser: the Diagnostics page reports the engine
// and capabilities without a missing-platform error, and the debug overlay
// reports what a browser cannot give (process CPU/RSS) instead of zeroes.
//
//   flutter test --platform chrome test/web_parity_chrome_test.dart
import 'package:client/log/log.dart';
import 'package:client/log/memory_log_sink.dart';
import 'package:client/pages/diagnostics_page.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/video/video_engine.dart';
import 'package:client/widgets/debug_overlay.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  if (!kIsWeb) {
    test('web parity tests need Chrome', () {},
        skip: 'run with: flutter test --platform chrome test/web_parity_chrome_test.dart');
    return;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiScaleOverride.notifier.value = null;
    Log.configure(level: LogLevel.info, sink: MemoryLogSink());
  });

  tearDown(() async {
    await Log.close();
    Log.configure(level: LogLevel.error);
  });

  testWidgets('Diagnostics reports the browser engine and capabilities', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => UiScaleHost(child: child!),
      home: const DiagnosticsPage(),
    ));
    await tester.pumpAndSettle();
    final engine = tester.widget<Text>(find.byKey(const Key('diagnostics-engine-value'))).data!;
    expect(engine, contains('browser <video>'));
    expect(engine, contains('browser media stack'));
    final capabilities = tester.widget<Text>(find.byKey(const Key('diagnostics-capabilities-value'))).data!;
    expect(capabilities, contains('players at once: 2'));
    expect(capabilities, contains('paired audio: no'));
    expect(capabilities, contains('opens at position: yes'));
    expect(find.byKey(const Key('diagnostics-ring-tile')), findsOneWidget);
    final lines = (Log.ring as MemoryLogSink).lines;
    expect(lines.where((l) => l.contains('MissingPluginException')), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the debug overlay shows capabilities and no fake process metrics on the web', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DebugOverlay(
          controller: null,
          engineName: videoEngine.name,
          decoderPreference: videoEngine.decoderSummary,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.text('Players at once'), findsOneWidget);
    expect(find.text('Paired audio'), findsOneWidget);
    expect(find.text('not available here'), findsOneWidget);
    expect(find.text('browser <video>'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
