// The WebCodecs probe's aggregation contract in a browser: injected queries are
// cached per codec set, unknown codecs are skipped, and a build without the
// probe script answers an empty report instead of throwing.
//
//   flutter test --platform chrome test/web_webcodecs_probe_chrome_test.dart
import 'support/webcodecs_probe_harness_stub.dart'
    if (dart.library.js_interop) 'support/webcodecs_probe_harness_web.dart' as probe_impl;
import 'package:client/video/webcodecs_capability.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  if (!kIsWeb) {
    test('webcodecs probe tests need Chrome', () {},
        skip: 'run with: flutter test --platform chrome test/web_webcodecs_probe_chrome_test.dart');
    return;
  }

  test('aggregates video and audio answers and skips unknown names', () async {
    final calls = <String>[];
    final probe = probe_impl.WebCodecsProbe(
      videoQuery: ({required codec, required width, required height, required encode}) async {
        calls.add('v:$codec:$encode');
        return encode ? codec == 'avc1.4D401F' : codec == 'avc1.42E01E';
      },
      audioQuery: ({required codec, required sampleRate, required channels, required encode}) async {
        calls.add('a:$codec:$encode');
        return codec == 'mp4a.40.2';
      },
    );
    final support = await probe.probe(
      set: const WebCodecsProbeSet(
        videoCodecs: ['h264', 'mystery', 'hevc'],
        audioCodecs: ['aac', 'ac3'],
        width: 640,
        height: 480,
      ),
    );
    expect(support.videoDecode, ['h264']);
    expect(support.videoEncode, ['h264']);
    expect(support.audioDecode, ['aac']);
    expect(support.audioEncode, isNot(contains('ac3')));
    expect(calls.where((c) => c.contains('mystery')), isEmpty);
    expect(calls.where((c) => c.contains('v:avc1.42E01E:false')), hasLength(1));
    expect(calls.where((c) => c.contains('v:avc1.4D401F:true')), hasLength(1));
    final cached = await probe.probe(
      set: const WebCodecsProbeSet(
        videoCodecs: ['h264', 'mystery', 'hevc'],
        audioCodecs: ['aac', 'ac3'],
        width: 640,
        height: 480,
      ),
    );
    expect(cached, same(support));
  });

  test('without the probe script the report is empty', () async {
    final support = await probe_impl.WebCodecsProbe().probe();
    expect(support.isEmpty, isTrue);
  });
}
