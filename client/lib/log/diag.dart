// Live diagnostics: what the app was doing, sampled on a clock, so a failure
// that only shows on a television can be read after the fact.
//
// A television box has no debugger, no `run-as` and no console. When it freezes
// or loses sync the only evidence left is what the app wrote before it stopped,
// and the questions are always the same four: was the isolate running, was the
// media clock keeping time with the wall clock, was the picture buffering, and
// what had the viewer just pressed. Each has a cheap answer:
//
//  - isolate: a heartbeat that should tick every [Diag.heartbeatPeriod]; a gap
//    it cannot keep is time the UI isolate did not run.
//  - media clock: the playing position against a monotonic wall clock. They
//    advance together when the pipeline is healthy; drift is what a viewer
//    hears as audio ahead of or behind the picture.
//  - picture: the engine's own snapshot (playing, buffering, buffered ahead).
//  - behaviour: a bounded trail of events, attached to every error line, so the
//    last minute before the failure travels with the failure.
//
// Cost, measured on the box: one 1 s timer that reads six numbers and builds a
// line only when the level accepts it, one 250 ms timer that compares two
// clocks, and one frame-timing callback that adds integers. No per-frame work,
// no allocation on the frame path, and every message is a closure so it is not
// even built when the level drops it.
//
// Besides the samples, [start] writes a session marker that is renewed while
// the app runs and removed when it closes cleanly. A marker left behind means
// the previous run ended without closing — a kill, an ANR, a power cut — and
// the line it produces at the next start carries the moment and the context of
// the death, which is the part a stack trace never has.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/scheduler.dart';

import 'log.dart';

/// Diagnostics are on unless the build turns them off: an install that cannot
/// be debugged is exactly the one that needs them. The cost is bounded by
/// [Diag.samplePeriod] and does not grow with the length of a session.
const bool diagEnabled = bool.fromEnvironment('PLAYHEADTV_DIAG', defaultValue: true);

/// What the engine says about the playback, as plain values so this file does
/// not depend on the video engine's types.
class DiagPlayback {
  final bool playing;
  final bool buffering;
  final bool hasError;
  final int positionMs;
  final int durationMs;
  final int? bufferedAheadMs;
  final int? droppedVideoFrames;
  final int? skippedAudioBuffers;

  const DiagPlayback({
    required this.playing,
    required this.buffering,
    required this.hasError,
    required this.positionMs,
    required this.durationMs,
    this.bufferedAheadMs,
    this.droppedVideoFrames,
    this.skippedAudioBuffers,
  });

  Map<String, Object?> toJson() => {
    'playing': playing,
    'buffering': buffering,
    if (hasError) 'error': true,
    'pos_ms': positionMs,
    if (durationMs > 0) 'dur_ms': durationMs,
    if (bufferedAheadMs != null) 'ahead_ms': bufferedAheadMs,
    if (droppedVideoFrames != null) 'video_drops': droppedVideoFrames,
    if (skippedAudioBuffers != null) 'audio_skips': skippedAudioBuffers,
  };
}

/// The media clock against the wall clock.
///
/// Two observations of a playing stream differ by the time the media advanced
/// and the time the wall advanced. In a healthy pipeline they are the same
/// number; a standing difference is the audio/video pair moving away from real
/// time, which is what a viewer hears and cannot report any other way. Windows
/// where the stream was not playing (or was buffering) are dropped instead of
/// counted: a paused clock is not drift.
class PositionDrift {
  int? _wallMs;
  int? _positionMs;
  int _samples = 0;

  /// Drift of the last window in milliseconds (media minus wall), or null when
  /// this observation cannot be compared (first one, or not playing).
  int? add({required int wallMs, required int positionMs, required bool playing}) {
    final lastWall = _wallMs;
    final lastPosition = _positionMs;
    if (!playing) {
      _wallMs = null;
      _positionMs = null;
      _samples = 0;
      return null;
    }
    _wallMs = wallMs;
    _positionMs = positionMs;
    if (lastWall == null || lastPosition == null) return null;
    final wallDelta = wallMs - lastWall;
    // A window that spans a pause, a seek or a stall cannot be compared.
    if (wallDelta <= 0 || wallDelta > 5000) return null;
    _samples++;
    return (positionMs - lastPosition) - wallDelta;
  }

