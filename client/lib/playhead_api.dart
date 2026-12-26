// Simple HTTP client for the Playhead TV backend (Go). No code generation
// (json_serializable/freezed) on purpose — manual parsing of
// Map<String, dynamic> is enough for the size of the contract today and keeps
// the lean style of the rest of the project (see AGENTS.md).
//
// Network/HTTP/parsing errors become plain Exceptions: the caller (main.dart)
// decides how that turns into a status message for the user.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'log/log.dart';
import 'platform/platform.dart';
import 'plugin/plugin_manifest.dart';
import 'watermark.dart';
import 'video/client_capabilities.dart';

/// The backend answered, with a status other than the one expected. 401/403
/// is [isAuthRejection]: the token is missing, expired or revoked, which a
/// caller must tell apart from the backend being unreachable (the offline
/// cache keeps playing in both cases, but reconnects differently).
class PlayheadHttpException implements Exception {
  final Uri uri;
  final int statusCode;
  final String body;
  const PlayheadHttpException(this.uri, this.statusCode, this.body);

  bool get isAuthRejection => statusCode == 401 || statusCode == 403;

  @override
  String toString() => 'Exception: $uri responded $statusCode: $body';
}

/// The backend could not be reached at all (connection refused, DNS, timeout).
class PlayheadConnectionException implements Exception {
  final Uri uri;
  final Object cause;
  const PlayheadConnectionException(this.uri, this.cause);

  @override
  String toString() => 'Exception: failed to connect to $uri: $cause';
}

class PlayheadChannel {
  final String id;
  final int number;
  final String name;
  final String? guideArtUrl;

  /// The image id of the logo uploaded for this channel (null: none). The
  /// client draws it in place of [name] in the guide and the OSD; the id
  /// changes on every upload, so a cached copy never goes stale
  /// (`PlayheadApi.channelLogoUrl`).
  final String? logoImageId;

  PlayheadChannel({
    required this.id,
    required this.number,
    required this.name,
    this.guideArtUrl,
    this.logoImageId,
  });

  factory PlayheadChannel.fromJson(Map<String, dynamic> json) => PlayheadChannel(
        id: json['id'] as String,
        number: json['number'] as int,
        name: json['name'] as String,
        guideArtUrl: json['guide_art_url'] as String?,
        logoImageId: json['logo_image_id'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'number': number,
        'name': name,
        'guide_art_url': guideArtUrl,
        'logo_image_id': logoImageId,
      };
}

/// One stored tail clip inside a grouped tail [EpgEntry] — everything a
/// player needs to play it with no further request. Mirrors the `clips` of
/// `GET /epg?group_tail=1` (backend/internal/api/epg_view.go).
class EpgClip {
  final String id; // the epg_entry id
  final String catalogItemId;
  final String? externalId; // optional: absent on a backend that predates the enriched /epg
  final String? title;
  final DateTime startAt;
  final DateTime endAt;
  final int? durationMs;

  /// The clip's video file, when the backend sent it (see [EpgEntry.videoCodec]):
  /// what a player decides "can I decode this?" from before it opens anything.
  final String? videoCodec;
  final String? container;
  final int? width;
  final int? height;
  final String? audioCodec;
  final int? audioChannels;
  final String? sourceType;
  final bool transcodeFallback;
  final bool transcodeUserChoice;
  final bool? clientSupports;

  const EpgClip({
    required this.id,
    required this.catalogItemId,
    required this.startAt,
    required this.endAt,
    this.externalId,
    this.title,
    this.durationMs,
    this.videoCodec,
    this.container,
    this.width,
    this.height,
    this.audioCodec,
    this.audioChannels,
    this.sourceType,
    this.transcodeFallback = false,
    this.transcodeUserChoice = false,
    this.clientSupports,
  });

  factory EpgClip.fromJson(Map<String, dynamic> json) => EpgClip(
        id: json['id'] as String,
        catalogItemId: json['catalog_item_id'] as String,
        externalId: json['external_id'] as String?,
        title: json['title'] as String?,
        startAt: DateTime.fromMillisecondsSinceEpoch(json['start_at'] as int, isUtc: true),
        endAt: DateTime.fromMillisecondsSinceEpoch(json['end_at'] as int, isUtc: true),
        durationMs: json['duration_ms'] as int?,
        videoCodec: json['video_codec'] as String?,
        container: json['container'] as String?,
        width: json['width'] as int?,
        height: json['height'] as int?,
        audioCodec: json['audio_codec'] as String?,
        audioChannels: json['audio_channels'] as int?,
        sourceType: json['source_type'] as String?,
        transcodeFallback: json['transcode_fallback'] as bool? ?? false,
        transcodeUserChoice: json['transcode_user_choice'] as bool? ?? false,
        clientSupports: json['client_supports'] as bool?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'catalog_item_id': catalogItemId,
        'start_at': startAt.millisecondsSinceEpoch,
        'end_at': endAt.millisecondsSinceEpoch,
        'external_id': externalId,
        'title': title,
        'duration_ms': durationMs,
        if (videoCodec != null) 'video_codec': videoCodec,
        if (container != null) 'container': container,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
        if (audioCodec != null) 'audio_codec': audioCodec,
        if (audioChannels != null) 'audio_channels': audioChannels,
        if (sourceType != null) 'source_type': sourceType,
        if (transcodeFallback) 'transcode_fallback': true,
        if (transcodeUserChoice) 'transcode_user_choice': true,
        if (clientSupports != null) 'client_supports': clientSupports,
      };

