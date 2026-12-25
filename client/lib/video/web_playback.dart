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

/// How often a wanted browser element is checked for real progress, and how
/// long its clock may stand still with data available before the source is
/// reloaded. A frame on screen is not proof of playback.
const Duration _playbackWatchInterval = Duration(milliseconds: 500);
const Duration _playbackAdvanceBound = Duration(milliseconds: 2500);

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
  bool _playInFlight = false;
  bool _loadingSource = false;
  bool _recovering = false;
  bool _heldByGestureLogged = false;
  int _epoch = 0;
  int _stallRecoveries = 0;
  double? _lastProgressTime;
  DateTime? _lastProgressAt;
  Timer? _playbackWatch;
  Timer? _playRetryTimer;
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
  // platform view enters the document, and a detached element can lose its
  // pending play() call (AbortError) when the view is removed and reinserted
  // during a channel switch. The app's own pause()/park() clear _wantPlay first,
  // so any pause while playback is still wanted belongs to the browser and must
  // be undone. The watchdog below also checks the clock, so a pause that never
  // reaches this listener is recovered too.
  void _onBrowserPause(web.Event _) {
    if (_disposed || _parked || !_wantPlay) return;
    if (_recovering || _loadingSource) return;
    if (_element.ended || _element.error != null || !_element.paused) return;
    scheduleMicrotask(() {
      if (_disposed || _parked || !_wantPlay) return;
      if (_recovering || _loadingSource) return;
      if (_element.ended || _element.error != null || !_element.paused) return;
      unawaited(_ensurePlaying('the browser paused the element'));
    });
  }

  Future<void> _ensurePlaying(String reason) async {
    if (_disposed || _parked || !_wantPlay) return;
    if (!_element.paused) return;
    if (!_element.isConnected) {
      _schedulePlayRetry(reason);
      return;
    }
    await _requestPlay(reason);
  }

  Future<void> _requestPlay(
    String reason, {
    bool throwOnMediaError = false,
  }) async {
    if (_disposed || _parked || !_wantPlay) return;
    if (_playInFlight) return;
    _playInFlight = true;
    try {
      await _element.play().toDart;
      if (_disposed || _parked || !_wantPlay) return;
      _playRetryTimer?.cancel();
      _playRetryTimer = null;
      _blockedByGesture.remove(this);
      _heldByGestureLogged = false;
      if (reason != 'play') {
        Log.debug('web', 'playback resumed after $reason');
      }
    } catch (e) {
      if (_element.error != null) {
        _recordError();
        if (throwOnMediaError) {
          throw StateError('the browser video player failed: $_activeError');
        }
        return;
      }
      final text = '$e';
      if (text.contains('NotAllowedError')) {
        // A browser holds unmuted autoplay back until the first tap or key. Keep
        // the source loaded and try again on the next gesture instead of treating
        // the item as broken (the channel is parked on its last frame otherwise).
        _blockedByGesture.add(this);
        _installGestureRetry();
        if (!_heldByGestureLogged) {
          _heldByGestureLogged = true;
          Log.info(
            'web',
            'the browser held playback until the next tap or key ($text)',
          );
        }
      } else {
        // The platform view can leave the document while play() is pending;
        // Chrome rejects that request with AbortError. Retry by itself once the
        // element is back instead of waiting for a gesture (the channel would
        // stay frozen on its first frame until the next tap or key).
        Log.debug('web', 'play was interrupted ($text); retrying');
        _schedulePlayRetry(reason);
      }
    } finally {
      _playInFlight = false;
    }
  }

  void _schedulePlayRetry(String reason) {
    if (_disposed || _parked || !_wantPlay) return;
    if (_playRetryTimer != null) return;
    final delay = _element.isConnected
        ? const Duration(milliseconds: 100)
        : const Duration(milliseconds: 200);
    _playRetryTimer = Timer(delay, () {
      _playRetryTimer = null;
      if (_disposed || _parked || !_wantPlay) return;
      if (_recovering || _loadingSource) return;
      if (!_element.paused) return;
      if (!_element.isConnected) {
        _schedulePlayRetry(reason);
        return;
      }
      unawaited(_requestPlay(reason));
    });
  }

  void _startPlaybackWatch() {
    _stopPlaybackWatch();
    _lastProgressTime = null;
    _lastProgressAt = null;
    _playbackWatch = Timer.periodic(
      _playbackWatchInterval,
      (_) => _checkPlayback(),
    );
  }

  void _stopPlaybackWatch() {
    _playbackWatch?.cancel();
    _playbackWatch = null;
    _playRetryTimer?.cancel();
    _playRetryTimer = null;
    _lastProgressTime = null;
    _lastProgressAt = null;
  }

  void _checkPlayback() {
    if (_disposed || _parked || !_wantPlay || !_ready) return;
    if (_recovering || _loadingSource || _element.seeking) return;
    if (_element.error != null) {
      _recordError();
      return;
    }
    if (_element.ended) return;
    final now = DateTime.now();
    if (_element.paused) {
      _lastProgressTime = null;
      _lastProgressAt = null;
      unawaited(_ensurePlaying('the browser paused the element'));
      return;
    }
    final position = _element.currentTime;
    if (!position.isFinite) return;
    if (_element.readyState < web.HTMLMediaElement.HAVE_FUTURE_DATA) {
      // Buffering, not a stuck decoder: give the buffer a fresh window.
      _lastProgressTime = position;
      _lastProgressAt = now;
      return;
    }
    final last = _lastProgressTime;
    if (last == null || (position - last).abs() > 0.02) {
      _lastProgressTime = position;
      _lastProgressAt = now;
      return;
    }
    final since = _lastProgressAt ?? now;
    if (now.difference(since) < _playbackAdvanceBound) return;
    unawaited(_recoverStalledPlayback(position));
  }

  Future<void> _recoverStalledPlayback(double position) async {
    if (_disposed ||
        _parked ||
        !_wantPlay ||
        !_ready ||
        _recovering ||
        _loadingSource) {
      return;
    }
    _recovering = true;
    final epoch = _epoch;
    _stallRecoveries++;
    Log.warn(
      'web',
      'the browser playback stopped advancing at '
          '${position.toStringAsFixed(1)}s; reloading the source '
          '(attempt $_stallRecoveries)',
    );
    try {
      await _loadSource(_sourceUrl(), 'recover');
      if (epoch != _epoch || _disposed || _parked || !_wantPlay) return;
      final duration = _element.duration;
      if (position.isFinite &&
          position > 0 &&
          duration.isFinite &&
          duration > 0) {
        _element.currentTime = math.min(
          position,
          math.max(0.0, duration - 0.05),
        );
      }
      _lastProgressTime = null;
      _lastProgressAt = null;
      await _requestPlay('the stalled source was reloaded');
    } catch (e) {
      if (_element.error != null) {
        _recordError();
      } else {
        Log.warn('web', 'could not reload the stalled browser playback: $e');
        _schedulePlayRetry('the stalled source could not be reloaded');
      }
    } finally {
      _recovering = false;
    }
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
    _epoch++;
    _stopPlaybackWatch();
    _blockedByGesture.remove(this);
    _heldByGestureLogged = false;
    _stallRecoveries = 0;
    _parked = false;
    _wantPlay = false;
    _recovering = false;
    _ready = false;
    _activeError = null;
    _reportedError = null;
    final url = _sourceUrl();
    if (url.isEmpty) throw StateError('the browser playback has no source');
    _loadingSource = true;
    try {
      await _loadSource(url, label);
    } finally {
      _loadingSource = false;
    }
  }

  Future<void> _loadSource(String url, String label) async {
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
    _epoch++;
    _stallRecoveries = 0;
    _heldByGestureLogged = false;
    _blockedByGesture.remove(this);
    _startPlaybackWatch();
    await _requestPlay('play', throwOnMediaError: true);
  }

  Future<void> _retryPlayAfterGesture() async {
    if (_disposed || !_wantPlay || _parked) return;
    await _ensurePlaying('the next tap or key');
  }

  @override
  Future<void> pause() async {
    _wantPlay = false;
    _epoch++;
    _stopPlaybackWatch();
    _blockedByGesture.remove(this);
    if (_disposed) return;
    _element.pause();
  }

  @override
  Future<void> seekTo(Duration position) async {
    if (_disposed || !_ready) return;
    final target = math.max(0, position.inMicroseconds) / 1000000.0;
    _element.currentTime = target;
    _lastProgressTime = target;
    _lastProgressAt = DateTime.now();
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
    _epoch++;
    _parked = true;
    _stopPlaybackWatch();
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
    _epoch++;
    _liveElements--;
    _stopPlaybackWatch();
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
