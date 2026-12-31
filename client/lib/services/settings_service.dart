import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../channel_switch.dart';
import '../clock.dart';
import '../config/connection_settings.dart';
import '../dimmer.dart';
import '../preload_lead.dart';
import '../update/semver.dart';
import '../user_volume.dart';
import '../update/update_notices.dart';
import 'device_identity.dart';
import 'loudness_service.dart';
import 'stream_selection_resolver.dart';

/// The degraded behavior of a channel whose cached schedule ran out.
enum ExhaustedBehavior {
  /// Replay the last known programming, over and over (the default).
  loopLast,

  /// Hold the local slate until a refresh brings a schedule.
  slate,
}

/// Simple local persistence for the client — no code generation, same style
/// as the rest of the project (see playhead_api.dart). Stores: the last
/// watched channel (so boot can skip the mosaic and go straight to the player
/// when there's history), a short history of recent channels, key binding
/// overrides (set from Settings -> "Remap controls"), and tier 1 stream
/// (audio/subtitle) track overrides (set from the player's track selector —
/// see widgets/track_selector_overlay.dart and
/// services/stream_selection_resolver.dart's TierOneOverride). Tier 1 is
/// explicitly client-local only (issue #3's design) — never sent to or
/// stored by the backend, unlike tiers 2-4 (StreamPreferencesService).
class SettingsService implements UpdateNoticeStore {
  static const _dismissedUpdateKey = 'dismissed_update_version';
  static const _changelogShownKey = 'update_changelog_shown_for';
  static const _lastWatchedKey = 'last_watched_channel_id';
  static const _recentChannelsKey = 'recent_channel_ids';
  static const _maxRecentChannels = 6;
  static const _keyBindingPrefix = 'key_binding_'; // + InputAction name
  static const _audioTrackOverridePrefix = 'track_override_audio_'; // + channel id
  static const _subtitleTrackOverridePrefix = 'track_override_subtitle_'; // + channel id
  static const _audioTrackIdentityPrefix = 'track_identity_audio_'; // + channel id
  static const _subtitleTrackIdentityPrefix = 'track_identity_subtitle_'; // + channel id

  static const _exhaustedBehaviorKey = 'cache_exhausted_behavior';
  static const _cacheWindowLimitKey = 'cache_window_limit_hours';
  static const _startFullScreenKey = 'start_fullscreen';
  static const _videoEngineKey = 'video_engine';
  static const _uiScaleKey = 'ui_scale_multiplier';
  /// The key the interface size used before 0.9.1, when the choice was an
  /// absolute factor instead of a multiplier of the automatic one. Read only to
  /// be deleted: keeping it would pin a 4K-sized choice onto a smaller screen.
  static const _legacyUiScaleKey = 'ui_scale_override';
  static const _preloadLeadKey = 'preload_lead_seconds';
  static const _dimLevelKey = 'dim_level_percent';
  static const _transcodeUnsupportedKey = 'transcode_unsupported';
  static const _backgroundPlaybackKey = 'background_playback';
  static const _pictureInPictureKey = 'picture_in_picture';
  static const _dimActiveKey = 'dim_active';
  static const _epgThumbnailKey = 'epg_thumbnail';
  static const _clockAlwaysVisibleKey = 'clock_always_visible';
  static const _clockOpacityKey = 'clock_opacity_percent';
  static const _clockScaleKey = 'clock_scale';
  static const _debugLogKey = 'debug_log_visible';
  static const _osdTimeoutSecondsKey = 'osd_timeout_seconds';
  static const _userVolumeKey = 'user_volume';
  static const _userMutedKey = 'user_muted';
  static const _connectionPrefix = 'connection_'; // + a connection_settings.dart key
  static const _chosenServerUrlKey = 'chosen_server_url';

  /// Choices offered for the cache window limit (hours).
  static const cacheWindowLimitChoicesHours = [6, 12, 24, 48, 72, 168];

  /// Choices offered for the OSD auto-hide timeout (seconds).
  static const osdTimeoutChoicesSeconds = [5, 10, 30];

  final SharedPreferences _prefs;

  /// [isTelevision] is the installation default's only input, and defaults to what
  /// the platform said at boot. A test passes it to ask the other question.
  SettingsService(this._prefs, {bool? isTelevision})
    : _isTelevision = isTelevision ?? DeviceIdentity.isTelevision;

  final bool _isTelevision;

