// The volume the mosaic's featured tile should play at.
//
// The tile is a decoration that happens to have audio, and it used to play at the
// default volume while the player leveled every channel: the mosaic was the one
// surface where loudness (Settings -> Loudness) did nothing. It plays one item at
// a time, so its volume is the single-item case of the player's arithmetic.
import 'package:client/services/loudness_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a loud item is cut to the target', () {
    // -8 LUFS against a -14 target is 6 dB too loud: about half the amplitude.
    final volume = volumeForLevel(const LoudnessLevel(lufs: -8, peakDb: -0.5));
    expect(volume, closeTo(0.5, 0.05));
  });

  test('a quiet item is never lifted above unity', () {
    // Volume is attenuation only; the lift is the output boost's job, and it is
    // capped by the setting. 20 dB of need against a 15 dB ceiling leaves 5 dB,
    // which the item would get as a volume of 1.78 — clamped back to 1.0.
    final volume = volumeForLevel(const LoudnessLevel(lufs: -34, peakDb: -24));
    expect(volume, 1.0);
  });

  test('a quiet item with loud peaks is cut, not lifted', () {
    // The average asks for +5 dB, but its peaks sit 11 dB over the ceiling
    // before the boost even starts: the peak term decides (0.63), because a
    // lift that clips is worse than a quiet item.
    final volume = volumeForLevel(const LoudnessLevel(lufs: -34, peakDb: -12));
    expect(volume, closeTo(0.631, 0.005));
  });

  test('the boost setting raises the volume a quiet item asks for', () {
    const quiet = LoudnessLevel(lufs: -30, peakDb: -6);
    final withoutBoost = volumeForLevel(quiet, maxBoostDb: 0);
    final withBoost = volumeForLevel(quiet, maxBoostDb: 12);
    expect(withBoost, lessThan(withoutBoost), reason: 'the mix already lifts it, so the item needs less');
  });

  test('a peak over the ceiling wins over the average', () {
    // On target on average (-14 LUFS needs no boost), but +6 dBFS peaks sit 7 dB
    // over the -1 ceiling: the peak term decides, 10^(-7/20) = 0.447.
    final volume = volumeForLevel(const LoudnessLevel(lufs: -14, peakDb: 6));
    expect(volume, closeTo(0.447, 0.005));
  });

  test('a destroyed measurement cannot silence the tile', () {
    // The floor exists so a silent opening (a fade-in, a walking tour) does not
    // mute the channel.
    final volume = volumeForLevel(const LoudnessLevel(lufs: 40, peakDb: 20));
    expect(volume, loudnessMinGain);
  });
}
