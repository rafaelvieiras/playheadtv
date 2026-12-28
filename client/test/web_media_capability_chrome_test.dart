// The browser capability probe in Chrome: the real navigator.mediaCapabilities
// decodingInfo / video.canPlayType answers, the mapping of catalog metadata,
// the canPlayType fallback when decodingInfo cannot answer, and that missing
// metadata never blocks playback.
//
//   flutter test --platform chrome test/web_media_capability_chrome_test.dart
import 'package:client/video/playback_capability.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/web_media_probe_stub.dart'
    if (dart.library.js_interop) 'support/web_media_probe_web.dart' as probe_impl;

void main() {
  if (!kIsWeb) {
    test('web media capability tests need Chrome', () {},
        skip: 'run with: flutter test --platform chrome test/web_media_capability_chrome_test.dart');
    return;
  }

  test('Chrome answers H.264/AAC MP4 supported and MKV or AC3 unsupported', () async {
    final probe = probe_impl.createBrowserMediaProbe()!;
    final mp4 = await probe.check(
      codec: 'h264',
      container: 'mp4',
      audioCodec: 'aac',
      audioChannels: 2,
      width: 1280,
      height: 720,
    );
    expect(mp4, CodecSupport.supported, reason: 'H.264/AAC in MP4');
    final mkv = await probe.check(
      codec: 'h264',
      container: 'mkv',
      audioCodec: 'aac',
      audioChannels: 2,
      width: 1280,
      height: 720,
    );
    expect(mkv, CodecSupport.unsupported, reason: 'MKV is not a browser container');
    final ac3 = await probe.check(
      codec: 'h264',
      container: 'mp4',
      audioCodec: 'ac3',
      audioChannels: 6,
      width: 1280,
      height: 720,
    );
    expect(ac3, CodecSupport.unsupported, reason: 'AC3 is not decoded by <video>');
  });

  test('a MKV with H.264 offers the local remux instead of a full transcode', () async {
    final probe = probe_impl.createTestMediaProbe(ffmpegSupported: true)!;
    final offer = await probe.offer(
      codec: 'h264',
      container: 'mkv',
      audioCodec: 'ac3',
      audioChannels: 6,
      width: 1280,
      height: 720,
    );
    expect(offer.direct, isFalse);
    expect(offer.localRemux, isTrue);
    expect(offer.localTranscode, isTrue);
  });

  test('a MKV with HEVC offers local transcode and prefers the media server', () async {
    final probe = probe_impl.createTestMediaProbe(ffmpegSupported: true)!;
    final offer = await probe.offer(
      codec: 'hevc',
      container: 'mkv',
      audioCodec: 'aac',
      audioChannels: 2,
      width: 1280,
      height: 720,
    );
    expect(offer.direct, isFalse);
    expect(offer.localRemux, isFalse);
    expect(offer.localTranscode, isTrue);
    expect(offer.preferServerTranscode, isTrue);
  });

  test('H.264 MKV keeps the local remux first', () async {
    final probe = probe_impl.createTestMediaProbe(ffmpegSupported: true)!;
    final offer = await probe.offer(
      codec: 'h264',
      container: 'mkv',
      audioCodec: 'aac',
      audioChannels: 2,
      width: 1280,
      height: 720,
    );
    expect(offer.localRemux, isTrue);
    expect(offer.localTranscode, isTrue);
    expect(offer.preferServerTranscode, isFalse);
  });

  test('with no local FFmpeg the offer has no local route', () async {
    final probe = probe_impl.createTestMediaProbe(ffmpegSupported: false)!;
    final offer = await probe.offer(
      codec: 'h264',
      container: 'mkv',
      audioCodec: 'ac3',
      audioChannels: 6,
      width: 1280,
      height: 720,
    );
    expect(offer.direct, isFalse);
    expect(offer.localRemux, isFalse);
    expect(offer.localTranscode, isFalse);
  });

  test('missing metadata is unknown so playback is attempted', () async {
    final probe = probe_impl.createBrowserMediaProbe()!;
    expect(await probe.check(), CodecSupport.unknown);
    expect(await probe.check(codec: 'h264'), CodecSupport.unknown);
  });

  test('decodingInfo is asked with the catalog size and channels; its answer wins', () async {
    final calls = <String>[];
    final probe = probe_impl.createTestMediaProbe(
      decodingInfo: (video, audio, width, height, channels) async {
        calls.add('$video|$audio|${width}x$height|ch=$channels');
        return false;
      },
    )!;
    final answer = await probe.check(
      codec: 'h264',
      container: 'mp4',
      audioCodec: 'aac',
      audioChannels: 6,
      width: 1920,
      height: 1080,
    );
    expect(answer, CodecSupport.unsupported);
    expect(calls.single, contains('1920x1080'));
    expect(calls.single, contains('ch=6'));
  });

  test('canPlayType is the fallback when decodingInfo cannot answer', () async {
    final calls = <String>[];
    final probe = probe_impl.createTestMediaProbe(
      decodingInfo: (video, audio, width, height, channels) async => null,
      canPlayType: (type) {
        calls.add(type);
        return 'probably';
      },
    )!;
    final answer = await probe.check(
      codec: 'h264',
      container: 'mp4',
      audioCodec: 'aac',
      audioChannels: 2,
      width: 1280,
      height: 720,
    );
    expect(answer, CodecSupport.supported);
    expect(calls.single, contains('video/mp4'));
    expect(calls.single, contains('avc1.42E01E'));
    expect(calls.single, contains('mp4a.40.2'));
  });

  test('the browser probe reports the measured two-player budget and accepts a conservative override', () {
    final probe = probe_impl.createBrowserMediaProbe()!;
    expect(probe.maxConcurrentDecoders, 2);
    final one = probe_impl.createTestMediaProbe(maxConcurrentDecoders: 1)!;
    expect(one.maxConcurrentDecoders, 1);
  });

  test('answers are cached per full metadata shape', () async {
    final calls = <String>[];
    final probe = probe_impl.createTestMediaProbe(
      decodingInfo: (video, audio, width, height, channels) async {
        calls.add('${width}x$height');
        return true;
      },
    )!;
    for (var i = 0; i < 2; i++) {
      expect(
        await probe.check(
          codec: 'h264',
          container: 'mp4',
          audioCodec: 'aac',
          audioChannels: 2,
          width: 1280,
          height: 720,
        ),
        CodecSupport.supported,
      );
    }
    expect(calls, hasLength(1));
  });
}
