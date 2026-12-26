// VM stand-in for the Chrome-only WebCodecs probe harness: the test skips on
// the VM before constructing a probe, but the file still has to compile.
import 'package:client/video/webcodecs_capability.dart';

class WebCodecsProbe {
  WebCodecsProbe({Object? videoQuery, Object? audioQuery});

  Future<WebCodecsSupport> probe({
    WebCodecsProbeSet set = const WebCodecsProbeSet(),
  }) async => WebCodecsSupport.none;
}
