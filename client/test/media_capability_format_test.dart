// The pure mapping behind the browser capability probe: catalog ffprobe names
// become MIME/codec strings, while containers and audio codecs a browser cannot
// play are refused before any browser API is asked.
import 'package:client/platform/web/media_capability_format.dart';
import 'package:client/video/playback_capability.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('H.264/AAC in MP4 is a probe with the browser MIME strings', () {
    final format = browserMediaFormat(
      videoCodec: 'h264',
      container: 'mp4',
      audioCodec: 'aac',
      audioChannels: 2,
    );
    expect(format.decision, BrowserFormatDecision.probe);
    expect(format.mimeType, 'video/mp4');
    expect(format.videoCodec, 'avc1.42E01E');
    expect(format.audioCodec, 'mp4a.40.2');
    expect(format.videoContentType, 'video/mp4; codecs="avc1.42E01E"');
    expect(format.audioContentType, 'audio/mp4; codecs="mp4a.40.2"');
    expect(
      format.canPlayTypeString,
      'video/mp4; codecs="avc1.42E01E, mp4a.40.2"',
    );
  });

  test('MKV is unsupported whatever the codecs inside', () {
    final format = browserMediaFormat(
      videoCodec: 'h264',
      container: 'mkv',
      audioCodec: 'aac',
      audioChannels: 2,
    );
    expect(format.decision, BrowserFormatDecision.unsupported);
    expect(formatSupportWithoutBrowser(format), CodecSupport.unsupported);
  });

  test('AC3/EAC3/DTS audio is unsupported in MP4', () {
    for (final audio in ['ac3', 'eac3', 'dts', 'truehd']) {
      final format = browserMediaFormat(
        videoCodec: 'h264',
        container: 'mp4',
        audioCodec: audio,
        audioChannels: 6,
      );
      expect(format.decision, BrowserFormatDecision.unsupported, reason: audio);
    }
  });

  test('missing metadata is unknown, never a refusal', () {
    expect(browserMediaFormat().decision, BrowserFormatDecision.unknown);
    expect(
      browserMediaFormat(videoCodec: 'h264', container: 'mp4').decision,
      BrowserFormatDecision.unknown,
      reason: 'audio codec missing',
    );
    expect(
      browserMediaFormat(videoCodec: 'h264', audioCodec: 'aac').decision,
      BrowserFormatDecision.unknown,
      reason: 'container missing',
    );
    expect(
      browserMediaFormat(videoCodec: 'mystery', container: 'mp4', audioCodec: 'aac').decision,
      BrowserFormatDecision.unknown,
    );
    expect(
      browserMediaFormat(videoCodec: 'h264', container: 'mystery', audioCodec: 'aac').decision,
      BrowserFormatDecision.unknown,
    );
  });

  test('WebM with VP9/Opus probes as video/webm, mixed codecs are unsupported', () {
    final webm = browserMediaFormat(
      videoCodec: 'vp9',
      container: 'webm',
      audioCodec: 'opus',
      audioChannels: 2,
    );
    expect(webm.decision, BrowserFormatDecision.probe);
    expect(webm.mimeType, 'video/webm');
    expect(webm.videoCodec, 'vp09.00.10.08');
    expect(webm.audioContentType, 'audio/webm; codecs="opus"');
    final mixed = browserMediaFormat(
      videoCodec: 'h264',
      container: 'webm',
      audioCodec: 'aac',
    );
    expect(mixed.decision, BrowserFormatDecision.unsupported);
  });
}
