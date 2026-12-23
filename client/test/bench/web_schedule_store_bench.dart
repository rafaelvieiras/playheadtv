// Benchmark of the web schedule store against a realistic 48 h, 52-channel
// cache (the production window measured for #142: 52 channels, ~59.8k
// entries):
//
//   flutter test --platform chrome test/bench/web_schedule_store_bench.dart
//
// Not part of the default suite (the file does not end in `_test.dart`). It
// measures what the issue asks to record: the entry count, the write time of
// one sync (cold fill and incremental), the read time of one channel window,
// and the reopen time (load from IndexedDB).
import 'dart:convert';

import 'package:client/cache/schedule_cache.dart';
import 'package:client/cache/snapshot_apply.dart';
import 'package:client/platform/web/indexeddb_schedule_cache.dart';
import 'package:client/playhead_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_browser.dart' show idbFactoryNative;
import 'package:idb_shim/idb_shim.dart' show kIdbDartIsWeb;

const channelCount = 52;
const entriesPerChannel = 1152; // 150 s each, 48 h
const entrySeconds = 150;

EpgEntry _entry(String channel, int index, DateTime start) => EpgEntry.fromJson({
      'id': '${channel}_$index',
      'kind': 'program',
      'catalog_item_id': 'ci_${channel}_$index',
      'start_at': start.millisecondsSinceEpoch,
      'end_at': start.add(const Duration(seconds: entrySeconds)).millisecondsSinceEpoch,
      'external_id': 'ext_${channel}_$index',
      'title': 'Programme $index on $channel',
      'image_primary_tag': 'tag_${channel}_$index',
      'video_codec': 'h264',
      'container': 'mp4',
      'width': 1920,
      'height': 1080,
      'audio_codec': 'aac',
      'audio_channels': 2,
    });

void main() {
  if (!kIdbDartIsWeb) {
    test('benchmark runs in a browser only', () {}, skip: 'run with: flutter test --platform chrome test/bench/web_schedule_store_bench.dart');
    return;
  }

  test('48 h, 52-channel cache: write, read and reopen', () async {
    final now = DateTime.utc(2026, 10, 3, 12);
    final dbName = 'ptv_bench_${DateTime.now().microsecondsSinceEpoch}';
    final factory = idbFactoryNative;
    final store = await IndexedDbScheduleCache.open(factory: factory, dbName: dbName, clock: () => now);
    final storeStarted = Stopwatch()..start();

    final channels = [
      for (var c = 0; c < channelCount; c++) PlayheadChannel.fromJson({'id': 'c$c', 'number': c + 1, 'name': 'Channel $c'}),
    ];
    final t0 = now.subtract(const Duration(minutes: 30));
    final byChannel = <String, List<EpgEntry>>{
      for (var c = 0; c < channelCount; c++)
        'c$c': [
          for (var i = 0; i < entriesPerChannel; i++) _entry('c$c', i, t0.add(Duration(seconds: i * entrySeconds))),
        ],
    };

    // A cold sync: channels, the whole window in one append per channel, then
    // the bookkeeping the syncer writes (sync state and the refresh marker).
    final fill = Stopwatch()..start();
    store.replaceChannels(channels);
    store.setBackendWindow(const Duration(hours: 48));
    final updates = [for (final c in channels) SnapshotApplyUpdate(c.id, SnapshotApplyMode.append)];
    final changed = await store.applySnapshotInBackground(byChannel, from: t0, updates: updates);
    store.saveChannelSync({
      for (final c in channels)
        c.id: ChannelSyncState(endAt: now.add(const Duration(hours: 48)), token: 'tok_${c.id}'),
    });
    store.markSynced(revision: 1);
    await store.flush();
    final coldFillMs = fill.elapsedMilliseconds;

    // An incremental sync: one channel's mutable head replaced with a changed
    // title, as an edit inside the head window does.
    final edit = Stopwatch()..start();
    final edited = List<EpgEntry>.of(byChannel['c13']!);
    final old = edited[120];
    edited[120] = EpgEntry.fromJson({...old.toJson(), 'title': 'Edited ${old.title}'});
    await store.applySnapshotInBackground(
      {'c13': edited},
      from: now.subtract(const Duration(hours: 1)),
      updates: [SnapshotApplyUpdate('c13', SnapshotApplyMode.replaceRange, fromMs: now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch, toMs: now.add(const Duration(hours: 2)).millisecondsSinceEpoch)],
    );
    store.markSynced(revision: 2);
    await store.flush();
    final incrementalMs = edit.elapsedMilliseconds;

    // Guide read of one channel window (6 hours).
    final windowEntries = store.entriesInRange('c13', now, now.add(const Duration(hours: 6))).length;
    final read = Stopwatch()..start();
    var sink = 0;
    for (var r = 0; r < 1000; r++) {
      sink += store.entriesInRange('c$r', now, now.add(const Duration(hours: 6))).length;
    }
    final readUsPerCall = read.elapsedMicroseconds / 1000.0;
    expect(sink, greaterThan(0));
    final storedCount = [for (var c = 0; c < channelCount; c++) store.allEntries('c$c').length].fold<int>(0, (a, b) => a + b);

    // Reopen: read everything back from IndexedDB into the model.
    await store.closeAndFlush();
    final reopen = Stopwatch()..start();
    final reopened = await IndexedDbScheduleCache.open(factory: factory, dbName: dbName, clock: () => now);
    final reopenedCount = [for (var c = 0; c < channelCount; c++) reopened.allEntries('c$c').length].fold<int>(0, (a, b) => a + b);
    final reopenMs = reopen.elapsedMilliseconds;
    final reopenedWindow = reopened.entriesInRange('c13', now, now.add(const Duration(hours: 6))).length;
    final jsonBytes = utf8.encode(jsonEncode(byChannel)).length;

    // ignore: avoid_print
    print('BENCH web schedule store (Chrome IndexedDB): '
        'channels=$channelCount entries=$storedCount (json=${(jsonBytes / (1024 * 1024)).toStringAsFixed(2)} MB) '
        'coldFillMs=$coldFillMs incrementalMs=$incrementalMs '
        'window6hEntries=$windowEntries readUsPerCall=${readUsPerCall.toStringAsFixed(1)} '
        'reopenMs=$reopenMs reopenedEntries=$reopenedCount reopenedWindow6h=$reopenedWindow '
        'changedOnFill=${changed.length} sessionMs=${storeStarted.elapsedMilliseconds}');
    expect(reopenedCount, storedCount);
    expect(reopenedWindow, windowEntries);

    await reopened.closeAndFlush();
    await factory.deleteDatabase(dbName);
  }, timeout: const Timeout(Duration(minutes: 6)));
}
