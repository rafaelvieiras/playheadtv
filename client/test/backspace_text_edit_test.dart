// Backspace edits a focused text field instead of navigating back, and acts as
// Back when no text field has focus (browser keyboards).
import 'package:client/input/back_key_guard.dart';
import 'package:client/input/input_action.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EditPage extends StatelessWidget {
  const _EditPage({required this.controller, required this.otherNode});
  final TextEditingController controller;
  final FocusNode otherNode;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.backspace &&
            !isTextEditingFocused()) {
          Navigator.of(context).maybePop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        key: const Key('edit-page'),
        body: Column(
          children: [
            TextField(
              key: const Key('edit-field'),
              controller: controller,
              autofocus: true,
            ),
            Focus(focusNode: otherNode, child: const SizedBox(width: 1, height: 1)),
          ],
        ),
      ),
    );
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Backspace deletes text while the field is focused, then pops without focus', (tester) async {
    final controller = TextEditingController(text: 'abc');
    addTearDown(controller.dispose);
    final otherNode = FocusNode(debugLabel: 'other');
    addTearDown(otherNode.dispose);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => BackKeyGuard(child: child!),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            key: const Key('home'),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => _EditPage(controller: controller, otherNode: otherNode)),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('home')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-page')), findsOneWidget);
    expect(controller.text, 'abc');

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(controller.text, 'ab', reason: 'Backspace must edit the focused field');
    expect(find.byKey(const Key('edit-page')), findsOneWidget);

    otherNode.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-page')), findsNothing, reason: 'Backspace acts as Back outside a text field');
  });
}
