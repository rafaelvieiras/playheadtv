import 'package:client/video/media3_engine.dart';
import 'package:client/video/media3_playback.dart';
import 'package:client/video/video_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// The Dart half of the host player: what it asks the Android host for, what it
// makes of the samples the host pushes back, and how the engine is chosen. The
// player itself (Media3, decoders, texture) is only provable on a device.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final channel = media3Channel;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;

  void answerCreate({int handle = 11, int textureId = 5, Map<String, Object?>? tracks, Object? failure}) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method != 'create') return null;
      if (failure != null) throw PlatformException(code: 'playback', message: failure as String);
      return {
        'handle': handle,
        'textureId': textureId,
        'audio': tracks?['audio'] ?? const [],
        'video': tracks?['video'] ?? const [],
        'subtitle': tracks?['subtitle'] ?? const [],
      };
    });
  }

  Future<void> push(String method, Map<String, Object?> payload) => messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, payload)),
        (_) {},
      );

  setUp(() => calls = []);
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  group('opening', () {
    test('one source sends one url and draws the texture it is given', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/c/master.m3u8'));
      await playback.open();

      expect(calls.single.method, 'create');
      expect(calls.single.arguments, {'video': 'http://host.example/c/master.m3u8'});

      final view = playback.buildView();
      expect((view as dynamic).textureId, 5);
      await playback.dispose();
    });

    test('a pair sends both urls, which the host merges into one timeline', () async {
      answerCreate();
      final playback = Media3Playback(
        video: Uri.parse('http://host.example/v.mp4'),
        audio: Uri.parse('http://host.example/a.m4a'),
      );
      await playback.open();

      expect(calls.single.arguments, {
        'video': 'http://host.example/v.mp4',
        'audio': 'http://host.example/a.m4a',
      });
      await playback.dispose();
    });

    test('an asset goes as its own key, resolved by the host', () async {
      answerCreate();
      final playback = Media3Playback(asset: 'assets/slate.mp4');
      await playback.open();

      expect(calls.single.arguments, {'asset': 'assets/slate.mp4'});
      await playback.dispose();
    });

    test('the read-ahead the app tuned for travels with the open', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'))
        ..tune(const PlaybackTuning(
          bufferMin: Duration(milliseconds: 1200),
          bufferMax: Duration(milliseconds: 8000),
        ));
      await playback.open();

      expect(calls.single.arguments, {
        'video': 'http://host.example/v.mp4',
        'bufferMinMs': 1200,
        'bufferMaxMs': 8000,
      });
      await playback.dispose();
    });

    test('an open the host refuses throws, so the caller can skip the item', () async {
      answerCreate(failure: 'UnrecognizedInputFormatException: no video');
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await expectLater(playback.open(), throwsA(isA<StateError>()));
      expect(playback.state.hasError, isFalse);
    });
  });

  group('samples', () {
    test('a sample is state, size and position', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await playback.open();
      await push('event', {
        'handle': 11,
        'ready': true,
        'playing': true,
        'buffering': false,
        'position': 41000,
        'buffered': 58000,
        'duration': 2700000,
        'width': 1920,
        'height': 1080,
        'error': null,
      });

      final state = playback.state;
      expect(state.isInitialized, isTrue);
      expect(state.isPlaying, isTrue);
      expect(state.isBuffering, isFalse);
      expect(state.duration, const Duration(milliseconds: 2700000));
      expect(state.bufferedUntil, const Duration(milliseconds: 58000));
      expect(state.size.width, 1920);
      expect(state.size.height, 1080);
      await playback.dispose();
    });

    test('the engine counters reach the state the diagnostics read', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await playback.open();
      await push('event', {'handle': 11, 'ready': true, 'playing': true, 'dropped': 4, 'audioUnderruns': 2, 'position': 1000});

      expect(playback.state.droppedVideoFrames, 4);
      expect(playback.state.audioUnderruns, 2);
      await playback.dispose();
    });

    test('an engine that cannot count leaves both counters unknown', () async {
      // What every other engine reports: null is "cannot say", not zero.
      expect(PlaybackState.uninitialized.droppedVideoFrames, isNull);
      expect(PlaybackState.uninitialized.audioUnderruns, isNull);
    });

    test('an error from the host is kept, because the picture only stops', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await playback.open();
      await push('event', {'handle': 11, 'ready': false, 'error': 'ERROR_CODE_IO_BAD_HTTP_STATUS: 404'});

      expect(playback.state.hasError, isTrue);
      expect(playback.error, contains('404'));
      await playback.dispose();
    });

    test('the track list travels with the open, subtitles included', () async {
      answerCreate(tracks: {
        'audio': [
          {'language': 'por', 'label': 'Portuguese', 'codec': 'audio/mp4a-latm', 'channels': 2, 'sampleRate': 48000},
          {'language': 'eng', 'label': '', 'codec': 'audio/ac-3', 'channels': 6, 'sampleRate': 48000},
        ],
        'video': [
          {'codec': 'video/avc', 'width': 1920, 'height': 1080, 'frameRate': 23.976, 'bitrate': 6000000},
        ],
        'subtitle': [
          {'language': 'por', 'label': 'Português'},
        ],
      });
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await playback.open();

      expect(playback.tracks.audio.length, 2);
      expect(playback.tracks.audio.first.language, 'por');
      // An empty label is no title, not an empty one.
      expect(playback.tracks.audio[1].title, isNull);
      expect(playback.tracks.video.single.height, 1080);
      // The plugin cannot list subtitles at all; this is the point of the engine.
      expect(playback.tracks.subtitle.single.language, 'por');
      await playback.dispose();
    });
  });

  group('canonical tracks', () {
    test('the item stream list supersedes the engine list for the UI', () async {
      answerCreate(tracks: {
        'audio': [
          {'language': 'eng', 'label': 'English', 'codec': 'audio/mp4a-latm', 'channels': 2, 'sampleRate': 48000},
        ],
        'video': [
          {'codec': 'video/avc', 'width': 1280, 'height': 720, 'frameRate': 25.0, 'bitrate': 3000000},
        ],
        'subtitle': [],
      });
      final playback = Media3Playback(video: Uri.parse('http://host.example/transcode.m3u8'));
      await playback.open();
      expect(playback.tracks.audio, hasLength(1));
      setCanonicalTracks(
        playback,
        const MediaTracks(
          audio: [
            AudioTrackInfo(language: 'eng', codec: 'ac3', channels: 6, streamIndex: 1),
            AudioTrackInfo(language: 'por', codec: 'aac', channels: 2, streamIndex: 2),
          ],
          subtitle: [
            SubtitleTrackInfo(language: 'eng', codec: 'srt', streamIndex: 5),
          ],
        ),
      );
      // The OSD/picker read effectiveTracksOf: the real item's tracks, not the
      // transcode's single synthetic audio stream.
      expect(effectiveTracksOf(playback).audio, hasLength(2));
      expect(effectiveTracksOf(playback).subtitle.single.streamIndex, 5);
      expect(playback.tracks.audio, hasLength(1));
      setCanonicalTracks(playback, null);
      expect(effectiveTracksOf(playback).audio, hasLength(1));
      await playback.dispose();
    });
  });

  group('commands', () {
    test('selecting a track reaches the host by position', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await playback.open();
      playback.selectAudio(const [1]);
      playback.selectSubtitles(const [0]);
      await Future<void>.delayed(Duration.zero);

      final sent = calls.where((c) => c.method.startsWith('select')).toList();
      expect(sent.first.method, 'selectAudio');
      expect(sent.first.arguments, {'handle': 11, 'tracks': [1]});
      expect(sent.last.method, 'selectSubtitles');
      expect(sent.last.arguments, {'handle': 11, 'tracks': [0]});
      await playback.dispose();
    });

    test('a seek restarts the clock the state reads from', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await playback.open();
      await push('event', {'handle': 11, 'ready': true, 'playing': true, 'position': 1000});
      await playback.seekTo(const Duration(minutes: 3));
      // The host answers a seek with samples from where it landed; the clock
      // follows the engine, not the stale position from before the seek.
      await push('event', {
        'handle': 11,
        'ready': true,
        'playing': true,
        'position': 180400,
        'buffered': 200000,
      });

      expect(playback.state.position.inSeconds, greaterThanOrEqualTo(180));
      expect(calls.any((c) => c.method == 'seek' && (c.arguments as Map)['positionMs'] == 180000), isTrue);
      await playback.dispose();
    });

    test('dispose releases the handle once, even if called twice', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await playback.open();
      await playback.dispose();
      await playback.dispose();

      expect(calls.where((c) => c.method == 'dispose').length, 1);
    });
  });

  group('engine', () {
    test('every shape goes through the host player', () {
      final engine = Media3Engine();
      expect(engine.name, contains('host player'));
      expect(engine.supportsPairedAudio, isTrue);

      final single = engine.createNetwork(Uri.parse('http://host.example/v.mp4'));
      final pair = engine.createNetwork(
        Uri.parse('http://host.example/v.mp4'),
        audioUri: Uri.parse('http://host.example/a.m4a'),
      );
      final asset = engine.createAsset('assets/slate.mp4');

      expect(single, isA<Media3Playback>());
      expect((pair as Media3Playback).audio, isNotNull);
      expect((asset as Media3Playback).asset, 'assets/slate.mp4');
    });

    test('the config names it, and only Android can honour that', () {
      final on = <String>[];
      expect(
        resolveVideoEngineKind('media3', isAndroid: true, onFallback: on.add),
        VideoEngineKind.media3,
      );
      expect(on, isEmpty);

      // Desktop cannot run it either, and falls back to its own default.
      expect(
        resolveVideoEngineKind('media3', isAndroid: false, onFallback: on.add),
        VideoEngineKind.mdk,
      );
      expect(on.single, contains('only exists on Android'));
    });

    test('the settings row says when the choice is not the engine running', () {
      expect(
        videoEngineLabel(VideoEngineKind.media3, running: Media3Engine()),
        'ExoPlayer (host player)',
      );
      expect(
        videoEngineLabel(VideoEngineKind.media3, running: _OtherEngine()),
        contains('applies after restart'),
      );
    });
  });

  group('subtitle cues', () {
    test('cues from the host reach the source and clear when the host sends none', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await playback.open();
      await push('cues', {
        'handle': 11,
        'cues': [
          {'text': 'Hello from the subtitle'},
          {'image': Uint8List.fromList([137, 80, 78, 71]), 'width': 640, 'height': 120},
        ],
      });
      expect(playback.subtitleCues.value.length, 2);
      expect(playback.subtitleCues.value.first.text, 'Hello from the subtitle');
      expect(playback.subtitleCues.value.last.imageBytes, [137, 80, 78, 71]);
      expect(playback.subtitleCues.value.last.imageWidth, 640);

      await push('cues', {'handle': 11, 'cues': []});
      expect(playback.subtitleCues.value, isEmpty);
      await playback.dispose();
    });

    test('repointing a pooled player clears the previous item caption', () async {
      answerCreate();
      final playback = Media3Playback(video: Uri.parse('http://host.example/v.mp4'));
      await playback.open();
      await push('cues', {
        'handle': 11,
        'cues': [
          {'text': 'Old item'},
        ],
      });
      expect(playback.subtitleCues.value, isNotEmpty);
      await playback.repoint(uri: Uri.parse('http://host.example/next.mp4'));
      expect(playback.subtitleCues.value, isEmpty);
      await playback.dispose();
    });
  });
}

class _OtherEngine implements VideoEngine {
  @override
  bool get opensAtPosition => false;
  @override
  String get name => 'other';
  @override
  String get decoderSummary => 'none';
  @override
  bool get supportsPairedAudio => false;
  @override
  void register() {}
  @override
  VideoPlayback createNetwork(
    Uri uri, {
    Uri? audioUri,
    bool localTranscode = false,
    bool localRemux = false,
  }) => throw UnimplementedError();
  @override
  VideoPlayback createAsset(String assetPath) => throw UnimplementedError();
}
