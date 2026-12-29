// The browser playback: one HTMLVideoElement per player, drawn through a Flutter
// platform view. The element is created before the widget exists (the boot opens
// the source before the first frame), and a pooled player changes `src` on
// `repoint`/`open` instead of building another element.
//
// No page API is hidden behind a fake: `<video>` cannot expose the container's
// audio/subtitle tracks, so the engine's own [tracks] list stays empty. The
// player attaches the item's canonical stream metadata from PlaybackInfo
// through [CanonicalTracksMixin], so the OSD and picker show the item's real
// tracks; the local FFmpeg remux/transcode path can map a chosen audio stream,
// while a direct `<video>` source truthfully keeps its current track. Probe
// answers (H.264/AAC MP4 supported, MKV/AC3 unsupported) happen in
// `MediaCapabilityProbe` before a player is built at all.
import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../log/log.dart';
import 'picture_in_picture_policy.dart';
import 'playback_capability.dart';
import 'playback_plan.dart';
import 'video_engine.dart';
import 'web_ffmpeg_transcoder.dart';
import 'web_transcode_profile.dart';

int _viewCounter = 0;

// Every playback renders its <video> through one shared platform view type.
//
// Registering a fresh view type per playback used to leak the element: the
// Flutter web PlatformViewManager keeps its factory map forever, and the
// closure for each type captured the playback's <video>. A rapid channel
// change (the pool overflow path) then left one detached video per discarded
// player in the heap. The shared factory receives the element id through
// HtmlElementView.creationParams and looks the element up in this map, which
// dispose() clears.
const String _videoViewType = 'playheadtv-video-surface';
int _viewFactoryRegistrations = 0;
final Map<int, web.HTMLVideoElement> _viewElements = <int, web.HTMLVideoElement>{};
bool _viewFactoryRegistered = false;

Object _createSharedVideoView(int viewId, {Object? params}) {
  final element = params is int ? _viewElements[params] : null;
  return element ?? web.HTMLVideoElement();
}

void _ensureSharedVideoViewFactory() {
  if (_viewFactoryRegistered) return;
  _viewFactoryRegistered = true;
  _viewFactoryRegistrations++;
  ui_web.platformViewRegistry.registerViewFactory(
    _videoViewType,
    _createSharedVideoView,
  );
}

/// How often a wanted browser element is checked for real progress, and how
/// long its clock may stand still with data available before the source is
/// reloaded. A frame on screen is not proof of playback.
const Duration _playbackWatchInterval = Duration(milliseconds: 500);
const Duration _playbackAdvanceBound = Duration(milliseconds: 2500);

// Local FFmpeg WASM fallback: one fragmented MP4 window per worker request,
// appended to a MediaSource. The first window is small so picture can start
// quickly; later windows adapt to the measured transcoding speed.
const double _firstTranscodeWindowSeconds = 3.0;
const double _minTranscodeWindowSeconds = 2.0;
const double _maxTranscodeWindowSeconds = 8.0;
const double _transcodeAheadHighSeconds = 24.0;

/// The playbacks waiting for the browser's next pointer/key gesture after the
/// autoplay policy held them back. One listener pair serves every playback.
final Set<WebVideoPlayback> _blockedByGesture = <WebVideoPlayback>{};
bool _gestureListenerInstalled = false;

// Chrome 134+ can enter Picture-in-Picture automatically when the user switches
// tabs, but only when the page registered a Media Session
// `enterpictureinpicture` handler. One handler serves every playback: it walks
// the candidates from the most recently played to the oldest, so the channel on
// screen wins over a preloaded or decorative player. Registering the handler
// also takes precedence over Chrome 142+'s browser-initiated Auto PiP, which is
// why it stays registered even while the setting is off (the handler then does
// nothing and the browser does not open a PiP window on its own).
bool _mediaSessionPipHandlerInstalled = false;
final List<WebVideoPlayback> _pipCandidates = <WebVideoPlayback>[];

void _installMediaSessionPipHandler() {
  if (_mediaSessionPipHandlerInstalled) return;
  try {
    web.window.navigator.mediaSession.setActionHandler(
      'enterpictureinpicture',
      _handleMediaSessionEnterPictureInPicture.toJS,
    );
    _mediaSessionPipHandlerInstalled = true;
  } catch (e) {
    Log.debug('web', 'the browser does not accept the enterpictureinpicture action: $e');
  }
}

void _handleMediaSessionEnterPictureInPicture(JSAny? _) {
  for (final playback in _pipCandidates.reversed) {
    if (playback._canEnterPictureInPicture) {
      unawaited(playback._enterPictureInPicture(reason: 'the browser media session'));
      return;
    }
  }
}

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

