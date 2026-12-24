// The web schedule store: the same ScheduleCache contract as the native SQLite
// store, persisted in IndexedDB (issue #190).
//
// A browser has no FFI and no isolates, and the domain reads the guide
// synchronously (`channels()`, `entriesInRange()`, `entries()`, ...). So the
// store keeps the window in a pure [ScheduleModel] in memory for reads and uses
// IndexedDB for durability:
//
//  - opening reads every store once into the model; an older or newer schema
//    is recreated empty (the next sync refills it), like SQLite's
//    `PRAGMA user_version` check;
//  - an apply (`applySnapshotInBackground`, what the syncer calls) runs on a
//    fork of the model, writes the net row changes and the requirements record
//    in ONE read/write transaction, and only after the transaction completes
//    swaps the model and tells the listeners. A failed write leaves the
//    previous copy in place, in memory and on disk;
//  - bookkeeping writes (`replaceChannels`, `saveChannelSync`, `markSynced`,
//    `setBackendWindow`, the synchronous `applySnapshot` used by tests) update
//    the model at once and are persisted in order on the same write chain;
//  - the index `by_channel_time` on `entries` (channel_id, start_at, end_at)
//    is part of the schema as specified; the synchronous reads are answered
//    from memory.
import 'dart:async';
import 'dart:convert';

import 'package:idb_shim/idb.dart';

import '../../cache/memory_schedule_store.dart';
import '../../cache/schedule_cache.dart';
import '../../cache/snapshot_apply.dart';
import '../../log/log.dart';
import '../../playhead_api.dart';
import '../../services/perf_trace.dart';

// The web store has its own schema version: the per-channel blob layout only
// exists here, and bumping the shared SQLite version would wipe every native
// client's cached guide for a change they do not use.
const webScheduleCacheSchemaVersion = 2;

const _metaStore = 'meta';
const _channelsStore = 'channels';
const _entriesStore = 'entries';
const _syncStore = 'channel_sync';
Map<String, Object?> _channelEntriesRecord(String channelId, List<EpgEntry> entries) => <String, Object?>{
      'channel_id': channelId,
      'entries': jsonEncode([for (final e in entries) e.toJson()]),
    };

Map<String, Object?> _channelRecord(PlayheadChannel channel, int position) => <String, Object?>{
      'id': channel.id,
      'position': position,
      'json': jsonEncode(channel.toJson()),
    };

Map<String, Object?> _syncRecord(String channelId, ChannelSyncState state) => <String, Object?>{
      'channel_id': channelId,
      'end_at': state.endAt.toUtc().millisecondsSinceEpoch,
      'token': state.token,
    };

class IndexedDbScheduleCache implements ScheduleCache {
  IndexedDbScheduleCache._(this._db, this._name, this._model);

  final Database _db;
  final String _name;
  ScheduleModel _model;
  final _changes = StreamController<CacheChange>.broadcast();
  Future<void> _pending = Future<void>.value();
  bool _closed = false;

  /// The database name (kept for tests that reopen the same store).
  String get name => _name;

  /// Completes when every queued persistence write has settled.
  Future<void> flush() => _pending;

