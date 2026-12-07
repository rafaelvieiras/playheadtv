// Opt-in frame tracing, for measuring on a device where the integration suites
// cannot run (an Android TV box). Off unless the build sets
// `--dart-define=PLAYHEADTV_PERF_TRACE=true`; when off every call is a no-op.
//
// A window is a named stretch of time (opening the guide, a burst of key
// presses in it). While one is open every frame the engine reports is kept; when
// it closes the frame timings are summarized into one JSON line appended to
// `perf_trace.jsonl` in the app's support directory (read with
// `adb shell run-as <package> cat files/perf_trace.jsonl`).
//
// It only observes: no setState, nothing on the UI path but a list append.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';

import '../log/log.dart';

/// Mirrors every finished window to the platform console, which is the only way to
/// read the trace on a television box: the app's support directory is private and
/// `run-as` needs a debuggable build, which measures the wrong thing. A measurement
/// build turns it on; shipping builds do not.
const bool traceToConsole = bool.fromEnvironment('PLAYHEADTV_TRACE_CONSOLE');

const perfTraceEnabled = bool.fromEnvironment('PLAYHEADTV_PERF_TRACE');

/// Measurement build only: records every frame's raster time in the window line, so
/// a press that costs five frames shows whether they are five equal frames or one
/// heavy frame and four cheap ones.
const traceFrames = bool.fromEnvironment('PLAYHEADTV_TRACE_FRAMES');

/// Measurement build only: paints no channel logo and no artwork, so a screen can
/// be timed with and without the image work. Never set in a shipped build.
const perfTraceNoImages = bool.fromEnvironment('PLAYHEADTV_NO_IMAGES');

/// Frame statistics of one window, as the JSON the suites and the device trace
/// both report. Frames over 1.5x the 60 Hz budget count as jank (the DevTools
/// criterion).
Map<String, Object?> summarizeFrames(List<FrameTiming> frames) {
  double ms(Duration d) => d.inMicroseconds / 1000.0;
  return summarizeFrameMillis(
    totals: [for (final f in frames) ms(f.totalSpan)],
    builds: [for (final f in frames) ms(f.buildDuration)],
    rasters: [for (final f in frames) ms(f.rasterDuration)],
  );
}

/// The same summary from plain millisecond lists (what the unit test feeds it).
Map<String, Object?> summarizeFrameMillis({
  required List<double> totals,
  required List<double> builds,
  required List<double> rasters,
}) {
  double round(double v) => (v * 100).roundToDouble() / 100;
  double avg(List<double> v) =>
      v.isEmpty ? 0 : v.reduce((a, b) => a + b) / v.length;
  double pct(List<double> sorted, double p) =>
      sorted.isEmpty ? 0 : sorted[((sorted.length - 1) * p).round()];
  Map<String, double> stats(List<double> raw) {
    final sorted = [...raw]..sort();
    return {
      'avg': round(avg(sorted)),
      'p95': round(pct(sorted, 0.95)),
      'max': round(sorted.isEmpty ? 0 : sorted.last),
    };
  }

  return {
    'frames': totals.length,
    'jank_frames': totals.where((t) => t > 1000 / 60 * 1.5).length,
    'frame_total_ms': stats(totals),
    'build_ms': stats(builds),
    'raster_ms': stats(rasters),
  };
}

/// One open window: its own frame list and its own timings callback, so frames
/// that arrive late for a closed window never land in the next one.
class _Window {
  _Window(this.name) {
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  final String name;
  final List<FrameTiming> frames = [];
  final Stopwatch wall = Stopwatch()..start();
  int events = 0;

  void _onTimings(List<FrameTiming> timings) => frames.addAll(timings);

  void stopListening() =>
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
}

class PerfTrace {
  PerfTrace._();

  /// How long a burst of activity may be quiet before its window closes.
  static const burstIdle = Duration(milliseconds: 1500);

  /// FrameTimings reach the app a moment after the frame; a closed window keeps
  /// listening this long before it is summarized.
  static const _tail = Duration(milliseconds: 400);

  static _Window? _open;
  static Timer? _idle;
  static File? _file;

