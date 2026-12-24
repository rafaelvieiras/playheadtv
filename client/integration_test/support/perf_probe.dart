// Resource measurements for the performance suites (perf_*_test.dart).
//
// A [PerfProbe] records, per named phase: wall time, every frame the engine
// reported (build/raster/total spans), and the process CPU and RSS. The result
// is one JSON document, printed as a `PERF_JSON {...}` line (the GUI runner keeps
// the suite log) and written to `$PERF_OUT` when that is set.
//
// Absolute numbers depend on the machine (a software-GL container is not a TV
// box); the point is to compare the same suite on the same setup before and
// after a change, so every report carries `env` to make that visible.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:client/services/perf_stats.dart';
import 'package:flutter/scheduler.dart';

class PhaseResult {
  PhaseResult({
    required this.name,
    required this.wallMs,
    required this.frames,
    required this.cpuPercent,
    required this.rssMb,
    required this.memoryProfile,
    this.marks = const {},
  });

  final String name;
  final int wallMs;
  final List<FrameTiming> frames;
  final double cpuPercent;
  final double rssMb;

  /// Process RSS over the phase: start, end, peak and regularly sampled values
  /// (MB). This is the memory profile saved beside the frame numbers; on a
  /// target without `/proc` it degrades to empty.
  final Map<String, Object?> memoryProfile;

  /// Milliseconds from the start of the phase to each named moment inside it.
  final Map<String, int> marks;

  static double _ms(Duration d) => d.inMicroseconds / 1000.0;

  static double _percentile(List<double> sorted, double p) {
    if (sorted.isEmpty) return 0;
    final index = ((sorted.length - 1) * p).round();
    return sorted[index];
  }

  Map<String, Object?> toJson() {
    final totals = frames.map((f) => _ms(f.totalSpan)).toList()..sort();
    final builds = frames.map((f) => _ms(f.buildDuration)).toList()..sort();
    final rasters = frames.map((f) => _ms(f.rasterDuration)).toList()..sort();
    double avg(List<double> v) =>
        v.isEmpty ? 0 : v.reduce((a, b) => a + b) / v.length;
    double round(double v) => (v * 100).roundToDouble() / 100;
    return {
      'wall_ms': wallMs,
      'frames': frames.length,
      // Frames over 1.5x the 60 Hz budget, the DevTools "jank" criterion.
      'jank_frames': totals.where((t) => t > 1000 / 60 * 1.5).length,
      'frame_total_ms': {
        'avg': round(avg(totals)),
        'p95': round(_percentile(totals, 0.95)),
        'max': round(totals.isEmpty ? 0 : totals.last),
      },
      'build_ms': {
        'avg': round(avg(builds)),
        'p95': round(_percentile(builds, 0.95)),
        'max': round(builds.isEmpty ? 0 : builds.last),
      },
      'raster_ms': {
        'avg': round(avg(rasters)),
        'p95': round(_percentile(rasters, 0.95)),
        'max': round(rasters.isEmpty ? 0 : rasters.last),
      },
      'cpu_percent': round(cpuPercent),
      'rss_mb': round(rssMb),
      if (memoryProfile.isNotEmpty) 'memory_mb': memoryProfile,
      if (marks.isNotEmpty) 'marks_ms': marks,
    };
  }
}

class PerfProbe {
  PerfProbe(this.suite);

  final String suite;
  final List<PhaseResult> phases = [];
  final Map<String, Object?> extra = {};

  List<FrameTiming>? _frames;
  Stopwatch? _wall;
  String? _phase;
  Map<String, int> _marks = {};
  final List<double> _rssSamples = [];
  Timer? _memoryTimer;
  double? _rssStart;
  int? _cpuStartTicks;
  double? _cpuStartWall;

  /// utime+stime from /proc/self/stat (Linux and Android). Android's
  /// Platform.isLinux is false, so the app's own ProcessStats skips it there;
  /// this harness reads /proc directly on both targets.
  static int? _readCpuTicks() {
    try {
      final raw = File('/proc/self/stat').readAsStringSync();
      final after = raw.substring(raw.lastIndexOf(')') + 2).split(' ');
      return int.parse(after[11]) + int.parse(after[12]);
    } catch (_) {
      return null;
    }
  }

  /// Process RSS in MB from `/proc/self/status` (VmRSS). `/proc` is absent on
  /// the web target; this harness only runs where the integration test can read
  /// its own process (desktop and Android).
  static double? _readRssMb() {
    try {
      final status = File('/proc/self/status').readAsStringSync();
      final match = RegExp(
        r'^VmRSS:\s+(\d+)\s+kB',
        multiLine: true,
      ).firstMatch(status);
      if (match == null) return null;
      return int.parse(match.group(1)!) / 1024.0;
    } catch (_) {
      return null;
    }
  }

