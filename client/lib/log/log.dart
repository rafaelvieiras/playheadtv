// The one logging entry point of the client and the updater. Pure Dart (no
// Flutter imports, no file system: the sink is installed by the platform).
//
//   Log.info('player', 'channel loaded in ${ms}ms');
//   Log.error('player', 'media open failed', error: e, stack: st);
//
// Never use print/debugPrint in app code and never log a secret: the logger
// redacts the API key, the device token and Authorization values itself, but a
// message should not carry them in the first place. Levels:
//  - error: a failure the user could notice or a maintainer must see. No media
//    titles or paths.
//  - warn: something unexpected that was handled (a retry, a fallback). No
//    media titles or paths.
//  - info: lifecycle summaries (a channel loaded, a sync finished).
//  - debug: step-by-step detail (preloads, crossfades, queue waits).
//  - trace: very chatty detail.
// Logging never throws, never blocks (file writes are buffered and drained by
// a timer) and never touches the widget tree. See docs/ARCHITECTURE.md "Client
// logging".
import 'dart:collection';

import 'log_level.dart';
import 'log_sink.dart';
import 'redact.dart';

export 'log_level.dart';

class Log {
  Log._();

  static LogLevel _level = LogLevel.error;
  static LogLevel _configured = LogLevel.error;
  static LogSink? _sink;
  static String _operatingSystem = '';
  static final Redactor _redactor = Redactor();
  static final Queue<String> _tail = Queue<String>();
  static const tailCapacity = 50;

  /// A longer message (a stack trace, an HTTP body) is cut here.
  static const maxMessageLength = 4000;
  static void Function(String line)? _extraSink;

  /// Recent behaviour events, attached to every error line (see
  /// `log/diag.dart`). Null when the diagnostics are off.
  static List<String> Function()? trailProvider;

  /// Notified of every line that is written, so a bounded trail can hold the
  /// last few hundred without the app logging anything twice. Null when the
  /// diagnostics are off.
  static void Function(LogLevel at, String tag, String text)? lineSink;

  /// How many trail lines an error line carries: the last minute is enough to
  /// see the path, and a longer block hides the error itself.
  static const trailLines = 12;

  /// Mirrors every line to [sink] as well (the file, when there is one).
  /// Installed by a peek build so `adb logcat` sees what the app logged on a
  /// device whose log file is not reachable; null in every normal build.
  static void mirrorTo(void Function(String line)? sink) {
    _extraSink = sink;
  }

  /// Where the console mirror goes and from which level. Null is off: writing to
  /// `logcat` is real I/O on the writer's thread, so it is opt-in and it carries
  /// only what a person reading a live stream wants — warnings, errors, and the
  /// heartbeat the diagnostics send with [console].
  static void Function(String line)? _consoleSink;
  static LogLevel _consoleMinLevel = LogLevel.warn;

  static void setConsoleMirror(
    bool on, {
    void Function(String line)? sink,
    LogLevel minLevel = LogLevel.warn,
  }) {
    _consoleMinLevel = minLevel;
    _consoleSink = on ? (sink ?? print) : null;
  }

  static bool get consoleMirrorOn => _consoleSink != null;

  /// The in-memory ring sink when the platform keeps the log that way (the
  /// browser), else null. Diagnostics can show the ring when there is no file.
  static RingLogSink? get ring => _sink is RingLogSink ? _sink as RingLogSink : null;

  /// Writes one line to the console mirror only, never to the file: the
  /// heartbeat of a live session, which would otherwise flood the file it is
  /// meant to describe.
  static void console(String line) {
    try {
      _consoleSink?.call(line);
    } catch (_) {}
  }

  /// The level in force right now.
  static LogLevel get level => _level;

  /// The level the app started with (before any Settings change); what the
  /// level returns to at the next start.
  static LogLevel get configuredLevel => _configured;

  /// The directory of the log file, or null when logging to a file is off.
  static String? get directoryPath => _sink?.directoryPath;

  /// The current log file path, or null when logging to a file is off.
  static String? get filePath => _sink?.filePath;

  /// True when a message at [at] would be written.
  static bool enabled(LogLevel at) => at.index <= _level.index;

  /// Sets up the logger. [level] is both the active and the configured level;
  /// [sink] null keeps the log in memory only (the tail). [secrets] are
  /// redacted wherever they appear. [extraSink] (tests) also receives every
  /// written line. [operatingSystem] names the platform in the exported bundle
  /// header.
  static void configure({
    required LogLevel level,
    LogSink? sink,
    Iterable<String?> secrets = const [],
    void Function(String line)? extraSink,
    String operatingSystem = '',
  }) {
    try {
      _level = level;
      _configured = level;
      _operatingSystem = operatingSystem;
      _redactor.setSecrets(secrets);
      _tail.clear();
      _extraSink = extraSink;
      final old = _sink;
      _sink = sink;
      if (old != null) {
        // Fire and forget; a failure to close an old file is irrelevant.
        old.close().catchError((Object _) {});
      }
    } catch (_) {}
  }