  /// Opens window [name], closing any other one first. No-op when tracing is off.
  static void begin(String name) {
    if (!perfTraceEnabled) return;
    _close();
    _open = _Window(name);
  }

  /// Closes the open window.
  static void end() {
    if (!perfTraceEnabled) return;
    _close();
  }

  /// Closes the open window after [delay] instead of at once. The frame that drew
  /// the change reports its timing a moment later: closing on the same frame
  /// summarizes nothing, which is what an empty `osd_open` window looked like.
  static void endIn(Duration delay) {
    if (!perfTraceEnabled) return;
    Timer(delay, _close);
  }

  /// One event of a burst (a key press): opens window [name] if none is open and
  /// closes it once [burstIdle] passes with no further event.
  static void burst(String name) {
    if (!perfTraceEnabled) return;
    if (_open != null && _open!.name != name) _close();
    final window = _open ??= _Window(name);
    window.events++;
    _idle?.cancel();
    _idle = Timer(burstIdle, _close);
  }

  static void _close() {
    _idle?.cancel();
    final window = _open;
    if (window == null) return;
    _open = null;
    final wallMs = window.wall.elapsedMilliseconds;
    Timer(_tail, () {
      window.stopListening();
      final line = jsonEncode({
        'window': window.name,
        'at': DateTime.now().toUtc().toIso8601String(),
        'wall_ms': wallMs,
        if (window.events > 0) 'events': window.events,
        ...summarizeFrames(window.frames),
        if (traceFrames)
          'rasters': [
            for (final f in window.frames)
              (f.rasterDuration.inMicroseconds / 1000.0).round(),
          ],
      });
      unawaited(_append(line));
    });
  }

  /// Records a phase of a longer job as its own line. Only one window can be open
  /// at a time, so a load that has to be broken down cannot nest windows; it stops
  /// a watch around each phase instead. [count] is whatever the phase produced,
  /// which is what tells a slow phase from a phase with more work than it should
  /// have.
  static void span(String name, Stopwatch watch, {int? count}) {
    if (!perfTraceEnabled) return;
    unawaited(
      _append(
        jsonEncode({
          'window': name,
          'at': DateTime.now().toUtc().toIso8601String(),
          'span_ms': watch.elapsedMilliseconds,
          'count': ?count,
        }),
      ),
    );
  }

  /// Records free-form numbers under [name]: how many images were live, how many
  /// bytes they held, how many decodes were still queued. A phase span cannot
  /// carry that, and guessing at them from the outside is what cost a round.
  static void note(String name, Map<String, Object?> data) {
    if (!perfTraceEnabled) return;
    unawaited(
      _append(
        jsonEncode({
          'window': name,
          'at': DateTime.now().toUtc().toIso8601String(),
          ...data,
        }),
      ),
    );
  }

  /// Appends one JSON line to the trace file.
  static Future<void> appendLine(String line) => _append(line);

  // Writes are chained, not fired in parallel: two phases recorded in the same
  // tick (the cache read and the cells of one load) opened the file at the same
  // time and their lines came out interleaved and unreadable, which looks exactly
  // like a phase that never ran.
  static Future<void> _writes = Future<void>.value();

  static Future<void> _append(String line) {
    // The only console the box has: the logger writes to a private file, and
    // `dart:developer` does not reach logcat in a profile build. Every line goes
    // out here, phases included — a span that only reaches the file is a phase
    // nobody on a television can read.
    // ignore: avoid_print
    if (traceToConsole) print(line);
    return _writes = _writes.then((_) => _appendNow(line));
  }

  static Future<void> _appendNow(String line) async {
    try {
      var file = _file;
      if (file == null) {
        final dir = await getApplicationSupportDirectory();
        file = _file = File('${dir.path}/perf_trace.jsonl');
      }
      await file.writeAsString('$line\n', mode: FileMode.append);
    } catch (e) {
      Log.warn('perf', 'could not write the perf trace', error: e);
    }
  }
}

/// Marks along the app's start, in milliseconds since the first mark, so a slow
/// start can be told apart by phase. Always recorded (a handful of list appends,
/// until [flush]); written to the perf trace as one `boot` line only when the build
/// turns tracing on, and always logged at info level.
class BootTrace {
  BootTrace._();

