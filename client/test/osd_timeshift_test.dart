import 'package:client/services/timeshift.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/osd_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime.utc(2030, 1, 1, 12);

Widget _app(Widget child) => ClientFormFactorHost(
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark(),
    builder: (context, inner) => UiScaleHost(child: inner!),
    home: Scaffold(backgroundColor: Colors.black, body: child),
  ),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiScaleOverride.notifier.value = null;
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });
  tearDown(() => ClientFormFactorState.notifier.value = ClientFormFactor.tv);

  testWidgets('transport controls invoke callbacks and show off-live state', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final timeshift = ValueNotifier<TimeshiftState>(TimeshiftState.live);
    addTearDown(timeshift.dispose);
    final calls = <String>[];
    final focus = ValueNotifier<bool>(false);
    addTearDown(focus.dispose);
    await tester.pumpWidget(_app(
      Stack(children: [
        ChannelOsd(
          key: const Key('osd'),
          channelNumber: 4,
          channelName: 'News',
          channelArtUrl: null,
          itemLabel: 'The Film',
          nextItemLabel: null,
          startAt: _now.subtract(const Duration(minutes: 10)),
          endAt: _now.add(const Duration(minutes: 50)),
          progressByClock: true,
          controller: null,
          focusMode: focus,
          timeshift: timeshift,
          onTogglePlayPause: () => calls.add('play-pause'),
          onPreviousProgram: () => calls.add('previous'),
          onRewind: () => calls.add('rewind'),
          onFastForward: () => calls.add('forward'),
          onNextProgram: () => calls.add('next'),
          onGoLive: () => calls.add('go-live'),
          onOpenSubtitles: () {},
          onOpenAudio: () {},
          onToggleDimmer: () {},
          onOpenDimmerLevel: () {},
          recentChannels: const [],
          onSelectChannel: (_) {},
          now: () => _now,
        ),
      ]),
    ));
    for (final entry in {
      'osd-btn-play-pause': 'play-pause',
      'osd-btn-previous': 'previous',
      'osd-btn-rewind': 'rewind',
      'osd-btn-fast-forward': 'forward',
      'osd-btn-next': 'next',
    }.entries) {
      await tester.tap(find.byKey(Key(entry.key)));
      await tester.pump();
      expect(calls.last, entry.value, reason: entry.key);
    }
    expect(find.byKey(const Key('osd-btn-go-live')), findsNothing);

    timeshift.value = TimeshiftState.live.pauseAt(_now);
    await tester.pump();
    expect(find.byKey(const Key('osd-btn-go-live')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('osd-timeshift-status'))).data,
      contains('PAUSED'),
    );
    await tester.tap(find.byKey(const Key('osd-btn-go-live')));
    await tester.pump();
    expect(calls.last, 'go-live');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('focus navigation reaches the transport row and Back to Live', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final timeshift = ValueNotifier<TimeshiftState>(TimeshiftState.live);
    addTearDown(timeshift.dispose);
    final focus = ValueNotifier<bool>(false);
    addTearDown(focus.dispose);
    final osdKey = GlobalKey<ChannelOsdState>();
    final calls = <String>[];
    await tester.pumpWidget(_app(
      Stack(children: [
        ChannelOsd(
          key: osdKey,
          channelNumber: 4,
          channelName: 'News',
          channelArtUrl: null,
          itemLabel: 'The Film',
          nextItemLabel: null,
          startAt: _now.subtract(const Duration(minutes: 10)),
          endAt: _now.add(const Duration(minutes: 50)),
          progressByClock: true,
          controller: null,
          focusMode: focus,
          timeshift: timeshift,
          onTogglePlayPause: () => calls.add('play-pause'),
          onPreviousProgram: () {},
          onRewind: () {},
          onFastForward: () {},
          onNextProgram: () {},
          onGoLive: () => calls.add('go-live'),
          onOpenSubtitles: () {},
          onOpenAudio: () {},
          onToggleDimmer: () {},
          onOpenDimmerLevel: () {},
          recentChannels: const [],
          onSelectChannel: (_) {},
          now: () => _now,
        ),
      ]),
    ));
    focus.value = true;
    await tester.pump();
    osdKey.currentState!.activateFocused();
    expect(calls.last, 'play-pause');

    timeshift.value = TimeshiftState.live.pauseAt(_now);
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      osdKey.currentState!.move(1, 0);
    }
    osdKey.currentState!.activateFocused();
    expect(calls.last, 'go-live');
    await tester.pumpWidget(const SizedBox());
  });
}
