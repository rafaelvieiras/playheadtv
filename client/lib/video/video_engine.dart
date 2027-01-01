// The app's seam over the video engine. Everything outside `lib/video/` talks
// to these types and never to a concrete engine's (`fvp`, `video_player`)
// API, so adding or swapping an engine (e.g. ExoPlayer on Android TV) is one
// new implementation of [VideoEngine], not a hunt through the player, the
// mosaic and the overlays.
//
// The surface is what the app really uses, not a superset: open/dispose, play
// control, position/duration, the track list and the choice of tracks, the
// rendering widget, and `tune` for engine-specific knobs. A test
// (`test/video_engine_boundary_test.dart`) fails if another file imports an
// engine package.
import 'package:flutter/foundation.dart';

import 'package:flutter/widgets.dart';

import 'engines_native.dart' if (dart.library.js_interop) 'engines_web.dart';

/// A point-in-time snapshot of a playback. Cheap to read; never cached by the
/// callers beyond one build/sample.
@immutable
class PlaybackState {
  final bool isInitialized;
  final bool isPlaying;
  final bool isBuffering;
  final Duration position;
  final Duration duration;

  /// How far ahead the engine has buffered, or null when it cannot say.
  final Duration? bufferedUntil;

  /// The video frame size in pixels; [Size.zero] until the first frame is known.
  final Size size;
  final double volume;

  /// Whether the engine reached the end of the media (an engine that does not
  /// report it leaves this false; the schedule timers drive the change).
  final bool isEnded;

  /// The engine gave up on this source. It stays false while it retries on its
  /// own, so a true here means the controller will not play this item without
  /// being opened again.
  final bool hasError;

  /// Video frames the engine dropped since the playback opened, or null when the
  /// engine cannot say (the `video_player` plugin cannot). A picture that drops
  /// frames is the first sign of an audio/video pair drifting apart, and it never
  /// shows up as an error.
  final int? droppedVideoFrames;

  /// Times the audio sink asked for samples and had none: audible as a click or
  /// a gap, invisible everywhere else.
  final int? audioUnderruns;

  const PlaybackState({
    this.isInitialized = false,
    this.isPlaying = false,
    this.isBuffering = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.bufferedUntil,
    this.size = Size.zero,
    this.volume = 1,
    this.isEnded = false,
    this.hasError = false,
    this.droppedVideoFrames,
    this.audioUnderruns,
  });

  static const PlaybackState uninitialized = PlaybackState();
}

/// What the app needs to know about one audio/subtitle track. The engine maps
/// its own metadata (ffmpeg-style tags, case-insensitive) into these fields; a
/// media server's PlaybackInfo streams fill the same shape, including the
/// absolute [streamIndex] that a server transcode request addresses.
@immutable
class TrackInfo {
  /// The `language` tag (e.g. `por`), when the container carries one.
  final String? language;

  /// The `title` tag (e.g. "Director's Commentary"), when present.
  final String? title;

  /// A ready-to-show label from the media server (Jellyfin `DisplayTitle`),
  /// when it sent one.
  final String? displayTitle;

  /// The absolute stream index in the media source (Jellyfin
  /// `MediaStream.Index`), not the position in the app's track list. Only a
  /// media-server metadata source sets it; list positions address the engine,
  /// this addresses the server.
  final int? streamIndex;

  final bool isDefault;
  final bool isExternal;
  final bool isForced;

  const TrackInfo({
    this.language,
    this.title,
    this.displayTitle,
    this.streamIndex,
    this.isDefault = false,
    this.isExternal = false,
    this.isForced = false,
  });
}

@immutable
class VideoTrackInfo {
  final String codec;
  final int profile;
  final int level;
  final int width;
  final int height;
  final double frameRate;

  /// Declared bit rate in bits per second.
  final int bitRate;

  const VideoTrackInfo({
    this.codec = '',
    this.profile = 0,
    this.level = 0,
    this.width = 0,
    this.height = 0,
    this.frameRate = 0,
    this.bitRate = 0,
  });
}

