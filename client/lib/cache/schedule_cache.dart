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

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:sqlite3/sqlite3.dart';

import '../playhead_api.dart';
import 'snapshot_apply.dart';
import '../plugin/requirements.dart';
import '../log/log.dart';
import '../log/diag.dart';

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

/// What the last refresh left for one channel.
class ChannelSyncState {
  const ChannelSyncState({required this.endAt, required this.token});

  /// How far the guide this client holds reaches, per channel.
  final DateTime endAt;

  /// The token of the window that can still change. A refresh compares it with
  /// the backend's and only pays for the channels that moved.
  final String token;
}

class ScheduleCache {
  final Database _db;
  final DateTime Function() _clock;
  final _changes = StreamController<CacheChange>.broadcast();

  /// The client-side cap on the window (see [effectiveWindow]); the setting.
  Duration clientLimit;

  ScheduleCache._(this._db, this.clientLimit, this._clock, {String? path}) : _path = path; // ignore: prefer_initializing_formals

  /// Where the database file lives, or null for an in-memory cache (tests): only
  /// a file can be opened by the background isolate.
  final String? _path;

  /// Opens (creating it if needed) the cache file at [path].
  factory ScheduleCache.open(String path, {Duration clientLimit = defaultClientWindowLimit, DateTime Function()? clock}) {
    final parent = File(path).parent;
    if (!parent.existsSync()) parent.createSync(recursive: true);
    final db = sqlite3.open(path);
    // WAL, because the apply runs on another connection: a reader here must not
    // wait for the writer, and the writer must not stop the frames.
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA busy_timeout = 10000');
    return ScheduleCache._(_prepare(db), clientLimit, clock ?? DateTime.now, path: path);
  }

  factory ScheduleCache.inMemory({Duration clientLimit = defaultClientWindowLimit, DateTime Function()? clock}) =>
      ScheduleCache._(_prepare(sqlite3.openInMemory()), clientLimit, clock ?? DateTime.now);

