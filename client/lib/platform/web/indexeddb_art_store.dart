// The web art cache: the same [ArtStore] contract as the native file cache,
// persisted in IndexedDB (issue #191).
//
// The metadata index (hashed key, size, last use) is loaded once at open, so
// `isCached` and `cachedImage` stay synchronous like the domain expects. The
// bytes are not loaded into memory on open: `cachedImage` returns an
// [ImageProvider] that reads the bytes from IndexedDB when the image is drawn.
// Records are keyed by the URL hash (`artKeyFor`), never by the URL, so the
// media server key never sits in browser storage as a name.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture, describeIdentity;
import 'package:flutter/painting.dart' show ImageConfiguration, ImageDecoderCallback, ImageProvider, ImageStreamCompleter, MultiFrameImageStreamCompleter;
import 'package:http/http.dart' as http;
import 'package:idb_shim/idb.dart';

import '../../cache/art_store.dart';
import '../../log/log.dart';

const _metaStore = 'meta';
const _dataStore = 'data';
const _artSchemaVersion = 2;

class _ArtMeta {
  _ArtMeta(this.key, this.size, this.usedMs);
  final String key;
  final int size;
  int usedMs;
}

class IndexedDbArtStore implements ArtStore {
  IndexedDbArtStore._(this._db, this._client, this._ownsClient, this.maxBytes, this.timeout, this._clock);

  final Database _db;
  final http.Client _client;
  final bool _ownsClient;
  final int maxBytes;
  final Duration timeout;
  final DateTime Function() _clock;

  final _meta = <String, _ArtMeta>{};
  final _persistedUsed = <String, int>{};
  int _totalBytes = 0;
  final _inFlight = <String, Future<bool>>{};
  final _failedAt = <String, DateTime>{};
  Future<void> _pending = Future<void>.value();
  bool _closed = false;

  static const retryAfterFailure = Duration(minutes: 1);
  static const persistUsedAfter = Duration(minutes: 5);