  /// How many comparable windows were seen since the last [reset].
  int get samples => _samples;

  void reset() {
    _wallMs = null;
    _positionMs = null;
    _samples = 0;
  }
}

/// A heartbeat that notices when the isolate stopped running. One timer, two
/// integers, and the gap it computes is the only direct evidence of a freeze.
class FreezeWatch {
  FreezeWatch(this.period);

  final Duration period;
  int _lastMs = 0;
  bool _started = false;

  /// Milliseconds since the previous tick when it was late by at least
  /// [floorMs], else null.
  int? tick(int nowMs, {required int floorMs}) {
    if (!_started) {
      _started = true;
      _lastMs = nowMs;
      return null;
    }
    final gap = nowMs - _lastMs;
    _lastMs = nowMs;
    return gap >= floorMs ? gap : null;
  }
}

/// The last [capacity] events, in memory only. Attached to error lines so the
/// path that led there travels with it; a crash that only says "Exception" costs
/// a whole round of guessing without it.
class Trail {
  Trail(this.capacity);

  final int capacity;
  final Queue<String> _lines = Queue<String>();
  int seq = 0;

  /// A line longer than this is cut: the trail bounds memory, and a stack trace
  /// written twice (once as the error, once here) is not what it is for.
  static const maxLine = 400;

  void add(String tag, String message) {
    final text = message.length > maxLine ? '${message.substring(0, maxLine)}…' : message;
    _lines.addLast('${++seq} $tag $text');
    while (_lines.length > capacity) {
      _lines.removeFirst();
    }
  }

  /// The newest [count] lines, oldest first.
  List<String> dump([int count = 12]) {
    if (_lines.isEmpty) return const [];
    final n = count < _lines.length ? count : _lines.length;
    return _lines.skip(_lines.length - n).toList(growable: false);
  }

  int get length => _lines.length;

  void clear() => _lines.clear();
}

class Diag {
  Diag._();

  /// One sample a second: often enough that a freeze or a drift shows up before
  /// the session ends, cheap enough to leave running for hours.
  static const samplePeriod = Duration(seconds: 1);

  /// The isolate watchdog. A 250 ms timer costs microseconds per tick on the
  /// box and notices a freeze long before an ANR does.
  static const heartbeatPeriod = Duration(milliseconds: 250);

  /// A frame this slow is jank worth a line of its own: the picture is dropping
  /// frames without ever stopping for the freeze floor.
  static const jankReportMs = 50.0;

  /// The sampler holds this isolate: above this it is a suspect of its own.
  static const sampleWarnMs = 20;

  /// A gap below this is the timer being late on a busy frame, not a freeze.
  static const freezeFloorMs = 700;

  /// Drift at which a window is worth a line even when samples are quiet: a
  /// viewer hears a couple hundred milliseconds of audio offset.
  static const driftWarnMs = 200;

  /// How often the session marker is renewed, so a run that dies leaves the
  /// moment near where it died instead of where it started.
  static const markerPeriod = Duration(seconds: 10);

  /// A marker write slower than this is itself worth a line. The marker lives
  /// on the external store on Android, and a synchronous write there measured
  /// ~900 ms per renewal on a television box: the diagnostics were producing
  /// the freezes they exist to report. The write is asynchronous now, so no
  /// tick can hold the isolate; the line stays to catch a store that is
  /// genuinely slow.
  static const markerWarnMs = 200;

  /// A stall this long carries the frame window that came before it: the frames
  /// the app managed in the last second tell a busy raster thread from a block
  /// in Dart, and the two have different fixes.
  static const freezeReportMs = 2000;

  static const trailCapacity = 300;

  static final Trail trail = Trail(trailCapacity);
  static final PositionDrift _drift = PositionDrift();
  static final Stopwatch _wall = Stopwatch();

  static SchedulerBinding? _binding;
  static Timer? _sampler;
  static Timer? _heartbeat;
  static Timer? _markerTimer;
  static FreezeWatch? _freeze;
  static Directory? _dir;
  static String _version = 'unknown';
  static bool _running = false;

