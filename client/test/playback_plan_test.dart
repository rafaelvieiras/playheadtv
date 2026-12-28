// The route ladder keeps the media server as the last resort: every local
// route is tried before an allowed server transcode, and an item with neither
// is unplayable without building a player.
import 'package:client/video/playback_plan.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('direct play wins over every fallback', () {
    expect(
      decidePlaybackRoute(
        offer: const PlaybackOffer(
          direct: true,
          localRemux: true,
          localTranscode: true,
        ),
        serverTranscodeAllowed: true,
      ),
      PlaybackRoute.direct,
    );
  });

  test('local remux comes before local transcode and the server', () {
    expect(
      decidePlaybackRoute(
        offer: const PlaybackOffer(
          direct: false,
          localRemux: true,
          localTranscode: true,
        ),
        serverTranscodeAllowed: true,
      ),
      PlaybackRoute.localRemux,
    );
  });

  test('local transcode still beats an allowed server transcode by default', () {
    expect(
      decidePlaybackRoute(
        offer: const PlaybackOffer(
          direct: false,
          localTranscode: true,
        ),
        serverTranscodeAllowed: true,
      ),
      PlaybackRoute.localTranscode,
    );
  });

  test('buffered data behind HAVE_FUTURE_DATA counts as a stall, not buffering', () {
    expect(
      webStallBehindBufferedData(
        hasFutureData: false,
        bufferedAheadSeconds: 29.35,
      ),
      isTrue,
      reason: 'a MediaSource gap with data ahead must reach the stall watchdog',
    );
    expect(
      webStallBehindBufferedData(
        hasFutureData: false,
        bufferedAheadSeconds: 0.0,
      ),
      isFalse,
      reason: 'no data ahead is ordinary buffering',
    );
    expect(
      webStallBehindBufferedData(
        hasFutureData: true,
        bufferedAheadSeconds: 29.0,
      ),
      isFalse,
    );
  });

  test('the server is used only when no local route exists', () {
    expect(
      decidePlaybackRoute(
        offer: const PlaybackOffer(direct: false),
        serverTranscodeAllowed: true,
      ),
      PlaybackRoute.serverTranscode,
    );
    expect(
      decidePlaybackRoute(
        offer: const PlaybackOffer(direct: false),
        serverTranscodeAllowed: false,
      ),
      PlaybackRoute.unplayable,
    );
  });
}
