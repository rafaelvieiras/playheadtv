// The client's local, persistent copy of the backend's schedule metadata: the
// channel list and every channel's materialized guide for the next window.
//
// This file is the contract the rest of the client reads and writes through —
// the sync, the EPG grid, the mosaic, channel switching and the plugin
// selector. The native implementation is SQLite (one file, see
// `platform/io/sqlite_schedule_cache.dart` and docs/ARCHITECTURE.md "Client
// offline cache"); another platform provides its own implementation behind
// these same methods.
//
// Everything the client needs to play and to show a program is in a row: the
// entry JSON is the backend's own `GET /epg?group_tail=1` shape (titles,
// source ids, art tags, and for a grouped tail EVERY individual clip), so a
// cold start with the backend down plays from this file alone.
//
// What reads from here: the player's working set, the EPG grid, the mosaic and
// channel switching. What writes: only the background [ScheduleSyncer]. A
// network or auth error never touches the contents; only a schema version bump
// (the store is recreated on open) or [clear] (an explicit user action) does.
import 'dart:async';

import '../playhead_api.dart';
import 'snapshot_apply.dart';

/// Bumped whenever the tables or the stored JSON change shape in a way an old
/// file cannot serve: opening a store of another version recreates it empty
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

/// The schedule store the domain reads and writes. One implementation per
/// platform (SQLite on the native clients, an in-memory fake in tests).
abstract class ScheduleCache {
  /// Stops the change stream and releases the store.
  void close();

  /// Fires after a write that changed something. Not for a refresh that found
  /// the same schedule.
  Stream<CacheChange> get changes;

  DateTime now();

  /// The client-side cap on the window (see [effectiveWindow]); the setting.
  Duration get clientLimit;
  set clientLimit(Duration value);

  // --- meta ---

  /// Validator of the copy held (what `If-None-Match` carries), only valid for
  /// the window it was downloaded under: null when the client limit moved
  /// since, so the next refresh downloads again.
  String? get etag;

  int? get revision;

  /// When the last successful refresh finished (null: never synced).
  DateTime? get lastSyncAt;

  /// The window the backend reported at the last refresh, if it did.
  Duration? get backendWindow;

  /// The window in force: min(backend window, [clientLimit]).
  Duration get window;

  /// Where programming stops being served: now + [window].
  DateTime get horizonEnd;

  /// What the guide in this store needs from the device, per channel, as
  /// recorded when it was written ([applySnapshot]).
  Map<String, List<EpgRequirement>> storedRequirements();

  /// Records the window the backend reported (it is the cap [applySnapshot]
  /// applies, so it is set before the guide is stored). Null (a backend that
  /// reports none) keeps what was known.
  void setBackendWindow(Duration? window);

  /// Records a successful refresh (even a 304: it still proves the copy is
  /// current as of now).
  void markSynced({String? etag, int? revision});

  // --- channels ---

  List<PlayheadChannel> channels();

  /// Replaces the channel list (and drops the guide of a channel that is gone).
  /// True when it differs from what was held.
  bool replaceChannels(List<PlayheadChannel> channels);

  // --- guide ---

  /// The channel's entries overlapping [start, end), ordered by start and
  /// never beyond the window ([horizonEnd]).
  List<EpgEntry> entries(String channelId, DateTime start, DateTime end);

  /// Entries starting at or after [from], up to the window.
  List<EpgEntry> entriesFrom(String channelId, DateTime from);

  /// Every cached entry of the channel, regardless of the window (what the
  /// "loop the last known programming" fallback replays).
  List<EpgEntry> allEntries(String channelId);

  /// The channel's entries overlapping [start, end), ordered by start and end,
  /// reading only what the query matches (the narrow reads that must not parse
  /// a whole channel).
  List<EpgEntry> entriesInRange(String channelId, DateTime start, DateTime end);

  /// Whether anything of the channel is still on air or ahead at [t].
  bool hasProgrammingAfter(String channelId, DateTime t);

  /// Replaces what the channels hold from [from] on with [byChannel] (entries
  /// the window does not reach are not stored) and prunes entries long past.
  /// Returns, and emits, the channels whose guide changed. A channel the
  /// snapshot has no entry for is emptied from [from] on: the backend has
  /// nothing there any more.
  Set<String> applySnapshot(
    Map<String, List<EpgEntry>> byChannel, {
    required DateTime from,
    List<SnapshotApplyUpdate>? updates,
  });

  /// The same apply off the calling thread, which is what a refresh uses.
  Future<Set<String>> applySnapshotInBackground(
    Map<String, List<EpgEntry>> byChannel, {
    required DateTime from,
    List<SnapshotApplyUpdate>? updates,
  });

  /// Where the last refresh left each channel: the end of the guide it stored
  /// (where the next incremental fetch starts) and the token of the window that
  /// can still change, so an untouched channel is neither fetched nor written.
  Map<String, ChannelSyncState> channelSync();

  /// Where each channel's stored copy ends, read from the rows instead of from
  /// [channelSync]. The tokens arrived in 0.10.14, so a client that upgrades has
  /// every row and no recorded end; this is how such a client tells how much of
  /// the guide it already holds without asking the backend for the whole window.
  Map<String, DateTime> storedEnds();

  /// Records what [channelSync] will report next time. One transaction: a partial
  /// record would make the next refresh re-fetch a channel it already holds.
  void saveChannelSync(Map<String, ChannelSyncState> states);

  /// Empties the store (an explicit user action, never done on an error).
  void clear();
}
