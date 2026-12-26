// The host's own Media3 player as a `VideoEngine`, Android only: every shape the
// app opens (one URL, a plugin's `pair`, an app asset) goes through
// `Media3Players.kt` instead of the `video_player` plugin.
//
// Opt-in until a device has approved it (`video_engine: media3` in the config).
// The plugin's engine stays the default: it is the one every shipped build has
// been playing with, and a player is the last thing to swap without a device in
// hand.
import 'media3_playback.dart';
import 'video_engine.dart';

class Media3Engine implements VideoEngine {
  @override
  String get name => 'ExoPlayer (Media3, host player)';

  // The plugin and the host player both open at zero and are seeked after.
  @override
  bool get opensAtPosition => false;


  @override
  String get decoderSummary => 'platform MediaCodec (hardware when available)';

  /// The pair is merged by the host's own player, so it is always available
  /// here — it is the same player as the single source.
  @override
  bool get supportsPairedAudio => true;

  @override
  void register() {}

  @override
  VideoPlayback createNetwork(
    Uri uri, {
    Uri? audioUri,
    bool localTranscode = false,
    bool localRemux = false,
  }) => Media3Playback(video: uri, audio: audioUri);

  @override
  VideoPlayback createAsset(String assetPath) => Media3Playback(asset: assetPath);

  /// The picture is always a Flutter texture here: the platform surface is one
  /// of the things this engine exists to be measured without.
  static const bool platformView = false;
}
