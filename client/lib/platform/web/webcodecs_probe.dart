// Asks the browser's WebCodecs registry what it can decode/encode. The actual
// JavaScript calls live in web/webcodecs/playhead_webcodecs_probe.js so the
// probe stays out of the Flutter main bundle and can also be called from a
// production build. Every answer is cached per codec and size: a channel
// switching between two items asks the same question once.
import 'dart:async';
import 'dart:js_interop';

import '../../log/log.dart';
import '../../video/webcodecs_capability.dart';

@JS('playheadWebCodecsProbeAvailable')
external bool get _probeAvailable;

@JS('playheadWebCodecsCanDecodeVideo')
external JSPromise<JSBoolean> _canDecodeVideo(
  JSString codec,
  JSNumber width,
  JSNumber height,
);

@JS('playheadWebCodecsCanEncodeVideo')
external JSPromise<JSBoolean> _canEncodeVideo(
  JSString codec,
  JSNumber width,
  JSNumber height,
);

@JS('playheadWebCodecsCanDecodeAudio')
external JSPromise<JSBoolean> _canDecodeAudio(
  JSString codec,
  JSNumber sampleRate,
  JSNumber channels,
);

@JS('playheadWebCodecsCanEncodeAudio')
external JSPromise<JSBoolean> _canEncodeAudio(
  JSString codec,
  JSNumber sampleRate,
  JSNumber channels,
);

typedef WebCodecsVideoQuery =
    Future<bool> Function({
      required String codec,
      required int width,
      required int height,
      required bool encode,
    });

typedef WebCodecsAudioQuery =
    Future<bool> Function({
      required String codec,
      required int sampleRate,
      required int channels,
      required bool encode,
    });

/// Browser probing over JS, with injectable queries for tests.
class WebCodecsProbe {
  WebCodecsProbe({WebCodecsVideoQuery? videoQuery, WebCodecsAudioQuery? audioQuery})
    : _videoQuery = videoQuery ?? _defaultVideoQuery,
      _audioQuery = audioQuery ?? _defaultAudioQuery,
      _injected = videoQuery != null || audioQuery != null;

  final WebCodecsVideoQuery _videoQuery;
  final WebCodecsAudioQuery _audioQuery;
  final bool _injected;
  WebCodecsSupport? _cached;
  String? _cacheKey;

  bool get isAvailable {
    if (_injected) return true;
    try {
      return _probeAvailable;
    } catch (_) {
      return false;
    }
  }

  Future<WebCodecsSupport> probe({
    WebCodecsProbeSet set = const WebCodecsProbeSet(),
  }) async {
    final key = '${set.videoCodecs.join(',')}|${set.audioCodecs.join(',')}'
        '|${set.width}x${set.height}';
    if (_cached != null && _cacheKey == key) return _cached!;
    if (!isAvailable) {
      _cached = WebCodecsSupport.none;
      _cacheKey = key;
      return _cached!;
    }
    final videoDecode = <String>[];
    final videoEncode = <String>[];
    for (final name in set.videoCodecs) {
      final decodeCodec = webCodecsVideoCodecString(name);
      final encodeCodec = webCodecsVideoEncodeCodecString(name);
      if (decodeCodec == null || encodeCodec == null) continue;
      if (await _videoQuery(
        codec: decodeCodec,
        width: set.width,
        height: set.height,
        encode: false,
      )) {
        videoDecode.add(name);
      }
      if (await _videoQuery(
        codec: encodeCodec,
        width: set.width,
        height: set.height,
        encode: true,
      )) {
        videoEncode.add(name);
      }
    }
    final audioDecode = <String>[];
    final audioEncode = <String>[];
    for (final name in set.audioCodecs) {
      final codec = webCodecsAudioCodecString(name);
      if (codec == null) continue;
      if (await _audioQuery(
        codec: codec,
        sampleRate: 48000,
        channels: 2,
        encode: false,
      )) {
        audioDecode.add(name);
      }
      if (await _audioQuery(
        codec: codec,
        sampleRate: 48000,
        channels: 2,
        encode: true,
      )) {
        audioEncode.add(name);
      }
    }
    _cached = WebCodecsSupport(
      videoDecode: videoDecode,
      videoEncode: videoEncode,
      audioDecode: audioDecode,
      audioEncode: audioEncode,
    );
    _cacheKey = key;
    Log.debug('codec', 'WebCodecs probe: $_cached');
    return _cached!;
  }
}

Future<bool> _defaultVideoQuery({
  required String codec,
  required int width,
  required int height,
  required bool encode,
}) async {
  try {
    final promise = encode
        ? _canEncodeVideo(codec.toJS, width.toJS, height.toJS)
        : _canDecodeVideo(codec.toJS, width.toJS, height.toJS);
    return (await promise.toDart).toDart;
  } catch (_) {
    return false;
  }
}

Future<bool> _defaultAudioQuery({
  required String codec,
  required int sampleRate,
  required int channels,
  required bool encode,
}) async {
  try {
    final promise = encode
        ? _canEncodeAudio(codec.toJS, sampleRate.toJS, channels.toJS)
        : _canDecodeAudio(codec.toJS, sampleRate.toJS, channels.toJS);
    return (await promise.toDart).toDart;
  } catch (_) {
    return false;
  }
}
