// The channel change the viewer gets before choosing, and what the choice buys.
//
// The fade is what the app has always done, so it stays the default on every form
// factor: a viewer who never opens Settings must not have the look of the channel
// change changed under them. The cut and the platform-backed surface used to travel
// together; they no longer do. A platform view under the video layout's FittedBox
// drew the picture as a strip at the top of the screen (seen twice on the box), so
// the surface stays behind PLAYHEADTV_VIDEO_PLATFORM_VIEW and the cut is decided on
// its own.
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
