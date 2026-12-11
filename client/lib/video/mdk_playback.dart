// The client's own use of libmdk, with no `video_player` plugin in the middle.
//
// Two things this buys over [FvpVideoPlayback] (`fvp_video_engine.dart`):
//
//  1. It opens the source *at a position*. The SDK takes the start position in
//     `prepare(position:)`; the plugin-based path opens at zero and seeks right
//     after, and a seek issued that early is what walks the corrupted
//     `std::set<int>` inside `FrameReaderImpl::scheduleForAll` and kills the read
//     thread with SIGSEGV — the crash that took the desktop down on 2026-12-10 and
//     2026-12-11 (see `docs/ARCHITECTURE.md`, "Client video engine"). Avoiding a
//     seek the SDK can do itself removes the whole exposure of a tune-in.
//  2. It owns its texture, so the native player's lifetime is ours to reuse: the
//     two-player pool (docs: the 0.11.0 plan) needs exactly that.
//
// Everything here is the seam in `video_engine.dart`; nothing above `lib/video/`
// mentions mdk.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:fvp/mdk.dart' as mdk;

import '../log/log.dart';
import '../util/gl_serial.dart';
import 'video_engine.dart';

/// A [VideoPlayback] over one `mdk.Player`.
class MdkPlayback implements VideoPlayback {
  /// [audioUri] is a second source carrying only audio (a plugin's pair), played
  /// in step with [uri]; null is the ordinary case of one source.
  MdkPlayback.network(this._uri, [this._audioUri]) : _assetPath = null;

  /// A bundled asset (the slate): mdk resolves the Flutter asset key itself.
  MdkPlayback.asset(String path)
    : _uri = Uri.parse(path),
      _audioUri = null,
      _assetPath = path;

  final Uri _uri;
  final Uri? _audioUri;
  final String? _assetPath;

  mdk.Player? _player;

  /// The texture id, published to the widget as it becomes available: the
  /// caller builds the view once, before the native player exists.
  final ValueNotifier<int> _texture = ValueNotifier<int>(-1);

  Size _size = Size.zero;
  double _volume = 1;
  bool _prepared = false;
  bool _failed = false;
  PlaybackTuning _tuning = const PlaybackTuning();
  MediaTracks _tracks = MediaTracks.none;

  @override
  String get source => _uri.toString();

  @override
  PlaybackState get state {
    final player = _player;
    if (player == null || !_prepared) {
      return PlaybackState.uninitialized;
    }
    final position = Duration(milliseconds: player.position);
    final duration = Duration(milliseconds: _readDuration(player));
    final status = player.mediaStatus;
    return PlaybackState(
      isInitialized: true,
      isPlaying: player.state == mdk.PlaybackState.playing,
      isBuffering:
          status.test(mdk.MediaStatus.buffering) ||
          status.test(mdk.MediaStatus.stalled),
      position: position,
      duration: duration,
      // How far ahead of the position the engine will play without waiting; the
      // app uses it to tell a frozen decoder from a source that ran out.
      bufferedUntil: position + Duration(milliseconds: player.buffered()),
      size: _size,
      volume: _volume,
      hasError: _failed,
      // mdk does not expose either counter; null is "cannot say", not zero.
    );
  }

  int _readDuration(mdk.Player player) {
    try {
      return player.mediaInfo.duration;
    } catch (_) {
      // No media loaded (or the native info is gone): a duration of zero is what
      // the seam means by "unknown", and it must never throw out of `state`.
      return 0;
    }
  }

  @override
  Future<void> open({String label = 'initialize', Duration? startAt}) =>
      serializeGlOp(() async {
        // The native player outlives one source on purpose: opening another
        // media on the same player is what the two-player pool needs (no native
        // create/destroy per tune-in, which is where the SDK corrupts its packet
        // cache). Only the engine's teardown disposes it.
        final player = _player ??= mdk.Player();
        _failed = false;
        _prepared = false;
        _tracks = MediaTracks.none;
        // Before the first prepare, so the demuxer reads with the window we
        // asked for and the picture is not slaved to the audio clock.
        _applyTuning(player);
        player.volume = _volume;
        final assetPath = _assetPath;
        if (assetPath != null) {
          player.setAsset(assetPath);
        } else {
          player.media = _uri.toString();
        }
        final audio = _audioUri;
        if (audio == null) {
          await _prepareAt(player, startAt ?? Duration.zero);
        } else {
          // Attaching the external audio *resets* the media the player
          // prepared ("setMedia … resets the external media" in the SDK docs, and
          // measured here: attaching it first left the playback silent), so the
          // pair is prepared twice — once to load the container, once at the
          // position after the audio joins. The second prepare carries the
          // position, so no seek is needed even for a pair.
          await _prepareAt(player, Duration.zero);
          player.setMedia(audio.toString(), mdk.MediaType.audio);
          player.setActiveTracks(mdk.MediaType.audio, const [0]);
          await _prepareAt(player, startAt ?? Duration.zero);
        }
        _prepared = true;
        _tracks = _readTracks(player);
        player.state = mdk.PlaybackState.paused;
        // A reused player already has a texture: `updateTexture` releases the
        // old one first, so a second open ends with exactly one texture.
        await _createTexture(player);
      }, label: label);

