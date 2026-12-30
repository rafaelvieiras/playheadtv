// Boots the real client in headless Chrome through `main()` and checks the
// first-run web screen: no stored connection means the server address page.
// Run with: flutter test --platform chrome test/web_boot_chrome_test.dart
import 'package:client/config/web_config.dart';
import 'package:client/log/diag.dart';
import 'package:client/main.dart' as app;
import 'package:client/services/perf_trace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/web_test_dom_stub.dart'
    if (dart.library.js_interop) 'support/web_test_dom_web.dart' as dom;

Future<void> _waitFor(WidgetTester tester, Finder finder, {Duration timeout = const Duration(seconds: 15)}) async {
  final watch = Stopwatch()..start();
  while (finder.evaluate().isEmpty) {
    if (watch.elapsed > timeout) {
      fail('timed out waiting for $finder after ${watch.elapsed}');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  if (!kIsWeb) {
    test('web boot smoke needs Chrome', () {},
        skip: 'run with: flutter test --platform chrome test/web_boot_chrome_test.dart');
    return;
  }

  testWidgets('a cold web boot reaches the first-run server address screen', (tester) async {
    SharedPreferences.setMockInitialValues({});
    dom.removeLocalStorage(webConfigStorageKey);
    dom.removeLocalStorage('playheadtv_device_id');
    dom.setQuery('');

    await app.main();
    await _waitFor(tester, find.byKey(const Key('server-url-page')));
    // The route is instant; the page still loads its settings before it draws
    // the form, so wait for the field instead of assuming the same frame.
    await _waitFor(tester, find.byKey(const Key('server-url-field')));
    expect(find.byKey(const Key('server-url-field')), findsOneWidget);
    expect(find.byKey(const Key('server-url-continue-button')), findsOneWidget);

    // A browser tab has no process exit: Escape on the first screen must stay
    // put, not open an exit dialog or a native system sheet. (The key-driven
    // navigation itself is covered by the VM widget tests; this smoke proves
    // the compiled app boots in Chrome and paints the first screen.)
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('server-url-page')), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    // main() starts the app's periodic diagnostics and the update-overlay
    // delay; stop them so the test leaves no pending timer behind.
    Diag.stop();
    BootTrace.stopHeartbeat();
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpWidget(const SizedBox());
  });
}
