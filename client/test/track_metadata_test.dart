import 'package:client/media_source/playback_resolver.dart';
import 'package:client/services/stream_index_mapping.dart';
import 'package:client/services/stream_selection_resolver.dart';
import 'package:client/video/language_code.dart';
import 'package:client/video/track_label.dart';
import 'package:client/video/video_engine.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('language labels name the code and keep the canonical tag searchable', () {
    expect(languageDisplayLabel('por'), 'Portuguese (por)');
    expect(languageDisplayLabel('pt-BR'), 'Portuguese (por)');
    expect(languageDisplayLabel('eng'), 'English (eng)');
    expect(languageDisplayLabel('tlh'), 'tlh');
    expect(languageDisplayLabel(null), isNull);
    expect(languageDisplayLabel('und'), isNull);
  });

  test('track labels prefer title, then display title, then real metadata', () {
    expect(
      trackLabel(
        const AudioTrackInfo(
          title: "Director's Commentary",
          language: 'eng',
          codec: 'aac',
          channels: 2,
        ),
        0,
      ),
      "Director's Commentary",
    );
    expect(
      trackLabel(
        const AudioTrackInfo(
          language: 'eng',
          displayTitle: 'English - AC3 - 5.1',
          codec: 'ac3',
          channels: 6,
        ),
        0,
      ),
      'English - AC3 - 5.1',
    );
    expect(
      trackLabel(
        const AudioTrackInfo(language: 'por', codec: 'aac', channels: 2),
        0,
      ),
      'Portuguese (por) · AAC · Stereo',
    );
    expect(
      trackLabel(
        const AudioTrackInfo(language: 'eng', codec: 'ac3', channels: 6),
        0,
      ),
      'English (eng) · AC3 · 5.1',
    );
    expect(
      trackLabel(
        const SubtitleTrackInfo(language: 'eng', codec: 'srt'),
        1,
      ),
      'English (eng) · SRT',
    );
    expect(trackLabel(const AudioTrackInfo(), 2), 'Track 3');
  });

  test('parsed stream indexes map between positions and server stream indexes', () {
    final tracks = parseJellyfinMediaTracks([
      {'Index': 0, 'Type': 'Video', 'Codec': 'h264', 'Width': 1920, 'Height': 1080},
      {'Index': 3, 'Type': 'Audio', 'Language': 'eng', 'Codec': 'aac', 'Channels': 2},
      {'Index': 7, 'Type': 'Audio', 'Language': 'por', 'Codec': 'ac3', 'Channels': 6},
      {'Index': 9, 'Type': 'Subtitle', 'Language': 'eng', 'Codec': 'srt'},
    ]);
    expect(tracks.audio, hasLength(2));
    expect(tracks.audioStreamIndexAt(0), 3);
    expect(tracks.audioStreamIndexAt(1), 7);
    expect(tracks.audioStreamIndexAt(2), isNull);
    expect(tracks.audioPositionOfStream(7), 1);
    expect(tracks.subtitleStreamIndexAt(0), 9);
    expect(tracks.subtitlePositionOfStream(9), 0);
  });

  test('selected list positions map to absolute server stream indexes', () {
    final tracks = parseJellyfinMediaTracks([
      {'Index': 0, 'Type': 'Video', 'Codec': 'h264'},
      {'Index': 3, 'Type': 'Audio', 'Language': 'eng', 'Codec': 'aac', 'Channels': 2},
      {'Index': 7, 'Type': 'Audio', 'Language': 'por', 'Codec': 'ac3', 'Channels': 6},
      {'Index': 9, 'Type': 'Subtitle', 'Language': 'eng', 'Codec': 'srt'},
      {'Index': 12, 'Type': 'Subtitle', 'Language': 'por', 'Codec': 'srt'},
    ]);
    expect(
      streamIndexesForSelection(
        tracks,
        const StreamSelection(audioTracks: [1], subtitleTracks: [0]),
      ),
      (audio: 7, subtitle: 9),
    );
    expect(
      streamIndexesForSelection(
        tracks,
        const StreamSelection(audioTracks: null, subtitleTracks: []),
      ),
      (audio: null, subtitle: -1),
    );
    expect(
      streamIndexesForSelection(
        tracks,
        const StreamSelection(audioTracks: [0], subtitleTracks: [1]),
      ),
      (audio: 3, subtitle: 12),
    );
  });

  test('canonical tracks supersede the engine list through the playback seam', () {
    final playback = _SeamPlayback();
    expect(playback.canonicalTracks, isNull);
    expect(effectiveTracksOf(playback).audio, hasLength(1));
    setCanonicalTracks(
      playback,
      const MediaTracks(
        audio: [
          AudioTrackInfo(language: 'eng'),
          AudioTrackInfo(language: 'por'),
        ],
        subtitle: [SubtitleTrackInfo(language: 'eng')],
      ),
    );
    expect(effectiveTracksOf(playback).audio, hasLength(2));
    expect(effectiveTracksOf(playback).subtitle, hasLength(1));
    // Clearing removes a previous item's canonical list from a pooled player.
    setCanonicalTracks(playback, null);
    expect(effectiveTracksOf(playback).audio, hasLength(1));
  });
}

class _SeamPlayback with CanonicalTracksMixin implements VideoPlayback {
  @override
  MediaTracks get tracks => const MediaTracks(
        audio: [AudioTrackInfo(language: 'eng')],
      );

  @override
  PlaybackState get state => PlaybackState.uninitialized;
  @override
  String get source => 'fake';
  @override
  Future<void> open({String label = 'initialize', Duration? startAt}) async {}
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
