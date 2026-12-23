// Where [Log] lines go when the platform keeps a file (native: rotated files
// under the install's state directory). The logger itself stays pure Dart; a
// platform without a writable file simply installs no sink.
abstract class LogSink {
  /// Queues [line] (no trailing newline) for writing. Returns at once.
  void add(String line);

  /// Writes everything queued so far; completes when it is on its way to disk.
  Future<void> flush();

  /// Flushes and releases the file. Further lines are dropped.
  Future<void> close();

  /// Concatenates the logs into one bundle file and returns its path, or null
  /// when there is nothing to bundle or the write failed.
  Future<String?> writeBundle({String header = ''});

  /// Directory holding the log files, or null when there is none.
  String? get directoryPath;

  /// The current log file, or null when there is none.
  String? get filePath;
}

/// A sink that keeps recent lines in memory instead of on disk (a browser has
/// no log file). The diagnostics page can show the ring and copy it as a
/// bundle, so the log is still readable when no file exists.
abstract interface class RingLogSink implements LogSink {
  /// The lines held, oldest first.
  List<String> get lines;

  /// The ring as one shareable text body (the same header shape as a file
  /// bundle). Returns an empty string when there is nothing to show.
  String bundleText({String header = ''});
}
