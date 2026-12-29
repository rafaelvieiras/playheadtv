// Abstract playback resolution for a media source: a playback client asks a
// source adapter for a direct URL or, when allowed and the item is unsupported,
// for a transcoded stream using its own codec profile. Jellyfin is the first
// implementation; Plex or another source adds a resolver here instead of
// branching the player.
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../log/log.dart';
import '../video/client_capabilities.dart';

abstract class MediaSourcePlaybackResolver {
  String get sourceType;

  Uri directStreamUri(String externalId);

  Future<Uri> transcodedStreamUri({
    required String externalId,
    required Duration startAt,
    required ClientCapabilities capabilities,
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
        'SubtitleProfiles': <Object>[],
      };

  @override
  Future<Uri> transcodedStreamUri({
    required String externalId,
    required Duration startAt,
    required ClientCapabilities capabilities,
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
      'EnableDirectPlay': false,
      'EnableDirectStream': false,
      'EnableTranscoding': true,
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
    final sources = data['MediaSources'];
    if (sources is List) {
      for (final raw in sources) {
        if (raw is! Map) continue;
        final transcode = raw['TranscodingUrl'];
        if (transcode is String && transcode.isNotEmpty) {
          final resolved = _withStartTimeTicks(
            Uri.parse('$baseUrl/').resolve(transcode),
            ticks,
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

/// Makes sure the final stream request carries the requested start position.
///
/// PlaybackInfo accepts `StartTimeTicks` but Jellyfin-compatible servers can
/// answer with a TranscodingUrl that omits it, and the progressive/HLS endpoint
/// then transcodes from the first frame. The query string is edited without
/// re-encoding the rest, so commas in `TranscodeReasons` keep their shape.
Uri _withStartTimeTicks(Uri uri, int ticks) {
  if (ticks <= 0) return uri;
  final parts = uri.query.isEmpty ? <String>[] : uri.query.split('&');
  var replaced = false;
  for (var i = 0; i < parts.length; i++) {
    final key = parts[i].split('=').first;
    if (key.toLowerCase() == 'starttimeticks') {
      parts[i] = 'StartTimeTicks=$ticks';
      replaced = true;
    }
  }
  if (!replaced) parts.add('StartTimeTicks=$ticks');
  return uri.replace(query: parts.join('&'));
}
}
