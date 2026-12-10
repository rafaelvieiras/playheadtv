import 'dart:convert';
import 'dart:io';

import 'package:client/main.dart';
import 'package:client/video/fvp_video_engine.dart';
import 'package:client/video/video_engine.dart';
import 'package:flutter_test/flutter_test.dart';

// The decoder priority is a support knob: a machine that crashes or stalls
// inside one decoder has to be able to remove that name without a new build
// (`video_decoders` in the config file, or PLAYHEADTV_VIDEO_DECODERS).
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ptv-decoders');
    FvpVideoEngine.decoderOverride = null;
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    FvpVideoEngine.decoderOverride = null;
  });

  String writeConfig(Object? value) {
    final file = File('${tmp.path}/config.json')
      ..writeAsStringSync(jsonEncode({'video_decoders': value}));
    return file.path;
  }

  test('a list in the config file becomes the priority in order', () {
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig(['FFmpeg', 'VAAPI'])});
    expect(AppConfig.videoDecodersSetting({'X': 'y'}), ['FFmpeg', 'VAAPI']);
  });

  test('a comma-separated string is split and trimmed', () {
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig(' FFmpeg , VAAPI ')});
    expect(AppConfig.videoDecodersSetting({'X': 'y'}), ['FFmpeg', 'VAAPI']);
  });

  test('the environment wins over the file', () {
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig(['CUDA'])});
    expect(
      AppConfig.videoDecodersSetting({'PLAYHEADTV_VIDEO_DECODERS': 'FFmpeg'}),
      ['FFmpeg'],
    );
  });

  test('an empty value means "engine default", not "no decoder"', () {
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig(' , ')});
    expect(AppConfig.videoDecodersSetting({'X': 'y'}), isNull);
    expect(
      AppConfig.videoDecodersSetting({'PLAYHEADTV_VIDEO_DECODERS': ''}),
      isNull,
    );
  });

  test('no key at all leaves the platform default alone', () {
    final file = File('${tmp.path}/other.json')
      ..writeAsStringSync(jsonEncode({'working_set_size': 5}));
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': file.path});
    expect(AppConfig.videoDecodersSetting({'X': 'y'}), isNull);
  });

  test('the override reaches the engine summary, in the order given', () {
    expect(
      FvpVideoEngine().decoderSummary,
      Platform.isAndroid
          ? 'platform default (AMediaCodec > FFmpeg)'
          : 'CUDA > VAAPI > VDPAU > FFmpeg',
    );
    setVideoDecoderPreference(['FFmpeg']);
    expect(FvpVideoEngine().decoderSummary, 'FFmpeg');
    setVideoDecoderPreference(null);
    expect(FvpVideoEngine().decoderSummary, isNot('FFmpeg'));
  });
}
