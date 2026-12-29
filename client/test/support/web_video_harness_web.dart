// Browser helpers for the Chrome video engine tests.
import 'dart:js_interop';

import 'package:client/video/engines_web.dart';
import 'package:client/video/video_engine.dart';
import 'package:client/video/web_playback.dart';
import 'package:web/web.dart' as web;

web.HTMLVideoElement _element(VideoPlayback playback) =>
    (playback as WebVideoPlayback).debugElement;

VideoEngine? createBrowserVideoEngine() => const WebVideoEngine();
void debugMutePlayback(VideoPlayback playback) {
  // Go through the app's own mute state so an open/park cycle keeps it, like a
  // viewer who muted the output.
  (playback as UserVolumePlayback).setMuted(true);
}

double debugElementVolume(VideoPlayback playback) => _element(playback).volume;
bool debugElementMuted(VideoPlayback playback) => _element(playback).muted;
void debugAttachPlayback(VideoPlayback playback) {
  final element = _element(playback);
  if (element.parentNode == null) web.document.body?.append(element);
}
String debugElementId(VideoPlayback playback) => _element(playback).id;
bool debugSameElement(VideoPlayback a, VideoPlayback b) =>
    identical(_element(a), _element(b));
int debugLiveElementCount() => WebVideoPlayback.debugLiveElementCount;
int debugDocumentVideoCount() => web.document.querySelectorAll('video').length;
void debugPauseElement(VideoPlayback playback) => _element(playback).pause();
void debugDispatchPictureInPictureLeave(VideoPlayback playback) {
  _element(playback).dispatchEvent(web.Event('leavepictureinpicture'));
}
bool debugDisablePictureInPicture(VideoPlayback playback) =>
    _element(playback).disablePictureInPicture;

void _ensureFreezeScript() {
  if (web.document.getElementById('ptv-freeze-helper') != null) return;
  final script = web.document.createElement('script') as web.HTMLScriptElement;
  script.id = 'ptv-freeze-helper';
  script.text = r'''
window.__ptvFrozen = window.__ptvFrozen || new Map();
window.ptvTestFreezeVideo = function(attr, at) {
  var el = document.querySelector('video[data-playheadtv-video="' + attr + '"]');
  if (!el) return false;
  window.__ptvFrozen.set(attr, at);
  Object.defineProperty(el, 'currentTime', {
    configurable: true,
    get: function() { return window.__ptvFrozen.get(attr); },
    set: function(v) { window.__ptvFrozen.set(attr, v); }
  });
  Object.defineProperty(el, 'readyState', { configurable: true, get: function() { return 2; } });
  Object.defineProperty(el, 'ended', { configurable: true, get: function() { return false; } });
  return true;
};
''';
  web.document.head!.appendChild(script);
}

@JS('ptvTestFreezeVideo')
external bool _freezeVideo(String attr, double atSeconds);

/// Holds the element clock and readyState at a MediaSource-like gap state.
void debugFreezeElement(VideoPlayback playback, double atSeconds) {
  _ensureFreezeScript();
  final attr = _element(playback).getAttribute('data-playheadtv-video') ?? '';
  if (!_freezeVideo(attr, atSeconds)) {
    throw StateError('could not freeze video element $attr');
  }
}
void debugDetachElement(VideoPlayback playback) => _element(playback).remove();
int debugViewFactoryRegistrations() => WebVideoPlayback.debugViewFactoryRegistrations;
int debugRegisteredViewElements() => WebVideoPlayback.debugRegisteredViewElements;
void debugBuildView(VideoPlayback playback) {
  playback.buildView();
}

@JS('ptvTestFfmpegSessions')
external int _ffmpegSessions();

@JS('ptvTestFfmpegActiveSessions')
external int _ffmpegActiveSessions();

@JS('ptvTestFfmpegTranscodes')
external int _ffmpegTranscodes();

@JS('ptvTestFfmpegAudioIndexes')
external JSArray<JSAny?> _ffmpegAudioIndexes();

void debugInstallFfmpegStub() {
  final script = web.document.createElement('script') as web.HTMLScriptElement;
  script.text = r'''
(() => {
  window.__ptvFfmpeg = {sessions: 0, active: 0, transcodes: 0, reject: null, audioIndexes: []};
  window.ptvTestFfmpegSessions = () => window.__ptvFfmpeg.sessions;
  window.ptvTestFfmpegActiveSessions = () => window.__ptvFfmpeg.active;
  window.ptvTestFfmpegTranscodes = () => window.__ptvFfmpeg.transcodes;
  window.ptvTestFfmpegAudioIndexes = () => window.__ptvFfmpeg.audioIndexes;
  window.playheadFfmpegAvailable = true;
  window.playheadFfmpegMultithreaded = false;
  window.playheadFfmpegCreate = () => {
    window.__ptvFfmpeg.sessions++;
    window.__ptvFfmpeg.active++;
    return window.__ptvFfmpeg.sessions;
  };
  window.playheadFfmpegTranscode = (id, url, start, duration, copyVideo, maxWidth, maxHeight, videoBitrateKbps, maxFps, crf, audioIndex) => {
    window.__ptvFfmpeg.transcodes++;
    window.__ptvFfmpeg.audioIndexes.push(audioIndex);
    return new Promise((resolve, reject) => {
      if (window.__ptvFfmpeg.transcodes === 1) {
        window.__ptvFfmpeg.reject = reject;
      } else {
        reject(new Error('a second transcode must not run'));
      }
    });
  };
  window.playheadFfmpegDispose = (id) => {
    window.__ptvFfmpeg.active = Math.max(0, window.__ptvFfmpeg.active - 1);
    if (window.__ptvFfmpeg.reject) {
      const reject = window.__ptvFfmpeg.reject;
      window.__ptvFfmpeg.reject = null;
      reject(new Error('Bad state: disposed'));
    }
  };
})();
''';
  web.document.head!.appendChild(script);
}

int debugFfmpegSessions() => _ffmpegSessions();
int debugFfmpegActiveSessions() => _ffmpegActiveSessions();
int debugFfmpegTranscodes() => _ffmpegTranscodes();
List<Object?> debugFfmpegAudioIndexes() => _ffmpegAudioIndexes().toDart
    .map((value) => value.dartify())
    .toList();
