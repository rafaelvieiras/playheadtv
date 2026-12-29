import 'package:client/phone/phone_player_osd.dart';
import 'package:client/phone/phone_transport.dart';
import 'package:client/playhead_api.dart';
import 'package:client/services/timeshift.dart';
import 'package:client/ui/phone_theme.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/app_icons.dart';
import 'package:client/widgets/channel_logo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child) => MaterialApp(
  theme: buildPhoneTheme(),
  builder: (context, inner) => UiScaleHost(child: inner!),
  home: Scaffold(backgroundColor: PhoneColors.bg, body: child),
);

void main() {
  testWidgets('the phone live pill reports off-live states', (tester) async {
    final timeshift = ValueNotifier<TimeshiftState>(TimeshiftState.live);
    addTearDown(timeshift.dispose);
    final channel = PlayheadChannel(id: 'c', number: 4, name: 'News');
    await tester.pumpWidget(
      _app(
        PhoneVideoOsd(
          channel: channel,
          controller: null,
          visible: ValueNotifier<bool>(false),
          timeshift: timeshift,
        ),
      ),
    );
    expect(find.text('LIVE'), findsOneWidget);

    final wall = DateTime.now().toUtc();
    timeshift.value = TimeshiftState.live.pauseAt(wall);
    await tester.pump();
    expect(find.text('PAUSED'), findsOneWidget);

    timeshift.value = TimeshiftState.live.seekTo(
      wall.subtract(const Duration(seconds: 12)),
      wall,
    );
    await tester.pump();
    expect(find.text('BEHIND 0:12'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('transport bar exposes every control and toggles play/pause icon', (tester) async {
    final timeshift = ValueNotifier<TimeshiftState>(TimeshiftState.live);
    addTearDown(timeshift.dispose);
    final calls = <String>[];
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 360,
          height: 48,
          child: PhoneTransportBar(
            timeshift: timeshift,
            onPreviousProgram: () => calls.add('previous'),
            onRewind: () => calls.add('rewind'),
            onTogglePlayPause: () => calls.add('play-pause'),
            onFastForward: () => calls.add('forward'),
            onNextProgram: () => calls.add('next'),
            onGoLive: () => calls.add('go-live'),
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('phone-transport-play-pause')), findsOneWidget);
    expect(find.byIcon(AppIcons.pause), findsOneWidget);
    expect(find.byKey(const Key('phone-go-live')), findsNothing);
    await tester.tap(find.byKey(const Key('phone-transport-play-pause')));
    await tester.pump();
    expect(calls, ['play-pause']);

    timeshift.value = TimeshiftState.live.pauseAt(DateTime.now().toUtc());
    await tester.pump();
    expect(find.byKey(const Key('phone-go-live')), findsOneWidget);
    expect(find.byIcon(AppIcons.play), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('phone quiet OSD shows a channel logo slot and keeps the name fallback', (tester) async {
    addTearDown(() => channelLogoUrlOverrideForTest = null);
    final visible = ValueNotifier<bool>(false);
    addTearDown(visible.dispose);
    final channel = PlayheadChannel(
      id: 'c1',
      number: 4,
      name: 'News',
      logoImageId: 'logo-c1',
    );
    Widget osd() => _app(
      PhoneVideoOsd(
        channel: channel,
        controller: null,
        visible: visible,
      ),
    );

    await tester.pumpWidget(osd());
    await tester.pump();
    expect(find.byKey(const Key('phone-video-channel-name')), findsOneWidget);
    expect(find.byKey(const Key('phone-video-channel-logo')), findsNothing);

    channelLogoUrlOverrideForTest = (c) =>
        'http://backend.test/channel-logos/${c.logoImageId}/image';
    await tester.pumpWidget(osd());
    await tester.pump();
    expect(find.byKey(const Key('phone-video-channel-logo')), findsOneWidget);
    expect(find.byKey(const Key('phone-video-channel-name')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
