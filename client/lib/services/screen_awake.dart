import 'dart:async';

import 'package:flutter/widgets.dart';

import '../log/log.dart';
import '../platform/platform.dart';

/// Platform side of "keep the display awake". Kept tiny so the policy in
/// [ScreenAwakeController] can be unit-tested with a fake.
abstract class ScreenAwake {
  Future<void> enable();
  Future<void> disable();
}

/// Replaced by tests to keep the real OS out. Null uses the platform's own
/// [ScreenAwake].
@visibleForTesting
ScreenAwake? screenAwakeOverride;

/// The lock in force.
ScreenAwake? get _screenAwake => screenAwakeOverride ?? Platforms.current.screenAwake;

/// Releases the display wake lock whatever holds it (the exit flow: leaving the
/// app must never leave the lock taken). Idempotent: with nothing held it does
/// nothing.
Future<void> releaseScreenAwake() async => await _screenAwake?.disable();

/// Policy: the display is held awake only while [playing] (a channel is on
/// screen and playing) AND the app is in the foreground. Edge-triggered, so
/// repeated identical inputs never double-enable. Driven from lifecycle/route
/// hooks only, never through widget state (see AGENTS.md, GL-texture gotcha).
/// The mosaic's decorative previews never hold the lock: only the player
/// page owns a controller.
class ScreenAwakeController {
  ScreenAwakeController([ScreenAwake? platform]) : _platform = platform ?? _screenAwake;
  final ScreenAwake? _platform;
  bool _playing = false;
  bool _foreground = true;
  bool _held = false;
  bool _disposed = false;
  bool get held => _held;
  set playing(bool value) {
    _playing = value;
    _apply();
  }

  /// Fed from [AppLifecycleState]: `inactive` (focus lost, window still
  /// visible) keeps the lock; hidden/paused/detached release it.
  void lifecycle(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    _apply();
  }

  void dispose() {
    _playing = false;
    _apply();
    _disposed = true;
  }

  void _apply() {
    if (_disposed) return;
    final want = _playing && _foreground;
    if (want == _held) return;
    _held = want;
    final platform = _platform;
    if (platform == null) return;
    unawaited((want ? platform.enable() : platform.disable()).catchError((Object e) {
      Log.error('screen', 'screen awake ${want ? 'enable' : 'disable'} failed', error: e);
    }));
  }
}
