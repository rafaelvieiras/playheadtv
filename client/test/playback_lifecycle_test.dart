// The lifecycle policy: native platforms suspend when the app is hidden or
// paused, while the web player may keep playing while its tab is hidden when
// the viewer chose "Continue in the background". Foreground transitions never
// suspend.
import 'package:client/services/playback_lifecycle.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('native platforms suspend on hidden and paused', () {
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
      expect(
        shouldSuspendForLifecycle(state, keepPlayingInBackground: false),
        isTrue,
        reason: '$state must suspend native playback',
      );
    }
  });

  test('a background-enabled browser keeps playing while hidden or paused', () {
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
      expect(
        shouldSuspendForLifecycle(state, keepPlayingInBackground: true),
        isFalse,
        reason: '$state must not suspend web background playback',
      );
    }
  });

  test('foreground and focus states never suspend', () {
    for (final state in [
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
      AppLifecycleState.detached,
    ]) {
      expect(
        shouldSuspendForLifecycle(state, keepPlayingInBackground: false),
        isFalse,
        reason: '$state is not a background state',
      );
    }
  });
}
