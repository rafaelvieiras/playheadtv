// Abstract playback resolution for a media source: a playback client asks a
// source adapter for a direct URL or, when allowed and the item is unsupported,
// for a transcoded stream using its own codec profile. Jellyfin is the first
// implementation; Plex or another source adds a resolver here instead of
// branching the player.
import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;
import 'package:http/http.dart' as http;

import '../log/log.dart';
import '../video/client_capabilities.dart';
import '../video/language_code.dart';
import '../video/video_engine.dart';

/// The canonical item metadata a media server reports for one item: its real
/// audio/subtitle/video streams (with absolute [TrackInfo.streamIndex] values)
/// and the media source id a server-side PlaybackInfo request addresses.
@immutable
class ItemPlaybackMetadata {
  final MediaTracks tracks;
  final String? mediaSourceId;

  const ItemPlaybackMetadata({required this.tracks, this.mediaSourceId});

  static const empty = ItemPlaybackMetadata(tracks: MediaTracks.none);
}

abstract class MediaSourcePlaybackResolver {
  String get sourceType;

  Uri directStreamUri(String externalId);

  /// Reads the item's real stream list from the media server without opening
  /// a stream. Used for server transcodes (to pick and request streams) and
  /// for browser/local routes whose player cannot expose the container's
  /// tracks itself.
  Future<ItemPlaybackMetadata> itemMetadata({
    required String externalId,
    required ClientCapabilities capabilities,
  });

  Future<Uri> transcodedStreamUri({
    required String externalId,
    required Duration startAt,
    required ClientCapabilities capabilities,
    String? mediaSourceId,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
  });
}

MediaSourcePlaybackResolver? resolverForMediaSource({
  String? sourceType,
  required String jellyfinUrl,
  required String jellyfinApiKey,
  http.Client? client,
}) {
  final type = (sourceType ?? '').trim().toLowerCase();
  if (type.isEmpty || type == 'jellyfin') {
    return JellyfinPlaybackResolver(
      baseUrl: jellyfinUrl,
      apiKey: jellyfinApiKey,
      client: client,
    );
  }
  return null;
}

class JellyfinPlaybackResolver implements MediaSourcePlaybackResolver {
  JellyfinPlaybackResolver({
    required String baseUrl,
    required this.apiKey,
    http.Client? client,
  }) : baseUrl = baseUrl.endsWith('/')
           ? baseUrl.substring(0, baseUrl.length - 1)
           : baseUrl,
       _client = client ?? http.Client();

  @override
  String get sourceType => 'jellyfin';

  final String baseUrl;
  final String apiKey;
  final http.Client _client;
  String? _userId;

  Map<String, String> get _headers => {
        'Authorization': 'MediaBrowser Token="$apiKey"',
        'Accept': 'application/json',
      };

  @override
  Uri directStreamUri(String externalId) => Uri.parse(
        '$baseUrl/Videos/$externalId/stream?Static=true&ApiKey=$apiKey',
      );

