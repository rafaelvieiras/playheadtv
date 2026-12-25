import 'package:flutter/foundation.dart';

import 'client_capabilities_platform_io.dart'
    if (dart.library.js_interop) 'client_capabilities_platform_web.dart'
    as platform;

/// What this client can decode/play, abstractly of the media server behind it.
/// `videoCodecs`, `audioCodecs` and `containers` are what the client can play
/// (including through its local FFmpeg WASM fallback on the web); the `direct*`
/// lists are what the browser/engine plays without that fallback and are what
/// a media server is told it can direct-play.
@immutable
class ClientCapabilities {
  final List<String> videoCodecs;
  final List<String> audioCodecs;
  final List<String> containers;
  final List<String> directVideoCodecs;
  final List<String> directAudioCodecs;
  final List<String> directContainers;
  final bool localTranscode;

  const ClientCapabilities({
    required this.videoCodecs,
    required this.audioCodecs,
    required this.containers,
    required this.directVideoCodecs,
    required this.directAudioCodecs,
    required this.directContainers,
    this.localTranscode = false,
  });

  factory ClientCapabilities.current() => platform.currentClientCapabilities();

  Map<String, dynamic> toJson() => {
        'video_codecs': videoCodecs,
        'audio_codecs': audioCodecs,
        'containers': containers,
        'local_transcode': localTranscode,
      };
}
