// The browser video engine in Chrome, against a real H.264/AAC MP4: open,
// play/pause, seek, volume, end of media, element reuse across channel-change
// style repoints, error mapping and the no-tracks capability surface.
//
//   flutter test --platform chrome test/web_video_engine_chrome_test.dart
import 'dart:async';

import 'package:client/log/log.dart';
import 'package:client/video/playback_capability.dart';
import 'package:client/video/playback_pool.dart';
import 'package:client/video/video_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';

import 'support/web_video_fixture.dart';
import 'support/web_video_harness_stub.dart'
    if (dart.library.js_interop) 'support/web_video_harness_web.dart' as harness;

Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
  String? label,
}) async {
  final watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > timeout) {
      fail('timed out waiting for ${label ?? 'condition'} after ${watch.elapsed}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  if (!kIsWeb) {
    test('web video engine tests need Chrome', () {},
        skip: 'run with: flutter test --platform chrome test/web_video_engine_chrome_test.dart');
    return;
  }

  test('opens a direct-play H.264/AAC MP4 and reports size and duration', () async {
    final engine = harness.createBrowserVideoEngine()!;
    expect(engine.supportsPairedAudio, isFalse);
    expect(engine.opensAtPosition, isTrue);
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    await playback.open();
    final state = playback.state;
    expect(state.isInitialized, isTrue);
    expect(state.size, const Size(160, 120));
    expect(state.duration.inMilliseconds, inInclusiveRange(1400, 1700));
    expect(playback.tracks.audio, isEmpty);
    expect(playback.tracks.subtitle, isEmpty);
    await playback.dispose();
  });

  test('play, pause, seek, volume, dropped frames and end of media', () async {
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    await playback.open();
    harness.debugMutePlayback(playback);
    await playback.setVolume(0.35);
    expect(playback.state.volume, closeTo(0.35, 0.001));

    await playback.play();
    await waitFor(
      () => playback.state.isPlaying && playback.state.position > const Duration(milliseconds: 120),
      label: 'playback to advance',
    );
    expect(playback.state.droppedVideoFrames, isNotNull);
    expect(playback.state.droppedVideoFrames!, greaterThanOrEqualTo(0));

    await playback.pause();
    await waitFor(() => !playback.state.isPlaying, label: 'pause');
    final pausedAt = playback.state.position;
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(
      (playback.state.position - pausedAt).abs(),
      lessThan(const Duration(milliseconds: 100)),
      reason: 'a paused video must not advance',
    );

    await playback.seekTo(const Duration(milliseconds: 850));
    await waitFor(
      () => playback.state.position >= const Duration(milliseconds: 780),
      label: 'seek to 850 ms',
    );
    expect(playback.state.isEnded, isFalse);

    await playback.seekTo(const Duration(milliseconds: 1150));
    await playback.play();
    await waitFor(() => playback.state.isEnded, label: 'end of media');
    expect(playback.state.isPlaying, isFalse);
    expect(playback.state.position.inMilliseconds, greaterThan(1000));
    await playback.dispose();
  });

  // The viewer's volume and mute compose with the app's gain (loudness,
  // crossfade, fades) instead of replacing it, and both survive park/open on a
  // pooled element.
  test('user volume and mute compose with setVolume and survive park/open', () async {
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    final user = playback as UserVolumePlayback;
    final repointable = playback as RepointablePlayback;
    await playback.open();
    expect(harness.debugElementVolume(playback), closeTo(1, 0.001));
    expect(harness.debugElementMuted(playback), isFalse);

    await playback.setVolume(0.8);
    await user.setUserVolume(0.5);
    expect(harness.debugElementVolume(playback), closeTo(0.4, 0.001));
    expect(playback.state.volume, closeTo(0.4, 0.001));

    await user.setMuted(true);
    expect(harness.debugElementMuted(playback), isTrue);
    expect(
      harness.debugElementVolume(playback),
      closeTo(0.4, 0.001),
      reason: 'mute is separate from the volume levels',
    );
    await user.setMuted(false);
    expect(harness.debugElementMuted(playback), isFalse);

    await user.setUserVolume(0.25);
    expect(harness.debugElementVolume(playback), closeTo(0.2, 0.001));
    await repointable.park();
    expect(
      harness.debugElementVolume(playback),
      0,
      reason: 'a parked player is silent on the element',
    );
    expect(
      playback.state.volume,
      closeTo(0.2, 0.001),
      reason: 'parking must not forget either level',
    );
    await playback.open();
    expect(harness.debugElementVolume(playback), closeTo(0.2, 0.001));
    expect(harness.debugElementMuted(playback), isFalse);

    await user.setMuted(true);
    await repointable.park();
    await playback.open();
    expect(harness.debugElementMuted(playback), isTrue);
    expect(harness.debugElementVolume(playback), closeTo(0.2, 0.001));

    // The app gain still moves under the viewer's level (a fade or a
    // crossfade), and unmuting brings back the composed result.
    await playback.setVolume(0.5);
    await user.setMuted(false);
    expect(harness.debugElementVolume(playback), closeTo(0.125, 0.001));
    await playback.dispose();
  });

  // Regression: the browser paused the playing element itself when the
  // Flutter platform view entered the document, and the channel stayed frozen
  // on its first frame until the next programme. A pause the app did not ask
  // for must resume while the playback still wants to play.
  test('a browser pause while playback is wanted is resumed', () async {
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    await playback.open();
    harness.debugMutePlayback(playback);
    harness.debugAttachPlayback(playback);
    await playback.play();
    await waitFor(
      () => playback.state.position > const Duration(milliseconds: 120),
      label: 'playback to start',
    );
    // Bypass WebVideoPlayback.pause(): this is the browser pausing the
    // element under the app, as it does when the platform view is inserted.
    harness.debugPauseElement(playback);
    final pausedAt = playback.state.position;
    await waitFor(
      () =>
          playback.state.isPlaying &&
          playback.state.position > pausedAt + const Duration(milliseconds: 80),
      label: 'playback to resume after a browser pause',
    );
    await playback.dispose();
  });

  // Regression: switching channels reuses the element and Flutter detaches it
  // from the document while play() is still pending. Chrome rejects that play
  // with AbortError ("the media was removed from the document") and leaves the
  // element paused on its first frame until some later gesture or channel
  // change. The player must retry by itself once the element is back.
  test('playback recovers when the element is detached while play() is pending', () async {
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    await playback.open();
    harness.debugMutePlayback(playback);
    harness.debugAttachPlayback(playback);
    final playing = playback.play();
    harness.debugDetachElement(playback);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    harness.debugAttachPlayback(playback);
    await playing;
    await waitFor(
      () =>
          playback.state.isPlaying &&
          playback.state.position > const Duration(milliseconds: 100),
      label: 'playback to start after the element was reattached',
    );
    await playback.dispose();
  });

  // The player must verify that it is actually advancing, not trust a paused
  // flag or a frame on screen: a pause the browser applies while the element is
  // detached never reaches a pause listener, so the watchdog has to resume it.
  test('playback resumes when paused while detached and reattached', () async {
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    await playback.open();
    harness.debugMutePlayback(playback);
    harness.debugAttachPlayback(playback);
    await playback.play();
    await waitFor(
      () => playback.state.position > const Duration(milliseconds: 120),
      label: 'playback to start',
    );
    harness.debugDetachElement(playback);
    harness.debugPauseElement(playback);
    final pausedAt = playback.state.position;
    await Future<void>.delayed(const Duration(milliseconds: 250));
    harness.debugAttachPlayback(playback);
    await waitFor(
      () =>
          playback.state.isPlaying &&
          playback.state.position > pausedAt + const Duration(milliseconds: 80),
      label: 'playback to resume after reattach',
    );
    await playback.dispose();
  });

  test('20 channel-change repoints reuse one element and leave no element behind', () async {
    final before = harness.debugLiveElementCount();
    final engine = harness.createBrowserVideoEngine()!;
    final pool = PlaybackPool(engine, capacity: 1);
    final source = Uri.parse(webVideoFixtureDataUri);
    final first = await pool.acquire(source);
    await first.open();
    final elementId = harness.debugElementId(first);
    await pool.release(first);
    for (var zap = 1; zap <= 20; zap++) {
      final playback = await pool.acquire(source);
      expect(identical(playback, first), isTrue, reason: 'zap $zap built a new player');
      await playback.open();
      expect(harness.debugElementId(playback), elementId);
      expect(harness.debugSameElement(playback, first), isTrue);
      await pool.release(playback);
    }
    expect(pool.created, 1);
    expect(pool.reused, 20);
    expect(pool.overflow, 0);
    expect(harness.debugLiveElementCount(), before + 1);
    await pool.disposeAll();
    expect(harness.debugLiveElementCount(), before);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a channel continues into the next programme on the same element', () async {
    final before = harness.debugLiveElementCount();
    final engine = harness.createBrowserVideoEngine()!;
    final pool = PlaybackPool(engine, capacity: 1);
    final source = Uri.parse(webVideoFixtureDataUri);
    final first = await pool.acquire(source);
    await first.open();
    harness.debugMutePlayback(first);
    await first.play();
    await waitFor(() => first.state.isEnded, label: 'first programme to end');
    await pool.release(first);
    final second = await pool.acquire(source);
    expect(identical(second, first), isTrue, reason: 'the next programme reuses the element');
    await second.open();
    await second.play();
    await waitFor(
      () => second.state.isPlaying && second.state.position > const Duration(milliseconds: 100),
      label: 'second programme to advance',
    );
    expect(pool.created, 1);
    expect(pool.reused, 1);
    expect(harness.debugLiveElementCount(), before + 1);
    await pool.release(second);
    await pool.disposeAll();
    expect(harness.debugLiveElementCount(), before);
  }, timeout: const Timeout(Duration(minutes: 1)));
  test('a source the browser cannot play throws the unplayable-media error', () async {
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse('data:video/mp4;base64,AAAA'));
    await expectLater(
      playback.open(),
      throwsA(isA<UnsupportedMediaException>()),
    );
    await playback.dispose();
  });

  test('many playbacks share one platform view factory and release their elements', () async {
    final beforeRegistrations = harness.debugViewFactoryRegistrations();
    final beforeLive = harness.debugLiveElementCount();
    final beforeViews = harness.debugRegisteredViewElements();
    final engine = harness.createBrowserVideoEngine()!;
    final playbacks = <VideoPlayback>[];
    for (var i = 0; i < 12; i++) {
      final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
      playbacks.add(playback);
      harness.debugBuildView(playback);
    }
    expect(
      harness.debugViewFactoryRegistrations() - beforeRegistrations,
      lessThanOrEqualTo(1),
      reason: 'each playback registered its own platform view type; the '
          'registry keeps factories forever, so each video element is retained',
    );
    expect(harness.debugRegisteredViewElements(), beforeViews + 12);
    for (final playback in playbacks) {
      await playback.dispose();
    }
    expect(harness.debugLiveElementCount(), beforeLive);
    expect(harness.debugRegisteredViewElements(), beforeViews,
        reason: 'disposing a playback must drop its element from the shared view map');
  });
  test('web playback exposes Picture-in-Picture and obeys the setting', () async {
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    expect(playback, isA<PictureInPicturePlayback>());
    final pip = playback as PictureInPicturePlayback;
    expect(pip.pictureInPictureActive, isFalse);
    expect(
      harness.debugDisablePictureInPicture(playback),
      pip.pictureInPictureSupported ? isFalse : isTrue,
      reason: 'the element allows PiP exactly when the browser supports it and the setting is on',
    );
    pip.setPictureInPictureEnabled(false);
    expect(harness.debugDisablePictureInPicture(playback), isTrue);
    expect(await pip.enterPictureInPicture(), isFalse);
    pip.setPictureInPictureEnabled(true);
    expect(
      harness.debugDisablePictureInPicture(playback),
      pip.pictureInPictureSupported ? isFalse : isTrue,
    );
    await playback.dispose();
  });

  test('closing Picture-in-Picture notifies the player and pauses', () async {
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    await playback.open();
    harness.debugMutePlayback(playback);
    harness.debugAttachPlayback(playback);
    await playback.play();
    await waitFor(
      () => playback.state.isPlaying,
      label: 'playback to start before PiP close',
    );
    final pip = playback as PictureInPicturePlayback;
    var closed = 0;
    pip.setOnPictureInPictureClosed(() {
      closed++;
      unawaited(playback.pause());
    });
    harness.debugDispatchPictureInPictureLeave(playback);
    await waitFor(() => closed == 1, label: 'PiP closed callback');
    await waitFor(
      () => !playback.state.isPlaying,
      label: 'playback paused after PiP close',
    );
    await playback.dispose();
  });

  test('closing Picture-in-Picture without a callback pauses the element', () async {
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    await playback.open();
    harness.debugMutePlayback(playback);
    harness.debugAttachPlayback(playback);
    await playback.play();
    await waitFor(
      () => playback.state.isPlaying,
      label: 'playback to start before PiP close',
    );
    harness.debugDispatchPictureInPictureLeave(playback);
    await waitFor(
      () => !playback.state.isPlaying,
      label: 'playback paused after PiP close',
    );
    await playback.dispose();
  });

  test('destroying a playback with no open keeps the live count clean', () async {
    final before = harness.debugLiveElementCount();
    final engine = harness.createBrowserVideoEngine()!;
    final a = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    final b = engine.createAsset('assets/slate/gap_slate.mp4');
    expect(harness.debugLiveElementCount(), before + 2);
    await a.dispose();
    await b.dispose();
    expect(harness.debugLiveElementCount(), before);
  });
  // Regression: a MediaSource gap left the element below HAVE_FUTURE_DATA
  // while data was buffered ahead; the pump waited at its ahead high-water
  // mark and the watchdog reset its timer every tick, so the channel stayed
  // frozen forever (channel 200 movie remux, 2026-12-27).
  test('a stalled element below HAVE_FUTURE_DATA with data ahead recovers', () async {
    final lines = <String>[];
    Log.configure(level: LogLevel.debug, extraSink: lines.add);
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(Uri.parse(webVideoFixtureDataUri));
    await playback.open();
    harness.debugMutePlayback(playback);
    harness.debugAttachPlayback(playback);
    await playback.play();
    await waitFor(
      () => playback.state.position > const Duration(milliseconds: 120),
      label: 'playback to start',
    );
    final at = playback.state.position.inMicroseconds / 1000000.0;
    harness.debugFreezeElement(playback, at);
    await waitFor(
      () => lines.any((line) => line.contains('stopped advancing at')),
      timeout: const Duration(seconds: 8),
      label: 'the stall watchdog to reload the source',
    );
    expect(
      lines.any((line) => line.contains('stopped advancing at')),
      isTrue,
      reason: 'buffered data ahead of the clock must not mask a stall forever',
    );
    await playback.dispose();
  });

  test('disposing during a remux open never starts a local transcode fallback', () async {
    final before = harness.debugLiveElementCount();
    final lines = <String>[];
    Log.configure(level: LogLevel.debug, extraSink: lines.add);
    harness.debugInstallFfmpegStub();
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(
      Uri.parse('http://127.0.0.1:9/video.mkv'),
      localRemux: true,
    );
    final opening = playback.open(label: 'initialize');
    await waitFor(
      () => harness.debugFfmpegTranscodes() >= 1,
      label: 'the remux transcode to reach the browser worker stub',
    );
    await playback.dispose();
    await opening.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('open did not settle after dispose'),
    );
    expect(
      harness.debugFfmpegSessions(),
      1,
      reason: 'a disposed open must not create a second transcoder session',
    );
    expect(
      harness.debugFfmpegTranscodes(),
      1,
      reason: 'a disposed open must not start a local transcode fallback',
    );
    expect(harness.debugFfmpegActiveSessions(), 0);
    expect(harness.debugLiveElementCount(), before);
    expect(
      lines.where((line) => line.contains('retrying as a local transcode')),
      isEmpty,
      reason: 'the disposed remux must not log or start a transcode fallback',
    );
  });


  test('canonical item tracks are exposed and the chosen audio stream reaches the local remux', () async {
    harness.debugInstallFfmpegStub();
    final engine = harness.createBrowserVideoEngine()!;
    final playback = engine.createNetwork(
      Uri.parse('http://127.0.0.1:9/video.mkv'),
      localRemux: true,
    );
    setCanonicalTracks(
      playback,
      const MediaTracks(
        audio: [
          AudioTrackInfo(
            language: 'eng',
            title: 'English',
            displayTitle: 'English - AAC - Stereo',
            codec: 'aac',
            channels: 2,
            streamIndex: 1,
          ),
          AudioTrackInfo(
            language: 'por',
            title: 'Portuguese',
            displayTitle: 'Portuguese - AC3 - 5.1',
            codec: 'ac3',
            channels: 6,
            streamIndex: 2,
          ),
        ],
        subtitle: [
          SubtitleTrackInfo(language: 'eng', codec: 'srt', streamIndex: 4),
        ],
      ),
    );
    final effective = effectiveTracksOf(playback);
    expect(effective.audio, hasLength(2));
    expect(effective.audio[1].displayTitle, 'Portuguese - AC3 - 5.1');
    expect(effective.subtitle, hasLength(1));
    expect(playback.tracks.audio, isEmpty,
        reason: '<video> itself still exposes no track list');

    // Choose the second audio stream (ordinal 1) before opening: the first
    // FFmpeg window must map that stream instead of the default first one.
    playback.selectAudio(const [1]);
    final opening = playback.open(label: 'initialize');
    await waitFor(
      () => harness.debugFfmpegAudioIndexes().isNotEmpty,
      label: 'the local remux to request its first window',
    );
    expect(harness.debugFfmpegAudioIndexes().first, 1);
    await playback.dispose();
    await opening.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('open did not settle after dispose'),
    );
  });
}
