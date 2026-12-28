// Pure decision of the local FFmpeg transcode output for the current display.
// The phone-web video card is a small surface and a landscape/desktop surface
// is larger; scaling the output to what the surface can show keeps the WASM
// pipeline faster than real time while preserving the source aspect ratio.
import 'dart:math' as math;

/// A local transcode tuning. Only the output is scaled down; the decoder still
/// reads the source at its own resolution because a browser MSE source cannot
/// shrink the input before decoding.
class WebTranscodeProfile {
  const WebTranscodeProfile({
    required this.maxHeight,
    required this.maxFps,
    required this.videoBitrateKbps,
    required this.crf,
  });

  /// Output height cap; the FFmpeg scale filter derives an even width and
  /// never upscales.
  final int maxHeight;
  final int maxFps;
  final int videoBitrateKbps;
  final int crf;

  /// One step down when the measured transcode speed cannot sustain real time.
  /// Returns this profile once the floor is reached, so a slow device cannot
  /// restart forever.
  WebTranscodeProfile degraded() {
    if (maxHeight <= 180 && maxFps <= 15) return this;
    final nextHeight = maxHeight > 480
        ? maxHeight - 120
        : maxHeight > 240
        ? maxHeight - 60
        : maxHeight > 180
        ? 180
        : maxHeight;
    final nextFps = maxFps > 15 ? math.max(15, maxFps - 4) : maxFps;
    final nextBitrate = math.max(180, (videoBitrateKbps * 0.75).round());
    final nextCrf = math.min(34, crf + (nextHeight < maxHeight ? 1 : 0));
    return WebTranscodeProfile(
      maxHeight: nextHeight,
      maxFps: nextFps,
      videoBitrateKbps: nextBitrate,
      crf: nextCrf,
    );
  }

  bool get canDegrade => maxHeight > 180 || maxFps > 15;

  @override
  String toString() =>
      'WebTranscodeProfile(height=$maxHeight, fps=$maxFps, '
      'bitrate=${videoBitrateKbps}kbps, crf=$crf)';

  @override
  bool operator ==(Object other) =>
      other is WebTranscodeProfile &&
      other.maxHeight == maxHeight &&
      other.maxFps == maxFps &&
      other.videoBitrateKbps == videoBitrateKbps &&
      other.crf == crf;

  @override
  int get hashCode => Object.hash(maxHeight, maxFps, videoBitrateKbps, crf);
}

/// Target profile for a rendered video surface in CSS pixels. Device pixel
/// ratio raises the effective height with a square root (full DPR would spend
/// pixels the eye cannot see); portrait/card height ~200 CSS on a phone lands
/// at 360p while a 720 CSS widescreen surface lands at 720p.
WebTranscodeProfile webTranscodeProfileFor({
  required double displayWidthCss,
  required double displayHeightCss,
  required double devicePixelRatio,
  required bool multithreaded,
}) {
  var cssHeight = displayHeightCss;
  if (!cssHeight.isFinite || cssHeight <= 0) {
    final cssWidth = displayWidthCss.isFinite && displayWidthCss > 0
        ? displayWidthCss
        : 390.0;
    cssHeight = cssWidth * 9 / 16;
  }
  final dpr = devicePixelRatio.isFinite && devicePixelRatio > 0
      ? devicePixelRatio.clamp(1.0, 3.0).toDouble()
      : 1.0;
  final effective = cssHeight * math.sqrt(dpr);
  var height = ((effective / 60).round() * 60).clamp(240, 720).toInt();
  if (!multithreaded) height = math.min(height, 240);
  final fps = multithreaded ? 24 : 20;
  final bitrate = (height * 1.8).round().clamp(240, 2000).toInt();
  final crf = height <= 300 ? 32 : (height <= 480 ? 31 : 30);
  return WebTranscodeProfile(
    maxHeight: height,
    maxFps: fps,
    videoBitrateKbps: bitrate,
    crf: crf,
  );
}
