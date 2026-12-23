import 'package:flutter_test/flutter_test.dart';

import 'package:client/log/log.dart';
import 'package:client/log/memory_log_sink.dart';

void main() {
  setUp(() => Log.configure(level: LogLevel.error));
  tearDown(() async {
    Log.setConsoleMirror(false);
    await Log.close();
    Log.configure(level: LogLevel.error);
  });

  test('Log.ring exposes the in-memory sink for diagnostics', () {
    final sink = MemoryLogSink();
    Log.configure(level: LogLevel.debug, sink: sink);
    Log.info('app', 'started');
    Log.warn('cache', 'fell back');
    expect(Log.ring, same(sink));
    expect(sink.lines, hasLength(2));
    expect(sink.lines.first, contains('started'));
    expect(Log.filePath, isNull);
    expect(Log.directoryPath, isNull);
    expect(Log.ring!.bundleText(header: '# head'), contains('# head'));
    expect(Log.ring!.bundleText(), contains('fell back'));
  });

  test('the ring keeps only the newest lines and bytes', () async {
    final sink = MemoryLogSink(maxLines: 3);
    for (var i = 0; i < 5; i++) {
      sink.add('line $i');
    }
    expect(sink.lines, ['line 2', 'line 3', 'line 4']);

    final bytes = MemoryLogSink(maxLines: 10, maxBytes: 12);
    bytes.add('1234');
    bytes.add('5678');
    bytes.add('90ab');
    expect(bytes.lines, ['5678', '90ab'], reason: 'oldest dropped until the budget fits');

    final one = MemoryLogSink(maxLines: 10, maxBytes: 2);
    one.add('a line longer than the budget');
    expect(one.lines, hasLength(1), reason: 'the newest line is kept even if over the budget');
  });

  test('no file: exportBundle returns null, close stops accepting lines', () async {
    final sink = MemoryLogSink();
    Log.configure(level: LogLevel.info, sink: sink);
    expect(await Log.exportBundle(), isNull);
    await sink.close();
    sink.add('after close');
    expect(sink.lines, isEmpty);
  });
}