  static final Stopwatch _clock = Stopwatch();
  static final List<(String, int)> _marks = [];
  static bool _flushed = false;

  /// The marks so far, in order (the perf suite reads them).
  static List<(String, int)> get marks => List.unmodifiable(_marks);

  /// Stretches where something else had the isolate, as (at ms, gap ms).
  ///
  /// The marks say when a phase ended, never whether the isolate was free in
  /// between: a cold start shows `first_frame` at 2.2 s and nothing in the marks
  /// tells a slow engine start from a busy isolate. That difference is the whole
  /// question — a viewer feels the second one as a freeze, and the system ends up
  /// calling it an ANR. A timer that should fire every [_heartbeatPeriod] answers
  /// it: every gap it cannot keep is time the UI isolate was not running.
  static List<(int, int)> get gaps => List.unmodifiable(_gaps);
  static final List<(int, int)> _gaps = [];
  static Timer? _heartbeat;
  static const _heartbeatPeriod = Duration(milliseconds: 50);
  static const _heartbeatFloorMs = 80;

  /// Keeps the heartbeat running after the boot marks are written, so a stall
  /// later in the session gets a number too.
  ///
  /// The boot recording ends when the channel is on air, and a viewer's freeze an
  /// hour later is the same phenomenon — an isolate that stopped running — with no
  /// trace at all. A run whose OSD took 7.3 s to show thirteen frames looked like a
  /// rendering problem until the window's own numbers said the frames were cheap
  /// and there were almost none of them.
  static void watchStalls() {
    if (!perfTraceEnabled) return;
    _watchStalls = true;
  }

  static bool _watchStalls = false;
  static const _stallFloorMs = 400;

  static void startHeartbeat() {
    if (!perfTraceEnabled || _heartbeat != null) return;
    if (!_clock.isRunning) _clock.start();
    var last = _clock.elapsedMilliseconds;
    _heartbeat = Timer.periodic(_heartbeatPeriod, (_) {
      final now = _clock.elapsedMilliseconds;
      final gap = now - last;
      last = now;
      if (_flushed && _watchStalls) {
        if (gap >= _stallFloorMs) {
          Log.info('boot', 'stall: ${gap}ms at ${now}ms since start');
          unawaited(
            PerfTrace.appendLine(
              jsonEncode({
                'window': 'stall',
                'at': DateTime.now().toUtc().toIso8601String(),
                'at_ms': now,
                'gap': gap,
              }),
            ),
          );
        }
        return;
      }
      if (gap >= _heartbeatFloorMs) _gaps.add((now, gap));
    });
  }

  static void stopHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = null;
  }

  static void mark(String name) {
    if (_flushed) return;
    if (!_clock.isRunning) _clock.start();
    _marks.add((name, _clock.elapsedMilliseconds));
  }

  /// Ends the recording (once per process): logs the marks and, when tracing is
  /// on, appends them to the trace file.
  static void flush() {
    if (_flushed || _marks.isEmpty) return;
    _flushed = true;
    final byName = {for (final m in _marks) m.$1: m.$2};
    if (!_watchStalls) stopHeartbeat();
    Log.info(
      'boot',
      'phases (ms since start): ${byName.entries.map((e) => '${e.key}=${e.value}').join(' ')}',
    );
    if (_gaps.isNotEmpty) {
      Log.info(
        'boot',
        'isolate gaps: ${_gaps.map((g) => '${g.$2}ms@${g.$1}').join(' ')}',
      );
    }
    if (!perfTraceEnabled) return;
    unawaited(
      PerfTrace.appendLine(
        jsonEncode({
          'window': 'boot',
          'at': DateTime.now().toUtc().toIso8601String(),
          'marks_ms': byName,
          if (_gaps.isNotEmpty)
            'gaps_ms': [
              for (final g in _gaps) {'at': g.$1, 'gap': g.$2},
            ],
        }),
      ),
    );
  }

  /// Starts over (tests that boot the app more than once in a process).
  static void reset() {
    _flushed = false;
    _marks.clear();
    _clock.reset();
    _clock.stop();
  }
}
