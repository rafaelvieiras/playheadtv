// The native performance probes: the trace file under the app's support
// directory, and the process CPU/RSS counters from /proc.
import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../log/log.dart';
import '../ports.dart' show PerfTraceSink, ProcessSample;

/// Appends one JSON line to `perf_trace.jsonl` in the app's support directory.
class FilePerfTraceSink implements PerfTraceSink {
  File? _file;

  @override
  Future<void> append(String line) async {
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

/// One sample of `/proc/self/stat` (CPU ticks) and `/proc/self/status` (RSS).
/// Null on a platform without `/proc` or when the read fails.
Future<ProcessSample?> readProcessSample() async {
  if (!Platform.isLinux) return null;
  try {
    final statRaw = await File('/proc/self/stat').readAsString();
    // field 2 (comm) comes in parentheses and may contain spaces — cut
    // everything up to the last ')' so the following fields don't get
    // misaligned.
    final afterComm = statRaw.substring(statRaw.lastIndexOf(')') + 2);
    final fields = afterComm.split(' ');
    // fields[0] = field 3 (state) of /proc/pid/stat; utime is field 14,
    // stime is 15 => indexes 11 and 12 here.
    final utime = int.parse(fields[11]);
    final stime = int.parse(fields[12]);
    int? rssKb;
    try {
      final statusRaw = await File('/proc/self/status').readAsString();
      final match = RegExp(r'VmRSS:\s+(\d+) kB').firstMatch(statusRaw);
      if (match != null) rssKb = int.parse(match.group(1)!);
    } catch (_) {}
    return ProcessSample(utime: utime, stime: stime, rssKb: rssKb, at: DateTime.now());
  } catch (_) {
    return null;
  }
}
