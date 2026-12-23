// Applying a guide snapshot to the offline store: the shapes a caller hands
// over and the outcome it reads back. The write itself lives in the platform
// implementation (`platform/io/sqlite_snapshot_apply.dart` on the native
// clients): the sync builds the per-channel updates here and never touches the
// database engine.
import '../playhead_api.dart';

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

/// The fresh entries for one channel, bounded by the window end: shared by the
/// platform implementations so the same rows are kept on every store.
List<EpgEntry> freshEntriesOf(List<EpgEntry>? entries, int limitMs) => [
      for (final e in entries ?? const <EpgEntry>[])
        if (e.startAt.millisecondsSinceEpoch < limitMs) e,
    ];
