// The one shared set of offline-cache objects for the running app: the backend
// client, the on-disk schedule cache, the art cache and the background syncer.
// The player, the mosaic, the guide and Settings all reach the same instance
// (there is no shared-state package in this app, see AGENTS.md), created on
// first use and kept for the life of the process.
import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../main.dart' show AppConfig, jellyfinImageUrl;
import '../playhead_api.dart';
import '../plugin/channel_filter.dart';
import '../services/settings_service.dart';
import 'art_cache.dart';
import '../services/perf_trace.dart';
import '../log/diag.dart';
import 'schedule_cache.dart';
import 'schedule_sync.dart';

class OfflineRuntime {
  final PlayheadApi api;
  final ScheduleCache cache;
  final ArtCache art;
  final ScheduleSyncer syncer;
  final SettingsService settings;

  /// Which channels this device can play, as of the last [refreshAvailability].
  ///
  /// Filtering the channel list is synchronous (it happens inside the cache-change
  /// callback too), so the answer is computed here and held, never looked up on
  /// the path that reads it.
  PluginAvailability availability = PluginAvailability.allUsable;

  OfflineRuntime._(this.api, this.cache, this.art, this.syncer, this.settings);

  static OfflineRuntime? _current;
  static Future<OfflineRuntime>? _opening;
  static String? _currentKey;

  /// The runtime if it was already opened, else null (Settings may be reached
  /// before any channel was loaded).
  static OfflineRuntime? get current => _current;

  /// The shared runtime, created (and its background sync started) on the
  /// first call. A changed backend address, token or cache location builds a
  /// new one.
  static Future<OfflineRuntime> ensure() async {
    final key = '${AppConfig.playheadBaseUrl}|${AppConfig.playheadDeviceToken}|${AppConfig.cacheDirOverride}|${AppConfig.cacheSyncInterval}';
    if (_current != null && _currentKey == key) return _current!;
    if (_opening != null && _currentKey == key) return _opening!;
    reset();
    _currentKey = key;
    final opening = _open();
    _opening = opening;
    try {
      return _current = await opening;
    } finally {
      if (identical(_opening, opening)) _opening = null;
    }
  }

  static Future<OfflineRuntime> _open() async {
    // Boot phases, because the whole open blocks the isolate that draws: the
    // heartbeat of a cold start shows one 1.7 s gap here, and a mark after each
    // step says which one it was.
    BootTrace.mark('runtime:start');
    final settings = await SettingsService.create();
    BootTrace.mark('runtime:settings');
    final override = AppConfig.cacheDirOverride;
    final Directory dataDir;
    final Directory artDir;
    if (override != null) {
      dataDir = Directory('$override/data');
      artDir = Directory('$override/art');
    } else {
      // The schedule must survive; the OS may reclaim the art folder.
      // Two platform round trips, independent of each other: asked together.
      final (support, cache) = await (getApplicationSupportDirectory(), getApplicationCacheDirectory()).wait;
      dataDir = Directory('${support.path}/schedule_cache');
      artDir = Directory('${cache.path}/art');
    }
    // One file per backend address: pointing the app at another backend never
    // shows (or wipes) the schedule of the first.
    BootTrace.mark('runtime:dirs');
    final fileKey = ArtCache.keyFor(AppConfig.playheadBaseUrl).substring(0, 12);
    final cache = Diag.track(
      'cache.open',
      () => ScheduleCache.open('${dataDir.path}/schedule_$fileKey.db', clientLimit: settings.cacheWindowLimit),
    );
    BootTrace.mark('runtime:cache_open');
    final art = ArtCache(dir: artDir);
    final token = AppConfig.playheadDeviceToken;
    final api = PlayheadApi(baseUrl: AppConfig.playheadBaseUrl, deviceToken: token.isEmpty ? null : token);
    final syncer = ScheduleSyncer(
      api: api,
      cache: cache,
      interval: AppConfig.cacheSyncInterval,
      art: art,
      artUrlOf: (itemId, tag) => jellyfinImageUrl(itemId, tag),
    );
    BootTrace.mark('runtime:art');
    syncer.start();
    BootTrace.mark('runtime:syncer_started');
    // Plugins live beside the schedule: they survive a cache clear (uninstalling
    // one is an explicit action) and are per-backend like everything else, since
    // an artifact is fetched from the backend that mirrors the registry.
    final runtime = OfflineRuntime._(api, cache, art, syncer, settings);
    // Bounded: deciding "no build for this device" is the only step that needs the
    // backend, and a backend that is down must not hold up the first picture. A
    // plugin that is simply not installed is answered from the disk.
    await runtime
        .refreshAvailability()
        .timeout(const Duration(seconds: 5), onTimeout: () {});
    BootTrace.mark('runtime:availability');
    return runtime;
  }

  /// Stops the syncer and closes the cache file (a test starting a new app
  /// configuration; the app itself keeps the runtime until the process ends).
  static void reset() {
    final runtime = _current;
    _current = null;
    _opening = null;
    _currentKey = null;
    if (runtime != null) {
      runtime.syncer.stop();
      runtime.cache.close();
      runtime.art.close();
    }
  }

  /// Recomputes which channels this device can play. Called when what is
  /// installed changes (Settings) and after a sync that may have brought new
  /// requirements.
  Future<void> refreshAvailability() async {
    availability = await PluginAvailability.compute(cache, cache.channels(), api);
  }

  /// Applies a new cache window limit (Settings): the cached window follows it
  /// at once for reads, and a refresh brings in what a larger one now allows.
  Future<void> applyWindowLimit(Duration limit) async {
    cache.clientLimit = limit;
    unawaited(syncer.syncNow());
  }

  /// Empties the schedule and the art cache (the explicit "clear cache" user
  /// action) and refills them from the backend when it is reachable.
  Future<void> clearCache() async {
    cache.clear();
    await art.clear();
    unawaited(syncer.syncNow());
  }
}
