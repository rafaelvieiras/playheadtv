// The native video engines, grouped behind one import so the web build can
// substitute its own composition (the browser engine in `engines_web.dart`).
import 'exo_video_engine.dart';
import 'fvp_video_engine.dart';
import 'media3_engine.dart';
import 'mdk_engine.dart';
import 'video_engine.dart';

export 'exo_video_engine.dart' show ExoVideoEngine;
export 'fvp_video_engine.dart' show FvpVideoEngine;
export 'media3_engine.dart' show Media3Engine;
export 'mdk_engine.dart' show MdkEngine;

VideoEngine defaultVideoEngine() => FvpVideoEngine();

VideoEngine createVideoEngine(VideoEngineKind kind) => switch (kind) {
  VideoEngineKind.fvp => FvpVideoEngine(),
  VideoEngineKind.exo => ExoVideoEngine(),
  VideoEngineKind.media3 => Media3Engine(),
  VideoEngineKind.mdk => MdkEngine(),
};
