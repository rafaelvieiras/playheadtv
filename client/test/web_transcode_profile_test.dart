// The local FFmpeg output profile follows the rendered video surface: a phone
// portrait card and a wide surface get different heights, and a single-thread
// fallback stays at the safe 240p tier.
import 'package:client/video/web_transcode_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('phone portrait card lands at 360p at typical DPR', () {
    final p = webTranscodeProfileFor(
      displayWidthCss: 362,
      displayHeightCss: 204,
      devicePixelRatio: 2.625,
      multithreaded: true,
    );
    expect(p.maxHeight, 360);
    expect(p.maxFps, 24);
    expect(p.videoBitrateKbps, 648);
    expect(p.crf, 31);
  });

  test('widescreen surface gets a higher resolution than portrait', () {
    final portrait = webTranscodeProfileFor(
      displayWidthCss: 362,
      displayHeightCss: 204,
      devicePixelRatio: 3,
      multithreaded: true,
    );
    final wide = webTranscodeProfileFor(
      displayWidthCss: 1280,
      displayHeightCss: 720,
      devicePixelRatio: 1,
      multithreaded: true,
    );
    expect(wide.maxHeight, greaterThan(portrait.maxHeight));
    expect(wide.maxHeight, 720);
    expect(wide.crf, 30);
  });

  test('single-thread fallback caps the output at 240p and 20fps', () {
    final p = webTranscodeProfileFor(
      displayWidthCss: 1280,
      displayHeightCss: 720,
      devicePixelRatio: 2,
      multithreaded: false,
    );
    expect(p.maxHeight, 240);
    expect(p.maxFps, 20);
  });

  test('missing display size falls back to a 16:9 small surface', () {
    final p = webTranscodeProfileFor(
      displayWidthCss: 0,
      displayHeightCss: 0,
      devicePixelRatio: 1,
      multithreaded: true,
    );
    expect(p.maxHeight, 240);
  });

  test('degrading lowers height, fps and bitrate and eventually stops', () {
    var p = webTranscodeProfileFor(
      displayWidthCss: 1280,
      displayHeightCss: 720,
      devicePixelRatio: 1,
      multithreaded: true,
    );
    final first = p;
    p = p.degraded();
    expect(p.maxHeight, lessThan(first.maxHeight));
    expect(p.maxFps, lessThan(first.maxFps));
    expect(p.videoBitrateKbps, lessThan(first.videoBitrateKbps));
    var steps = 0;
    while (p.canDegrade && steps < 20) {
      p = p.degraded();
      steps++;
    }
    expect(steps, lessThan(20), reason: 'degrading must reach a floor');
    expect(p.maxHeight, 180);
    expect(p.maxFps, 15);
    expect(p.degraded(), p, reason: 'the floor profile is stable');
  });
}
