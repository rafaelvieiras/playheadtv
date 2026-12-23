// The IndexedDB schedule store on the VM, over idb_shim's in-memory factory:
// fast feedback for the shared store contract (channel store, entries,
// bookkeeping, atomic apply, reopen, clear) without a browser. The same suite
// runs against the real browser IndexedDB in web_schedule_store_chrome_test.dart.
import 'package:client/cache/schedule_cache.dart';
import 'package:client/platform/web/indexeddb_schedule_cache.dart';
import 'package:client/playhead_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_shim.dart' show idbModeReadWrite, newIdbFactoryMemory;

import 'support/idb_store_harness.dart';
import 'support/schedule_store_contract.dart';

EpgEntry _entry(String id, DateTime start, Duration length) => EpgEntry.fromJson({
      'id': id,
      'kind': 'program',
      'catalog_item_id': 'ci-$id',
      'start_at': start.millisecondsSinceEpoch,
      'end_at': start.add(length).millisecondsSinceEpoch,
    });

void main() {
  var next = 0;
  String name() => 'ptv_contract_${next++}';

  runScheduleStoreContract(
    'IndexedDB (in-memory factory)',
    () => IdbStoreHarness.open(factory: newIdbFactoryMemory(), dbName: name()),
  );

  test('a database of another schema version is recreated empty', () async {
    final factory = newIdbFactoryMemory();
    final db = await factory.open(
      'ptv_old_schema',
      version: scheduleCacheSchemaVersion + 1,
      onUpgradeNeeded: (event) {
        event.database.createObjectStore('entries', keyPath: 'id');
      },
    );
    final tx = db.transaction('entries', idbModeReadWrite);
    await tx.objectStore('entries').put({'id': 'old', 'json': '{}'});
    await tx.completed;
    db.close();

    final store = await IndexedDbScheduleCache.open(factory: factory, dbName: 'ptv_old_schema');
    expect(store.channels(), isEmpty);
    expect(store.allEntries('c1'), isEmpty);
    expect(store.allEntries('old'), isEmpty);
    await store.closeAndFlush();
  });

  test('a closed store refuses a background apply', () async {
    final store = await IndexedDbScheduleCache.open(
      factory: newIdbFactoryMemory(),
      dbName: name(),
      clock: () => DateTime.utc(2026, 10, 3, 12),
    );
    store.replaceChannels([PlayheadChannel.fromJson(const {'id': 'c1', 'number': 1, 'name': 'One'})]);
    await store.flush();
    await store.applySnapshotInBackground(
      {
        'c1': [_entry('a', DateTime.utc(2026, 10, 3, 12), const Duration(hours: 1))],
      },
      from: DateTime.utc(2026, 10, 3, 12),
    );
    expect(store.allEntries('c1').map((e) => e.id), ['a']);
    await store.closeAndFlush();
    expect(
      () => store.applySnapshotInBackground({'c1': const []}, from: DateTime.utc(2026, 10, 3, 12)),
      throwsStateError,
    );
  });
}