@immutable
class AudioTrackInfo extends TrackInfo {
  final String codec;
  final int channels;
  final int sampleRate;

  /// Declared bit rate in bits per second.
  final int bitRate;

  const AudioTrackInfo({
    super.language,
    super.title,
    super.displayTitle,
    super.streamIndex,
    super.isDefault,
    super.isExternal,
    super.isForced,
    this.codec = '',
    this.channels = 0,
    this.sampleRate = 0,
    this.bitRate = 0,
  });
}

@immutable
class SubtitleTrackInfo extends TrackInfo {
  final String codec;

  const SubtitleTrackInfo({
    super.language,
    super.title,
    super.displayTitle,
    super.streamIndex,
    super.isDefault,
    super.isExternal,
    super.isForced,
    this.codec = '',
  });
}

/// One caption cue painted by the app over the video. Media3 engines deliver
/// text and bitmap cues through [SubtitleCueSource]; engines that draw their
/// own subtitles (libmdk/fvp) do not expose cues this way.
@immutable
class SubtitleCue {
  final String? text;
  final Uint8List? imageBytes;
  final int imageWidth;
  final int imageHeight;

  const SubtitleCue.text(String this.text)
      : imageBytes = null,
        imageWidth = 0,
        imageHeight = 0;

  const SubtitleCue.image(
    Uint8List this.imageBytes, {
    required this.imageWidth,
    required this.imageHeight,
  }) : text = null;
}

/// Parses the `cues` payload sent by the Android Media3 host players.
List<SubtitleCue> parseSubtitleCues(Object? raw) {
  if (raw is! List) return const [];
  final cues = <SubtitleCue>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final text = item['text'];
    if (text is String && text.trim().isNotEmpty) {
      cues.add(SubtitleCue.text(text));
    }
    final image = item['image'];
    final bytes = image is Uint8List
        ? image
        : (image is List<int> ? Uint8List.fromList(image) : null);
    if (bytes != null && bytes.isNotEmpty) {
      final width = (item['width'] as num?)?.toInt() ?? 0;
      final height = (item['height'] as num?)?.toInt() ?? 0;
      cues.add(SubtitleCue.image(bytes, imageWidth: width, imageHeight: height));
    }
  }
  return cues;
}

/// A playback that reports timed caption cues for the app to paint over the
/// video surface. Media3 cannot draw cues into its texture surface, so the
/// Android host forwards them here and the player page renders them.
abstract interface class SubtitleCueSource {
  ValueListenable<List<SubtitleCue>> get subtitleCues;
}

/// The tracks of an opened media. [audio] and [subtitle] are in the order the
/// `selectAudio`/`selectSubtitles` indexes address: an index is the 0-based
/// position within that list, never the container's absolute stream number.
@immutable
class MediaTracks {
  final List<VideoTrackInfo> video;
  final List<AudioTrackInfo> audio;
  final List<SubtitleTrackInfo> subtitle;

  const MediaTracks({
    this.video = const [],
    this.audio = const [],
    this.subtitle = const [],
  });

  static const MediaTracks none = MediaTracks();

  /// The media-server stream index of the audio track at [position] in
  /// [audio], or null when that track did not come from media-server metadata.
  int? audioStreamIndexAt(int position) =>
      position >= 0 && position < audio.length
          ? audio[position].streamIndex
          : null;

  /// The media-server stream index of the subtitle track at [position] in
  /// [subtitle], or null when that track did not come from media-server
  /// metadata.
  int? subtitleStreamIndexAt(int position) =>
      position >= 0 && position < subtitle.length
          ? subtitle[position].streamIndex
          : null;

  /// The position in [audio] whose stream index is [streamIndex], or null.
  int? audioPositionOfStream(int streamIndex) {
    for (var i = 0; i < audio.length; i++) {
      if (audio[i].streamIndex == streamIndex) return i;
    }
    return null;
  }

  /// The position in [subtitle] whose stream index is [streamIndex], or null.
  int? subtitlePositionOfStream(int streamIndex) {
    for (var i = 0; i < subtitle.length; i++) {
      if (subtitle[i].streamIndex == streamIndex) return i;
    }
    return null;
  }
}

