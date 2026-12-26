// The browser's WebCodecs capability report, shaped independently of the
// JavaScript API so the mapping and the route decisions can be tested on the
// VM.
import 'package:flutter/foundation.dart';

/// Codecs for which the browser answered `isConfigSupported` positively.
@immutable
class WebCodecsSupport {
  const WebCodecsSupport({
    this.videoDecode = const [],
    this.videoEncode = const [],
    this.audioDecode = const [],
    this.audioEncode = const [],
  });

  static const WebCodecsSupport none = WebCodecsSupport();

  final List<String> videoDecode;
  final List<String> videoEncode;
  final List<String> audioDecode;
  final List<String> audioEncode;

  bool get isEmpty =>
      videoDecode.isEmpty &&
      videoEncode.isEmpty &&
      audioDecode.isEmpty &&
      audioEncode.isEmpty;

  @override
  String toString() =>
      'WebCodecsSupport(videoDecode: $videoDecode, videoEncode: $videoEncode, '
      'audioDecode: $audioDecode, audioEncode: $audioEncode)';
}

/// The representative codec string for a catalog (ffprobe) codec name. A
/// probe answers for this representative configuration; the exact profile and
/// level are checked again when a specific item's codec private data is known.
String? webCodecsVideoCodecString(String ffprobeName) =>
    switch (ffprobeName.trim().toLowerCase()) {
      'h264' || 'avc' || 'avc1' => 'avc1.42E01E',
      'hevc' || 'h265' || 'hvc1' || 'hev1' => 'hvc1.1.6.L93.B0',
      'vp8' => 'vp8',
      'vp9' || 'vp09' => 'vp09.00.10.08',
      'av1' || 'av01' => 'av01.0.04M.08',
      _ => null,
    };

/// Encoder strings can differ from decoder strings for the same family: a
/// browser may decode Constrained Baseline H.264 while its encoder only opens a
/// Main profile configuration. The probe asks each direction with its own
/// representative configuration.
String? webCodecsVideoEncodeCodecString(String ffprobeName) =>
    switch (ffprobeName.trim().toLowerCase()) {
      'h264' || 'avc' || 'avc1' => 'avc1.4D401F',
      _ => webCodecsVideoCodecString(ffprobeName),
    };

String? webCodecsAudioCodecString(String ffprobeName) =>
    switch (ffprobeName.trim().toLowerCase()) {
      'aac' => 'mp4a.40.2',
      'mp3' => 'mp3',
      'opus' => 'opus',
      'flac' => 'flac',
      'pcm_s16le' => 'pcm-s16',
      'pcm_s24le' => 'pcm-s24',
      'pcm_f32le' => 'pcm-f32',
      'ac3' => 'ac-3',
      'eac3' => 'ec-3',
      _ => null,
    };

/// Codec lists probed at boot. Unknown names are skipped: the probe never
/// guesses a codec the browser was not asked about.
@immutable
class WebCodecsProbeSet {
  const WebCodecsProbeSet({
    this.videoCodecs = const [
      'h264',
      'hevc',
      'vp8',
      'vp9',
      'av1',
    ],
    this.audioCodecs = const [
      'aac',
      'mp3',
      'opus',
      'flac',
      'ac3',
      'eac3',
    ],
    this.width = 1280,
    this.height = 720,
  });

  final List<String> videoCodecs;
  final List<String> audioCodecs;
  final int width;
  final int height;
}
