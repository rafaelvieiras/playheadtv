// ExoPlayer (AndroidX Media3) through the platform plugin `video_player_android`.
// Android only. Unlike libmdk it decodes with the platform MediaCodec, which is
// the path a TV box's hardware decoders are tuned for; the trade-off is what
// that plugin exposes (see the limits below) and that it decodes only what the
// device can: no software fallback for an unsupported audio or video codec.
//
// Known limits, all of the plugin and not of this app:
//  * Embedded subtitle tracks are not exposed, so [MediaTracks.subtitle] is
//    always empty and [VideoPlayback.selectSubtitles] does nothing (the OSD
//    disables its CC button, and a stream rule that demands a subtitle
//    language does not match).
//  * The read-ahead window of [PlaybackTuning] cannot be set (ExoPlayer's load
//    control is not reachable), so ExoPlayer's own defaults apply.
//  * Only one audio track plays at a time.
//
// A `pair` (a video url and an audio url, docs/PLUGINS.md "Modes") does not go
// through this plugin: it opens one media source per player. The app builds that
// player itself on the Android side and merges the two sources — see
// `exo_paired_playback.dart` and `PairedVideos.kt` — so this engine does take a
// pair.
//
// Unlike [FvpVideoEngine] there is no native-lifecycle queue: ExoPlayer
// instances are independent, there is no process-global GL thread to share.
import 'dart:async';

import 'package:video_player/video_player.dart';

import '../log/log.dart';
import 'controller_playback.dart';
import 'exo_paired_playback.dart';
import 'exo_teardown.dart';
import 'language_code.dart';
import 'video_engine.dart';

class ExoVideoEngine implements VideoEngine {
  @override
  String get name => 'ExoPlayer (Media3)';

  // The plugin and the host player both open at zero and are seeked after.
  @override
  bool get opensAtPosition => false;

  @override
  String get decoderSummary => 'platform MediaCodec (hardware when available)';

  // The `video_player` plugin cannot add a second source, so the pair is played
  // by the host's own merged player (`PairedVideos.kt`) instead. That player is
  // registered by `MainActivity`, which every Android build and every Android
  // integration suite runs, so the pair is always available here.
  @override
  bool get supportsPairedAudio => true;

  // The plugin registers itself as the `video_player` platform on Android, as
  // long as fvp's `registerWith` was not called (it replaces that platform).
  @override
  void register() {}

  // The plugin gives every ExoPlayer its own audio focus request by default,
  // and ExoPlayer pauses when another player takes the focus: the crossfade's
  // incoming player would pause the one fading out. The app plays one thing at
  // a time and fades the volumes itself, so no player asks for focus.
  static final _options = VideoPlayerOptions(mixWithOthers: true);

  /// Whether the picture is drawn by the platform into its own surface instead
  /// of a Flutter texture.
  ///
  /// Every frame of a texture-backed video is copied and rasterized by Flutter
  /// before it reaches the screen: measured on a Mali-450 box, a single 1080p
  /// channel kept the app at 132-148% CPU with the hardware decoder itself using
  /// 14%; composed as a surface the same channel measured 100-123%.
  ///
  /// It was tied to the channel-change fade for a while — Flutter cannot apply
  /// opacity to a platform view, so only a cut could have used one — and it is
  /// not any more: under the video layout's `FittedBox` the platform view drew
  /// the picture as a strip at the top of the screen, twice on the box. Only a
  /// build with the define above turns it on, so a change here is measured
  /// before anything ships.
  static bool platformView = bool.fromEnvironment(
    'PLAYHEADTV_VIDEO_PLATFORM_VIEW',
  );

  static VideoViewType get _viewType => platformView
      ? VideoViewType.platformView
      : VideoViewType.textureView;

  @override
  VideoPlayback createNetwork(
    Uri uri, {
    Uri? audioUri,
    bool localTranscode = false,
    bool localRemux = false,
  }) {
    if (audioUri != null) {
      // Two addresses, one timeline: MergingMediaSource on the host side, which
      // a seek moves as one.
      return ExoPairedPlayback(video: uri, audio: audioUri);
    }
    return _ExoPlayback(
      VideoPlayerController.networkUrl(
        uri,
        videoPlayerOptions: _options,
        viewType: _viewType,
      ),
    );
  }

  @override
  VideoPlayback createAsset(String assetPath) => _ExoPlayback(
        VideoPlayerController.asset(
          assetPath,
          videoPlayerOptions: _options,
          viewType: _viewType,
        ),
      );
}

class _ExoPlayback extends ControllerPlayback {
  _ExoPlayback(super.controller);

  // The plugin reads tracks asynchronously, [tracks] is synchronous: they are
  // fetched once, in [open], and the lists below stay in the plugin's order,
  // which is the order the app's positions address.
  List<VideoAudioTrack> _audio = const [];
  MediaTracks _tracks = MediaTracks.none;

  @override
  MediaTracks get tracks => _tracks;

  @override
  Future<void> open({String label = 'initialize', Duration? startAt}) async {
    await controller.initialize();
    await _readTracks();
  }

  Future<void> _readTracks() async {
    try {
      const bound = Duration(seconds: 2);
      final audio = await controller.getAudioTracks().timeout(bound);
      final video = await controller.getVideoTracks().timeout(bound);
      _audio = audio;
      _tracks = MediaTracks(
        video: [
          for (final t in video)
            VideoTrackInfo(
              codec: t.codec ?? '',
              width: t.width ?? 0,
              height: t.height ?? 0,
              frameRate: t.frameRate ?? 0,
              bitRate: t.bitrate ?? 0,
            ),
        ],
        audio: [
          for (final t in audio)
            AudioTrackInfo(
              language: canonicalLanguage(t.language),
              title: _nonEmpty(t.label),
              codec: t.codec ?? '',
              channels: t.channelCount ?? 0,
              sampleRate: t.sampleRate ?? 0,
              bitRate: t.bitrate ?? 0,
            ),
        ],
      );
    } catch (e, st) {
      // Disposed while asking, or a plugin that cannot say: the playback still
      // plays, it just has no track list (the player's own default audio).
      Log.warn('exo', 'could not read the track list', error: e, stack: st);
    }
  }

  @override
  void selectAudio(List<int> tracks) {
    if (tracks.isEmpty) return;
    // ExoPlayer plays one audio track at a time.
    final position = tracks.first;
    if (position < 0 || position >= _audio.length) return;
    unawaited(controller.selectAudioTrack(_audio[position].id).catchError((Object e, StackTrace st) {
      Log.warn('exo', 'could not select audio track $position', error: e, stack: st);
    }));
  }

  @override
  void selectSubtitles(List<int> tracks) {}

  @override
  void tune(PlaybackTuning tuning) {}

  // One teardown at a time across the engine: see `exo_teardown.dart`.
  @override
  Future<void> dispose() => serializeExoTeardown(controller.dispose);
}

String? _nonEmpty(String? value) => (value == null || value.trim().isEmpty) ? null : value;