/// Engine-specific tuning, applied after a playback is opened. An engine
/// ignores what it does not support and adds any workaround of its own here
/// (the call sites never hardcode an engine's property names).
@immutable
class PlaybackTuning {
  /// Read-ahead window: playback starts/resumes once [bufferMin] is buffered
  /// and the engine reads on up to [bufferMax]. Null leaves the engine's own.
  final Duration? bufferMin;
  final Duration? bufferMax;

  const PlaybackTuning({this.bufferMin, this.bufferMax});
}

/// One media being played (or being prepared). The app holds two of them for
/// the crossfade, plus the slate and the mosaic preview.
abstract class VideoPlayback {
  /// Where it plays from (a URL or an asset path); for diagnostics and tests.
  String get source;

  PlaybackState get state;

  /// Opens the media. The engine serializes whatever native work needs it, so
  /// callers just await. [label] only names the step in the logs.
  ///
  /// [startAt] is where the playback should begin (the middle of a programme, a
  /// tune-in). Only an engine whose [VideoEngine.opensAtPosition] is true honours
  /// it here; any other one ignores it and the caller seeks, which is why the
  /// flag exists: a seek immediately after an open is a different, and on libmdk
  /// a dangerous, native path.
  Future<void> open({String label = 'initialize', Duration? startAt});

  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setLooping(bool looping);

  /// The tracks of the opened media ([MediaTracks.none] until it is open).
  MediaTracks get tracks;

  /// Plays the audio tracks at these [tracks] positions (see [MediaTracks]).
  void selectAudio(List<int> tracks);

  /// Shows the subtitle tracks at these positions; an empty list shows none.
  void selectSubtitles(List<int> tracks);

  void tune(PlaybackTuning tuning);

  /// The widget that draws the frames. Built once per playback and placed in
  /// the tree through [VideoSurface], so it is never rebuilt by a state change.
  Widget buildView();

  /// Releases the playback. The engine serializes native teardown itself.
  Future<void> dispose();
}

/// A playback that can carry canonical item tracks from the media server.
///
/// A server-side transcode carries only the one audio track it was asked for,
/// and a browser `<video>` exposes no track list at all; both would otherwise
/// show a synthetic or empty list in the OSD and the track picker. The
/// canonical list rides on the playback object so every existing reader of
/// `tracks` (OSD, phone OSD, debug overlay, track picker) has one source of
/// truth through [effectiveTracksOf].
abstract interface class CanonicalTrackPlayback {
  MediaTracks? get canonicalTracks;
  set canonicalTracks(MediaTracks? value);

  /// The canonical item tracks when known, else the engine's own list.
  MediaTracks get effectiveTracks;
}

/// Shared implementation of [CanonicalTrackPlayback]; the class supplies
/// [tracks].
mixin CanonicalTracksMixin implements CanonicalTrackPlayback {
  MediaTracks? _canonicalTracks;

  @override
  MediaTracks? get canonicalTracks => _canonicalTracks;

  @override
  set canonicalTracks(MediaTracks? value) => _canonicalTracks = value;

  @override
  MediaTracks get effectiveTracks => _canonicalTracks ?? tracks;

  MediaTracks get tracks;
}

/// The tracks the app should show/select for [playback]: canonical item tracks
/// when the engine/player attached them, else the engine's own list.
MediaTracks effectiveTracksOf(VideoPlayback playback) {
  if (playback is CanonicalTrackPlayback) {
    return (playback as CanonicalTrackPlayback).effectiveTracks;
  }
  return playback.tracks;
}

/// Attaches or clears the canonical item tracks on [playback] when the engine
/// supports the seam. Clearing is as important as setting: pooled playbacks are
/// reused for the next item.
void setCanonicalTracks(VideoPlayback playback, MediaTracks? tracks) {
  if (playback is CanonicalTrackPlayback) {
    (playback as CanonicalTrackPlayback).canonicalTracks = tracks;
  }
}