  Future<String> _resolveUserId() async {
    final cached = _userId;
    if (cached != null) return cached;
    final response = await _client
        .get(Uri.parse('$baseUrl/Users'), headers: _headers)
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw StateError('jellyfin /Users answered ${response.statusCode}');
    }
    final users = jsonDecode(response.body);
    if (users is! List || users.isEmpty) {
      throw StateError('jellyfin /Users returned no users');
    }
    final first = users.first;
    if (first is! Map || first['Id'] is! String) {
      throw StateError('jellyfin /Users returned no user id');
    }
    final id = first['Id'] as String;
    _userId = id;
    return id;
  }

  Map<String, dynamic> _deviceProfile(ClientCapabilities capabilities) => {
        'Name': 'Playhead TV',
        'MaxStreamingBitrate': 8000000,
        'MaxStaticBitrate': 8000000,
        'DirectPlayProfiles': [
          {
            'Type': 'Video',
            'Container': capabilities.directContainers.join(','),
            'VideoCodec': capabilities.directVideoCodecs.join(','),
            'AudioCodec': capabilities.directAudioCodecs.join(','),
          },
        ],
        'TranscodingProfiles': [
          {
            'Type': 'Video',
            'Container': 'mp4',
            'Protocol': 'http',
            'VideoCodec': 'h264',
            'AudioCodec': 'aac',
            'Context': 'Streaming',
            'MaxAudioChannels': '2',
            'CopyTimestamps': false,
          },
        ],
        'ContainerProfiles': <Object>[],
        'CodecProfiles': <Object>[],
        // The client cannot render sidecar/embedded subtitles outside a server
        // transcode (browser <video> exposes none, native engines paint or
        // ignore them), so every subtitle format a server may offer is asked
        // for as burned-in Encode. When SubtitleStreamIndex is -1 the server
        // burns none; when it names a stream, the transcoder renders it into
        // the picture the client already plays.
        'SubtitleProfiles': [
          for (final format in _burnInSubtitleFormats)
            {'Format': format, 'Method': 'Encode'},
        ],
      };

  static const _burnInSubtitleFormats = [
    'srt',
    'subrip',
    'ass',
    'ssa',
    'vtt',
    'webvtt',
    'ttml',
    'smi',
    'sami',
    'mov_text',
    'tx3g',
    'pgs',
    'pgssub',
    'hdmv_pgs_subtitle',
    'dvdsub',
    'dvd_subtitle',
    'dvbsub',
    'dvb_subtitle',
    'dvb_teletext',
    'idx',
    'vobsub',
  ];

  Future<Map<String, dynamic>> _postPlaybackInfo({
    required String externalId,
    required Duration startAt,
    required ClientCapabilities capabilities,
    String? mediaSourceId,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    bool enableTranscoding = true,
  }) async {
    final userId = await _resolveUserId();
    final ticks = startAt.inMicroseconds * 10;
    final uri = Uri.parse(
      '$baseUrl/Items/${Uri.encodeComponent(externalId)}/PlaybackInfo',
    ).replace(queryParameters: {
      'UserId': userId,
      'StartTimeTicks': '$ticks',
      'AutoOpenLiveStream': 'true',
    });
    final body = jsonEncode({
      'DeviceProfile': _deviceProfile(capabilities),
      'MaxStreamingBitrate': 8000000,
      'StartTimeTicks': ticks,
      'AutoOpenLiveStream': true,
      // A metadata-only request asks the server for MediaSources/MediaStreams,
      // not a stream; leaving direct play enabled keeps its validation happy
      // without producing a transcoding job.
      'EnableDirectPlay': !enableTranscoding,
      'EnableDirectStream': !enableTranscoding,
      'EnableTranscoding': enableTranscoding,
      if (mediaSourceId != null && mediaSourceId.isNotEmpty)
        'MediaSourceId': mediaSourceId,
      'AudioStreamIndex': ?audioStreamIndex,
      'SubtitleStreamIndex': ?subtitleStreamIndex,
      if (subtitleStreamIndex != null && subtitleStreamIndex >= 0)
        // Image-based subtitles (PGS/VobSub) cannot be converted to a text
        // stream; burning them in is the only way the client can show them.
        'AlwaysBurnInSubtitleWhenTranscoding': true,
    });
    final response = await _client
        .post(
          uri,
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: body,
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw StateError(
        'jellyfin PlaybackInfo answered ${response.statusCode}',
      );
    }
    final data = jsonDecode(response.body);
    if (data is! Map) {
      throw StateError('jellyfin PlaybackInfo returned no object');
    }
    return Map<String, dynamic>.from(data);
  }

  @override
  Future<ItemPlaybackMetadata> itemMetadata({
    required String externalId,
    required ClientCapabilities capabilities,
  }) async {
    final data = await _postPlaybackInfo(
      externalId: externalId,
      startAt: Duration.zero,
      capabilities: capabilities,
      enableTranscoding: false,
    );
    final source = _selectMediaSource(data, null);
    if (source == null) {
      return ItemPlaybackMetadata(
        tracks: MediaTracks.none,
        mediaSourceId: null,
      );
    }
    final id = source['Id'];
    return ItemPlaybackMetadata(
      tracks: parseJellyfinMediaTracks(source['MediaStreams']),
      mediaSourceId: id is String && id.isNotEmpty ? id : null,
    );
  }

  @override
  Future<Uri> transcodedStreamUri({
    required String externalId,
    required Duration startAt,
    required ClientCapabilities capabilities,
    String? mediaSourceId,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
  }) async {
    final ticks = startAt.inMicroseconds * 10;
    final data = await _postPlaybackInfo(
      externalId: externalId,
      startAt: startAt,
      capabilities: capabilities,
      mediaSourceId: mediaSourceId,
      audioStreamIndex: audioStreamIndex,
      subtitleStreamIndex: subtitleStreamIndex,
    );
    final selected = _selectMediaSource(data, mediaSourceId, preferTranscode: true);
    final sourceId = selected?['Id'];
    final effectiveSourceId = mediaSourceId ?? (sourceId is String ? sourceId : null);
    final sources = data['MediaSources'];
    if (selected != null) {
      final transcode = selected['TranscodingUrl'];
      if (transcode is String && transcode.isNotEmpty) {
        final resolved = _withStreamSelection(
          _withStartTimeTicks(
            Uri.parse('$baseUrl/').resolve(transcode),
            ticks,
          ),
          mediaSourceId: effectiveSourceId,
          audioStreamIndex: audioStreamIndex,
          subtitleStreamIndex: subtitleStreamIndex,
        );
        Log.debug(
          'media',
          'jellyfin resolved a transcoded stream for item '
              '$externalId at ${startAt.inSeconds}s',
        );
        return resolved;
      }
    }
    if (sources is List) {
      for (final raw in sources) {
        if (raw is! Map) continue;
        final transcode = raw['TranscodingUrl'];
        if (transcode is String && transcode.isNotEmpty) {
          final resolved = _withStreamSelection(
            _withStartTimeTicks(
              Uri.parse('$baseUrl/').resolve(transcode),
              ticks,
            ),
            mediaSourceId: effectiveSourceId,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
          );
          Log.debug(
            'media',
            'jellyfin resolved a transcoded stream for item '
                '$externalId at ${startAt.inSeconds}s',
          );
          return resolved;
        }
      }
    }
    throw StateError('jellyfin returned no transcoding url for this item');
  }

  Map<String, dynamic>? _selectMediaSource(
    Map<String, dynamic> data,
    String? mediaSourceId, {
    bool preferTranscode = false,
  }) {
    final sources = data['MediaSources'];
    if (sources is! List) return null;
    Map<String, dynamic>? firstWithTranscode;
    Map<String, dynamic>? first;
    for (final raw in sources) {
      if (raw is! Map) continue;
      final source = Map<String, dynamic>.from(raw);
      first ??= source;
      final transcode = source['TranscodingUrl'];
      if (transcode is String && transcode.isNotEmpty) {
        firstWithTranscode ??= source;
      }
      final id = source['Id'];
      if (mediaSourceId != null &&
          mediaSourceId.isNotEmpty &&
          id is String &&
          id == mediaSourceId) {
        return source;
      }
    }
    if (preferTranscode) return firstWithTranscode ?? first;
    return first;
  }
}

