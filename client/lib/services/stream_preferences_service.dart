// Caching/sync service for the stream (audio/subtitle) selection cascade
// (tiers 2-4 — see AGENTS.md "Client app structure" and issue #3). Mirrors
// SettingsService's shared_preferences persistence pattern: fetches tier 4
// (global admin) once at boot/login, caches the decoded cascade + the
// revision it was fetched at, and polls GET /stream-preferences/meta
// periodically to decide whether to refetch. Tier 2 (the personal profile)
// needs an app_user session and stays empty on a device token.
// Tier 3 (channel admin) is fetched lazily per channel (there's no bulk
// "every channel's config" endpoint) and cached per channel id, invalidated
// wholesale whenever the tenant-wide revision changes.
//
// No network call ever happens from the playback hot path
// (_createController in main.dart) — every getter below reads whatever is
// already in shared_preferences, synchronously. Fetching happens here, off
// that path: refreshAll() at boot/login, the periodic poll, and
// ensureChannelRules() from the channel-load path (already async / already
// doing network I/O — see _loadAndPlayChannel in main.dart) ahead of the
// point where _createController needs the answer.
import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../playhead_api.dart';

class StreamPreferencesService {
  static const _userRulesKey = 'stream_pref_user_rules';
  static const _globalRulesKey = 'stream_pref_global_rules';
  static const _revisionKey = 'stream_pref_revision';
  static const _channelRulesPrefix = 'stream_pref_channel_rules_'; // + channelId
  static const _channelRulesIndexKey = 'stream_pref_channel_rules_index'; // list of cached channel ids

  // Stream preferences change rarely — an admin editing the global/channel
  // config, or the user editing their own profile from another device —
  // not every few seconds like live EPG data. Polling every 5 minutes keeps
  // the staleness window small enough that a change is picked up well
  // within a single viewing session, while staying "minutes, not seconds"
  // (battery/resource-light, per the issue's stated goal) — this is a
  // single lightweight GET (same shape as GET /epg/meta), on a timer, not a
  // meaningful resource cost either way.
  static const pollInterval = Duration(minutes: 5);

  // How long a boot/channel load waits for the backend before using what is
  // cached: with the backend out of reach these calls must not hold playback
  // up (offline first — see AGENTS.md "Offline cache").
  static const requestBudget = Duration(seconds: 3);

  // A channel whose rules could not be fetched is not asked again for this
  // window: rapid zapping through channels must not turn an unreachable
  // backend into one timed-out request per keypress.
  static const failureRetryDelay = Duration(seconds: 10);

  final SharedPreferences _prefs;
  final PlayheadApi _api;
  final Duration budget;
  final Duration failureWindow;
  Timer? _pollTimer;
  final Map<String, Future<StreamRuleCascade>> _channelRequests = {};
  final Map<String, DateTime> _channelFailedAt = {};

  StreamPreferencesService(
    this._prefs,
    this._api, {
    this.budget = requestBudget,
    this.failureWindow = failureRetryDelay,
  });

  static Future<StreamPreferencesService> create(PlayheadApi api) async =>
      StreamPreferencesService(await SharedPreferences.getInstance(), api);

  StreamRuleCascade get userRules => _decode(_prefs.getString(_userRulesKey));
  StreamRuleCascade get globalRules => _decode(_prefs.getString(_globalRulesKey));

  StreamRuleCascade? cachedChannelRules(String channelId) {
    final raw = _prefs.getString('$_channelRulesPrefix$channelId');
    return raw == null ? null : _decode(raw);
  }

  int get cachedRevision => _prefs.getInt(_revisionKey) ?? 0;

  /// True once a refresh ever stored the rules (even an empty set): from then on the
  /// first playback can read the cached copy instead of waiting for the backend.
  bool get hasCachedRules => _prefs.containsKey(_globalRulesKey);

  /// Initial fetch at boot/login: populates the global (tier 4) rules so the
  /// very first playback decision already has a cache to read, without waiting
  /// for the first poll tick. The personal tier (tier 2) needs an app_user
  /// session; a playback client holds a device token, so it stays empty here.
  /// A failure is swallowed: an empty cache resolves to "no preference
  /// configured", which is exactly the pre-cascade behavior (player default
  /// audio, no subtitle) — never something that should block playback.
  Future<void> refreshAll() async {
    try {
      final results = await Future.wait([
        _api.getStreamPreferenceConfig(scopeType: 'global', timeout: budget),
        _api.getStreamPreferencesMeta(timeout: budget),
      ]);
      final globalRules = results[0] as StreamRuleCascade;
      final meta = results[1] as StreamPreferencesMeta;
      await _prefs.setString(_globalRulesKey, _encode(globalRules));
      await _prefs.setInt(_revisionKey, meta.revision);
    } catch (_) {
      // Keep whatever was cached before (or the empty default) — see doc
      // comment above.
    }
  }

