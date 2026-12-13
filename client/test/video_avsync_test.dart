import 'dart:convert';
import 'dart:io';

import 'package:client/main.dart';
import 'package:client/video/fvp_video_engine.dart';
import 'package:client/video/video_engine.dart';
import 'package:flutter_test/flutter_test.dart';

// The picture follows the audio clock or it does not, and on libmdk that choice
// is the difference between an even cadence and the stall of mdk-sdk#179. It is
// a support knob: `video_avsync_audio` in the config file, or
// PLAYHEADTV_AVSYNC_AUDIO in the environment or as a build define, so the two
// can be compared on the machine that shows the difference.
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ptv-avsync');
    FvpVideoEngine.avsyncAudioOverride = null;
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    FvpVideoEngine.avsyncAudioOverride = null;
  });

  String writeConfig(Object? value) {
    final file = File('${tmp.path}/config.json')..writeAsStringSync(jsonEncode({'video_avsync_audio': value}));
    return file.path;
  }

  test('nothing anywhere leaves the engine default alone', () {
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig(null)});
    expect(AppConfig.videoAvsyncSetting({'X': 'y'}), isNull);
  });

  test('the environment wins over the file, in either direction', () {
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig(false)});
    expect(AppConfig.videoAvsyncSetting({'PLAYHEADTV_AVSYNC_AUDIO': '1'}), isTrue);
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig(true)});
    expect(AppConfig.videoAvsyncSetting({'PLAYHEADTV_AVSYNC_AUDIO': 'off'}), isFalse);
  });

  test('the file accepts a boolean and the usual words', () {
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig(true)});
    expect(AppConfig.videoAvsyncSetting({'X': 'y'}), isTrue);
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig('on')});
    expect(AppConfig.videoAvsyncSetting({'X': 'y'}), isTrue);
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig('0')});
    expect(AppConfig.videoAvsyncSetting({'X': 'y'}), isFalse);
  });

  test('an unusable value is not guessed at', () {
    AppConfig.loadConfigFile({'PLAYHEADTV_CONFIG': writeConfig('maybe')});
    expect(AppConfig.videoAvsyncSetting({'PLAYHEADTV_AVSYNC_AUDIO': 'sure'}), isNull);
  });

  test('what the setting says is what reaches the engine', () {
    setVideoAvsyncAudio(true);
    expect(FvpVideoEngine.avsyncAudioOverride, isTrue);
    setVideoAvsyncAudio(false);
    expect(FvpVideoEngine.avsyncAudioOverride, isFalse);
    setVideoAvsyncAudio(null);
    expect(FvpVideoEngine.avsyncAudioOverride, isNull);
  });
}
