// Widget contract of the desktop-web shell: nav rail, top bar, Watch
// transport/actions, context rail, compact channel strip, Channels list and
// the grouped Settings root, at the desktop breakpoints.
import 'package:client/cache/memory_schedule_store.dart';
import 'package:client/dimmer.dart';
import 'package:client/desktop_web/desktop_web_shell.dart';
import 'package:client/playhead_api.dart';
import 'package:client/services/timeshift.dart';
import 'package:client/ui/desktop_web_layout.dart';
import 'package:client/ui/desktop_web_theme.dart';
import 'package:client/user_volume.dart';
import 'package:client/widgets/app_icons.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime.utc(2026, 12, 28, 22, 30);

EpgEntry _entry(String id, DateTime start, Duration length, String title) => EpgEntry(
  id: id,
  kind: 'program',
  catalogItemId: 'ci-$id',
  startAt: start,
  endAt: start.add(length),
  title: title,
  durationMs: length.inMilliseconds,
  productionYear: 1999,
  genres: 'Documentary',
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
      _entry('a1', _now.subtract(const Duration(minutes: 20)), const Duration(hours: 1), 'Current Film'),
      _entry('a1b', _now.add(const Duration(minutes: 40)), const Duration(hours: 1), 'Later Film'),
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
    theme: buildDesktopWebTheme(),
    builder: (context, inner) => UiScaleHost(child: inner!),
    home: Scaffold(backgroundColor: AdminColors.bg, body: child),
  ),
);

class _Harness {
  final MemoryScheduleStore cache = _cache();
  final ValueNotifier<DesktopWebSection> section =
      ValueNotifier<DesktopWebSection>(DesktopWebSection.watch);
  final ValueNotifier<TimeshiftState> timeshift =
      ValueNotifier<TimeshiftState>(TimeshiftState.live);
  final ValueNotifier<UserVolumeState> userVolume =
      ValueNotifier<UserVolumeState>(UserVolumeState.defaults);
  final selectedSections = <DesktopWebSection>[];
  final tuned = <int>[];
  final transportCalls = <String>[];
  final volumeCalls = <String>[];
  final actionCalls = <String>[];
  final channels = <PlayheadChannel>[
    PlayheadChannel(id: 'c1', number: 304, name: 'Films'),
    PlayheadChannel(id: 'c2', number: 4, name: 'News'),
    PlayheadChannel(id: 'c3', number: 30, name: 'Retro'),
  ];
  bool showOpenApp = false;
  int openAppCalls = 0;

  void dispose() {
    section.dispose();
    timeshift.dispose();
    userVolume.dispose();
    cache.close();
  }

