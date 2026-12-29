// Widget contract of the phone-web shell: the variant-E tabs, the on-air card
// and strip, the guide/channels lists and the settings groups. Touch targets
// are measured at the smallest portrait size and the short landscape one.
import 'package:client/cache/memory_schedule_store.dart';
import 'package:client/phone/phone_shell.dart';
import 'package:client/playhead_api.dart';
import 'package:client/services/timeshift.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/phone_layout.dart';
import 'package:client/ui/phone_theme.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/channel_logo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime.utc(2026, 12, 27, 18, 0);

EpgEntry _entry(String id, DateTime start, Duration length, String title) => EpgEntry(
  id: id,
  kind: 'program',
  catalogItemId: 'ci-$id',
  startAt: start,
  endAt: start.add(length),
  title: title,
  durationMs: length.inMilliseconds,
  productionYear: 1989,
  genres: 'Adventure',
);

MemoryScheduleStore _cache() {
  final cache = MemoryScheduleStore(clock: () => _now);
  cache.replaceChannels([
    PlayheadChannel(id: 'c1', number: 304, name: 'Films'),
    PlayheadChannel(id: 'c2', number: 4, name: 'News'),
    PlayheadChannel(id: 'c3', number: 30, name: 'Retro'),
  ]);
  cache.applySnapshot({
    'c1': [
      _entry('a1', _now.subtract(const Duration(minutes: 15)), const Duration(hours: 1), 'Current Film'),
      _entry('a1b', _now.add(const Duration(minutes: 45)), const Duration(hours: 1), 'Later Film'),
    ],
    'c2': [
      _entry('a2', _now.subtract(const Duration(minutes: 5)), const Duration(minutes: 30), 'Evening News'),
      _entry('a2b', _now.add(const Duration(minutes: 25)), const Duration(minutes: 30), 'Late News'),
    ],
    'c3': [
      _entry('a3', _now.subtract(const Duration(minutes: 25)), const Duration(hours: 1), 'Retro Show'),
      _entry('a3b', _now.add(const Duration(minutes: 35)), const Duration(hours: 1), 'Retro Next'),
    ],
  }, from: _now.subtract(const Duration(hours: 6)));
  return cache;
}

Widget _app(Widget child) => ClientFormFactorHost(
  child: MaterialApp(
    theme: buildPhoneTheme(),
    builder: (context, inner) => UiScaleHost(child: inner!),
    home: Scaffold(backgroundColor: PhoneColors.bg, body: child),
  ),
);

class _Harness {
  final MemoryScheduleStore cache = _cache();
  final ValueNotifier<int> tab = ValueNotifier<int>(0);
  final selectedTabs = <int>[];
  final tuned = <int>[];
  int timelineOpens = 0;
  int subtitles = 0;
  int audio = 0;
  int dimmer = 0;
  int dimmerLevel = 0;
  int refreshCalls = 0;
  int openAppCalls = 0;
  bool showOpenApp = false;
  final ValueNotifier<TimeshiftState> timeshift =
      ValueNotifier<TimeshiftState>(TimeshiftState.live);
  final transportCalls = <String>[];
  _Harness({List<PlayheadChannel>? channels})
    : channels = channels ?? [
        PlayheadChannel(id: 'c1', number: 304, name: 'Films'),
        PlayheadChannel(id: 'c2', number: 4, name: 'News'),
        PlayheadChannel(id: 'c3', number: 30, name: 'Retro'),
      ];
  final List<PlayheadChannel> channels;

  void dispose() {
    tab.dispose();
    timeshift.dispose();
    cache.close();
  }

  Widget shell(Size size) {
    final scale = resolveUiScale(size, formFactor: ClientFormFactor.phone);
    final geometry = PhoneGeometry.of(screen: size, safe: EdgeInsets.zero, uiScale: scale);
    return SizedBox(
      width: size.width,
      height: size.height,
      child: PhoneShellLayer(
        geometry: geometry,
        tab: tab,
        onSelectTab: (i) {
          selectedTabs.add(i);
          tab.value = i;
        },
        channels: channels,
        cache: cache,
        currentChannelId: 'c3',
        displayChannel: channels[2],
        onOpenTimeline: () => timelineOpens++,
        onOpenSubtitles: () => subtitles++,
        onOpenAudio: () => audio++,
        onToggleDimmer: () => dimmer++,
        onOpenDimmerLevel: () => dimmerLevel++,
        onTuneIndex: tuned.add,
        onRefresh: () async => refreshCalls++,
        onOpenApp: showOpenApp ? () => openAppCalls++ : null,
        timeshift: timeshift,
        onPreviousProgram: () => transportCalls.add('previous'),
        onRewind: () => transportCalls.add('rewind'),
        onTogglePlayPause: () => transportCalls.add('play-pause'),
        onFastForward: () => transportCalls.add('forward'),
        onNextProgram: () => transportCalls.add('next'),
        onGoLive: () => transportCalls.add('go-live'),
        now: () => _now,
      ),
    );
  }
}