  /// Set by the player: the engine's snapshot, or null when nothing plays.
  static DiagPlayback? Function()? playback;

  /// The current channel, program and phase, kept in the context of every
  /// sample and in the session marker.
  static final Map<String, Object?> _context = <String, Object?>{};

  /// Consecutive windows that showed drift, so one late window (a segment
  /// boundary) is not reported as a sync problem.
  static int _driftRun = 0;

  /// Frame counters, accumulated by the timings callback and cleared per sample.
  static int _frames = 0;
  static int _jankFrames = 0;
  static double _worstFrameMs = 0;
  static int _worstBuildMs = 0;
  static int _worstRasterMs = 0;

  static int _sampleNo = 0;
  static bool _background = false;
  static int _rssMb = 0;
  static int _lastStallMs = 0;

  /// Epoch milliseconds at the previous heartbeat (see [_beat]).
  static int _lastBeatWallMs = 0;
  static int _freezes = 0;

  static bool get running => _running;

  /// The context sent with every sample (read-only).
  static Map<String, Object?> get context => Map.unmodifiable(_context);

  /// Starts the diagnostics for this run: session marker, sampler, watchdog.
  /// Safe to call twice (the second call is a no-op).
  ///
  /// [directory] is where the session marker lives — the same place as the log,
  /// so one `adb pull` takes both. Null keeps the marker out of disk (a run with
  /// nowhere to write still samples and logs).
  static Future<void> start({
    required String version,
    Directory? directory,
    SchedulerBinding? binding,
  }) async {
    if (!diagEnabled || _running) return;
    _running = true;
    _version = version;
    _dir = directory;
    // A run starts in the foreground, whatever the previous one left behind.
    _background = false;
    if (!_wall.isRunning) _wall.start();
    _freeze = FreezeWatch(heartbeatPeriod);
    await _readPreviousSession();
    // Blocking here is fine — it is once, before the first frame — and the run
    // has to have a marker on disk before it can die.
    _writeMarkerNow();
    _binding = binding ?? SchedulerBinding.instance;
    _binding!.addTimingsCallback(_onTimings);
    _sampler = Timer.periodic(samplePeriod, (_) => _sample());
    _heartbeat = Timer.periodic(heartbeatPeriod, (_) => _beat());
    _markerTimer = Timer.periodic(markerPeriod, (_) => _writeMarker());
    Log.trailProvider = () => trail.dump();
    // Every line that is written already is the behaviour path; keeping the last
    // few hundred costs one string copy and no extra call sites.
    Log.lineSink = (at, tag, text) => trail.add(tag, text);
    Log.info('diag', 'diagnostics on: version=$version samples=${samplePeriod.inSeconds}s');
  }

  /// Stops the timers and marks the session as closed. Called when the app goes
  /// to the background or is about to exit; a run that never gets here leaves
  /// its marker behind, which is the signal the next start reads.
  static void stop({bool clean = true}) {
    if (!_running) return;
    _running = false;
    _sampler?.cancel();
    _heartbeat?.cancel();
    _markerTimer?.cancel();
    _sampler = _heartbeat = _markerTimer = null;
    try {
      _binding?.removeTimingsCallback(_onTimings);
    } catch (_) {}
    _binding = null;
    Log.trailProvider = null;
    Log.lineSink = null;
    if (clean) {
      // Nothing that was already writing may land after this point.
      _markerGeneration++;
      try {
        final marker = _markerFile;
        if (marker != null && marker.existsSync()) marker.deleteSync();
      } catch (_) {}
    }
  }

  /// Notes a value that will be part of every sample (the channel, the program,
  /// the phase the player is in). Null removes the key.
  static void setContext(String key, Object? value) {
    if (value == null) {
      _context.remove(key);
    } else {
      _context[key] = value;
    }
  }

  /// Milliseconds since the diagnostics started (monotonic, for correlating
  /// lines without wall-clock jumps).
  static int get uptimeMs => _wall.elapsedMilliseconds;

