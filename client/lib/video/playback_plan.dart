// The playback route ladder: the client prefers local work and asks the media
// server to transcode only when no viable local route exists. Kept as a pure
// function so the order is testable without a browser, a player or a network
// call.
import 'package:flutter/foundation.dart';

/// How one item will be played, in preference order.
enum PlaybackRoute {
  /// The engine plays the source directly (native decoder or browser <video>).
  direct,

  /// A local demux/remux copies the browser-decodable video and only converts
  /// what needs converting (for example AC3 audio to AAC), then feeds MSE.
  localRemux,

  /// The local FFmpeg WASM pipeline re-encodes the item in the browser.
  localTranscode,

  /// The media source transcodes on the server; an explicit opt-in fallback.
  serverTranscode,

  /// Nothing on this client can play the item.
  unplayable,
}

/// What the device answered for one media shape. [direct] is true for an
/// unknown shape too: unknown metadata is attempted, as playback has always
/// done, instead of being refused before the engine tries.
@immutable
class PlaybackOffer {
  const PlaybackOffer({
    required this.direct,
    this.localRemux = false,
    this.localTranscode = false,
  });

  final bool direct;
  final bool localRemux;
  final bool localTranscode;

  @override
  String toString() =>
      'PlaybackOffer(direct: $direct, localRemux: $localRemux, '
      'localTranscode: $localTranscode)';
}

/// Buffered media beyond the clock that counts as a gap/decoder stall even
/// while the browser reports fewer than HAVE_FUTURE_DATA.
const double webStallBufferedAheadSeconds = 0.25;

/// A browser player below HAVE_FUTURE_DATA is normally waiting for the next
/// chunk. When data is already buffered past the clock (a MediaSource gap or a
/// stuck decoder), the transcode pump waits at its ahead high-water mark and
/// the player must still run its stall recovery instead of resetting the
/// progress timer forever.
bool webStallBehindBufferedData({
  required bool hasFutureData,
  required double bufferedAheadSeconds,
}) =>
    !hasFutureData && bufferedAheadSeconds > webStallBufferedAheadSeconds;

/// Chooses the first available route: every local route is tried before an
/// allowed server transcode, and an item with neither is unplayable.
PlaybackRoute decidePlaybackRoute({
  required PlaybackOffer offer,
  required bool serverTranscodeAllowed,
}) {
  if (offer.direct) return PlaybackRoute.direct;
  if (offer.localRemux) return PlaybackRoute.localRemux;
  if (offer.localTranscode) return PlaybackRoute.localTranscode;
  if (serverTranscodeAllowed) return PlaybackRoute.serverTranscode;
  return PlaybackRoute.unplayable;
}
