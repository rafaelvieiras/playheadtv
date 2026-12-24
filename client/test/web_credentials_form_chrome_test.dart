// The web connect screen must expose the sign-in credentials as a real HTML
// form so password managers (Bitwarden, Chrome, 1Password) can find and fill
// the e-mail/password pair, while still feeding the Flutter controllers.
// Run with: flutter test --platform chrome test/web_credentials_form_chrome_test.dart
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:client/config/connection_settings.dart';
import 'package:client/main.dart' show AppConfig;
import 'package:client/pages/pairing_page.dart';

import 'support/web_credentials_form_probe_stub.dart'
    if (dart.library.js_interop) 'support/web_credentials_form_probe_web.dart' as web_probe;

void main() {
  if (!kIsWeb) {
    test('web credentials form needs Chrome', () {},
        skip: 'run with: flutter test --platform chrome test/web_credentials_form_chrome_test.dart');
    return;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppConfig.applyStoredConnection(const ConnectionSettings());
  });

  testWidgets('connect screen mounts the web credential form', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(
      home: PairingPage(
        serverUrl: 'http://server.example.com:9394',
        initialMode: ConnectMode.credentials,
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('pairing-credentials-form')), findsOneWidget);
    expect(find.byKey(const Key('pairing-sign-in-button')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('renders a labelled username/current-password form', () async {
    final changes = <String>[];
    final probe = web_probe.WebCredentialsFormProbe.attach(
      onEmailChanged: changes.add,
      onPasswordChanged: changes.add,
      onSubmit: () {},
    );
    addTearDown(probe.dispose);

    expect(probe.formAutocomplete, 'on');
    expect(probe.formNoValidate, isTrue);
    expect(probe.formHasLabel, isTrue);

    expect(probe.emailType, 'email');
    expect(probe.emailAutocomplete, 'username');
    expect(probe.emailName, 'email');
    expect(probe.emailLabel, 'E-mail');
    expect(probe.passwordType, 'password');
    expect(probe.passwordAutocomplete, 'current-password');
    expect(probe.passwordName, 'password');
    expect(probe.passwordLabel, 'Password');
    expect(probe.hasSubmitButton, isTrue);

    probe.fillEmail('user@example.com');
    probe.fillPassword('secret-password');
    expect(changes, containsAll(<String>['user@example.com', 'secret-password']));

    probe.setValues(email: 'synced@example.com', password: 'synced-pass');
    expect(probe.emailValue, 'synced@example.com');
    expect(probe.passwordValue, 'synced-pass');

    probe.setEnabled(false);
    expect(probe.emailDisabled, isTrue);
    expect(probe.passwordDisabled, isTrue);
    probe.setEnabled(true);
    expect(probe.emailDisabled, isFalse);
    expect(probe.passwordDisabled, isFalse);
  });

  test('native form submit runs the sign-in callback once and reads silent autofill', () async {
    var submits = 0;
    final emailValues = <String>[];
    final passwordValues = <String>[];
    final probe = web_probe.WebCredentialsFormProbe.attach(
      onEmailChanged: emailValues.add,
      onPasswordChanged: passwordValues.add,
      onSubmit: () => submits++,
    );
    addTearDown(probe.dispose);
    // A password manager may set .value without firing input/change.
    probe.setEmailValueSilently('silent@example.com');
    expect(probe.submit(), isTrue);
    expect(submits, 1);
    expect(emailValues.last, 'silent@example.com');
    expect(passwordValues.last, '');
  });
}
