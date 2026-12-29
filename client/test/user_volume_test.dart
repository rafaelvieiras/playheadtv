import 'package:client/services/settings_service.dart';
import 'package:client/user_volume.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('defaults are full volume and unmuted', () {
    const state = UserVolumeState.defaults;
    expect(state.volume, 1.0);
    expect(state.muted, isFalse);
    expect(state.silent, isFalse);
    expect(state.effectiveGain, 1.0);
  });

  test('volume is clamped to 0..1 and other values fall back to full', () {
    expect(sanitizeUserVolume(0.4), 0.4);
    expect(sanitizeUserVolume(-2), 0.0);
    expect(sanitizeUserVolume(7), 1.0);
    expect(sanitizeUserVolume(null), 1.0);
    expect(sanitizeUserVolume(double.nan), 1.0);
  });

  test('changing the slider while muted unmutes and keeps the new level', () {
    const muted = UserVolumeState(volume: 0.8, muted: true);
    final next = muted.withVolume(0.3);
    expect(next.volume, 0.3);
    expect(next.muted, isFalse);
    expect(next.effectiveGain, 0.3);
  });

  test('mute toggles without forgetting the chosen volume', () {
    const state = UserVolumeState(volume: 0.35);
    final muted = state.toggledMute();
    expect(muted.muted, isTrue);
    expect(muted.volume, 0.35);
    expect(muted.silent, isTrue);
    expect(muted.effectiveGain, 0);
    expect(muted.toggledMute(), state);
  });

  test('zero volume is silent even when not muted', () {
    const state = UserVolumeState(volume: 0);
    expect(state.silent, isTrue);
  });

  test('SettingsService persists volume and mute with sensible defaults', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs, isTelevision: false);
    expect(settings.userVolume, 1.0);
    expect(settings.userMuted, isFalse);
    expect(settings.userVolumeState, UserVolumeState.defaults);

    await settings.saveUserVolume(
      const UserVolumeState(volume: 0.45, muted: true),
    );
    expect(prefs.getDouble('user_volume'), 0.45);
    expect(prefs.getBool('user_muted'), isTrue);

    final reopened = SettingsService(
      await SharedPreferences.getInstance(),
      isTelevision: false,
    );
    expect(reopened.userVolume, closeTo(0.45, 0.0001));
    expect(reopened.userMuted, isTrue);
    expect(
      reopened.userVolumeState,
      const UserVolumeState(volume: 0.45, muted: true),
    );

    await reopened.setUserVolume(4);
    expect(reopened.userVolume, 1.0);
    await reopened.setUserMuted(false);
    expect(reopened.userMuted, isFalse);
  });
}