  Widget shell(Size size) {
    final scale = resolveUiScale(size, formFactor: ClientFormFactor.desktopWeb);
    final geometry = DesktopWebGeometry.of(
      screen: size,
      safe: EdgeInsets.zero,
      uiScale: scale,
    );
    return SizedBox(
      width: size.width,
      height: size.height,
      child: DesktopWebShellLayer(
        geometry: geometry,
        section: section,
        onSelectSection: (value) {
          selectedSections.add(value);
          section.value = value;
        },
        channels: channels,
        cache: cache,
        currentChannelId: 'c3',
        displayChannel: channels[2],
        programTitle: 'Retro Show',
        onTuneIndex: tuned.add,
        timeshift: timeshift,
        userVolume: userVolume,
        onToggleMute: () {
          volumeCalls.add('mute');
          userVolume.value = userVolume.value.toggledMute();
        },
        onUserVolumeChanged: (value) {
          volumeCalls.add('volume:${value.toStringAsFixed(3)}');
          userVolume.value = userVolume.value.withVolume(value);
        },
        onPreviousProgram: () => transportCalls.add('previous'),
        onRewind: () => transportCalls.add('rewind'),
        onTogglePlayPause: () => transportCalls.add('play-pause'),
        onFastForward: () => transportCalls.add('forward'),
        onNextProgram: () => transportCalls.add('next'),
        onGoLive: () => transportCalls.add('go-live'),
        onOpenSubtitles: () => actionCalls.add('subtitles'),
        onOpenAudio: () => actionCalls.add('audio'),
        onToggleDimmer: () => actionCalls.add('dimmer'),
        onOpenDimmerLevel: () => actionCalls.add('level'),
        onOpenInApp: showOpenApp ? () => openAppCalls++ : null,
        now: () => _now,
      ),
    );
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Harness h, {
  Size size = const Size(1440, 900),
}) async {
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
    ClientFormFactorState.notifier.value = ClientFormFactor.desktopWeb;
  });
  tearDown(() {
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
    Dimmer.active.value = false;
  });

  testWidgets('wide Watch has nav, topbar, transport, actions, agenda and rail', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);

    expect(find.byKey(const Key('desktop-web-shell')), findsOneWidget);
    expect(find.byKey(const Key('desktop-nav-rail')), findsOneWidget);
    expect(find.byKey(const Key('desktop-topbar')), findsOneWidget);
    expect(find.byKey(const Key('desktop-clock')), findsOneWidget);
    expect(find.text('Watch'), findsWidgets);
    expect(find.text('30 · Retro — Retro Show'), findsOneWidget);
    expect(find.byKey(const Key('desktop-transport')), findsOneWidget);
    expect(find.byKey(const Key('desktop-agenda-card')), findsOneWidget);
    expect(find.text('Retro Show'), findsWidgets);
    expect(find.text('88'), findsNothing);
    expect(find.byKey(const Key('desktop-rail-scroll')), findsOneWidget);
    expect(find.byKey(const Key('desktop-channel-strip')), findsNothing);
    expect(find.byKey(const Key('desktop-rail-channel-c1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('desktop-rail-channel-c1')));
    await tester.pump();
    expect(h.tuned, [0]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('transport drives timeshift callbacks and reveals Go live off-live', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);

    for (final key in const [
      'desktop-transport-previous',
      'desktop-transport-rewind',
      'desktop-transport-play-pause',
      'desktop-transport-forward',
      'desktop-transport-next',
    ]) {
      await tester.tap(find.byKey(Key(key)));
      await tester.pump();
    }
    expect(h.transportCalls, ['previous', 'rewind', 'play-pause', 'forward', 'next']);
    expect(find.byKey(const Key('desktop-go-live')), findsNothing);

    h.timeshift.value = const TimeshiftState(
      paused: true,
      offset: Duration(minutes: 2),
    );
    await tester.pump();
    expect(find.byKey(const Key('desktop-go-live')), findsOneWidget);
    expect(find.textContaining('PAUSED'), findsOneWidget);
    await tester.tap(find.byKey(const Key('desktop-go-live')));
    await tester.pump();
    expect(h.transportCalls.last, 'go-live');

    h.timeshift.value = TimeshiftState.live;
    await tester.pump();
    expect(find.byKey(const Key('desktop-go-live')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('actions call overlays and reflect the dimmer state', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);

    for (final key in const [
      'desktop-action-cc',
      'desktop-action-audio',
      'desktop-action-dimmer',
      'desktop-action-level',
    ]) {
      await tester.tap(find.byKey(Key(key)));
      await tester.pump();
    }
    expect(h.actionCalls, ['subtitles', 'audio', 'dimmer', 'level']);

    Dimmer.active.value = true;
    await tester.pump();
    expect(find.text('Dimmer on'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('nav switches sections; Channels tunes and Settings opens subpages', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);

    await tester.tap(find.byKey(const Key('desktop-nav-channels')));
    await tester.pump();
    expect(h.section.value, DesktopWebSection.channels);
    expect(find.byKey(const Key('desktop-channels-list')), findsOneWidget);
    expect(find.text('Channels'), findsWidgets);
    await tester.tap(find.byKey(const Key('desktop-channel-row-c1')));
    await tester.pump();
    expect(h.tuned, [0]);

    await tester.tap(find.byKey(const Key('desktop-nav-guide')));
    await tester.pump();
    expect(h.section.value, DesktopWebSection.guide);
    expect(find.byKey(const Key('desktop-close-guide')), findsOneWidget);
    await tester.tap(find.byKey(const Key('desktop-close-guide')));
    await tester.pump();
    expect(h.section.value, DesktopWebSection.watch);

    await tester.tap(find.byKey(const Key('desktop-nav-settings')));
    await tester.pump();
    expect(h.section.value, DesktopWebSection.settings);
    for (final key in const [
      'settings-connection-tile',
      'settings-server-tile',
      'settings-plugins-tile',
      'settings-offline-tile',
      'settings-playback-tile',
      'settings-picture-tile',
      'settings-sound-tile',
      'settings-controls-tile',
      'settings-system-tile',
    ]) {
      expect(find.byKey(Key(key)), findsOneWidget, reason: key);
    }
    expect(find.text('CONNECTION'), findsOneWidget);
    expect(find.text('PLAYER'), findsOneWidget);
    expect(find.text('DEVICE'), findsOneWidget);

    await tester.tap(find.byKey(const Key('settings-playback-tile')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('settings-playback-page')), findsOneWidget);
    expect(find.byKey(const Key('settings-playback-page-title')), findsOneWidget);
    await tester.tap(find.byKey(const Key('settings-playback-page-back')));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('settings-playback-page')), findsNothing);
    expect(find.byKey(const Key('desktop-web-shell')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('compact widths swap the rail for the channel strip and keep the tuned first', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h, size: const Size(1024, 768));

    expect(find.byKey(const Key('desktop-rail-scroll')), findsNothing);
    expect(find.byKey(const Key('desktop-channel-strip')), findsOneWidget);
    final tuned = tester.getTopLeft(find.byKey(const Key('desktop-strip-channel-c3'))).dx;
    final other = tester.getTopLeft(find.byKey(const Key('desktop-strip-channel-c1'))).dx;
    expect(tuned, lessThan(other));
    await tester.tap(find.byKey(const Key('desktop-strip-channel-c1')));
    await tester.pump();
    expect(h.tuned, [0]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('transport mute toggles and the slider drives the user volume state', (tester) async {
    final h = _Harness();
    addTearDown(h.dispose);
    await _pump(tester, h);

    expect(find.byKey(const Key('desktop-transport-mute')), findsOneWidget);
    expect(find.byKey(const Key('desktop-transport-volume')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('desktop-transport-mute')),
        matching: find.byIcon(AppIcons.volume),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Mute'), findsOneWidget);
    expect(
      tester.widget<Slider>(find.byKey(const Key('desktop-transport-volume'))).value,
      1.0,
    );

    await tester.tap(find.byKey(const Key('desktop-transport-mute')));
    await tester.pump();
    expect(h.userVolume.value.muted, isTrue);
    expect(h.volumeCalls, ['mute']);
    expect(
      find.descendant(
        of: find.byKey(const Key('desktop-transport-mute')),
        matching: find.byIcon(AppIcons.volumeOff),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Unmute'), findsOneWidget);

    await tester.tap(find.byKey(const Key('desktop-transport-mute')));
    await tester.pump();
    expect(h.userVolume.value.muted, isFalse);
    expect(h.volumeCalls, ['mute', 'mute']);
    expect(
      find.descendant(
        of: find.byKey(const Key('desktop-transport-mute')),
        matching: find.byIcon(AppIcons.volume),
      ),
      findsOneWidget,
    );

    final sliderFinder = find.byKey(const Key('desktop-transport-volume'));
    await tester.drag(sliderFinder, const Offset(-40, 0));
    await tester.pump();
    expect(h.userVolume.value.volume, lessThan(1.0));
    expect(h.volumeCalls.any((call) => call.startsWith('volume:')), isTrue);
    expect(
      tester.widget<Slider>(sliderFinder).value,
      closeTo(h.userVolume.value.volume, 0.001),
    );

    // Changing the slider while muted unmutes: the level just dragged is the
    // level the viewer asked to hear.
    h.userVolume.value = const UserVolumeState(volume: 0.7, muted: true);
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const Key('desktop-transport-mute')),
        matching: find.byIcon(AppIcons.volumeOff),
      ),
      findsOneWidget,
    );
    await tester.drag(sliderFinder, const Offset(-30, 0));
    await tester.pump();
    expect(h.userVolume.value.muted, isFalse);
    expect(h.userVolume.value.volume, lessThan(0.7));
    expect(
      find.descendant(
        of: find.byKey(const Key('desktop-transport-mute')),
        matching: find.byIcon(AppIcons.volume),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('volume controls fit at the desktop breakpoints and on short heights', (tester) async {
    for (final size in const [
      Size(1200, 800),
      Size(1440, 900),
      Size(1680, 1050),
      Size(1440, 500),
    ]) {
      final h = _Harness();
      await _pump(tester, h, size: size);
      expect(tester.takeException(), isNull, reason: '$size');
      expect(find.byKey(const Key('desktop-transport-mute')), findsOneWidget, reason: '$size');
      expect(find.byKey(const Key('desktop-transport-volume')), findsOneWidget, reason: '$size');
      await tester.pumpWidget(const SizedBox());
      h.dispose();
    }
  });

  testWidgets('breakpoints render without overflow and keep controls reachable', (tester) async {
    for (final size in const [
      Size(1440, 900),
      Size(1280, 720),
      Size(1024, 768),
      Size(800, 600),
      Size(500, 800),
      Size(1440, 500),
    ]) {
      final h = _Harness();
      await _pump(tester, h, size: size);
      expect(tester.takeException(), isNull, reason: '$size');
      expect(find.byKey(const Key('desktop-transport')), findsOneWidget, reason: '$size');
      expect(find.byKey(const Key('desktop-transport-mute')), findsOneWidget, reason: '$size');
      expect(find.byKey(const Key('desktop-transport-volume')), findsOneWidget, reason: '$size');
      expect(find.byKey(const Key('desktop-action-cc')), findsOneWidget, reason: '$size');
      await tester.pumpWidget(const SizedBox());
      h.dispose();
    }
  });
}
