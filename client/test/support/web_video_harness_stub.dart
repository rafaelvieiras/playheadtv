// VM stand-in for the Chrome-only video engine harness (the tests skip on the
// VM before calling any of these).
import 'package:client/video/video_engine.dart';

VideoEngine? createBrowserVideoEngine() => null;
void debugMutePlayback(VideoPlayback playback) {}
double debugElementVolume(VideoPlayback playback) => 0;
bool debugElementMuted(VideoPlayback playback) => false;
void debugAttachPlayback(VideoPlayback playback) {}
String debugElementId(VideoPlayback playback) => '';
bool debugSameElement(VideoPlayback a, VideoPlayback b) => false;
int debugLiveElementCount() => 0;
int debugDocumentVideoCount() => 0;
void debugPauseElement(VideoPlayback playback) {}
void debugDispatchPictureInPictureLeave(VideoPlayback playback) {}
bool debugDisablePictureInPicture(VideoPlayback playback) => false;
void debugFreezeElement(VideoPlayback playback, double atSeconds) {}
void debugDetachElement(VideoPlayback playback) {}
int debugViewFactoryRegistrations() => 0;
int debugRegisteredViewElements() => 0;
void debugBuildView(VideoPlayback playback) {}
void debugInstallFfmpegStub() {}
int debugFfmpegSessions() => 0;
int debugFfmpegActiveSessions() => 0;
int debugFfmpegTranscodes() => 0;
List<Object?> debugFfmpegAudioIndexes() => const [];