  void _sampleMemory() {
    final rss = _readRssMb();
    if (rss == null) return;
    _rssSamples.add((rss * 10).roundToDouble() / 10);
  }

  Map<String, Object?> _memoryProfile(double? endMb) {
    final samples = List<double>.from(_rssSamples);
    if (samples.isEmpty) return const {};
    final start = _rssStart ?? samples.first;
    final peak = samples.reduce((a, b) => a > b ? a : b);
    final low = samples.reduce((a, b) => a < b ? a : b);
    return {
      'start': start,
      'end': endMb == null ? samples.last : (endMb * 10).roundToDouble() / 10,
      'peak': peak,
      'min': low,
      'samples': samples.length > 240
          // Long phases keep a bounded profile: every other sample past 240.
          ? [for (var i = 0; i < samples.length; i += 2) samples[i]]
          : samples,
      'sample_interval_ms': 200,
    };
  }

  void _onTimings(List<FrameTiming> timings) => _frames?.addAll(timings);

  /// Starts a phase; ends the previous one if the caller forgot.
  Future<void> begin(String name) async {
    if (_phase != null) await end();
    _frames = [];
    _marks = {};
    _rssSamples.clear();
    _phase = name;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    // Prime the CPU sampler: its first reading has no delta to report.
    await ProcessStats.instance.sample();
    _rssStart = _readRssMb() ?? (ProcessStats.instance.rssKb / 1024.0);
    _cpuStartTicks = _readCpuTicks();
    _cpuStartWall = DateTime.now().microsecondsSinceEpoch / 1e6;
    _sampleMemory();
    _memoryTimer?.cancel();
    _memoryTimer = Timer.periodic(
      const Duration(milliseconds: 200),
      (_) => _sampleMemory(),
    );
    _wall = Stopwatch()..start();
  }

  /// Records that [name] happened now, relative to the start of the phase.
  void mark(String name) {
    _marks[name] = _wall!.elapsedMilliseconds;
    _sampleMemory();
  }

  /// Ends the current phase and records it. FrameTimings are delivered a moment
  /// after the frame, so it waits briefly for the tail to arrive.
  Future<PhaseResult> end() async {
    final name = _phase!;
    final wallMs = _wall!.elapsedMilliseconds;
    await ProcessStats.instance.sample();
    var cpu = ProcessStats.instance.cpuPercent;
    final rss = _readRssMb() ?? (ProcessStats.instance.rssKb / 1024.0);
    final endTicks = _readCpuTicks();
    final endWall = DateTime.now().microsecondsSinceEpoch / 1e6;
    if (endTicks != null && _cpuStartTicks != null && _cpuStartWall != null) {
      final seconds = endWall - _cpuStartWall!;
      if (seconds > 0) {
        cpu = (endTicks - _cpuStartTicks!) / 100.0 / seconds * 100.0;
      }
    }
    _memoryTimer?.cancel();
    _memoryTimer = null;
    _sampleMemory();
    final memory = _memoryProfile(_readRssMb() ?? rss);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    final result = PhaseResult(
      name: name,
      wallMs: wallMs,
      frames: _frames ?? [],
      cpuPercent: cpu,
      rssMb: rss,
      memoryProfile: memory,
      marks: _marks,
    );
    phases.add(result);
    _frames = null;
    _phase = null;
    _wall = null;
    return result;
  }

  Map<String, Object?> toJson() => {
    'suite': suite,
    'env': {
      'os': Platform.operatingSystem,
      'cpus': Platform.numberOfProcessors,
      'display': Platform.environment['DISPLAY'] != null,
      'container':
          Platform.environment['GUI_RUN'] != null ||
          File('/.dockerenv').existsSync(),
      'mode': const bool.fromEnvironment('dart.vm.product')
          ? 'release'
          : const bool.fromEnvironment('dart.vm.profile')
          ? 'profile'
          : 'debug',
    },
    'phases': {for (final p in phases) p.name: p.toJson()},
    ...extra,
  };

  /// Prints the report and, when `PERF_OUT` names a file, writes it there.
  void report() {
    final json = jsonEncode(toJson());
    // ignore: avoid_print
    print('PERF_JSON $json');
    // A single JSON line can exceed logcat's per-line limit on Android; the
    // chunked copy is reassembled by the benchmark runner.
    if (Platform.isAndroid) {
      const chunk = 800;
      // ignore: avoid_print
      print('PERF_JSON_CHUNKS_BEGIN');
      for (var i = 0; i < json.length; i += chunk) {
        // ignore: avoid_print
        print(
          'PERF_JSON_CHUNK ${json.substring(i, i + chunk > json.length ? json.length : i + chunk)}',
        );
      }
      // ignore: avoid_print
      print('PERF_JSON_CHUNKS_END');
    }
    final out = Platform.environment['PERF_OUT'];
    if (out != null && out.isNotEmpty) {
      File(out).writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(toJson())}\n',
      );
    }
  }
}
