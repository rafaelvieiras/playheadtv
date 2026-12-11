// The client's local, persistent copy of the backend's schedule metadata: the
// channel list and every channel's materialized guide for the next window,
// stored in one SQLite file (the same engine on every platform, see
// docs/ARCHITECTURE.md "Client offline cache").
//
// Everything the client needs to play and to show a program is in a row:
// the entry JSON is the backend's own `GET /epg?group_tail=1` shape (titles,
// source ids, art tags, and for a grouped tail EVERY individual clip), so a
// cold start with the backend down plays from this file alone.
//
// What reads from here: the player's working set, the EPG grid, the mosaic and
// channel switching. What writes: only the background [ScheduleSyncer]. A
// network or auth error never touches the contents; only a schema version bump
// (the file is recreated on open) or [clear] (an explicit user action) does.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../log/diag.dart';
import '../playhead_api.dart';
import '../plugin/requirements.dart';

/// Bumped whenever the tables or the stored JSON change shape in a way an old
/// file cannot serve: opening a file of another version recreates it empty
/// (the next sync refills it).
const scheduleCacheSchemaVersion = 5;

/// The window assumed for a backend that does not report one.
const defaultBackendWindow = Duration(hours: 48);

/// The client's own cap on the cached window (a setting; this is its default).
const defaultClientWindowLimit = Duration(hours: 48);

/// Entries that ended longer ago than this are dropped by a sync (the guide
/// shows a little of the past, and the guide and the OSD both look back
/// `guideContextLookback` (2h) to attribute a filler to its program; nothing
/// needs more).
const cachePastRetention = Duration(hours: 6);

/// The effective window: the smaller of what the backend materializes and
/// what the client is willing to keep. A backend that reports no window counts
/// as [defaultBackendWindow].
Duration effectiveWindow({Duration? backendWindow, required Duration clientLimit}) {
  final backend = backendWindow ?? defaultBackendWindow;
  return backend < clientLimit ? backend : clientLimit;
}

/// What a write changed, for the player to reconcile with: the channels whose
/// guide differs from what it held, and whether the channel list changed.
class CacheChange {
  final Set<String> channelIds;
  final bool channelsChanged;
  const CacheChange(this.channelIds, {this.channelsChanged = false});
}

class ScheduleCache {
  final Database _db;
  final DateTime Function() _clock;
  final _changes = StreamController<CacheChange>.broadcast();

  /// The client-side cap on the window (see [effectiveWindow]); the setting.
  Duration clientLimit;

  ScheduleCache._(this._db, this.clientLimit, this._clock);

  /// Opens (creating it if needed) the cache file at [path].
  factory ScheduleCache.open(String path, {Duration clientLimit = defaultClientWindowLimit, DateTime Function()? clock}) {
    final parent = File(path).parent;
    if (!parent.existsSync()) parent.createSync(recursive: true);
    return ScheduleCache._(_prepare(sqlite3.open(path)), clientLimit, clock ?? DateTime.now);
  }

  factory ScheduleCache.inMemory({Duration clientLimit = defaultClientWindowLimit, DateTime Function()? clock}) =>
      ScheduleCache._(_prepare(sqlite3.openInMemory()), clientLimit, clock ?? DateTime.now);

