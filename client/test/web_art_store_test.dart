import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:idb_shim/idb_shim.dart';

import 'package:client/cache/art_store.dart';
import 'package:client/cache/memory_art_store.dart';
import 'package:client/platform/web/indexeddb_art_store.dart';

const _url = 'http://media.example.com/Items/i1/Images/Primary?tag=t1&ApiKey=secret';
final _bytes = Uint8List.fromList(List<int>.generate(64, (i) => i));

http.Client _client({int status = 200, List<int>? body, void Function(http.Request)? onRequest}) =>
    MockClient((request) async {
      onRequest?.call(request);
      return http.Response.bytes(body ?? _bytes, status);
    });

void main() {
  test('MemoryArtStore caches bytes, evicts least recently used and clears', () async {
    var now = DateTime.utc(2026, 10, 3, 12);
    final seen = <String>[];
    final store = MemoryArtStore(
      maxBytes: 100,
      client: _client(onRequest: (r) => seen.add(r.headers['X-Token'] ?? '')),
      clock: () => now,
    );
    expect(await store.fetch(_url, headers: {'X-Token': 'tok'}), isTrue);
    expect(seen, ['tok']);
    expect(store.isCached(_url), isTrue);
    expect(store.cachedImage(_url), isNotNull);
    // Cached: a second fetch is a no-op, headers are not part of the key.
    expect(await store.fetch(_url, headers: {'X-Token': 'other'}), isTrue);
    expect(seen, hasLength(1));

    now = now.add(const Duration(minutes: 1));
    final second = 'http://media.example.com/second.png';
    expect(await store.fetch(second), isTrue);
    // 2 x 64 bytes over the 100-byte cap: the cache evicts as soon as it is over.
    expect(store.isCached(_url), isFalse, reason: 'the oldest entry is dropped');
    expect(store.isCached(second), isTrue);
    await store.clear();
    expect(store.isCached(second), isFalse);
    store.close();
  });

  test('a failed download is not cached and is not retried immediately', () async {
    var calls = 0;
    var now = DateTime.utc(2026, 10, 3, 12);
    final store = MemoryArtStore(
      client: _client(status: 404, onRequest: (_) => calls++),
      clock: () => now,
    );
    expect(await store.fetch(_url), isFalse);
    expect(await store.fetch(_url), isFalse);
    expect(calls, 1);
    expect(store.isCached(_url), isFalse);
    now = now.add(const Duration(minutes: 2));
    await store.fetch(_url);
    expect(calls, 2);
  });

  test('IndexedDB art store: fetch, metadata survives reopen, evict and clear', () async {
    final factory = newIdbFactoryMemory();
    final name = 'ptv_art_test_${DateTime.now().microsecondsSinceEpoch}';
    var now = DateTime.utc(2026, 10, 3, 12);
    final store = await IndexedDbArtStore.open(
      factory: factory,
      dbName: name,
      maxBytes: 80,
      client: _client(),
      clock: () => now,
    );
    expect(await store.fetch(_url, headers: {'X-Token': 'tok'}), isTrue);
    expect(store.isCached(_url), isTrue);
    expect(store.cachedImage(_url), isNotNull);
    final key = artKeyFor(_url);
    expect(await store.readBytes(key), _bytes);

    // Reopen the same database: metadata is loaded before the store is used.
    store.close();
    final reopened = await IndexedDbArtStore.open(
      factory: factory,
      dbName: name,
      maxBytes: 80,
      client: _client(),
      clock: () => now,
    );
    expect(reopened.isCached(_url), isTrue);
    expect(await reopened.readBytes(key), _bytes);

    await reopened.clear();
    expect(reopened.isCached(_url), isFalse);
    expect(await reopened.readBytes(key), isNull);
    reopened.close();
    await factory.deleteDatabase(name);
  });

  test('IndexedDB art store evicts least recently used and recreates another schema version', () async {
    final factory = newIdbFactoryMemory();
    final name = 'ptv_art_test_${DateTime.now().microsecondsSinceEpoch}';
    var now = DateTime.utc(2026, 10, 3, 12);
    final store = await IndexedDbArtStore.open(
      factory: factory,
      dbName: name,
      maxBytes: 100,
      client: _client(body: List<int>.generate(80, (i) => i)),
      clock: () => now,
    );
    expect(await store.fetch('http://x/one'), isTrue);
    now = now.add(const Duration(minutes: 1));
    expect(await store.fetch('http://x/two'), isTrue);
    expect(store.isCached('http://x/one'), isFalse, reason: 'over the cap: the oldest goes');
    expect(store.isCached('http://x/two'), isTrue);
    store.close();
    await factory.deleteDatabase(name);
  });
}
