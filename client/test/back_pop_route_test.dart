// Back, as Android actually sends it: a key event *and* a navigation pop.
//
// The key path was covered by the pages; the pop path was not, so it fell through
// to the platform, which finishes the activity. On a television that meant Back in
// the mosaic showed "Exit Playhead TV?" and the app left before anyone could
// answer, and Back in the player left the app instead of returning to the mosaic.
//
// A page that owns Back answers the pop (`didPopRoute` -> true). Pages that do not
// (a pushed Settings screen, an open dialog) must leave it to Flutter, which pops
// that route — hence the `isCurrent` guard these tests also pin down.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A page that owns Back: a pop opens a confirmation and is reported as handled,
/// the way the mosaic and the player do it.
class OwnsBack extends StatefulWidget {
  const OwnsBack({super.key});

  @override
  State<OwnsBack> createState() => _OwnsBackState();
}

class _OwnsBackState extends State<OwnsBack> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Future<bool> didPopRoute() async {
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return false;
    // Not awaited, exactly as the mosaic does it: the pop is answered now, and
    // the dialog lives until someone answers it.
    unawaited(showDialog<bool>(
      context: context,
      builder: (context) => const AlertDialog(key: Key('confirm'), title: Text('Exit Playhead TV?')),
    ));
    return true;
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Text('page', key: Key('page')));
}

/// What the Android side does: one message on the navigation channel.
Future<void> sendPopRoute(WidgetTester tester) async {
  final message = const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute'));
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.navigation.name,
    message,
    (_) {},
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a page that owns Back answers the pop, and stays', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: OwnsBack()));
    await sendPopRoute(tester);
    expect(find.byKey(const Key('confirm')), findsOneWidget, reason: 'the dialog must not be popped by the same Back');
    expect(find.byKey(const Key('page')), findsOneWidget);
  });

  testWidgets('a pushed route closes before the page below answers the pop', (tester) async {
    await tester.pumpWidget(MaterialApp(home: OwnsBack()));
    final context = tester.element(find.byKey(const Key('page')));
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('settings'))));
    await tester.pumpAndSettle();
    await sendPopRoute(tester);
    // The push target is gone and the page below never opened its dialog: Back
    // there means "leave Settings", not "exit the app".
    expect(find.text('settings'), findsNothing);
    expect(find.byKey(const Key('confirm')), findsNothing);
    expect(find.byKey(const Key('page')), findsOneWidget);
  });
}
