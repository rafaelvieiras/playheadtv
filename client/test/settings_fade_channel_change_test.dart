// The channel change the viewer gets before choosing, and what the choice buys.
//
// A cut is the default on every form factor. The fade was the default for as
// long as it was the only thing the app did, and on the box it reads as a
// stutter: the incoming picture is already decoding, so the 800 ms shows both
// pictures badly instead of showing a transition. The fade stays available for
// whoever wants it.
//
// The composition of the picture is not tied to this any more. It used to be —
// Flutter cannot apply opacity to a platform view, so only a cut could have used
// one — and the platform surface stays behind `PLAYHEADTV_VIDEO_PLATFORM_VIEW`
// after it drew the picture as a strip at the top of the screen.
import 'package:client/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a channel change cuts until somebody asks for the fade', () async {
    final settings = await SettingsService.create(isTelevision: true);
    expect(settings.fadeChannelChange, isFalse, reason: 'a cut is the default');
    final onPhone = await SettingsService.create(isTelevision: false);
    expect(onPhone.fadeChannelChange, isFalse,
        reason: 'no form factor gets the fade without asking');
  });

  test('the choice survives a restart, and can be reversed', () async {
    final settings = await SettingsService.create(isTelevision: true);
    await settings.setFadeChannelChange(true);
    final again = await SettingsService.create(isTelevision: true);
    expect(again.fadeChannelChange, isTrue);
    await again.setFadeChannelChange(false);
    final third = await SettingsService.create(isTelevision: true);
    expect(third.fadeChannelChange, isFalse);
  });

  test('a viewer who already chose the cut keeps it', () async {
    // The choice used to be stored as `cut_channel_change`, off by default. The
    // new key is off by default too, so anybody who flipped the old one wanted
    // the cut and gets it; anybody who never touched it gets the same answer.
    SharedPreferences.setMockInitialValues({'cut_channel_change': true});
    final settings = await SettingsService.create(isTelevision: true);
    expect(settings.fadeChannelChange, isFalse);
  });
}