/// A playback whose engine owns the native player, so it can be given another
/// source instead of being released and built again: what the two-player pool
/// (`lib/video/playback_pool.dart`) reuses.
///
/// Only the engines that keep their own player implement this — libmdk through
/// `MdkPlayback`, and the host Media3 player. The ones built on the
/// `video_player` plugin cannot: its controller takes its url in the constructor
/// and has no way to be pointed elsewhere, so the pool creates and disposes
/// around them exactly as the code did before there was a pool.
/// Marker for a playback whose [dispose] safely aborts an in-flight [open].
///
/// The channel player disposes such a playback as soon as a newer switch
/// supersedes its generation, instead of waiting for the open to time out: the
/// pool slot is freed immediately and the engine stops its work (on the web
/// that aborts the FFmpeg range fetch and terminates the worker).
abstract interface class OpenCancellable {}

/// A playback whose volume can carry the viewer's own level and mute switch
/// on top of the gain the player computes (loudness leveling, crossfades,
/// fades and the slate).
///
/// [VideoPlayback.setVolume] stays the app's gain; an engine that implements
/// this composes it with the user's level and keeps both across park/open and
/// source changes. Engines without it simply play at the app gain.
abstract interface class UserVolumePlayback {
  /// Sets the viewer's level, `0..1`, without changing the app gain.
  Future<void> setUserVolume(double volume);

  /// Mutes or unmutes the output without losing either volume.
  Future<void> setMuted(bool muted);
}

/// A playback whose platform can show the video in an always-on-top window
/// (the web `<video>` element). Platforms without PiP simply do not implement
/// it, so the player can ask without branching on the engine name.
abstract interface class PictureInPicturePlayback {
  bool get pictureInPictureSupported;
  bool get pictureInPictureActive;

  /// Enters Picture-in-Picture when the browser allows it. Returns whether the
  /// request succeeded; a rejected request (no user gesture, no metadata yet)
  /// is false, never an exception.
  Future<bool> enterPictureInPicture();

  /// Leaves Picture-in-Picture if this playback is in it.
  Future<void> exitPictureInPicture();

  /// Allows or forbids both the explicit request and the browser's automatic
  /// PiP for this playback (Settings -> Playback -> Picture-in-picture).
  void setPictureInPictureEnabled(bool enabled);

  /// The viewer closed the Picture-in-Picture window (not an app-requested
  /// exit and not returning to the tab). The player uses this to pause the
  /// channel timeline instead of continuing audio in the background.
  void setOnPictureInPictureClosed(VoidCallback? callback);
}

abstract interface class RepointablePlayback implements VideoPlayback {
  /// Points this playback at another source. The native player is kept; [open]
  /// does the hand-over.
  ///
  /// [frameSize] is the picture size the schedule knows for the source, when it
  /// knows it: an engine whose picture surface has a fixed size uses it to decide
  /// whether the player behind this playback can carry the new source at all
  /// (libmdk cannot resize a texture it has made), and drops the player *before*
  /// the open instead of after it — which costs one native teardown and leaves a
  /// clean, well-trodden open behind.
  Future<void> repoint({
    Uri? uri,
    Uri? audioUri,
    String? assetPath,
    Size? frameSize,
    bool localTranscode = false,
    bool localRemux = false,
  });

  /// Stops the playback and silences it, keeping the native player alive for a
  /// later [repoint] and [open]. The playback's own volume is remembered, so the
  /// next [open] brings it back at the level the app last asked for.
  ///
  /// A playback parked here is not broken; a caller that knows it is (an engine
  /// error, a decoder that refused the file) disposes it instead.
  Future<void> park();
}

/// A video engine: where playbacks come from.
abstract class VideoEngine {
  /// Shown by the debug overlay.
  String get name;

  /// How the engine picks decoders, shown by the debug overlay.
  String get decoderSummary;

  /// Whether a playback can take an audio track from a separate url
  /// ([createNetwork]'s `audioUri`), which is what a plugin's `pair` answer is
  /// (docs/PLUGINS.md "Modes"). The player only asks a plugin for a pair when
  /// this is true, so an engine without it never receives one.
  bool get supportsPairedAudio;

