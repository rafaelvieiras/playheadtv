// The only part of the client that asks the backend for schedule data: it
// keeps the local [ScheduleCache] topped up while everything else (the player,
// the guide, the mosaic) reads from it.
//
// A refresh is cheap when nothing changed: `GET /epg` is sent with the
// `If-None-Match` validator of the copy held, and `304` costs a few hundred
// bytes. Offline tolerance is the window minus the time since the last
// successful refresh, so it runs often (every [interval], 15 minutes by
// default), at startup and, after a failure, again every [retryInterval]
// until it succeeds: that is how a returning connection is noticed on every
// platform, with no platform connectivity plugin.
//
// A failure of any kind (backend down, no network, a rejected or expired
// token) leaves the cache exactly as it is and playback keeps running from it.
// A rejected token is retried on every attempt like any other failure, so as
// soon as the backend accepts the configured credentials again the cache is
// refreshed without ever having been discarded.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../playhead_api.dart';
import 'art_cache.dart';
import '../services/perf_trace.dart';
import 'schedule_cache.dart';
import 'snapshot_apply.dart';
import '../log/diag.dart';
import '../log/log.dart';

enum SyncOutcome {
  /// The backend had a different schedule (or channel list): the cache changed.
  updated,

  /// The backend confirmed the copy held is current.
  unchanged,

  /// The backend could not be reached.
  offline,

  /// The backend answered 401/403: the token is missing, expired or revoked.
  authRejected,

  /// Any other failure (an unexpected status, an unreadable answer).
  failed,
}

class SyncStatus {
  final bool syncing;
  final SyncOutcome? lastOutcome;
  final DateTime? lastAttempt;
  final String? lastError;
  const SyncStatus({this.syncing = false, this.lastOutcome, this.lastAttempt, this.lastError});

  bool get lastSucceeded => lastOutcome == SyncOutcome.updated || lastOutcome == SyncOutcome.unchanged;
}

/// How many posters one refresh may download at most, and how many failures in
/// a row (the media server being down) stop it.
const _maxArtPerRun = 400;
const _maxArtFailuresInARow = 3;

class ScheduleSyncer {
  final PlayheadApi api;
  final ScheduleCache cache;
  final ArtCache? art;

  /// Builds a program poster URL from the media server's item id and tag.
  final String Function(String itemId, String tag)? artUrlOf;
  final Duration interval;
  final Duration retryInterval;

  final status = ValueNotifier<SyncStatus>(const SyncStatus());
  Timer? _timer;
  Future<SyncOutcome>? _inFlight;
  bool _stopped = false;
  Future<void>? _artRun;

  ScheduleSyncer({
    required this.api,
    required this.cache,
    required this.interval,
    this.retryInterval = const Duration(seconds: 30),
    this.art,
    this.artUrlOf,
  });

  /// Refreshes now, then keeps refreshing on its own.
  void start() {
    _stopped = false;
    unawaited(syncNow());
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
  }

  /// Refreshes now (joining a refresh already running) and schedules the
  /// next one. Never throws.
  Future<SyncOutcome> syncNow() {
    final running = _inFlight;
    if (running != null) return running;
    final run = _sync();
    _inFlight = run;
    run.whenComplete(() {
      if (identical(_inFlight, run)) _inFlight = null;
    });
    return run;
  }

  void _scheduleNext(SyncOutcome outcome) {
    if (_stopped) return;
    _timer?.cancel();
    final ok = outcome == SyncOutcome.updated || outcome == SyncOutcome.unchanged;
    final wait = ok ? interval : (retryInterval < interval ? retryInterval : interval);
    _timer = Timer(wait, () => unawaited(syncNow()));
  }

  /// How long the last snapshot took to be written to the cache. It is the part
  /// that runs on this isolate, so it is what a viewer feels as a freeze.
  int _lastApplyMs = 0;

  /// The entries the last apply brought, already decoded. The poster prefetch
  /// needs them, and after an apply the cache's decode is empty: walking the
  /// guide to read them back is a multi-second job on a box, while the entries
  /// are right here in hand.
  List<EpgEntry>? _lastArrivedEntries;

