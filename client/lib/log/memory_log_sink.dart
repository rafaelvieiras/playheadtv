// The in-memory log sink for a platform without a writable log file (the
// browser): a bounded ring of the most recent lines, shown by the diagnostics
// page. There is no rotation and no file; the browser console is the live view.
import 'log_sink.dart';

class MemoryLogSink implements RingLogSink {
  MemoryLogSink({this.maxLines = 1000, this.maxBytes = 128 * 1024});

  /// Most lines kept; the oldest are dropped first.
  final int maxLines;

  /// Approximate character budget of the ring (a line costs its length + 1).
  final int maxBytes;

  final List<String> _lines = <String>[];
  int _bytes = 0;
  bool _closed = false;

  @override
  void add(String line) {
    if (_closed) return;
    _lines.add(line);
    _bytes += line.length + 1;
    while (_lines.length > maxLines || (_bytes > maxBytes && _lines.length > 1)) {
      final removed = _lines.removeAt(0);
      _bytes -= removed.length + 1;
    }
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    _closed = true;
  }

  /// There is no file to write a bundle to: the ring is the bundle.
  @override
  Future<String?> writeBundle({String header = ''}) async => null;

  @override
  String? get directoryPath => null;

  @override
  String? get filePath => null;

  @override
  List<String> get lines => List<String>.unmodifiable(_lines);

  @override
  String bundleText({String header = ''}) {
    final buffer = StringBuffer();
    if (header.isNotEmpty) buffer.writeln(header);
    for (final line in _lines) {
      buffer.writeln(line);
    }
    return buffer.toString();
  }
}