  EpgClip withCatalog(CatalogItemInfo info) => EpgClip(
        id: id,
        catalogItemId: catalogItemId,
        startAt: startAt,
        endAt: endAt,
        externalId: info.externalId,
        title: info.title,
        durationMs: durationMs,
        videoCodec: videoCodec,
        container: container,
        width: width,
        height: height,
        audioCodec: audioCodec,
        audioChannels: audioChannels,
        sourceType: sourceType,
        transcodeFallback: transcodeFallback,
        transcodeUserChoice: transcodeUserChoice,
        clientSupports: clientSupports,
      );
}

/// One program of a channel's guide. Programs and fillers are the same
/// concept: [kind] says which it is (program, preroll, midroll, postroll,
/// tail, fallback), nothing else about handling differs.
///
/// Required fields are the ones the client has always used to play
/// (id/kind/catalog_item_id/start_at/end_at). Every other field is optional:
/// it is only there when the backend sends the enriched `GET /epg`, and a
/// missing one makes the client fall back to a per-item catalog lookup
/// ([PlayheadApi.resolveCatalog]).
/// A plugin an entry needs to be playable (`requires` on `GET /epg`).
///
/// The client asks its own plugin manager whether that plugin is installed and
/// new enough before a channel is offered: a guide entry whose plugin is missing
/// would tune into an error, so the channel is hidden instead (docs/PLUGINS.md).
class EpgRequirement {
  final String id;
  final String? minVersion;

  /// What the source was configured with (a channel url, a playlist id, ...).
  /// It travels with the guide so resolving needs no second lookup.
  final Map<String, dynamic> config;

  const EpgRequirement({required this.id, this.minVersion, this.config = const {}});

  /// Tolerant on purpose: an entry whose `requires` cannot be read is treated as
  /// having no requirement, so an unknown future shape never hides a channel.
  static List<EpgRequirement> parseList(Object? raw) {
    if (raw is! List) return const [];
    final out = <EpgRequirement>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final id = item['id'];
      if (id is! String || id.isEmpty) continue;
      final min = item['min_version'];
      final config = item['config'];
      out.add(EpgRequirement(
        id: id,
        minVersion: min is String && min.isNotEmpty ? min : null,
        config: config is Map ? Map<String, dynamic>.from(config) : const {},
      ));
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        if (minVersion != null) 'min_version': minVersion,
        if (config.isNotEmpty) 'config': config,
      };

  @override
  bool operator ==(Object other) =>
      other is EpgRequirement &&
      other.id == id &&
      other.minVersion == minVersion &&
      _sameConfig(other.config, config);

  @override
  int get hashCode => Object.hash(id, minVersion, config.length);

  static bool _sameConfig(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  String toString() => 'EpgRequirement($id, min: ${minVersion ?? 'any'})';
}

class EpgEntry {
  final String id;
  final String kind;
  final String catalogItemId;
  final DateTime startAt; // UTC, from epoch millis
  final DateTime endAt; // UTC, from epoch millis

  // Optional enrichment (catalog metadata). [externalId] is the media
  // server's own item id, what the stream and image URLs are built from.
  final String? externalId;
  final String? title;
  final String? seriesTitle;
  final String? seriesExternalId;
  final String? itemKind; // catalog kind (movie, episode, ...), not [kind]
  final int? seasonNumber;
  final int? episodeNumber;
  final int? episodeNumberEnd;
  final int? durationMs; // the item's own length; [endAt] - [startAt] is what is scheduled
  final String? imagePrimaryTag;
  final String? imageBackdropTag;
  final String? imageThumbTag;
  final String? seriesImagePrimaryTag;

  /// The primary video file's shape (`videoCodec` is ffprobe's name: `h264`,
  /// `hevc`, `mpeg4`, ...). Optional, like every other enriched field: the
  /// client asks the device whether it can decode it before it builds a player,
  /// and without an answer it plays the item as it always did.
  final String? videoCodec;
  final String? container;
  final int? width;
  final int? height;

  /// The audio side of the same file: the codec's short name and how many
  /// channels it carries. Optional like every other enriched field; null means
  /// the source did not say.
  final String? audioCodec;
  final int? audioChannels;

  /// What the guide writes in a program's details panel besides the title: the
  /// source's own synopsis, its age rating, its year and genres (comma
  /// separated, as the source wrote them) and the file's bitrate.
  final String? overview;
  final String? contentRating;
  final double? communityRating;
  final int? productionYear;
  final String? genres;
  final int? bitrate;

  /// Where in the media item this entry starts playing, in milliseconds (0 for
  /// every entry but the later segments of a split item); it plays for
  /// [endAt] - [startAt] from there. See [splitGroup].
  final int itemOffsetMs;

  /// Ties the segments of one airing of a split item together: the same value
  /// on each of its program entries (the breaks between them carry none). Null
  /// for an entry that is not a segment. The guide shows the segments as one
  /// program (lib/epg_guide.dart).
  final String? splitGroup;

  /// The watermark to draw while this entry is on air (resolved by the
  /// backend from the channel and the entry's block); null for none, and for a
  /// backend that predates it.
  final EpgWatermark? watermark;

  /// Only for a grouped tail (`kind == 'tail'` with clips): the individual
  /// clips, in playing order. [catalogItemId] is then the first clip's.
  final List<EpgClip> clips;

  /// Source policy and the server's capability answer for this device.
  final String? sourceType;
  final bool transcodeFallback;
  final bool transcodeUserChoice;
  final bool? clientSupports;

  /// Plugins this entry needs in order to play (empty for a normal Jellyfin
  /// item). See [EpgRequirement].
  final List<EpgRequirement> requires;

  const EpgEntry({
    required this.id,
    required this.kind,
    required this.catalogItemId,
    required this.startAt,
    required this.endAt,
    this.externalId,
    this.title,
    this.seriesTitle,
    this.seriesExternalId,
    this.itemKind,
    this.seasonNumber,
    this.episodeNumber,
    this.episodeNumberEnd,
    this.durationMs,
    this.imagePrimaryTag,
    this.imageBackdropTag,
    this.imageThumbTag,
    this.seriesImagePrimaryTag,
    this.videoCodec,
    this.container,
    this.width,
    this.height,
    this.audioCodec,
    this.audioChannels,
    this.overview,
    this.contentRating,
    this.communityRating,
    this.productionYear,
    this.genres,
    this.bitrate,
    this.itemOffsetMs = 0,
    this.splitGroup,
    this.watermark,
    this.clips = const [],
    this.requires = const [],
    this.sourceType,
    this.transcodeFallback = false,
    this.transcodeUserChoice = false,
    this.clientSupports,
  });

