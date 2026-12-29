import 'package:client/epg_navigation.dart';
import 'package:client/playhead_api.dart';
import 'package:client/services/timeshift.dart';
import 'package:flutter_test/flutter_test.dart';

EpgEntry _e(String id, DateTime start, Duration length, {String kind = 'program'}) =>
    EpgEntry(
      id: id,
      kind: kind,
      catalogItemId: 'ci-$id',
      startAt: start,
      endAt: start.add(length),
      title: id,
      durationMs: length.inMilliseconds,
    );

void main() {
  final t0 = DateTime.utc(2030, 1, 1, 12);

  group('TimeshiftState', () {
    test('live state keeps the wall clock', () {
      expect(TimeshiftState.live.isLive, isTrue);
      expect(TimeshiftState.live.virtualNow(t0), t0);
      expect(timeshiftStatusLabel(TimeshiftState.live, t0), 'LIVE');
    });

    test('pausing freezes virtual time and resuming keeps the lag', () {
      final paused = TimeshiftState.live.pauseAt(t0);
      expect(paused.paused, isTrue);
      expect(paused.isOffLive, isTrue);
      final later = t0.add(const Duration(seconds: 30));
      expect(paused.virtualNow(later), t0);
      expect(paused.behindLiveAt(later), const Duration(seconds: 30));
      expect(timeshiftStatusLabel(paused, later), 'PAUSED · 0:30 BEHIND LIVE');

      final resumed = paused.resumeAt(later);
      expect(resumed.paused, isFalse);
      expect(resumed.offset, const Duration(seconds: 30));
      expect(resumed.virtualNow(later), t0);
      expect(resumed.backAt(t0.add(const Duration(seconds: 40))),
          const Duration(seconds: 30));
    });

    test('seeking moves both playing and paused virtual time', () {
      final back = TimeshiftState.live.seekTo(
        t0.subtract(const Duration(seconds: 12)),
        t0,
      );
      expect(back.offset, const Duration(seconds: 12));
      expect(timeshiftStatusLabel(back, t0), 'BEHIND LIVE 0:12');
      expect(timeshiftShortLabel(back, t0), 'BEHIND 0:12');

      final backPaused = TimeshiftState.live.pauseAt(t0).seekTo(
        t0.subtract(const Duration(seconds: 5)),
        t0.add(const Duration(seconds: 10)),
      );
      expect(backPaused.paused, isTrue);
      expect(backPaused.virtualNow(t0.add(const Duration(seconds: 20))),
          t0.subtract(const Duration(seconds: 5)));
    });

    test('ahead of live is reported separately', () {
      final ahead = TimeshiftState.live.seekTo(
        t0.add(const Duration(seconds: 65)),
        t0,
      );
      expect(ahead.offset, const Duration(seconds: -65));
      expect(ahead.isBehindLive, isFalse);
      expect(timeshiftStatusLabel(ahead, t0), 'AHEAD OF LIVE 1:05');
      expect(timeshiftShortLabel(ahead, t0), 'AHEAD 1:05');
    });
  });

  test('seekWithinEntry clamps to the item ends', () {
    const clip = Duration(minutes: 2);
    expect(
      seekWithinEntry(
        current: const Duration(seconds: 5),
        delta: const Duration(seconds: -10),
        clipDuration: clip,
      ),
      Duration.zero,
    );
    expect(
      seekWithinEntry(
        current: const Duration(seconds: 115),
        delta: const Duration(seconds: 10),
        clipDuration: clip,
      ),
      clip,
    );
    expect(
      seekWithinEntry(
        current: const Duration(seconds: 60),
        delta: const Duration(seconds: 10),
        clipDuration: clip,
      ),
      const Duration(seconds: 70),
    );
  });
  group('go live in place', () {
    final entryStart = t0;
    const clip = Duration(minutes: 30);

    test('maps the live wall position into the current item', () {
      expect(
        goLiveInPlaceTarget(
          wallUtc: entryStart.add(const Duration(seconds: 90)),
          entryStartAt: entryStart,
          entryClipDuration: clip,
          entryItemOffset: const Duration(seconds: 40),
          playbackOffset: Duration.zero,
        ),
        const Duration(seconds: 130),
      );
      expect(
        goLiveInPlaceTarget(
          wallUtc: entryStart.add(const Duration(seconds: 90)),
          entryStartAt: entryStart,
          entryClipDuration: clip,
          entryItemOffset: const Duration(seconds: 40),
          playbackOffset: const Duration(seconds: 100),
        ),
        const Duration(seconds: 30),
      );
    });

    test('keeps the reload when the live edge left the unit or source', () {
      expect(
        goLiveInPlaceTarget(
          wallUtc: entryStart.subtract(const Duration(seconds: 1)),
          entryStartAt: entryStart,
          entryClipDuration: clip,
          entryItemOffset: Duration.zero,
          playbackOffset: Duration.zero,
        ),
        isNull,
      );
      expect(
        goLiveInPlaceTarget(
          wallUtc: entryStart.add(clip),
          entryStartAt: entryStart,
          entryClipDuration: clip,
          entryItemOffset: Duration.zero,
          playbackOffset: Duration.zero,
        ),
        isNull,
      );
      expect(
        goLiveInPlaceTarget(
          wallUtc: entryStart.add(const Duration(seconds: 90)),
          entryStartAt: entryStart,
          entryClipDuration: clip,
          entryItemOffset: Duration.zero,
          playbackOffset: const Duration(seconds: 100),
        ),
        isNull,
      );
    });
  });

  group('program navigation', () {
    final entries = [
      _e('preroll', t0.subtract(const Duration(minutes: 4)),
          const Duration(minutes: 1), kind: 'preroll'),
      _e('prev', t0.subtract(const Duration(minutes: 3)),
          const Duration(minutes: 3)),
      _e('cur', t0, const Duration(minutes: 30)),
      _e('fill', t0.add(const Duration(minutes: 30)),
          const Duration(minutes: 1), kind: 'fallback'),
      _e('next', t0.add(const Duration(minutes: 31)),
          const Duration(minutes: 30)),
    ];

    test('next skips filler and lands on the next program', () {
      expect(nextProgramAfter(entries, entries[2])!.id, 'next');
    });

    test('previous skips filler and lands on the previous program', () {
      expect(previousProgramBefore(entries, entries[2])!.id, 'prev');
    });

    test('no neighbour returns null', () {
      expect(previousProgramBefore(entries, entries[1]), isNull);
      expect(nextProgramAfter(entries, entries.last), isNull);
    });
  });
}

extension on TimeshiftState {
  Duration backAt(DateTime wall) => behindLiveAt(wall);
}
