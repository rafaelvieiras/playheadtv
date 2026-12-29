// User-facing output volume: the viewer's own level and mute switch, composed
// with whatever gain the player applies for a programme (loudness leveling,
// crossfades and fades). The gain math stays in the player; this state is what
// the transport bar shows and what SettingsService persists.
//
// Mirrors `dimmer.dart`'s shape: pure value helpers plus an immutable state, so
// the player can hold it in a ValueNotifier and no UI rebuild touches the video
// surface.
import 'package:flutter/foundation.dart';

/// The volume a fresh install starts at (full output).
const double defaultUserVolume = 1.0;

double sanitizeUserVolume(Object? value) {
  if (value is! num || !value.isFinite) return defaultUserVolume;
  return value.clamp(0.0, 1.0).toDouble();
}

@immutable
class UserVolumeState {
  /// The viewer's chosen level, `0..1`, before the app's own gain.
  final double volume;

  /// True while the viewer muted the output without losing [volume].
  final bool muted;

  const UserVolumeState({this.volume = defaultUserVolume, this.muted = false});

  static const defaults = UserVolumeState();

  /// Whether the output is silent: muted, or the slider sits at zero.
  bool get silent => muted || volume <= 0;

  /// The multiplier the playback applies to the app's gain.
  double get effectiveGain => muted ? 0.0 : volume;

  /// A slider change: stays clamped, and a change while muted unmutes (the
  /// slider is the level the viewer asked to hear).
  UserVolumeState withVolume(double value) => UserVolumeState(
    volume: sanitizeUserVolume(value),
    muted: false,
  );

  /// The mute button: keeps [volume] so unmuting restores the previous level.
  UserVolumeState toggledMute() =>
      UserVolumeState(volume: volume, muted: !muted);

  /// A short label for tooltips and semantics.
  String get label => muted
      ? 'Muted'
      : 'Volume ${(volume * 100).round()}%';

  @override
  bool operator ==(Object other) =>
      other is UserVolumeState && other.volume == volume && other.muted == muted;

  @override
  int get hashCode => Object.hash(volume, muted);

  @override
  String toString() => 'UserVolumeState(volume: $volume, muted: $muted)';
}
