// A ScheduleCache implementation kept entirely in memory, plus the pure model
// it shares with the IndexedDB store of the web client:
//
//  - [ScheduleModel] holds the data of one store and implements the reads and
//    the snapshot-apply rules. It is forkable (`fork()`), so a store can
//    compute the result of an apply on a copy, persist it, and only then make
//    it the live copy: a failed persistence leaves the previous copy intact.
//  - [MemoryScheduleStore] is the ScheduleCache over one model, emitting the
//    change stream. Tests and the web client's degraded mode (no IndexedDB)
//    use it directly.
//
// No disk, no SQLite, no FFI: the native store lives in
// `platform/io/sqlite_schedule_cache.dart` and follows the same rules.
import 'dart:async';
import 'dart:convert';

import '../playhead_api.dart';
import '../plugin/requirements.dart';
import 'schedule_cache.dart';
import 'snapshot_apply.dart';

/// The rows and meta a snapshot apply wrote or removed, as the final state of
/// each touched row (a row removed and later written back appears once, as a
/// write; a row written and later pruned appears once, as a delete).
class ScheduleApplyDelta {
  const ScheduleApplyDelta({
    required this.changed,
    required this.deletedEntryKeys,
    required this.putEntries,
    required this.requirements,
  });

  /// The channels whose stored guide changed (what listeners are told).
  final Set<String> changed;

  /// `(channelId, entryId)` rows that must not exist after the apply.
  final List<(String, String)> deletedEntryKeys;

  /// `(channelId, entry)` rows that must exist after the apply.
  final List<(String, EpgEntry)> putEntries;

  /// The requirements record after the apply.
  final Map<String, List<EpgRequirement>> requirements;

  bool get hasRowWrites => deletedEntryKeys.isNotEmpty || putEntries.isNotEmpty;
}

/// Encodes a requirements record the way the stores keep it in meta.
String encodeRequirements(Map<String, List<EpgRequirement>> requirements) => jsonEncode({
      for (final entry in requirements.entries) entry.key: [for (final r in entry.value) r.toJson()],
    });

/// Decodes [encodeRequirements]'s output; a record this build cannot read is
/// empty (never a reason to fail a refresh).
Map<String, List<EpgRequirement>> decodeRequirements(String? raw) {
  if (raw == null) return <String, List<EpgRequirement>>{};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return <String, List<EpgRequirement>>{};
    return {
      for (final MapEntry(:key, :value) in decoded.entries)
        if (key is String && value is List)
          key: EpgRequirement.parseList([
            for (final item in value)
              if (item is Map) Map<String, dynamic>.from(item),
          ]),
    };
  } catch (_) {
    return <String, List<EpgRequirement>>{};
  }
}

class _DeltaBuilder {
  final deleted = <(String, String)>{};
  final puts = <(String, String), EpgEntry>{};

  static (String, String) keyOf(String channelId, String entryId) => (channelId, entryId);

  void remove(String channelId, String entryId) {
    final key = keyOf(channelId, entryId);
    puts.remove(key);
    deleted.add(key);
  }

  void put(String channelId, EpgEntry entry) {
    final key = keyOf(channelId, entry.id);
    deleted.remove(key);
    puts[key] = entry;
  }
}

/// The data of one schedule store and the pure rules over it.
class ScheduleModel {
  ScheduleModel({
    DateTime Function()? clock,
    this.clientLimit = defaultClientWindowLimit,
    List<PlayheadChannel>? channels,
    Map<String, Map<String, EpgEntry>>? entries,
    Map<String, ChannelSyncState>? sync,
    Map<String, List<EpgRequirement>>? requirements,
    Map<String, String>? meta,
  })  : _clock = clock ?? DateTime.now,
        _channels = channels ?? <PlayheadChannel>[],
        _entries = entries ?? <String, Map<String, EpgEntry>>{},
        _sync = sync ?? <String, ChannelSyncState>{},
        _requirements = requirements ?? <String, List<EpgRequirement>>{},
        _meta = meta ?? <String, String>{};

  final DateTime Function() _clock;

  /// The client-side cap on the window (see [effectiveWindow]); the setting.
  Duration clientLimit;

  final List<PlayheadChannel> _channels;
  final Map<String, Map<String, EpgEntry>> _entries;
  final Map<String, ChannelSyncState> _sync;
  final Map<String, List<EpgRequirement>> _requirements;
  final Map<String, String> _meta;

  DateTime now() => _clock();