  /// The newest release whose "new version" banner the user dismissed: the
  /// banner is not shown again until a newer release appears.
  @override
  SemVer? get dismissedVersion => SemVer.tryParse(_prefs.getString(_dismissedUpdateKey) ?? '');

  @override
  Future<void> setDismissedVersion(SemVer version) => _prefs.setString(_dismissedUpdateKey, version.toString());

  /// The version whose "updated to X" changelog was already shown.
  @override
  String? get changelogShownFor => _prefs.getString(_changelogShownKey);

  @override
  Future<void> setChangelogShownFor(String version) => _prefs.setString(_changelogShownKey, version);

  /// What a channel does once the cached schedule has run out (offline for
  /// longer than the window): the client's own choice, never a backend one.
  ExhaustedBehavior get exhaustedBehavior {
    final stored = _prefs.getString(_exhaustedBehaviorKey);
    return ExhaustedBehavior.values.firstWhere((b) => b.name == stored, orElse: () => ExhaustedBehavior.loopLast);
  }

  Future<void> setExhaustedBehavior(ExhaustedBehavior behavior) => _prefs.setString(_exhaustedBehaviorKey, behavior.name);

  /// The client's cap on how much programming the cache keeps (the effective
  /// window is the smaller of this and the backend's).
  Duration get cacheWindowLimit => Duration(hours: _prefs.getInt(_cacheWindowLimitKey) ?? 48);

  Future<void> setCacheWindowLimit(Duration limit) => _prefs.setInt(_cacheWindowLimitKey, limit.inHours);

  /// Whether the client opens in full screen (desktop only). The user's saved
  /// choice wins; with none saved, [defaultValue] (the installation's
  /// `PLAYHEADTV_FULLSCREEN` / `start_fullscreen`, itself true when unset).
  bool startFullScreen(bool defaultValue) => _prefs.getBool(_startFullScreenKey) ?? defaultValue;

  /// Whether the guide keeps a thumbnail of the channel on air in a corner (the default), or
  /// uses the whole screen for the grid.
  // Off by default: with the live picture in the guide, every frame the stream
  // produces rasterizes the whole grid again (docs/PERFORMANCE.md).
  bool get epgThumbnail => _prefs.getBool(_epgThumbnailKey) ?? false;

  Future<void> setEpgThumbnail(bool value) => _prefs.setBool(_epgThumbnailKey, value);

  /// How long the player OSD stays up after the last key press. One of
  /// [osdTimeoutChoicesSeconds]; 5 s when never chosen.
  int get osdTimeoutSeconds {
    final stored = _prefs.getInt(_osdTimeoutSecondsKey);
    return stored != null && osdTimeoutChoicesSeconds.contains(stored) ? stored : 5;
  }

  Future<void> setOsdTimeoutSeconds(int seconds) =>
      _prefs.setInt(_osdTimeoutSecondsKey, osdTimeoutChoicesSeconds.contains(seconds) ? seconds : 5);

  /// Whether the player always draws the clock in its top-right corner, even
  /// with the OSD closed (see clock.dart). Off until chosen.
  bool get clockAlwaysVisible => _prefs.getBool(_clockAlwaysVisibleKey) ?? defaultClockAlwaysVisible;

  Future<void> setClockAlwaysVisible(bool value) => _prefs.setBool(_clockAlwaysVisibleKey, value);

  /// The always-on clock's opacity (percent, one of `clockOpacityChoices`).
  int get clockOpacityPct => sanitizeClockOpacityPct(_prefs.getInt(_clockOpacityKey));

  Future<void> setClockOpacityPct(int percent) => _prefs.setInt(_clockOpacityKey, sanitizeClockOpacityPct(percent));

  /// The always-on clock's size, as a factor of the OSD clock's font size (one
  /// of `clockScaleChoices`).
  double get clockScale => sanitizeClockScale(_prefs.getDouble(_clockScaleKey));

  Future<void> setClockScale(double scale) => _prefs.setDouble(_clockScaleKey, sanitizeClockScale(scale));

  Future<void> setStartFullScreen(bool value) => _prefs.setBool(_startFullScreenKey, value);

  /// The video engine the user chose in Settings (`fvp` or `exo`, see
  /// video/video_engine.dart), or null when never chosen. Read once at startup:
  /// a change applies the next time the app starts.
  String? get videoEngine => _prefs.getString(_videoEngineKey);

  Future<void> setVideoEngine(String value) => _prefs.setString(_videoEngineKey, value);

