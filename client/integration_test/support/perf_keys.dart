// Key presses for the performance suites, which also run in profile mode.
//
// `WidgetTester.sendKeyEvent` finds the physical key by its `debugName`, and
// that name only exists in debug builds, so it throws in profile/release. This
// sends the same event with the physical key given explicitly.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'key_focus.dart';

PhysicalKeyboardKey physicalKeyOf(LogicalKeyboardKey key) => switch (key) {
  LogicalKeyboardKey.enter => PhysicalKeyboardKey.enter,
  LogicalKeyboardKey.escape => PhysicalKeyboardKey.escape,
  LogicalKeyboardKey.arrowUp => PhysicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown => PhysicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft => PhysicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight => PhysicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.keyA => PhysicalKeyboardKey.keyA,
  LogicalKeyboardKey.keyD => PhysicalKeyboardKey.keyD,
  LogicalKeyboardKey.digit0 => PhysicalKeyboardKey.digit0,
  LogicalKeyboardKey.digit1 => PhysicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2 => PhysicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3 => PhysicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4 => PhysicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5 => PhysicalKeyboardKey.digit5,
  LogicalKeyboardKey.digit6 => PhysicalKeyboardKey.digit6,
  LogicalKeyboardKey.digit7 => PhysicalKeyboardKey.digit7,
  LogicalKeyboardKey.digit8 => PhysicalKeyboardKey.digit8,
  LogicalKeyboardKey.digit9 => PhysicalKeyboardKey.digit9,
  _ => throw ArgumentError('perf_keys: no physical key mapped for $key'),
};

/// Presses and releases [key] on the focused widget, after making sure the
/// player has focus (see key_focus.dart). Passing the physical key skips the
/// debug-name lookup that fails outside debug builds.
Future<void> perfPressKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await ensurePlayerFocus(tester);
  await tester.sendKeyEvent(key, physicalKey: physicalKeyOf(key));
}

/// Sends key down without the matching up, for a held key (long press).
Future<void> perfSendKeyDown(
  WidgetTester tester,
  LogicalKeyboardKey key,
) async {
  await ensurePlayerFocus(tester);
  await tester.sendKeyDownEvent(key, physicalKey: physicalKeyOf(key));
}

/// Sends the release matching [perfSendKeyDown].
Future<void> perfSendKeyUp(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyUpEvent(key, physicalKey: physicalKeyOf(key));
}
