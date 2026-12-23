// The browser engine placeholder: the real <video>/MSE engine is issue #192.
// This stub exists only so the web build of the client compiles and boots for
// the platform-services phase (#191). Opening a playback reports why it cannot
// play yet; the mosaic preview catches it and keeps its placeholder. No
// platform package is imported here.
import 'package:flutter/widgets.dart';

import 'video_engine.dart';

class _StubPlayback implements VideoPlayback {
  const _StubPlayback();

  @override
  String get source => '';

  @override
  PlaybackState get state => PlaybackState.uninitialized;

  @override
  Future<void> open({String label = 'initialize', Duration? startAt}) =>
      Future<void>.error(UnsupportedError('the web video engine lands in #192'));

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seekTo(Duration position) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setLooping(bool looping) async {}

  @override
  MediaTracks get tracks => MediaTracks.none;

  @override
  void selectAudio(List<int> tracks) {}

  @override
  void selectSubtitles(List<int> tracks) {}

  @override
  void tune(PlaybackTuning tuning) {}

  @override
  Widget buildView() => const SizedBox.shrink();

  @override
  Future<void> dispose() async {}
}

abstract class _StubEngine implements VideoEngine {
  const _StubEngine();

  @override
  String get name => 'web stub (video engine in #192)';

  @override
  String get decoderSummary => 'none (browser engine lands in #192)';

  @override
  bool get supportsPairedAudio => false;

  @override
  bool get opensAtPosition => false;

  @override
  void register() {}

  @override
  VideoPlayback createNetwork(Uri uri, {Uri? audioUri}) => const _StubPlayback();

  @override
  VideoPlayback createAsset(String assetPath) => const _StubPlayback();
}

// The four native names exist here so the engine selector and the Settings
// label compile unchanged in a web build; each behaves as the same stub until
// #192 adds the real browser engine.
class FvpVideoEngine extends _StubEngine {
  const FvpVideoEngine();
  static List<String>? decoderOverride;
  static bool? avsyncAudioOverride;
}

class ExoVideoEngine extends _StubEngine {
  const ExoVideoEngine();
  static bool platformView = false;
}

class Media3Engine extends _StubEngine {
  const Media3Engine();
}

class MdkEngine extends _StubEngine {
  const MdkEngine();
}