  static Database _prepare(Database db) {
    final version = db.select('PRAGMA user_version').first.values.first as int;
    if (version != scheduleCacheSchemaVersion) {
      // Another schema (an older app's file, or none yet): start over.
      for (final table in ['epg_entry', 'channel', 'meta']) {
        db.execute('DROP TABLE IF EXISTS $table');
      }
    }
    db.execute('CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
    db.execute('CREATE TABLE IF NOT EXISTS channel (id TEXT PRIMARY KEY, position INTEGER NOT NULL, json TEXT NOT NULL)');
    db.execute('''
      CREATE TABLE IF NOT EXISTS epg_entry (
        channel_id TEXT NOT NULL,
        id TEXT NOT NULL,
        start_at INTEGER NOT NULL,
        end_at INTEGER NOT NULL,
        json TEXT NOT NULL,
        PRIMARY KEY (channel_id, id)
      )''');
    db.execute('CREATE INDEX IF NOT EXISTS epg_entry_time ON epg_entry (channel_id, start_at)');
    // The refresh prunes by end_at alone, which without this index is a full
    // scan of the table — seconds on a box whose storage is FUSE.
    db.execute('CREATE INDEX IF NOT EXISTS epg_entry_end ON epg_entry (end_at)');
    db.execute('PRAGMA user_version = $scheduleCacheSchemaVersion');
    return db;
  }

  void close() {
    unawaited(_changes.close());
    _db.close();
  }

  /// Fires after a write that changed something. Not for a refresh that found
  /// the same schedule.
  Stream<CacheChange> get changes => _changes.stream;

  DateTime now() => _clock();

  // --- meta ---

  String? _getMeta(String key) {
    final rows = _db.select('SELECT value FROM meta WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  void _setMeta(String key, String? value) {
    if (value == null) {
      _db.execute('DELETE FROM meta WHERE key = ?', [key]);
    } else {
      _db.execute('INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value', [key, value]);
    }
  }

  /// Validator of the copy held (what `If-None-Match` carries), only valid for
  /// the window it was downloaded under: null when the client limit moved
  /// since, so the next refresh downloads again.
  String? get etag => _getMeta('limit_ms') == '${clientLimit.inMilliseconds}' ? _getMeta('etag') : null;

  int? get revision => int.tryParse(_getMeta('revision') ?? '');

  /// When the last successful refresh finished (null: never synced).
  DateTime? get lastSyncAt {
    final ms = int.tryParse(_getMeta('last_sync_at') ?? '');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  /// The window the backend reported at the last refresh, if it did.
  Duration? get backendWindow {
    final ms = int.tryParse(_getMeta('backend_window_ms') ?? '');
    return ms == null ? null : Duration(milliseconds: ms);
  }

  /// The window in force: min(backend window, [clientLimit]).
  Duration get window => effectiveWindow(backendWindow: backendWindow, clientLimit: clientLimit);

  /// Where programming stops being served: now + [window].
  DateTime get horizonEnd => _clock().toUtc().add(window);

  /// What the guide in this cache needs from the device, per channel, as recorded
  /// when it was written ([applySnapshot]).
  ///
  /// Asking the guide itself at startup means decoding it — every entry of every
  /// channel — and that froze the app for 1.4 s on the box to answer a question
  /// about the next six hours. The answer is recorded while the entries are already
  /// decoded and in hand, so startup reads a handful of rows instead.
  Map<String, List<EpgRequirement>> storedRequirements() {
    final raw = _getMeta(_requirementsKey);
    if (raw == null) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final MapEntry(:key, :value) in decoded.entries)
          if (key is String && value is List)
            key: EpgRequirement.parseList([for (final item in value) if (item is Map<String, dynamic>) item]),
      };
    } catch (_) {
      // A record this build cannot read is not worth failing a refresh over: the
      // caller falls back to reading the guide.
      return const {};
    }
  }

  static const _requirementsKey = 'channel_requirements';

  /// Records the window the backend reported (it is the cap [applySnapshot]
  /// applies, so it is set before the guide is stored). Null (a backend that
  /// reports none) keeps what was known.
  void setBackendWindow(Duration? window) {
    if (window != null) _setMeta('backend_window_ms', '${window.inMilliseconds}');
  }

