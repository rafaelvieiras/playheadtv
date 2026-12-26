// libmdk (through `fvp`) with the client's own player and texture, instead of
// the `video_player` plugin: see `mdk_playback.dart` for what that buys.
//
// Opt-in, like the host Media3 engine on Android: the default stays the
// plugin-based one until this has run on a real box, and the two share nothing
// at run time — the same process must never touch both, because each creates its
// own native player over the same libmdk.
import 'fvp_video_engine.dart';
import 'mdk_playback.dart';
import 'video_engine.dart';

class MdkEngine implements VideoEngine {
  @override
  String get name => 'mdk (own texture)';

  @override
  bool get supportsPairedAudio => true;

  // The reason this engine exists: `open(startAt:)` lands in `prepare(position:)`
  // instead of a seek right after the open.
  @override
  bool get opensAtPosition => true;


  @override
  String get decoderSummary => FvpVideoEngine().decoderSummary;

  @override
  void register() =>
      // Registration is process-global in fvp (it wires the native bindings and
      // the decoder order), so the two engines share it rather than each holding
      // its own idea of the decoder list.
      FvpVideoEngine().register();

  @override
  VideoPlayback createNetwork(
    Uri uri, {
    Uri? audioUri,
    bool localTranscode = false,
    bool localRemux = false,
  }) => MdkPlayback.network(uri, audioUri);

  @override
  VideoPlayback createAsset(String assetPath) => MdkPlayback.asset(assetPath);
}
