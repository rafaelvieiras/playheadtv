// Browser-side FFmpeg WASM transcoder: the Dart half of
// web/ffmpeg/playhead_transcoder.js and its worker (ffmpeg-worker.js). It reads
// a source by HTTP range requests and returns one fragmented MP4 window at a
// time, so unsupported containers/codecs (HEVC/MKV, AC3/EAC3, ...) can be
// played through Media Source Extensions without the host transcoding anything.
import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// The MSE type produced by the worker (H.264 Constrained Baseline + AAC).
const String webFfmpegMseMime =
    'video/mp4; codecs="avc1.42E01E, mp4a.40.2"';

@JS('playheadFfmpegAvailable')
external bool get _jsAvailable;

@JS('playheadFfmpegCreate')
external int _jsCreate();

@JS('playheadFfmpegMultithreaded')
external bool get _jsMultithreaded;

@JS('playheadFfmpegTranscode')
external JSPromise<_FfmpegResult> _jsTranscode(
  int session,
  String url,
  double startSeconds,
  double durationSeconds,
  bool copyVideo,
  int maxWidth,
  int maxHeight,
  int videoBitrateKbps,
  int maxFps,
  int crf,
  int audioIndex,
);

@JS('playheadFfmpegDispose')
external void _jsDispose(int session);

extension type _FfmpegResult._(JSObject _) implements JSObject {
  external bool get ok;
  external int get rc;
  external int get ms;
  external int get bytes;
  external String get error;
  external JSUint8Array? get data;
  external double? get timelineStart;
  external double? get timelineEnd;
  external bool? get eof;
}

/// Whether the page has the FFmpeg bridge and MSE can play what it produces.
/// False in a build without the script (or a browser without MSE).
bool webFfmpegSupported() {
  try {
    return _jsAvailable &&
        web.MediaSource.isTypeSupported(webFfmpegMseMime);
  } catch (_) {
    return false;
  }
}

/// Whether the page can use the multi-threaded FFmpeg core (cross-origin
/// isolated, SharedArrayBuffer available). The worker falls back to the
/// single-threaded core when this is false.
bool webFfmpegMultithreaded() {
  try {
    return _jsMultithreaded;
  } catch (_) {
    return false;
  }
}

/// One transcoding window produced by the worker.
class WebFfmpegChunk {
  const WebFfmpegChunk({
    required this.data,
    required this.bytes,
    required this.milliseconds,
    this.timelineStart,
    this.timelineEnd,
    this.eof = false,
  });

  final JSUint8Array data;
  final int bytes;
  final int milliseconds;

  /// Where the produced MP4 timeline starts/ends, when the bridge prepared
  /// Matroska windows (a copied H.264 stream starts at its cue keyframe, not at
  /// the requested position).
  final double? timelineStart;
  final double? timelineEnd;

  /// True when the window already reached the end of the source. The pump
  /// must stop instead of asking for the same tail cluster again.
  final bool eof;
}

/// A worker session; [transcode] calls on one session run in order.
class WebFfmpegTranscoder {
  int? _session;
  bool _disposed = false;

  Future<WebFfmpegChunk> transcode({
    required Uri url,
    required Duration start,
    required Duration duration,
    bool copyVideo = false,
    int maxWidth = 0,
    int maxHeight = 0,
    int videoBitrateKbps = 0,
    int maxFps = 0,
    int crf = 0,
    int audioIndex = -1,
  }) async {
    if (_disposed) throw StateError('the FFmpeg transcoder is disposed');
    final session = _session ??= _jsCreate();
    final result = await _jsTranscode(
      session,
      url.toString(),
      start.inMicroseconds / 1000000.0,
      duration.inMicroseconds / 1000000.0,
      copyVideo,
      maxWidth,
      maxHeight,
      videoBitrateKbps,
      maxFps,
      crf,
      audioIndex,
    ).toDart;
    if (!result.ok) {
      throw StateError(result.error);
    }
    final data = result.data;
    if (data == null) {
      throw StateError('FFmpeg returned no transcoded data');
    }
    return WebFfmpegChunk(
      data: data,
      bytes: result.bytes,
      milliseconds: result.ms,
      timelineStart: result.timelineStart,
      timelineEnd: result.timelineEnd,
      eof: result.eof ?? false,
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final session = _session;
    _session = null;
    if (session != null) {
      try {
        _jsDispose(session);
      } catch (_) {}
    }
  }
}