  /// Notes that the app went to the background. A run that ends while it is in
  /// the background was not necessarily killed — the system reclaiming a paused
  /// app is normal on Android — so the next start says so instead of reporting a
  /// crash on every launch. A marker still saying `foreground` is the real
  /// signal: the run died while the viewer was watching it.
  static void markBackground() {
    _background = true;
    // Blocking on purpose: a paused app may not get another turn.
    _writeMarkerNow();
    // A paused app may not be given another turn: what is queued goes to disk
    // now, while the process still runs.
    unawaited(Log.flush());
  }

  static void markForeground() {
    if (!_background) return;
    _background = false;
    // This one is a background-to-foreground move: the write is off the beat the
    // viewer is about to see, so it does not have to block.
    _writeMarker();
  }

  // ---------------------------------------------------------------------------
  // Sampling

  static void _sample() {
    try {
      final sampleStart = _wall.elapsedMilliseconds;
      _sampleNo++;
      final wallMs = sampleStart;
      final play = playback?.call();
      final drift = _drift.add(
        wallMs: wallMs,
        positionMs: play?.positionMs ?? 0,
        playing: play?.playing ?? false,
      );
      _reportDrift(drift, play);
      final frames = _frames;
      _reportBlind(frames, play);
      final jank = _jankFrames;
      final double worst = _worstFrameMs;
      final int worstBuild = _worstBuildMs;
      final int worstRaster = _worstRasterMs;
      _frames = _jankFrames = _worstBuildMs = _worstRasterMs = 0;
      _worstFrameMs = 0;
      if (_sampleNo % 10 == 0) {
        _rssMb = ProcessInfo.currentRss ~/ (1024 * 1024);
        // A live stream that only carries problems looks dead while the app is
        // healthy, which is exactly when nobody can tell whether the mirror is
        // even connected. One compact line every ten seconds answers that.
        if (Log.consoleMirrorOn) {
          Log.console(
            'playheadtv ${DateTime.now().toUtc().toIso8601String()} up=${wallMs ~/ 1000}s '
            'frames=$frames jank=$jank rss=$_rssMb${play == null ? '' : ' ${_jsonOf(play.toJson())}'}'
            '${_context.isEmpty ? '' : ' ${_jsonOf(_context)}'}',
          );
        }
      }
      // One line per sample, built only when the level keeps debug.
      Log.debug('diag', () {
        final parts = <String>[
          'up=${wallMs ~/ 1000}s',
          if (_context.isNotEmpty) _jsonOf(_context),
          if (play != null) _jsonOf(play.toJson()),
          if (drift != null) 'drift=$drift',
          if (frames > 0) 'frames=$frames',
          if (frames > 0 && jank > 0) 'jank=$jank',
          if (frames > 0) 'worst=${worst.toStringAsFixed(1)}',
          if (frames > 0) 'build=$worstBuild',
          if (frames > 0) 'raster=$worstRaster',
          if (_rssMb > 0) 'rss=$_rssMb',
          if (_freezes > 0) 'freezes=$_freezes',
        ];
        return parts.join(' ');
      });
      // The freeze floor above only reports a picture that stopped. A picture
      // that drops frames all along — one slow frame every second, the kind a
      // viewer calls low fps — never reaches it, so the slowest frame of the
      // sample gets its own line, with what was running at the time.
      if (worst >= jankReportMs) {
        Log.debug(
          'diag',
          () => 'a frame took ${worst.toStringAsFixed(1)}ms'
              ' (build=$worstBuild raster=$worstRaster, jank=$jank of $frames frames)'
              '${describeRunning(worst.round(), _spans, wallMs)}',
        );
      }
      final sampleMs = _wall.elapsedMilliseconds - sampleStart;
      if (sampleMs >= sampleWarnMs) trail.add('diag.sample', '${sampleMs}ms');
    } catch (_) {}
  }

  /// Seconds in a row with nothing drawn while the stream plays. The sound comes
  /// from the native player, so the picture can stop while the viewer still
  /// hears it — the failure that looks like a freeze on the television and like
  /// nothing at all from the code. Reported once it stands, then once every ten
  /// seconds, and it carries the playback as it was.
  static int _blindSeconds = 0;
  static int _blindReports = 0;

