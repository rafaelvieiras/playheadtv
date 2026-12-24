// The browser playback: one HTMLVideoElement per player, drawn through a Flutter
// platform view. The element is created before the widget exists (the boot opens
// the source before the first frame), and a pooled player changes `src` on
// `repoint`/`open` instead of building another element.
//
// No page API is hidden behind a fake: `<video>` cannot expose multiple audio
// tracks to the app, so [tracks] is always empty and the OSD hides its track
// buttons. Probe answers (H.264/AAC MP4 supported, MKV/AC3 unsupported) happen
// in `MediaCapabilityProbe` before a player is built at all.
import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../log/log.dart';
import 'playback_capability.dart';
import 'video_engine.dart';

int _viewCounter = 0;

/// The playbacks waiting for the browser's next pointer/key gesture after the
/// autoplay policy held them back. One listener pair serves every playback.
final Set<WebVideoPlayback> _blockedByGesture = <WebVideoPlayback>{};
bool _gestureListenerInstalled = false;

void _installGestureRetry() {
  if (_gestureListenerInstalled) return;
  _gestureListenerInstalled = true;
  web.EventStreamProvider<web.Event>('pointerdown')
      .forTarget(web.window)
      .listen((_) => _retryBlockedPlaybacks());
  web.EventStreamProvider<web.Event>('keydown')
      .forTarget(web.window)
      .listen((_) => _retryBlockedPlaybacks());
}

void _retryBlockedPlaybacks() {
  final pending = List<WebVideoPlayback>.of(_blockedByGesture);
  _blockedByGesture.clear();
  for (final playback in pending) {
    if (!playback._disposed && playback._wantPlay && !playback._parked) {
      unawaited(playback._retryPlayAfterGesture());
    }
  }
}

class WebVideoPlayback implements RepointablePlayback {
  WebVideoPlayback.network(this._uri, {Uri? audioUri}) : _assetPath = null {
    _init();
    if (audioUri != null) {
      Log.debug('web', 'the browser player ignores a separate audio track');
    }
  }

  WebVideoPlayback.asset(String assetPath)
    : _uri = Uri.parse(assetPath),
      _assetPath = assetPath {
    _init();
  }

  Uri _uri;
  String? _assetPath;

  static int _liveElements = 0;

  /// `<video>` elements currently allocated (tests check the pool leaves none
  /// behind).
  @visibleForTesting
  static int get debugLiveElementCount => _liveElements;

  /// The DOM element, exposed to the Chrome tests and the browser harness.
  @visibleForTesting
  web.HTMLVideoElement get debugElement => _element;

  final web.HTMLVideoElement _element = web.HTMLVideoElement();
  final String _viewType = 'playheadtv-video-${_viewCounter++}';
  Widget? _view;
  StreamSubscription<web.Event>? _errorWatch;
  StreamSubscription<web.Event>? _pauseWatch;

  bool _ready = false;
  bool _parked = false;
  bool _disposed = false;
  bool _wantPlay = false;
  bool _resumingBrowserPause = false;
  int _browserPauseResumes = 0;
  double _volume = 1;
  Size _size = Size.zero;
  String? _activeError;
  String? _reportedError;

  void _init() {
    _liveElements++;
    _element
      ..preload = 'auto'
      ..autoplay = false
      ..controls = false
      ..muted = false
      ..playsInline = true
      ..disablePictureInPicture = true;
    _element.style
      ..width = '100%'
      ..height = '100%'
      ..objectFit = 'contain'
      ..backgroundColor = 'black'
      ..pointerEvents = 'none';
    _element.setAttribute('data-playheadtv-video', _viewType);
    _errorWatch = _element.onError.listen(_onError);
    _pauseWatch = web.EventStreamProvider<web.Event>('pause')
        .forTarget(_element)
        .listen(_onBrowserPause);
  }

  void _onError(web.Event _) => _recordError();

  // The browser can pause a playing media element on its own when the Flutter
  // platform view enters the document (the app started the source before the
  // widget mounted), leaving the channel frozen on its first frame until the
  // next programme. The app's own pause()/park() clear _wantPlay first, so a
  // pause that arrives while playback is still wanted is the browser's and
  // must be undone once the element is connected.
  void _onBrowserPause(web.Event _) {
    if (_disposed || _parked || !_wantPlay) return;
    if (!_element.isConnected || _element.ended || _element.error != null) {
      return;
    }
    if (!_element.paused || _resumingBrowserPause) return;
    if (_browserPauseResumes >= 2) return;
    _browserPauseResumes++;
    _resumingBrowserPause = true;
    scheduleMicrotask(() async {
      try {
        if (_disposed || _parked || !_wantPlay || _element.ended) return;
        if (!_element.paused || _element.error != null) return;
        await _element.play().toDart;
        Log.debug(
          'web',
          'playback resumed after the browser paused the element',
        );
      } catch (e) {
        if (_element.error != null) {
          _recordError();
        } else {
          _blockedByGesture.add(this);
          _installGestureRetry();
          Log.debug('web', 'playback still held after a browser pause ($e)');
        }
      } finally {
        _resumingBrowserPause = false;
      }
    });
  }

