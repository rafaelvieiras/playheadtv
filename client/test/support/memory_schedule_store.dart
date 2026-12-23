// A ScheduleCache implementation with no disk, no SQLite and no FFI: the same
// contract as the native store, kept in memory, so the domain (sync, apply,
// guide reads) is tested against a second implementation of the port.
//
// The apply follows the same rules as the native one (replace window / replace
// range / append, then prune) and keeps the same bookkeeping (channel sync
// state, requirements, meta), so a sync run against this store leaves the same
// state a sync run against SQLite does.
import 'dart:async';

import 'package:client/cache/schedule_cache.dart';
import 'package:client/cache/snapshot_apply.dart';
import 'package:client/playhead_api.dart';
import 'package:client/plugin/requirements.dart';

class MemoryScheduleStore implements ScheduleCache {
  MemoryScheduleStore({this.clientLimit = defaultClientWindowLimit, DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  @override
  Duration clientLimit;
  final _changes = StreamController<CacheChange>.broadcast();
  final _meta = <String, String>{};
  final _sync = <String, ChannelSyncState>{};
  final _requirements = <String, List<EpgRequirement>>{};
  final _channels = <PlayheadChannel>[];
  final _entries = <String, Map<String, EpgEntry>>{};

  @override
  DateTime now() => _clock();

  @override
  Stream<CacheChange> get changes => _changes.stream;

  @override
  void close() => unawaited(_changes.close());

  @override
  String? get etag => _meta['limit_ms'] == '${clientLimit.inMilliseconds}' ? _meta['etag'] : null;

  @override
  int? get revision => int.tryParse(_meta['revision'] ?? '');

  @override
  DateTime? get lastSyncAt {
    final ms = int.tryParse(_meta['last_sync_at'] ?? '');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  @override
  Duration? get backendWindow {
    final ms = int.tryParse(_meta['backend_window_ms'] ?? '');
    return ms == null ? null : Duration(milliseconds: ms);
  }

  @override
  Duration get window => effectiveWindow(backendWindow: backendWindow, clientLimit: clientLimit);

  @override
  DateTime get horizonEnd => _clock().toUtc().add(window);

  @override
  Map<String, List<EpgRequirement>> storedRequirements() => {
        for (final e in _requirements.entries) e.key: List.unmodifiable(e.value),
      };

  @override
  void setBackendWindow(Duration? window) {
    if (window != null) _meta['backend_window_ms'] = '${window.inMilliseconds}';
  }

  @override
  void markSynced({String? etag, int? revision}) {
    if (etag != null) {
      _meta['etag'] = etag;
      _meta['limit_ms'] = '${clientLimit.inMilliseconds}';
    }
    if (revision != null) _meta['revision'] = '$revision';
    _meta['last_sync_at'] = '${_clock().toUtc().millisecondsSinceEpoch}';
  }

  @override
  List<PlayheadChannel> channels() => List.unmodifiable(_channels);

  @override
  bool replaceChannels(List<PlayheadChannel> channels) {
    final same = channels.length == _channels.length &&
        [
          for (var i = 0; i < channels.length; i++) channels[i].toJson().toString() == _channels[i].toJson().toString(),
        ].every((s) => s);
    if (same) return false;
    _channels
      ..clear()
      ..addAll(channels);
    final live = {for (final c in channels) c.id};
    _entries.removeWhere((id, _) => !live.contains(id));
    _sync.removeWhere((id, _) => !live.contains(id));
    _emit(const CacheChange({}, channelsChanged: true));
    return true;
  }

  List<EpgEntry> _sorted(String channelId) {
    final rows = [...?_entries[channelId]?.values];
    rows.sort((a, b) {
      final byStart = a.startAt.compareTo(b.startAt);
      return byStart != 0 ? byStart : a.endAt.compareTo(b.endAt);
    });
    return rows;
  }

  @override
  List<EpgEntry> entries(String channelId, DateTime start, DateTime end) {
    final limit = horizonEnd;
    final cappedEnd = end.isAfter(limit) ? limit : end;
    return [
      for (final e in _sorted(channelId))
        if (e.endAt.isAfter(start) && e.startAt.isBefore(cappedEnd)) e,
    ];
  }

  @override
  List<EpgEntry> entriesFrom(String channelId, DateTime from) {
    final limit = horizonEnd;
    return [
      for (final e in _sorted(channelId))
        if (!e.startAt.isBefore(from) && e.startAt.isBefore(limit)) e,
    ];
  }

  @override
  List<EpgEntry> allEntries(String channelId) => _sorted(channelId);

  @override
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

  @override
  bool hasProgrammingAfter(String channelId, DateTime t) =>
      _sorted(channelId).any((e) => e.endAt.isAfter(t) && e.startAt.isBefore(horizonEnd));

  @override
  Set<String> applySnapshot(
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
    final store = <String, Map<String, EpgEntry>>{
      for (final e in _entries.entries) e.key: {...e.value},
    };

    void record(String id, List<EpgEntry> fresh) {
      final needed = requirementsOfEntries(fresh, from: now, until: now.add(requirementLookahead));
      if (needed.isNotEmpty) computed[id] = needed.values.toList();
    }

    void put(String id, List<EpgEntry> fresh) {
      final map = store.putIfAbsent(id, () => {});
      for (final e in fresh) {
        map[e.id] = e;
      }
    }

    if (updates == null) {
      for (final id in [...store.keys]) {
        final fresh = freshEntriesOf(byChannel[id], limitMs);
        final held = [
          for (final e in store[id]!.values)
            if (e.endAt.millisecondsSinceEpoch >= fromMs && e.startAt.millisecondsSinceEpoch < limitMs) e,
        ];
        final heldIds = [...held]..sort((a, b) => '${a.id}:${a.toJson()}'.compareTo('${b.id}:${b.toJson()}'));
        final freshIds = [...fresh]..sort((a, b) => '${a.id}:${a.toJson()}'.compareTo('${b.id}:${b.toJson()}'));
        record(id, fresh);
        final same = heldIds.length == freshIds.length &&
            [
              for (var i = 0; i < heldIds.length; i++)
                '${heldIds[i].id}:${heldIds[i].toJson()}' == '${freshIds[i].id}:${freshIds[i].toJson()}',
            ].every((s) => s);
        if (same) continue;
        replaced.add(id);
        changed.add(id);
        final map = store.putIfAbsent(id, () => {});
        map.removeWhere((_, e) => e.endAt.millisecondsSinceEpoch >= fromMs);
        for (final e in fresh) {
          map[e.id] = e;
        }
      }
    } else {
      for (final update in updates) {
        final id = update.channelId;
        final fresh = freshEntriesOf(byChannel[id], limitMs);
        switch (update.mode) {
          case SnapshotApplyMode.replaceWindow:
            final freshSet = {for (final e in fresh) e.id: e};
            replaced.add(id);
            record(id, fresh);
            final map = store.putIfAbsent(id, () => {});
            final before = map.entries
                .where((e) => e.value.endAt.millisecondsSinceEpoch >= fromMs && e.value.startAt.millisecondsSinceEpoch < limitMs)
                .map((e) => '${e.key}:${e.value.toJson()}')
                .toList()
              ..sort();
            final after = freshSet.entries.map((e) => '${e.key}:${e.value.toJson()}').toList()..sort();
            if (before.length == after.length && [for (var i = 0; i < before.length; i++) before[i] == after[i]].every((s) => s)) {
              break;
            }
            changed.add(id);
            map.removeWhere((_, e) => e.endAt.millisecondsSinceEpoch >= fromMs);
            put(id, fresh);
          case SnapshotApplyMode.replaceRange:
            replaced.add(id);
            if (fresh.isEmpty) break;
            changed.add(id);
            final map = store.putIfAbsent(id, () => {});
            map.removeWhere((_, e) =>
                !(e.endAt.millisecondsSinceEpoch <= update.fromMs! || e.startAt.millisecondsSinceEpoch >= update.toMs!));
            put(id, fresh);
            record(id, fresh);
          case SnapshotApplyMode.append:
            appended.add(id);
            if (fresh.isEmpty) break;
            final map = store.putIfAbsent(id, () => {});
            var written = 0;
            for (final e in fresh) {
              if (!map.containsKey(e.id)) {
                map[e.id] = e;
                written++;
              }
            }
            if (written > 0) changed.add(id);
            record(id, fresh);
        }
      }
    }

    // Prune what ended long ago, on every channel (the native store prunes by
    // end_at alone).
    for (final map in store.values) {
      map.removeWhere((_, e) => e.endAt.millisecondsSinceEpoch < pruneMs);
    }
    _entries
      ..clear()
      ..addAll({for (final e in store.entries) e.key: {...e.value}});

    // Requirements: what a replaced channel described is dropped, what was
    // appended is kept unless recomputed, computed values win.
    for (final id in replaced) {
      _requirements.remove(id);
      if (computed.containsKey(id)) _requirements[id] = computed[id]!;
    }
    for (final id in appended) {
      if (computed.containsKey(id)) _requirements[id] = computed[id]!;
    }
    if (changed.isNotEmpty) _emit(CacheChange(changed));
    return changed;
  }

  @override
  Future<Set<String>> applySnapshotInBackground(
    Map<String, List<EpgEntry>> byChannel, {
    required DateTime from,
    List<SnapshotApplyUpdate>? updates,
  }) async =>
      applySnapshot(byChannel, from: from, updates: updates);

  @override
  Map<String, ChannelSyncState> channelSync() => Map.unmodifiable(_sync);

  @override
  Map<String, DateTime> storedEnds() => {
        for (final e in _entries.entries)
          if (e.value.isNotEmpty) e.key: e.value.values.map((x) => x.endAt).reduce((a, b) => a.isAfter(b) ? a : b),
      };

  @override
  void saveChannelSync(Map<String, ChannelSyncState> states) => _sync.addAll(states);

  @override
  void clear() {
    _entries.clear();
    _channels.clear();
    _sync.clear();
    _requirements.clear();
    _meta.clear();
    _emit(const CacheChange({}, channelsChanged: true));
  }

  void _emit(CacheChange change) {
    if (!_changes.isClosed) _changes.add(change);
  }
}
