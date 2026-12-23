// The art cache contract: the images the client shows (program posters,
// channel logos, watermarks) kept where they survive a backend or media server
// going away, with a size cap.
//
// The native implementation stores one file per URL in a folder
// (`platform/io/file_art_cache.dart`); another platform keeps the same
// behaviour in its own storage. Callers only ever ask for an [ImageProvider]
// or tell the store to fetch a URL.
import 'package:crypto/crypto.dart';
import 'package:flutter/painting.dart' show ImageProvider;

/// Default cap of the art cache.
const defaultArtCacheMaxBytes = 96 * 1024 * 1024;

/// Stable key of a URL in the cache (a hash, so the media server key in a URL
/// never lands on disk as a name).
String artKeyFor(String url) => sha256.convert(url.codeUnits).toString();

abstract class ArtStore {
  /// Draws the cached copy of [url], or null when it is not cached. Marks it as
  /// just used.
  ImageProvider? cachedImage(String url);

  /// Whether the cached copy of [url] exists (no download is started).
  bool isCached(String url);

  /// Downloads [url] into the cache (or keeps the cached copy). False when it
  /// cannot be fetched. Concurrent calls for one URL share one download.
  /// [headers] are sent with the request (a backend image needs the device
  /// token; they are not part of the cache key).
  Future<bool> fetch(String url, {Map<String, String> headers = const {}});

  /// Deletes the least recently used files until the store fits its cap;
  /// returns how many were deleted.
  Future<int> evict();

  /// Deletes every cached image (an explicit user action).
  Future<void> clear();

  void close();
}
