// The host's own Media3 player, for the Android engine: one source, a plugin's
// `pair` (two addresses merged into one timeline) or an app asset, played by
// `android/app/src/main/kotlin/.../Media3Players.kt` and drawn here as a texture.
//
// It exists because the `video_player` plugin cannot express three things the app
// needs on a television: a second (audio) source, a read-ahead window, and the
// counters that say whether the picture and the sound are keeping up — dropped
// video frames and audio underruns. The subtitle track list is the fourth: it is
// what lets a stream rule match a subtitle language, and what the OSD lists.
//
// The surface offered to the app is the same as every other engine's
// ([PlaybackState], the control calls, [MediaTracks]), with the position passing
// through [PlayheadClock] so a device whose timestamps come back unusable cannot
// look like a stopped stream.
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../log/log.dart';
import 'exo_teardown.dart';
import 'language_code.dart';
import 'playhead_clock.dart';
import 'video_engine.dart';

/// The channel the Android host registers from `MainActivity`.
const MethodChannel media3Channel = MethodChannel('playheadtv/media3');

/// The playbacks that are open, by the host's handle: the channel is one for the
/// whole app, and every event names the playback it belongs to.
final Map<int, Media3Playback> _open = {};

bool _handlerInstalled = false;

void _installHandler() {
  if (_handlerInstalled) return;
  _handlerInstalled = true;
  media3Channel.setMethodCallHandler((call) async {
    final handle = _handleOf(call.arguments);
    final playback = handle == null ? null : _open[handle];
    if (playback == null) return null;
    switch (call.method) {
      case 'event':
        playback._apply(call.arguments as Map);
      case 'tracks':
        playback._applyTracks(call.arguments as Map);
      case 'cues':
        playback._applyCues(call.arguments as Map);
    }
    return null;
  });
}

int? _handleOf(Object? arguments) {
  final map = arguments;
  if (map is! Map) return null;
  final handle = map['handle'];
  return handle is int ? handle : null;
}

