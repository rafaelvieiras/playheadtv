// On-disk cache of the images the client shows (program posters, channel
// logos): one file per URL in a folder under the app's cache directory, with a
// size cap and least-recently-used eviction. The art lives on the media server
// (or wherever a channel logo points), never on the Playhead TV backend, so
// this keeps working with the backend down, and keeps the posters when the
// media server itself is momentarily out of reach.
//
// The folder is read ONCE, into an index of name, size and last use, and every
// decision afterwards is made on that index: neither a lookup nor an eviction
// touches the disk except to delete what it decided to delete. The first
// version walked the folder with a stat() per file on every download that went
// over the cap, and since the art folder sat permanently at the cap, one image
// cost ~1650 stats: a full core on the UI isolate, measured on the TV box
// (docs/PERFORMANCE.md). File names are a hash of the URL, so the media server
// key in a URL never lands on disk as a name.
import 'dart:async';
import 'dart:io';

import 'package:flutter/painting.dart' show FileImage, ImageProvider;
import 'package:http/http.dart' as http;

import '../../cache/art_store.dart';
import '../ports.dart';
import 'isolate_runner.dart';

/// One file of the folder, as the index remembers it.
class _Entry {
  _Entry(this.bytes, this.used) : persistedAt = used;

  final int bytes;

  /// Last time something asked for this image (in memory, authoritative).
  DateTime used;

  /// Last time [used] reached the file's modification time, so a restart knows
  /// what was in use without the app writing a timestamp on every lookup.
  DateTime persistedAt;
}

/// Reads a folder into rows of `[name, bytes, modifiedMs]`, deleting the
/// leftovers of interrupted downloads on the way. Top level so it can run in an
/// isolate: the scan is disk work, and the UI isolate is where the pictures are.
Future<List<Object?>> _scanFolder(String path) async {
  final rows = <Object?>[];
  final dir = Directory(path);
  if (!dir.existsSync()) return rows;
  await for (final entity in dir.list(followLinks: false)) {
    if (entity is! File) continue;
    final name = entity.uri.pathSegments.last;
    if (name.endsWith('.part')) {
      try {
        await entity.delete();
      } catch (_) {}
      continue;
    }
    try {
      final stat = await entity.stat();
      rows.add([name, stat.size, stat.modified.millisecondsSinceEpoch]);
    } catch (_) {}
  }
  return rows;
}

/// [ArtStore] over a folder on disk (the native clients).
class FileArtCache implements ArtStore {
  final Directory dir;
  final int maxBytes;
  final http.Client _client;
  final Duration timeout;
  final DateTime Function() _clock;
  final BackgroundRunner background;

  /// Name in the folder to what the index knows about it.
  final _entries = <String, _Entry>{};
  int _bytes = 0;
  Future<void>? _indexing;
  bool _ready = false;

  final _inFlight = <String, Future<File?>>{};
  final _failedAt = <String, DateTime>{};

  /// Hashed names, so a rebuild does not re-hash the same URL.
  final _names = <String, String>{};

  /// How long a URL that failed to download is left alone.
  static const retryAfterFailure = Duration(minutes: 1);

  /// How stale a file's modification time may become before a lookup writes it
  /// again. The stamp only has to survive a restart, so it is not written on
  /// every use.
  static const persistUsedAfter = Duration(minutes: 5);

  FileArtCache({
    required this.dir,
    this.maxBytes = defaultArtCacheMaxBytes,
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
    DateTime Function()? clock,
    this.background = const IsolateRunner(),
  })  : _client = client ?? http.Client(),
        _clock = clock ?? DateTime.now;


  static String keyFor(String url) => artKeyFor(url);

  String _nameFor(String url) {
    final known = _names[url];
    if (known != null) return known;
    if (_names.length > 4000) _names.clear();
    return _names[url] = '${keyFor(url)}.img';
  }

  /// Reads the folder once. Runs off the calling isolate the first time, so the
  /// scan never lands on the UI isolate, and is never repeated afterwards.
  Future<void> _ensureIndex() {
    if (_ready) return Future<void>.value();
    return _indexing ??= () async {
      List<Object?> rows;
      try {
        rows = await background.run(() => _scanFolder(dir.path));
      } catch (_) {
        // A background run that cannot start is not a reason to stop caching.
        rows = await _scanFolder(dir.path);
      }
      for (final row in rows) {
        if (row is! List) continue;
        final name = row[0] as String;
        final size = row[1] as int;
        final used = DateTime.fromMillisecondsSinceEpoch(row[2] as int);
        _entries[name] = _Entry(size, used);
        _bytes += size;
      }
      _ready = true;
    }();
  }