  /// Records a successful refresh (even a 304: it still proves the copy is
  /// current as of now).
  void markSynced({String? etag, int? revision}) {
    _db.execute('BEGIN');
    try {
      if (etag != null) {
        _setMeta('etag', etag);
        _setMeta('limit_ms', '${clientLimit.inMilliseconds}');
      }
      if (revision != null) _setMeta('revision', '$revision');
      _setMeta('last_sync_at', '${_clock().toUtc().millisecondsSinceEpoch}');
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // --- channels ---

  List<PlayheadChannel> channels() => [
        for (final row in _db.select('SELECT json FROM channel ORDER BY position'))
          PlayheadChannel.fromJson(jsonDecode(row['json'] as String) as Map<String, dynamic>),
      ];

  /// Replaces the channel list (and drops the guide of a channel that is gone).
  /// True when it differs from what was held.
  bool replaceChannels(List<PlayheadChannel> channels) {
    final encoded = [for (final c in channels) jsonEncode(c.toJson())];
    final held = [for (final row in _db.select('SELECT json FROM channel ORDER BY position')) row['json'] as String];
    if (_sameList(encoded, held)) return false;
    _db.execute('BEGIN');
    try {
      _db.execute('DELETE FROM channel');
      final insert = _db.prepare('INSERT INTO channel (id, position, json) VALUES (?, ?, ?)');
      for (var i = 0; i < channels.length; i++) {
        insert.execute([channels[i].id, i, encoded[i]]);
      }
      insert.close();
      _db.execute('DELETE FROM epg_entry WHERE channel_id NOT IN (SELECT id FROM channel)');
      _decoded.clear();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    _decoded.clear();
    _emit(const CacheChange({}, channelsChanged: true));
    return true;
  }

  // --- guide ---

  EpgEntry _entryOf(Row row) => EpgEntry.fromJson(jsonDecode(row['json'] as String) as Map<String, dynamic>);

  // Every entry of a channel, decoded once and kept. The rows are stored as JSON,
  // so reading them means parsing; a guide that reads 1373 entries paid 264 ms of
  // parsing per open on a television box, ten times what the same work costs on a
  // desktop. The list is dropped when the channel's rows change, so nothing is
  // served from here that the database no longer holds.
  final Map<String, List<EpgEntry>> _decoded = {};

  List<EpgEntry> _decodedOf(String channelId) => _decoded[channelId] ??= [
        for (final row in _db.select('SELECT json FROM epg_entry WHERE channel_id = ? ORDER BY start_at, end_at', [channelId])) _entryOf(row),
      ];

  /// The channel's entries overlapping [start, end), ordered by start and
  /// never beyond the window ([horizonEnd]).
  List<EpgEntry> entries(String channelId, DateTime start, DateTime end) {
    final limit = horizonEnd;
    final cappedEnd = end.isAfter(limit) ? limit : end;
    return [
      for (final e in _decodedOf(channelId))
        if (e.endAt.isAfter(start) && e.startAt.isBefore(cappedEnd)) e,
    ];
  }

  /// Entries starting at or after [from], up to the window.
  List<EpgEntry> entriesFrom(String channelId, DateTime from) {
    final limit = horizonEnd;
    return [
      for (final e in _decodedOf(channelId))
        if (!e.startAt.isBefore(from) && e.startAt.isBefore(limit)) e,
    ];
  }

  /// Every cached entry of the channel, regardless of the window (what the
  /// "loop the last known programming" fallback replays).
  List<EpgEntry> allEntries(String channelId) => _decodedOf(channelId);

  /// The channel's entries overlapping [start, end), decoding only the rows that
  /// match.
  ///
  /// [_decodedOf] exists so the guide does not parse the same rows on every read,
  /// and it pays for that by parsing the whole channel once. That is the wrong
  /// trade for a caller that wants a narrow window: the plugin scan asks what a
  /// channel airs soon, not what it aired all week, and going through
  /// [allEntries] for it parsed ~70k entries across the channels at boot — one
  /// 1.7 s freeze on the isolate that draws. This reads the rows the index already
  /// answers (`epg_entry_time`) and leaves the memo alone, so the two caches never
  /// disagree about what a channel holds.
  List<EpgEntry> entriesInRange(String channelId, DateTime start, DateTime end) {
    final limit = horizonEnd;
    final cappedEnd = end.isAfter(limit) ? limit : end;
    if (!cappedEnd.isAfter(start)) return const [];
    final rows = _db.select(
      'SELECT json FROM epg_entry WHERE channel_id = ? AND start_at < ? AND end_at > ? ORDER BY start_at',
      [channelId, cappedEnd.toUtc().millisecondsSinceEpoch, start.toUtc().millisecondsSinceEpoch],
    );
    return [for (final row in rows) _entryOf(row)];
  }

  /// Whether anything of the channel is still on air or ahead at [t].
  bool hasProgrammingAfter(String channelId, DateTime t) =>
      _db.select(
        'SELECT 1 FROM epg_entry WHERE channel_id = ? AND end_at > ? AND start_at < ? LIMIT 1',
        [channelId, t.toUtc().millisecondsSinceEpoch, horizonEnd.millisecondsSinceEpoch],
      ).isNotEmpty;

  /// Replaces what the channels hold from [from] on with [snapshot] (entries
  /// the window does not reach are not stored) and prunes entries long past.
  /// Returns, and emits, the channels whose guide changed. A channel the
  /// snapshot has no entry for is emptied from [from] on: the backend has
  /// nothing there any more.
  Set<String> applySnapshot(Map<String, List<EpgEntry>> byChannel, {required DateTime from}) {
    final run = _SnapshotApply(this, byChannel, from: from);
    _db.execute('BEGIN');
    try {
      for (final id in run.channelIds) {
        run.applyChannel(id);
      }
      run.finishShared();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    run.publish();
    return run.changed;
  }

  /// The same work as [applySnapshot], one channel per turn of the event loop.
  ///
  /// The apply is synchronous SQLite plus a `jsonEncode` per entry, and on a TV
  /// box it ran for 16 to 22 seconds without ever returning to the event loop:
  /// the picture stopped for exactly that long, with the sound still coming from
  /// the native player. Nothing here gets cheaper — it stops being one long
  /// stretch, so frames keep being drawn between channels. Each channel is its
  /// own transaction: a reader never sees a half-written channel, and a failure
  /// mid-way leaves the ones already written correct.
  Future<Set<String>> applySnapshotYielding(Map<String, List<EpgEntry>> byChannel, {required DateTime from}) async {
    final run = _SnapshotApply(this, byChannel, from: from);
    // One transaction, not one per channel: on a box whose storage is FUSE each
    // COMMIT is an fsync, and a refresh touches every channel.
    _db.execute('BEGIN');
    try {
      for (final id in run.channelIds) {
        run.applyChannel(id);
        await Future<void>.delayed(Duration.zero);
      }
      run.finishShared();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    run.publish();
    return run.changed;
  }

  /// Empties the cache (an explicit user action, never done on an error).
  void clear() {
    _db.execute('BEGIN');
    try {
      _db.execute('DELETE FROM epg_entry');
      _db.execute('DELETE FROM channel');
      _db.execute('DELETE FROM meta');
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    _emit(const CacheChange({}, channelsChanged: true));
  }

  void _emit(CacheChange change) {
    if (!_changes.isClosed) _changes.add(change);
  }
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// One snapshot applied to [cache], channel by channel, so the synchronous and
/// the yielding entry points run the same code. Trasactions are the caller's:
/// the sync path wraps every channel in one, the yielding path wraps each.
class _SnapshotApply {
  _SnapshotApply(this.cache, this.byChannel, {required DateTime from})
      : fromMs = from.toUtc().millisecondsSinceEpoch;

  final ScheduleCache cache;
  final Map<String, List<EpgEntry>> byChannel;
  final int fromMs;

  late final int limitMs = cache.horizonEnd.millisecondsSinceEpoch;
  late final int pruneMs = cache._clock().toUtc().subtract(cachePastRetention).millisecondsSinceEpoch;
  late final DateTime requirementFrom = cache._clock().toUtc();
  late final DateTime requirementUntil = requirementFrom.add(requirementLookahead);

  late final List<String> channelIds = [
    for (final row in cache._db.select('SELECT id FROM channel')) row['id'] as String,
  ];

  final changed = <String>{};
  final requirements = <String, List<EpgRequirement>>{};

  /// Rows per INSERT statement. Row by row, a channel of a few thousand entries
  /// spent seconds inside SQLite on the box, and every millisecond of it was the
  /// UI isolate not drawing; one statement per [_writeBatch] rows parses the
  /// statement once for all of them.
  static const _writeBatch = 100;

  void applyChannel(String id) {
    final fresh = [
      for (final e in byChannel[id] ?? const <EpgEntry>[])
        if (e.startAt.millisecondsSinceEpoch < limitMs) e,
    ];
    // Split, because these three are not the same kind of cost and only the
    // stall line can say which one held the isolate (see docs/ARCHITECTURE.md).
    final encoded = Diag.track('cache.encode', () => [for (final e in fresh) jsonEncode(e.toJson())]);
    final held = Diag.track(
      'cache.read',
      () => [
        for (final row in cache._db.select(
          'SELECT json FROM epg_entry WHERE channel_id = ? AND end_at >= ? AND start_at < ? ORDER BY start_at, end_at, id',
          [id, fromMs, limitMs],
        ))
          row['json'] as String,
      ],
    );
    // The entries are decoded here anyway, so the answer startup needs is a
    // free by-product of writing them (see [ScheduleCache.storedRequirements]).
    final needed = Diag.track(
      'cache.requirements',
      () => requirementsOfEntries(fresh, from: requirementFrom, until: requirementUntil),
    );
    if (needed.isNotEmpty) requirements[id] = needed.values.toList();
    final same = Diag.track('cache.compare', () {
      final heldSorted = [...held]..sort();
      final freshSorted = [...encoded]..sort();
      return _sameList(heldSorted, freshSorted);
    });
    if (same) return;
    changed.add(id);
    Diag.track('cache.write', () {
      cache._db.execute('DELETE FROM epg_entry WHERE channel_id = ? AND end_at >= ?', [id, fromMs]);
      writeEntries(cache._db, id, fresh, encoded);
    });
  }

  /// Writes [fresh] (already encoded in [encoded]) for [id], a batch of rows per
  /// statement. Public for the tests that prove the batches store what the
  /// row-by-row loop stored.
  static void writeEntries(Database db, String id, List<EpgEntry> fresh, List<String> encoded) {
    for (var at = 0; at < fresh.length; at += _writeBatch) {
      final end = at + _writeBatch > fresh.length ? fresh.length : at + _writeBatch;
      final placeholders = List.filled(end - at, '(?, ?, ?, ?, ?)').join(', ');
      final statement = db.prepare('INSERT INTO epg_entry (channel_id, id, start_at, end_at, json) VALUES $placeholders');
      try {
        final args = <Object?>[];
        for (var i = at; i < end; i++) {
          args.add(id);
          args.add(fresh[i].id);
          args.add(fresh[i].startAt.millisecondsSinceEpoch);
          args.add(fresh[i].endAt.millisecondsSinceEpoch);
          args.add(encoded[i]);
        }
        statement.execute(args);
      } finally {
        statement.close();
      }
    }
  }

  /// What follows every channel: prune and the requirements record. Recorded
  /// whether or not the rows changed — the window moves with the clock, so a
  /// channel whose programs rolled over needs a fresh answer.
  void finishShared() {
    Diag.track('cache.prune', () => cache._db.execute('DELETE FROM epg_entry WHERE end_at < ?', [pruneMs]));
    cache._setMeta(
      ScheduleCache._requirementsKey,
      jsonEncode({
        for (final MapEntry(:key, :value) in requirements.entries) key: [for (final r in value) r.toJson()],
      }),
    );
  }

  /// Rows changed (and the prune may have dropped some for every channel), so
  /// nothing decoded before this run is trusted.
  void publish() {
    cache._decoded.clear();
    if (changed.isNotEmpty) cache._emit(CacheChange(changed));
  }
}
