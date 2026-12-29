// Pure resolution logic for the stream (audio/subtitle) selection cascade
// (issue #3 / AGENTS.md "Client app structure"). Deliberately decoupled from
// fvp's VideoPlayerController/MediaInfo types (TrackCandidate below is the
// only input shape) so this can be unit-tested without a real player, and
// from StreamPreferencesService (this takes already-resolved cascades, not
// the cache) so it stays a small, side-effect-free function of its inputs.
import 'dart:convert';

import '../playhead_api.dart';

/// A candidate audio or subtitle track, reduced to just what the cascade
/// needs to match against. `index` is the position in the same list
/// fvp's `VideoPlayerController.getMediaInfo()` returned it from
/// (`info.audio[index]`/`info.subtitle[index]`) — the same indices
/// `setAudioTracks`/`setSubtitleTracks` expect (see
/// client/lib/widgets/debug_overlay.dart for how `info.audio` is read
/// elsewhere, and client/lib/main.dart's `_createController`, the call
/// site that applies the result of `resolve` below).
class TrackCandidate {
  final int index;
  // Lowercased ffmpeg-style "language" metadata tag, e.g. "por", "eng"; null
  // when the track carries no language metadata at all.
  final String? language;
  // Raw (not lowercased) "title" metadata tag, e.g. "Director's Commentary";
  // null when absent.
  final String? title;
  // Media-server display label, codec and channel layout, when the track came
  // from canonical item metadata. They complete the identity a tier 1 override
  // is matched against (see TrackIdentity).
  final String? displayTitle;
  final String? codec;
  final int? channels;
  final int? streamIndex;

  const TrackCandidate({
    required this.index,
    this.language,
    this.title,
    this.displayTitle,
    this.codec,
    this.channels,
    this.streamIndex,
  });
}

/// The identity of a chosen track, persisted with a tier 1 override so a raw
/// list position is never applied to a different item's track. A stored
/// override is honoured only when the current item still has a track with this
/// metadata; otherwise it falls through to the tiers 2-4 cascade.
class TrackIdentity {
  final String? language;
  final String? title;
  final String? displayTitle;
  final String? codec;
  final int? channels;

  const TrackIdentity({
    this.language,
    this.title,
    this.displayTitle,
    this.codec,
    this.channels,
  });

  factory TrackIdentity.fromCandidate(TrackCandidate track) => TrackIdentity(
        language: _clean(track.language)?.toLowerCase(),
        title: _clean(track.title),
        displayTitle: _clean(track.displayTitle),
        codec: _clean(track.codec)?.toLowerCase(),
        channels: track.channels,
      );

  Map<String, dynamic> toJson() => {
        if (language != null) 'language': language,
        if (title != null) 'title': title,
        if (displayTitle != null) 'displayTitle': displayTitle,
        if (codec != null) 'codec': codec,
        if (channels != null) 'channels': channels,
      };

  factory TrackIdentity.fromJson(Map<String, dynamic> json) => TrackIdentity(
        language: _clean(json['language'] as String?),
        title: _clean(json['title'] as String?),
        displayTitle: _clean(json['displayTitle'] as String?),
        codec: _clean(json['codec'] as String?),
        channels: json['channels'] is num
            ? (json['channels'] as num).toInt()
            : null,
      );

  String encode() => jsonEncode(toJson());

  static TrackIdentity? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map) return null;
      return TrackIdentity.fromJson(Map<String, dynamic>.from(data));
    } catch (_) {
      return null;
    }
  }

  bool get isEmpty =>
      language == null &&
      title == null &&
      displayTitle == null &&
      codec == null &&
      channels == null;

  /// Whether [track] is the same kind of track as the one this identity was
  /// recorded for. Every field the identity carries must match; fields it did
  /// not record (absent metadata) are wildcards.
  bool matches(TrackCandidate track) {
    if (isEmpty) return false;
    if (language != null && _clean(track.language)?.toLowerCase() != language) {
      return false;
    }
    if (title != null && _clean(track.title) != title) return false;
    if (codec != null && _clean(track.codec)?.toLowerCase() != codec) {
      return false;
    }
    if (channels != null && track.channels != channels) return false;
    if (language == null &&
        title == null &&
        codec == null &&
        channels == null &&
        displayTitle != null) {
      return _clean(track.displayTitle) == displayTitle;
    }
    return true;
  }
}