  Future<void> _prepareAt(mdk.Player player, Duration position) async {
    final result = await player.prepare(
      position: position.inMilliseconds,
    );
    if (result < 0) {
      _failed = true;
      throw StateError(
        'the video engine could not prepare ${_uriInline(_uri)} at '
        '${position.inSeconds}s (mdk result $result)',
      );
    }
  }

  Future<void> _createTexture(mdk.Player player) async {
    try {
      final id = await player.updateTexture();
      if (id >= 0) {
        _texture.value = id;
        _size = await player.textureSize ?? Size.zero;
      } else {
        // An audio-only source has no size, and that is not an error.
        _size = Size.zero;
      }
    } catch (e) {
      // A texture that never comes is a black picture; say so instead of
      // letting the playback look healthy.
      Log.error('mdk', 'the video texture could not be created: $e');
    }
  }

  MediaTracks _readTracks(mdk.Player player) {
    final mdk.MediaInfo info;
    try {
      info = player.mediaInfo;
    } catch (_) {
      return MediaTracks.none;
    }
    return MediaTracks(
      video: [
        for (final s in info.video ?? const <mdk.VideoStreamInfo>[])
          VideoTrackInfo(
            codec: s.codec.codec,
            profile: s.codec.profile,
            level: s.codec.level,
            width: s.codec.width,
            height: s.codec.height,
            frameRate: s.codec.frameRate,
            bitRate: s.codec.bitRate,
          ),
      ],
      audio: [
        for (final s in info.audio ?? const <mdk.AudioStreamInfo>[])
          AudioTrackInfo(
            language: _tag(s.metadata, 'language'),
            title: _tag(s.metadata, 'title'),
            codec: s.codec.codec,
            channels: s.codec.channels,
            sampleRate: s.codec.sampleRate,
            bitRate: s.codec.bitRate,
          ),
      ],
      subtitle: [
        for (final s in info.subtitle ?? const <mdk.SubtitleStreamInfo>[])
          SubtitleTrackInfo(
            language: _tag(s.metadata, 'language'),
            title: _tag(s.metadata, 'title'),
          ),
      ],
    );
  }

  @override
  Future<void> play() async {
    _player?.state = mdk.PlaybackState.playing;
  }

  @override
  Future<void> pause() async {
    _player?.state = mdk.PlaybackState.paused;
  }

  @override
  Future<void> seekTo(Duration position) async {
    final player = _player;
    if (player == null) return;
    final result = await player.seek(position: position.inMilliseconds);
    if (result < 0) {
      Log.error(
        'mdk',
        'the seek to ${position.inSeconds}s failed (mdk result $result)',
      );
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
    _player?.volume = volume;
  }

  @override
  Future<void> setLooping(bool looping) async {
    _player?.loop = looping ? -1 : 0;
  }

  @override
  MediaTracks get tracks => _tracks;

  @override
  void selectAudio(List<int> tracks) =>
      _player?.setActiveTracks(mdk.MediaType.audio, tracks);

  @override
  void selectSubtitles(List<int> tracks) =>
      _player?.setActiveTracks(mdk.MediaType.subtitle, tracks);

  @override
  void tune(PlaybackTuning tuning) {
    _tuning = tuning;
    final player = _player;
    if (player != null) _applyTuning(player);
  }

  void _applyTuning(mdk.Player player) {
    // Sync the picture to a clock, not to the audio renderer: when that sync
    // stalls, the video freezes on the last frame while the audio (already on its
    // own queue) keeps playing — the "the picture freezes and the sound goes on"
    // report. The value must be "0"/"1"; mdk calls stoi() on it.
    player.setProperty('avsync.audio', '0');
    final min = _tuning.bufferMin;
    final max = _tuning.bufferMax;
    if (min != null && max != null) {
      player.setBufferRange(
        min: min.inMilliseconds,
        max: max.inMilliseconds,
      );
    }
  }

  @override
  Widget buildView() => _MdkTexture(_texture);

  @override
  Future<void> dispose() => serializeGlOp(() async {
    final player = _player;
    _player = null;
    _prepared = false;
    try {
      player?.dispose();
    } finally {
      _texture.value = -1;
    }
  }, label: 'dispose');
}

/// The native texture, kept in a widget of its own so the id can arrive after
/// the tree already holds it.
class _MdkTexture extends StatelessWidget {
  const _MdkTexture(this.texture);

  final ValueListenable<int> texture;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: texture,
    builder: (context, id, _) =>
        id < 0 ? const SizedBox.shrink() : Texture(textureId: id),
  );
}

/// The source with anything after the host dropped: a log line must never carry
/// a token from a stream url.
String _uriInline(Uri uri) => '${uri.host}${uri.path}';

// Case-insensitive lookup into a track's ffmpeg-style metadata map: real-world
// containers are not consistent about casing.
String? _tag(Map<String, String> metadata, String key) {
  for (final entry in metadata.entries) {
    if (entry.key.toLowerCase() == key) return entry.value;
  }
  return null;
}
