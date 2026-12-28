// The route ladder: direct play and the cheap local MKV remux come first; a
// full local WASM re-encode yields to an allowed media-server transcode, and
// the local re-encode remains the last resort when the server cannot help.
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
          preferServerTranscode: true,
        ),
        serverTranscodeAllowed: true,
      ),
      PlaybackRoute.direct,
    );
  });

  test('local remux comes before server transcode and local transcode', () {
    expect(
      decidePlaybackRoute(
        offer: const PlaybackOffer(
          direct: false,
          localRemux: true,
          localTranscode: true,
          preferServerTranscode: true,
        ),
        serverTranscodeAllowed: true,
      ),
      PlaybackRoute.localRemux,
    );
  });

  test('an expensive local re-encode yields to the media server when allowed', () {
    expect(
      decidePlaybackRoute(
        offer: const PlaybackOffer(
          direct: false,
          localTranscode: true,
          preferServerTranscode: true,
        ),
        serverTranscodeAllowed: true,
      ),
      PlaybackRoute.serverTranscode,
      reason: 'the web player prefers server transcode for unsupported media',
    );
  });

  test('the local re-encode stays as last resort when server transcode is off', () {
    expect(
      decidePlaybackRoute(
        offer: const PlaybackOffer(
          direct: false,
          localTranscode: true,
          preferServerTranscode: true,
        ),
        serverTranscodeAllowed: false,
      ),
      PlaybackRoute.localTranscode,
    );
  });

  test('local transcode beats the server when the offer does not prefer it', () {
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
