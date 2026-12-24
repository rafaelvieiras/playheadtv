// The pure half of the browser capability probe: maps the catalog's ffprobe
// names (`h264`, `aac`, `mov,mp4,...`) to the MIME types and codec strings a
// browser's decodingInfo/canPlayType understand. No browser API is called here,
// so the table is testable on the VM.
import '../../video/playback_capability.dart';

/// What the format table decided before asking the browser.
enum BrowserFormatDecision {
  /// Ask the browser (decodingInfo, then canPlayType when it cannot answer).
  probe,

  /// The container or codec pair is one a browser `<video>` cannot play.
  unsupported,

  /// The catalog metadata is missing or names something this table does not
  /// know: attempt playback rather than refuse it.
  unknown,
}

/// The mapped shape of one catalog source.
class BrowserMediaFormat {
  const BrowserMediaFormat._({
    required this.decision,
    this.mimeType,
    this.videoCodec,
    this.audioCodec,
    this.reason,
  });

  const BrowserMediaFormat.unsupported(String reason)
    : this._(decision: BrowserFormatDecision.unsupported, reason: reason);

  const BrowserMediaFormat.unknown(String reason)
    : this._(decision: BrowserFormatDecision.unknown, reason: reason);

  final BrowserFormatDecision decision;
  final String? mimeType;
  final String? videoCodec;
  final String? audioCodec;
  final String? reason;

  /// `video/mp4; codecs="avc1.42E01E"` for decodingInfo's video configuration.
  String get videoContentType => '$mimeType; codecs="$videoCodec"';

  /// `audio/mp4; codecs="mp4a.40.2"` for decodingInfo's audio configuration.
  String get audioContentType {
    final audioMime = mimeType == 'video/mp4'
        ? 'audio/mp4'
        : mimeType == 'video/webm'
        ? 'audio/webm'
        : mimeType == 'video/ogg'
        ? 'audio/ogg'
        : mimeType ?? '';
    return '$audioMime; codecs="$audioCodec"';
  }

  /// `video/mp4; codecs="avc1.42E01E, mp4a.40.2"` for canPlayType.
  String get canPlayTypeString =>
      '$mimeType; codecs="$videoCodec, $audioCodec"';
}

/// Maps ffprobe metadata to the browser's MIME/codec vocabulary.
BrowserMediaFormat browserMediaFormat({
  String? videoCodec,
  String? container,
  String? audioCodec,
  int? audioChannels,
}) {
  final video = videoCodec?.trim().toLowerCase() ?? '';
  final containerName = container?.trim().toLowerCase() ?? '';
  final audio = audioCodec?.trim().toLowerCase() ?? '';
  if (video.isEmpty || containerName.isEmpty || audio.isEmpty) {
    return const BrowserMediaFormat.unknown(
      'missing codec or container metadata',
    );
  }
  final videoName = _videoCodecName(video);
  if (videoName == null) {
    return BrowserMediaFormat.unknown('unknown video codec $videoCodec');
  }
  final audioName = _audioCodecName(audio);
  if (audioName == null) {
    if (_knownUnsupportedAudio.contains(audio)) {
      return BrowserMediaFormat.unsupported('a browser does not decode $audio');
    }
    return BrowserMediaFormat.unknown('unknown audio codec $audioCodec');
  }
  final family = _containerFamily(containerName);
  if (family == null) {
    if (_knownUnsupportedContainers.any(containerName.contains)) {
      return BrowserMediaFormat.unsupported(
        'a browser does not play $container',
      );
    }
    return BrowserMediaFormat.unknown('unknown container $container');
  }
  if (family == _Container.webm &&
      (!_webmVideo.contains(video) || !_webmAudio.contains(audio))) {
    return BrowserMediaFormat.unsupported(
      'a browser WebM playback needs VP8/VP9/AV1 video and Opus/Vorbis audio',
    );
  }
  if (family == _Container.mp4 &&
      (_knownUnsupportedAudio.contains(audio) || video == 'mpeg2video')) {
    return BrowserMediaFormat.unsupported('a browser does not decode $audio');
  }
  return BrowserMediaFormat._(
    decision: BrowserFormatDecision.probe,
    mimeType: switch (family) {
      _Container.mp4 => 'video/mp4',
      _Container.webm => 'video/webm',
      _Container.ogg => 'video/ogg',
    },
    videoCodec: videoName,
    audioCodec: audioName,
  );
}

enum _Container { mp4, webm, ogg }

_Container? _containerFamily(String container) {
  final webmNamed = container.contains('webm');
  final matroska = container.contains('matroska') || container.contains('mkv');
  if (webmNamed) return _Container.webm;
  if (matroska) return null; // MKV proper: the caller classifies it unsupported
  if (container.contains('mp4') ||
      container.contains('quicktime') ||
      container == 'mov') {
    return _Container.mp4;
  }
  if (container.contains('ogg')) return _Container.ogg;
  return null;
}

const _knownUnsupportedAudio = <String>{
  'ac3',
  'eac3',
  'dts',
  'dca',
  'truehd',
  'mlp',
};
const _knownUnsupportedContainers = <String>[
  'matroska',
  'mkv',
  'avi',
  'flv',
  'mpegts',
  'mpeg',
];
const _webmVideo = <String>{'vp8', 'vp9', 'av1', 'av01'};
const _webmAudio = <String>{'opus', 'vorbis'};

String? _videoCodecName(String codec) => switch (codec) {
  'h264' || 'avc' || 'avc1' => 'avc1.42E01E',
  'hevc' || 'h265' || 'hvc1' || 'hev1' => 'hvc1.1.6.L93.B0',
  'vp8' => 'vp8',
  'vp9' || 'vp09' => 'vp09.00.10.08',
  'av1' || 'av01' => 'av01.0.04M.08',
  'mpeg4' => 'mp4v.20.9',
  _ => null,
};

String? _audioCodecName(String codec) => switch (codec) {
  'aac' || 'mp4a' => 'mp4a.40.2',
  'mp3' => 'mp3',
  'opus' => 'opus',
  'vorbis' => 'vorbis',
  'flac' => 'flac',
  _ => null,
};

/// Whether a format was classified as one the browser cannot play.
bool isUnsupportedBrowserFormat(BrowserMediaFormat format) =>
    format.decision == BrowserFormatDecision.unsupported;

/// Whether a format has to be attempted because the catalog did not say enough.
bool isUnknownBrowserFormat(BrowserMediaFormat format) =>
    format.decision == BrowserFormatDecision.unknown;

/// The answer the table expects without asking the browser (tests/diagnostics).
CodecSupport formatSupportWithoutBrowser(BrowserMediaFormat format) =>
    switch (format.decision) {
      BrowserFormatDecision.unsupported => CodecSupport.unsupported,
      BrowserFormatDecision.unknown => CodecSupport.unknown,
      BrowserFormatDecision.probe => CodecSupport.supported,
    };