  /// Whether [VideoPlayback.open] takes [startAt] natively, so the caller must
  /// not seek after opening. False for the engines that can only open at zero.
  bool get opensAtPosition => false;

  /// One-time process setup, from `main()`. A harness that never calls it
  /// (the integration tests) gets the engine's defaults.
  void register();

  /// [audioUri] is a second source carrying only audio, played in step with
  /// [uri]; null is the ordinary case of one source with both tracks inside.
  VideoPlayback createNetwork(
    Uri uri, {
    Uri? audioUri,
    bool localTranscode = false,
    bool localRemux = false,
  });
  VideoPlayback createAsset(String assetPath);
}

/// The shapes a player can open, best first, as the plugin modes they name
/// (docs/PLUGINS.md "Modes"): a video and an audio address the player merges
/// (`pair`), one address carrying both (`single`), or a stream the plugin
/// produces (`remux`). The order is the host's preference and a plugin answers
/// with the first mode it can.
///
/// `pair` comes first when the engine can merge one: it costs the host nothing
/// and it is the best picture a source has — measured on the plugin this was
/// written for, `single` was a 360p muxed file while the separated video track
/// was 1080p. `remux` is last because it is the only mode that runs a process per
/// playback.
/// The shapes to ask a plugin for, best first. A `pair` costs the host nothing
/// and carries the source's best tracks, so it wins whenever the engine can
/// merge one; `remux` is the transcription of those same tracks when it cannot.
/// `single` is deliberately last — and never asked for, since a source's one
/// muxed file is usually the cheap one (on YouTube's it is 360p against a 1080p
/// separated track) — but the player still parses and plays one if a plugin
/// answers it (`PluginStream.mode`).
List<String> pluginPlaybackModes(VideoEngine engine) => [
  if (engine.supportsPairedAudio) 'pair',
  'remux',
];

VideoEngine? _engine;

/// The engine in use. Lazily the default one, so a test harness that boots the
/// app without `main()` still has an engine.
VideoEngine get videoEngine => _engine ??= defaultVideoEngine();

/// Whether the platform draws the picture into its own surface, when the engine
/// in force keeps a Flutter texture otherwise.
///
/// Experimental: the picture is laid out with a `FittedBox` that keeps the
/// programme's aspect ratio, and a platform view inside it lands as a strip at the
/// top of the screen (seen on the box). The CPU measurement that motivated it —
/// 132-148% against 100-123% on one 1080p channel — still stands, so it comes back
/// once the video is laid out without scaling the platform view.
void usePlatformVideoSurface(bool value) {
  if (value) ExoVideoEngine.platformView = true;
}

/// Whether a build asks for the platform surface regardless of what the viewer
/// chose (the measurement define). Reported at boot, because a fade over a
/// platform view is the one combination that does not work.
bool get platformVideoSurfaceForced => ExoVideoEngine.platformView;

/// Decoder priority for the engines that take one (fvp, through libmdk). Null
/// keeps the engine's own order. Set it before `register()`.
///
/// This is a support knob, not a preference: when a machine crashes inside one
/// decoder (a desktop segfault in the CUDA path, with `libnvcuvid` in the core
/// dump), the owner removes that name from the list instead of waiting for a
/// build.
void setVideoDecoderPreference(List<String>? decoders) {
  FvpVideoEngine.decoderOverride = decoders;
}

/// Whether the picture follows the audio clock (fvp only). Null keeps the
/// engine's default, which is the workaround for mdk-sdk#179. Set it before
/// `register()`.
void setVideoAvsyncAudio(bool? audioSync) {
  FvpVideoEngine.avsyncAudioOverride = audioSync;
}

/// The engines the app can play with, as named in the config.
enum VideoEngineKind {
  /// libmdk through `fvp`: every platform.
  fvp,

  /// ExoPlayer (Media3) through the `video_player` plugin: Android only.
  exo,

