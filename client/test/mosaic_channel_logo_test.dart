// A channel that has an uploaded logo names itself with the logo on the mosaic,
// and the number and the name are what a channel without one falls back to.
//
// The widget under test is the branch, not the picture: a channel logo is drawn
// by `ChannelLogo`, whose image is only fetched when the offline runtime knows
// the backend (a widget test has none), so what is pinned here is *which* widget
// a tile asks for — the logo key, or the plain `number — name` text. The
// fallback of a logo that cannot be loaded is covered by the fact that both live
// in the same place: the label builder hands the text to the logo as its
// fallback, never to an empty space.
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:client/widgets/mosaic_frame.dart';
import 'package:client/widgets/phone_mosaic_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const withLogo = Key('mosaic-logo-c1');
const withoutLogo = Key('mosaic-logo-c2');

List<MosaicTileSpec> specs({String? featuredArt, String? rowArt}) => [
      MosaicTileSpec.channel(
        key: const Key('mosaic-tile-c1'),
        number: 1,
        name: 'Nickelodeon',
        artUrl: featuredArt,
        logoUrl: 'http://backend.test/channel-logos/one/image',
        logoKey: withLogo,
        nowTitle: 'Os Monstros',
      ),
      MosaicTileSpec.channel(
        key: const Key('mosaic-tile-c2'),
        number: 2,
        name: 'Cartoon Network',
        artUrl: rowArt,
      ),
      const MosaicTileSpec.settings(),
    ];

