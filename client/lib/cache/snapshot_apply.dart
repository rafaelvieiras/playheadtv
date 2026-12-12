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
  });

  /// How many rows this run wrote, so a slow crossing can be read against the
  /// size of the graph that had to travel.
  final int entryCount;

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
    ),
  ).then((outcome) {
    final total = watch.elapsedMilliseconds;
    if (total >= 1500) {
      Log.warn(
        'cache',
        'snapshot crossing: total=${total}ms island=${outcome.islandMs}ms'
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
    );
    apply.run();
    // The record startup needs, written by the only connection that knows it.
    db.execute('BEGIN');
    try {
      db.execute(
        'INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        [requirementsMetaKey, apply.requirementsJsonString()],
      );
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    return SnapshotApplyOutcome(
      changed: apply.changed,
      requirements: apply.requirementsJson(),
      islandMs: islandWatch.elapsedMilliseconds,
      entryCount: apply.entryCount,
    );
  } finally {
    db.close();
  }
}

/// One snapshot written into [db], channel by channel. The caller owns the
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
  });

  final Database db;
  final Map<String, List<EpgEntry>> byChannel;
  final int fromMs;
  final int limitMs;
  final int pruneMs;
  final DateTime requirementFrom;
  final DateTime requirementUntil;

  final changed = <String>{};
  final requirements = <String, List<EpgRequirement>>{};

  /// Rows written by [run], for the log line that separates the work from the
  /// message that carried it.
  int get entryCount => _entryCount;
  int _entryCount = 0;

  late final List<String> channelIds = [
    for (final row in db.select('SELECT id FROM channel')) row['id'] as String,
  ];

  /// Whether the guide differs from what is stored, and if so replaces it. The
  /// comparison is on the encoded entries: the stored JSON is what a reader
  /// decodes, so a schedule that decodes the same is the same schedule.
  void applyChannel(String id) {
    final fresh = [
      for (final e in byChannel[id] ?? const <EpgEntry>[])
        if (e.startAt.millisecondsSinceEpoch < limitMs) e,
    ];
    final encoded = [for (final e in fresh) jsonEncode(e.toJson())];
    final held = [
      for (final row in db.select(
        'SELECT json FROM epg_entry WHERE channel_id = ? AND end_at >= ? AND start_at < ? ORDER BY start_at, end_at, id',
        [id, fromMs, limitMs],
      ))
        row['json'] as String,
    ];
    // The entries are decoded here anyway, so the answer startup needs is a free
    // by-product of writing them (see `ScheduleCache.storedRequirements`).
    final needed = requirementsOfEntries(fresh, from: requirementFrom, until: requirementUntil);
    if (needed.isNotEmpty) requirements[id] = needed.values.toList();
    final heldSorted = [...held]..sort();
    final freshSorted = [...encoded]..sort();
    if (_sameList(heldSorted, freshSorted)) return;
    changed.add(id);
    _entryCount += fresh.length;
    db.execute('DELETE FROM epg_entry WHERE channel_id = ? AND end_at >= ?', [id, fromMs]);
    writeEntries(db, id, fresh, encoded);
  }

  /// Writes [fresh] (encoded in [encoded]) for [id], [snapshotWriteBatch] rows per
  /// statement, in the caller's transaction.
  static void writeEntries(Database db, String id, List<EpgEntry> fresh, List<String> encoded) {
    for (var at = 0; at < fresh.length; at += snapshotWriteBatch) {
      final end = at + snapshotWriteBatch > fresh.length ? fresh.length : at + snapshotWriteBatch;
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

  /// The whole snapshot in one transaction: a COMMIT is an fsync, and on a box
  /// whose storage is FUSE forty of them cost more than the rows did.
  void run() {
    db.execute('BEGIN');
    try {
      Diag.track('cache.apply', () {
        for (final id in channelIds) {
          applyChannel(id);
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

  /// Encoded once, stored once: the caller writes this into the meta table.
  String requirementsJsonString() => jsonEncode(requirementsJson());
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
