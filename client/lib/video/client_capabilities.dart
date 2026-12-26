import 'package:flutter/foundation.dart';

import 'webcodecs_capability.dart';

import 'client_capabilities_io.dart'
    if (dart.library.js_interop) 'client_capabilities_web.dart'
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

  /// Whether the client can locally remux a browser-decodable video track
  /// (currently MKV H.264) instead of re-encoding it.
  final bool localRemux;

  /// Codecs for which the browser's WebCodecs registry answered positively at
  /// boot. Empty on native targets and when the browser has no WebCodecs probe.
  final List<String> webCodecsVideoDecode;
  final List<String> webCodecsAudioDecode;

  const ClientCapabilities({
    required this.videoCodecs,
    required this.audioCodecs,
    required this.containers,
    required this.directVideoCodecs,
    required this.directAudioCodecs,
    required this.directContainers,
    this.localTranscode = false,
    this.localRemux = false,
    this.webCodecsVideoDecode = const [],
    this.webCodecsAudioDecode = const [],
  });

  factory ClientCapabilities.current() => platform.currentClientCapabilities();

  /// Attaches the runtime WebCodecs probe to a profile before reporting it.
  ClientCapabilities withWebCodecs(WebCodecsSupport support) =>
      ClientCapabilities(
        videoCodecs: videoCodecs,
        audioCodecs: audioCodecs,
        containers: containers,
        directVideoCodecs: directVideoCodecs,
        directAudioCodecs: directAudioCodecs,
        directContainers: directContainers,
        localTranscode: localTranscode,
        localRemux: localRemux,
        webCodecsVideoDecode: support.videoDecode,
        webCodecsAudioDecode: support.audioDecode,
      );

  Map<String, dynamic> toJson() => {
        'video_codecs': videoCodecs,
        'audio_codecs': audioCodecs,
        'containers': containers,
        'local_transcode': localTranscode,
        'local_remux': localRemux,
        'webcodecs_video_decode': webCodecsVideoDecode,
        'webcodecs_audio_decode': webCodecsAudioDecode,
      };
}