/// Parses Jellyfin's `MediaStreams` array into the app's canonical track
/// lists. Each entry keeps its absolute `Index` (the value PlaybackInfo
/// requests address) separately from its position in the returned list, and
/// the metadata the labels and stream rules use.
MediaTracks parseJellyfinMediaTracks(Object? rawStreams) {
  final video = <VideoTrackInfo>[];
  final audio = <AudioTrackInfo>[];
  final subtitle = <SubtitleTrackInfo>[];
  if (rawStreams is! List) {
    return const MediaTracks();
  }
  for (final raw in rawStreams) {
    if (raw is! Map) continue;
    final type = (raw['Type'] as String? ?? '').trim().toLowerCase();
    final index = _intOrNull(raw['Index']);
    final language = canonicalLanguage(raw['Language'] as String?);
    final title = _nonEmptyString(raw['Title']);
    final displayTitle = _nonEmptyString(raw['DisplayTitle']);
    final codec = _nonEmptyString(raw['Codec']);
    final isDefault = raw['IsDefault'] == true;
    final isExternal = raw['IsExternal'] == true;
    final isForced = raw['IsForced'] == true;
    switch (type) {
      case 'video':
        video.add(VideoTrackInfo(
          codec: codec ?? '',
          width: _intOrZero(raw['Width']),
          height: _intOrZero(raw['Height']),
          frameRate: _doubleOrZero(raw['RealFrameRate'] ?? raw['FrameRate']),
          bitRate: _intOrZero(raw['BitRate']),
        ));
      case 'audio':
        audio.add(AudioTrackInfo(
          language: language,
          title: title,
          displayTitle: displayTitle,
          streamIndex: index,
          isDefault: isDefault,
          isExternal: isExternal,
          isForced: isForced,
          codec: codec ?? '',
          channels: _intOrZero(raw['Channels']),
          sampleRate: _intOrZero(raw['SampleRate']),
          bitRate: _intOrZero(raw['BitRate']),
        ));
      case 'subtitle':
        subtitle.add(SubtitleTrackInfo(
          language: language,
          title: title,
          displayTitle: displayTitle,
          streamIndex: index,
          isDefault: isDefault,
          isExternal: isExternal,
          isForced: isForced,
          codec: codec ?? '',
        ));
    }
  }
  return MediaTracks(video: video, audio: audio, subtitle: subtitle);
}

