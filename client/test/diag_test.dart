import 'dart:convert';
import 'dart:io';

import 'package:client/log/diag.dart';
import 'package:client/log/log.dart';
import 'package:client/platform/io/file_session_marker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The diagnostics listen to the scheduler's frame timings, so the binding has
  // to exist before they start.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PositionDrift', () {
    test('a window where media and wall advance together is no drift', () {
      final drift = PositionDrift();
      expect(drift.add(wallMs: 1000, positionMs: 5000, playing: true), isNull);
      expect(drift.add(wallMs: 2000, positionMs: 6000, playing: true), 0);
      expect(drift.samples, 1);
    });

    test('media advancing slower than the wall reads as negative drift', () {
      final drift = PositionDrift();
      drift.add(wallMs: 1000, positionMs: 5000, playing: true);
      // 1.2 s of wall, 1.0 s of media: the picture is 200 ms behind real time.
      expect(drift.add(wallMs: 2200, positionMs: 6000, playing: true), -200);
    });

    test('a paused stream is not drift: the window is dropped', () {
      final drift = PositionDrift();
      drift.add(wallMs: 1000, positionMs: 5000, playing: true);
      expect(drift.add(wallMs: 2000, positionMs: 5000, playing: false), isNull);
      // The first window after the pause has nothing to compare against.
      expect(drift.add(wallMs: 3000, positionMs: 5000, playing: true), isNull);
      expect(drift.add(wallMs: 4000, positionMs: 6000, playing: true), 0);
    });

    test('a window that spans more than five seconds is not compared', () {
      final drift = PositionDrift();
      drift.add(wallMs: 1000, positionMs: 5000, playing: true);
      // A window this long holds a stall or a reopen; comparing it would report
      // the recovery as drift.
      expect(drift.add(wallMs: 9000, positionMs: 5200, playing: true), isNull);
    });
  });

  group('FreezeWatch', () {
    test('a tick on time is not a freeze', () {
      final watch = FreezeWatch(const Duration(milliseconds: 250));
      expect(watch.tick(0, floorMs: 700), isNull);
      expect(watch.tick(250, floorMs: 700), isNull);
      expect(watch.tick(500, floorMs: 700), isNull);
    });

    test('a gap it could not keep is reported in milliseconds', () {
      final watch = FreezeWatch(const Duration(milliseconds: 250));
      watch.tick(0, floorMs: 700);
      expect(watch.tick(250, floorMs: 700), isNull);
      expect(watch.tick(5250, floorMs: 700), 5000);
    });
  });

  group('Trail', () {
    test('keeps the newest lines and reports them oldest first', () {
      final trail = Trail(3);
      trail.add('a', 'one');
      trail.add('b', 'two');
      trail.add('c', 'three');
      trail.add('d', 'four');
      expect(trail.length, 3);
      expect(trail.dump(), ['2 b two', '3 c three', '4 d four']);
    });

    test('dump(n) takes the newest n', () {
      final trail = Trail(10);
      for (var i = 1; i <= 6; i++) {
        trail.add('t', 'line $i');
      }
      expect(trail.dump(2), ['5 t line 5', '6 t line 6']);
    });
  });

  group('Diag session marker', () {
    late Directory dir;
    late List<String> lines;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('diag-test');
      lines = <String>[];
      Log.configure(level: LogLevel.trace, extraSink: lines.add);
    });

    tearDown(() {
      Diag.stop();
      Log.configure(level: LogLevel.error);
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('a clean stop removes the marker, so the next start says nothing', () async {
      await Diag.start(version: '9.9.9', marker: FileSessionMarker(dir));
      final marker = File('${dir.path}/session.json');
      expect(marker.existsSync(), isTrue);
      Diag.stop();
      expect(marker.existsSync(), isFalse);
      lines.clear();
      await Diag.start(version: '9.9.9', marker: FileSessionMarker(dir));
      expect(lines.any((l) => l.contains('previous run')), isFalse);
    });

    test('a marker left in the foreground is reported as a run that was killed', () async {
      // What a killed process leaves behind: the marker, last renewed while the
      // viewer was watching.
      File('${dir.path}/session.json').writeAsStringSync(
        jsonEncode({
          'version': '0.9.9',
          'opened_at': '2026-12-10T01:00:00Z',
          'renewed_at': '2026-12-10T02:11:07Z',
          'uptime_ms': 4267000,
          'freezes': 2,
          'state': 'foreground',
          'context': {'channel': '7 Music', 'program': 'Some film'},
        }),
      );
      await Diag.start(version: '0.9.10', marker: FileSessionMarker(dir));
      final line = lines.firstWhere((l) => l.contains('previous run'));
      expect(line, contains('WARN'));
      expect(line, contains('foreground'));
      expect(line, contains('2026-12-10T02:11:07Z'));
      expect(line, contains('Some film'));
    });

    test('a marker left in the background is routine, not a crash', () async {
      File('${dir.path}/session.json').writeAsStringSync(
        jsonEncode({
          'version': '0.9.9',
          'renewed_at': '2026-12-10T02:11:07Z',
          'state': 'background',
          'context': <String, Object?>{},
        }),
      );
      await Diag.start(version: '0.9.10', marker: FileSessionMarker(dir));
      final line = lines.firstWhere((l) => l.contains('previous run'));
      expect(line, contains('INFO'));
      expect(line, isNot(contains('killed')));
    });

    test('lines written while the diagnostics run feed the trail, and errors carry it', () async {
      await Diag.start(version: '9.9.9', marker: FileSessionMarker(dir));
      Log.info('player', 'channel 7 opened');
      Log.error('player', 'media open failed');
      final trail = Log.tail(6).join('\n');
      expect(trail, contains('[trail]'));
      expect(trail, contains('channel 7 opened'));
    });

    test('the marker carries the context the player set', () async {
      await Diag.start(version: '9.9.9', marker: FileSessionMarker(dir));
      Diag.setContext('channel', '7 Music');
      Diag.markBackground();
      final marker =
          jsonDecode(File('${dir.path}/session.json').readAsStringSync()) as Map;
      expect((marker['context'] as Map)['channel'], '7 Music');
      expect(marker['state'], 'background');
    });

    test('a renewal off the timer lands without the caller waiting', () async {
      await Diag.start(version: '9.9.9', marker: FileSessionMarker(dir));
      final marker = File('${dir.path}/session.json');
      Diag.markBackground();
      expect((jsonDecode(marker.readAsStringSync()) as Map)['state'], 'background');
      // Foreground is the renewal that must not block: the isolate is about to
      // draw the picture the viewer came back for.
      Diag.markForeground();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect((jsonDecode(marker.readAsStringSync()) as Map)['state'], 'foreground');
      expect(File('${marker.path}.tmp').existsSync(), isFalse);
    });

    test('a renewal in flight when the run closes does not resurrect the marker', () async {
      // The store is slow enough to matter on a television box, so a renewal can
      // still be writing when the app goes away. If it renamed afterwards, the
      // next start would report a clean stop as a run that was killed.
      await Diag.start(version: '9.9.9', marker: FileSessionMarker(dir));
      final marker = File('${dir.path}/session.json');
      Diag.markBackground();
      Diag.markForeground();
      Diag.stop();
      expect(marker.existsSync(), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(marker.existsSync(), isFalse);
      expect(File('${marker.path}.tmp').existsSync(), isFalse);
    });
  });

  group('a picture that stops while the stream plays', () {
    late Directory dir;
    late List<String> lines;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('diag-blind');
      lines = <String>[];
      Log.configure(level: LogLevel.trace, extraSink: lines.add);
    });

    tearDown(() {
      Diag.playback = null;
      Diag.stop();
      Log.configure(level: LogLevel.error);
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    testWidgets('is reported once the seconds stand', (tester) async {
      // The sound comes from the native player, so a stopped picture is what the
      // viewer hears as a freeze: no frame drawn, the stream still playing.
      await Diag.start(version: '9.9.9', marker: FileSessionMarker(dir));
      Diag.playback = () => const DiagPlayback(
            playing: true,
            buffering: false,
            hasError: false,
            positionMs: 1000,
            durationMs: 0,
          );
      await tester.pump(const Duration(seconds: 2));
      expect(lines.where((l) => l.contains('nothing was drawn')), isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(lines.where((l) => l.contains('nothing was drawn for 3s')), hasLength(1));
      // The sampler and the watchdog are timers: a widget test may not end with
      // one pending.
      Diag.stop();
      Diag.playback = null;
    });
  });

  group('writeAtomicSync', () {
    test('leaves the file in place and no temporary beside it', () {
      final dir = Directory.systemTemp.createTempSync('atomic-test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/session.json');
      target.writeAsStringSync('old');
      writeAtomicSync(target, 'new');
      expect(target.readAsStringSync(), 'new');
      expect(File('${target.path}.tmp').existsSync(), isFalse);
    });
  });

  group('a stall says what was running', () {
    // The freeze line could only say the isolate stopped, which left the reader
    // guessing between the player, the cache and the guide. A span that ends
    // inside the block is the one that blocked: 21 seconds on a box with nothing
    // to name is what made this necessary.
    test('a span that ended inside the block is the one that blocked', () {
      final spans = [('guide.paint', 1000, 1040, true), ('cache.apply', 1050, 8000, true)];
      // A 7000 ms block ending at 8000 ms: it began at 1000 ms.
      expect(Diag.describeRunning(7000, spans, 8000), ' during=cache.apply');
    });

    test('the longest span inside the block wins', () {
      final spans = [('cache.open', 1000, 1200, true), ('cache.apply', 1000, 8000, true)];
      expect(Diag.describeRunning(7000, spans, 8000), ' during=cache.apply');
    });

    test('nothing ended inside the block: it names the last one and how long ago', () {
      final spans = [('cache.apply', 1000, 1100, true)];
      expect(Diag.describeRunning(500, spans, 3000), ' last=cache.apply+1900ms');
    });

    test('an async span in flight is named as open, never as the blocker', () {
      // A network call spends seconds inside an await without ever stopping the
      // isolate: blaming it for a block would send the next reader to the wrong
      // place, which is exactly what the first version did with api.snapshot.
      final spans = [('api.snapshot', 500, 8000, false)];
      expect(Diag.describeRunning(3000, spans, 8000), ' open=api.snapshot');
    });

    test('a synchronous span wins over an async one in flight', () {
      final spans = [('api.snapshot', 500, 8000, false), ('cache.write', 7000, 7900, true)];
      expect(Diag.describeRunning(3000, spans, 8000), ' during=cache.write');
    });

    test('nothing was traced, so it says nothing', () {
      expect(Diag.describeRunning(5000, const [], 9000), '');
    });
  });
}
