// Browser helpers for the Chrome video engine tests.
import 'dart:js_interop';

import 'package:client/video/engines_web.dart';
import 'package:client/video/video_engine.dart';
import 'package:client/video/web_playback.dart';
import 'package:web/web.dart' as web;

web.HTMLVideoElement _element(VideoPlayback playback) =>
    (playback as WebVideoPlayback).debugElement;

VideoEngine? createBrowserVideoEngine() => const WebVideoEngine();
void debugMutePlayback(VideoPlayback playback) => _element(playback).muted = true;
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

void debugInstallFfmpegStub() {
  final script = web.document.createElement('script') as web.HTMLScriptElement;
  script.text = r'''
(() => {
  window.__ptvFfmpeg = {sessions: 0, active: 0, transcodes: 0, reject: null};
  window.ptvTestFfmpegSessions = () => window.__ptvFfmpeg.sessions;
  window.ptvTestFfmpegActiveSessions = () => window.__ptvFfmpeg.active;
  window.ptvTestFfmpegTranscodes = () => window.__ptvFfmpeg.transcodes;
  window.playheadFfmpegAvailable = true;
  window.playheadFfmpegCreate = () => {
    window.__ptvFfmpeg.sessions++;
    window.__ptvFfmpeg.active++;
    return window.__ptvFfmpeg.sessions;
  };
  window.playheadFfmpegTranscode = (id, url, start, duration, copyVideo) => {
    window.__ptvFfmpeg.transcodes++;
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