  static Database _prepare(Database db) {
    final version = db.select('PRAGMA user_version').first.values.first as int;
    if (version != scheduleCacheSchemaVersion) {
      // Another schema (an older app's file, or none yet): start over.
      for (final table in ['epg_entry', 'channel', 'channel_sync', 'meta']) {
        db.execute('DROP TABLE IF EXISTS $table');
      }
    }
    db.execute('CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
    db.execute('CREATE TABLE IF NOT EXISTS channel (id TEXT PRIMARY KEY, position INTEGER NOT NULL, json TEXT NOT NULL)');
    // What the last refresh left for each channel: how far its own guide reaches
    // (`end_at`, where the next incremental fetch starts) and the token of the
    // window it was checked against, so an unchanged channel is neither fetched
    // nor rewritten.
    db.execute('CREATE TABLE IF NOT EXISTS channel_sync (channel_id TEXT PRIMARY KEY, end_at INTEGER NOT NULL, token TEXT NOT NULL)');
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

  static const _requirementsKey = requirementsMetaKey;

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
      _db.execute('DELETE FROM channel_sync WHERE channel_id NOT IN (SELECT id FROM channel)');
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

  /// How many channels have their whole guide parsed in memory. A guide that
  /// opens should leave this alone: it draws a window, not a week.
  @visibleForTesting
  int get decodedChannelCount => _decoded.length;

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
      'SELECT json FROM epg_entry WHERE channel_id = ? AND start_at < ? AND end_at > ? ORDER BY start_at, end_at',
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
  Set<String> applySnapshot(
    Map<String, List<EpgEntry>> byChannel, {
    required DateTime from,
    List<SnapshotApplyUpdate>? updates,
  }) {
    final apply = _snapshotApply(byChannel, from, updates: updates);
    apply.run();
    _setMeta(_requirementsKey, jsonEncode(apply.mergeRequirements(storedRequirements())));
    _publishApply(apply.changed);
    return apply.changed;
  }

  /// The same apply on another isolate, which is what a refresh uses: SQLite on
  /// this isolate is time the picture does not move. An in-memory cache (tests)
  /// has no file to open there and falls back to [applySnapshot].
  Future<Set<String>> applySnapshotInBackground(
    Map<String, List<EpgEntry>> byChannel, {
    required DateTime from,
    List<SnapshotApplyUpdate>? updates,
  }) async {
    final path = _path;
    if (path == null) return applySnapshot(byChannel, from: from, updates: updates);
    final now = _clock().toUtc();
    final outcome = await applySnapshotOffIsolate(
      path: path,
      byChannel: byChannel,
      from: from,
      limitMs: horizonEnd.millisecondsSinceEpoch,
      pruneMs: now.subtract(cachePastRetention).millisecondsSinceEpoch,
      requirementFrom: now,
      requirementUntil: now.add(requirementLookahead),
      updates: updates,
    );
    // The write happened on another connection while this one kept reading, so
    // the WAL is the only place the new rows are until a reader walks past it.
    // Timing that first read is how a stall that belongs to THIS isolate stops
    // being blamed on the apply.
    final readWatch = Stopwatch()..start();
    _db.select('SELECT 1');
    final firstReadMs = readWatch.elapsedMilliseconds;
    if (outcome.checkpointMs >= 100 || firstReadMs >= 100) {
      Log.info(
        'cache',
        'after the apply: checkpoint=${outcome.checkpointMs}ms, first read=${firstReadMs}ms',
      );
    }
    // Telling the listeners runs their queries on this isolate, right after a
    // write landed: a span here separates "the cache published a change" from
    // "the sync recorded it" when a freeze line needs a name.
    Diag.track('cache.publish', () => _publishApply(outcome.changed));
    return outcome.changed;
  }

  SnapshotApply _snapshotApply(
    Map<String, List<EpgEntry>> byChannel,
    DateTime from, {
    List<SnapshotApplyUpdate>? updates,
  }) {
    final now = _clock().toUtc();
    return SnapshotApply(
      db: _db,
      byChannel: byChannel,
      fromMs: from.toUtc().millisecondsSinceEpoch,
      limitMs: horizonEnd.millisecondsSinceEpoch,
      pruneMs: now.subtract(cachePastRetention).millisecondsSinceEpoch,
      requirementFrom: now,
      requirementUntil: now.add(requirementLookahead),
      updates: updates,
    );
  }

  /// Rows changed (and the prune may have dropped some for every channel), so
  /// nothing decoded before this run is trusted.
  void _publishApply(Set<String> changed) {
    _decoded.clear();
    if (changed.isNotEmpty) _emit(CacheChange(changed));
  }

  /// Where the last refresh left each channel: the end of the guide it stored
  /// (where the next incremental fetch starts) and the token of the window that
  /// can still change, so an untouched channel is neither fetched nor written.
  Map<String, ChannelSyncState> channelSync() => {
        for (final row in _db.select('SELECT channel_id, end_at, token FROM channel_sync'))
          row['channel_id'] as String: ChannelSyncState(
            endAt: DateTime.fromMillisecondsSinceEpoch(row['end_at'] as int, isUtc: true),
            token: row['token'] as String,
          ),
      };

  /// Where each channel's stored copy ends, read from the rows instead of from
  /// [channelSync]. The tokens arrived in 0.10.14, so a client that upgrades has
  /// every row and no recorded end; this is how such a client tells how much of
  /// the guide it already holds without asking the backend for the whole window.
  Map<String, DateTime> storedEnds() => {
        for (final row in _db.select('SELECT channel_id, MAX(end_at) AS end_at FROM epg_entry GROUP BY channel_id'))
          row['channel_id'] as String:
              DateTime.fromMillisecondsSinceEpoch(row['end_at'] as int, isUtc: true),
      };

  /// Records what [channelSync] will report next time. One transaction: a partial
  /// record would make the next refresh re-fetch a channel it already holds.
  void saveChannelSync(Map<String, ChannelSyncState> states) {
    if (states.isEmpty) return;
    _db.execute('BEGIN');
    try {
      _saveChannelSync(states);
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void _saveChannelSync(Map<String, ChannelSyncState> states) {
    final insert = _db.prepare(
      'INSERT INTO channel_sync (channel_id, end_at, token) VALUES (?, ?, ?) '
      'ON CONFLICT(channel_id) DO UPDATE SET end_at = excluded.end_at, token = excluded.token',
    );
    try {
      for (final MapEntry(key: id, value: state) in states.entries) {
        insert.execute([id, state.endAt.toUtc().millisecondsSinceEpoch, state.token]);
      }
    } finally {
      insert.close();
    }
  }

  /// Empties the cache (an explicit user action, never done on an error).
  void clear() {
    _db.execute('BEGIN');
    try {
      _db.execute('DELETE FROM epg_entry');
      _db.execute('DELETE FROM channel');
      _db.execute('DELETE FROM channel_sync');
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
