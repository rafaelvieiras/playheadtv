// Whether the live picture follows the guide into its corner, and what the
// default costs.
//
// Off is the default: while the guide is up the picture leaves the scene, and
// the guide paints over where it was. Drawn, the picture makes the whole grid
// rasterize again for every frame the stream produces — one core of a
// television box for a corner — so a viewer who never opens Settings gets the
// cheap behaviour, and turning it on is the deliberate choice.
import 'package:client/epg_thumbnail.dart';
import 'package:client/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    EpgThumbnailSetting.enabled.value = false;
  });

  test('the live picture stays out of the guide until somebody asks for it', () async {
    final settings = await SettingsService.create(isTelevision: true);
    expect(settings.epgThumbnail, isFalse, reason: 'the cheap behaviour is the default');
    final onPhone = await SettingsService.create(isTelevision: false);
    expect(onPhone.epgThumbnail, isFalse, reason: 'same on every form factor');
    expect(EpgThumbnailSetting.enabled.value, isFalse,
        reason: 'the guide reads this before Settings has ever been opened');
  });

  test('the choice survives a restart, and can be reversed', () async {
    final settings = await SettingsService.create(isTelevision: true);
    await settings.setEpgThumbnail(true);
    final again = await SettingsService.create(isTelevision: true);
    expect(again.epgThumbnail, isTrue);
    await again.setEpgThumbnail(false);
    final third = await SettingsService.create(isTelevision: true);
    expect(third.epgThumbnail, isFalse);
  });
}
