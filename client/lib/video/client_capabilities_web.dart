import 'client_capabilities.dart';
import 'web_ffmpeg_transcoder.dart';

const _nativeVideo = ['h264', 'vp8', 'vp9', 'av1'];
const _nativeAudio = ['aac', 'mp3', 'opus', 'vorbis', 'flac'];
const _nativeContainers = ['mp4', 'webm', 'ogg'];

const _ffmpegVideo = [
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
const _ffmpegAudio = [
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
const _ffmpegContainers = [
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
  if (webFfmpegSupported()) {
    return const ClientCapabilities(
      videoCodecs: _ffmpegVideo,
      audioCodecs: _ffmpegAudio,
      containers: _ffmpegContainers,
      directVideoCodecs: _nativeVideo,
      directAudioCodecs: _nativeAudio,
      directContainers: _nativeContainers,
      localTranscode: true,
      localRemux: true,
    );
  }
  return const ClientCapabilities(
    videoCodecs: _nativeVideo,
    audioCodecs: _nativeAudio,
    containers: _nativeContainers,
    directVideoCodecs: _nativeVideo,
    directAudioCodecs: _nativeAudio,
    directContainers: _nativeContainers,
  );
}
