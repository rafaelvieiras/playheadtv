// The OSD's CC/audio buttons must follow the item's canonical tracks when the
// player carries them (server transcode / browser metadata), not the engine's
// one synthetic track or empty list.
import 'package:client/video/video_engine.dart';
import 'package:client/widgets/osd_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _CanonicalPlayback with CanonicalTracksMixin implements VideoPlayback {
  @override
  PlaybackState get state => const PlaybackState(
        isInitialized: true,
        isPlaying: true,
        position: Duration(seconds: 10),
        duration: Duration(seconds: 100),
      );
  @override
  MediaTracks get tracks => const MediaTracks(
        audio: [AudioTrackInfo(language: 'eng', codec: 'aac', channels: 2)],
      );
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

void main() {
  final start = DateTime.utc(2030, 1, 1, 12);

  Future<void> pump(WidgetTester tester, VideoPlayback playback) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          ChannelOsd(
            key: const Key('osd'),
            channelNumber: 1,
            channelName: 'Movies',
            channelArtUrl: null,
            itemLabel: 'A Film',
            nextItemLabel: null,
            startAt: start,
            endAt: start.add(const Duration(minutes: 10)),
            controller: playback,
            focusMode: ValueNotifier<bool>(false),
            onOpenSubtitles: () {},
            onOpenAudio: () {},
            onToggleDimmer: () {},
            onOpenDimmerLevel: () {},
            recentChannels: const [],
            onSelectChannel: (_) {},
            now: () => start,
          ),
        ]),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('canonical multi-audio and subtitle tracks show both OSD buttons', (tester) async {
    final playback = _CanonicalPlayback();
    // Engine list alone has one synthetic audio and no subtitle: no CC and no
    // audio-choice button.
    await pump(tester, playback);
    expect(find.byKey(const Key('osd-btn-captions')), findsNothing);
    expect(find.byKey(const Key('osd-btn-audio')), findsNothing);

    setCanonicalTracks(
      playback,
      const MediaTracks(
        audio: [
          AudioTrackInfo(language: 'eng', codec: 'aac', channels: 2),
          AudioTrackInfo(language: 'por', codec: 'ac3', channels: 6),
        ],
        subtitle: [SubtitleTrackInfo(language: 'eng', codec: 'srt')],
      ),
    );
    await pump(tester, playback);
    expect(find.byKey(const Key('osd-btn-captions')), findsOneWidget);
    expect(find.byKey(const Key('osd-btn-audio')), findsOneWidget);
  });
}
