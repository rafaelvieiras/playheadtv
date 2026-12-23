// The browser implementations of the tiny OS-service ports.
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import '../../log/log.dart';
import '../../services/screen_awake.dart';

/// Whether this browser exposes the Screen Wake Lock API at all.
bool get webWakeLockAvailable {
  try {
    return web.window.navigator.has('wakeLock');
  } catch (_) {
    return false;
  }
}

/// Keeps the screen awake through the browser's Screen Wake Lock API. A
/// missing API (or a refused request) is a capability the page does not have:
/// `enable`/`disable` never throw to the player.
class WebScreenAwake implements ScreenAwake {
  WebScreenAwake();
  web.WakeLockSentinel? _sentinel;
  Future<void> _queue = Future<void>.value();

  Future<void> _serial(Future<void> Function() op) {
    final run = _queue.then((_) => op());
    _queue = run.catchError((Object _) {});
    return run;
  }

  @override
  Future<void> enable() => _serial(() async {
        final sentinel = _sentinel;
        if (sentinel != null && !sentinel.released) return;
        _sentinel = null;
        if (!webWakeLockAvailable) return;
        try {
          _sentinel = await web.window.navigator.wakeLock.request('screen').toDart;
        } catch (e) {
          // NotAllowedError when the tab is not active or the user refused:
          // playback continues; the screen may dim.
          Log.debug('screen', 'Screen Wake Lock request was not granted', error: e);
        }
      });

  @override
  Future<void> disable() => _serial(() async {
        final sentinel = _sentinel;
        _sentinel = null;
        if (sentinel == null) return;
        try {
          await sentinel.release().toDart;
        } catch (e) {
          Log.debug('screen', 'Screen Wake Lock release failed', error: e);
        }
      });
}