  /// Starts the periodic /meta poll. Call once, after an initial
  /// [refreshAll], for the life of the app.
  void startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) => _pollIfStale());
  }

  void dispose() {
    _pollTimer?.cancel();
    _channelRequests.clear();
    _channelFailedAt.clear();
  }

  Future<void> _pollIfStale() async {
    try {
      final meta = await _api.getStreamPreferencesMeta(timeout: budget);
      if (meta.revision == cachedRevision) return; // nothing changed since the last fetch
      await refreshAll();
      // The tenant-wide revision covers every tier-3/4 row, not just the
      // one(s) that actually changed (there's no per-channel revision) —
      // clear the whole per-channel cache so a stale channel's config isn't
      // kept indefinitely; ensureChannelRules() below repopulates it lazily,
      // next time that channel is loaded.
      await _clearChannelRulesCache();
    } catch (_) {
      // A background poll failure must not disrupt playback in progress —
      // same "silently retry next tick" reasoning as EPG's rolling-window
      // extension fetch in main.dart.
    }
  }

  /// Ensures tier-3 (channel admin) rules for [channelId] are cached,
  /// fetching them if missing. Called from the channel-load path
  /// (_loadAndPlayChannel in main.dart, itself already awaiting GET /epg +
  /// GET /catalog-items/{id} before playback starts) — never from
  /// _createController itself, which only ever reads [cachedChannelRules]
  /// synchronously.
  Future<StreamRuleCascade> ensureChannelRules(String channelId) async {
    final cached = cachedChannelRules(channelId);
    if (cached != null) return cached;
    // One request per channel at a time: rapid zapping and preload can ask for
    // the same channel's rules while the first request is still in flight.
    final inFlight = _channelRequests[channelId];
    if (inFlight != null) return inFlight;
    final failedAt = _channelFailedAt[channelId];
    if (failedAt != null && DateTime.now().difference(failedAt) < failureWindow) {
      return StreamRuleCascade.empty;
    }
    final request = _fetchChannelRules(channelId);
    _channelRequests[channelId] = request;
    try {
      return await request;
    } finally {
      if (identical(_channelRequests[channelId], request)) {
        _channelRequests.remove(channelId);
      }
    }
  }

  Future<StreamRuleCascade> _fetchChannelRules(String channelId) async {
    // A failed fetch (e.g. this deployment's configured bearer token is a
    // device token, not a session token — see the doc comment on
    // PlayheadApi's stream-preference methods) is cached as an empty
    // cascade too, same as a success: without this, a channel switch on a
    // deployment that can never authenticate this call would retry a
    // doomed network request on every single switch — needless latency on
    // the channel-load path for no benefit (the periodic poll's
    // revision-triggered cache clear, see _pollIfStale, is what eventually
    // retries once the underlying condition might have changed). Only a real
    // answer from the backend is cached this way, never an unreachable one.
    StreamRuleCascade result;
    try {
      result = await _api.getStreamPreferenceConfig(
        scopeType: 'channel',
        scopeId: channelId,
        timeout: budget,
      );
    } on PlayheadHttpException {
      result = StreamRuleCascade.empty;
    } catch (_) {
      // The backend could not be reached (offline/timeout): play with no tier 3
      // rules for now, do NOT cache that in shared preferences, and skip
      // retrying this channel for a short window.
      _channelFailedAt[channelId] = DateTime.now();
      return StreamRuleCascade.empty;
    }
    _channelFailedAt.remove(channelId);
    await _prefs.setString('$_channelRulesPrefix$channelId', _encode(result));
    final index = _prefs.getStringList(_channelRulesIndexKey) ?? const [];
    if (!index.contains(channelId)) {
      await _prefs.setStringList(_channelRulesIndexKey, [...index, channelId]);
    }
    return result;
  }

  Future<void> _clearChannelRulesCache() async {
    _channelFailedAt.clear();
    final index = _prefs.getStringList(_channelRulesIndexKey) ?? const [];
    for (final channelId in index) {
      await _prefs.remove('$_channelRulesPrefix$channelId');
    }
    await _prefs.remove(_channelRulesIndexKey);
  }

  StreamRuleCascade _decode(String? raw) {
    if (raw == null) return StreamRuleCascade.empty;
    try {
      return StreamRuleCascade.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return StreamRuleCascade.empty;
    }
  }

  String _encode(StreamRuleCascade cascade) => jsonEncode({
        'steps': [
          for (final step in cascade.steps)
            {
              'audio_language': step.audioLanguage,
              'subtitle_language': step.subtitleLanguage,
              'title_blocklist': step.titleBlocklist,
              'title_allowlist': step.titleAllowlist,
            },
        ],
      });
}
