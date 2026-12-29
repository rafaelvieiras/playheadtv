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
class MdkPlayback with CanonicalTracksMixin
    implements RepointablePlayback, UserVolumePlayback {
  /// [audioUri] is a second source carrying only audio (a plugin's pair), played
  /// in step with [uri]; null is the ordinary case of one source.
  MdkPlayback.network(this._uri, [this._audioUri]) : _assetPath = null;

  /// A bundled asset (the slate): mdk resolves the Flutter asset key itself.
  MdkPlayback.asset(String path)
    : _uri = Uri.parse(path),
      _audioUri = null,
      _assetPath = path;

  // Mutable on purpose: a playback in the pool is pointed at another source
  // instead of being built again (see [repoint]).
  Uri _uri;
  Uri? _audioUri;
  String? _assetPath;

  mdk.Player? _player;

  /// The texture id, published to the widget as it becomes available: the
  /// caller builds the view once, before the native player exists.
  final ValueNotifier<int> _texture = ValueNotifier<int>(-1);

  Size _size = Size.zero;
  double _volume = 1;
  double _userVolume = 1;
  bool _muted = false;
  bool _prepared = false;

  double get _effectiveVolume =>
      _volume.clamp(0.0, 1.0) * (_muted ? 0.0 : _userVolume);

  /// Whether this player has ever had a media: a reused one has to be stopped
  /// before the next `setMedia` (see [open]).
  bool _hadMedia = false;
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
      volume: _effectiveVolume,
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
        var player = _player ??= mdk.Player();
        final reused = _hadMedia;
        _failed = false;
        _prepared = false;
        _tracks = MediaTracks.none;
        // Before the first prepare, so the demuxer reads with the window we
        // asked for and the picture is not slaved to the audio clock.
        _applyTuning(player);
        player.volume = _effectiveVolume;
        // `setMedia` is the whole hand-over: it replaces what the player is
        // playing and the `prepare` below loads it at a position, exactly as on a
        // fresh player. Stopping it first was measured to be the opposite of
        // helpful — `player.state = stopped` blocks until the read thread lets go,
        // and on a source still being read it blocked for the whole 20 s the
        // caller allows, killing the tune-in. Keeping the texture (below) is what
        // made the reuse work; nothing else is needed.
        final assetPath = _assetPath;
        final clock = Stopwatch()..start();
        if (assetPath != null) {
          player.setAsset(assetPath);
        } else {
          player.media = _uri.toString();
        }
        _hadMedia = true;
        Log.debug('mdk', 'media set in ${clock.elapsedMilliseconds}ms (reused=$reused)');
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
        // mdk cannot resize a texture it has already made ("we don't support
        // dynamic texture size change" is fvp's own comment), and asking for a
        // second one on the same player hangs. So a source whose frame size
        // differs — a 4:3 series after a 16:9 film — cannot live in a reused
        // player: it gets one of its own, which is what every tune-in did before
        // the pool existed. Measured on a real library, both happen: 1920x1080 and
        // 848x477 arrived into a 1280x720 texture.
        final frame = _frameSize(player);
        if (reused && !_sameFrameSize(frame)) {
          // Only reachable when nothing told `repoint` the size before the open
          // (a schedule without dimensions): the picture then plays inside a
          // texture of another shape, which is worth a line in the log.
          Log.warn(
            'mdk',
            'a ${frame?.width.toInt() ?? 0}x${frame?.height.toInt() ?? 0} frame '
            'in a ${_size.width.toInt()}x${_size.height.toInt()} texture: the '
            'source was not announced with a frame size',
          );
        }
        player.state = mdk.PlaybackState.paused;
        await _createTexture(player);
      }, label: label);

  Future<void> _prepareAt(mdk.Player player, Duration position) async {
    final clock = Stopwatch()..start();
    final result = await player.prepare(
      position: position.inMilliseconds,
    );
    Log.debug('mdk', 'prepare at ${position.inSeconds}s took ${clock.elapsedMilliseconds}ms (result $result)');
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
      if (_texture.value >= 0) {
        // A reused player keeps the texture it made for its first source. Asking
        // for another one is the call that never returns: measured on the
        // desktop, `updateTexture` on a player that already has one left the open
        // hanging until the caller's 20 s timeout, twice in six zaps.
        //
        // That is fine only while the frame size is the same, and `open` has
        // already seen to it: a source with another frame size gets a player of
        // its own, because mdk cannot change the size of a texture it made.
        Log.debug(
          'mdk',
          'reusing the ${_size.width.toInt()}x${_size.height.toInt()} texture '
          'for the same frame size',
        );
        return;
      }
      var id = await player.updateTexture();
      if (id < 0) {
        // `updateTexture` waits for the media to report its size and answers -1
        // when it has none yet. One retry after a beat is enough in practice, and
        // a failure is loud because it means a picture nobody can see.
        await Future<void>.delayed(const Duration(milliseconds: 250));
        id = await player.updateTexture();
      }
      if (id >= 0) {
        _texture.value = id;
        _size = await player.textureSize ?? _size;
        Log.debug(
          'mdk',
          'texture $id at ${_size.width.toInt()}x${_size.height.toInt()}',
        );
      } else {
        Log.error('mdk', 'no texture for ${_uriInline(_uri)}: audio without a picture');
        // An audio-only source has no size, and that is not an error.
        _size = Size.zero;
      }
    } catch (e) {
      // A texture that never comes is a black picture; say so instead of
      // letting the playback look healthy.
      Log.error('mdk', 'the video texture could not be created: $e');
    }
  }

  /// Whether [frame] can play in the texture this playback already has. A
  /// difference in aspect is what matters (the frame size itself only decides how
  /// many pixels the texture holds); a percent is one rounding step, not a format.
  bool _sameFrameSize(Size? frame) {
    if (frame == null || _size.width <= 0 || _size.height <= 0) return true;
    final ratio = (frame.width / frame.height) / (_size.width / _size.height);
    return (ratio - 1).abs() < 0.01;
  }

  /// Releases the native player and the texture that belongs to it.
  Future<void> _disposePlayer() async {
    final player = _player;
    _player = null;
    _texture.value = -1;
    _prepared = false;
    try {
      player?.dispose();
    } catch (e) {
      Log.debug('mdk', 'could not release the player: $e');
    }
  }

  /// The frame size of the media the player holds, as fvp computes it: the widest
  /// video stream, its pixel aspect ratio applied to the height, and the rotation
  /// swapped in. Null when the container has no picture (or has not parsed yet).
  Size? _frameSize(mdk.Player player) {
    final mdk.MediaInfo info;
    try {
      info = player.mediaInfo;
    } catch (_) {
      return null;
    }
    final videos = info.video;
    if (videos == null || videos.isEmpty) return null;
    var v = videos.first;
    for (final s in videos) {
      if (s.codec.width > v.codec.width) v = s;
    }
    final codec = v.codec;
    if (codec.width <= 0 || codec.height <= 0) return null;
    var w = codec.width.toDouble();
    var h = (codec.height / codec.par).roundToDouble();
    if (v.rotation % 180 == 90) (w, h) = (h, w);
    return Size(w, h);
  }

  MediaTracks _readTracks(mdk.Player player) {
    final mdk.MediaInfo info;
    try {
      info = player.mediaInfo;
    } catch (_) {
      return MediaTracks.none;
    }
    final audio = [
      for (final s in info.audio ?? const <mdk.AudioStreamInfo>[])
        AudioTrackInfo(
          language: _tag(s.metadata, 'language'),
          title: _tag(s.metadata, 'title'),
          codec: s.codec.codec,
          channels: s.codec.channels,
          sampleRate: s.codec.sampleRate,
          bitRate: s.codec.bitRate,
        ),
    ];
    // libmdk does not list the external source of a pair in getMediaInfo();
    // the pair still carries one real audio track, so the OSD and stream
    // rules see it.
    if (audio.isEmpty && _audioUri != null) {
      audio.add(const AudioTrackInfo(title: 'External audio'));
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
      audio: audio,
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
    _volume = volume.clamp(0.0, 1.0);
    _player?.volume = _effectiveVolume;
  }

  @override
  Future<void> setUserVolume(double volume) async {
    _userVolume = volume.clamp(0.0, 1.0).toDouble();
    _player?.volume = _effectiveVolume;
  }

  @override
  Future<void> setMuted(bool muted) async {
    _muted = muted;
    _player?.volume = _effectiveVolume;
  }

  @override
  Future<void> setLooping(bool looping) async {
    _player?.loop = looping ? -1 : 0;
  }

  /// Reads the track list from the live media when one is prepared instead of
  /// returning the snapshot taken at open: a reused player's tracks must never
  /// describe the previous source (see [park], which drops them too).
  @override
  MediaTracks get tracks {
    final player = _player;
    if (player == null || !_prepared) return _tracks;
    final live = _readTracks(player);
    if (live.video.isEmpty && live.audio.isEmpty && live.subtitle.isEmpty) {
      return _tracks;
    }
    return live;
  }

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
  Future<void> repoint({
    Uri? uri,
    Uri? audioUri,
    String? assetPath,
    Size? frameSize,
    bool localTranscode = false,
    bool localRemux = false,
  }) async {
    // The native player is kept; only where it reads from changes. `open` does
    // the work, so a repoint followed by an open is one native hand-over.
    if (uri != null) {
      _uri = uri;
      _audioUri = audioUri;
      _assetPath = null;
    } else if (assetPath != null) {
      _assetPath = assetPath;
      _uri = Uri.parse(assetPath);
      _audioUri = null;
    }
    // The previous source's tracks must not be reported for the new one while
    // it waits for its `open`.
    _tracks = MediaTracks.none;
    if (frameSize == null || _sameFrameSize(frameSize)) return;
    // The picture surface this player made is the wrong shape for the next
    // source, and mdk cannot resize it (fvp: "we don't support dynamic texture
    // size change"), nor make a second one on the same player. So this source
    // gets a player of its own, torn down here — before the open — instead of
    // after it: the open then takes the same path a tune-in always did.
    Log.debug(
      'mdk',
      'a ${frameSize.width.toInt()}x${frameSize.height.toInt()} source does not '
      'fit the ${_size.width.toInt()}x${_size.height.toInt()} texture; it gets a '
      'player of its own',
    );
    await serializeGlOp(_disposePlayer, label: 'refresh-player');
  }

  /// Pauses and silences the native player but keeps it, and keeps [_volume]:
  /// the app's level for the next source is not the zero used here.
  @override
  Future<void> park() => serializeGlOp(() async {
    final player = _player;
    if (player == null) return;
    try {
      player.state = mdk.PlaybackState.paused;
      player.volume = 0;
    } catch (e) {
      Log.debug('mdk', 'could not park the player: $e');
    }
    _prepared = false;
    _tracks = MediaTracks.none;
  }, label: 'park');

  @override
  Future<void> dispose() => serializeGlOp(_disposePlayer, label: 'dispose');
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