String? _clean(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

/// The resolved selection to apply via
/// `controller.setAudioTracks`/`setSubtitleTracks`. `audioTracks == null`
/// means "no cascade step matched anything — leave the player's own default
/// alone" (never force a call); `subtitleTracks` is never null: an empty
/// list is an explicit "no subtitle", matching the behavior
/// `_createController` already had before this cascade existed
/// (`setSubtitleTracks([])`, unconditionally, to defeat fvp/libmdk's
/// default-enabled first MKV subtitle track).
class StreamSelection {
  final List<int>? audioTracks;
  final List<int> subtitleTracks;

  const StreamSelection({this.audioTracks, this.subtitleTracks = const []});

  static const none = StreamSelection(audioTracks: null, subtitleTracks: []);
}

/// Tier 1 (client-local item/channel override — see AGENTS.md "6-button
/// baseline" and widgets/track_selector_overlay.dart): the user's own
/// in-the-moment choice for the channel currently on screen, persisted by
/// SettingsService keyed by channel id (client-local only, per issue #3's
/// design — never sent to or stored by the backend, unlike tiers 2-4).
///
/// Unlike tiers 2-4 (which match by language/title metadata against a
/// cascade authored ahead of time), tier 1 remembers the track the viewer
/// picked from THIS item's list: its list position plus a [TrackIdentity]
/// (language/title/codec/channels, recorded by the player from the same list).
/// The resolver accepts the position only when the current item still has a
/// track matching that identity; a raw index alone is never applied to another
/// item's track.
///
/// `audioIndex`/`subtitleIndex` are independent: an override on one axis
/// doesn't force the other to fall back to "none" — see `resolve` below for
/// why a tier 1 override is deliberately NOT atomic across both axes the way
/// a tiers 2-4 cascade step is.
class TierOneOverride {
  final int? audioIndex;
  final int? subtitleIndex; // -1 == the picker's explicit "no subtitle" choice
  final TrackIdentity? audioIdentity;
  final TrackIdentity? subtitleIdentity;

  const TierOneOverride({
    this.audioIndex,
    this.subtitleIndex,
    this.audioIdentity,
    this.subtitleIdentity,
  });

  bool get isEmpty =>
      audioIndex == null &&
      subtitleIndex == null &&
      audioIdentity == null &&
      subtitleIdentity == null;
}

/// Resolves which audio/subtitle tracks to select. Tier 1 (client-local
/// override, see TierOneOverride) is consulted first, per axis; whichever
/// axis it didn't touch (or whose stored index doesn't exist in the
/// CURRENT item's track list — e.g. a different episode with fewer tracks)
/// falls through to tiers 2-4 in most-specific-first order (tier 2: user
/// profile, tier 3: channel admin, tier 4: global admin), first matching
/// cascade step wins. Each tier 2-4 cascade is tried whole before falling
/// through to the next tier — a tier with steps that all fail to match
/// doesn't get mixed with the next tier's steps.
class StreamSelectionResolver {
  const StreamSelectionResolver._();

  static StreamSelection resolve({
    required List<TrackCandidate> audioTracks,
    required List<TrackCandidate> subtitleTracks,
    TierOneOverride? tierOneOverride, // tier 1, tried first — see its doc comment
    required StreamRuleCascade userRules, // tier 2
    required StreamRuleCascade channelRules, // tier 3
    required StreamRuleCascade globalRules, // tier 4
  }) {
    List<int>? audioSelection;
    List<int>? subtitleSelection;

    if (tierOneOverride != null) {
      final audioIndex = _resolveOverrideIndex(
        storedIndex: tierOneOverride.audioIndex,
        identity: tierOneOverride.audioIdentity,
        tracks: audioTracks,
      );
      if (audioIndex != null) audioSelection = [audioIndex];
      final subtitleIndex = tierOneOverride.subtitleIndex;
      if (subtitleIndex == -1) {
        subtitleSelection = const [];
      } else {
        final resolvedSubtitle = _resolveOverrideIndex(
          storedIndex: subtitleIndex,
          identity: tierOneOverride.subtitleIdentity,
          tracks: subtitleTracks,
        );
        if (resolvedSubtitle != null) subtitleSelection = [resolvedSubtitle];
      }
    }

    // Tiers 2-4 only fill in whichever axis tier 1 left untouched (or whose
    // stored index no longer exists in this item's track list) — a step
    // match is atomic across both axes (see _firstMatch), so the first tier
    // that matches at all supplies BOTH of whatever is still missing, same
    // as before tier 1 existed.
    if (audioSelection == null || subtitleSelection == null) {
      for (final cascade in [userRules, channelRules, globalRules]) {
        final match = _firstMatch(cascade, audioTracks, subtitleTracks);
        if (match != null) {
          audioSelection ??= match.audioTracks;
          subtitleSelection ??= match.subtitleTracks;
          break;
        }
      }
    }

    return StreamSelection(audioTracks: audioSelection, subtitleTracks: subtitleSelection ?? const []);
  }

  /// Maps a tier 1 override onto the current item's track list. The stored
  /// index is accepted only when that position still holds the same track
  /// (matched by the override's identity), or the identity is found elsewhere
  /// in the list; a raw index with no identity, or an identity the current
  /// item does not have, never applies to a different item's track and falls
  /// through to the cascade.
  static int? _resolveOverrideIndex({
    required int? storedIndex,
    required TrackIdentity? identity,
    required List<TrackCandidate> tracks,
  }) {
    if (identity == null || identity.isEmpty) return null;
    if (storedIndex != null &&
        storedIndex >= 0 &&
        storedIndex < tracks.length &&
        identity.matches(tracks[storedIndex])) {
      return tracks[storedIndex].index;
    }
    for (final track in tracks) {
      if (identity.matches(track)) return track.index;
    }
    return null;
  }

  static StreamSelection? _firstMatch(
    StreamRuleCascade cascade,
    List<TrackCandidate> audioTracks,
    List<TrackCandidate> subtitleTracks,
  ) {
    for (final step in cascade.steps) {
      final audioMatches = audioTracks.where((t) => _audioMatchesStep(t, step)).toList();
      if (audioMatches.isEmpty) continue;

      // Atomic match: a step that demands a subtitle language but finds no
      // matching subtitle track fails as a whole (falls through to the next
      // step), rather than selecting the matched audio with no subtitle.
      List<int> subtitleSelection = const [];
      if (step.subtitleLanguage != null) {
        final subMatches = subtitleTracks.where((t) => _languageMatches(t.language, step.subtitleLanguage!)).toList();
        if (subMatches.isEmpty) continue;
        subtitleSelection = [subMatches.first.index];
      }

      return StreamSelection(audioTracks: [audioMatches.first.index], subtitleTracks: subtitleSelection);
    }
    return null;
  }

  static bool _audioMatchesStep(TrackCandidate track, StreamRuleStep step) {
    if (!_languageMatches(track.language, step.audioLanguage)) return false;
    final title = (track.title ?? '').toLowerCase();
    for (final blocked in step.titleBlocklist) {
      if (blocked.isNotEmpty && title.contains(blocked.toLowerCase())) return false;
    }
    if (step.titleAllowlist.isNotEmpty) {
      final allowed = step.titleAllowlist.any((a) => a.isNotEmpty && title.contains(a.toLowerCase()));
      if (!allowed) return false;
    }
    return true;
  }

  /// `pattern` is wildcard-capable: a trailing "*" matches any suffix (e.g.
  /// "pt*" matches "pt", "pt-br", "ptbr-something"); an empty pattern
  /// matches any (or absent) track language, on purpose — the deliberate way
  /// to express "any language is fine" at this step.
  static bool _languageMatches(String? trackLanguage, String pattern) {
    if (pattern.isEmpty) return true;
    final lang = (trackLanguage ?? '').toLowerCase();
    final pat = pattern.toLowerCase();
    if (pat.endsWith('*')) {
      return lang.startsWith(pat.substring(0, pat.length - 1));
    }
    return lang == pat;
  }
}
