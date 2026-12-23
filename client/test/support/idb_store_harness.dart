// Drives the IndexedDB schedule store through the contract suite: open it on a
// given IdbFactory (in-memory on the VM, the browser's IndexedDB under
// `flutter test --platform chrome`), wait for its writes, reopen the same
// database and delete it at the end. No dart:io.
import 'package:client/cache/schedule_cache.dart';
import 'package:client/platform/web/indexeddb_schedule_cache.dart';
import 'package:idb_shim/idb.dart';

import 'schedule_store_contract.dart';

class IdbStoreHarness implements StoreHarness {
  IdbStoreHarness._(this.factory, this.dbName);

  final IdbFactory factory;
  final String dbName;
  DateTime _now = DateTime.utc(2026, 1, 1);
  IndexedDbScheduleCache? _store;

  static Future<IdbStoreHarness> open({required IdbFactory factory, required String dbName}) async {
    final h = IdbStoreHarness._(factory, dbName);
    h._store = await IndexedDbScheduleCache.open(factory: factory, dbName: dbName, clock: () => h._now);
    return h;
  }

  @override
  ScheduleCache get store => _store!;

  @override
  DateTime get now => _now;

  @override
  set now(DateTime value) => _now = value;

  @override
  Future<void> flush() => _store!.flush();

  @override
  Future<void> reopen() async {
    await _store!.closeAndFlush();
    _store = null;
    _store = await IndexedDbScheduleCache.open(factory: factory, dbName: dbName, clock: () => _now);
  }

  @override
  Future<void> dispose() async {
    final store = _store;
    _store = null;
    if (store != null) {
      try {
        await store.closeAndFlush();
      } catch (_) {}
    }
    try {
      await factory.deleteDatabase(dbName);
    } catch (_) {}
  }
}