  String get _hostLabel => _assetPath != null ? 'asset' : _uri.host;

  @override
  String get source => _assetPath ?? _uri.toString();

  String _sourceUrl() {
    final asset = _assetPath;
    if (asset != null) return ui_web.assetManager.getAssetUrl(asset);
    return _uri.toString();
  }

  @override
  PlaybackState get state {
    final ready = _ready && !_disposed;
    final error = _activeError ?? _elementErrorText();
    final position = _currentPosition();
    final duration = _durationNow();
    final size = (_element.videoWidth > 0 && _element.videoHeight > 0)
        ? Size(_element.videoWidth.toDouble(), _element.videoHeight.toDouble())
        : _size;
    final playing = ready && !_parked && !_element.paused && !_element.ended;
    final buffering =
        ready &&
        !_parked &&
        !_element.paused &&
        !_element.ended &&
        _element.readyState < web.HTMLMediaElement.HAVE_FUTURE_DATA;
    int? dropped;
    try {
      dropped = _element.getVideoPlaybackQuality().droppedVideoFrames;
    } catch (_) {
      dropped = null;
    }
    return PlaybackState(
      isInitialized: ready,
      isPlaying: playing,
      isBuffering: buffering,
      position: position,
      duration: duration,
      bufferedUntil: _bufferedUntil(),
      size: size,
      volume: _volume,
      isEnded: ready && _element.ended,
      hasError: error != null,
      droppedVideoFrames: dropped,
    );
  }

  Duration _currentPosition() {
    final seconds = _element.currentTime;
    if (!seconds.isFinite || seconds < 0) return Duration.zero;
    return Duration(microseconds: (seconds * 1000000).round());
  }

  Duration _durationNow() {
    final seconds = _element.duration;
    if (!seconds.isFinite || seconds <= 0) return Duration.zero;
    return Duration(microseconds: (seconds * 1000000).round());
  }

  Duration? _bufferedUntil() {
    try {
      final ranges = _element.buffered;
      if (ranges.length <= 0) return null;
      final end = ranges.end(ranges.length - 1);
      if (!end.isFinite || end <= 0) return null;
      return Duration(microseconds: (end * 1000000).round());
    } catch (_) {
      return null;
    }
  }

  String? _elementErrorText() {
    final error = _element.error;
    if (error == null) return null;
    return _describeMediaError(error);
  }

  String _describeMediaError(web.MediaError error) =>
      '${_errorName(error.code)}${error.message.isEmpty ? '' : ': ${error.message}'}';

  String _errorName(int code) => switch (code) {
    web.MediaError.MEDIA_ERR_ABORTED => 'MEDIA_ERR_ABORTED',
    web.MediaError.MEDIA_ERR_NETWORK => 'MEDIA_ERR_NETWORK',
    web.MediaError.MEDIA_ERR_DECODE => 'MEDIA_ERR_DECODE',
    web.MediaError.MEDIA_ERR_SRC_NOT_SUPPORTED => 'MEDIA_ERR_SRC_NOT_SUPPORTED',
    _ => 'MEDIA_ERR_$code',
  };

  void _recordError() {
    final error = _elementErrorText();
    if (error == null) return;
    _activeError = error;
    if (error != _reportedError) {
      _reportedError = error;
      Log.error(
        'web',
        'the browser video player failed: $error (source $_hostLabel)',
      );
    }
  }

  @override
  MediaTracks get tracks => MediaTracks.none;

