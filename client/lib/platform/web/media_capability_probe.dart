// The browser's answer to "can this browser play it?": the catalog metadata is
// mapped to MIME/codec names (`media_capability_format.dart`), then
// `navigator.mediaCapabilities.decodingInfo` is asked with the source's size
// and audio channels, falling back to `video.canPlayType` when that API is
// absent or rejects a configuration. Any missing or unknown metadata is
// `unknown` (playback attempted), never a refusal.
import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../../log/log.dart';
import '../../video/playback_capability.dart';
import '../../video/playback_plan.dart';
import '../../video/web_ffmpeg_transcoder.dart';
import '../../video/webcodecs_capability.dart';
import 'media_capability_format.dart';
import 'webcodecs_probe.dart';

/// How many `<video>` elements the browser is known to play at once. Started
/// at 1 until two simultaneous elements were measured in desktop Chrome
/// (2026-12-23: both advanced to 1.06 s after 1.1 s, 0 frames dropped on either,
/// see docs/ARCHITECTURE.md "Web video engine"); a browser that cannot is
/// driven as a hard cut by changing this to 1 (the probe takes an override).
const int webMaxConcurrentDecoders = 2;

/// One call to `navigator.mediaCapabilities.decodingInfo`; null when the API
/// could not answer (then canPlayType is the fallback). Injectable for tests.
typedef BrowserDecodingInfo = Future<bool?> Function({
  required String videoContentType,
  required String audioContentType,
  required int width,
  required int height,
  int? audioChannels,
});

/// One call to `video.canPlayType`; injectable for tests.
typedef BrowserCanPlayType = String Function(String type);

class MediaCapabilityProbe implements PlaybackCapability {
  MediaCapabilityProbe({
    BrowserDecodingInfo? decodingInfo,
    BrowserCanPlayType? canPlayType,
    this.maxConcurrentDecoders = webMaxConcurrentDecoders,
    bool Function()? ffmpegSupported,
    WebCodecsProbe? webCodecsProbe,
  }) : _decodingInfo = decodingInfo ?? _defaultDecodingInfo,
       _canPlayType = canPlayType ?? _defaultCanPlayType,
       _ffmpegSupported = ffmpegSupported ?? webFfmpegSupported,
       _webCodecsProbe = webCodecsProbe ?? WebCodecsProbe();

  final BrowserDecodingInfo _decodingInfo;
  final BrowserCanPlayType _canPlayType;
  final bool Function() _ffmpegSupported;
  final WebCodecsProbe _webCodecsProbe;

  @override
  final int maxConcurrentDecoders;

  final Map<String, CodecSupport> _cache = <String, CodecSupport>{};

  /// Encoders whose full local WASM re-encode cannot sustain real time on a
  /// phone; the route planner prefers the media server when the source allows
  /// it, and keeps [PlaybackOffer.localTranscode] as the last resort when the
  /// viewer disabled server fallback.
  static bool _prefersServerTranscodeFor(String? codec) {
    final video = (codec ?? '').trim().toLowerCase();
    return video == 'hevc' || video == 'h265' || video == 'hvc1' || video == 'hev1';
  }

  @override
  Future<CodecSupport> check({
    String? codec,
    String? container,
    String? audioCodec,
    int? audioChannels,
    int? width,
    int? height,
  }) async {
    final direct = await _directSupport(
      codec: codec,
      container: container,
      audioCodec: audioCodec,
      audioChannels: audioChannels,
      width: width,
      height: height,
    );
    if (direct == CodecSupport.unsupported) {
      if (_ffmpegSupported()) {
        Log.info(
          'codec',
          'browser cannot play ${codec ?? 'this format'} '
              '${container == null ? '' : 'in $container'}; local FFmpeg WASM '
              'will transcode it',
        );
        return CodecSupport.localTranscode;
      }
      Log.info('codec', 'browser cannot play ${codec ?? 'this format'}');
    }
    return direct;
  }