  factory EpgEntry.fromJson(Map<String, dynamic> json) {
    final rawClips = json['clips'] as List<dynamic>?;
    final clips = rawClips == null ? const <EpgClip>[] : [for (final c in rawClips) EpgClip.fromJson(c as Map<String, dynamic>)];
    return EpgEntry(
      id: json['id'] as String,
      kind: json['kind'] as String,
      // A grouped tail has no catalog_item_id of its own.
      catalogItemId: (json['catalog_item_id'] as String?) ?? clips.first.catalogItemId,
      startAt: DateTime.fromMillisecondsSinceEpoch(json['start_at'] as int, isUtc: true),
      endAt: DateTime.fromMillisecondsSinceEpoch(json['end_at'] as int, isUtc: true),
      externalId: json['external_id'] as String?,
      title: json['title'] as String?,
      seriesTitle: json['series_title'] as String?,
      seriesExternalId: json['series_external_id'] as String?,
      itemKind: json['item_kind'] as String?,
      seasonNumber: json['season_number'] as int?,
      episodeNumber: json['episode_number'] as int?,
      episodeNumberEnd: json['episode_number_end'] as int?,
      durationMs: json['duration_ms'] as int?,
      imagePrimaryTag: json['image_primary_tag'] as String?,
      imageBackdropTag: json['image_backdrop_tag'] as String?,
      imageThumbTag: json['image_thumb_tag'] as String?,
      seriesImagePrimaryTag: json['series_image_primary_tag'] as String?,
      videoCodec: json['video_codec'] as String?,
      container: json['container'] as String?,
      width: json['width'] as int?,
      height: json['height'] as int?,
      audioCodec: json['audio_codec'] as String?,
      audioChannels: json['audio_channels'] as int?,
      overview: json['overview'] as String?,
      contentRating: json['content_rating'] as String?,
      communityRating: (json['community_rating'] as num?)?.toDouble(),
      productionYear: json['production_year'] as int?,
      genres: json['genres'] as String?,
      bitrate: json['bitrate'] as int?,
      itemOffsetMs: (json['item_offset_ms'] as int?) ?? 0,
      splitGroup: json['split_group'] as String?,
      watermark: EpgWatermark.tryParse(json['watermark']),
      clips: clips,
      requires: EpgRequirement.parseList(json['requires']),
      sourceType: json['source_type'] as String?,
      transcodeFallback: json['transcode_fallback'] as bool? ?? false,
      transcodeUserChoice: json['transcode_user_choice'] as bool? ?? false,
      clientSupports: json['client_supports'] as bool?,
    );
  }

  /// The shape [EpgEntry.fromJson] reads (the backend's own, minus the fields
  /// the client never uses): what the offline cache stores.
  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        if (!isTailGroup) 'catalog_item_id': catalogItemId,
        'start_at': startAt.millisecondsSinceEpoch,
        'end_at': endAt.millisecondsSinceEpoch,
        'external_id': externalId,
        'title': title,
        'series_title': seriesTitle,
        'series_external_id': seriesExternalId,
        'item_kind': itemKind,
        'season_number': seasonNumber,
        'episode_number': episodeNumber,
        'episode_number_end': episodeNumberEnd,
        'duration_ms': durationMs,
        'image_primary_tag': imagePrimaryTag,
        'image_backdrop_tag': imageBackdropTag,
        'image_thumb_tag': imageThumbTag,
        'series_image_primary_tag': seriesImagePrimaryTag,
        if (videoCodec != null) 'video_codec': videoCodec,
        if (container != null) 'container': container,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
        if (audioCodec != null) 'audio_codec': audioCodec,
        if (audioChannels != null) 'audio_channels': audioChannels,
        if (overview != null) 'overview': overview,
        if (contentRating != null) 'content_rating': contentRating,
        if (communityRating != null) 'community_rating': communityRating,
        if (productionYear != null) 'production_year': productionYear,
        if (genres != null) 'genres': genres,
        if (bitrate != null) 'bitrate': bitrate,
        if (itemOffsetMs != 0) 'item_offset_ms': itemOffsetMs,
        if (splitGroup != null) 'split_group': splitGroup,
        if (watermark != null) 'watermark': watermark!.toJson(),
        if (isTailGroup) 'clips': [for (final c in clips) c.toJson()],
        if (requires.isNotEmpty) 'requires': [for (final r in requires) r.toJson()],
        if (sourceType != null) 'source_type': sourceType,
        if (transcodeFallback) 'transcode_fallback': true,
        if (transcodeUserChoice) 'transcode_user_choice': true,
        if (clientSupports != null) 'client_supports': clientSupports,
      };

  bool get isTailGroup => clips.isNotEmpty;

  /// The media server item and image tag to build this entry's poster URL
  /// from: its own primary image, else (an episode without one) its series'.
  /// Null when the backend sent no art references.
  ({String itemId, String tag})? get primaryArt {
    final ext = externalId;
    final own = imagePrimaryTag;
    if (ext != null && own != null) return (itemId: ext, tag: own);
    final series = seriesExternalId;
    final seriesTag = seriesImagePrimaryTag;
    if (series != null && seriesTag != null) return (itemId: series, tag: seriesTag);
    return null;
  }

  /// The art to draw behind this program's details: the item's own backdrop,
  /// else its series' backdrop — fetched by the series id, because a source
  /// serves `Images/Backdrop` for an item without the caller knowing the tag.
  /// `tag` is null when the URL is built from the id alone.
  ///
  /// A poster is never used here: stretched behind text it reads as a mistake.
  /// A series without fanart gets the plain dark panel instead.
  ({String itemId, String? tag})? get backdropArt {
    final ext = externalId;
    final own = imageBackdropTag;
    if (ext != null && own != null) return (itemId: ext, tag: own);
    final series = seriesExternalId;
    if (series != null && series.isNotEmpty) return (itemId: series, tag: null);
    return null;
  }

  /// True once everything needed to play and label this entry is known
  /// without asking the backend again.
  bool get isResolved => isTailGroup ? clips.every((c) => c.externalId != null) : externalId != null;