  /// Bounded to twenty lines a session: this one is a symptom, not a log.
  static void _reportBlind(int frames, DiagPlayback? play) {
    if (play == null || !play.playing || frames > 0) {
      _blindSeconds = 0;
      return;
    }
    _blindSeconds++;
    if (_blindSeconds != 3 && _blindSeconds % 30 != 0) return;
    if (_blindReports >= 20) return;
    _blindReports++;
    trail.add('blind', '${_blindSeconds}s');
    Log.warn(
      'diag',
      () => 'nothing was drawn for ${_blindSeconds}s while the stream plays: '
          '${_jsonOf(play.toJson())}${_context.isEmpty ? '' : ' ${_jsonOf(_context)}'}',
    );
  }

  /// Drift is only a finding when it stands: a single window can straddle a
  /// segment boundary. Two hundred milliseconds of standing drift is audible,
  /// so that is the warning line, and it carries the playback as it was.
  static void _reportDrift(int? drift, DiagPlayback? play) {
    if (drift == null || drift.abs() < driftWarnMs) {
      _driftRun = 0;
      return;
    }
    _driftRun++;
    if (_driftRun != 3) return;
    final snapshot = play;
    trail.add('drift', '${drift}ms');
    Log.warn(
      'diag',
      () => 'media clock off the wall clock: drift=${drift}ms windows=$_driftRun'
          '${snapshot == null ? '' : ' ${_jsonOf(snapshot.toJson())}'}',
    );
  }

  /// Named stretches of work on this isolate, as (name, started, ended) on the
  /// same monotonic clock as the heartbeat.
  ///
  /// The freeze line alone says the isolate stopped but not what it was doing,
  /// which leaves the reader guessing between the player, the cache and the
  /// guide. A span that *ends inside* the block is the one that blocked: that is
  /// what the line reports, and it turns a symptom into a cause.
  static final List<(String, int, int, bool)> _spans = [];
  static const _spanCapacity = 24;

  /// Runs [body], recording it under [name] whatever happens. Cheap: one tuple.
  ///
  /// Synchronous, so it can only be recorded this way when it *held* the
  /// isolate: a span that ends inside a block is the one that blocked.
  static T track<T>(String name, T Function() body) {
    final started = _wall.elapsedMilliseconds;
    try {
      return body();
    } finally {
      _recordSpan(name, started, sync: true);
    }
  }

  /// The same for work that crosses an await — which means it was *in flight*
  /// during a block, not necessarily the cause: a network call spends seconds
  /// inside an await without the isolate ever stopping. Reported as `open=`,
  /// never as `during=`, so the line does not blame the wrong thing.
  static Future<T> trackAsync<T>(String name, Future<T> Function() body) async {
    final started = _wall.elapsedMilliseconds;
    try {
      return await body();
    } finally {
      _recordSpan(name, started, sync: false);
    }
  }

  static void _recordSpan(String name, int started, {required bool sync}) {
    try {
      _spans.add((name, started, _wall.elapsedMilliseconds, sync));
      if (_spans.length > _spanCapacity) _spans.removeAt(0);
    } catch (_) {}
  }

  /// What was running while the isolate was gone, for the freeze line: `during`
  /// when a span ended inside the block (the longest one, which is the one that
  /// ate the window), `last` plus how long ago otherwise, and empty when nothing
  /// was ever traced. Pure so it can be tested without a timer.
  @visibleForTesting
  static String describeRunning(int gapMs, List<(String, int, int, bool)> spans, int nowMs) {
    if (spans.isEmpty) return '';
    final blockStart = nowMs - gapMs;
    (String, int, int, bool)? blocking;
    (String, int, int, bool)? inFlight;
    for (final span in spans) {
      if (span.$3 < blockStart) continue;
      if (span.$4) {
        // Synchronous and it ended inside the block: it is the one that blocked.
        if (blocking == null || (span.$3 - span.$2) > (blocking.$3 - blocking.$2)) blocking = span;
      } else if (inFlight == null || (span.$3 - span.$2) > (inFlight.$3 - inFlight.$2)) {
        inFlight = span;
      }
    }
    if (blocking != null) return ' during=${blocking.$1}';
    if (inFlight != null) return ' open=${inFlight.$1}';
    final last = spans.last;
    final ago = nowMs - last.$3;
    return ' last=${last.$1}+${ago < 0 ? 0 : ago}ms';
  }

