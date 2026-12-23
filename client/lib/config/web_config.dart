// The config a browser has instead of a config file: a JSON object stored in
// localStorage (`playheadtv_config`) plus settings passed in the URL query
// (`?playhead_base_url=...&working_set_size=8`). Pure Dart so the coercion and
// precedence are unit-tested without a browser.
//
// The stored object is read like the native config file (same JSON keys, same
// types). URL query values are strings, so known keys are coerced to the type
// the setting expects; unknown query parameters are ignored (tracking
// parameters and unrelated deep links must not pass for settings). A query
// parameter wins over the stored value: it is the more explicit, per-load
// choice.
import 'config_file.dart';

/// localStorage key holding the browser's config JSON (same shape as the
/// native `config.json`).
const webConfigStorageKey = 'playheadtv_config';

/// Keys accepted from the URL query, grouped by the type they coerce to.
const webConfigStringKeys = <String>{
  'jellyfin_url',
  'jellyfin_api_key',
  'playhead_base_url',
  'playhead_device_token',
  'playhead_channel_id',
  'video_engine',
  'update_channel',
  'update_repo',
  'log_level',
};

const webConfigBoolKeys = <String>{
  'start_fullscreen',
  'auto_update',
  'loudness_enabled',
  'video_avsync_audio',
};

const webConfigIntKeys = <String>{
  'working_set_size',
  'preload_lead_seconds',
  'dim_level_percent',
  'epg_sync_interval_minutes',
  'cache_window_limit_hours',
};

const webConfigDoubleKeys = <String>{
  'mosaic_safe_margin_percent',
  'loudness_target_lufs',
  'loudness_max_boost_db',
};

const webConfigListKeys = <String>{'video_decoders'};

/// Every key the URL query may set.
final Set<String> webConfigQueryKeys = <String>{
  ...webConfigStringKeys,
  ...webConfigBoolKeys,
  ...webConfigIntKeys,
  ...webConfigDoubleKeys,
  ...webConfigListKeys,
};

/// Parses the browser config: [storedJson] (localStorage) first, then the
/// query parameters in [query] (a raw location search, with or without `?`).
/// Malformed stored JSON is ignored, like an unreadable config file; malformed
/// query values are skipped rather than stored with the wrong type.
Map<String, Object?> parseWebConfig({String query = '', String? storedJson}) {
  final config = <String, Object?>{};
  if (storedJson != null && storedJson.trim().isNotEmpty) {
    config.addAll(parseConfig(storedJson));
  }
  final raw = query.startsWith('?') ? query.substring(1) : query;
  if (raw.isEmpty) return config;
  final Map<String, String> params;
  try {
    params = Uri.splitQueryString(raw);
  } catch (_) {
    // Malformed percent-encoding (`%E0%A4%A`): ignore the query, never crash.
    return config;
  }
  for (final entry in params.entries) {
    if (!webConfigQueryKeys.contains(entry.key)) continue;
    final value = _coerceQueryValue(entry.key, entry.value);
    if (value != null) config[entry.key] = value;
  }
  return config;
}

Object? _coerceQueryValue(String key, String raw) {
  if (webConfigBoolKeys.contains(key)) return parseBoolText(raw);
  if (webConfigIntKeys.contains(key)) return int.tryParse(raw.trim());
  if (webConfigDoubleKeys.contains(key)) {
    final value = double.tryParse(raw.trim());
    return value == null || value.isNaN || value.isInfinite ? null : value;
  }
  if (webConfigListKeys.contains(key)) {
    final names = [
      for (final part in raw.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
    return names.isEmpty ? null : names;
  }
  // A plain string setting: empty is a valid explicit value (it clears an
  // inherited one, the same way an empty config file string does not).
  return raw;
}
