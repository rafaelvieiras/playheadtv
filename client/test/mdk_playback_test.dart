import 'package:client/video/fvp_video_engine.dart';
import 'package:client/video/mdk_engine.dart';
import 'package:client/video/mdk_playback.dart';
import 'package:client/video/video_engine.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

// No native player is created here on purpose: everything below is the seam's
// contract, and a test machine has no libmdk to open a source with.
void main() {
  test('the mdk engine takes the position at open and the plugin one does not', () {
    expect(MdkEngine().opensAtPosition, isTrue);
    expect(FvpVideoEngine().opensAtPosition, isFalse);
  });

  test('the config name "mdk" selects the mdk engine, on every platform', () {
    for (final android in [true, false]) {
      expect(
        resolveVideoEngineKind('mdk', isAndroid: android),
        VideoEngineKind.mdk,
      );
      expect(
        resolveVideoEngineKind('MDK', isAndroid: android),
        VideoEngineKind.mdk,
      );
    }
  });

  test('the settings row names the engine that is running', () {
    expect(
      videoEngineLabel(VideoEngineKind.mdk, running: MdkEngine()),
      'libmdk (own player)',
    );
    expect(
      videoEngineLabel(VideoEngineKind.mdk, running: FvpVideoEngine()),
      'libmdk (own player), applies after restart',
    );
  });

  group('a playback before it is opened', () {
    test('reports no state and no tracks instead of throwing', () {
      final playback = MdkPlayback.network(Uri.parse('http://host/a.m3u8'));
      expect(playback.state, PlaybackState.uninitialized);
      expect(playback.state.isInitialized, isFalse);
      expect(playback.tracks, MediaTracks.none);
      expect(playback.source, 'http://host/a.m3u8');
    });

    test('a canonical item list can supersede the engine list before open', () {
      final playback = MdkPlayback.network(Uri.parse('http://host/a.m3u8'));
      setCanonicalTracks(
        playback,
        const MediaTracks(
          audio: [
            AudioTrackInfo(language: 'eng'),
            AudioTrackInfo(language: 'por'),
          ],
        ),
      );
      expect(effectiveTracksOf(playback).audio, hasLength(2));
      setCanonicalTracks(playback, null);
      expect(effectiveTracksOf(playback).audio, isEmpty);
    });

    test('disposes cleanly when it was never opened', () async {
      final playback = MdkPlayback.asset('assets/slate.png');
      await playback.dispose();
      expect(playback.state, PlaybackState.uninitialized);
    });

    testWidgets('draws nothing until the native texture exists', (tester) async {
      final playback = MdkPlayback.network(Uri.parse('http://host/a.m3u8'));
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VideoSurface(playback),
        ),
      );
      expect(find.byType(Texture), findsNothing);
    });
  });
}