  /// What to show for it: "Series · S1E2 · Title" for an episode that carries
  /// series data, the plain title otherwise.
  String get displayTitle {
    final t = title ?? '';
    final series = seriesTitle;
    if (isTailGroup || series == null || series.isEmpty) return t;
    final season = seasonNumber;
    final ep = episodeNumber;
    final epEnd = episodeNumberEnd;
    final code = StringBuffer();
    if (season != null) code.write('S$season');
    if (ep != null) {
      code.write('E$ep');
      if (epEnd != null && epEnd != ep) code.write('-E$epEnd');
    }
    return [series, if (code.isNotEmpty) code.toString(), if (t.isNotEmpty) t].join(' · ');
  }

  EpgEntry _copy({String? externalId, String? title, List<EpgClip>? clips}) => EpgEntry(
        id: id,
        kind: kind,
        catalogItemId: catalogItemId,
        startAt: startAt,
        endAt: endAt,
        externalId: externalId ?? this.externalId,
        title: title ?? this.title,
        seriesTitle: seriesTitle,
        seriesExternalId: seriesExternalId,
        itemKind: itemKind,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        episodeNumberEnd: episodeNumberEnd,
        durationMs: durationMs,
        imagePrimaryTag: imagePrimaryTag,
        imageBackdropTag: imageBackdropTag,
        imageThumbTag: imageThumbTag,
        seriesImagePrimaryTag: seriesImagePrimaryTag,
        videoCodec: videoCodec,
        container: container,
        width: width,
        height: height,
        audioCodec: audioCodec,
        audioChannels: audioChannels,
        overview: overview,
        contentRating: contentRating,
        communityRating: communityRating,
        productionYear: productionYear,
        genres: genres,
        bitrate: bitrate,
        itemOffsetMs: itemOffsetMs,
        splitGroup: splitGroup,
        watermark: watermark,
        clips: clips ?? this.clips,
        requires: requires,
        sourceType: sourceType,
        transcodeFallback: transcodeFallback,
        transcodeUserChoice: transcodeUserChoice,
        clientSupports: clientSupports,
      );

  /// A copy moved by [by] in time (its clips too) under a new id: how the
  /// "loop the last known programming" fallback replays a schedule.
  EpgEntry shifted(Duration by, {required String idPrefix}) => EpgEntry(
        id: '$idPrefix$id',
        kind: kind,
        catalogItemId: catalogItemId,
        startAt: startAt.add(by),
        endAt: endAt.add(by),
        externalId: externalId,
        title: title,
        seriesTitle: seriesTitle,
        seriesExternalId: seriesExternalId,
        itemKind: itemKind,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        episodeNumberEnd: episodeNumberEnd,
        durationMs: durationMs,
        imagePrimaryTag: imagePrimaryTag,
        imageBackdropTag: imageBackdropTag,
        imageThumbTag: imageThumbTag,
        seriesImagePrimaryTag: seriesImagePrimaryTag,
        videoCodec: videoCodec,
        container: container,
        width: width,
        height: height,
        audioCodec: audioCodec,
        audioChannels: audioChannels,
        overview: overview,
        contentRating: contentRating,
        communityRating: communityRating,
        productionYear: productionYear,
        genres: genres,
        bitrate: bitrate,
        itemOffsetMs: itemOffsetMs,
        splitGroup: splitGroup == null ? null : '$idPrefix$splitGroup',
        watermark: watermark,
        requires: requires,
        sourceType: sourceType,
        transcodeFallback: transcodeFallback,
        transcodeUserChoice: transcodeUserChoice,
        clientSupports: clientSupports,
        clips: [
          for (final c in clips)
            EpgClip(
              id: '$idPrefix${c.id}',
              catalogItemId: c.catalogItemId,
              startAt: c.startAt.add(by),
              endAt: c.endAt.add(by),
              externalId: c.externalId,
              title: c.title,
              durationMs: c.durationMs,
              videoCodec: c.videoCodec,
              container: c.container,
              width: c.width,
              height: c.height,
              audioCodec: c.audioCodec,
              audioChannels: c.audioChannels,
              sourceType: c.sourceType,
              transcodeFallback: c.transcodeFallback,
              transcodeUserChoice: c.transcodeUserChoice,
              clientSupports: c.clientSupports,
            ),
        ],
      );

  EpgEntry withCatalog(CatalogItemInfo info) => _copy(externalId: info.externalId, title: info.title);

  EpgEntry withClips(List<EpgClip> newClips) => _copy(clips: newClips);
}

/// One ordered fallback step of a stream (audio/subtitle) selection cascade
/// — mirrors backend/internal/domain.StreamRuleStep. Audio+subtitle are
/// meant to be resolved together from the same step (see
/// services/stream_selection_resolver.dart).
class StreamRuleStep {
  final String audioLanguage; // wildcard, e.g. "pt*"; "" matches any language
  final String? subtitleLanguage; // null = no subtitle preference at this step
  final List<String> titleBlocklist;
  final List<String> titleAllowlist;

  const StreamRuleStep({
    required this.audioLanguage,
    required this.subtitleLanguage,
    required this.titleBlocklist,
    required this.titleAllowlist,
  });

  factory StreamRuleStep.fromJson(Map<String, dynamic> json) => StreamRuleStep(
        audioLanguage: json['audio_language'] as String? ?? '',
        subtitleLanguage: json['subtitle_language'] as String?,
        titleBlocklist: (json['title_blocklist'] as List<dynamic>? ?? const []).cast<String>(),
        titleAllowlist: (json['title_allowlist'] as List<dynamic>? ?? const []).cast<String>(),
      );
}

/// The ordered cascade itself — mirrors
/// backend/internal/domain.StreamRuleCascade. Returned (wrapped in a
/// `rules` field) by GET /stream-preferences/me and
/// GET /stream-preferences/config.
class StreamRuleCascade {
  final List<StreamRuleStep> steps;

  const StreamRuleCascade({required this.steps});

  static const empty = StreamRuleCascade(steps: []);