  /// The user's interface-size multiplier (see ui/ui_scale.dart), or null for
  /// Automatic. Relative to the automatic factor, so one choice reads the same
  /// on a television and on a desktop window.
  double? get uiScaleOverride {
    final v = _prefs.getDouble(_uiScaleKey);
    return v != null && v > 0 ? v : null;
  }

  Future<void> setUiScaleOverride(double? value) =>
      value == null ? _prefs.remove(_uiScaleKey) : _prefs.setDouble(_uiScaleKey, value);

  /// Drops the absolute interface-size choice of an older install: the value
  /// means something else now (a factor of its own, not a multiplier), so
  /// carrying it over would draw this screen at that factor's size.
  Future<void> dropLegacyUiScale() async {
    if (_prefs.containsKey(_legacyUiScaleKey)) await _prefs.remove(_legacyUiScaleKey);
  }

  /// The user's saved preload lead in seconds (see preload_lead.dart), or null
  /// when never chosen (the installation default applies).
  /// Leveling choices made in Settings. Null means "not chosen here", and the
  /// config file / dart-define decides (the same precedence the other rows use).
  static const _loudnessEnabledKey = 'loudness_on';
  static const _loudnessTargetKey = 'loudness_target';
  // Named for what it is now: the ceiling of the automatic lift, not a fixed
  // pre-amp. A stored `loudness_preamp` (a fixed lift under the old model) is
  // deliberately not read: as a ceiling it would cap a quiet item short of the
  // target, which is the problem the ceiling replaced.
  static const _loudnessMaxBoostKey = 'loudness_max_boost';

  bool? get loudnessEnabled => _prefs.getBool(_loudnessEnabledKey);
  Future<void> setLoudnessEnabled(bool value) => _prefs.setBool(_loudnessEnabledKey, value);

  // The old default (-18) was chosen next to a fixed +12 dB pre-amp: that pair
  // was the whole loudness policy, so a stored -18 on an install that has never
  // used the new model is the old policy, not a choice. Adopt the new default
  // once (the first write under the new key is the viewer's own choice from then
  // on), otherwise an updating install keeps playing 4 dB under the target it was
  // supposed to have.
  static const _legacyLoudnessTargetLufs = -18.0;

  // Channel change: the delay before the picture changes, how long the banner
  // that announces the change stays after the picture is up, and the corner it
  // sits in. Null means "not chosen here" (the installation default applies).
  static const _channelSwitchDelayKey = 'channel_switch_delay_seconds';
  static const _channelBannerSecondsKey = 'channel_banner_seconds';
  static const _zapConfirmSkipsDelayKey = 'zap_confirm_skips_delay';
  static const _guidePickSkipsDelayKey = 'guide_pick_skips_delay';
  static const _animationsAllowedKey = 'animations_allowed';
  static const _guideScrollAnimationKey = 'guide_scroll_animation';
  static const _fadeChannelChangeKey = 'fade_channel_change';
  static const _channelBannerCornerKey = 'channel_banner_corner';

  int? get channelSwitchDelaySeconds {
    final v = _prefs.getInt(_channelSwitchDelayKey);
    return v == null ? null : sanitizeChannelSwitchDelaySeconds(v);
  }

  Future<void> setChannelSwitchDelaySeconds(int seconds) =>
      _prefs.setInt(_channelSwitchDelayKey, seconds);

  /// Whether Select, pressed while a channel change is still waiting out its
  /// delay, commits it now instead of showing the OSD. On by default: the
  /// viewer who surfs with the channel buttons and then presses Select means
  /// "tune this one".
  bool get zapConfirmSkipsDelay => _prefs.getBool(_zapConfirmSkipsDelayKey) ?? true;

  Future<void> setZapConfirmSkipsDelay(bool value) => _prefs.setBool(_zapConfirmSkipsDelayKey, value);

  /// Whether a channel picked in the guide skips the delay. On by default: a
  /// choice made in a list of programs is a choice, not a surf.
  bool get guidePickSkipsDelay => _prefs.getBool(_guidePickSkipsDelayKey) ?? true;

  Future<void> setGuidePickSkipsDelay(bool value) => _prefs.setBool(_guidePickSkipsDelayKey, value);

  /// The master animation switch. On by default: a viewer who never opens
  /// Settings keeps what the app always did.
  bool get animationsAllowed => _prefs.getBool(_animationsAllowedKey) ?? true;

