import 'package:client/tv/tv_theme.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/osd_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime.utc(2030, 1, 1, 12);

Widget _app(Widget home) => ClientFormFactorHost(
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark(),
    builder: (context, child) => UiScaleHost(child: child!),
    home: home,
  ),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiScaleOverride.notifier.value = null;
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });
  tearDown(() => ClientFormFactorState.notifier.value = ClientFormFactor.tv);

  testWidgets('TV quick settings opens from the player OSD and closes on select', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final focus = ValueNotifier<bool>(true);
    addTearDown(focus.dispose);
    final osdKey = GlobalKey<ChannelOsdState>();
    final calls = <String>[];
    var timeout = '5 s';
    await tester.pumpWidget(_app(Scaffold(
      backgroundColor: Colors.black,
      body: ChannelOsd(
        key: osdKey,
        channelNumber: 7,
        channelName: 'Movies',
        channelArtUrl: null,
        itemLabel: 'A Long Film Title',
        nextItemLabel: 'The Next One',
        startAt: _now.subtract(const Duration(minutes: 10)),
        endAt: _now.add(const Duration(minutes: 50)),
        progressByClock: true,
        controller: null,
        focusMode: focus,
        onOpenSubtitles: () => calls.add('subtitles'),
        onOpenAudio: () => calls.add('audio'),
        onToggleDimmer: () => calls.add('dimmer'),
        onOpenDimmerLevel: () {},
        onOpenChannels: () => calls.add('channels'),
        onOpenSettings: () => calls.add('settings'),
        osdTimeoutLabel: timeout,
        osdTimeoutLabelListenable: ValueNotifier('5 s'),
        onCycleOsdTimeout: () => calls.add('timeout'),
        onToggleDebugOverlay: () => calls.add('debug'),
        debugOverlayVisible: ValueNotifier(false),
        recentChannels: const [],
        onSelectChannel: (_) {},
        now: () => _now,
      ),
    )));
    await tester.pump();
    expect(find.byKey(const Key('osd-quick-settings')), findsNothing);
    await tester.tap(find.byKey(const Key('osd-btn-settings')));
    await tester.pump();
    expect(find.byKey(const Key('osd-quick-settings')), findsOneWidget);
    expect(osdKey.currentState!.modalOpen, isTrue);

    osdKey.currentState!.move(0, 1);
    osdKey.currentState!.activateFocused();
    await tester.pump();
    expect(calls.last, 'audio');
    expect(osdKey.currentState!.modalOpen, isFalse);
    expect(find.byKey(const Key('osd-quick-settings')), findsNothing);

    await tester.tap(find.byKey(const Key('osd-btn-settings')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('osd-qs-row-timeout')));
    await tester.pump();
    expect(calls.last, 'timeout');
    osdKey.currentState!.closeModal();
    await tester.pump();
    expect(find.byKey(const Key('osd-quick-settings')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV top bar tabs activate with select', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final selected = <TvTab>[];
    await tester.pumpWidget(_app(Scaffold(
      backgroundColor: TvColors.bg,
      body: Column(
        children: [
          TvTopBar(
            active: TvTab.home,
            meta: '13 of 52 channels',
            onSelect: selected.add,
          ),
        ],
      ),
    )));
    await tester.pump();
    await tester.tap(find.byKey(const Key('tv-tab-channels')));
    await tester.pump();
    expect(selected, [TvTab.channels]);
    await tester.tap(find.byKey(const Key('tv-tab-settings')));
    await tester.pump();
    expect(selected, [TvTab.channels, TvTab.settings]);
  });
}
