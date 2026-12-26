// The browser video engine: `<video>` elements behind the same VideoEngine
// seam as the native engines. `WebVideoEngine` is the real engine; the native
// class names exist here only so the config/selector code compiles on the web.
import 'video_engine.dart';
import 'web_playback.dart';

class WebVideoEngine implements VideoEngine {
  const WebVideoEngine();

  @override
  String get name => 'browser <video>';

  @override
  String get decoderSummary => 'browser media stack';

  @override
  bool get supportsPairedAudio => false;

  @override
  bool get opensAtPosition => true;

  @override
  void register() {}

  @override
  VideoPlayback createNetwork(
    Uri uri, {
    Uri? audioUri,
    bool localTranscode = false,
    bool localRemux = false,
  }) => WebVideoPlayback.network(
    uri,
    audioUri: audioUri,
    localTranscode: localTranscode,
    localRemux: localRemux,
  );

  @override
  VideoPlayback createAsset(String assetPath) =>
      WebVideoPlayback.asset(assetPath);
}

// The native engine names the selector and Settings know. On the web every
// selection runs the browser engine: there is only one way to play here.
class FvpVideoEngine extends WebVideoEngine {
  FvpVideoEngine();
  static List<String>? decoderOverride;
  static bool? avsyncAudioOverride;
}

class ExoVideoEngine extends WebVideoEngine {
  ExoVideoEngine();
  static bool platformView = false;
}

class Media3Engine extends WebVideoEngine {
  Media3Engine();
}

class MdkEngine extends WebVideoEngine {
  MdkEngine();
}

VideoEngine defaultVideoEngine() => const WebVideoEngine();

VideoEngine createVideoEngine(VideoEngineKind kind) => const WebVideoEngine();