  Future<void> setAnimationsAllowed(bool value) => _prefs.setBool(_animationsAllowedKey, value);

  /// The viewer's own answer to the guide's glide, or null when they never chose.
  bool? get guideScrollAnimationChosen => _prefs.getBool(_guideScrollAnimationKey);

  /// The guide's glide between two positions (see [AnimationSettings]). Until the
  /// viewer chooses, the installation default applies, and that default is **off on
  /// a television**: on the box a frame costs ~25 ms whether it paints anything or
  /// not, so a 150 ms glide spends four or five of them and does not look any
  /// smoother than a jump (docs/PERFORMANCE.md).
  bool get guideScrollAnimation => guideScrollAnimationChosen ?? !_isTelevision;

  Future<void> setGuideScrollAnimation(bool value) => _prefs.setBool(_guideScrollAnimationKey, value);

  /// Whether a channel change crossfades into the new picture instead of cutting
  /// straight to it. **Off by default**: a cut is what the viewer asked for after
  /// seeing the fade on the box, where 800 ms of two pictures on screen read as a
  /// stutter rather than a transition — the incoming one is already decoding, and
  /// the fade spends that time showing both badly. The fade is still there for
  /// whoever wants it.
  ///
  /// The composition of the picture is not tied to this. It used to be (no
  /// opacity means a platform surface), and the surface stayed behind
  /// `PLAYHEADTV_VIDEO_PLATFORM_VIEW` after it drew the picture as a strip at the
  /// top of the screen under the video layout's `FittedBox`.
  bool get fadeChannelChange => _prefs.getBool(_fadeChannelChangeKey) ?? false;

  Future<void> setFadeChannelChange(bool value) => _prefs.setBool(_fadeChannelChangeKey, value);

  int? get channelBannerSeconds {
    final v = _prefs.getInt(_channelBannerSecondsKey);
    return v == null ? null : sanitizeChannelBannerSeconds(v);
  }

  Future<void> setChannelBannerSeconds(int seconds) => _prefs.setInt(_channelBannerSecondsKey, seconds);

  /// The saved corner of the channel banner, or null when never chosen.
  String? get channelBannerCorner => _prefs.getString(_channelBannerCornerKey);

  Future<void> setChannelBannerCorner(String corner) =>
      _prefs.setString(_channelBannerCornerKey, corner);

  double? get loudnessTargetLufs {
    final stored = _prefs.getDouble(_loudnessTargetKey);
    if (stored == null) return null;
    final neverChoseUnderTheNewModel = _prefs.getDouble(_loudnessMaxBoostKey) == null;
    if (neverChoseUnderTheNewModel && stored == _legacyLoudnessTargetLufs) {
      return loudnessTargetLufsDefault;
    }
    return stored;
  }

  Future<void> setLoudnessTargetLufs(double value) => _prefs.setDouble(_loudnessTargetKey, value);

  double? get loudnessMaxBoostDb => _prefs.getDouble(_loudnessMaxBoostKey);
  Future<void> setLoudnessMaxBoostDb(double value) =>
      _prefs.setDouble(_loudnessMaxBoostKey, value);

  /// Whether the on-screen log is drawn, for a build that carries the log at
  /// all (`--dart-define=PLAYHEADTV_LOG_PEEK=true`). Null until the viewer
  /// toggles it: the caller decides what an untouched install starts as.
  bool? get debugLogVisible => _prefs.getBool(_debugLogKey);

  Future<void> setDebugLogVisible(bool value) => _prefs.setBool(_debugLogKey, value);

  int? get preloadLeadSeconds {
    final v = _prefs.getInt(_preloadLeadKey);
    return v == null ? null : sanitizePreloadLeadSeconds(v);
  }

  Future<void> setPreloadLeadSeconds(int seconds) => _prefs.setInt(_preloadLeadKey, seconds);

  /// The user's saved dim level in percent (see dimmer.dart), or null when never
  /// chosen (the installation default applies).
  int? get dimLevelPercent {
    final v = _prefs.getInt(_dimLevelKey);
    return v == null ? null : sanitizeDimLevelPercent(v);
  }

  Future<void> setDimLevelPercent(int percent) => _prefs.setInt(_dimLevelKey, sanitizeDimLevelPercent(percent));

  /// Whether the viewer left the dimmer on (see dimmer.dart), or null when they
  /// never touched it: the app starts undimmed in that case.
  bool? get dimActive => _prefs.getBool(_dimActiveKey);

