// A hidden OSD must not build. Its timer keeps the progress bar live, and the
// OSD is always mounted (hidden by an opacity), so an unconditional setState
// rebuilt the whole overlay twice a second for the whole evening — measured on a
// TV box, that was the frame the picture lost about once a second: the viewer
// sees the image stutter, and the freeze report sees nothing because the isolate
// never stopped.
import 'package:client/video/video_engine.dart';
import 'package:client/widgets/osd_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePlayback implements VideoPlayback {
  @override
  PlaybackState get state => const PlaybackState(
        isInitialized: true,
        isPlaying: true,
        position: Duration(seconds: 30),
        duration: Duration(seconds: 600),
      );
  @override
  MediaTracks get tracks => MediaTracks.none;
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

  Future<ChannelOsdState> pump(WidgetTester tester, ValueNotifier<bool> visible) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          ChannelOsd(
            key: const Key('osd'),
            visible: visible,
            channelNumber: 1,
            channelName: 'Movies',
            channelArtUrl: null,
            itemLabel: 'A Film',
            nextItemLabel: null,
            startAt: start,
            endAt: start.add(const Duration(minutes: 10)),
            controller: _FakePlayback(),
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
    await tester.pump();
    return tester.state<ChannelOsdState>(find.byKey(const Key('osd')));
  }

  testWidgets('a hidden OSD does not rebuild or tick', (tester) async {
    final visible = ValueNotifier<bool>(false);
    addTearDown(visible.dispose);
    final state = await pump(tester, visible);
    final beforeBuild = state.debugBuildCount;
    final beforeTick = state.debugTickCount;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(state.debugBuildCount, beforeBuild,
        reason: 'three seconds hidden and it built ${state.debugBuildCount - beforeBuild} time(s)');
    expect(state.debugTickCount, beforeTick, reason: 'a hidden OSD kept its ticker running');
  });

  testWidgets('a visible OSD ticks its clock and progress without rebuilding the statics', (tester) async {
    final visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);
    final state = await pump(tester, visible);
    final beforeBuild = state.debugBuildCount;
    final beforeTick = state.debugTickCount;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(state.debugTickCount, greaterThan(beforeTick), reason: 'a shown OSD stopped ticking');
    expect(state.debugBuildCount, beforeBuild,
        reason: 'an ordinary tick rebuilt the whole overlay ${state.debugBuildCount - beforeBuild} time(s)');
  });
}