String? _nonEmptyString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _intOrNull(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

int _intOrZero(Object? value) => _intOrNull(value) ?? 0;

double _doubleOrZero(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value) ?? 0;
  return 0;
}

/// Makes sure the final stream request carries the requested start position.
///
/// PlaybackInfo accepts `StartTimeTicks` but Jellyfin-compatible servers can
/// answer with a TranscodingUrl that omits it, and the progressive/HLS endpoint
/// then transcodes from the first frame. The query string is edited without
/// re-encoding the rest, so commas in `TranscodeReasons` keep their shape.
Uri _withStartTimeTicks(Uri uri, int ticks) {
  if (ticks <= 0) return uri;
  return _withQueryInt(uri, 'StartTimeTicks', ticks, replaceAlways: true);
}

/// Ensures the server-produced stream URL carries the selected streams too,
/// for servers whose TranscodingUrl omits them even though PlaybackInfo got
/// them in the request body.
Uri _withStreamSelection(
  Uri uri, {
  String? mediaSourceId,
  int? audioStreamIndex,
  int? subtitleStreamIndex,
}) {
  var out = uri;
  if (mediaSourceId != null && mediaSourceId.isNotEmpty) {
    out = _setQueryString(out, 'MediaSourceId', mediaSourceId);
  }
  if (audioStreamIndex != null) {
    out = _withQueryInt(
      out,
      'AudioStreamIndex',
      audioStreamIndex,
      replaceAlways: true,
    );
  }
  if (subtitleStreamIndex != null) {
    out = _withQueryInt(
      out,
      'SubtitleStreamIndex',
      subtitleStreamIndex,
      replaceAlways: true,
    );
  }
  return out;
}

Uri _setQueryString(Uri uri, String key, String value) {
  final parts = uri.query.isEmpty ? <String>[] : uri.query.split('&');
  var found = false;
  for (var i = 0; i < parts.length; i++) {
    final name = parts[i].split('=').first;
    if (name.toLowerCase() == key.toLowerCase()) {
      parts[i] = '$key=${Uri.encodeQueryComponent(value)}';
      found = true;
    }
  }
  if (!found) parts.add('$key=${Uri.encodeQueryComponent(value)}');
  return uri.replace(query: parts.join('&'));
}

Uri _withQueryInt(Uri uri, String key, int value, {bool replaceAlways = false}) {
  final parts = uri.query.isEmpty ? <String>[] : uri.query.split('&');
  var found = false;
  for (var i = 0; i < parts.length; i++) {
    final name = parts[i].split('=').first;
    if (name.toLowerCase() == key.toLowerCase()) {
      if (!replaceAlways) return uri;
      parts[i] = '$key=$value';
      found = true;
    }
  }
  if (!found) parts.add('$key=$value');
  return uri.replace(query: parts.join('&'));
}
