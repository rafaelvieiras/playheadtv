import 'dart:io' show Platform;

import 'client_capabilities.dart';

const _video = [
  'h264',
  'hevc',
  'mpeg4',
  'mpeg2video',
  'msmpeg4',
  'msmpeg4v2',
  'msmpeg4v3',
  'wmv3',
  'vc1',
  'rv40',
  'vp8',
  'vp9',
  'av1',
];
const _audio = [
  'aac',
  'ac3',
  'eac3',
  'dts',
  'dca',
  'truehd',
  'mlp',
  'mp2',
  'mp3',
  'opus',
  'vorbis',
  'flac',
  'pcm_s16le',
  'wmav2',
  'cook',
];
const _containers = [
  'mp4',
  'mov',
  'mkv',
  'matroska',
  'webm',
  'avi',
  'flv',
  'mpegts',
  'mpeg',
  'ogg',
  'rm',
  'asf',
];

ClientCapabilities currentClientCapabilities() {
  final android = Platform.isAndroid;
  final video = android
      ? const ['h264', 'hevc', 'vp8', 'vp9', 'av1', 'mpeg4']
      : _video;
  final audio = android
      ? const ['aac', 'ac3', 'eac3', 'mp3', 'opus', 'vorbis', 'flac']
      : _audio;
  return ClientCapabilities(
    videoCodecs: video,
    audioCodecs: audio,
    containers: _containers,
    directVideoCodecs: video,
    directAudioCodecs: audio,
    directContainers: _containers,
  );
}