  @override
  Future<void> open({String label = 'initialize', Duration? startAt}) async {
    if (_disposed) throw StateError('the browser playback is disposed');
    _parked = false;
    _wantPlay = false;
    _browserPauseResumes = 0;
    _ready = false;
    _activeError = null;
    _reportedError = null;
    final url = _sourceUrl();
    if (url.isEmpty) throw StateError('the browser playback has no source');
    final settled = Completer<bool>(); // true = metadata, false = error
    final subscriptions = <StreamSubscription<web.Event>>[
      _element.onLoadedMetadata.listen((_) {
        if (!settled.isCompleted) settled.complete(true);
      }),
      _element.onError.listen((_) {
        if (!settled.isCompleted) settled.complete(false);
      }),
    ];
    final watch = Stopwatch()..start();
    try {
      _element.pause();
      _element.volume = _volume.clamp(0.0, 1.0);
      _element.src = url;
      _element.load();
      final metadata = await settled.future;
      if (!metadata) {
        _recordError();
        final error = _element.error;
        final text = error == null
            ? 'the browser could not load the source'
            : _describeMediaError(error);
        if (error != null &&
            (error.code == web.MediaError.MEDIA_ERR_DECODE ||
                error.code == web.MediaError.MEDIA_ERR_SRC_NOT_SUPPORTED)) {
          throw UnsupportedMediaException(
            'the browser cannot decode this format ($text)',
          );
        }
        throw StateError('the browser video player failed: $text');
      }
      _size = Size(
        _element.videoWidth.toDouble(),
        _element.videoHeight.toDouble(),
      );
      _ready = true;
      Log.debug(
        'web',
        '$label: loaded ${_size.width.toInt()}x${_size.height.toInt()} '
            '${_durationNow().inMilliseconds}ms in ${watch.elapsedMilliseconds}ms',
      );
    } finally {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    }
  }

  @override
  Future<void> play() async {
    if (_disposed || _parked) return;
    _wantPlay = true;
    _browserPauseResumes = 0;
    try {
      await _element.play().toDart;
    } catch (e) {
      if (_element.error != null) {
        _recordError();
        throw StateError('the browser video player failed: $_activeError');
      }
      // A browser holds unmuted autoplay back until the first tap or key. Keep
      // the source loaded and try again on the next gesture instead of treating
      // the item as broken (the channel is parked on its last frame otherwise).
      _blockedByGesture.add(this);
      _installGestureRetry();
      Log.info(
        'web',
        'the browser held playback until the next tap or key ($e)',
      );
    }
  }

  Future<void> _retryPlayAfterGesture() async {
    if (_disposed || !_wantPlay || _parked) return;
    try {
      await _element.play().toDart;
    } catch (e) {
      if (_element.error != null) {
        _recordError();
      } else {
        _blockedByGesture.add(this);
        Log.debug('web', 'playback still held by the browser ($e)');
      }
    }
  }

  @override
  Future<void> pause() async {
    _wantPlay = false;
    if (_disposed) return;
    _element.pause();
  }

  @override
  Future<void> seekTo(Duration position) async {
    if (_disposed || !_ready) return;
    final target = math.max(0, position.inMicroseconds) / 1000000.0;
    _element.currentTime = target;
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 1.0);
    if (_disposed) return;
    if (!_parked) _element.volume = _volume;
  }

  @override
  Future<void> setLooping(bool looping) async {
    if (_disposed) return;
    _element.loop = looping;
  }

  @override
  void selectAudio(List<int> tracks) {}

  @override
  void selectSubtitles(List<int> tracks) {}

  @override
  void tune(PlaybackTuning tuning) {
    // `<video>` owns its own read-ahead. Nothing in the app needs a knob here.
  }

  @override
  Widget buildView() {
    if (_view == null) {
      ui_web.platformViewRegistry.registerViewFactory(
        _viewType,
        (int viewId) => _element,
      );
      _view = HtmlElementView(
        key: ValueKey<String>(_viewType),
        viewType: _viewType,
      );
    }
    return _view!;
  }

  @override
  Future<void> repoint({
    Uri? uri,
    Uri? audioUri,
    String? assetPath,
    Size? frameSize,
  }) async {
    if (uri != null) {
      _uri = uri;
      _assetPath = null;
    } else if (assetPath != null) {
      _assetPath = assetPath;
      _uri = Uri.parse(assetPath);
    }
    if (audioUri != null) {
      Log.debug('web', 'the browser player ignores a separate audio track');
    }
  }

  @override
  Future<void> park() async {
    if (_disposed) return;
    _wantPlay = false;
    _parked = true;
    _blockedByGesture.remove(this);
    try {
      _element.pause();
      _element.volume = 0;
    } catch (e) {
      Log.debug('web', 'could not park the browser player: $e');
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _parked = true;
    _wantPlay = false;
    _liveElements--;
    _blockedByGesture.remove(this);
    await _errorWatch?.cancel();
    _errorWatch = null;
    await _pauseWatch?.cancel();
    _pauseWatch = null;
    try {
      _element.pause();
      _element.removeAttribute('src');
      _element.load();
      _element.remove();
    } catch (e) {
      Log.debug('web', 'could not release the browser player: $e');
    }
  }
}