  /// Changes the active level for this run only (the Settings choice). The
  /// configured level, and so the next start, is untouched.
  static void setRuntimeLevel(LogLevel level) {
    final changed = _level != level;
    _level = level;
    if (changed && enabled(LogLevel.info)) _write(LogLevel.info, 'log', 'level set to ${level.label} until restart');
  }

  /// Replaces the secrets the logger redacts literally.
  static void setSecrets(Iterable<String?> secrets) {
    try {
      _redactor.setSecrets(secrets);
    } catch (_) {}
  }

  /// The last written lines (already redacted), oldest first, at most [count].
  static List<String> tail([int count = 10]) {
    try {
      final all = _tail.toList();
      return all.length <= count ? all : all.sublist(all.length - count);
    } catch (_) {
      return const [];
    }
  }

  static void error(String tag, Object message, {Object? error, StackTrace? stack}) =>
      _log(LogLevel.error, tag, message, error, stack);
  static void warn(String tag, Object message, {Object? error, StackTrace? stack}) =>
      _log(LogLevel.warn, tag, message, error, stack);
  static void info(String tag, Object message, {Object? error, StackTrace? stack}) =>
      _log(LogLevel.info, tag, message, error, stack);
  static void debug(String tag, Object message, {Object? error, StackTrace? stack}) =>
      _log(LogLevel.debug, tag, message, error, stack);
  static void trace(String tag, Object message, {Object? error, StackTrace? stack}) =>
      _log(LogLevel.trace, tag, message, error, stack);

  /// [message] is a String, or a `String Function()` that is only called when
  /// the level is enabled (use it where building the text costs something).
  static void _log(LogLevel at, String tag, Object message, Object? error, StackTrace? stack) {
    if (at.index > _level.index) return;
    try {
      var text = message is String Function() ? message() : '$message';
      if (error != null) text = '$text: $error';
      if (stack != null && (at == LogLevel.error || _level.index >= LogLevel.debug.index)) text = '$text\n$stack';
      _write(at, tag, text);
    } catch (_) {}
  }

  static void _write(LogLevel at, String tag, String text) {
    try {
      final stamp = DateTime.now().toUtc().toIso8601String();
      if (text.length > maxMessageLength) text = '${text.substring(0, maxMessageLength)}... (truncated)';
      final body = _redactor.redact(text).trimRight().replaceAll('\n', '\n    ');
      try {
        lineSink?.call(at, tag, body);
      } catch (_) {}
      _push('$stamp ${at.label.toUpperCase().padRight(5)} [$tag] $body', at);
      // An error is read long after it happened, by someone who was not there:
      // the trail of what the app had just been asked to do turns "Exception"
      // into a path to reproduce. Only on errors, so the cost is per failure.
      if (at == LogLevel.error) _pushTrail(stamp);
    } catch (_) {}
  }

  static void _pushTrail(String stamp) {
    final provider = trailProvider;
    if (provider == null) return;
    try {
      final lines = provider();
      if (lines.isEmpty) return;
      final first = lines.length > trailLines ? lines.length - trailLines : 0;
      for (var i = first; i < lines.length; i++) {
        _push('$stamp ERROR [trail] ${_redactor.redact(lines[i])}');
      }
    } catch (_) {}
  }

  /// One finished line: memory tail, file, console mirror.
  static void _push(String line, [LogLevel? at]) {
    _tail.addLast(line);
    while (_tail.length > tailCapacity) {
      _tail.removeFirst();
    }
    _sink?.add(line);
    _extraSink?.call(line);
    if (at != null && at.index <= _consoleMinLevel.index) _consoleSink?.call(line);
  }

  /// Writes what is queued. Completes when it is on its way to disk.
  static Future<void> flush() async {
    try {
      await _sink?.flush();
    } catch (_) {}
  }

  /// Flushes and closes the file (tests, and the app on exit).
  static Future<void> close() async {
    try {
      final f = _sink;
      _sink = null;
      await f?.close();
    } catch (_) {}
  }

  /// Concatenates the rotated logs and the current one into one `.txt` in the
  /// log directory. Returns its path, or null when there is no log file or it
  /// could not be written.
  static Future<String?> exportBundle({String? appVersion}) async {
    try {
      final f = _sink;
      if (f == null) return null;
      final header = '# Playhead TV log bundle. Secrets are redacted; review it before sharing.\n'
          '# version: ${appVersion ?? 'unknown'}, level: ${_level.label}, os: $_operatingSystem';
      return await f.writeBundle(header: header);
    } catch (_) {
      return null;
    }
  }
}