  static void _beat() {
    try {
      // The heartbeat measures the monotonic clock, which does not advance while
      // the device is suspended; the wall clock does. Both advances are reported
      // so a long gap says which happened: equal advances mean the isolate was
      // really blocked, an advance far beyond them means the box slept through
      // it, and only the first is a bug in the app.
      final wallNowMs = DateTime.now().millisecondsSinceEpoch;
      final wallGap = _lastBeatWallMs == 0 ? 0 : wallNowMs - _lastBeatWallMs;
      _lastBeatWallMs = wallNowMs;
      final gap = _freeze?.tick(_wall.elapsedMilliseconds, floorMs: freezeFloorMs);
      if (gap == null) return;
      _freezes++;
      _lastStallMs = gap;
      trail.add('freeze', '${gap}ms');
      unawaited(
        Log.flush().then((_) {
          // Flushed before the line: if the app dies inside the freeze the
          // evidence of it is already on disk.
        }),
      );
      final frames = gap >= freezeReportMs ? _frameWindow() : '';
      // The playback as it stands at the *end* of the stall: a buffer that is
      // still full says the decoder had data and stopped being drained, a buffer
      // that collapsed says the network never delivered it. The two look the
      // same on screen and have opposite fixes.
      final play = playback?.call();
      Log.warn(
        'diag',
        () => 'the UI isolate stopped for ${gap}ms$frames wall=${wallGap}ms'
            '${describeRunning(gap, _spans, _wall.elapsedMilliseconds)}'
            '${_context.isEmpty ? '' : ' ${_jsonOf(_context)}'}'
            '${play == null ? '' : ' ${_jsonOf(play.toJson())}'}',
      );
      _writeMarker();
    } catch (_) {}
  }

  /// What the compositor managed in the second the stall cut short, as a suffix
  /// for a long stall line. Empty when no frame was reported at all, which is
  /// itself the answer for a block that swallowed the whole window.
  static String _frameWindow() {
    if (_frames == 0) return ' frames=none';
    final parts = <String>[
      'frames=$_frames',
      if (_jankFrames > 0) 'jank=$_jankFrames',
      'worst=${_worstFrameMs.toStringAsFixed(1)}',
      'build=$_worstBuildMs',
      'raster=$_worstRasterMs',
    ];
    return ' ${parts.join(' ')}';
  }