  factory StreamRuleCascade.fromJson(Map<String, dynamic> json) {
    final raw = json['steps'] as List<dynamic>?;
    return StreamRuleCascade(
      steps: raw == null ? const [] : raw.map((e) => StreamRuleStep.fromJson(e as Map<String, dynamic>)).toList(),
    );
  }
}

class StreamPreferencesMeta {
  final int revision;
  const StreamPreferencesMeta({required this.revision});

  factory StreamPreferencesMeta.fromJson(Map<String, dynamic> json) =>
      StreamPreferencesMeta(revision: json['revision'] as int? ?? 0);
}

/// `GET /epg/meta`.
/// The materializer's freeze margin (see `materializer.DefaultFreezeMargin`),
/// used only when the backend predates `freeze_margin_ms`.
const defaultFreezeMargin = Duration(hours: 3);

class EpgMeta {
  final int revision;

  /// How far ahead of now the backend keeps the guide materialized; null when
  /// the backend predates the field.
  final Duration? window;

  /// How far ahead the guide can still be rewritten (an author edit or a reset).
  /// Beyond it the programming is frozen, which is what lets a refresh ask for the
  /// mutable part and append the rest. Falls back to the materializer's default
  /// for a backend that does not send it.
  final Duration freezeMargin;

  const EpgMeta({required this.revision, this.window, this.freezeMargin = defaultFreezeMargin});

  factory EpgMeta.fromJson(Map<String, dynamic> json) {
    final windowMs = json['window_ms'];
    final freezeMs = json['freeze_margin_ms'];
    return EpgMeta(
      revision: json['revision'] as int? ?? 0,
      window: windowMs is int && windowMs > 0 ? Duration(milliseconds: windowMs) : null,
      freezeMargin: freezeMs is int && freezeMs > 0 ? Duration(milliseconds: freezeMs) : defaultFreezeMargin,
    );
  }
}

/// A complete `GET /epg` answer, grouped by channel id (each list ordered by
/// start), with the validator and revision it came with.
class EpgSnapshot {
  final String? etag;
  final int? revision;
  final Map<String, List<EpgEntry>> byChannel;

  const EpgSnapshot({required this.etag, required this.revision, required this.byChannel});
}

/// What the backend says about the guide the client already holds: one token per
/// channel for a fixed range, so a channel that did not move costs no body.
class EpgChanges {
  const EpgChanges({required this.revision, required this.horizon, required this.channels});

  final int? revision;

  /// How far the materialized guide reaches, so the client knows where its own
  /// tail ends instead of inferring it from the window.
  final DateTime horizon;

  /// Channel id to token. A channel with no programming in the requested range
  /// is absent.
  final Map<String, String> channels;
}

Map<String, List<EpgEntry>> _parseEpgByChannel(String body) {
  final data = jsonDecode(body);
  if (data is! List) {
    throw Exception('GET /epg: expected a list, got ${data.runtimeType}');
  }
  final out = <String, List<EpgEntry>>{};
  for (final raw in data) {
    final json = raw as Map<String, dynamic>;
    out.putIfAbsent(json['channel_id'] as String, () => []).add(EpgEntry.fromJson(json));
  }
  for (final list in out.values) {
    list.sort((a, b) => a.startAt.compareTo(b.startAt));
  }
  return out;
}

class CatalogItemInfo {
  final String id;
  final String externalId; // Native ID of the item in the source (currently always a Jellyfin item)
  final String title;

  CatalogItemInfo({required this.id, required this.externalId, required this.title});

  factory CatalogItemInfo.fromJson(Map<String, dynamic> json) => CatalogItemInfo(
        id: json['id'] as String,
        externalId: json['external_id'] as String,
        title: json['title'] as String,
      );
}

/// What the backend answered for an item a plugin serves: one address, or two the
/// player merges (mode `pair`, the audio apart). See `docs/PLUGINS.md` "Modes".
@immutable
class PluginStream {
  /// The address to open: the whole stream in `single` and `remux`, the video
  /// track in `pair`.
  final Uri uri;

  /// The audio track of a `pair`; null for every other mode.
  final Uri? audioUri;

  /// The mode the plugin answered with (`single`, `pair`, `remux`), for logs.
  final String mode;

  const PluginStream({required this.uri, required this.mode, this.audioUri});

  /// True when the stream itself begins at the position that was asked for,
  /// which is what a `remux` does: the plugin started it there. A `single` file
  /// or a `pair` is the item from its own zero, so the player has to seek.
  bool get startsAtRequestedPosition => mode == 'remux';
}

/// Client for the Playhead TV backend. Authentication is optional — see
/// [deviceToken] for the hook that sends a device token as a Bearer
/// Authorization header when the backend requires one.
class PlayheadApi {
  final String baseUrl;
  final String? deviceToken;
  final http.Client _client;
  final Duration timeout;

  /// The whole-window download is the one request that can be big.
  final Duration snapshotTimeout;

  /// What a plugin takes to answer with a playable stream: extracting the item
  /// plus producing the first segment. Not a network timeout — a real workflow.
  static const playResolveTimeout = Duration(seconds: 90);

  // Only the fallback against a backend without the enriched GET /epg fans
  // out one request per EPG entry (a channel of short items can mean
  // hundreds), and every in-flight request holds a socket: unbounded, that
  // exhausts the process's file descriptors ("Too many open files"). Kept so
  // that fallback stays safe.
  static const maxConcurrentRequests = 6;
  int _inFlight = 0;
  final _waiting = <Completer<void>>[];
  // Catalog items are looked up repeatedly (same item across entries, across
  // channels, across EPG slices); one request per id per session is enough.
  final _catalogItems = <String, Future<CatalogItemInfo>>{};

  PlayheadApi({
    required this.baseUrl,
    this.deviceToken,
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
    this.snapshotTimeout = const Duration(seconds: 60),
  }) : _client = client ?? http.Client();

  String get _normalizedBaseUrl => baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl;

  /// Where a watermark image is downloaded from (`GET /watermarks/{id}/image`).
  /// The id changes whenever the image does, so a cached copy never goes stale.
  String watermarkImageUrl(String imageId) => '$_normalizedBaseUrl/watermarks/${Uri.encodeComponent(imageId)}/image';