class Media3Playback with CanonicalTracksMixin
    implements RepointablePlayback, UserVolumePlayback, SubtitleCueSource {
  /// One of the three shapes: [video] alone, [video] with [audio], or [asset].
  Media3Playback({this.video, this.audio, this.asset})
      : assert(video != null || asset != null, 'a playback needs a video or an asset');

  // Mutable on purpose: a playback in the pool is pointed at another source and
  // handed back to the host player it already owns (see [repoint]).
  Uri? video;
  Uri? audio;
  String? asset;

  final PlayheadClock _clock = PlayheadClock();

  int? _handle;
  int _textureId = 0;
  bool _disposed = false;

  bool _ready = false;
  bool _playing = false;
  bool _buffering = false;
  bool _ended = false;
  Duration _position = Duration.zero;
  Duration _buffered = Duration.zero;
  Duration _duration = Duration.zero;
  Size _size = Size.zero;
  double _volume = 1;
  double _userVolume = 1;
  bool _muted = false;
  bool _parkedOnHost = false;
  String? _error;

  double get _effectiveVolume =>
      _volume.clamp(0.0, 1.0) * (_muted ? 0.0 : _userVolume);
  String? _reportedError;
  int _droppedFrames = 0;
  int _audioUnderruns = 0;
  bool _reportedDrops = false;

  MediaTracks _tracks = MediaTracks.none;
  final ValueNotifier<List<SubtitleCue>> _subtitleCues =
      ValueNotifier(const []);

  @override
  ValueListenable<List<SubtitleCue>> get subtitleCues => _subtitleCues;

  /// The read-ahead the app asked for. It reaches the player at create time,
  /// which is where Media3 reads it: the app tunes before it opens.
  PlaybackTuning _tuning = const PlaybackTuning();

  @override
  String get source => video?.toString() ?? (asset ?? '');

  @override
  PlaybackState get state {
    final length = trustedDuration(duration: _duration, bufferedUntil: _buffered);
    return PlaybackState(
      isInitialized: _ready,
      isPlaying: _playing,
      isBuffering: _buffering,
      position: _clock.advance(
        engine: _position,
        playing: _playing,
        bufferedUntil: _buffered,
        duration: length,
      ),
      duration: length,
      bufferedUntil: _buffered > Duration.zero ? _buffered : null,
      size: _size,
      volume: _effectiveVolume,
      hasError: _error != null,
      droppedVideoFrames: _droppedFrames,
      audioUnderruns: _audioUnderruns,
    );
  }

  @override
  MediaTracks get tracks => _tracks;

  /// Points this playback at another source: the host player keeps its surface,
  /// its texture and its decoders, and only the media item changes.
  ///
  /// The counters are rebased by the host (a dropped-frame total belongs to one
  /// playback, not to the session), and `startAt` is not honoured here for the
  /// same reason every engine's is not: the caller opens and seeks.
  @override
  Future<void> repoint({
    Uri? uri,
    Uri? audioUri,
    String? assetPath,
    Size? frameSize,
    bool localTranscode = false,
    bool localRemux = false,
  }) async {
    // The host surface is resized by the player itself (`SurfaceProducer`), so a
    // frame size is nothing this engine has to act on.
    if (uri != null) {
      video = uri;
      audio = audioUri;
      asset = null;
    } else if (assetPath != null) {
      asset = assetPath;
      video = null;
      audio = null;
    }
    // The host sends the new list with its open answer; do not report the
    // previous item's list until then.
    _tracks = MediaTracks.none;
    _subtitleCues.value = const [];
  }

  /// Pauses and silences the host player, keeping it (and its surface) alive.
  /// [_volume] is untouched: the next [open] hands it back to the player.
  @override
  Future<void> park() async {
    if (_handle == null) return;
    try {
      await media3Channel.invokeMethod<void>('pause', _arguments());
      await media3Channel.invokeMethod<void>('setVolume', _arguments({'volume': 0.0}));
      _parkedOnHost = true;
      _subtitleCues.value = const [];
    } catch (e) {
      Log.debug('media3', 'could not park the host player: $e');
    }
    _playing = false;
  }

  @override
  Future<void> open({String label = 'initialize', Duration? startAt}) async {
    _installHandler();
    _subtitleCues.value = const [];
    final reusing = _handle != null;
    try {
      final created = await media3Channel.invokeMapMethod<String, Object?>(
        reusing ? 'reopen' : 'create',
        {
          if (reusing) 'handle': _handle,
          if (video != null) 'video': video.toString(),
          if (audio != null) 'audio': audio.toString(),
          if (asset != null) 'asset': asset,
          if (_tuning.bufferMin != null) 'bufferMinMs': _tuning.bufferMin!.inMilliseconds,
          if (_tuning.bufferMax != null) 'bufferMaxMs': _tuning.bufferMax!.inMilliseconds,
        },
      );
      final handle = created?['handle'];
      final textureId = created?['textureId'];
      if (handle is! int || textureId is! int) {
        throw StateError('the host player answered without a handle');
      }
      _handle = handle;
      _textureId = textureId;
      // The level the app last asked for (composed with the viewer's volume);
      // a parked player was muted on the way in, so it always has to be sent.
      if (_effectiveVolume != 1 || _parkedOnHost) {
        await media3Channel.invokeMethod<void>('setVolume', _arguments({'volume': _effectiveVolume}));
      }
      _parkedOnHost = false;
      // The host sends the track list with the answer, so an open that returned
      // is one whose tracks are already readable.
      _applyTracks(created!);
      // The host only answers `create` once the media is ready, so an open that
      // returned is an open that happened; later samples refine this.
      _ready = true;
      _open[handle] = this;
      _error = null;
      _reportedError = null;
      _ended = false;
      _buffering = false;
      _droppedFrames = 0;
      _audioUnderruns = 0;
      _reportedDrops = false;
      _clock.restart(Duration.zero);
    } on PlatformException catch (e) {
      // The caller treats an open that throws as this item being unplayable.
      throw StateError('the host player could not open ${video ?? asset}: ${e.message}');
    }
  }

  Map<String, Object?> _arguments([Map<String, Object?> rest = const {}]) =>
      {'handle': _handle, ...rest};

  @override
  Future<void> play() async {
    if (_handle == null) return;
    await media3Channel.invokeMethod<void>('play', _arguments());
  }

  @override
  Future<void> pause() async {
    if (_handle == null) return;
    await media3Channel.invokeMethod<void>('pause', _arguments());
  }

  @override
  Future<void> seekTo(Duration position) async {
    _clock.restart(position);
    if (_handle == null) return;
    await media3Channel.invokeMethod<void>('seek', _arguments({'positionMs': position.inMilliseconds}));
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 1.0);
    if (_handle == null) return;
    await media3Channel.invokeMethod<void>('setVolume', _arguments({'volume': _effectiveVolume}));
  }

  @override
  Future<void> setUserVolume(double volume) async {
    _userVolume = volume.clamp(0.0, 1.0).toDouble();
    if (_handle == null) return;
    await media3Channel.invokeMethod<void>('setVolume', _arguments({'volume': _effectiveVolume}));
  }

  @override
  Future<void> setMuted(bool muted) async {
    _muted = muted;
    if (_handle == null) return;
    await media3Channel.invokeMethod<void>('setVolume', _arguments({'volume': _effectiveVolume}));
  }

  @override
  Future<void> setLooping(bool looping) async {
    if (_handle == null) return;
    await media3Channel.invokeMethod<void>('setLooping', _arguments({'looping': looping}));
  }

  @override
  void selectAudio(List<int> tracks) {
    if (_handle == null) return;
    unawaited(media3Channel.invokeMethod<void>('selectAudio', _arguments({'tracks': tracks})).catchError((Object e) {
      Log.warn('media3', 'could not select audio tracks $tracks', error: e);
    }));
  }

  @override
  void selectSubtitles(List<int> tracks) {
    if (_handle == null) return;
    unawaited(media3Channel.invokeMethod<void>('selectSubtitles', _arguments({'tracks': tracks})).catchError((Object e) {
      Log.warn('media3', 'could not select subtitle tracks $tracks', error: e);
    }));
  }

  @override
  void tune(PlaybackTuning tuning) {
    // Media3 reads its load control when the player is built, and the app tunes
    // before it opens, so this lands in the next `open`. A tuning that arrives
    // after the player exists is kept for the next playback instead of being
    // silently dropped.
    _tuning = tuning;
    if (_handle != null && Log.enabled(LogLevel.debug)) {
      Log.debug('media3', 'tuning after open has no effect on this playback');
    }
  }

  @override
  Widget buildView() => Texture(key: ValueKey<int>(_textureId), textureId: _textureId);

  @override
  Future<void> dispose() {
    if (_disposed) return Future<void>.value();
    _disposed = true;
    _subtitleCues.dispose();
    final handle = _handle;
    _handle = null;
    if (handle == null) return Future<void>.value();
    _open.remove(handle);
    // The host player holds decoders, so its release queues behind the others.
    return serializeExoTeardown(() async {
      try {
        await media3Channel.invokeMethod<void>('dispose', {'handle': handle});
      } catch (e) {
        Log.warn('media3', 'could not release the host player', error: e);
      }
    });
  }

  /// One state sample from the host: 200 ms apart, and at every state change.
  void _apply(Map<Object?, Object?> event) {
    final position = event['position'];
    final buffered = event['buffered'];
    final duration = event['duration'];
    final width = event['width'];
    final height = event['height'];
    _ready = event['ready'] == true;
    _playing = event['playing'] == true;
    _buffering = event['buffering'] == true;
    _ended = event['ended'] == true;
    if (position is num) _position = Duration(milliseconds: position.toInt());
    if (buffered is num) _buffered = Duration(milliseconds: buffered.toInt());
    if (duration is num) _duration = Duration(milliseconds: duration.toInt());
    if (width is num && height is num && width > 0 && height > 0) {
      _size = Size(width.toDouble(), height.toDouble());
    }
    final dropped = event['dropped'];
    if (dropped is num) _droppedFrames = dropped.toInt();
    final underruns = event['audioUnderruns'];
    if (underruns is num) _audioUnderruns = underruns.toInt();
    _noteSyncHealth();
    final error = event['error'];
    if (error is String && error.isNotEmpty && error != _reportedError) {
      _reportedError = error;
      // The host's message names the error code and the player's own words; the
      // url is reduced to its host so a token never reaches the log.
      Log.error('controller', 'the video engine failed: $error (host ${video?.host ?? 'asset'})');
    }
    _error = error is String ? error : null;
  }

  /// A picture that drops frames and a sound card that runs dry are a playback
  /// that is about to look or sound wrong, and neither is an error: they are
  /// reported once per playback, at the moment there is something to say.
  void _noteSyncHealth() {
    if (_reportedDrops || (_droppedFrames < 1 && _audioUnderruns < 1)) return;
    _reportedDrops = true;
    Log.warn(
      'media3',
      'the engine is not keeping up: dropped=$_droppedFrames audio_underruns=$_audioUnderruns '
      '(pos ${_position.inSeconds}s, buffered ${_buffered.inSeconds}s)',
    );
  }

  /// The current caption cues, pushed by the host on every cue change.
  void _applyCues(Map<Object?, Object?> message) {
    _subtitleCues.value = parseSubtitleCues(message['cues']);
  }

  /// The track list once the media is ready.
  void _applyTracks(Map<Object?, Object?> message) {
    final audio = <AudioTrackInfo>[];
    for (final raw in (message['audio'] as List? ?? const [])) {
      if (raw is! Map) continue;
      audio.add(AudioTrackInfo(
        language: canonicalLanguage(raw['language'] as String?),
        title: _nonEmpty(raw['label'] as String?),
        codec: raw['codec'] as String? ?? '',
        channels: (raw['channels'] as num?)?.toInt() ?? 0,
        sampleRate: (raw['sampleRate'] as num?)?.toInt() ?? 0,
        bitRate: (raw['bitrate'] as num?)?.toInt() ?? 0,
      ));
    }
    final videoTracks = <VideoTrackInfo>[];
    for (final raw in (message['video'] as List? ?? const [])) {
      if (raw is! Map) continue;
      videoTracks.add(VideoTrackInfo(
        codec: raw['codec'] as String? ?? '',
        width: (raw['width'] as num?)?.toInt() ?? 0,
        height: (raw['height'] as num?)?.toInt() ?? 0,
        frameRate: (raw['frameRate'] as num?)?.toDouble() ?? 0,
        bitRate: (raw['bitrate'] as num?)?.toInt() ?? 0,
      ));
    }
    final subtitles = <SubtitleTrackInfo>[];
    for (final raw in (message['subtitle'] as List? ?? const [])) {
      if (raw is! Map) continue;
      subtitles.add(SubtitleTrackInfo(
        language: canonicalLanguage(raw['language'] as String?),
        title: _nonEmpty(raw['label'] as String?),
      ));
    }
    _tracks = MediaTracks(video: videoTracks, audio: audio, subtitle: subtitles);
  }

  /// Whether the host reported a playback failure (the caller sees it through
  /// [PlaybackState] only as a position that stopped, so it is kept here).
  String? get error => _error;

  /// Whether the media reached its end.
  bool get ended => _ended;
}

String? _nonEmpty(String? value) => (value == null || value.trim().isEmpty) ? null : value;
