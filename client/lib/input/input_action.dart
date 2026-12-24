import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show EditableText, FocusManager, FocusNode;

import '../services/settings_service.dart';

/// Every navigation/control action of the app, remappable in Settings
/// ("Remap controls"). See KeyBindingsService.resolve, called from main.dart,
/// for how each action is dispatched.
enum InputAction {
  channelNext,
  channelPrevious,
  select,
  back,
  home,
  digit0,
  digit1,
  digit2,
  digit3,
  digit4,
  digit5,
  digit6,
  digit7,
  digit8,
  digit9,
  debugOverlay,
  // Tier 1 stream selector (issue #3 / AGENTS.md "6-button baseline"): the
  // required 6-button path — opens the on-screen track picker overlay (see
  // widgets/track_selector_overlay.dart). Has a default binding, unlike the
  // two accelerators below.
  trackSelector,
  // Optional power-user accelerators: only shortcut the same outcome the
  // picker above already reaches with 6 buttons (per AGENTS.md's accelerator
  // exception) — no default binding on purpose, see defaultKeyBindings' doc
  // comment and KeyBindingsService.effectiveBindings for how an action with
  // no binding at all is a supported state.
  cycleAudioTrack,
  cycleSubtitleTrack,
}

extension InputActionDigit on InputAction {
  /// '0'-'9' if this is a digit action, otherwise null.
  String? get digitValue {
    const digits = {
      InputAction.digit0: '0',
      InputAction.digit1: '1',
      InputAction.digit2: '2',
      InputAction.digit3: '3',
      InputAction.digit4: '4',
      InputAction.digit5: '5',
      InputAction.digit6: '6',
      InputAction.digit7: '7',
      InputAction.digit8: '8',
      InputAction.digit9: '9',
    };
    return digits[this];
  }
}

/// Factory-default bindings. `select` (Enter) has 2 stages: the first press
/// shows the OSD; the second press (with the OSD already visible) opens the
/// full-screen EPG.
///
/// Not every InputAction has an entry here — `cycleAudioTrack`/
/// `cycleSubtitleTrack` (the optional accelerators, see the enum's doc
/// comments) are deliberately absent: "no binding at all until the user
/// assigns one" is a supported state, handled by `effectiveBindings`/
/// `resolve` below, not a bug. Never add a `[action]!` non-null assertion
/// against this map elsewhere — read via `effectiveBindings`/`resolve`
/// instead, which already treat a missing entry as "unbound".
const Map<InputAction, LogicalKeyboardKey> defaultKeyBindings = {
  InputAction.channelNext: LogicalKeyboardKey.arrowUp,
  InputAction.channelPrevious: LogicalKeyboardKey.arrowDown,
  InputAction.select: LogicalKeyboardKey.enter,
  InputAction.back: LogicalKeyboardKey.escape,
  InputAction.home: LogicalKeyboardKey.home,
  InputAction.digit0: LogicalKeyboardKey.digit0,
  InputAction.digit1: LogicalKeyboardKey.digit1,
  InputAction.digit2: LogicalKeyboardKey.digit2,
  InputAction.digit3: LogicalKeyboardKey.digit3,
  InputAction.digit4: LogicalKeyboardKey.digit4,
  InputAction.digit5: LogicalKeyboardKey.digit5,
  InputAction.digit6: LogicalKeyboardKey.digit6,
  InputAction.digit7: LogicalKeyboardKey.digit7,
  InputAction.digit8: LogicalKeyboardKey.digit8,
  InputAction.digit9: LogicalKeyboardKey.digit9,
  InputAction.debugOverlay: LogicalKeyboardKey.keyD,
};

/// Keys that mean "activate" besides the default `Enter`: the D-pad centre
/// button (`select`), the keypad Enter and the gamepad A button.
final Set<LogicalKeyboardKey> selectKeyAliases = {
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.gameButtonA,
};

/// Keys that mean "back" besides the default `Esc`: the Android/TV remote Back
/// button (reported as `goBack`, never as `Esc`), the gamepad B button, and
/// Backspace on a keyboard (the browser/keyboard Back). Like
/// `selectKeyAliases`, they always mean `back` unless the user bound that exact
/// key to another action, so the 6-button baseline holds on every keyboard.
///
/// Backspace is ignored while a text field has focus: it edits the text there
/// (see [isTextEditingFocused]) instead of leaving the screen.
final Set<LogicalKeyboardKey> backKeyAliases = {
  LogicalKeyboardKey.escape,
  LogicalKeyboardKey.goBack,
  LogicalKeyboardKey.gameButtonB,
  LogicalKeyboardKey.backspace,
};

/// Whether the primary focus is inside a text field. Backspace must edit text
/// there, not trigger the app's Back action.
bool isTextEditingFocused() {
  final FocusNode? primary;
  try {
    primary = FocusManager.instance.primaryFocus;
  } on Object {
    // No widgets binding yet (pure unit tests): there is no text field either.
    return false;
  }
  final context = primary?.context;
  if (context == null) return false;
  if (context.widget is EditableText) return true;
  return context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Resolves LogicalKeyboardKey -> InputAction by combining the default +
/// the persisted override (SettingsService). The action is persisted by
/// `InputAction.name` (the enum member's name, e.g. "channelNext").
class KeyBindingsService {
  final SettingsService settings;

  KeyBindingsService(this.settings);

  /// An InputAction with neither a persisted override nor a
  /// `defaultKeyBindings` entry simply doesn't appear in the returned map —
  /// it never resolves from any key until the user assigns one from Settings
  /// -> Remap controls (`rebind`). Every action with a real default (the
  /// overwhelming majority) is unaffected: this only changes behavior for an
  /// action that was deliberately left out of `defaultKeyBindings`.
  Map<InputAction, LogicalKeyboardKey> get effectiveBindings {
    final result = <InputAction, LogicalKeyboardKey>{};
    for (final action in InputAction.values) {
      final overrideKeyId = settings.getKeyBindingKeyId(action.name);
      if (overrideKeyId != null) {
        result[action] = LogicalKeyboardKey(overrideKeyId);
        continue;
      }
      final defaultKey = defaultKeyBindings[action];
      if (defaultKey != null) result[action] = defaultKey;
    }
    return result;
  }

  InputAction? resolve(LogicalKeyboardKey key) {
    // Backspace belongs to the focused text field: let editing have it instead
    // of binding it to Back (the user asked for delete, not leave).
    if (key == LogicalKeyboardKey.backspace && isTextEditingFocused()) return null;
    final bindings = effectiveBindings;
    for (final entry in bindings.entries) {
      if (entry.value == key) return entry.key;
    }
    // The centre button of a D-pad remote is not `Enter`: Android reports it as
    // DPAD_CENTER (LogicalKeyboardKey.select), and some pads send gameButtonA
    // or the keypad Enter. They always mean `select` unless the user bound that
    // exact key to something else (handled above), so the 6-button baseline
    // holds even after `select` is remapped.
    if (selectKeyAliases.contains(key)) return InputAction.select;
    if (backKeyAliases.contains(key)) return InputAction.back;
    return null;
  }

  Future<void> rebind(InputAction action, LogicalKeyboardKey key) => settings.setKeyBinding(action.name, key.keyId);

  Future<void> restoreDefaults() => settings.clearKeyBindings(InputAction.values.map((a) => a.name));
}