  /// Where a channel logo is downloaded from (`GET /channel-logos/{id}/image`).
  /// Same rule as the watermark: the id changes whenever the image does.
  String channelLogoUrl(String imageId) => '$_normalizedBaseUrl/channel-logos/${Uri.encodeComponent(imageId)}/image';

  /// This backend's own address, which the plugin registry's artifact paths are
  /// relative to.
  Uri get backendBase => Uri.parse(_normalizedBaseUrl);

  /// Where a player should fetch an item whose source is a plugin
  /// (`GET /catalog-items/{id}/play`).
  ///
  /// The URL comes from the plugin and carries its own token, so it is asked for
  /// on every open and never stored: it expires, and a `remux` stream exists only
  /// while its process runs.
  ///
  /// [modes] is what this player can play, best first (docs/PLUGINS.md "Modes"):
  /// the backend asks the plugin for those, so a player that can merge a separate
  /// audio track can get a pair and spare the host a remux.
  Future<PluginStream> playUrl(
    String catalogItemId, {
    Duration startAt = Duration.zero,
    List<String> modes = const ['remux'],
  }) async {
    final query = <String, String>{
      if (startAt > Duration.zero) 'start_ms': '${startAt.inMilliseconds}',
      if (modes.isNotEmpty) 'modes': modes.join(','),
    };
    final uri = Uri.parse('$_normalizedBaseUrl/catalog-items/${Uri.encodeComponent(catalogItemId)}/play')
        .replace(queryParameters: query.isEmpty ? null : query);
    // Bounded, not the default 10s: this answer waits for an extractor to resolve
    // the item and for the plugin to produce a first segment, which measured
    // 9-12s on a real host. Too short and every tune-in fails while the work is
    // already done.
    final data = await _getJson(uri, timeout: playResolveTimeout);
    if (data is! Map<String, dynamic>) {
      throw Exception('GET /catalog-items/{id}/play: expected an object, got ${data.runtimeType}');
    }
    final url = data['url'];
    if (url is! String || url.isEmpty) {
      throw Exception('GET /catalog-items/{id}/play: no url in the answer');
    }
    final audio = data['audio_url'];
    return PluginStream(
      uri: Uri.parse(url),
      audioUri: audio is String && audio.isNotEmpty ? Uri.parse(audio) : null,
      mode: data['mode'] is String ? data['mode'] as String : '',
    );
  }

  /// Turns an installed plugin on or off on the backend.
  Future<void> setPluginEnabled(String id, bool enabled) async {
    await _sendWrite(
      'PUT',
      Uri.parse('$_normalizedBaseUrl/plugins/${Uri.encodeComponent(id)}'),
      body: {'enabled': enabled},
    );
  }

  Future<void> deletePlugin(String id) async {
    await _sendWrite('DELETE', Uri.parse('$_normalizedBaseUrl/plugins/${Uri.encodeComponent(id)}'));
  }

  /// Reports this device's codec profile to the backend. The server stores it
  /// on the device row so its guide can answer per-item support, and the media
  /// source resolver uses the same profile for a transcoding request.
  Future<void> reportCapabilities(ClientCapabilities capabilities) async {
    await _sendWrite(
      'PUT',
      Uri.parse('$_normalizedBaseUrl/client-capabilities'),
      body: capabilities.toJson(),
    );
  }

  /// A write that only needs to know whether it worked. Installs and archive
  /// downloads take minutes, hence the long bound.
  Future<void> _sendWrite(String method, Uri uri, {Map<String, dynamic>? body}) async {
    await _acquire();
    try {
      final request = http.Request(method, uri)
        ..headers.addAll(_headers)
        ..headers['Content-Type'] = 'application/json';
      if (body != null) request.body = jsonEncode(body);
      final response = await http.Response.fromStream(
        await _client.send(request).timeout(const Duration(minutes: 10)),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw PlayheadHttpException(uri, response.statusCode, response.body);
      }
    } catch (e) {
      if (e is PlayheadHttpException) rethrow;
      throw PlayheadConnectionException(uri, e);
    } finally {
      _release();
    }
  }

  /// A write whose answer is worth reading (`PUT /plugin-sources/{id}/settings`
  /// returns the source with the settings it now holds).
  Future<dynamic> _sendJson(String method, Uri uri, Map<String, dynamic> body) async {
    await _acquire();
    try {
      final request = http.Request(method, uri)
        ..headers.addAll(_headers)
        ..headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
      final response = await http.Response.fromStream(
        await _client.send(request).timeout(const Duration(seconds: 30)),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw PlayheadHttpException(uri, response.statusCode, response.body);
      }
      return response.body.isEmpty ? null : jsonDecode(response.body);
    } catch (e) {
      if (e is PlayheadHttpException) rethrow;
      throw PlayheadConnectionException(uri, e);
    } finally {
      _release();
    }
  }

  /// What this backend's registry mirror offers (`GET /plugins`).
  ///
  /// Display only: which plugins the *client* has installed is its own business
  /// (`PluginManager`), and the backend's list is about its own catalog work.
  Future<PluginRegistry> getPlugins() async {
    final data = await _getJson(Uri.parse('$_normalizedBaseUrl/plugins'));
    return PluginRegistry.fromJson(data);
  }

  /// The plugin-backed sources this backend has, with the settings their
  /// plugins declare (`GET /plugin-sources`).
  ///
  /// The rest of a source's config is authoring and never comes back here: what
  /// a playback client shows is exactly what the plugin declared.
  Future<List<PluginSource>> getPluginSources() async {
    final data = await _getJson(Uri.parse('$_normalizedBaseUrl/plugin-sources'));
    if (data is! List) {
      throw Exception('GET /plugin-sources: expected a list, got ${data.runtimeType}');
    }
    return data.map(PluginSource.fromJson).toList(growable: false);
  }

