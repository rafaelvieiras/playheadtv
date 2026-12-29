import 'package:client/desktop_web/desktop_web_player_osd.dart';
import 'package:client/playhead_api.dart';
import 'package:client/services/timeshift.dart';
import 'package:client/ui/desktop_web_theme.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/channel_logo.dart';
import 'package:client/widgets/unplayable_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _channel = PlayheadChannel(id: 'c1', number: 4, name: 'Globo');

Widget _app(Widget child) => ClientFormFactorHost(
  child: MaterialApp(
    theme: buildDesktopWebTheme(),
    builder: (context, inner) => UiScaleHost(child: inner!),
    home: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiScaleOverride.notifier.value = null;
    ClientFormFactorState.notifier.value = ClientFormFactor.desktopWeb;
  });
  tearDown(() {
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
    channelLogoUrlOverrideForTest = null;
  });

  testWidgets('desktop quiet OSD shows live/quality/channel and off-live state', (tester) async {
    final visible = ValueNotifier<bool>(true);
    final timeshift = ValueNotifier<TimeshiftState>(TimeshiftState.live);
    addTearDown(visible.dispose);
    addTearDown(timeshift.dispose);

    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 840,
          height: 472,
          child: Stack(
            children: [
              Positioned.fill(
                child: DesktopWebVideoOsd(
                  channel: _channel,
                  programTitle: 'Virus',
                  controller: null,
                  visible: visible,
                  timeshift: timeshift,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('desktop-live-pill')), findsOneWidget);
    expect(find.byKey(const Key('desktop-live-pill-text')), findsOneWidget);
    expect(find.text('LIVE'), findsOneWidget);
    expect(find.byKey(const Key('desktop-quality-pill')), findsNothing);
    expect(find.byKey(const Key('desktop-video-channel-number')), findsOneWidget);
    expect(find.byKey(const Key('desktop-video-channel-name')), findsOneWidget);
    expect(find.byKey(const Key('desktop-video-program-title')), findsOneWidget);
    expect(find.text('Virus'), findsOneWidget);

    timeshift.value = const TimeshiftState(
      offset: Duration(minutes: 2),
    );
    await tester.pump();
    expect(find.textContaining('BEHIND'), findsOneWidget);

    timeshift.value = const TimeshiftState(paused: true);
    await tester.pump();
    expect(find.text('PAUSED'), findsOneWidget);

    visible.value = false;
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('desktop-video-osd')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('desktop unplayable notice uses the compact admin card', (tester) async {
    final source = ValueNotifier<UnplayableNotice?>(
      UnplayableNotice(
        channelNumber: 55,
        channelName: 'History Channel',
        programLabel: 'Alienigenas do Passado',
        reason: 'no decoder for hevc',
        resumeAt: DateTime.utc(2026, 12, 29, 3, 16),
      ),
    );
    addTearDown(source.dispose);
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 840,
          height: 472,
          child: Stack(
            children: [PlayerUnplayableNotice(source: source, desktopWeb: true)],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('unplayable-notice')), findsOneWidget);
    expect(find.byKey(const Key('unplayable-notice-title')), findsOneWidget);
    expect(find.byKey(const Key('unplayable-notice-program')), findsOneWidget);
    expect(find.byKey(const Key('unplayable-notice-reason')), findsOneWidget);
    expect(find.byKey(const Key('unplayable-notice-waiting')), findsOneWidget);
    expect(find.text('No decoder for hevc.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('desktop quiet OSD shows a channel logo slot and keeps the name fallback', (tester) async {
    final channel = PlayheadChannel(
      id: 'c1',
      number: 4,
      name: 'Globo',
      logoImageId: 'logo-c1',
    );
    final visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);
    Widget osd() => _app(
      SizedBox(
        width: 840,
        height: 472,
        child: Stack(
          children: [
            Positioned.fill(
              child: DesktopWebVideoOsd(
                channel: channel,
                programTitle: 'Virus',
                controller: null,
                visible: visible,
              ),
            ),
          ],
        ),
      ),
    );

    await tester.pumpWidget(osd());
    await tester.pump();
    expect(find.byKey(const Key('desktop-video-channel-name')), findsOneWidget);
    expect(find.byKey(const Key('desktop-video-channel-logo')), findsNothing);

    channelLogoUrlOverrideForTest = (c) =>
        'http://backend.test/channel-logos/${c.logoImageId}/image';
    await tester.pumpWidget(osd());
    await tester.pump();
    expect(find.byKey(const Key('desktop-video-channel-logo')), findsOneWidget);
    expect(find.byKey(const Key('desktop-video-channel-name')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
