// Which guide the box gets before anyone chooses.
//
// A television lands on the jump: on the box a frame costs ~25 ms whatever it
// paints, so the 150 ms glide spends four or five of them and does not look any
// smoother (docs/PERFORMANCE.md). A desktop keeps the glide, and a viewer who asks
// for either gets exactly that.
import 'package:client/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a television starts without the glide', () async {
    final settings = await SettingsService.create(isTelevision: true);
    expect(settings.guideScrollAnimationChosen, isNull);
    expect(
      settings.guideScrollAnimation,
      isFalse,
      reason: 'the box gets the jump',
    );
  });

  test('a desktop starts with it', () async {
    final settings = await SettingsService.create(isTelevision: false);
    expect(
      settings.guideScrollAnimation,
      isTrue,
      reason: 'a desktop paints a frame in 6-10 ms',
    );
  });

  test('a viewer who turns it on keeps it, on any screen', () async {
    final settings = await SettingsService.create(isTelevision: true);
    await settings.setGuideScrollAnimation(true);
    expect(settings.guideScrollAnimationChosen, isTrue);
    expect(settings.guideScrollAnimation, isTrue);
  });
}
