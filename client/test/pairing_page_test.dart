import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:client/config/connection_settings.dart';
import 'package:client/main.dart' show AppConfig;
import 'package:client/pages/pairing_page.dart';
import 'package:client/services/settings_service.dart';

const _server = 'http://server.example.com:9394';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

Map<String, Object> _started(String pin) =>
    {'pin': pin, 'poll_secret': 'a' * 64, 'expires_in': 600, 'poll_interval': 1};

Future<void> _pump(
  WidgetTester tester,
  http.Client client, {
  PairingDone? onDone,
  ConnectMode? mode = ConnectMode.code,
}) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: PairingPage(
      serverUrl: _server,
      httpClient: client,
      onDone: onDone,
      initialMode: mode,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

String _pinShown(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('pairing-pin'))).data!;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppConfig.applyStoredConnection(const ConnectionSettings());
  });

  testWidgets('shows the PIN and a QR that encodes <server>/pin?code=<PIN>', (tester) async {
    final client = MockClient((r) async => r.url.path == '/pair' ? _json(_started('ABCD-EFGH')) : _json({'status': 'pending'}));
    await _pump(tester, client);
    expect(_pinShown(tester), 'ABCD-EFGH');
    expect(find.byKey(const ValueKey<String>('pairing-qr-data:$_server/pin?code=ABCD-EFGH')), findsOneWidget);
    // Leave no pending poll timer behind.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pending then approved stores the connection and calls onDone', (tester) async {
    var polls = 0;
    var done = false;
    final client = MockClient((r) async {
      if (r.url.path == '/pair') return _json(_started('ABCD-EFGH'));
      polls++;
      if (polls < 2) return _json({'status': 'pending'});
      return _json({
        'status': 'approved',
        'device_token': 'device-token-value',
        'jellyfin_url': 'http://jellyfin.example.com:8096',
        'jellyfin_api_key': 'jellyfin-key-value',
      });
    });
    await _pump(tester, client, onDone: (_) => done = true);
    for (var i = 0; i < 6 && !done; i++) {
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(polls, greaterThanOrEqualTo(2));
    expect(done, isTrue);
    final stored = (await SettingsService.create()).connection;
    expect(stored.playheadBaseUrl, _server);
    expect(stored.playheadDeviceToken, 'device-token-value');
    expect(stored.jellyfinUrl, 'http://jellyfin.example.com:8096');
    expect(AppConfig.isConnectionConfigured, isTrue);
  });

  testWidgets('an expired pairing (poll 404) asks for a fresh PIN', (tester) async {
    var starts = 0;
    final client = MockClient((r) async {
      if (r.url.path == '/pair') {
        starts++;
        return _json(_started(starts == 1 ? 'AAAA-BBBB' : 'CCCC-DDDD'));
      }
      return _json({'error': 'not found'}, 404);
    });
    await _pump(tester, client);
    expect(_pinShown(tester), 'AAAA-BBBB');
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(starts, 2);
    expect(_pinShown(tester), 'CCCC-DDDD');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an invalid server response shows an error and no PIN', (tester) async {
    final client = MockClient((_) async => http.Response('<html>not the api</html>', 200));
    await _pump(tester, client);
    expect(find.byKey(const Key('pairing-error')), findsOneWidget);
    expect(find.byKey(const Key('pairing-pin')), findsNothing);
    expect(find.byKey(const Key('pairing-retry-button')), findsOneWidget);
  });

  testWidgets('only arrows and Select reach "Select another server"', (tester) async {
    final client = MockClient((r) async => r.url.path == '/pair' ? _json(_started('ABCD-EFGH')) : _json({'status': 'pending'}));
    await _pump(tester, client);
    for (var i = 0; i < 12; i++) {
      final focused = FocusManager.instance.primaryFocus;
      final label = focused?.debugLabel ?? '';
      if (label.contains('select-server')) break;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('server-url-page')), findsOneWidget);
  });

  testWidgets('an approval the client cannot use shows the error and offers a retry', (tester) async {
    final client = MockClient((r) async {
      if (r.url.path == '/pair') return _json(_started('ABCD-EFGH'));
      // A token with a line break must never reach a header.
      return _json({
        'status': 'approved',
        'device_token': 'tok\r\nX-Evil: 1',
        'jellyfin_url': 'http://jellyfin.example.com:8096',
        'jellyfin_api_key': 'key',
      });
    });
    await _pump(tester, client);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(AppConfig.isConnectionConfigured, isFalse);
    expect((await SettingsService.create()).connection.playheadDeviceToken, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Back from "Select another server" returns to the same PIN', (tester) async {
    final client = MockClient((r) async => r.url.path == '/pair' ? _json(_started('ABCD-EFGH')) : _json({'status': 'pending'}));
    await _pump(tester, client);
    await tester.ensureVisible(find.byKey(const Key('pairing-select-server-button')));
    await tester.tap(find.byKey(const Key('pairing-select-server-button')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('server-url-page')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('pairing-page')), findsOneWidget);
    expect(_pinShown(tester), 'ABCD-EFGH');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Back from "Enter details manually" returns to the same PIN', (tester) async {
    final client = MockClient((r) async => r.url.path == '/pair' ? _json(_started('ABCD-EFGH')) : _json({'status': 'pending'}));
    await _pump(tester, client);
    await tester.ensureVisible(find.byKey(const Key('pairing-manual-button')));
    await tester.tap(find.byKey(const Key('pairing-manual-button')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('pairing-page')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('pairing-page')), findsOneWidget);
    expect(_pinShown(tester), 'ABCD-EFGH');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('choosing another server restarts pairing against it', (tester) async {
    final seen = <String>[];
    final client = MockClient((r) async {
      seen.add('${r.url.host}${r.url.path}');
      if (r.url.path == '/version') return http.Response('{"version":"dev","api_version":1}', 200);
      if (r.url.path == '/pair') return _json(_started(r.url.host == 'other.example.com' ? 'WXYZ-2345' : 'ABCD-EFGH'));
      return _json({'status': 'pending'});
    });
    await _pump(tester, client);
    await tester.ensureVisible(find.byKey(const Key('pairing-select-server-button')));
    await tester.tap(find.byKey(const Key('pairing-select-server-button')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.enterText(find.byKey(const Key('server-url-field')), 'other.example.com');
    await tester.ensureVisible(find.byKey(const Key('server-url-continue-button')));
    await tester.tap(find.byKey(const Key('server-url-continue-button')));
    await tester.pumpAndSettle(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('pairing-page')), findsOneWidget);
    expect(_pinShown(tester), 'WXYZ-2345');
    expect(seen, contains('other.example.com/pair'));
    await tester.pumpWidget(const SizedBox());
  });
  test('the default mode is credentials except on a television', () {
    expect(defaultConnectMode(isTelevision: false), ConnectMode.credentials);
    expect(defaultConnectMode(isTelevision: true), ConnectMode.code);
  });

  testWidgets('starts on the sign-in form without requesting a pairing code', (tester) async {
    final paths = <String>[];
    final client = MockClient((r) async {
      paths.add(r.url.path);
      if (r.url.path == '/pair') return _json(_started('ABCD-EFGH'));
      return _json({'status': 'pending'});
    });
    await _pump(tester, client, mode: null);
    expect(find.byKey(const Key('pairing-email-field')), findsOneWidget);
    expect(find.byKey(const Key('pairing-password-field')), findsOneWidget);
    expect(find.byKey(const Key('pairing-sign-in-button')), findsOneWidget);
    expect(find.byKey(const Key('pairing-pin')), findsNothing);
    expect(paths, isEmpty);

    await tester.tap(find.byKey(const Key('pairing-mode-code')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_pinShown(tester), 'ABCD-EFGH');
    expect(paths, ['/pair']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('signing in stores the connection and calls onDone without a PIN', (tester) async {
    final requests = <Map<String, Object?>>[];
    var done = false;
    final client = MockClient((r) async {
      requests.add(jsonDecode(r.body) as Map<String, Object?>);
      expect(r.url.path, '/pair/credentials');
      return _json({
        'status': 'approved',
        'device_token': 'device-token-value',
        'jellyfin_url': 'http://jellyfin.example.com:8096',
        'jellyfin_api_key': 'jellyfin-key-value',
      });
    });
    await _pump(tester, client, mode: null, onDone: (_) => done = true);
    await tester.enterText(find.byKey(const Key('pairing-email-field')), ' user@example.com ');
    await tester.enterText(find.byKey(const Key('pairing-password-field')), 'secret-password');
    await tester.ensureVisible(find.byKey(const Key('pairing-sign-in-button')));
    await tester.tap(find.byKey(const Key('pairing-sign-in-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(done, isTrue);
    expect(requests, hasLength(1));
    expect(requests.single['email'], 'user@example.com');
    expect(requests.single['password'], 'secret-password');
    expect(requests.single['platform'], isNotEmpty);
    expect(requests.single.containsKey('jellyfin_url'), isFalse);
    final stored = (await SettingsService.create()).connection;
    expect(stored.playheadBaseUrl, _server);
    expect(stored.playheadDeviceToken, 'device-token-value');
    expect(stored.jellyfinUrl, 'http://jellyfin.example.com:8096');
    expect(AppConfig.isConnectionConfigured, isTrue);
  });

  testWidgets('wrong credentials show an error and keep the sign-in form', (tester) async {
    var done = false;
    final client = MockClient((_) async => _json({'error': 'invalid email or password'}, 401));
    await _pump(tester, client, mode: null, onDone: (_) => done = true);
    await tester.enterText(find.byKey(const Key('pairing-email-field')), 'user@example.com');
    await tester.enterText(find.byKey(const Key('pairing-password-field')), 'wrong');
    await tester.ensureVisible(find.byKey(const Key('pairing-sign-in-button')));
    await tester.tap(find.byKey(const Key('pairing-sign-in-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(done, isFalse);
    expect(find.byKey(const Key('pairing-error')), findsOneWidget);
    expect(find.byKey(const Key('pairing-email-field')), findsOneWidget);
    expect(AppConfig.isConnectionConfigured, isFalse);
  });

  testWidgets('a server without Jellyfin asks for it inline and then signs in', (tester) async {
    var calls = 0;
    var done = false;
    final bodies = <Map<String, Object?>>[];
    final client = MockClient((r) async {
      calls++;
      final body = jsonDecode(r.body) as Map<String, Object?>;
      bodies.add(body);
      if (calls == 1) return _json({'error': 'no media server configured'}, 422);
      expect(body['jellyfin_url'], 'http://jellyfin.example.com:8096');
      expect(body['jellyfin_api_key'], 'jellyfin-key');
      return _json({
        'status': 'approved',
        'device_token': 'device-token-value',
        'jellyfin_url': 'http://jellyfin.example.com:8096',
        'jellyfin_api_key': 'jellyfin-key',
      });
    });
    await _pump(tester, client, mode: null, onDone: (_) => done = true);
    await tester.enterText(find.byKey(const Key('pairing-email-field')), 'user@example.com');
    await tester.enterText(find.byKey(const Key('pairing-password-field')), 'secret-password');
    await tester.ensureVisible(find.byKey(const Key('pairing-sign-in-button')));
    await tester.tap(find.byKey(const Key('pairing-sign-in-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('pairing-jellyfin-url-field')), findsOneWidget);
    expect(find.byKey(const Key('pairing-jellyfin-key-field')), findsOneWidget);
    expect(done, isFalse);
    expect(bodies.first.containsKey('jellyfin_url'), isFalse);
    await tester.enterText(find.byKey(const Key('pairing-jellyfin-url-field')), 'http://jellyfin.example.com:8096');
    await tester.enterText(find.byKey(const Key('pairing-jellyfin-key-field')), 'jellyfin-key');
    await tester.ensureVisible(find.byKey(const Key('pairing-sign-in-button')));
    await tester.tap(find.byKey(const Key('pairing-sign-in-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(calls, 2);
    expect(done, isTrue);
  });

}