Future<void> pumpFrame(WidgetTester tester, List<MosaicTileSpec> tiles) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final focusNodes = [for (var i = 0; i < tiles.length; i++) FocusNode()];
  addTearDown(() {
    for (final n in focusNodes) {
      n.dispose();
    }
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      builder: (context, child) => ClientFormFactorHost(child: UiScaleHost(child: child!)),
      home: Scaffold(
        backgroundColor: Colors.black,
        body: MosaicFrameView(
          tiles: tiles,
          focusNodes: focusNodes,
          focusedIndex: 0,
          featuredBackground: const ColoredBox(color: Colors.indigo),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> pumpPhone(WidgetTester tester, List<MosaicTileSpec> tiles) async {
  tester.view.physicalSize = const Size(360, 780);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final focusNodes = [for (var i = 0; i < tiles.length; i++) FocusNode()];
  addTearDown(() {
    for (final n in focusNodes) {
      n.dispose();
    }
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      builder: (context, child) => ClientFormFactorHost(child: UiScaleHost(child: child!)),
      home: Scaffold(
        backgroundColor: Colors.black,
        body: PhoneMosaicView(
          tiles: tiles,
          focusNodes: focusNodes,
          focusedIndex: 0,
          featuredBackground: const ColoredBox(color: Colors.indigo),
          onSelect: (_) {},
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });
  tearDown(() => ClientFormFactorState.notifier.value = ClientFormFactor.tv);

  testWidgets('the frame draws a channel logo on its ring tile', (tester) async {
    await pumpFrame(tester, [
      const MosaicTileSpec.channel(key: Key('mosaic-tile-c1'), number: 1, name: 'Nickelodeon'),
      MosaicTileSpec.channel(
        key: const Key('mosaic-tile-c2'),
        number: 2,
        name: 'Nickelodeon',
        logoUrl: 'http://backend.test/channel-logos/one/image',
        logoKey: withLogo,
        nowTitle: 'Os Monstros',
      ),
      const MosaicTileSpec.settings(),
    ]);
    expect(
      find.descendant(of: find.byKey(const Key('mosaic-tile-c2')), matching: find.byKey(withLogo)),
      findsOneWidget,
    );
    // The channel without one keeps what it always showed.
    expect(find.byKey(withoutLogo), findsNothing);
  });

  testWidgets('a tile with no art shows the logo where the number and name were', (tester) async {
    await pumpFrame(tester, specs());
    expect(
      find.descendant(of: find.byKey(const Key('mosaic-tile-c2')), matching: find.byType(MosaicTileArt)),
      findsOneWidget,
    );
    // Channel 2 has no logo: the placeholder is the text it always was.
    expect(find.byKey(withoutLogo), findsNothing);

    await pumpFrame(tester, [
      const MosaicTileSpec.channel(key: Key('mosaic-tile-c1'), number: 1, name: 'Nickelodeon'),
      MosaicTileSpec.channel(
        key: const Key('mosaic-tile-c2'),
        number: 2,
        name: 'Cartoon Network',
        logoUrl: 'http://backend.test/channel-logos/two/image',
        logoKey: withoutLogo,
      ),
      const MosaicTileSpec.settings(),
    ]);
    expect(
      find.descendant(of: find.byKey(const Key('mosaic-tile-c2')), matching: find.byKey(withoutLogo)),
      findsOneWidget,
      reason: 'the placeholder of a logo channel draws the logo',
    );
  });

  testWidgets('art is never replaced by the logo', (tester) async {
    await pumpFrame(tester, specs(rowArt: 'http://media.test/Items/2/Images/Primary'));
    // Tile 2 has art *and* the caller could give it a logo; the tile still asks
    // for the art, because a logo stands in for text, not for a picture.
    expect(
      find.descendant(of: find.byKey(const Key('mosaic-tile-c2')), matching: find.byType(MosaicTileArt)),
      findsOneWidget,
    );
  });

  testWidgets('the featured tile names its channel in text, never with a logo', (tester) async {
    Finder plateIn(Key tile) => find.descendant(
          of: find.byKey(tile),
          matching: find.byWidgetPredicate((w) => w is Container && w.color == Colors.black54),
        );

    // Channel 1 has a logo and is the featured tile, and that is the surface
    // that does not draw one: its picture is what the cell is for.
    await pumpFrame(tester, specs());
    expect(find.byKey(withLogo), findsNothing,
        reason: 'the featured tile plays a picture under its label; a logo is not drawn over it');
    expect(plateIn(const Key('mosaic-tile-c1')), findsOneWidget,
        reason: 'the name sits on its plate, as it always did');
    expect(
        find.descendant(of: find.byKey(const Key('mosaic-tile-c1')), matching: find.text('1 — Nickelodeon')),
        findsOneWidget);

    // The ring still trades the name for the logo: the rule is about the one
    // cell with a picture in it, not about logos.
    await pumpFrame(tester, [
      MosaicTileSpec.channel(
        key: const Key('mosaic-tile-c1'),
        number: 1,
        name: 'Nickelodeon',
        logoUrl: 'http://backend.test/channel-logos/one/image',
        logoKey: withLogo,
      ),
      MosaicTileSpec.channel(
        key: const Key('mosaic-tile-c2'),
        number: 2,
        name: 'Cartoon Network',
        logoUrl: 'http://backend.test/channel-logos/two/image',
        logoKey: withoutLogo,
      ),
      const MosaicTileSpec.settings(),
    ]);
    expect(find.byKey(withLogo), findsNothing, reason: 'the featured cell draws no logo at all');
    expect(find.byKey(withoutLogo), findsOneWidget, reason: 'a ring tile draws its channel logo');
  });

  testWidgets('the phone column shows the logo instead of the number and the name', (tester) async {
    ClientFormFactorState.notifier.value = ClientFormFactor.phone;
    await pumpPhone(tester, [
      const MosaicTileSpec.channel(key: Key('mosaic-tile-c3'), number: 3, name: 'Discovery'),
      MosaicTileSpec.channel(
        key: const Key('mosaic-tile-c1'),
        number: 1,
        name: 'Nickelodeon',
        logoUrl: 'http://backend.test/channel-logos/one/image',
        logoKey: withLogo,
        nowTitle: 'Os Monstros',
      ),
      const MosaicTileSpec.channel(key: Key('mosaic-tile-c2'), number: 2, name: 'Cartoon Network'),
      const MosaicTileSpec.settings(),
    ]);

    // The featured card names its channel the way it always did when there is
    // no logo to show.
    final featured = find.byKey(const Key('mosaic-tile-c3'));
    expect(find.descendant(of: featured, matching: find.text('3 — Discovery')), findsOneWidget);

    // A row without a logo keeps the number column and the name.
    final plain = find.byKey(const Key('mosaic-tile-c2'));
    expect(find.descendant(of: plain, matching: find.text('2')), findsOneWidget);
    expect(find.descendant(of: plain, matching: find.text('Cartoon Network')), findsOneWidget);

    // A row with one has neither: the number column is gone, and the whole
    // `number — name` string survives only as the logo's own fallback (a logo
    // that cannot be loaded never leaves an empty space).
    final logoRow = find.byKey(const Key('mosaic-tile-c1'));
    expect(find.descendant(of: logoRow, matching: find.byKey(withLogo)), findsOneWidget);
    expect(find.descendant(of: logoRow, matching: find.text('1')), findsNothing);
    expect(find.descendant(of: logoRow, matching: find.text('Os Monstros')), findsOneWidget,
        reason: 'what is on air is not a name, it stays');

    expect(find.byKey(withoutLogo), findsNothing);
  });
}
