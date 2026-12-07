// The channel change the viewer gets before choosing, and what the choice buys.
//
// The fade is what the app has always done, so it stays the default on every form
// factor: a viewer who never opens Settings must not have the look of the channel
// change changed under them. Choosing the cut is what also allows the picture to
// be composed by the platform into its own surface, because Flutter cannot apply
// opacity to a platform view — the two travel together.
import 'package:client/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a channel change fades until somebody chooses otherwise', () async {
    final settings = await SettingsService.create(isTelevision: true);
    expect(settings.cutChannelChange, isFalse, reason: 'the fade is the default');
    final onPhone = await SettingsService.create(isTelevision: false);
    expect(onPhone.cutChannelChange, isFalse,
        reason: 'no form factor gets the cut without asking');
  });

  test('the choice survives a restart, and can be reversed', () async {
    final settings = await SettingsService.create(isTelevision: true);
    await settings.setCutChannelChange(true);
    final again = await SettingsService.create(isTelevision: true);
    expect(again.cutChannelChange, isTrue);
    await again.setCutChannelChange(false);
    final third = await SettingsService.create(isTelevision: true);
    expect(third.cutChannelChange, isFalse);
  });
}
