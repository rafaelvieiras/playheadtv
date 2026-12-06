// The two escapes from the channel-change delay: Select commits an announced
// change, and a channel picked in the guide tunes at once.
//
// Both are on for a viewer who never opened Settings (the delay exists to make
// surfing free, not to punish a decision), and both are independent: turning one
// off must not turn the other off with it.
import 'package:client/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('both escapes are on for a fresh install', () async {
    final settings = await SettingsService.create();
    expect(settings.zapConfirmSkipsDelay, isTrue);
    expect(settings.guidePickSkipsDelay, isTrue);
  });

  test('each one is remembered on its own, including off', () async {
    await (await SettingsService.create()).setZapConfirmSkipsDelay(false);
    var settings = await SettingsService.create();
    expect(settings.zapConfirmSkipsDelay, isFalse);
    expect(settings.guidePickSkipsDelay, isTrue, reason: 'the other escape is untouched');

    await settings.setGuidePickSkipsDelay(false);
    settings = await SettingsService.create();
    expect(settings.zapConfirmSkipsDelay, isFalse);
    expect(settings.guidePickSkipsDelay, isFalse);

    await settings.setZapConfirmSkipsDelay(true);
    settings = await SettingsService.create();
    expect(settings.zapConfirmSkipsDelay, isTrue);
    expect(settings.guidePickSkipsDelay, isFalse);
  });
}