  Future<SyncOutcome> _sync() async {
    status.value = SyncStatus(syncing: true, lastOutcome: status.value.lastOutcome, lastAttempt: status.value.lastAttempt, lastError: status.value.lastError);
    var outcome = SyncOutcome.failed;
    String? error;
    final clock = Stopwatch()..start();
    try {
      outcome = await _refresh();
    } on PlayheadConnectionException catch (e) {
      outcome = SyncOutcome.offline;
      error = '$e';
    } on PlayheadHttpException catch (e) {
      outcome = e.isAuthRejection ? SyncOutcome.authRejected : SyncOutcome.failed;
      error = '$e';
    } catch (e) {
      outcome = SyncOutcome.failed;
      error = '$e';
    }
    switch (outcome) {
      case SyncOutcome.updated:
        Log.info('sync', 'guide refreshed: updated in ${clock.elapsedMilliseconds}ms, storing it took ${_lastApplyMs}ms');
      case SyncOutcome.unchanged:
        Log.debug('sync', 'guide refreshed: unchanged in ${clock.elapsedMilliseconds}ms');
      case SyncOutcome.offline:
        Log.warn('sync', 'backend unreachable after ${clock.elapsedMilliseconds}ms; keeping the cache: $error');
      case SyncOutcome.authRejected:
        Log.error('sync', 'backend rejected the access token; keeping the cache: $error');
      case SyncOutcome.failed:
        Log.error('sync', 'refresh failed after ${clock.elapsedMilliseconds}ms; keeping the cache: $error');
    }
    status.value = SyncStatus(lastOutcome: outcome, lastAttempt: cache.now(), lastError: error);
    _scheduleNext(outcome);
    if (outcome == SyncOutcome.updated) _startArtRun(_lastArrivedEntries);
    if (outcome == SyncOutcome.unchanged) _startArtRun();
    return outcome;
  }

  /// Where the download starts: the top of the previous hour, so the request
  /// (and with it the body and its validator) stays the same for the whole
  /// hour and an unchanged guide answers `304`.
  static DateTime downloadStart(DateTime now) {
    final utc = now.toUtc();
    return DateTime.utc(utc.year, utc.month, utc.day, utc.hour).subtract(const Duration(hours: 1));
  }