  /// ExoPlayer (Media3) through the host's own player (`Media3Players.kt`):
  /// Android only. It takes a read-ahead window, reports dropped frames and
  /// audio underruns, and lists subtitle tracks — the plugin does none of that.
  media3,

  /// libmdk through the client's own player and texture (`mdk_playback.dart`):
  /// every platform. It opens the source at a position instead of seeking right
  /// after opening.
  mdk,
}

/// Which engine a setting asks for. [requested] is the value of the
/// `PLAYHEADTV_VIDEO_ENGINE` environment variable or `video_engine` in the
/// config file (`mdk`, `fvp`, `exo`; case-insensitive). Absent or unknown gives
/// the platform's default — [VideoEngineKind.mdk] on desktop, where the plugin
/// engine's open-then-seek is the path that crashes libmdk's read thread, and
/// [VideoEngineKind.fvp] on Android, where that crash has never been seen and
/// the plugin's surface is the measured one. [onFallback] is told why when a
/// request could not be honored.
VideoEngineKind resolveVideoEngineKind(
  String? requested, {
  required bool isAndroid,
  void Function(String reason)? onFallback,
}) {
  // The platform's own decoder on Android, the app's own engine on the desktop.
  //
  // It was `fvp` on Android until a television box was measured: there libmdk
  // never reached AMediaCodec, so it decoded 1080p in software — two frames per
  // second with three of the four cores at 100%, against Media3's 24 frames per
  // second on the hardware decoder (`OMX_WorkerPeer` in logcat) with the app at
  // 56% of one core. The host player also reports the dropped frames and audio
  // underruns that nothing else can see, which is the difference between "the
  // picture stutters" and a number in the diagnostics line.
  //
  // `fvp` and `exo` stay selectable: a device where the host player is the one
  // that misbehaves can go back with `video_engine` in the config file.
  final fallback = isAndroid ? VideoEngineKind.media3 : VideoEngineKind.mdk;
  final value = requested?.trim().toLowerCase() ?? '';
  switch (value) {
    case '':
      return fallback;
    case 'fvp':
      return VideoEngineKind.fvp;
    case 'exo':
    case 'exoplayer':
      if (isAndroid) return VideoEngineKind.exo;
      onFallback?.call('the ExoPlayer engine only exists on Android');
      return fallback;
    case 'media3':
    case 'host':
      if (isAndroid) return VideoEngineKind.media3;
      onFallback?.call('the host Media3 engine only exists on Android');
      return fallback;
    case 'mdk':
      return VideoEngineKind.mdk;
    default:
      onFallback?.call('unknown video engine "$requested"');
      return fallback;
  }
}

/// The Settings row's value: the saved engine, and a reminder when it is not the
/// one running (a change applies at the next start).
String videoEngineLabel(VideoEngineKind saved, {required VideoEngine running}) {
  final name = switch (saved) {
    VideoEngineKind.fvp => 'Default (libmdk)',
    VideoEngineKind.exo => 'ExoPlayer',
    VideoEngineKind.media3 => 'ExoPlayer (host player)',
    VideoEngineKind.mdk => 'libmdk (own player)',
  };
  final active = switch (running) {
    Media3Engine() => VideoEngineKind.media3,
    MdkEngine() => VideoEngineKind.mdk,
    ExoVideoEngine() => VideoEngineKind.exo,
    _ => VideoEngineKind.fvp,
  };
  return active == saved ? name : '$name, applies after restart';
}

/// Installs the engine [kind] names. Call before [VideoEngine.register] and
/// before any playback exists.
void selectVideoEngine(VideoEngineKind kind) =>
    useVideoEngine(createVideoEngine(kind));

/// Replaces the engine (a test double, or a platform choice made at startup);
/// null goes back to the default. Call before any playback is created.
void useVideoEngine(VideoEngine? engine) => _engine = engine;

/// Draws a [VideoPlayback]. A widget of its own so a test (or a parent) can
/// find the playbacks on screen and read [playback].
class VideoSurface extends StatelessWidget {
  final VideoPlayback playback;

  const VideoSurface(this.playback, {super.key});

  @override
  Widget build(BuildContext context) => playback.buildView();
}
