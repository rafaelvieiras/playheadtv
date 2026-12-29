import 'dart:convert';

import 'package:client/media_source/playback_resolver.dart';
import 'package:client/playhead_api.dart';
import 'package:client/video/client_capabilities.dart';
import 'package:client/video/webcodecs_capability.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const caps = ClientCapabilities(
    videoCodecs: ['h264', 'hevc', 'mpeg4'],
    audioCodecs: ['aac', 'ac3'],
    containers: ['mp4', 'mkv', 'avi'],
    directVideoCodecs: ['h264'],
    directAudioCodecs: ['aac'],
    directContainers: ['mp4'],
    localTranscode: true,
    localRemux: true,
  );

  test('capability payload names codecs, containers and local transcode', () {
    final json = caps.toJson();
    expect(json['video_codecs'], ['h264', 'hevc', 'mpeg4']);
    expect(json['audio_codecs'], ['aac', 'ac3']);
    expect(json['containers'], ['mp4', 'mkv', 'avi']);
    expect(json['local_transcode'], isTrue);
    expect(json['local_remux'], isTrue);
    expect(json['webcodecs_video_decode'], isEmpty);
    expect(json['webcodecs_audio_decode'], isEmpty);
  });

  test('withWebCodecs attaches the runtime probe without changing the static profile', () {
    final probed = caps.withWebCodecs(
      const WebCodecsSupport(
        videoDecode: ['h264'],
        audioDecode: ['aac'],
      ),
    );
    expect(probed.toJson()['webcodecs_video_decode'], ['h264']);
    expect(probed.toJson()['webcodecs_audio_decode'], ['aac']);
    expect(probed.videoCodecs, caps.videoCodecs);
    expect(probed.localRemux, isTrue);
  });

  test('current capabilities on the VM report the platform decoder set', () {
    final current = ClientCapabilities.current();
    expect(current.videoCodecs, isNotEmpty);
    expect(current.audioCodecs, isNotEmpty);
    expect(current.containers, isNotEmpty);
  });

  test('Jellyfin resolver asks PlaybackInfo for a profile-matching transcode', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/Users') {
        return http.Response(jsonEncode([{'Id': 'user-1', 'Name': 'admin'}]), 200);
      }
      if (request.url.path == '/Items/item-1/PlaybackInfo') {
        return http.Response(
          jsonEncode({
            'MediaSources': [
              {
                'SupportsDirectPlay': false,
                'TranscodingUrl': '/videos/item-1/stream.mp4?ApiKey=test&MediaSourceId=item-1',
              },
            ],
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    final resolver = JellyfinPlaybackResolver(
      baseUrl: 'http://jellyfin.example/',
      apiKey: 'test',
      client: client,
    );

    final uri = await resolver.transcodedStreamUri(
      externalId: 'item-1',
      startAt: const Duration(seconds: 42),
      capabilities: caps,
    );
    expect(uri.toString(), startsWith('http://jellyfin.example/videos/item-1/stream.mp4?'));
    expect(uri.queryParameters['ApiKey'], 'test');
    // Jellyfin-compatible servers answer PlaybackInfo without echoing the
    // requested start position on TranscodingUrl; the stream URL itself has
    // to carry it or playback opens at the start of the file.
    expect(uri.queryParameters['StartTimeTicks'], '${42 * 10000000}');

    expect(requests.map((r) => r.url.path), ['/Users', '/Items/item-1/PlaybackInfo']);
    final play = requests.last;
    expect(play.method, 'POST');
    expect(play.headers['Authorization'], 'MediaBrowser Token="test"');
    expect(play.url.queryParameters['UserId'], 'user-1');
    expect(play.url.queryParameters['StartTimeTicks'], '${42 * 10000000}');
    final body = jsonDecode(play.body) as Map<String, dynamic>;
    expect(body['EnableDirectPlay'], isFalse);
    expect(body['EnableDirectStream'], isFalse);
    expect(body['EnableTranscoding'], isTrue);
    final profile = body['DeviceProfile'] as Map<String, dynamic>;
    final direct = (profile['DirectPlayProfiles'] as List).first as Map<String, dynamic>;
    expect(direct['VideoCodec'], 'h264');
    expect(direct['AudioCodec'], 'aac');
    expect(direct['Container'], 'mp4');
    final transcode = (profile['TranscodingProfiles'] as List).first as Map<String, dynamic>;
    expect(transcode['VideoCodec'], 'h264');
    expect(transcode['AudioCodec'], 'aac');
    expect(transcode['Container'], 'mp4');
    expect(transcode['Protocol'], 'http');
  });

  test('Jellyfin resolver does not duplicate StartTimeTicks when the server echoes it', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/Users') {
        return http.Response(jsonEncode([{'Id': 'user-1', 'Name': 'admin'}]), 200);
      }
      if (request.url.path == '/Items/item-1/PlaybackInfo') {
        return http.Response(
          jsonEncode({
            'MediaSources': [
              {
                'TranscodingUrl':
                    '/videos/item-1/stream.mp4?ApiKey=test&MediaSourceId=item-1&StartTimeTicks=${42 * 10000000}&TranscodeReasons=VideoCodecNotSupported,AudioCodecNotSupported',
              },
            ],
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    final resolver = JellyfinPlaybackResolver(
      baseUrl: 'http://jellyfin.example/',
      apiKey: 'test',
      client: client,
    );
    final uri = await resolver.transcodedStreamUri(
      externalId: 'item-1',
      startAt: const Duration(seconds: 42),
      capabilities: caps,
    );
    expect(uri.queryParametersAll['StartTimeTicks'], ['${42 * 10000000}']);
    expect(uri.toString(), contains('TranscodeReasons=VideoCodecNotSupported,AudioCodecNotSupported'));
  });

  test('direct URL stays the media-server stream and other sources have no resolver', () {
    final resolver = JellyfinPlaybackResolver(baseUrl: 'http://jf.example', apiKey: 'k');
    expect(
      resolver.directStreamUri('id-1').toString(),
      'http://jf.example/Videos/id-1/stream?Static=true&ApiKey=k',
    );
    expect(
      resolverForMediaSource(sourceType: 'plex', jellyfinUrl: 'http://jf', jellyfinApiKey: 'k'),
      isNull,
    );
  });

  test('EPG entries carry source transcode policy and client support across JSON', () {
    final entry = EpgEntry.fromJson({
      'id': 'e1',
      'kind': 'program',
      'catalog_item_id': 'ci1',
      'start_at': 1000,
      'end_at': 2000,
      'source_type': 'jellyfin',
      'transcode_fallback': true,
      'transcode_user_choice': true,
      'client_supports': false,
    });
    expect(entry.sourceType, 'jellyfin');
    expect(entry.transcodeFallback, isTrue);
    expect(entry.transcodeUserChoice, isTrue);
    expect(entry.clientSupports, isFalse);
    final round = EpgEntry.fromJson(entry.toJson());
    expect(round.transcodeFallback, isTrue);
    expect(round.transcodeUserChoice, isTrue);
    expect(round.clientSupports, isFalse);
    final clip = EpgClip.fromJson({
      'id': 'c1',
      'catalog_item_id': 'ci1',
      'start_at': 1000,
      'end_at': 2000,
      'transcode_fallback': true,
      'transcode_user_choice': true,
    });
    expect(clip.transcodeFallback, isTrue);
    expect(EpgClip.fromJson(clip.toJson()).transcodeUserChoice, isTrue);
  });

  test('Jellyfin resolver parses MediaStreams into canonical tracks with absolute indexes', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/Users') {
        return http.Response(jsonEncode([{'Id': 'user-1', 'Name': 'admin'}]), 200);
      }
      if (request.url.path == '/Items/item-1/PlaybackInfo') {
        return http.Response(
          jsonEncode({
            'MediaSources': [
              {
                'Id': 'source-9',
                'MediaStreams': [
                  {'Index': 0, 'Type': 'Video', 'Codec': 'h264', 'Width': 1920, 'Height': 1080},
                  {
                    'Index': 1,
                    'Type': 'Audio',
                    'Language': 'pt',
                    'Title': 'Dublado',
                    'Codec': 'aac',
                    'Channels': 2,
                    'SampleRate': 48000,
                    'IsDefault': true,
                  },
                  {
                    'Index': 2,
                    'Type': 'Audio',
                    'Language': 'eng',
                    'DisplayTitle': 'English - AC3 - 5.1',
                    'Codec': 'ac3',
                    'Channels': 6,
                  },
                  {
                    'Index': 5,
                    'Type': 'Subtitle',
                    'Language': 'eng',
                    'DisplayTitle': 'English (SRT)',
                    'Codec': 'srt',
                    'IsExternal': true,
                    'IsForced': true,
                  },
                ],
              },
            ],
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    final resolver = JellyfinPlaybackResolver(
      baseUrl: 'http://jellyfin.example',
      apiKey: 'test',
      client: client,
    );
    final metadata = await resolver.itemMetadata(
      externalId: 'item-1',
      capabilities: caps,
    );
    expect(metadata.mediaSourceId, 'source-9');
    final tracks = metadata.tracks;
    expect(tracks.video.single.width, 1920);
    expect(tracks.audio, hasLength(2));
    expect(tracks.audio.first.streamIndex, 1);
    expect(tracks.audio.first.language, 'por');
    expect(tracks.audio.first.title, 'Dublado');
    expect(tracks.audio.first.isDefault, isTrue);
    expect(tracks.audio.first.channels, 2);
    expect(tracks.audio[1].streamIndex, 2);
    expect(tracks.audio[1].displayTitle, 'English - AC3 - 5.1');
    expect(tracks.audio[1].channels, 6);
    expect(tracks.subtitle.single.streamIndex, 5);
    expect(tracks.subtitle.single.language, 'eng');
    expect(tracks.subtitle.single.codec, 'srt');
    expect(tracks.subtitle.single.isExternal, isTrue);
    expect(tracks.subtitle.single.isForced, isTrue);
    // List positions address the engine/picker; stream indexes address the
    // media server. They are deliberately not the same thing here.
    expect(tracks.audioStreamIndexAt(1), 2);
    expect(tracks.audioPositionOfStream(5), isNull);
    expect(tracks.subtitleStreamIndexAt(0), 5);
  });

  test('Jellyfin resolver sends MediaSourceId and selected stream indexes with burn-in subtitle profiles', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/Users') {
        return http.Response(jsonEncode([{'Id': 'user-1', 'Name': 'admin'}]), 200);
      }
      if (request.url.path == '/Items/item-1/PlaybackInfo') {
        return http.Response(
          jsonEncode({
            'MediaSources': [
              {
                'Id': 'source-9',
                'TranscodingUrl':
                    '/videos/item-1/stream.mp4?ApiKey=test&MediaSourceId=source-9',
              },
            ],
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    final resolver = JellyfinPlaybackResolver(
      baseUrl: 'http://jellyfin.example',
      apiKey: 'test',
      client: client,
    );
    final uri = await resolver.transcodedStreamUri(
      externalId: 'item-1',
      startAt: const Duration(seconds: 42),
      capabilities: caps,
      mediaSourceId: 'source-9',
      audioStreamIndex: 2,
      subtitleStreamIndex: 5,
    );
    final play = requests.last;
    final body = jsonDecode(play.body) as Map<String, dynamic>;
    expect(body['MediaSourceId'], 'source-9');
    expect(body['AudioStreamIndex'], 2);
    expect(body['SubtitleStreamIndex'], 5);
    expect(body['AlwaysBurnInSubtitleWhenTranscoding'], isTrue);
    final profile = body['DeviceProfile'] as Map<String, dynamic>;
    final subtitleProfiles = (profile['SubtitleProfiles'] as List).cast<Map<String, dynamic>>();
    expect(subtitleProfiles, isNotEmpty);
    expect(subtitleProfiles.every((p) => p['Method'] == 'Encode'), isTrue);
    expect(subtitleProfiles.any((p) => p['Format'] == 'srt'), isTrue);
    expect(subtitleProfiles.any((p) => p['Format'] == 'pgssub'), isTrue);
    // The stream URL carries the chosen streams and start position too.
    expect(uri.queryParameters['AudioStreamIndex'], '2');
    expect(uri.queryParameters['SubtitleStreamIndex'], '5');
    expect(uri.queryParameters['StartTimeTicks'], '${42 * 10000000}');
    expect(uri.queryParametersAll['StartTimeTicks'], ['${42 * 10000000}']);
  });

  test('Jellyfin resolver sends SubtitleStreamIndex=-1 for no subtitles and does not burn one in', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/Users') {
        return http.Response(jsonEncode([{'Id': 'user-1', 'Name': 'admin'}]), 200);
      }
      if (request.url.path == '/Items/item-1/PlaybackInfo') {
        return http.Response(
          jsonEncode({
            'MediaSources': [
              {
                'Id': 'source-9',
                'TranscodingUrl': '/videos/item-1/stream.mp4?ApiKey=test',
              },
            ],
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    final resolver = JellyfinPlaybackResolver(
      baseUrl: 'http://jellyfin.example',
      apiKey: 'test',
      client: client,
    );
    final uri = await resolver.transcodedStreamUri(
      externalId: 'item-1',
      startAt: Duration.zero,
      capabilities: caps,
      mediaSourceId: 'source-9',
      subtitleStreamIndex: -1,
    );
    final body = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(body['SubtitleStreamIndex'], -1);
    expect(body.containsKey('AlwaysBurnInSubtitleWhenTranscoding'), isFalse);
    expect(uri.queryParameters['SubtitleStreamIndex'], '-1');
  });
}