  /// The cached file for [url], or null when it is not cached. Marks it as
  /// just used.
  File? cachedFile(String url) {
    final name = _nameFor(url);
    final file = File('${dir.path}/$name');
    final entry = _entries[name];
    if (entry == null) {
      // Before the index is up the folder is still the only source of truth.
      if (_ready) return null;
      unawaited(_ensureIndex());
      return file.existsSync() ? file : null;
    }
    final now = _clock();
    entry.used = now;
    // The stamp on disk only exists so the next run knows what was in use; it
    // does not need to be written on every lookup.
    if (now.difference(entry.persistedAt) > persistUsedAfter) {
      entry.persistedAt = now;
      unawaited(file.setLastModified(now).catchError((Object _) => file));
    }
    return file;
  }

  @override
  ImageProvider? cachedImage(String url) {
    final file = cachedFile(url);
    return file == null ? null : FileImage(file);
  }

  @override
  bool isCached(String url) => cachedFile(url) != null;

  @override
  Future<bool> fetch(String url, {Map<String, String> headers = const {}}) async =>
      await fetchFile(url, headers: headers) != null;

  /// Downloads [url] into the cache (or returns the cached file). Null when it
  /// cannot be fetched. Concurrent calls for one URL share one download.
  /// [headers] are sent with the request (a backend image needs the device
  /// token; they are not part of the cache key).
  Future<File?> fetchFile(String url, {Map<String, String> headers = const {}}) {
    final hit = cachedFile(url);
    if (hit != null) return Future.value(hit);
    // A URL that just failed is not retried on every rebuild of a widget that
    // asks for it.
    final failed = _failedAt[url];
    if (failed != null && _clock().difference(failed) < retryAfterFailure) return Future.value(null);
    return _inFlight.putIfAbsent(url, () => _download(url, headers).whenComplete(() {
      _inFlight.remove(url);
    }));
  }

  Future<File?> _download(String url, Map<String, String> headers) async {
    final file = await _tryDownload(url, headers);
    if (file == null) {
      _failedAt[url] = _clock();
    } else {
      _failedAt.remove(url);
    }
    return file;
  }

  Future<File?> _tryDownload(String url, Map<String, String> headers) async {
    try {
      await _ensureIndex();
      final response = await _client.get(Uri.parse(url), headers: headers).timeout(timeout);
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
      dir.createSync(recursive: true);
      final name = _nameFor(url);
      final file = File('${dir.path}/$name');
      final part = File('${file.path}.part');
      await part.writeAsBytes(response.bodyBytes, flush: true);
      await part.rename(file.path);
      final size = response.bodyBytes.length;
      final previous = _entries[name];
      _bytes += size - (previous?.bytes ?? 0);
      _entries[name] = _Entry(size, _clock());
      if (_bytes > maxBytes) await evict();
      return file;
    } catch (_) {
      return null;
    }
  }

  /// Deletes the least recently used files until the folder fits [maxBytes];
  /// returns how many were deleted. Also clears leftovers of interrupted
  /// downloads, which the index drops when it is built.
  @override
  Future<int> evict() async {
    await _ensureIndex();
    if (_entries.isEmpty) return 0;
    final ordered = _entries.entries.toList()..sort((a, b) => a.value.used.compareTo(b.value.used));
    var deleted = 0;
    for (final entry in ordered) {
      if (_bytes <= maxBytes) break;
      final file = File('${dir.path}/${entry.key}');
      try {
        await file.delete();
      } catch (_) {}
      _entries.remove(entry.key);
      _bytes -= entry.value.bytes;
      deleted++;
    }
    return deleted;
  }

  /// Deletes every cached image (an explicit user action).
  @override
  Future<void> clear() async {
    await _indexing;
    if (dir.existsSync()) await dir.delete(recursive: true);
    _entries.clear();
    _bytes = 0;
    _ready = true;
    _indexing = null;
  }

  @override
  void close() => _client.close();
}