  Future<SyncOutcome> _refresh() async {
    _lastArrivedEntries = null;
    // Boot phases: the first sync runs while the app is still drawing its first
    // frames, so a step that blocks here is a freeze a viewer feels. The decode and
    // the write are off the isolate (see getEpgSnapshot and applySnapshotInBackground);
    // these marks say what is left.
    BootTrace.mark('sync:start');
    final meta = await api.getEpgMeta();
    BootTrace.mark('sync:meta');
    final channels = await api.listChannels();
    BootTrace.mark('sync:channels');
    final sortedChannels = [...channels]..sort((a, b) => a.number.compareTo(b.number));
    var changed = false;
    // The window must be in force before the guide is stored (it is the cap).
    cache.setBackendWindow(meta.window);
    if (cache.replaceChannels(sortedChannels)) changed = true;

    // Both ends are absolute and pinned to the hour, so the same range is asked
    // again and again while nothing moves. A range anchored to "now" slides with
    // the clock, and a validator over it never matches.
    final start = downloadStart(cache.now());
    final headEnd = start.add(_mutableHead(meta.freezeMargin));

    // Which channels moved inside the part of the guide an author can still
    // rewrite. One small body, and an untouched channel costs neither a fetch nor
    // a write.
    final changes = await Diag.trackAsync('api.changes', () => api.getEpgChanges(start: start, end: headEnd));
    BootTrace.mark('sync:changes');
    // The window this client keeps, which is also the cap the apply stores to.
    final cap = cache.horizonEnd;
    final stored = _knownSync(cache);
    // A copy that recorded an end past the window was written by a build that
    // recorded the backend horizon without capping it: its rows beyond the
    // window were dropped on the way in while the recorded frontier moved past
    // them, so the guide stopped where the first download ended and never
    // rolled forward. Lower those ends to the last row the channel really holds
    // (the epoch when it holds none): the tail below then brings the missing
    // band back in one request.
    final actualEnds = cache.storedEnds();
    var repaired = false;
    for (final entry in stored.entries.toList()) {
      if (!entry.value.endAt.isAfter(cap)) continue;
      repaired = true;
      stored[entry.key] = ChannelSyncState(
        endAt: actualEnds[entry.key] ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        token: entry.value.token,
      );
    }
    final byChannel = <String, List<EpgEntry>>{};
    final updates = <SnapshotApplyUpdate>[];
    // With nothing stored there is nothing to compare against: one request from
    // the start of the window brings the whole guide, and asking for the mutable
    // part first would be a second request for the same bytes.
    final moved = <String>{
      if (stored.isNotEmpty)
        for (final channel in sortedChannels)
          if ((stored[channel.id]?.token ?? '') != (changes.channels[channel.id] ?? '')) channel.id,
    };
    if (moved.isNotEmpty) {
      final head = await Diag.trackAsync(
        'api.head',
        () => api.getEpgSnapshot(start: start, end: headEnd, channels: moved),
      );
      for (final MapEntry(key: id, value: entries) in (head?.byChannel ?? const <String, List<EpgEntry>>{}).entries) {
        byChannel[id] = entries;
        updates.add(SnapshotApplyUpdate(
          id,
          SnapshotApplyMode.replaceRange,
          fromMs: start.millisecondsSinceEpoch,
          toMs: headEnd.millisecondsSinceEpoch,
        ));
      }
      // A channel whose token moved but that came back with nothing has had its
      // programming removed: the range still has to be cleared.
      for (final id in moved) {
        if (byChannel.containsKey(id)) continue;
        byChannel[id] = const [];
        updates.add(SnapshotApplyUpdate(
          id,
          SnapshotApplyMode.replaceRange,
          fromMs: start.millisecondsSinceEpoch,
          toMs: headEnd.millisecondsSinceEpoch,
        ));
      }
    }

    // Everything after what this client already holds, in one request: new
    // programming is not a correction, so nothing stored is dropped for it.
    // Never from before the head: that range was just fetched (or is unchanged
    // by its own token), and asking for it twice would download the same hours
    // again. It matters on the first refresh after an upgrade, when the stored
    // ends are read from the rows and can sit well inside the head.
    final reached = _frontier(stored, sortedChannels.map((c) => c.id), start);
    // A repaired copy lost rows inside the head range too, and the token that
    // says "this part is unchanged" was recorded by the same broken build: the
    // tail starts at the real end and not at the head.
    final frontier = stored.isNotEmpty && !repaired && reached.isBefore(headEnd) ? headEnd : reached;
    // The backend's horizon is the last materialised end, and it sits past the
    // window this client keeps by the frozen head the backend materials on top
    // of it (now + window + its kept head). A tail asked for up to that horizon
    // was dropped by the apply, which stores nothing starting past the window,
    // while the frontier recorded the horizon and moved past the cap with it:
    // the copy stopped where the first download ended and never rolled forward.
    // The tail and the bookkeeping are capped at the window the cache holds.
    final horizon = changes.horizon.isAfter(cap) ? cap : changes.horizon;
    if (horizon.isAfter(frontier)) {
      final tail = await Diag.trackAsync(
        'api.tail',
        () => api.getEpgSnapshot(start: frontier, end: horizon),
      );
      for (final MapEntry(key: id, value: entries) in (tail?.byChannel ?? const <String, List<EpgEntry>>{}).entries) {
        byChannel[id] = [...?byChannel[id], ...entries];
        if (!updates.any((u) => u.channelId == id)) {
          updates.add(SnapshotApplyUpdate(id, SnapshotApplyMode.append));
        }
      }
    }
    BootTrace.mark('sync:snapshot');

    // Against a backend that predates the enriched /epg, resolve what is missing
    // once, here, so the stored copy is complete.
    final resolved = await _resolveLegacy(byChannel);
    BootTrace.mark('sync:resolved');

    var changedChannels = const <String>{};
    if (resolved.isNotEmpty) {
      final applyWatch = Stopwatch()..start();
      changedChannels = await Diag.trackAsync(
        'cache.apply',
        () => cache.applySnapshotInBackground(resolved, from: start, updates: updates),
      );
      _lastApplyMs = applyWatch.elapsedMilliseconds;
      _lastArrivedEntries = [for (final rows in resolved.values) ...rows];
      PerfTrace.span('sync_apply', applyWatch, count: resolved.length);
    }
    BootTrace.mark('sync:stored');
    // Both of these are writes on this isolate, after the apply already left. A
    // commit is an fsync, and on a box whose flash is slow to flush that can be
    // seconds of a still picture: they get their own span so the freeze line
    // names them instead of pointing at the apply that already finished.
    Diag.track('cache.channel_sync', () {
      _saveChannelSync(stored, sortedChannels.map((c) => c.id), changes, horizon, cap);
    });
    Diag.track('cache.mark_synced', () {
      cache.markSynced(revision: changes.revision ?? meta.revision);
    });
    return changed || changedChannels.isNotEmpty ? SyncOutcome.updated : SyncOutcome.unchanged;
  }

