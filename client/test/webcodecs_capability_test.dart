// The WebCodecs probe vocabulary: catalog ffprobe names map to codec strings a
// browser registry understands, and unknown names are never guessed.
import 'package:client/video/webcodecs_capability.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ffprobe codec names map to representative WebCodecs strings', () {
    expect(webCodecsVideoCodecString('h264'), 'avc1.42E01E');
    expect(webCodecsVideoCodecString('HEVC'), 'hvc1.1.6.L93.B0');
    expect(webCodecsVideoCodecString('vp9'), 'vp09.00.10.08');
    expect(webCodecsVideoCodecString('av1'), 'av01.0.04M.08');
    expect(webCodecsVideoCodecString('mystery'), isNull);
    expect(webCodecsVideoEncodeCodecString('h264'), 'avc1.4D401F');
    expect(webCodecsVideoEncodeCodecString('vp9'), 'vp09.00.10.08');
    expect(webCodecsAudioCodecString('aac'), 'mp4a.40.2');
    expect(webCodecsAudioCodecString('ac3'), 'ac-3');
    expect(webCodecsAudioCodecString('eac3'), 'ec-3');
    expect(webCodecsAudioCodecString('dts'), isNull);
  });

  test('an empty report is empty and a list report is not', () {
    expect(WebCodecsSupport.none.isEmpty, isTrue);
    const one = WebCodecsSupport(videoDecode: ['h264']);
    expect(one.isEmpty, isFalse);
    expect(one.videoDecode, ['h264']);
  });
}
