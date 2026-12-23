// The in-memory companion of [ArtStore]: same size cap, least-recently-used
// eviction, failure cooldown and shared in-flight downloads as the file and
// IndexedDB caches. Used by a browser when IndexedDB is unavailable and by
// tests; the bytes live for the session only.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/painting.dart' show ImageProvider, MemoryImage;
import 'package:http/http.dart' as http;

import 'art_store.dart';

class _Entry {
  _Entry(this.bytes, this.used);
  final Uint8List bytes;
  DateTime used;
}

class MemoryArtStore implements ArtStore {
  final int maxBytes;
  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final DateTime Function() _clock;

  final _entries = <String, _Entry>{};
  int _bytes = 0;
  final _inFlight = <String, Future<bool>>{};
  final _failedAt = <String, DateTime>{};

  static const retryAfterFailure = Duration(minutes: 1);

  MemoryArtStore({
    this.maxBytes = defaultArtCacheMaxBytes,
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
    DateTime Function()? clock,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _clock = clock ?? DateTime.now;

  /// The cached bytes for [url], or null. Marks the entry as just used.
  Uint8List? cachedBytes(String url) {
    final entry = _entries[url];
    if (entry == null) return null;
    entry.used = _clock();
    return entry.bytes;
  }

  @override
  ImageProvider? cachedImage(String url) {
    final bytes = cachedBytes(url);
    return bytes == null ? null : MemoryImage(bytes);
  }

  @override
  bool isCached(String url) => cachedBytes(url) != null;

  @override
  Future<bool> fetch(String url, {Map<String, String> headers = const {}}) {
    final key = url;
    if (_entries.containsKey(key)) return Future.value(true);
    final failed = _failedAt[key];
    final now = _clock();
    if (failed != null && now.difference(failed) < retryAfterFailure) return Future.value(false);
    return _inFlight.putIfAbsent(key, () => _download(url, headers).whenComplete(() { _inFlight.remove(key); }));
  }

  Future<bool> _download(String url, Map<String, String> headers) async {
    try {
      final response = await _client.get(Uri.parse(url), headers: headers).timeout(timeout);
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        _failedAt[url] = _clock();
        return false;
      }
      final bytes = Uint8List.fromList(response.bodyBytes);
      final existing = _entries.remove(url);
      if (existing != null) _bytes -= existing.bytes.length;
      _entries[url] = _Entry(bytes, _clock());
      _bytes += bytes.length;
      _failedAt.remove(url);
      if (_bytes > maxBytes) await evict();
      return true;
    } catch (_) {
      _failedAt[url] = _clock();
      return false;
    }
  }

  @override
  Future<int> evict() async {
    if (_entries.isEmpty) return 0;
    final ordered = _entries.entries.toList()..sort((a, b) => a.value.used.compareTo(b.value.used));
    var deleted = 0;
    for (final entry in ordered) {
      if (_bytes <= maxBytes) break;
      _entries.remove(entry.key);
      _bytes -= entry.value.bytes.length;
      deleted++;
    }
    return deleted;
  }

  @override
  Future<void> clear() async {
    _entries.clear();
    _bytes = 0;
  }

  @override
  void close() {
    if (_ownsClient) _client.close();
  }
}
