// When leaving the screen suspends playback, and when a browser tab may keep
// playing in the background. Pure policy so a unit test can pin both sides:
// native platforms always suspend on hidden/paused, while the web player may
// keep playing when the viewer chose "Continue in the background".
import 'package:flutter/widgets.dart' show AppLifecycleState;

bool isAwayLifecycleState(AppLifecycleState state) =>
    state == AppLifecycleState.hidden || state == AppLifecycleState.paused;

bool shouldSuspendForLifecycle(
  AppLifecycleState state, {
  required bool keepPlayingInBackground,
}) => isAwayLifecycleState(state) && !keepPlayingInBackground;