  /// Changes declared settings of a plugin-backed source. [settings] is a patch:
  /// a key left out keeps its value.
  Future<PluginSource> updatePluginSourceSettings(String id, Map<String, Object?> settings) async {
    final data = await _sendJson(
      'PUT',
      Uri.parse('$_normalizedBaseUrl/plugin-sources/${Uri.encodeComponent(id)}/settings'),
      {'settings': settings},
    );
    return PluginSource.fromJson(data);
  }

  /// The headers a download from this backend needs (the device token, when
  /// there is one), for what the art cache fetches on its behalf.
  Map<String, String> get authHeaders => _headers;

  Map<String, String> get _headers {
    final token = deviceToken;
    if (token == null || token.isEmpty) return const {};
    return {'Authorization': 'Bearer $token'};
  }

  Future<void> _acquire({Duration? timeout}) async {
    if (_inFlight < maxConcurrentRequests) {
      _inFlight++;
      return;
    }
    final slot = Completer<void>();
    _waiting.add(slot);
    if (timeout == null) {
      await slot.future;
      return;
    }
    try {
      await slot.future.timeout(timeout);
    } catch (_) {
      // Timed out while waiting. If the slot was handed over concurrently, pass
      // it on instead of leaking it; otherwise remove ourselves from the queue.
      if (_waiting.remove(slot)) rethrow;
      _release();
      rethrow;
    }
  }

  void _release() {
    if (_waiting.isEmpty) {
      _inFlight--;
    } else {
      // The slot passes straight to the next waiter.
      _waiting.removeAt(0).complete();
    }
  }

  Future<http.Response> _send(Uri uri, {Map<String, String> extraHeaders = const {}, Duration? timeout}) async {
    // The timeout covers waiting for a request slot as well as the HTTP read:
    // an outer Future.timeout used to return while this request still held a
    // slot and a socket for the full default 10 s.
    final limit = timeout ?? this.timeout;
    final watch = Stopwatch()..start();
    var acquired = false;
    try {
      await _acquire(timeout: limit);
      acquired = true;
      final remaining = limit - watch.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('Future not completed', limit);
      }
      final inFlight = _inFlight;
      // Every request is one line in the log at debug: the backend is where a
      // schedule, a guide window and a channel list come from, so a "channel did
      // not open" is often a request that answered late or with a status nobody
      // expected. The path and the query keys only — an id or a token in a query
      // value never reaches the log.
      final response = await _client.get(uri, headers: {..._headers, ...extraHeaders}).timeout(remaining);
      Log.debug(
        'net',
        () => 'GET ${uri.path}${_queryKeys(uri)} -> ${response.statusCode} in ${watch.elapsedMilliseconds}ms '
            '(${response.body.length}B, $inFlight in flight)',
      );
      return response;
    } catch (e) {
      Log.warn(
        'net',
        () => 'GET ${uri.path}${_queryKeys(uri)} failed after ${watch.elapsedMilliseconds}ms: $e',
      );
      throw PlayheadConnectionException(uri, e);
    } finally {
      if (acquired) _release();
    }
  }

  /// The query keys of [uri], with the values dropped: which parameters a
  /// request carried is the useful part, their contents are not.
  static String _queryKeys(Uri uri) {
    if (uri.queryParameters.isEmpty) return '';
    return '?${uri.queryParameters.keys.join(',')}';
  }

  Future<dynamic> _getJson(Uri uri, {Duration? timeout}) async {
    final response = await _send(uri, timeout: timeout);
    if (response.statusCode != 200) {
      throw PlayheadHttpException(uri, response.statusCode, response.body);
    }
    try {
      return jsonDecode(response.body);
    } catch (e) {
      throw Exception('invalid response (malformed JSON) from $uri: $e');
    }
  }