  /// Opens the art database [dbName]. A database of another schema version is
  /// recreated empty (the cache may be reclaimed anyway).
  static Future<IndexedDbArtStore> open({
    required IdbFactory factory,
    String dbName = 'playheadtv_art',
    int maxBytes = defaultArtCacheMaxBytes,
    http.Client? client,
    Duration timeout = const Duration(seconds: 10),
    DateTime Function()? clock,
  }) async {
    final db = await _openDatabase(factory, dbName);
    try {
      final tx = db.transaction(_metaStore, idbModeReadOnly);
      final rows = await tx.objectStore(_metaStore).getAll();
      await tx.completed;
      final store = IndexedDbArtStore._(db, client ?? http.Client(), client == null, maxBytes, timeout, clock ?? DateTime.now);
      for (final raw in rows) {
        if (raw is! Map) continue;
        final key = raw['key'];
        final size = raw['size'];
        final used = raw['usedMs'];
        if (key is! String || size is! int || used is! int) continue;
        store._meta[key] = _ArtMeta(key, size, used);
        store._persistedUsed[key] = used;
        store._totalBytes += size;
      }
      return store;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  static Future<Database> _openDatabase(IdbFactory factory, String dbName) async {
    int? existing;
    try {
      final probe = await factory.open(dbName);
      existing = probe.version;
      probe.close();
    } catch (_) {
      existing = null;
    }
    if (existing != null && existing != _artSchemaVersion) {
      await factory.deleteDatabase(dbName);
    }
    return factory.open(
      dbName,
      version: _artSchemaVersion,
      onUpgradeNeeded: (event) {
        final db = event.database;
        db.createObjectStore(_metaStore, keyPath: 'key');
        db.createObjectStore(_dataStore, keyPath: 'key');
      },
    );
  }

  String _keyFor(String url) => artKeyFor(url);

  @override
  ImageProvider? cachedImage(String url) {
    final key = _keyFor(url);
    final meta = _meta[key];
    if (meta == null) return null;
    _touch(meta);
    return _IndexedDbArtImage(this, key);
  }

  @override
  bool isCached(String url) {
    final meta = _meta[_keyFor(url)];
    if (meta == null) return false;
    _touch(meta);
    return true;
  }

  void _touch(_ArtMeta meta) {
    final now = _clock();
    final nowMs = now.millisecondsSinceEpoch;
    meta.usedMs = nowMs;
    final persisted = _persistedUsed[meta.key];
    if (persisted == null || nowMs - persisted > persistUsedAfter.inMilliseconds) {
      _persistedUsed[meta.key] = nowMs;
      _enqueue('last use', () => _putMeta(meta));
    }
  }

  /// Reads the stored bytes for [key] (used by the image provider). Public so
  /// the provider can live in this file without exposing the database.
  Future<Uint8List?> readBytes(String key) async {
    if (_closed) return null;
    try {
      final tx = _db.transaction(_dataStore, idbModeReadOnly);
      final raw = await tx.objectStore(_dataStore).getObject(key);
      await tx.completed;
      if (raw is! Map) return null;
      return _asBytes(raw['bytes']);
    } catch (e) {
      Log.warn('cache', 'web art: could not read a cached image', error: e);
      return null;
    }
  }

  static Uint8List? _asBytes(Object? value) {
    if (value is Uint8List) return value;
    if (value is ByteBuffer) return value.asUint8List();
    if (value is List) {
      try {
        return Uint8List.fromList(value.cast<int>());
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  @override
  Future<bool> fetch(String url, {Map<String, String> headers = const {}}) {
    final key = _keyFor(url);
    if (_meta.containsKey(key)) return Future.value(true);
    final failed = _failedAt[key];
    final now = _clock();
    if (failed != null && now.difference(failed) < retryAfterFailure) return Future.value(false);
    return _inFlight.putIfAbsent(key, () => _download(url, key, headers).whenComplete(() { _inFlight.remove(key); }));
  }

  Future<bool> _download(String url, String key, Map<String, String> headers) async {
    try {
      final response = await _client.get(Uri.parse(url), headers: headers).timeout(timeout);
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        _failedAt[key] = _clock();
        return false;
      }
      final bytes = Uint8List.fromList(response.bodyBytes);
      final usedMs = _clock().millisecondsSinceEpoch;
      final tx = _db.transactionList([_dataStore, _metaStore], idbModeReadWrite);
      try {
        final waits = <Future<void>>[
          tx.objectStore(_dataStore).put({'key': key, 'bytes': bytes}).then((_) {}),
          tx.objectStore(_metaStore).put({'key': key, 'size': bytes.length, 'usedMs': usedMs}).then((_) {}),
        ];
        await Future.wait(waits);
        await tx.completed;
      } catch (_) {
        try {
          tx.abort();
        } catch (_) {}
        rethrow;
      }
      final previous = _meta.remove(key);
      if (previous != null) _totalBytes -= previous.size;
      _meta[key] = _ArtMeta(key, bytes.length, usedMs);
      _persistedUsed[key] = usedMs;
      _totalBytes += bytes.length;
      _failedAt.remove(key);
      if (_totalBytes > maxBytes) await evict();
      return true;
    } catch (_) {
      _failedAt[key] = _clock();
      return false;
    }
  }

  @override
  Future<int> evict() async {
    if (_meta.isEmpty || _totalBytes <= maxBytes) return 0;
    final ordered = _meta.values.toList()..sort((a, b) => a.usedMs.compareTo(b.usedMs));
    final delete = <_ArtMeta>[];
    var bytes = _totalBytes;
    for (final meta in ordered) {
      if (bytes <= maxBytes) break;
      delete.add(meta);
      bytes -= meta.size;
    }
    if (delete.isEmpty) return 0;
    try {
      final tx = _db.transactionList([_dataStore, _metaStore], idbModeReadWrite);
      final waits = <Future<void>>[];
      for (final meta in delete) {
        waits.add(tx.objectStore(_dataStore).delete(meta.key).then((_) {}));
        waits.add(tx.objectStore(_metaStore).delete(meta.key).then((_) {}));
      }
      await Future.wait(waits);
      await tx.completed;
    } catch (e) {
      Log.warn('cache', 'web art: could not evict the cache', error: e);
      return 0;
    }
    for (final meta in delete) {
      _meta.remove(meta.key);
      _persistedUsed.remove(meta.key);
      _totalBytes -= meta.size;
    }
    return delete.length;
  }

  @override
  Future<void> clear() async {
    try {
      final tx = _db.transactionList([_dataStore, _metaStore], idbModeReadWrite);
      final waits = <Future<void>>[
        tx.objectStore(_dataStore).clear(),
        tx.objectStore(_metaStore).clear(),
      ];
      await Future.wait(waits);
      await tx.completed;
    } catch (e) {
      Log.warn('cache', 'web art: could not clear the cache', error: e);
    }
    _meta.clear();
    _persistedUsed.clear();
    _totalBytes = 0;
  }

  Future<void> _putMeta(_ArtMeta meta) async {
    final tx = _db.transaction(_metaStore, idbModeReadWrite);
    await tx.objectStore(_metaStore).put({'key': meta.key, 'size': meta.size, 'usedMs': meta.usedMs});
    await tx.completed;
  }

  void _enqueue(String what, Future<void> Function() action) {
    if (_closed) return;
    _pending = _pending.then((_) async {
      try {
        await action();
      } catch (e) {
        Log.warn('cache', 'web art: could not persist $what', error: e);
      }
    });
  }

  @override
  void close() {
    unawaited(_closeAndFlush());
  }

  Future<void> _closeAndFlush() async {
    if (_closed) return;
    _closed = true;
    await _pending;
    _db.close();
    if (_ownsClient) _client.close();
  }
}

class _IndexedDbArtImage extends ImageProvider<_IndexedDbArtImage> {
  const _IndexedDbArtImage(this.store, this.key);

  final IndexedDbArtStore store;
  final String key;

  @override
  Future<_IndexedDbArtImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_IndexedDbArtImage>(this);

  @override
  ImageStreamCompleter loadImage(_IndexedDbArtImage key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _loadCodec(key, decode),
      scale: 1.0,
      debugLabel: 'IndexedDbArtImage(${describeIdentity(key.key)})',
    );
  }

  Future<ui.Codec> _loadCodec(_IndexedDbArtImage key, ImageDecoderCallback decode) async {
    final bytes = await key.store.readBytes(key.key);
    if (bytes == null) throw StateError('the cached image is no longer stored');
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is _IndexedDbArtImage && other.store == store && other.key == key);

  @override
  int get hashCode => Object.hash(store, key);

  @override
  String toString() => 'IndexedDbArtImage(${describeIdentity(key)})';
}