  /// Where each channel's copy ends, whether or not this client has ever recorded
  /// a token for it.
  ///
  /// The tokens live in `channel_sync`, a table this client introduced in 0.10.14,
  /// so a client that upgrades arrives with the whole guide stored and not one
  /// token recorded. Reading the ends from the rows themselves turns that first
  /// refresh into a head refresh instead of downloading the 23 MB it already
  /// holds: with the ends known, the tail starts at the horizon it reached and the
  /// only open question is the part an author can still rewrite. A cache with no
  /// rows yields nothing here, which falls back to the whole window — the right
  /// answer for a client that really has nothing.
  static Map<String, ChannelSyncState> _knownSync(ScheduleCache cache) {
    final recorded = cache.channelSync();
    if (recorded.isNotEmpty) return recorded;
    return {
      for (final MapEntry(key: id, value: endAt) in cache.storedEnds().entries)
        id: ChannelSyncState(endAt: endAt, token: ''),
    };
  }

  /// How much of the guide ahead of [downloadStart] can still be rewritten: the
  /// freeze margin, rounded up to the hour so the range is stable while it is
  /// being asked for, and never less than two hours (a shorter range would leave
  /// a client blind to an edit made an hour ahead).
  static Duration _mutableHead(Duration freezeMargin) {
    final hours = (freezeMargin.inMilliseconds / Duration.millisecondsPerHour).ceil().clamp(2, 24);
    return Duration(hours: hours);
  }

  /// Where the incremental fetch starts: the earliest place any channel's copy
  /// ends, so one request covers the channels that are behind and the ones that
  /// are not simply get rows they already have (which the write ignores).
  static DateTime _frontier(Map<String, ChannelSyncState> stored, Iterable<String> ids, DateTime start) {
    DateTime? earliest;
    for (final id in ids) {
      final endAt = stored[id]?.endAt;
      if (endAt == null) return start;
      if (earliest == null || endAt.isBefore(earliest)) earliest = endAt;
    }
    return earliest ?? start;
  }

  /// What the next refresh will compare against: the token of the mutable window
  /// the backend just reported, and how far this client's copy of each channel
  /// now reaches.
  void _saveChannelSync(
    Map<String, ChannelSyncState> stored,
    Iterable<String> ids,
    EpgChanges changes,
    DateTime horizon,
    DateTime cap,
  ) {
    final next = <String, ChannelSyncState>{};
    for (final id in ids) {
      // The range the backend answered covered everything up to [horizon], so
      // a channel whose own programming stops earlier is known to have nothing
      // between its last entry and the horizon. Recording that is what stops the
      // next refresh from asking again for the same gap. Never past [cap]: the
      // apply keeps nothing beyond the window, so an end recorded past it would
      // skip rows the cache does not hold (and a copy that recorded one recovers
      // here, on the first refresh after the fix).
      final previous = stored[id]?.endAt;
      var endAt = previous != null && previous.isAfter(horizon) ? previous : horizon;
      if (endAt.isAfter(cap)) endAt = cap;
      next[id] = ChannelSyncState(
        endAt: endAt,
        token: changes.channels[id] ?? '',
      );
    }
    cache.saveChannelSync(next);
  }