class WebVideoPlayback
    with CanonicalTracksMixin
    implements
        RepointablePlayback,
        OpenCancellable,
        PictureInPicturePlayback,
        UserVolumePlayback {
  WebVideoPlayback.network(
    this._uri, {
    Uri? audioUri,
    bool localTranscode = false,
    bool localRemux = false,
  }) : _assetPath = null,
       _preferLocalTranscode = localTranscode,
       _preferLocalRemux = localRemux {
    _init();
    if (audioUri != null) {
      Log.debug('web', 'the browser player ignores a separate audio track');
    }
  }

  WebVideoPlayback.asset(String assetPath)
    : _uri = Uri.parse(assetPath),
      _assetPath = assetPath,
      _preferLocalTranscode = false,
      _preferLocalRemux = false {
    _init();
  }

  Uri _uri;
  String? _assetPath;
  bool _preferLocalTranscode;
  bool _preferLocalRemux;

  /// The 0-based audio stream ordinal the local FFmpeg path maps, chosen from
  /// the item's canonical tracks. Null keeps FFmpeg's default (first audio).
  int? _selectedAudioOrdinal;

  /// The ordinal the next local FFmpeg window will map; exposed to Chrome
  /// tests.
  @visibleForTesting
  int? get debugSelectedAudioOrdinal => _selectedAudioOrdinal;

  static int _liveElements = 0;

  /// `<video>` elements currently allocated (tests check the pool leaves none
  /// behind).
  @visibleForTesting
  static int get debugLiveElementCount => _liveElements;

  /// Platform-view factories registered so far. Should become 1 once any
  /// playback builds a view and never grow again; one per playback was the
  /// retention leak.
  @visibleForTesting
  static int get debugViewFactoryRegistrations => _viewFactoryRegistrations;

  /// Elements currently mapped for platform view creation/cleanup.
  @visibleForTesting
  static int get debugRegisteredViewElements => _viewElements.length;

  /// The DOM element, exposed to the Chrome tests and the browser harness.
  @visibleForTesting
  web.HTMLVideoElement get debugElement => _element;

  final web.HTMLVideoElement _element = web.HTMLVideoElement();
  final int _elementId = _viewCounter++;
  Widget? _view;
  StreamSubscription<web.Event>? _errorWatch;
  StreamSubscription<web.Event>? _pauseWatch;
  StreamSubscription<web.Event>? _pipEnterWatch;
  StreamSubscription<web.Event>? _pipLeaveWatch;
  bool _pictureInPictureAllowed = true;
  bool _pictureInPictureActive = false;
  bool _pipEnteredHidden = false;
  bool _pipExitByApp = false;
  Timer? _pipLeavePauseTimer;
  Timer? _pipExitGuardTimer;
  VoidCallback? _onPictureInPictureClosed;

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
  // The app's gain (loudness leveling, crossfades, fades, the slate). The
  // viewer's own level and mute compose on top of it; neither overwrites the
  // other.
  double _volume = 1;
  double _userVolume = 1;
  bool _muted = false;
  Size _size = Size.zero;

  double get _effectiveVolume => _volume.clamp(0.0, 1.0) * _userVolume;
  String? _activeError;
  String? _reportedError;

  bool _transcoded = false;
  WebFfmpegTranscoder? _transcoder;
  web.SourceBuffer? _sourceBuffer;
  String? _mediaObjectUrl;
  int _transcodeEpoch = 0;
  double _transcodeNextStart = 0;
  double? _transcodeSpeed;
  bool _transcodePumping = false;
  bool _transcodeAtEnd = false;
  bool _copyVideo = false;
  WebTranscodeProfile? _transcodeProfile;
  int _displayProfileHeight = 0;

  void _init() {
    _liveElements++;
    _element
      ..preload = 'auto'
      ..autoplay = false
      ..controls = false
      ..muted = _muted
      ..playsInline = true;
    _element.style
      ..width = '100%'
      ..height = '100%'
      ..objectFit = 'contain'
      ..backgroundColor = 'black'
      ..pointerEvents = 'none';
    _element.setAttribute('data-playheadtv-video', '$_videoViewType-$_elementId');
    _errorWatch = _element.onError.listen(_onError);
    _pauseWatch = web.EventStreamProvider<web.Event>('pause')
        .forTarget(_element)
        .listen(_onBrowserPause);
    _pipEnterWatch = web.EventStreamProvider<web.Event>('enterpictureinpicture')
        .forTarget(_element)
        .listen((_) {
          _pictureInPictureActive = true;
          _pipEnteredHidden = !_pageVisible();
          Log.debug('web', 'entered picture-in-picture');
        });
    _pipLeaveWatch = web.EventStreamProvider<web.Event>('leavepictureinpicture')
        .forTarget(_element)
        .listen((_) => _onPictureInPictureLeave());
    _installMediaSessionPipHandler();
    _applyPictureInPicturePolicy();
  }

  bool _pageVisible() {
    try {
      return web.document.visibilityState == 'visible';
    } catch (_) {
      return true;
    }
  }

  bool _pageHidden() {
    try {
      return web.document.hidden;
    } catch (_) {
      return false;
    }
  }

  void _onPictureInPictureLeave() {
    _pictureInPictureActive = false;
    _pipLeavePauseTimer?.cancel();
    _pipLeavePauseTimer = null;
    _pipExitGuardTimer?.cancel();
    _pipExitGuardTimer = null;
    final requestedByApp = _pipExitByApp;
    _pipExitByApp = false;
    final enteredHidden = _pipEnteredHidden;
    _pipEnteredHidden = false;
    if (enteredHidden && _pageHidden() == false) {
      Log.debug('web', 'left picture-in-picture (back to tab)');
      return;
    }
    if (shouldPauseOnPictureInPictureLeave(
      requestedByApp: requestedByApp,
      enteredWhileHidden: enteredHidden,
      pageVisible: _pageVisible(),
    )) {
      if (enteredHidden && !_pageVisible()) {
        // The back-to-tab button focuses the page around the leave event.
        // Wait one short moment before treating a hidden page as a close.
        _pipLeavePauseTimer = Timer(const Duration(milliseconds: 250), () {
          _pipLeavePauseTimer = null;
          if (_disposed || !_wantPlay) return;
          if (shouldPauseOnPictureInPictureLeave(
            requestedByApp: false,
            enteredWhileHidden: true,
            pageVisible: _pageVisible(),
          )) {
            _dispatchPictureInPictureClosed();
          }
        });
        Log.debug('web', 'left picture-in-picture (waiting to confirm close)');
        return;
      }
      _dispatchPictureInPictureClosed();
      return;
    }
    Log.debug('web', 'left picture-in-picture (back to tab)');
  }

  void _dispatchPictureInPictureClosed() {
    if (_disposed) return;
    Log.info('web', 'picture-in-picture closed; pausing playback');
    final callback = _onPictureInPictureClosed;
    if (callback != null) {
      try {
        callback();
      } catch (e) {
        Log.debug('web', 'picture-in-picture closed callback failed: $e');
      }
    } else if (_wantPlay) {
      unawaited(pause());
    }
  }

  void _applyPictureInPicturePolicy() {
    try {
      _element.disablePictureInPicture =
          !(_pictureInPictureAllowed && pictureInPictureSupported);
    } catch (_) {}
    if (!_pictureInPictureAllowed && _pictureInPictureActive) {
      unawaited(_exitPictureInPicture(reason: 'disabled in Settings'));
    }
  }

  @override
  bool get pictureInPictureSupported {
    try {
      return web.document.pictureInPictureEnabled;
    } catch (_) {
      return false;
    }
  }

  @override
  bool get pictureInPictureActive => _pictureInPictureActive;

  bool get _canEnterPictureInPicture =>
      !_disposed &&
      !_parked &&
      _wantPlay &&
      _ready &&
      _pictureInPictureAllowed &&
      pictureInPictureSupported &&
      !_pictureInPictureActive &&
      _element.isConnected &&
      _element.videoWidth > 0;

  Future<bool> _enterPictureInPicture({required String reason}) async {
    if (!_canEnterPictureInPicture) return false;
    try {
      await _element.requestPictureInPicture().toDart;
      _pictureInPictureActive = true;
      Log.info('web', 'entered picture-in-picture ($reason)');
      return true;
    } catch (e) {
      // NotAllowedError is normal on a page without a fresh user gesture or a
      // browser/site that denies PiP; leave playback exactly as it was.
      Log.debug('web', 'picture-in-picture request failed ($reason): $e');
      return false;
    }
  }

  Future<void> _exitPictureInPicture({required String reason}) async {
    if (!_pictureInPictureActive) return;
    _pipLeavePauseTimer?.cancel();
    _pipLeavePauseTimer = null;
    _pipExitByApp = true;
    _pipExitGuardTimer?.cancel();
    _pipExitGuardTimer = Timer(const Duration(seconds: 1), () {
      _pipExitByApp = false;
    });
    try {
      await web.document.exitPictureInPicture().toDart;
      _pictureInPictureActive = false;
      Log.debug('web', 'left picture-in-picture ($reason)');
    } catch (e) {
      _pictureInPictureActive = false;
      _pipExitByApp = false;
      Log.debug('web', 'could not leave picture-in-picture ($reason): $e');
    }
  }

  @override
  Future<bool> enterPictureInPicture() =>
      _enterPictureInPicture(reason: 'requested by the app');

  @override
  Future<void> exitPictureInPicture() =>
      _exitPictureInPicture(reason: 'requested by the app');

  @override
  void setPictureInPictureEnabled(bool enabled) {
    if (_disposed) return;
    _pictureInPictureAllowed = enabled;
    if (!enabled) _pipCandidates.remove(this);
    _applyPictureInPicturePolicy();
  }

  @override
  void setOnPictureInPictureClosed(VoidCallback? callback) {
    _onPictureInPictureClosed = callback;
  }

  void _onError(web.Event _) => _recordError();

  Future<void> _seekElement(double target) async {
    if (!target.isFinite || target <= 0) return;
    if (!_element.seeking) {
      _element.currentTime = target;
      if (!_element.seeking) return;
    }
    final done = Completer<void>();
    final sub = web.EventStreamProvider<web.Event>('seeked')
        .forTarget(_element)
        .listen((_) {
          if (!done.isCompleted) done.complete();
        });
    try {
      await done.future.timeout(const Duration(seconds: 5));
    } catch (_) {
      // A source slow to seek still plays from the requested point when the
      // element processes it; do not fail the open because a ready event is late.
    } finally {
      await sub.cancel();
    }
  }

  Future<void> _openTranscoded(
    String url,
    String label,
    Duration startAt, {
    bool copyVideo = false,
  }) async {
    final start = math.max(0, startAt.inMicroseconds) / 1000000.0;
    _transcoded = true;
    _copyVideo = copyVideo;
    _transcodeProfile = null;
    _displayProfileHeight = 0;
    if (!copyVideo) _resetTranscodeProfileForDisplay();
    _ready = false;
    _transcodeEpoch++;
    _transcodePumping = false;
    _transcodeAtEnd = false;
    final epoch = _transcodeEpoch;
    _disposeTranscoder();
    _clearMediaSource(detachElement: true);
    _transcoder = WebFfmpegTranscoder();
    final watch = Stopwatch()..start();
    await _setupTranscodeMedia(url, start, label, epoch);
    if (epoch != _transcodeEpoch || _disposed || _parked) return;
    Log.debug(
      'web',
      '$label: local FFmpeg ${copyVideo ? 'remux' : 'transcode'} opened '
          '${_size.width.toInt()}x${_size.height.toInt()} '
          'at ${start.toStringAsFixed(1)}s in ${watch.elapsedMilliseconds}ms',
    );
  }

  Future<void> _restartTranscodeAt(double target, String label) async {
    final epoch = ++_transcodeEpoch;
    _transcodePumping = false;
    _transcodeAtEnd = false;
    _ready = false;
    _disposeTranscoder();
    _clearMediaSource(detachElement: true);
    _transcoder = WebFfmpegTranscoder();
    final url = _sourceUrl();
    final watch = Stopwatch()..start();
    await _setupTranscodeMedia(url, target, label, epoch);
    if (epoch != _transcodeEpoch || _disposed || _parked) return;
    Log.debug(
      'web',
      '$label: local FFmpeg repositioned at '
          '${target.toStringAsFixed(1)}s in ${watch.elapsedMilliseconds}ms',
    );
    if (_wantPlay && !_parked) {
      _startTranscodePump();
      unawaited(_ensurePlaying('the local transcode was repositioned'));
    }
  }

  WebTranscodeProfile _displayTranscodeProfile() {
    var cssWidth = 0.0;
    var cssHeight = 0.0;
    try {
      final rect = _element.getBoundingClientRect();
      cssWidth = rect.width;
      cssHeight = rect.height;
    } catch (_) {}
    if (cssWidth <= 0 || cssHeight <= 0) {
      try {
        cssWidth = web.window.innerWidth.toDouble();
        cssHeight = cssWidth * 9 / 16;
      } catch (_) {
        cssWidth = 640;
        cssHeight = 360;
      }
    }
    var dpr = 1.0;
    try {
      dpr = web.window.devicePixelRatio.toDouble();
    } catch (_) {}
    return webTranscodeProfileFor(
      displayWidthCss: cssWidth,
      displayHeightCss: cssHeight,
      devicePixelRatio: dpr,
      multithreaded: webFfmpegMultithreaded(),
    );
  }

  void _resetTranscodeProfileForDisplay() {
    final profile = _displayTranscodeProfile();
    _transcodeProfile = profile;
    _displayProfileHeight = profile.maxHeight;
    Log.info('web', 'local FFmpeg transcode profile $profile');
  }

  bool _degradeTranscodeIfTooSlow() {
    final profile = _transcodeProfile;
    final speed = _transcodeSpeed;
    if (profile == null || speed == null || speed >= 0.9) return false;
    final next = profile.degraded();
    if (next == profile) return false;
    _transcodeProfile = next;
    Log.warn(
      'web',
      'local FFmpeg transcode is ${speed.toStringAsFixed(2)}x real time; '
          'lowering to $next',
    );
    return true;
  }

  Future<void> _setupTranscodeMedia(
    String url,
    double startSeconds,
    String label,
    int epoch,
  ) async {
    final transcoder = _transcoder;
    if (transcoder == null) {
      throw StateError('the local FFmpeg transcoder is missing');
    }
    final mediaSource = web.MediaSource();
    final opened = Completer<void>();
    final openSub = web.EventStreamProvider<web.Event>('sourceopen')
        .forTarget(mediaSource)
        .listen((_) {
          if (!opened.isCompleted) opened.complete();
        });
    final metadata = Completer<void>();
    final metaSub = web.EventStreamProvider<web.Event>('loadedmetadata')
        .forTarget(_element)
        .listen((_) {
          if (!metadata.isCompleted) metadata.complete();
        });
    final errorSub = web.EventStreamProvider<web.Event>('error')
        .forTarget(_element)
        .listen((_) {
          if (!metadata.isCompleted) {
            metadata.completeError(
              StateError('the browser rejected the local FFmpeg stream'),
            );
          }
        });
    try {
      final objectUrl = web.URL.createObjectURL(mediaSource);
      _mediaObjectUrl = objectUrl;
      _element.pause();
      _element.volume = _effectiveVolume;
      _element.muted = _muted;
      _element.src = objectUrl;
      _element.load();
      await opened.future.timeout(const Duration(seconds: 10));
      bool cancelled() => epoch != _transcodeEpoch || _disposed || _parked;
      if (cancelled()) return;
      final sourceBuffer = mediaSource.addSourceBuffer(webFfmpegMseMime);
      _sourceBuffer = sourceBuffer;
      final firstSeconds = _firstTranscodeWindowSeconds;
      final profile = _copyVideo ? null : _transcodeProfile;
      final chunk = await transcoder.transcode(
        url: Uri.parse(url),
        start: _secondsDuration(startSeconds),
        duration: _secondsDuration(firstSeconds),
        copyVideo: _copyVideo,
        maxHeight: profile?.maxHeight ?? 0,
        videoBitrateKbps: profile?.videoBitrateKbps ?? 0,
        maxFps: profile?.maxFps ?? 0,
        crf: profile?.crf ?? 0,
        audioIndex: _selectedAudioOrdinal ?? -1,
      );
      if (cancelled()) return;
      final firstTimelineStart = chunk.timelineStart ?? startSeconds;
      final firstTimelineEnd =
          chunk.timelineEnd ?? startSeconds + firstSeconds;
      _recordTranscodeSpeed(
        firstTimelineEnd - firstTimelineStart,
        chunk.milliseconds,
      );
      await _appendTranscodeChunk(
        sourceBuffer,
        chunk.data,
        firstTimelineStart,
        epoch,
      );
      if (cancelled()) return;
      _transcodeNextStart = firstTimelineEnd;
      _transcodeAtEnd = chunk.eof;
      await metadata.future.timeout(const Duration(seconds: 15));
      if (cancelled()) return;
      // Joining at the very end of an item can put currentTime past the
      // buffered tail (a window that stops at EOF). Keep the target inside
      // the range we actually appended, or play() waits for data that will
      // never arrive while the channel stays on its spinner.
      final bufferedEnd = _transcodeBufferedEnd();
      final target = bufferedEnd > 0 && startSeconds >= bufferedEnd
          ? math.max(firstTimelineStart, bufferedEnd - 0.05)
          : startSeconds;
      _element.currentTime = target;
      _size = Size(
        _element.videoWidth.toDouble(),
        _element.videoHeight.toDouble(),
      );
      _ready = true;
      _activeError = null;
      _reportedError = null;
      Log.debug(
        'web',
        '$label: local FFmpeg first window ${chunk.bytes}B at '
            '${startSeconds.toStringAsFixed(1)}s in ${chunk.milliseconds}ms',
      );
    } finally {
      await openSub.cancel();
      await metaSub.cancel();
      await errorSub.cancel();
    }
  }

  Future<void> _appendTranscodeChunk(
    web.SourceBuffer sourceBuffer,
    JSUint8Array data,
    double startSeconds,
    int epoch,
  ) async {
    if (epoch != _transcodeEpoch || _disposed) return;
    final done = Completer<void>();
    final endSub = web.EventStreamProvider<web.Event>('updateend')
        .forTarget(sourceBuffer)
        .listen((_) {
          if (!done.isCompleted) done.complete();
        });
    final errorSub = web.EventStreamProvider<web.Event>('error')
        .forTarget(sourceBuffer)
        .listen((_) {
          if (!done.isCompleted) {
            done.completeError(
              StateError('the browser rejected a transcoded MP4 window'),
            );
          }
        });
    try {
      sourceBuffer.timestampOffset = startSeconds;
      sourceBuffer.appendBuffer(data);
      await done.future.timeout(const Duration(seconds: 15));
    } finally {
      await endSub.cancel();
      await errorSub.cancel();
    }
  }

  void _startTranscodePump() {
    if (!_transcoded || _transcodePumping || _transcodeAtEnd) return;
    final epoch = _transcodeEpoch;
    _transcodePumping = true;
    unawaited(_pumpTranscode(epoch));
  }

  Future<void> _pumpTranscode(int epoch) async {
    try {
      while (!_disposed &&
          !_parked &&
          !_transcodeAtEnd &&
          epoch == _transcodeEpoch) {
        final transcoder = _transcoder;
        final sourceBuffer = _sourceBuffer;
        if (transcoder == null || sourceBuffer == null) break;
        if (!_wantPlay) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          continue;
        }
        final bufferedEnd = _transcodeBufferedEnd();
        final position = _element.currentTime.isFinite
            ? _element.currentTime
            : 0.0;
        if (bufferedEnd - position >= _transcodeAheadHighSeconds) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          continue;
        }
        if (!_copyVideo) {
          final displayProfile = _displayTranscodeProfile();
          if (displayProfile.maxHeight != _displayProfileHeight) {
            _displayProfileHeight = displayProfile.maxHeight;
            _transcodeProfile = displayProfile;
            final target = _element.currentTime.isFinite &&
                    _element.currentTime > 0
                ? _element.currentTime
                : _transcodeNextStart;
            Log.info(
              'web',
              'local FFmpeg display changed; using $displayProfile',
            );
            await _restartTranscodeAt(target, 'local transcode display change');
            if (!_disposed && !_parked && epoch != _transcodeEpoch) {
              _startTranscodePump();
              unawaited(_ensurePlaying('the local transcode profile changed'));
            }
            return;
          }
        }
        final start = _transcodeNextStart;
        final nextSeconds = _nextTranscodeWindowSeconds(position, bufferedEnd);
        final profile = _copyVideo ? null : _transcodeProfile;
        final chunk = await transcoder.transcode(
          url: Uri.parse(_sourceUrl()),
          start: _secondsDuration(start),
          duration: _secondsDuration(nextSeconds),
          copyVideo: _copyVideo,
          maxHeight: profile?.maxHeight ?? 0,
          videoBitrateKbps: profile?.videoBitrateKbps ?? 0,
          maxFps: profile?.maxFps ?? 0,
          crf: profile?.crf ?? 0,
          audioIndex: _selectedAudioOrdinal ?? -1,
        );
        if (_disposed || _parked || epoch != _transcodeEpoch) return;
        final timelineStart = chunk.timelineStart ?? start;
        final timelineEnd = chunk.timelineEnd ?? start + nextSeconds;
        _recordTranscodeSpeed(
          timelineEnd - timelineStart,
          chunk.milliseconds,
        );
        await _appendTranscodeChunk(
          sourceBuffer,
          chunk.data,
          timelineStart,
          epoch,
        );
        if (epoch != _transcodeEpoch) return;
        _transcodeNextStart = timelineEnd;
        if (!_copyVideo && _degradeTranscodeIfTooSlow()) {
          final target = _element.currentTime.isFinite &&
                  _element.currentTime > 0
              ? _element.currentTime
              : timelineStart;
          await _restartTranscodeAt(target, 'local transcode quality step');
          if (!_disposed && !_parked && epoch != _transcodeEpoch) {
            _startTranscodePump();
            unawaited(_ensurePlaying('the local transcode quality changed'));
          }
          return;
        }
        if (chunk.eof) {
          _transcodeAtEnd = true;
          break;
        }
        if (timelineEnd <= start) {
          Log.warn(
            'web',
            'the local FFmpeg window at ${start.toStringAsFixed(1)}s did not '
                'advance the timeline; stopping the pump',
          );
          _transcodeAtEnd = true;
          break;
        }
      }
    } catch (e) {
      if (_copyVideo && !_disposed && !_parked && epoch == _transcodeEpoch) {
        final target = _element.currentTime.isFinite && _element.currentTime > 0
            ? _element.currentTime
            : _transcodeNextStart;
        Log.warn(
          'web',
          'the local MKV remux failed at ${target.toStringAsFixed(1)}s; '
              'retrying as a local transcode: $e',
        );
        _copyVideo = false;
        _transcodeProfile = null;
        _displayProfileHeight = 0;
        _resetTranscodeProfileForDisplay();
        try {
          await _restartTranscodeAt(target, 'local remux fallback');
          if (!_disposed && !_parked && epoch != _transcodeEpoch) {
            _startTranscodePump();
            unawaited(_ensurePlaying('the local remux fell back to a transcode'));
          }
          return;
        } catch (fallbackError) {
          Log.warn('web', 'the local transcode fallback failed: $fallbackError');
        }
      }
      if (!_disposed && !_parked && epoch == _transcodeEpoch) {
        Log.warn('web', 'the local FFmpeg transcode failed: $e');
        _activeError = 'local transcode failed: $e';
      }
    } finally {
      if (epoch == _transcodeEpoch) _transcodePumping = false;
    }
  }

  double _nextTranscodeWindowSeconds(double position, double bufferedEnd) {
    final ahead = math.max(0.0, bufferedEnd - position);
    final speed = _transcodeSpeed ?? 1.0;
    final target = (ahead * speed * 0.6).clamp(
      _minTranscodeWindowSeconds,
      _maxTranscodeWindowSeconds,
    );
    return target.toDouble();
  }

  void _recordTranscodeSpeed(double durationSeconds, int milliseconds) {
    if (durationSeconds <= 0 || milliseconds <= 0) return;
    _transcodeSpeed = durationSeconds * 1000.0 / milliseconds;
  }

  double _transcodeBufferedEnd() {
    try {
      final ranges = _element.buffered;
      if (ranges.length <= 0) return 0;
      final end = ranges.end(ranges.length - 1);
      return end.isFinite ? end : 0;
    } catch (_) {
      return 0;
    }
  }

  double _bufferedAheadSeconds(double position) {
    final end = _transcodeBufferedEnd();
    return end > position ? end - position : 0;
  }

  Duration _secondsDuration(double seconds) =>
      Duration(microseconds: (seconds * 1000000).round());

  void _disposeTranscoder() {
    final transcoder = _transcoder;
    _transcoder = null;
    transcoder?.dispose();
  }

  void _clearMediaSource({required bool detachElement}) {
    _sourceBuffer = null;
    final objectUrl = _mediaObjectUrl;
    _mediaObjectUrl = null;
    if (detachElement) {
      try {
        _element.pause();
        _element.removeAttribute('src');
        _element.load();
      } catch (_) {}
    }
    if (objectUrl != null) {
      try {
        web.URL.revokeObjectURL(objectUrl);
      } catch (_) {}
    }
  }

  void _teardownTranscode() {
    _transcodeEpoch++;
    _transcodePumping = false;
    _transcoded = false;
    _transcodeAtEnd = false;
    _transcodeNextStart = 0;
    _transcodeSpeed = null;
    _transcodeProfile = null;
    _displayProfileHeight = 0;
    _disposeTranscoder();
    _clearMediaSource(detachElement: true);
  }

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
    final hasFutureData =
        _element.readyState >= web.HTMLMediaElement.HAVE_FUTURE_DATA;
    if (webStallBehindBufferedData(
      hasFutureData: hasFutureData,
      bufferedAheadSeconds: _bufferedAheadSeconds(position),
    )) {
      // Below HAVE_FUTURE_DATA but with data buffered past the clock: a
      // MediaSource gap or stuck decoder. Keep the progress timer so the
      // normal recovery below runs instead of waiting forever.
    } else if (!hasFutureData) {
      // Genuine buffering: the next transcode window has not arrived yet.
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
    if (_transcoded) {
      try {
        await _restartTranscodeAt(position, 'recover');
      } catch (e) {
        Log.warn('web', 'could not restart the local transcode: $e');
        _activeError = 'local transcode failed: $e';
      } finally {
        _recovering = false;
      }
      return;
    }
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
      // The composed level (app gain x viewer volume); mute rides on the
      // element's muted flag so this stays the level the viewer chose.
      volume: _effectiveVolume,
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

  /// `<video>` exposes no track metadata; the player attaches the item's
  /// canonical tracks when it has them (see [CanonicalTracksMixin]).
  @override
  MediaTracks get tracks => MediaTracks.none;

  @override
  Future<void> open({String label = 'initialize', Duration? startAt}) async {
    if (_disposed) throw StateError('the browser playback is disposed');
    final openEpoch = ++_epoch;
    bool cancelled() => !_openIsCurrent(openEpoch);
    _stopPlaybackWatch();
    _pipCandidates.remove(this);
    if (_pictureInPictureActive) {
      unawaited(_exitPictureInPicture(reason: 'source changed'));
    }
    _blockedByGesture.remove(this);
    _heldByGestureLogged = false;
    _stallRecoveries = 0;
    _parked = false;
    _wantPlay = false;
    _recovering = false;
    _ready = false;
    _activeError = null;
    _reportedError = null;
    _teardownTranscode();
    final url = _sourceUrl();
    if (url.isEmpty) throw StateError('the browser playback has no source');
    final start = startAt ?? Duration.zero;
    _loadingSource = true;
    try {
      if (_preferLocalRemux && _canUseTranscode()) {
        Log.info(
          'web',
          '$label: the capability probe asked for the local MKV remux',
        );
        _transcoded = true;
        try {
          await _openTranscodedOrThrow(
            url,
            label,
            start,
            openEpoch: openEpoch,
            copyVideo: true,
          );
          if (cancelled()) return;
        } on UnsupportedMediaException catch (e) {
          if (cancelled()) return;
          Log.warn(
            'web',
            '$label: the local MKV remux failed; retrying as a local '
                'transcode: $e',
          );
          _activeError = null;
          _reportedError = null;
          _transcoded = true;
          await _openTranscodedOrThrow(
            url,
            label,
            start,
            openEpoch: openEpoch,
          );
          if (cancelled()) return;
        }
      } else if (_preferLocalTranscode && _canUseTranscode()) {
        Log.info(
          'web',
          '$label: the capability probe asked for the local FFmpeg WASM '
              'transcode',
        );
        _transcoded = true;
        await _openTranscodedOrThrow(
          url,
          label,
          start,
          openEpoch: openEpoch,
        );
        if (cancelled()) return;
      } else {
        try {
          await _loadSource(url, label, startAt: start);
          if (cancelled()) return;
        } on UnsupportedMediaException {
          if (cancelled()) return;
          if (!_canUseTranscode()) rethrow;
          Log.info(
            'web',
            '$label: the browser cannot decode this format; using the local '
                'FFmpeg WASM transcode',
          );
          _activeError = null;
          _reportedError = null;
          _transcoded = true;
          await _openTranscodedOrThrow(
            url,
            label,
            start,
            openEpoch: openEpoch,
          );
          if (cancelled()) return;
        }
      }
    } on UnsupportedMediaException {
      if (cancelled()) return;
      rethrow;
    } on StateError {
      if (cancelled()) return;
      rethrow;
    } finally {
      if (openEpoch == _epoch) _loadingSource = false;
    }
  }

  bool _openIsCurrent(int openEpoch) =>
      !_disposed && !_parked && openEpoch == _epoch;

  Future<void> _openTranscodedOrThrow(
    String url,
    String label,
    Duration start, {
    required int openEpoch,
    bool copyVideo = false,
  }) async {
    try {
      await _openTranscoded(url, label, start, copyVideo: copyVideo);
    } catch (e) {
      // A newer open, park or dispose already tore this attempt down. Do not
      // tear down again (the newer open may own the transcoder now) and do
      // not report a format failure that is only the cancellation.
      if (!_openIsCurrent(openEpoch)) return;
      _teardownTranscode();
      throw UnsupportedMediaException(
        'local FFmpeg could not transcode this format ($e)',
      );
    }
  }

  bool _canUseTranscode() {
    if (_assetPath != null) return false;
    final scheme = _uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && webFfmpegSupported();
  }

  Future<void> _loadSource(
    String url,
    String label, {
    Duration startAt = Duration.zero,
  }) async {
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
      _element.volume = _effectiveVolume;
      _element.muted = _muted;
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
      final target = math.max(0, startAt.inMicroseconds) / 1000000.0;
      if (target > 0) {
        await _seekElement(target);
      }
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
    _pipCandidates.remove(this);
    _pipCandidates.add(this);
    _epoch++;
    _stallRecoveries = 0;
    _heldByGestureLogged = false;
    _blockedByGesture.remove(this);
    _startPlaybackWatch();
    if (_transcoded) _startTranscodePump();
    await _requestPlay('play', throwOnMediaError: true);
  }

  Future<void> _retryPlayAfterGesture() async {
    if (_disposed || !_wantPlay || _parked) return;
    await _ensurePlaying('the next tap or key');
  }

  @override
  Future<void> pause() async {
    _wantPlay = false;
    _pipCandidates.remove(this);
    if (_pictureInPictureActive) {
      unawaited(_exitPictureInPicture(reason: 'paused'));
    }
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
    if (_transcoded) {
      await _restartTranscodeAt(target, 'seek');
      _lastProgressTime = target;
      _lastProgressAt = DateTime.now();
      return;
    }
    _element.currentTime = target;
    _lastProgressTime = target;
    _lastProgressAt = DateTime.now();
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0.0, 1.0);
    if (_disposed) return;
    if (!_parked) _element.volume = _effectiveVolume;
  }

  @override
  Future<void> setUserVolume(double volume) async {
    _userVolume = volume.clamp(0.0, 1.0);
    if (_disposed) return;
    if (!_parked) _element.volume = _effectiveVolume;
  }

  @override
  Future<void> setMuted(bool muted) async {
    _muted = muted;
    if (_disposed) return;
    _element.muted = _muted;
  }

  @override
  Future<void> setLooping(bool looping) async {
    if (_disposed) return;
    _element.loop = looping;
  }

  /// Selects the 0-based audio stream ordinal the local FFmpeg path maps. A
  /// browser `<video>` playing a direct source cannot switch audio tracks, so
  /// this only changes a local remux/transcode; if one is already playing it
  /// restarts at the current position with the chosen stream. The player
  /// decides whether this route supports it and tells the viewer when it does
  /// not (see main.dart).
  @override
  void selectAudio(List<int> tracks) {
    final next = tracks.isEmpty || tracks.first < 0 ? null : tracks.first;
    if (next == _selectedAudioOrdinal) return;
    _selectedAudioOrdinal = next;
    if (_transcoded && _ready && !_disposed && !_parked) {
      final position = _element.currentTime.isFinite
          ? _element.currentTime
          : 0.0;
      unawaited(_restartTranscodeAt(position, 'audio track change'));
    }
  }

  @override
  void selectSubtitles(List<int> tracks) {}

  @override
  void tune(PlaybackTuning tuning) {
    // `<video>` owns its own read-ahead. Nothing in the app needs a knob here.
  }

  @override
  Widget buildView() {
    if (_view == null) {
      _ensureSharedVideoViewFactory();
      _viewElements[_elementId] = _element;
      _view = HtmlElementView(
        key: ValueKey<int>(_elementId),
        viewType: _videoViewType,
        creationParams: _elementId,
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
    bool localTranscode = false,
    bool localRemux = false,
  }) async {
    if (uri != null) {
      _uri = uri;
      _assetPath = null;
    } else if (assetPath != null) {
      _assetPath = assetPath;
      _uri = Uri.parse(assetPath);
    }
    _preferLocalTranscode = localTranscode;
    _preferLocalRemux = localRemux;
    // A pooled player pointed at another item must not keep applying the
    // previous item's audio choice; the caller sets the new item's selection
    // before open when its canonical metadata provides one.
    _selectedAudioOrdinal = null;
    canonicalTracks = null;
    if (audioUri != null) {
      Log.debug('web', 'the browser player ignores a separate audio track');
    }
  }

  @override
  Future<void> park() async {
    if (_disposed) return;
    _wantPlay = false;
    _pipCandidates.remove(this);
    if (_pictureInPictureActive) {
      unawaited(_exitPictureInPicture(reason: 'parked'));
    }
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
    _teardownTranscode();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _parked = true;
    _wantPlay = false;
    _pipCandidates.remove(this);
    _epoch++;
    _pipLeavePauseTimer?.cancel();
    _pipLeavePauseTimer = null;
    _pipExitGuardTimer?.cancel();
    _pipExitGuardTimer = null;
    _viewElements.remove(_elementId);
    _liveElements--;
    _stopPlaybackWatch();
    _blockedByGesture.remove(this);
    if (_pictureInPictureActive) {
      await _exitPictureInPicture(reason: 'disposed');
    }
    _teardownTranscode();
    await _errorWatch?.cancel();
    _errorWatch = null;
    await _pauseWatch?.cancel();
    _pauseWatch = null;
    await _pipEnterWatch?.cancel();
    _pipEnterWatch = null;
    await _pipLeaveWatch?.cancel();
    _pipLeaveWatch = null;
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
