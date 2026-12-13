// Applying a guide snapshot to the offline database, off the UI isolate.
//
// The apply is SQLite plus a `jsonEncode` per entry, and on a TV box the write
// alone held the UI isolate for seconds at a time — the picture stopped for
// exactly as long while the sound kept playing (the player is native). Batching
// the rows, slicing the work per channel and committing once all changed *how*
// the time was spent, not *that* it was spent on this isolate: 16 to 22 seconds
// became 4.7, then 5.2, then 6.7 — every arrangement of the same blocking calls.
//
// The fix is a second connection inside a background isolate. The UI isolate
// keeps its own connection for reads, which is why the database runs in WAL: a
// reader never waits for the writer, and the writer never stops the frames.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../log/diag.dart';
import '../log/log.dart';
import '../playhead_api.dart';
import '../plugin/requirements.dart';

/// What a background apply reports back to the caller.
class SnapshotApplyOutcome {
  const SnapshotApplyOutcome({
    required this.changed,
    required this.requirements,
    this.islandMs = 0,
    this.entryCount = 0,
    this.checkpointMs = 0,
  });

  /// How many rows this run wrote, so a slow crossing can be read against the
  /// size of the graph that had to travel.
  final int entryCount;

  /// What copying the write-ahead log back into the database took, measured in
  /// the background isolate right after the transaction. It is the one piece of
  /// the write that is neither the apply nor the crossing, and on a box with slow
  /// flash it is the piece a reader on the other connection can end up waiting
  /// for.
  final int checkpointMs;

  /// What the work itself took *inside* the background isolate, measured there.
  /// The caller compares it with the total it waited: the difference is what the
  /// message crossing cost on the UI isolate (the entries go in as a graph Dart
  /// has to serialize there, and that cost has no span of its own).
  final int islandMs;

  /// The channels whose stored guide this run replaced.
  final Set<String> changed;

  /// The requirements record this run wrote, for the reader that keeps an
  /// in-memory copy (the same JSON the database now holds).
  final Map<String, Object?> requirements;

  static const empty = SnapshotApplyOutcome(
    changed: <String>{},
    requirements: <String, Object?>{},
  );
}

/// Where the requirements record lives in the meta table. The apply records it,
/// because it has the entries decoded in hand (`ScheduleCache.storedRequirements`
/// reads it back).
const requirementsMetaKey = 'channel_requirements';

/// Rows per INSERT statement: one statement parses once for all of them, and a
/// box with a few thousand entries per channel felt every single-row statement.
const snapshotWriteBatch = 100;

/// Applies [byChannel] to the database at [path] from a background isolate, so
/// no frame waits for SQLite.
///
/// Everything the apply needs travels in the message: the entries themselves,
/// the window, the clock. The isolate opens its own connection, writes in one
/// transaction and closes; the caller's connection keeps reading (WAL), and sees
/// the new rows as soon as this future completes.
Future<SnapshotApplyOutcome> applySnapshotOffIsolate({
  required String path,
  required Map<String, List<EpgEntry>> byChannel,
  required DateTime from,
  required int limitMs,
  required int pruneMs,
  required DateTime requirementFrom,
  required DateTime requirementUntil,
  List<SnapshotApplyUpdate>? updates,
}) {
  // The isolate starts from zero, so the database handle, the batch size and the
  // clock all come in the message rather than from this side's state. The whole
  // wait is timed here, against the work the child measures: the difference is
  // the message crossing, which Dart pays for on *this* isolate (it serializes
  // the entries going in and deserializes the result coming back), and which no
  // span can see because it happens inside Isolate.run.
  final watch = Stopwatch()..start();
  return Isolate.run(
    () => _applyInIsolate(
      path: path,
      byChannel: byChannel,
      fromMs: from.toUtc().millisecondsSinceEpoch,
      limitMs: limitMs,
      pruneMs: pruneMs,
      requirementFromMs: requirementFrom.toUtc().millisecondsSinceEpoch,
      requirementUntilMs: requirementUntil.toUtc().millisecondsSinceEpoch,
      updates: updates,
    ),
  ).then((outcome) {
    final total = watch.elapsedMilliseconds;
    if (total >= 1500) {
      Log.warn(
        'cache',
        'snapshot crossing: total=${total}ms island=${outcome.islandMs}ms'
        ' checkpoint=${outcome.checkpointMs}ms'
        ' channels=${byChannel.length} entries=${outcome.entryCount}',
      );
    }
    return outcome;
  });
}