  /// Phase 0/1 route offer: direct play, the MKV remux (copy H.264 video and
  /// convert audio) when the FFmpeg worker is present, then the full local
  /// re-encode. WebCodecs route selection comes in phase 2; its runtime probe
  /// is already measured by [probeWebCodecs].
  @override
  Future<PlaybackOffer> offer({
    String? codec,
    String? container,
    String? audioCodec,
    int? audioChannels,
    int? width,
    int? height,
  }) async {
    final directSupport = await _directSupport(
      codec: codec,
      container: container,
      audioCodec: audioCodec,
      audioChannels: audioChannels,
      width: width,
      height: height,
    );
    final direct =
        directSupport == CodecSupport.supported ||
        directSupport == CodecSupport.unknown;
    final canUseLocal = _ffmpegSupported();
    final remux = !direct && canUseLocal && _canRemuxMkv(codec, container);
    if (remux) {
      Log.info(
        'codec',
        'browser cannot play ${codec ?? 'this format'} in $container; '
            'local MKV remux will copy the H.264 video and convert audio',
      );
    }
    final preferServer =
        !direct && !remux && _prefersServerTranscodeFor(codec);
    if (preferServer && canUseLocal) {
      Log.info(
        'codec',
        'browser cannot play ${codec ?? 'this format'} in $container; '
            'local H.265 re-encode is too slow, preferring the media server '
            'when the source allows transcode',
      );
    }
    return PlaybackOffer(
      direct: direct,
      localRemux: remux,
      localTranscode: !direct && canUseLocal,
      preferServerTranscode: preferServer,
    );
  }

  @override
  Future<WebCodecsSupport> probeWebCodecs() => _webCodecsProbe.probe();

  bool _canRemuxMkv(String? codec, String? container) {
    final video = (codec ?? '').trim().toLowerCase();
    final box = (container ?? '').trim().toLowerCase();
    if (!(box.contains('matroska') || box.contains('mkv'))) return false;
    return video == 'h264' || video == 'avc' || video == 'avc1';
  }

  Future<CodecSupport> _directSupport({
    String? codec,
    String? container,
    String? audioCodec,
    int? audioChannels,
    int? width,
    int? height,
  }) async {
    final format = browserMediaFormat(
      videoCodec: codec,
      container: container,
      audioCodec: audioCodec,
      audioChannels: audioChannels,
    );
    if (format.decision != BrowserFormatDecision.probe) {
      if (format.decision == BrowserFormatDecision.unsupported) {
        return CodecSupport.unsupported;
      }
      return formatSupportWithoutBrowser(format);
    }
    final key =
        '$codec|$container|$audioCodec|${audioChannels ?? 0}|'
        '${width ?? 0}x${height ?? 0}';
    final cached = _cache[key];
    if (cached != null) return cached;
    var answer = CodecSupport.unknown;
    if ((width ?? 0) > 0 && (height ?? 0) > 0) {
      try {
        final supported = await _decodingInfo(
          videoContentType: format.videoContentType,
          audioContentType: format.audioContentType,
          width: width!,
          height: height!,
          audioChannels: audioChannels,
        );
        if (supported != null) {
          answer = supported ? CodecSupport.supported : CodecSupport.unsupported;
        }
      } catch (e) {
        Log.debug('codec', 'decodingInfo could not answer for $codec: $e');
      }
    }
    if (answer == CodecSupport.unknown) {
      try {
        final result = _canPlayType(format.canPlayTypeString);
        answer = switch (result) {
          'probably' || 'maybe' => CodecSupport.supported,
          _ => CodecSupport.unsupported,
        };
      } catch (e) {
        Log.debug('codec', 'canPlayType could not answer for $codec: $e');
        answer = CodecSupport.unknown;
      }
    }
    _cache[key] = answer;
    return answer;
  }
}

Future<bool?> _defaultDecodingInfo({
  required String videoContentType,
  required String audioContentType,
  required int width,
  required int height,
  int? audioChannels,
}) async {
  final mediaCapabilities = web.window.navigator.mediaCapabilities;
  final audio = (audioChannels ?? 0) > 0
      ? web.AudioConfiguration(
          contentType: audioContentType,
          channels: '$audioChannels',
        )
      : web.AudioConfiguration(contentType: audioContentType);
  final configuration = web.MediaDecodingConfiguration(
    type: 'file',
    video: web.VideoConfiguration(
      contentType: videoContentType,
      width: width,
      height: height,
      bitrate: 8000000,
      framerate: 30,
    ),
    audio: audio,
  );
  try {
    final info = await mediaCapabilities.decodingInfo(configuration).toDart;
    return info.supported;
  } catch (_) {
    return null;
  }
}

String _defaultCanPlayType(String type) =>
    web.HTMLVideoElement().canPlayType(type);