  Future<void> setDimActive(bool active) => _prefs.setBool(_dimActiveKey, active);

  /// Per-device choice for media-server transcode fallback, only honoured
  /// when the source's admin enabled the user choice. Default on: an admin who
  /// allows fallback expects it to work until the viewer opts out.
  bool get transcodeUnsupported => _prefs.getBool(_transcodeUnsupportedKey) ?? true;
  Future<void> setTranscodeUnsupported(bool enabled) => _prefs.setBool(_transcodeUnsupportedKey, enabled);

  /// The viewer's own output volume (`0..1`) and mute switch, composed on top
  /// of the player's gain. Full volume and unmuted until the viewer says
  /// otherwise.
  double get userVolume => sanitizeUserVolume(_prefs.getDouble(_userVolumeKey));
  Future<void> setUserVolume(double value) =>
      _prefs.setDouble(_userVolumeKey, sanitizeUserVolume(value));

  bool get userMuted => _prefs.getBool(_userMutedKey) ?? false;
  Future<void> setUserMuted(bool muted) => _prefs.setBool(_userMutedKey, muted);

  UserVolumeState get userVolumeState =>
      UserVolumeState(volume: userVolume, muted: userMuted);

  // One write chain so a slider drag and a mute toggle cannot land out of
  // order (leaving one half of the pair stale on disk).
  Future<void> _volumeSave = Future<void>.value();

  Future<void> saveUserVolume(UserVolumeState state) {
    _volumeSave = _volumeSave
        .then((_) async {
          await setUserVolume(state.volume);
          await setUserMuted(state.muted);
        })
        .catchError((Object _) {});
    return _volumeSave;
  }
  /// Whether the web player keeps playing while the browser tab is hidden.
  /// On by default; only the browser reads it.
  bool get backgroundPlaybackEnabled => _prefs.getBool(_backgroundPlaybackKey) ?? true;
  Future<void> setBackgroundPlaybackEnabled(bool value) =>
      _prefs.setBool(_backgroundPlaybackKey, value);
  /// Whether the web player may enter Picture-in-Picture (including Chrome's
  /// automatic PiP when the user switches tabs). On by default.
  bool get pictureInPictureEnabled => _prefs.getBool(_pictureInPictureKey) ?? true;
  Future<void> setPictureInPictureEnabled(bool value) =>
      _prefs.setBool(_pictureInPictureKey, value);

  /// The connection settings typed into the setup screen (empty until then).
  /// They rank below the config file and a build's --dart-define.
  ConnectionSettings get connection => ConnectionSettings.fromStored({
        for (final key in [jellyfinUrlKey, jellyfinApiKeyKey, playheadBaseUrlKey, playheadDeviceTokenKey])
          key: _prefs.getString('$_connectionPrefix$key'),
      });

  /// The Playhead TV backend URL the user picked on first run (typed on the
  /// server-URL screen). Persisted even while the connection is still
  /// incomplete, so the next boot goes straight to pairing instead of asking
  /// for a URL again. Empty when the user never picked one.
  String get chosenServerUrl => _prefs.getString(_chosenServerUrlKey) ?? '';

  Future<void> setChosenServerUrl(String value) =>
      value.isEmpty ? _prefs.remove(_chosenServerUrlKey) : _prefs.setString(_chosenServerUrlKey, value);

  Future<void> setConnection(ConnectionSettings value) async {
    for (final e in value.toStored().entries) {
      if (e.value.isEmpty) {
        await _prefs.remove('$_connectionPrefix${e.key}');
      } else {
        await _prefs.setString('$_connectionPrefix${e.key}', e.value);
      }
    }
  }

  static Future<SettingsService> create({bool? isTelevision}) async {
    final settings = SettingsService(
      await SharedPreferences.getInstance(),
      isTelevision: isTelevision,
    );
    // Cheap, idempotent, and the only way an install upgraded across 0.9.1 does
    // not carry an absolute interface size into the relative model.
    await settings.dropLegacyUiScale();
    return settings;
  }

  /// How long one round trip to the preference store takes right now, in ms.
  ///
  /// The first call at startup is expensive (367 ms measured on the box) and the
  /// question is *why*: a slow store, or an engine that is not answering platform
  /// channels yet during boot. Asking again after the first frame separates the two
  /// — if this returns a few milliseconds, the cost was the startup, not the store.
  Future<int> timeStoreRoundTrip() async {
    final clock = Stopwatch()..start();
    try {
      await _prefs.reload();
    } catch (_) {
      // A store that cannot reload still answers the question with its timing.
    }
    return clock.elapsedMilliseconds;
  }

