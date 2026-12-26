// Browser helpers for the Chrome video engine tests.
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