  Future<Map<String, List<EpgEntry>>> _resolveLegacy(Map<String, List<EpgEntry>> byChannel) async {
    final now = cache.now().toUtc();
    final needs = byChannel.values.any((l) => l.any((e) => e.endAt.isAfter(now) && !e.isResolved));
    if (!needs) return byChannel;
    final out = <String, List<EpgEntry>>{};
    for (final MapEntry(key: channelId, value: list) in byChannel.entries) {
      out[channelId] = await Future.wait(list.map((e) async {
        if (e.isResolved || !e.endAt.isAfter(now)) return e;
        try {
          return await api.resolveCatalog(e);
        } catch (_) {
          return e; // stays unplayable until a later refresh resolves it
        }
      }));
    }
    return out;
  }

  // Poster prefetch runs after the schedule is safely stored and never blocks
  // or fails a refresh.
  void _startArtRun([List<EpgEntry>? arrived]) {
    final art = this.art;
    if (art == null || _artRun != null) return;
    final run = Diag.trackAsync('art.prefetch', () => _prefetchArt(art, arrived: arrived)).catchError((Object _) {});
    _artRun = run;
    run.whenComplete(() => _artRun = null);
  }

  /// Completes when the poster prefetch running now (if any) is done.
  Future<void> get artIdle => _artRun ?? Future.value();

  Future<void> _prefetchArt(ArtCache art, {List<EpgEntry>? arrived}) async {
    final urls = <String>{};
    final now = cache.now().toUtc();
    for (final channel in cache.channels()) {
      final logo = channel.guideArtUrl;
      if (logo != null && logo.isNotEmpty) urls.add(logo);
    }
    // After an apply the rows it wrote are already decoded (they are the ones the
    // sync just fetched); otherwise the decode cache is still warm and reading the
    // guide back costs nothing worth avoiding. The distinction matters: an apply
    // empties that decode, and walking every channel to rebuild it froze a box
    // for six seconds, once per sync, for a few hundred new rows.
    final considered = arrived ??
        [
          for (final channel in cache.channels()) //
            ...cache.entries(channel.id, now, cache.horizonEnd),
        ];
    final builder = artUrlOf;
    if (builder != null) {
      for (final e in considered) {
        final a = e.primaryArt;
        if (a != null) urls.add(builder(a.itemId, a.tag));
      }
    }
    // The watermark images of what is on the guide (a few small files, one
    // per image): downloaded with the backend's credentials, so a channel that
    // is watched offline still draws its watermark.
    final backendUrls = <String>{};
    // The channel logos the guide and the OSD draw in place of the channel
    // name: one small file per channel, so a channel watched offline still
    // shows its logo.
    for (final channel in cache.channels()) {
      final logoImageId = channel.logoImageId;
      if (logoImageId != null && logoImageId.isNotEmpty) backendUrls.add(api.channelLogoUrl(logoImageId));
    }
    for (final e in considered) {
      final w = e.watermark;
      if (w != null) backendUrls.add(api.watermarkImageUrl(w.imageId));
    }
    urls.removeAll(backendUrls);
    var fetched = 0;
    var failures = 0;
    for (final url in [...backendUrls, ...urls]) {
      if (_stopped || fetched >= _maxArtPerRun || failures >= _maxArtFailuresInARow) break;
      if (art.cached(url) != null) continue;
      final headers = backendUrls.contains(url) ? api.authHeaders : const <String, String>{};
      if (await art.fetch(url, headers: headers) == null) {
        failures++;
      } else {
        failures = 0;
        fetched++;
      }
    }
  }
}