  static void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      final total = t.totalSpan.inMicroseconds / 1000.0;
      _frames++;
      if (total > 1000 / 60 * 1.5) _jankFrames++;
      if (total > _worstFrameMs) _worstFrameMs = total;
      final build = t.buildDuration.inMilliseconds;
      if (build > _worstBuildMs) _worstBuildMs = build;
      final raster = t.rasterDuration.inMilliseconds;
      if (raster > _worstRasterMs) _worstRasterMs = raster;
    }
  }

  static String _jsonOf(Map<String, Object?> data) {
    try {
      return jsonEncode(data);
    } catch (_) {
      return '{}';
    }
  }

  // ---------------------------------------------------------------------------
  // Session marker

  static File? get _markerFile {
    final dir = _dir;
    if (dir == null) return null;
    return File('${dir.path}/session.json');
  }

  /// What the marker says. Read only on the write path so a slow store costs
  /// nothing until the write itself.
  static Map<String, Object?> _markerData() => <String, Object?>{
        'version': _version,
        'opened_at': _openedAt,
        'renewed_at': DateTime.now().toUtc().toIso8601String(),
        'uptime_ms': _wall.elapsedMilliseconds,
        'samples': _sampleNo,
        'freezes': _freezes,
        'last_freeze_ms': _lastStallMs,
        'state': _background ? 'background' : 'foreground',
        'context': _context,
      };

  static bool _markerDirReady = false;
  static String? _markerDirPath;
  static bool _markerBusy = false;

  /// Bumped by every stop, so a renewal that was already in flight when the run
  /// closed drops its file instead of recreating the marker the stop just
  /// removed (which the next start would read as a run that was killed).
  static int _markerGeneration = 0;

  static void _ensureMarkerDir(File file) {
    final path = file.parent.path;
    if (_markerDirReady && _markerDirPath == path) return;
    file.parent.createSync(recursive: true);
    _markerDirReady = true;
    _markerDirPath = path;
  }

  /// Renews the marker without holding the isolate. A renewal that is still in
  /// flight when the next one comes due is dropped instead of queued: the file
  /// is rewritten from the live state every time, so a skipped renewal loses
  /// nothing but a few seconds of resolution.
  static void _writeMarker() {
    unawaited(_writeMarkerAsync());
  }

  static Future<void> _writeMarkerAsync() async {
    final file = _markerFile;
    if (file == null || _markerBusy) return;
    _markerBusy = true;
    final started = _wall.elapsedMilliseconds;
    final generation = _markerGeneration;
    final tmp = File('${file.path}.tmp');
    try {
      _ensureMarkerDir(file);
      await tmp.writeAsString(jsonEncode(_markerData()));
      if (generation != _markerGeneration) {
        await tmp.delete();
        return;
      }
      await tmp.rename(file.path);
      final took = _wall.elapsedMilliseconds - started;
      if (took >= markerWarnMs) {
        Log.warn('diag', 'the session marker took ${took}ms to write');
      }
    } catch (_) {
    } finally {
      _markerBusy = false;
    }
  }

  /// The blocking renewal, for the two moments where the process may not get
  /// another turn: starting up and going to the background.
  static void _writeMarkerNow() {
    final file = _markerFile;
    if (file == null) return;
    try {
      _ensureMarkerDir(file);
      writeAtomicSync(file, jsonEncode(_markerData()));
    } catch (_) {}
  }

  static String _openedAt = '';

  /// Reads the marker the previous run left behind. Present means that run never
  /// closed: a kill, an ANR, a power cut. The line it produces says when it was
  /// last seen alive and what it was doing, which is the part a crash report
  /// from the platform never carries.
  static Future<void> _readPreviousSession() async {
    _openedAt = DateTime.now().toUtc().toIso8601String();
    final file = _markerFile;
    if (file == null || !file.existsSync()) return;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return;
      final version = decoded['version'];
      final renewed = decoded['renewed_at'];
      final uptime = decoded['uptime_ms'];
      final freezes = decoded['freezes'];
      final context = decoded['context'];
      final where = context is Map && context.isNotEmpty ? ' ${_jsonOf(context.cast<String, Object?>())}' : '';
      final line =
          'previous run: version=$version last_alive=$renewed uptime=${uptime}ms '
          'freezes=$freezes state=${decoded['state']}$where';
      if (decoded['state'] == 'background') {
        // Paused when it went away: the system reclaiming it is normal.
        Log.info('diag', line);
      } else {
        trail.add('session', line);
        Log.warn('diag', 'ended while in the foreground (killed, ANR or power loss): $line');
      }
    } catch (_) {
    } finally {
      try {
        file.deleteSync();
      } catch (_) {}
    }
  }
}

/// The trail hook the logger calls to attach recent events to an error line.
typedef LogTrailProvider = List<String> Function();

/// The blocking atomic write, for the two moments that cannot wait: starting up
/// and going to the background. Writes through a temporary file and renames, so a
/// run that dies mid-write leaves the previous marker intact instead of half of
/// one.
///
/// The asynchronous form lives in the diagnostics: on Android the marker sits on
/// the external store (`/sdcard/Android/data/...`, FUSE), where the synchronous
/// write measured about 900 ms on a television box — once every ten seconds, on
/// the UI isolate, which the viewer sees as the picture stopping while the sound
/// goes on.
void writeAtomicSync(File target, String contents) {
  final tmp = File('${target.path}.tmp');
  tmp.writeAsStringSync(contents);
  tmp.renameSync(target.path);
}