  /// Opens the store [dbName] in [factory]. An existing database of another
  /// schema version is deleted and recreated empty, the same answer SQLite's
  /// `PRAGMA user_version` mismatch gets (the next sync refills it).
  static Future<IndexedDbScheduleCache> open({
    required IdbFactory factory,
    required String dbName,
    Duration clientLimit = defaultClientWindowLimit,
    DateTime Function()? clock,
  }) async {
    final idbWatch = Stopwatch()..start();
    final db = await _openDatabase(factory, dbName);
    try {
      final tx = db.transactionList([_metaStore, _channelsStore, _entriesStore, _syncStore], idbModeReadOnly);
      // Every request is issued before the first await: in a browser a
      // transaction commits as soon as no request is pending.
      final metaF = tx.objectStore(_metaStore).getAll();
      final channelsF = tx.objectStore(_channelsStore).getAll();
      final entriesF = tx.objectStore(_entriesStore).getAll();
      final syncF = tx.objectStore(_syncStore).getAll();
      final results = await Future.wait([metaF, channelsF, entriesF, syncF]);
      await tx.completed;
      PerfTrace.span('web_cache_read', idbWatch, count: results[2].length);

      final decodeWatch = Stopwatch()..start();
      final meta = <String, String>{};
      for (final raw in results[0]) {
        final m = raw as Map;
        meta['${m['key']}'] = '${m['value']}';
      }
      final requirements = decodeRequirements(meta.remove(requirementsMetaKey));

      final channelRows = results[1].cast<Map>().toList()
        ..sort((a, b) => (a['position'] as int).compareTo(b['position'] as int));
      final channels = <PlayheadChannel>[
        for (final raw in channelRows)
          PlayheadChannel.fromJson(Map<String, dynamic>.from(jsonDecode(raw['json'] as String) as Map)),
      ];

      final entries = <String, Map<String, EpgEntry>>{};
      var entryCount = 0;
      for (final raw in results[2]) {
        final m = raw as Map;
        final channelId = m['channel_id'] as String;
        final rows = jsonDecode(m['entries'] as String) as List;
        final byId = entries[channelId] = <String, EpgEntry>{};
        for (final item in rows) {
          final entry = EpgEntry.fromJson(Map<String, dynamic>.from(item as Map));
          byId[entry.id] = entry;
        }
        entryCount += byId.length;
      }

      final sync = <String, ChannelSyncState>{
        for (final raw in results[3])
          (raw as Map)['channel_id'] as String: ChannelSyncState(
            endAt: DateTime.fromMillisecondsSinceEpoch(raw['end_at'] as int, isUtc: true),
            token: raw['token'] as String,
          ),
      };
      PerfTrace.span('web_cache_decode', decodeWatch, count: entryCount);

      return IndexedDbScheduleCache._(
        db,
        dbName,
        ScheduleModel(
          clock: clock,
          clientLimit: clientLimit,
          channels: channels,
          entries: entries,
          sync: sync,
          requirements: requirements,
          meta: meta,
        ),
      );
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
    if (existing != null && existing != webScheduleCacheSchemaVersion) {
      await factory.deleteDatabase(dbName);
    }
    return factory.open(
      dbName,
      version: webScheduleCacheSchemaVersion,
      onUpgradeNeeded: (event) {
        final db = event.database;
        db.createObjectStore(_metaStore, keyPath: 'key');
        db.createObjectStore(_channelsStore, keyPath: 'id');
        // One record per channel: the whole channel's guide is encoded once.
        // A row per entry meant ~30k IndexedDB requests on a cold sync and ~30k
        // JSON decodes on reopen (measured in client/perf/README.md).
        db.createObjectStore(_entriesStore, keyPath: 'channel_id');
        db.createObjectStore(_syncStore, keyPath: 'channel_id');
      },
    );
  }

  // --- persistence plumbing ---

  /// Runs [action] after every write queued before it. The returned future
  /// reports this action's error; the chain keeps going for later writes.
  Future<void> _enqueue(Future<void> Function() action) {
    final next = _pending.then((_) => action());
    _pending = next.catchError((Object _) {});
    return next;
  }

  /// Queues a write whose failure must not reach the caller (bookkeeping that
  /// is re-sent by the next sync anyway).
  void _enqueueBestEffort(String what, Future<void> Function() action) {
    if (_closed) return;
    _pending = _pending.then((_) async {
      try {
        await action();
      } catch (e) {
        Log.warn('cache', 'web store: could not persist $what', error: e);
      }
    });
  }

  Future<void> _putMeta(List<String> keys) async {
    if (keys.isEmpty) return;
    final tx = _db.transaction(_metaStore, idbModeReadWrite);
    final store = tx.objectStore(_metaStore);
    final waits = <Future<void>>[
      for (final key in keys) store.put({'key': key, 'value': _model.metaValue(key) ?? ''}).then((_) {}),
    ];
    await Future.wait(waits);
    await tx.completed;
  }

  Future<void> _persistApply(ScheduleApplyDelta delta, ScheduleModel next) async {
    final tx = _db.transactionList([_entriesStore, _metaStore], idbModeReadWrite);
    final entries = tx.objectStore(_entriesStore);
    final meta = tx.objectStore(_metaStore);
    final waits = <Future<void>>[];
    final touched = <String>{
      for (final key in delta.deletedEntryKeys) key.$1,
      for (final put in delta.putEntries) put.$1,
    };
    try {
      // Rewrite only the channels the apply touched, each as one record: the
      // net delta is already in `next`, so one write per channel replaces the
      // per-entry puts the old schema queued.
      for (final channelId in touched) {
        final rows = next.allEntries(channelId);
        if (rows.isEmpty) {
          waits.add(entries.delete(channelId));
        } else {
          waits.add(entries.put(_channelEntriesRecord(channelId, rows)).then((_) {}));
        }
      }
      waits.add(
        meta
            .put({
              'key': requirementsMetaKey,
              'value': encodeRequirements(next.storedRequirements()),
            })
            .then((_) {}),
      );
      await Future.wait(waits);
      await tx.completed;
    } catch (_) {
      try {
        tx.abort();
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _clearAll() async {
    final tx = _db.transactionList([_metaStore, _channelsStore, _entriesStore, _syncStore], idbModeReadWrite);
    final waits = <Future<void>>[
      tx.objectStore(_metaStore).clear(),
      tx.objectStore(_channelsStore).clear(),
      tx.objectStore(_entriesStore).clear(),
      tx.objectStore(_syncStore).clear(),
    ];
    await Future.wait(waits);
    await tx.completed;
  }

  void _emit(CacheChange change) {
    if (!_closed) _changes.add(change);
  }

  // --- ScheduleCache ---

  @override
  Duration get clientLimit => _model.clientLimit;

  @override
  set clientLimit(Duration value) => _model.clientLimit = value;

  @override
  DateTime now() => _model.now();

  @override
  Stream<CacheChange> get changes => _changes.stream;

  @override
  void close() {
    unawaited(closeAndFlush());
  }

  /// Waits for every queued write, then closes the change stream and the
  /// database connection (tests reopening the same database, and exit).
  Future<void> closeAndFlush() async {
    if (_closed) return;
    _closed = true;
    await _changes.close();
    await _pending;
    _db.close();
  }

  @override
  String? get etag => _model.etag;

  @override
  int? get revision => _model.revision;

  @override
  DateTime? get lastSyncAt => _model.lastSyncAt;

  @override
  Duration? get backendWindow => _model.backendWindow;

  @override
  Duration get window => _model.window;

  @override
  DateTime get horizonEnd => _model.horizonEnd;

  @override
  Map<String, List<EpgRequirement>> storedRequirements() => _model.storedRequirements();

  @override
  void setBackendWindow(Duration? window) {
    final keys = _model.setBackendWindow(window);
    if (keys.isNotEmpty) _enqueueBestEffort('backend window', () => _putMeta(keys));
  }

  @override
  void markSynced({String? etag, int? revision}) {
    final keys = _model.markSynced(etag: etag, revision: revision);
    _enqueueBestEffort('sync meta', () => _putMeta(keys));
  }

  @override
  List<PlayheadChannel> channels() => _model.channels();

  @override
  bool replaceChannels(List<PlayheadChannel> channels) {
    final oldChannels = _model.channels();
    final removed = {for (final c in oldChannels) c.id}
      ..removeAll({for (final c in channels) c.id});
    if (!_model.replaceChannels(channels)) return false;
    final snapshot = List<PlayheadChannel>.of(_model.channels());
    _emit(const CacheChange({}, channelsChanged: true));
    _enqueueBestEffort('channels', () async {
      final tx = _db.transactionList([_channelsStore, _entriesStore, _syncStore], idbModeReadWrite);
      final channelStore = tx.objectStore(_channelsStore);
      final entries = tx.objectStore(_entriesStore);
      final sync = tx.objectStore(_syncStore);
      final waits = <Future<void>>[channelStore.clear()];
      for (var i = 0; i < snapshot.length; i++) {
        waits.add(channelStore.put(_channelRecord(snapshot[i], i)).then((_) {}));
      }
      for (final id in removed) {
        waits.add(entries.delete(id));
        waits.add(sync.delete(id));
      }
      await Future.wait(waits);
      await tx.completed;
    });
    return true;
  }

  @override
  List<EpgEntry> entries(String channelId, DateTime start, DateTime end) => _model.entries(channelId, start, end);

  @override
  List<EpgEntry> entriesFrom(String channelId, DateTime from) => _model.entriesFrom(channelId, from);

  @override
  List<EpgEntry> allEntries(String channelId) => _model.allEntries(channelId);

  @override
  List<EpgEntry> entriesInRange(String channelId, DateTime start, DateTime end) =>
      _model.entriesInRange(channelId, start, end);

  @override
  bool hasProgrammingAfter(String channelId, DateTime t) => _model.hasProgrammingAfter(channelId, t);

  @override
  Set<String> applySnapshot(
    Map<String, List<EpgEntry>> byChannel, {
    required DateTime from,
    List<SnapshotApplyUpdate>? updates,
  }) {
    final next = _model.fork();
    final delta = next.applySnapshot(byChannel, from: from, updates: updates);
    _model = next;
    if (delta.changed.isNotEmpty) _emit(CacheChange(delta.changed));
    if (delta.changed.isNotEmpty || delta.hasRowWrites) {
      _enqueueBestEffort('apply', () => _persistApply(delta, next));
    }
    return delta.changed;
  }

  @override
  Future<Set<String>> applySnapshotInBackground(
    Map<String, List<EpgEntry>> byChannel, {
    required DateTime from,
    List<SnapshotApplyUpdate>? updates,
  }) async {
    if (_closed) throw StateError('the schedule store is closed');
    // Compute on a fork; the live copy only changes once the transaction is
    // durable, so a failed apply leaves the previous copy intact.
    final computeWatch = Stopwatch()..start();
    final next = _model.fork();
    final delta = next.applySnapshot(byChannel, from: from, updates: updates);
    PerfTrace.span('web_apply_compute', computeWatch, count: delta.putEntries.length);
    final persistWatch = Stopwatch()..start();
    await _enqueue(() => _persistApply(delta, next));
    PerfTrace.span('web_apply_persist', persistWatch, count: delta.putEntries.length);
    _model = next;
    if (delta.changed.isNotEmpty) _emit(CacheChange(delta.changed));
    return delta.changed;
  }

  @override
  Map<String, ChannelSyncState> channelSync() => _model.channelSync();

  @override
  Map<String, DateTime> storedEnds() => _model.storedEnds();

  @override
  void saveChannelSync(Map<String, ChannelSyncState> states) {
    if (states.isEmpty) return;
    _model.saveChannelSync(states);
    _enqueueBestEffort('channel sync', () async {
      final tx = _db.transaction(_syncStore, idbModeReadWrite);
      final store = tx.objectStore(_syncStore);
      final waits = <Future<void>>[
        for (final entry in states.entries) store.put(_syncRecord(entry.key, entry.value)).then((_) {}),
      ];
      await Future.wait(waits);
      await tx.completed;
    });
  }

  @override
  void clear() {
    _model.clear();
    _emit(const CacheChange({}, channelsChanged: true));
    _enqueueBestEffort('clear', _clearAll);
  }
}