  Future<List<PlayheadChannel>> listChannels() async {
    final data = await _getJson(Uri.parse('$_normalizedBaseUrl/channels'));
    if (data is! List) {
      throw Exception('GET /channels: expected a list, got ${data.runtimeType}');
    }
    return data.map((e) => PlayheadChannel.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// One request returns the window already enriched with titles, source ids
  /// and art references. [groupTail] asks the backend to group consecutive
  /// tail clips into one entry carrying them (`clips`); a backend that does
  /// not know the parameter simply returns one flat entry per clip, which
  /// callers handle like any other program.
  Future<List<EpgEntry>> getEpg(String channelId, DateTime start, DateTime end, {bool groupTail = false}) async {
    final uri = Uri.parse('$_normalizedBaseUrl/epg').replace(queryParameters: {
      'channel_id': channelId,
      'start': start.toUtc().millisecondsSinceEpoch.toString(),
      'end': end.toUtc().millisecondsSinceEpoch.toString(),
      if (groupTail) 'group_tail': '1',
    });
    final data = await _getJson(uri);
    if (data is! List) {
      throw Exception('GET /epg: expected a list, got ${data.runtimeType}');
    }
    final entries = data.map((e) => EpgEntry.fromJson(e as Map<String, dynamic>)).toList();
    entries.sort((a, b) => a.startAt.compareTo(b.startAt));
    return entries;
  }

  /// `GET /epg/meta`: the revision plus how far ahead the backend keeps the
  /// guide materialized ([EpgMeta.window], absent on an older backend).
  Future<EpgMeta> getEpgMeta() async {
    final data = await _getJson(Uri.parse('$_normalizedBaseUrl/epg/meta'));
    if (data is! Map<String, dynamic>) {
      throw Exception('GET /epg/meta: expected an object, got ${data.runtimeType}');
    }
    return EpgMeta.fromJson(data);
  }

  /// One conditional request for every channel's guide from [start] on
  /// (`group_tail=1`, enriched): the offline cache's refresh. With [etag] (the
  /// validator of the copy already held) an unchanged guide answers `304` and
  /// this returns null, a few hundred bytes instead of the whole schedule.
  /// A changed one returns the new [EpgSnapshot].
  Future<EpgSnapshot?> getEpgSnapshot({
    required DateTime start,
    DateTime? end,
    Iterable<String>? channels,
    String? etag,
  }) async {
    final ids = channels == null ? const <String>[] : [...channels];
    final uri = Uri.parse('$_normalizedBaseUrl/epg').replace(queryParameters: {
      'start': start.toUtc().millisecondsSinceEpoch.toString(),
      if (end != null) 'end': end.toUtc().millisecondsSinceEpoch.toString(),
      if (ids.isNotEmpty) 'channels': ids.join(','),
      'group_tail': '1',
    });
    final response = await _send(uri, extraHeaders: {'If-None-Match': ?etag}, timeout: snapshotTimeout);
    if (response.statusCode == 304) return null;
    if (response.statusCode != 200) {
      throw PlayheadHttpException(uri, response.statusCode, response.body);
    }
    final bytes = response.bodyBytes;
    // A whole window of every channel can be megabytes of JSON: decoded off
    // the UI isolate so it never costs a video frame (always UTF-8, whatever
    // the content type's charset says).
    final byChannel = await Platforms.current.background.run(() => _parseEpgByChannel(utf8.decode(bytes)));
    return EpgSnapshot(
      etag: response.headers['etag'],
      revision: int.tryParse(response.headers['x-epg-revision'] ?? ''),
      byChannel: byChannel,
    );
  }

  /// The per-channel tokens for [start]..[end]. Small on purpose: it is what
  /// makes a refresh skip the channels whose guide did not move.
  Future<EpgChanges> getEpgChanges({required DateTime start, required DateTime end}) async {
    final uri = Uri.parse('$_normalizedBaseUrl/epg/changes').replace(queryParameters: {
      'start': start.toUtc().millisecondsSinceEpoch.toString(),
      'end': end.toUtc().millisecondsSinceEpoch.toString(),
    });
    final response = await _send(uri);
    if (response.statusCode != 200) {
      throw PlayheadHttpException(uri, response.statusCode, response.body);
    }
    final data = jsonDecode(response.body);
    if (data is! Map) {
      throw Exception('GET /epg/changes: expected an object, got ${data.runtimeType}');
    }
    final rawChannels = data['channels'];
    return EpgChanges(
      revision: (data['revision'] as num?)?.toInt(),
      horizon: DateTime.fromMillisecondsSinceEpoch((data['horizon_ms'] as num?)?.toInt() ?? 0, isUtc: true),
      channels: {
        if (rawChannels is Map)
          for (final MapEntry(:key, :value) in rawChannels.entries) key as String: value as String,
      },
    );
  }

  /// Makes [entry] playable and labelled. With the enriched `GET /epg` this
  /// is a no-op (nothing is requested); against an older backend the missing
  /// source id / title is fetched per catalog item (bounded concurrency,
  /// cached per id), exactly as before the enrichment existed.
  Future<EpgEntry> resolveCatalog(EpgEntry entry) async {
    if (entry.isResolved) return entry;
    if (entry.isTailGroup) {
      final clips = await Future.wait(entry.clips.map((c) async {
        if (c.externalId != null) return c;
        return c.withCatalog(await getCatalogItem(c.catalogItemId));
      }));
      return entry.withClips(clips);
    }
    return entry.withCatalog(await getCatalogItem(entry.catalogItemId));
  }

  Future<CatalogItemInfo> getCatalogItem(String id) {
    final cached = _catalogItems[id];
    if (cached != null) return cached;
    final fetch = _fetchCatalogItem(id);
    _catalogItems[id] = fetch;
    // A failed lookup must not stay cached.
    fetch.catchError((Object _) {
      _catalogItems.remove(id);
      return Future<CatalogItemInfo>.error('unreachable');
    }).ignore();
    return fetch;
  }

  Future<CatalogItemInfo> _fetchCatalogItem(String id) async {
    final data = await _getJson(Uri.parse('$_normalizedBaseUrl/catalog-items/$id'));
    if (data is! Map<String, dynamic>) {
      throw Exception('GET /catalog-items/$id: expected an object, got ${data.runtimeType}');
    }
    return CatalogItemInfo.fromJson(data);
  }

  // --- Stream (audio/subtitle) selection preferences (tiers 2-4) ---
  //
  // GET /stream-preferences/config (channel/global) and /meta accept a plain
  // device token too, because the playback client applies those rules. PUT and
  // the personal /stream-preferences/me tier stay session-only (see
  // backend/internal/api/auth.go). The service never calls /me on a device.
  // See services/stream_preferences_service.dart for how a failed fetch here
  // degrades to an empty cascade instead of disrupting playback.

  Future<StreamRuleCascade> getMyStreamPreference() async {
    final data = await _getJson(Uri.parse('$_normalizedBaseUrl/stream-preferences/me'));
    if (data is! Map<String, dynamic>) {
      throw Exception('GET /stream-preferences/me: expected an object, got ${data.runtimeType}');
    }
    return StreamRuleCascade.fromJson(data['rules'] as Map<String, dynamic>? ?? const {});
  }

  /// scopeType is "global" or "channel"; scopeId is required (and only
  /// meaningful) for "channel". [timeout] bounds both the request-slot wait and
  /// the HTTP read, so a caller's short budget releases the slot too.
  Future<StreamRuleCascade> getStreamPreferenceConfig({
    required String scopeType,
    String? scopeId,
    Duration? timeout,
  }) async {
    final uri = Uri.parse('$_normalizedBaseUrl/stream-preferences/config').replace(queryParameters: {
      'scope_type': scopeType,
      'scope_id': ?scopeId,
    });
    final data = await _getJson(uri, timeout: timeout);
    if (data is! Map<String, dynamic>) {
      throw Exception('GET /stream-preferences/config: expected an object, got ${data.runtimeType}');
    }
    return StreamRuleCascade.fromJson(data['rules'] as Map<String, dynamic>? ?? const {});
  }

  Future<StreamPreferencesMeta> getStreamPreferencesMeta({Duration? timeout}) async {
    final data = await _getJson(Uri.parse('$_normalizedBaseUrl/stream-preferences/meta'), timeout: timeout);
    if (data is! Map<String, dynamic>) {
      throw Exception('GET /stream-preferences/meta: expected an object, got ${data.runtimeType}');
    }
    return StreamPreferencesMeta.fromJson(data);
  }
}