SnapshotApplyOutcome _applyInIsolate({
  required String path,
  required Map<String, List<EpgEntry>> byChannel,
  required int fromMs,
  required int limitMs,
  required int pruneMs,
  required int requirementFromMs,
  required int requirementUntilMs,
  List<SnapshotApplyUpdate>? updates,
}) {
  final islandWatch = Stopwatch()..start();
  final db = sqlite3.open(path);
  try {
    // A reader on the other connection must never turn into "database is
    // locked": wait for it, and let WAL carry the reading while this writes.
    db.execute('PRAGMA busy_timeout = 10000');
    final apply = SnapshotApply(
      db: db,
      byChannel: byChannel,
      fromMs: fromMs,
      limitMs: limitMs,
      pruneMs: pruneMs,
      requirementFrom: DateTime.fromMillisecondsSinceEpoch(requirementFromMs, isUtc: true),
      requirementUntil: DateTime.fromMillisecondsSinceEpoch(requirementUntilMs, isUtc: true),
      updates: updates,
    );
    apply.run();
    // The record startup needs, written by the only connection that knows it.
    db.execute('BEGIN');
    try {
      db.execute(
        'INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        [requirementsMetaKey, jsonEncode(apply.mergeRequirements(_storedRequirements(db)))],
      );
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    // Copying the log back is what a reader on the caller's connection has to
    // wait for before it can see the new rows, so its cost belongs in the report
    // instead of being attributed to the apply or, worse, to nothing.
    final checkpointWatch = Stopwatch()..start();
    db.select('PRAGMA wal_checkpoint(PASSIVE)');
    final checkpointMs = checkpointWatch.elapsedMilliseconds;
    return SnapshotApplyOutcome(
      changed: apply.changed,
      requirements: apply.mergeRequirements(_storedRequirements(db)),
      islandMs: islandWatch.elapsedMilliseconds,
      entryCount: apply.entryCount,
      checkpointMs: checkpointMs,
    );
  } finally {
    db.close();
  }
}

/// The requirements record already in the database, or nothing when it is absent
/// or unreadable (an unreadable record is replaced, never trusted).
Map<String, Object?> _storedRequirements(Database db) {
  final rows = db.select('SELECT value FROM meta WHERE key = ?', [requirementsMetaKey]);
  if (rows.isEmpty) return const <String, Object?>{};
  try {
    final decoded = jsonDecode(rows.first['value'] as String);
    if (decoded is Map) return Map<String, Object?>.from(decoded);
  } catch (_) {}
  return const <String, Object?>{};
}

/// One snapshot written into [db], channel by channel. The caller owns the
/// transaction ([run] opens and commits one); this class only knows the work.
/// How one channel's stored guide is brought up to date.
enum SnapshotApplyMode {
  /// The payload is the channel's whole stored window: a first sync, or an edit
  /// somewhere the client cannot point at.
  replaceWindow,

  /// The payload is the window that can still change, [fromMs] to [toMs]: the
  /// rows overlapping it are the ones an author can still rewrite, so only they
  /// are dropped and written again.
  replaceRange,

  /// The payload is what came after the channel's own tail. Nothing stored is
  /// removed: this is new programming, not a correction.
  append,
}

/// One channel's update in a run.
class SnapshotApplyUpdate {
  const SnapshotApplyUpdate(this.channelId, this.mode, {this.fromMs, this.toMs});

  final String channelId;
  final SnapshotApplyMode mode;
  final int? fromMs;
  final int? toMs;
}

/// One snapshot written into [db], update by update. The caller owns the
/// transaction ([run] opens and commits one); this class only knows the work.
class SnapshotApply {
  SnapshotApply({
    required this.db,
    required this.byChannel,
    required this.fromMs,
    required this.limitMs,
    required this.pruneMs,
    required this.requirementFrom,
    required this.requirementUntil,
    this.updates,
  });

  final Database db;
  final Map<String, List<EpgEntry>> byChannel;
  final int fromMs;
  final int limitMs;
  final int pruneMs;
  final DateTime requirementFrom;
  final DateTime requirementUntil;

  /// What to do with each channel. Null means the old contract, a full snapshot:
  /// every channel the database holds has its window replaced by [byChannel].
  final List<SnapshotApplyUpdate>? updates;

  final changed = <String>{};
  final requirements = <String, List<EpgRequirement>>{};

  /// Rows written by [run], for the log line that separates the work from the
  /// message that carried it.
  int get entryCount => _entryCount;
  int _entryCount = 0;

  /// The channels whose stored guide was rewritten (so the requirements record
  /// that described them is stale) and the ones only appended to (so it is not).
  final replaced = <String>{};
  final appended = <String>{};

  late final List<String> channelIds = [
    for (final row in db.select('SELECT id FROM channel')) row['id'] as String,
  ];

  /// Runs every update in one transaction, then drops what expired.
  void run() {
    db.execute('BEGIN');
    try {
      Diag.track('cache.apply', () {
        final planned = updates;
        if (planned == null) {
          for (final id in channelIds) {
            _replaceWindow(id);
          }
          return;
        }
        for (final update in planned) {
          switch (update.mode) {
            case SnapshotApplyMode.replaceWindow:
              _replaceWindow(update.channelId);
            case SnapshotApplyMode.replaceRange:
              _replaceRange(update.channelId, update.fromMs!, update.toMs!);
            case SnapshotApplyMode.append:
              _append(update.channelId);
          }
        }
      });
      Diag.track('cache.prune', () => db.execute('DELETE FROM epg_entry WHERE end_at < ?', [pruneMs]));
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// The record of what each channel needs, as it is stored under
  /// `channel_requirements`.
  Map<String, Object?> requirementsJson() => {
        for (final MapEntry(:key, :value) in requirements.entries) key: [for (final r in value) r.toJson()],
      };

  /// The record stored under [requirementsMetaKey], after this run: what a
  /// replaced channel described is dropped (its rows were rewritten), what an
  /// appended channel described is kept (its rows are still there), and anything
  /// this run computed wins because it was just decoded from the rows.
  Map<String, Object?> mergeRequirements(Map<String, Object?> stored) {
    final out = <String, Object?>{...stored};
    final computed = requirementsJson();
    for (final id in replaced) {
      out.remove(id);
      if (computed.containsKey(id)) out[id] = computed[id];
    }
    for (final id in appended) {
      if (computed.containsKey(id)) out[id] = computed[id];
    }
    return out;
  }

  List<EpgEntry> _freshOf(String id) => [
        for (final e in byChannel[id] ?? const <EpgEntry>[])
          if (e.startAt.millisecondsSinceEpoch < limitMs) e,
      ];

  void _recordRequirements(String id, List<EpgEntry> fresh) {
    final needed = requirementsOfEntries(fresh, from: requirementFrom, until: requirementUntil);
    if (needed.isNotEmpty) requirements[id] = needed.values.toList();
  }

  /// The old contract: the payload is the whole window, so what is stored is
  /// compared and, when it differs, replaced.
  void _replaceWindow(String id) {
    final fresh = _freshOf(id);
    final encoded = [for (final e in fresh) jsonEncode(e.toJson())];
    final held = [
      for (final row in db.select(
        'SELECT json FROM epg_entry WHERE channel_id = ? AND end_at >= ? AND start_at < ? ORDER BY start_at, end_at, id',
        [id, fromMs, limitMs],
      ))
        row['json'] as String,
    ];
    _recordRequirements(id, fresh);
    final heldSorted = [...held]..sort();
    final freshSorted = [...encoded]..sort();
    if (_sameList(heldSorted, freshSorted)) return;
    replaced.add(id);
    changed.add(id);
    _entryCount += fresh.length;
    db.execute('DELETE FROM epg_entry WHERE channel_id = ? AND end_at >= ?', [id, fromMs]);
    writeEntries(db, id, fresh, encoded);
  }

  /// Drops only the rows overlapping [fromMs, toMs) and writes what the backend
  /// says now belongs there. The rest of the channel is left alone: it is outside
  /// the part of the guide an author can still rewrite.
  void _replaceRange(String id, int fromMs, int toMs) {
    final fresh = _freshOf(id);
    replaced.add(id);
    if (fresh.isEmpty) return;
    final encoded = [for (final e in fresh) jsonEncode(e.toJson())];
    changed.add(id);
    _entryCount += fresh.length;
    db.execute(
      'DELETE FROM epg_entry WHERE channel_id = ? AND NOT (end_at <= ? OR start_at >= ?)',
      [id, fromMs, toMs],
    );
    writeEntries(db, id, fresh, encoded);
    _recordRequirements(id, fresh);
  }

  /// Adds [fresh] to whatever the channel already holds, without touching the
  /// window around it: this path only carries what came after the caller's tail.
  void _append(String id) {
    final fresh = _freshOf(id);
    appended.add(id);
    if (fresh.isEmpty) return;
    final encoded = [for (final e in fresh) jsonEncode(e.toJson())];
    final written = writeEntries(db, id, fresh, encoded);
    if (written > 0) {
      changed.add(id);
      _entryCount += written;
    }
    _recordRequirements(id, fresh);
  }

  /// Writes [fresh] (encoded in [encoded]) for [id], [snapshotWriteBatch] rows per
  /// statement, in the caller's transaction. Returns how many rows were new.
  static int writeEntries(Database db, String id, List<EpgEntry> fresh, List<String> encoded) {
    var written = 0;
    for (var at = 0; at < fresh.length; at += snapshotWriteBatch) {
      final end = at + snapshotWriteBatch > fresh.length ? fresh.length : at + snapshotWriteBatch;
      final placeholders = List.filled(end - at, '(?, ?, ?, ?, ?)').join(', ');
      // The same row can be written twice: an incremental fetch starts a little
      // before what the caller holds so nothing is missed at the seam, and a row
      // already stored must not abort the batch.
      final statement = db.prepare(
        'INSERT INTO epg_entry (channel_id, id, start_at, end_at, json) VALUES $placeholders '
        'ON CONFLICT(channel_id, id) DO NOTHING',
      );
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
        written += db.updatedRows;
      } finally {
        statement.close();
      }
    }
    return written;
  }
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