Future<void> _pump(WidgetTester tester, _Harness h, {Size size = const Size(390, 844)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_app(h.shell(size)));
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiScaleOverride.notifier.value = null;
    ClientFormFactorState.notifier.value = ClientFormFactor.phone;
  });
  tearDown(() {
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
    channelLogoUrlOverrideForTest = null;
  });

  testWidgets('home carries top bar, actions, agenda and a strip starting on the tuned channel', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);

    expect(find.byKey(const Key('phone-topbar')), findsOneWidget);
    expect(find.byKey(const Key('phone-action-guide')), findsOneWidget);
    expect(find.byKey(const Key('phone-on-air-card')), findsOneWidget);
    expect(find.text('Retro Show'), findsWidgets);
    expect(find.text('Switch channel'), findsOneWidget);

    // The tuned channel (30/Retro) is the first strip card even though it is
    // last in the numeric list.
    final tunedCard = tester.getTopLeft(find.byKey(const Key('phone-channel-card-c3')));
    final otherCard = tester.getTopLeft(find.byKey(const Key('phone-channel-card-c1')));
    expect(tunedCard.dx, lessThan(otherCard.dx));

    await tester.tap(find.byKey(const Key('phone-channel-card-c1')));
    await tester.pump();
    expect(h.tuned, [0]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the app CTA appears only when supplied and opens the app link', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);
    expect(find.byKey(const Key('phone-open-app-cta')), findsNothing);

    h.showOpenApp = true;
    await tester.pumpWidget(_app(h.shell(const Size(390, 844))));
    await tester.pump();
    expect(find.byKey(const Key('phone-open-app-cta')), findsOneWidget);
    expect(find.text('Continue watching in the app'), findsOneWidget);
    final cta = find.byKey(const Key('phone-open-app-cta'));
    await tester.ensureVisible(cta);
    await tester.pump();
    expect(tester.getSize(cta).height, greaterThanOrEqualTo(48));
    await tester.tap(find.text('Continue watching in the app'));
    await tester.pump();
    expect(h.openAppCalls, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('actions switch tabs and open the overlays', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);
    await tester.tap(find.byKey(const Key('phone-action-guide')));
    await tester.pump();
    expect(h.tab.value, 1);
    expect(find.text('Guide'), findsWidgets);

    await tester.tap(find.byKey(const Key('phone-tab-tv')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('phone-action-cc')));
    await tester.ensureVisible(find.byKey(const Key('phone-action-audio')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('phone-action-audio')));
    await tester.ensureVisible(find.byKey(const Key('phone-action-dimmer')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('phone-action-dimmer')));
    await tester.longPress(find.byKey(const Key('phone-action-dimmer')));
    await tester.pump();
    expect(h.subtitles, 1);
    expect(h.audio, 1);
    expect(h.dimmer, 1);
    expect(h.dimmerLevel, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('guide lists channels, tunes one, opens timeline and goes back', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);
    h.tab.value = 1;
    await tester.pump();
    expect(find.byKey(const Key('phone-guide-list')), findsOneWidget);
    expect(find.text('Current Film'), findsOneWidget);
    expect(find.textContaining('Next:'), findsWidgets);

    await tester.tap(find.byKey(const Key('phone-guide-row-c2')));
    await tester.pump();
    expect(h.tuned, [1]);
    expect(h.tab.value, 1, reason: 'the shell reports the tune; the page chooses the tab');

    await tester.tap(find.text('Timeline'));
    await tester.pump();
    expect(h.timelineOpens, 1);

    await tester.tap(find.byKey(const Key('phone-header-back')));
    await tester.pump();
    expect(h.tab.value, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('channels tab tunes a row and shows the tuned channel as ON AIR', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);
    h.tab.value = 2;
    await tester.pump();
    expect(find.byKey(const Key('phone-channels-list')), findsOneWidget);
    expect(find.text('30 tuned'), findsNothing);
    expect(find.textContaining('30 tuned'), findsOneWidget);
    expect(find.text('ON AIR'), findsOneWidget);

    await tester.tap(find.byKey(const Key('phone-channel-row-c1')));
    await tester.pump();
    expect(h.tuned, [0]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('settings tab groups the pages and opens a subpage', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);
    h.tab.value = 3;
    await tester.pump();
    for (final label in ['CONNECTION', 'PLAYER', 'DEVICE']) {
      expect(find.text(label), findsOneWidget);
    }
    for (final key in [
      'connection',
      'server',
      'plugins',
      'offline',
      'playback',
      'picture',
      'sound',
      'controls',
      'system',
    ]) {
      expect(find.byKey(Key('phone-settings-$key')), findsOneWidget, reason: key);
    }

    await tester.tap(find.byKey(const Key('phone-settings-playback')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('settings-playback-page')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('controls meet the touch floor and nothing overflows in landscape', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h, size: const Size(780, 360));
    expect(tester.takeException(), isNull);
    final guide = tester.getSize(find.byKey(const Key('phone-action-guide')));
    expect(guide.height, greaterThanOrEqualTo(48));
    final tab = tester.getSize(find.byKey(const Key('phone-tab-tv')));
    expect(tab.height, greaterThanOrEqualTo(44));

    h.tab.value = 1;
    await tester.pump();
    expect(tester.takeException(), isNull);

    h.tab.value = 2;
    await tester.pump();
    expect(tester.takeException(), isNull);

    h.tab.value = 3;
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pull to refresh asks the shell to refresh the guide without reloading', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);
    h.tab.value = 1;
    await tester.pump();
    expect(find.byKey(const Key('phone-refresh')), findsOneWidget);
    await tester.fling(find.byKey(const Key('phone-guide-list')), const Offset(0, 360), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 1));
    expect(h.refreshCalls, 1, reason: 'the pull gesture must run the refresh callback once');
    await tester.pumpWidget(const SizedBox());
  });


  testWidgets('transport bar pauses, seeks, skips and offers Go live off-live', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);
    for (final key in [
      'phone-transport-previous',
      'phone-transport-rewind',
      'phone-transport-play-pause',
      'phone-transport-forward',
      'phone-transport-next',
    ]) {
      final control = find.byKey(Key(key));
      expect(control, findsOneWidget, reason: key);
      final size = tester.getSize(control);
      expect(size.height, greaterThanOrEqualTo(44), reason: key);
      await tester.tap(control);
      await tester.pump();
    }
    expect(h.transportCalls, [
      'previous',
      'rewind',
      'play-pause',
      'forward',
      'next',
    ]);
    expect(find.byKey(const Key('phone-go-live')), findsNothing);

    h.timeshift.value = TimeshiftState.live.pauseAt(DateTime.now().toUtc());
    await tester.pump();
    expect(find.byKey(const Key('phone-go-live')), findsOneWidget);
    final goLive = find.byKey(const Key('phone-go-live'));
    expect(tester.getSize(goLive).height, greaterThanOrEqualTo(44));
    await tester.tap(goLive);
    await tester.pump();
    expect(h.transportCalls.last, 'go-live');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a 360 dp portrait screen fits the home tab with touch targets', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h, size: const Size(360, 780));
    expect(tester.takeException(), isNull);
    final action = tester.getSize(find.byKey(const Key('phone-action-guide')));
    expect(action.height, greaterThanOrEqualTo(48));
    expect(find.byKey(const Key('phone-topbar')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('phone shell shows channel logos and keeps the text fallback', (tester) async {
    final h = _Harness(
      channels: [
        PlayheadChannel(id: 'c1', number: 304, name: 'Films', logoImageId: 'logo-c1'),
        PlayheadChannel(id: 'c2', number: 4, name: 'News', logoImageId: 'logo-c2'),
        PlayheadChannel(id: 'c3', number: 30, name: 'Retro', logoImageId: 'logo-c3'),
      ],
    );
    addTearDown(h.dispose);
    await _pump(tester, h);

    expect(find.byKey(const Key('phone-on-air-logo')), findsNothing);
    expect(find.byKey(const Key('phone-channel-card-logo-c1')), findsNothing);
    expect(find.text('Retro'), findsOneWidget, reason: 'the strip card falls back to the name');

    channelLogoUrlOverrideForTest = (c) =>
        'http://backend.test/channel-logos/${c.logoImageId}/image';
    await tester.pumpWidget(_app(h.shell(const Size(390, 844))));
    await tester.pump();

    expect(find.byKey(const Key('phone-on-air-logo')), findsOneWidget);
    expect(find.byKey(const Key('phone-channel-card-logo-c1')), findsOneWidget);
    expect(find.byKey(const Key('phone-channel-card-logo-c2')), findsOneWidget);
    expect(find.byKey(const Key('phone-channel-card-logo-c3')), findsOneWidget);
    expect(find.textContaining('RETRO'), findsOneWidget);

    h.tab.value = 1;
    await tester.pump();
    expect(find.byKey(const Key('phone-guide-row-logo-c1')), findsOneWidget);
    expect(find.byKey(const Key('phone-guide-row-logo-c2')), findsOneWidget);
    expect(find.byKey(const Key('phone-guide-row-logo-c3')), findsOneWidget);
    expect(find.text('Current Film'), findsOneWidget);

    h.tab.value = 2;
    await tester.pump();
    expect(find.byKey(const Key('phone-channel-row-logo-c1')), findsOneWidget);
    expect(find.byKey(const Key('phone-channel-row-logo-c2')), findsOneWidget);
    expect(find.byKey(const Key('phone-channel-row-logo-c3')), findsOneWidget);
    expect(find.byKey(const Key('phone-channel-row-c1')), findsOneWidget);
    expect(find.text('Films'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