  String? get lastWatchedChannelId => _prefs.getString(_lastWatchedKey);

  List<String> get recentChannelIds => _prefs.getStringList(_recentChannelsKey) ?? const [];

  /// Called whenever the player successfully tunes a channel (boot or
  /// switch). Updates the last watched channel and the MRU history (no
  /// duplicates, most recent first, truncated at _maxRecentChannels).
  Future<void> recordWatched(String channelId) async {
    await _prefs.setString(_lastWatchedKey, channelId);
    final updated = [channelId, ...recentChannelIds.where((id) => id != channelId)];
    if (updated.length > _maxRecentChannels) {
      updated.removeRange(_maxRecentChannels, updated.length);
    }
    await _prefs.setStringList(_recentChannelsKey, updated);
  }

  /// keyId (LogicalKeyboardKey.keyId) saved for the InputAction named
  /// `actionName`, or null if it was never remapped (uses the default).
  int? getKeyBindingKeyId(String actionName) => _prefs.getInt('$_keyBindingPrefix$actionName');

  Future<void> setKeyBinding(String actionName, int keyId) =>
      _prefs.setInt('$_keyBindingPrefix$actionName', keyId);

  /// Removes every known key binding override (Settings: "Restore
  /// defaults"). `actionNames` is the list of names of every InputAction —
  /// passed by the caller so this service doesn't need to know the enum
  /// (avoids a circular import with input_action.dart).
  Future<void> clearKeyBindings(Iterable<String> actionNames) async {
    for (final name in actionNames) {
      await _prefs.remove('$_keyBindingPrefix$name');
    }
  }

  /// Tier 1 audio track override for `channelId`: the list position the user
  /// picked (track selector or the `cycleAudioTrack` accelerator) for what's
  /// currently showing on that channel, plus the [getAudioTrackIdentity] that
  /// validates it. Null means "never overridden here" — falls through to
  /// tiers 2-4 (see StreamSelectionResolver.resolve). The stored identity is
  /// what keeps that position from being applied to another item's track.
  int? getAudioTrackOverride(String channelId) => _prefs.getInt('$_audioTrackOverridePrefix$channelId');

  /// The identity of the audio track the user picked for `channelId`, when the
  /// override was saved with one. StreamSelectionResolver validates the stored
  /// position against the current item's metadata with it.
  TrackIdentity? getAudioTrackIdentity(String channelId) =>
      TrackIdentity.decode(_prefs.getString('$_audioTrackIdentityPrefix$channelId'));

  Future<void> setAudioTrackOverride(
    String channelId,
    int trackIndex, {
    TrackIdentity? identity,
  }) async {
    await _prefs.setInt('$_audioTrackOverridePrefix$channelId', trackIndex);
    await _writeIdentity('$_audioTrackIdentityPrefix$channelId', identity);
  }

  /// Tier 1 subtitle track override for `channelId`: the literal index into
  /// the track list, or `-1` for the picker's explicit "None" choice
  /// (disables subtitles, distinct from null — "never overridden", which
  /// falls through to tiers 2-4).
  int? getSubtitleTrackOverride(String channelId) => _prefs.getInt('$_subtitleTrackOverridePrefix$channelId');

  TrackIdentity? getSubtitleTrackIdentity(String channelId) =>
      TrackIdentity.decode(_prefs.getString('$_subtitleTrackIdentityPrefix$channelId'));

  Future<void> setSubtitleTrackOverride(
    String channelId,
    int trackIndex, {
    TrackIdentity? identity,
  }) async {
    await _prefs.setInt('$_subtitleTrackOverridePrefix$channelId', trackIndex);
    await _writeIdentity('$_subtitleTrackIdentityPrefix$channelId', identity);
  }

  Future<void> _writeIdentity(String key, TrackIdentity? identity) async {
    if (identity == null || identity.isEmpty) {
      await _prefs.remove(key);
    } else {
      await _prefs.setString(key, identity.encode());
    }
  }
}

/// Whether any loaded source allows this device to choose transcode fallback.
/// Updated from the guide; the Settings row is shown only when true.
final ValueNotifier<bool> transcodeChoiceAvailable = ValueNotifier<bool>(false);