  /// A deep-enough copy: every mutable map is its own instance, so applying to
  /// the copy never changes this model.
  ScheduleModel fork() => ScheduleModel(
        clock: _clock,
        clientLimit: clientLimit,
        channels: List.of(_channels),
        entries: {for (final e in _entries.entries) e.key: Map.of(e.value)},
        sync: Map.of(_sync),
        requirements: {for (final e in _requirements.entries) e.key: List.of(e.value)},
        meta: Map.of(_meta),
      );

  // --- meta ---

  String? metaValue(String key) => _meta[key];

  Iterable<MapEntry<String, String>> get metaEntries => _meta.entries;

  String? get etag => _meta['limit_ms'] == '${clientLimit.inMilliseconds}' ? _meta['etag'] : null;

  int? get revision => int.tryParse(_meta['revision'] ?? '');

  DateTime? get lastSyncAt {
    final ms = int.tryParse(_meta['last_sync_at'] ?? '');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  Duration? get backendWindow {
    final ms = int.tryParse(_meta['backend_window_ms'] ?? '');
    return ms == null ? null : Duration(milliseconds: ms);
  }

  Duration get window => effectiveWindow(backendWindow: backendWindow, clientLimit: clientLimit);

  DateTime get horizonEnd => _clock().toUtc().add(window);

  Map<String, List<EpgRequirement>> storedRequirements() => {
        for (final e in _requirements.entries) e.key: List.unmodifiable(e.value),
      };

  /// Records the backend window; returns the meta key touched (empty for null).
  List<String> setBackendWindow(Duration? window) {
    if (window == null) return const [];
    _meta['backend_window_ms'] = '${window.inMilliseconds}';
    return const ['backend_window_ms'];
  }

  /// Records a successful refresh; returns the meta keys touched.
  List<String> markSynced({String? etag, int? revision}) {
    final touched = <String>[];
    if (etag != null) {
      _meta['etag'] = etag;
      _meta['limit_ms'] = '${clientLimit.inMilliseconds}';
      touched
        ..add('etag')
        ..add('limit_ms');
    }
    if (revision != null) {
      _meta['revision'] = '$revision';
      touched.add('revision');
    }
    _meta['last_sync_at'] = '${_clock().toUtc().millisecondsSinceEpoch}';
    touched.add('last_sync_at');
    return touched;
  }

  // --- channels ---

  List<PlayheadChannel> channels() => List.unmodifiable(_channels);

  /// Replaces the channel list (and drops the guide of a channel that is
  /// gone). True when it differs from what was held.
  bool replaceChannels(List<PlayheadChannel> channels) {
    final encoded = [for (final c in channels) jsonEncode(c.toJson())];
    final held = [for (final c in _channels) jsonEncode(c.toJson())];
    if (_sameList(encoded, held)) return false;
    _channels
      ..clear()
      ..addAll(channels);
    final live = {for (final c in channels) c.id};
    _entries.removeWhere((id, _) => !live.contains(id));
    _sync.removeWhere((id, _) => !live.contains(id));
    return true;
  }

  // --- guide ---

  List<EpgEntry> _sorted(String channelId) {
    final rows = [...?_entries[channelId]?.values];
    rows.sort((a, b) {
      final byStart = a.startAt.compareTo(b.startAt);
      return byStart != 0 ? byStart : a.endAt.compareTo(b.endAt);
    });
    return rows;
  }

  List<EpgEntry> entries(String channelId, DateTime start, DateTime end) {
    final limit = horizonEnd;
    final cappedEnd = end.isAfter(limit) ? limit : end;
    return [
      for (final e in _sorted(channelId))
        if (e.endAt.isAfter(start) && e.startAt.isBefore(cappedEnd)) e,
    ];
  }

  List<EpgEntry> entriesFrom(String channelId, DateTime from) {
    final limit = horizonEnd;
    return [
      for (final e in _sorted(channelId))
        if (!e.startAt.isBefore(from) && e.startAt.isBefore(limit)) e,
    ];
  }

  List<EpgEntry> allEntries(String channelId) => _sorted(channelId);

  List<EpgEntry> entriesInRange(String channelId, DateTime start, DateTime end) {
    final limit = horizonEnd;
    final cappedEnd = end.isAfter(limit) ? limit : end;
    if (!cappedEnd.isAfter(start)) return const [];
    final rows = [
      for (final e in _sorted(channelId))
        if (e.startAt.isBefore(cappedEnd) && e.endAt.isAfter(start)) e,
    ];
    rows.sort((a, b) {
      final byStart = a.startAt.compareTo(b.startAt);
      return byStart != 0 ? byStart : a.endAt.compareTo(b.endAt);
    });
    return rows;
  }

  bool hasProgrammingAfter(String channelId, DateTime t) =>
      _sorted(channelId).any((e) => e.endAt.isAfter(t) && e.startAt.isBefore(horizonEnd));

  Map<String, DateTime> storedEnds() => {
        for (final e in _entries.entries)
          if (e.value.isNotEmpty) e.key: e.value.values.map((x) => x.endAt).reduce((a, b) => a.isAfter(b) ? a : b),
      };

  Map<String, ChannelSyncState> channelSync() => Map.unmodifiable(_sync);

  void saveChannelSync(Map<String, ChannelSyncState> states) => _sync.addAll(states);

  /// Empties the model (an explicit user action).
  void clear() {
    _entries.clear();
    _channels.clear();
    _sync.clear();
    _requirements.clear();
    _meta.clear();
  }

  /// Applies a guide snapshot to this model and returns the net row writes and
  /// the resulting requirements record. Follows the same rules as the native
  /// SQLite apply (`platform/io/sqlite_snapshot_apply.dart`):
  ///
  ///  - no [updates]: for every stored channel, compare what the payload holds
  ///    from `from` on with what is stored and replace it when it differs;
  ///  - [SnapshotApplyMode.replaceWindow]: replace what ends at or after `from`;
  ///  - [SnapshotApplyMode.replaceRange]: replace only the rows overlapping
  ///    `[fromMs, toMs)`;
  ///  - [SnapshotApplyMode.append]: add rows that are not stored yet;
  ///  - then drop every row that ended before the past-retention cutoff.
  ScheduleApplyDelta applySnapshot(
    Map<String, List<EpgEntry>> byChannel, {
    required DateTime from,
    List<SnapshotApplyUpdate>? updates,
  }) {
    final now = _clock().toUtc();
    final fromMs = from.toUtc().millisecondsSinceEpoch;
    final limitMs = horizonEnd.millisecondsSinceEpoch;
    final pruneMs = now.subtract(cachePastRetention).millisecondsSinceEpoch;
    final changed = <String>{};
    final replaced = <String>{};
    final appended = <String>{};
    final computed = <String, List<EpgRequirement>>{};
    final delta = _DeltaBuilder();

    Map<String, EpgEntry> storeOf(String id) => _entries.putIfAbsent(id, () => <String, EpgEntry>{});

    void record(String id, List<EpgEntry> fresh) {
      final needed = requirementsOfEntries(fresh, from: now, until: now.add(requirementLookahead));
      if (needed.isNotEmpty) computed[id] = needed.values.toList();
    }

    List<EpgEntry> freshOf(String id) => freshEntriesOf(byChannel[id], limitMs);

    void writeEntries(String id, List<EpgEntry> fresh) {
      final map = storeOf(id);
      for (final e in fresh) {
        map[e.id] = e;
        delta.put(id, e);
      }
    }

    void replaceWindow(String id) {
      final fresh = freshOf(id);
      final held = [
        for (final e in (_entries[id] ?? const <String, EpgEntry>{}).values)
          if (e.endAt.millisecondsSinceEpoch >= fromMs && e.startAt.millisecondsSinceEpoch < limitMs) jsonEncode(e.toJson()),
      ];
      final freshEncoded = [for (final e in fresh) jsonEncode(e.toJson())];
      record(id, fresh);
      final heldSorted = [...held]..sort();
      final freshSorted = [...freshEncoded]..sort();
      if (_sameList(heldSorted, freshSorted)) return;
      replaced.add(id);
      changed.add(id);
      final map = storeOf(id);
      for (final entry in map.entries.toList()) {
        if (entry.value.endAt.millisecondsSinceEpoch >= fromMs) {
          map.remove(entry.key);
          delta.remove(id, entry.key);
        }
      }
      writeEntries(id, fresh);
    }

    void replaceRange(String id, int rangeFromMs, int rangeToMs) {
      final fresh = freshOf(id);
      replaced.add(id);
      if (fresh.isEmpty) return;
      changed.add(id);
      final map = storeOf(id);
      for (final entry in map.entries.toList()) {
        final e = entry.value;
        if (!(e.endAt.millisecondsSinceEpoch <= rangeFromMs || e.startAt.millisecondsSinceEpoch >= rangeToMs)) {
          map.remove(entry.key);
          delta.remove(id, entry.key);
        }
      }
      writeEntries(id, fresh);
      record(id, fresh);
    }

    void append(String id) {
      final fresh = freshOf(id);
      appended.add(id);
      if (fresh.isEmpty) return;
      final map = storeOf(id);
      var written = 0;
      for (final e in fresh) {
        if (!map.containsKey(e.id)) {
          map[e.id] = e;
          delta.put(id, e);
          written++;
        }
      }
      if (written > 0) changed.add(id);
      record(id, fresh);
    }

    if (updates == null) {
      for (final channel in _channels) {
        replaceWindow(channel.id);
      }
    } else {
      for (final update in updates) {
        final id = update.channelId;
        switch (update.mode) {
          case SnapshotApplyMode.replaceWindow:
            replaceWindow(id);
          case SnapshotApplyMode.replaceRange:
            replaceRange(id, update.fromMs!, update.toMs!);
          case SnapshotApplyMode.append:
            append(id);
        }
      }
    }

    // Prune what ended long ago, on every channel (the native store prunes by
    // end_at alone).
    for (final entry in _entries.entries) {
      final map = entry.value;
      for (final row in map.entries.toList()) {
        if (row.value.endAt.millisecondsSinceEpoch < pruneMs) {
          map.remove(row.key);
          delta.remove(entry.key, row.key);
        }
      }
    }

    // Requirements: what a replaced channel described is dropped, what was
    // appended is kept unless recomputed, computed values win.
    final merged = <String, List<EpgRequirement>>{..._requirements};
    for (final id in replaced) {
      merged.remove(id);
      if (computed.containsKey(id)) merged[id] = computed[id]!;
    }
    for (final id in appended) {
      if (computed.containsKey(id)) merged[id] = computed[id]!;
    }
    _requirements
      ..clear()
      ..addAll(merged);

    final deletedKeys = delta.deleted.toList()..sort((a, b) {
        final byChannel = a.$1.compareTo(b.$1);
        return byChannel != 0 ? byChannel : a.$2.compareTo(b.$2);
      });
    final putEntries = delta.puts.entries.map((e) => (e.key.$1, e.value)).toList()
      ..sort((a, b) {
        final byChannel = a.$1.compareTo(b.$1);
        return byChannel != 0 ? byChannel : a.$2.id.compareTo(b.$2.id);
      });
    return ScheduleApplyDelta(
      changed: changed,
      deletedEntryKeys: deletedKeys,
      putEntries: putEntries,
      requirements: {for (final e in _requirements.entries) e.key: List.of(e.value)},
    );
  }
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// A [ScheduleCache] over a [ScheduleModel], in memory only.
class MemoryScheduleStore implements ScheduleCache {
  MemoryScheduleStore({Duration clientLimit = defaultClientWindowLimit, DateTime Function()? clock})
      : _model = ScheduleModel(clock: clock, clientLimit: clientLimit);

  final ScheduleModel _model;
  final _changes = StreamController<CacheChange>.broadcast();
  bool _closed = false;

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
    if (_closed) return;
    _closed = true;
    unawaited(_changes.close());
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
  void setBackendWindow(Duration? window) => _model.setBackendWindow(window);

  @override
  void markSynced({String? etag, int? revision}) => _model.markSynced(etag: etag, revision: revision);

  @override
  List<PlayheadChannel> channels() => _model.channels();

  @override
  bool replaceChannels(List<PlayheadChannel> channels) {
    final changed = _model.replaceChannels(channels);
    if (changed) _emit(const CacheChange({}, channelsChanged: true));
    return changed;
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
    final delta = _model.applySnapshot(byChannel, from: from, updates: updates);
    if (delta.changed.isNotEmpty) _emit(CacheChange(delta.changed));
    return delta.changed;
  }

  @override
  Future<Set<String>> applySnapshotInBackground(
    Map<String, List<EpgEntry>> byChannel, {
    required DateTime from,
    List<SnapshotApplyUpdate>? updates,
  }) async =>
      applySnapshot(byChannel, from: from, updates: updates);

  @override
  Map<String, ChannelSyncState> channelSync() => _model.channelSync();

  @override
  Map<String, DateTime> storedEnds() => _model.storedEnds();

  @override
  void saveChannelSync(Map<String, ChannelSyncState> states) => _model.saveChannelSync(states);

  @override
  void clear() {
    _model.clear();
    _emit(const CacheChange({}, channelsChanged: true));
  }

  void _emit(CacheChange change) {
    if (!_closed) _changes.add(change);
  }
}
