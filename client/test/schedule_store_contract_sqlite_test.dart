// The native SQLite schedule store through the shared contract suite, on a
// real file so reopening proves the copy was persisted.
import 'dart:io';

import 'package:client/cache/schedule_cache.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/schedule_store_contract.dart';

class _SqliteHarness implements StoreHarness {
  _SqliteHarness(this.dir, this.path);

  final Directory dir;
  final String path;
  DateTime _now = DateTime.utc(2026, 1, 1);
  SqliteScheduleCache? _store;

  static Future<_SqliteHarness> open() async {
    final dir = Directory.systemTemp.createTempSync('ptv_contract_sqlite_');
    final h = _SqliteHarness(dir, '${dir.path}/schedule.db');
    h._openStore();
    return h;
  }

  void _openStore() => _store = SqliteScheduleCache.open(path, clock: () => _now);

  @override
  ScheduleCache get store => _store!;

  @override
  DateTime get now => _now;

  @override
  set now(DateTime value) => _now = value;

  @override
  Future<void> flush() async {}

  @override
  Future<void> reopen() async {
    _store!.close();
    _openStore();
  }

  @override
  Future<void> dispose() async {
    _store?.close();
    _store = null;
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

void main() {
  runScheduleStoreContract('SQLite', () => _SqliteHarness.open());
}
