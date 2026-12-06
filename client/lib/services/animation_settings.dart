import 'package:flutter/foundation.dart';

/// Which animations this viewer wants, as two switches: one for everything and
/// one for each animation that proved to be worth its own entry.
///
/// Both are read at the moment an animation would start, never cached by the
/// widgets that run them: a viewer turning them off expects the next key press to
/// be the one that changes, and the guide is rebuilt while Settings is closed.
/// The master switch cannot be undone by a finer one — a viewer who turned every
/// animation off does not want one of them coming back because its own switch was
/// left on.
class AnimationSettings {
  AnimationSettings._();

  /// Everything off. What a viewer who wants the picture to stay still reaches for.
  static final ValueNotifier<bool> allAllowed = ValueNotifier<bool>(true);

  /// The guide's glide when the focus moves along the time axis, or when a drag
  /// ends. Fine grained because the jump is not only cheaper: with the guide
  /// taking 40 ms a frame to paint on a television box, the glide is what makes it
  /// feel slow, and a viewer may prefer the picture to be in place at once.
  static final ValueNotifier<bool> guideScroll = ValueNotifier<bool>(true);

  /// Whether the animation behind [fine] may run.
  static bool allows(ValueListenable<bool> fine) => allAllowed.value && fine.value;

  /// Whether the guide scrolls between two positions instead of jumping.
  static bool get guideScrollAllowed => allows(guideScroll);
}
