// The native implementations of the three tiny OS-service ports: closing the
// process, resizing the desktop window, and keeping the display awake.
import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../log/log.dart';
import '../../services/app_exit.dart';
import '../../services/app_window.dart';
import '../../services/screen_awake.dart';

/// `exit(0)` on the desktop targets (the Dart process ends, which is what a
/// launcher that started it waits for); Android asks the system to finish the
/// activity instead, as the platform expects.
class ProcessAppExit implements AppExit {
  const ProcessAppExit();

  @override
  Future<void> terminate() async {
    if (Platform.isAndroid) {
      await SystemNavigator.pop();
      return;
    }
    exit(0);
  }
}

/// The desktop window, through one method channel (`playheadtv/window`) served
/// by the runner (`linux/runner/my_application.cc`: `gtk_window_fullscreen` /
/// `gtk_window_unfullscreen`). No plugin and no extra Dart dependency: the
/// call is a single boolean. A Windows runner implements the same channel when
/// it exists; every other platform is a silent no-op.
class NativeAppWindow implements AppWindow {
  const NativeAppWindow();

  static const _channel = MethodChannel('playheadtv/window');

  @override
  bool get supportsFullScreen => Platform.isLinux || Platform.isWindows;

  @override
  Future<void> setFullScreen(bool on) async {
    if (!supportsFullScreen) return;
    try {
      await _channel.invokeMethod<void>('setFullScreen', on);
    } on MissingPluginException {
      // A runner without the channel (a build that predates it): stay windowed.
    }
  }
}

/// `wakelock_plus` on every platform (Windows SetThreadExecutionState, Android
/// window flag, macOS/iOS/web). On Linux it first talks to the freedesktop
/// `org.freedesktop.ScreenSaver` D-Bus service (GNOME, KDE, Xfce, Cinnamon,
/// MATE; X11 and Wayland) and only falls back to wakelock_plus's
/// xdg-desktop-portal path when that service is absent or refuses: the portal
/// call was observed to be accepted yet create no inhibitor on GNOME/X11.
/// Both are no-ops without a session bus.
class WakelockPlusScreenAwake implements ScreenAwake {
  const WakelockPlusScreenAwake();

  static DBusClient? _bus;
  static int? _cookie;
  static bool _viaPortal = false;

  // enable/disable run one at a time and in call order, so a quick
  // enable+disable can't leave the lock taken after the release.
  static Future<void> _queue = Future<void>.value();

  static Future<void> _serial(Future<void> Function() op) {
    final run = _queue.then((_) => op());
    _queue = run.catchError((Object _) {});
    return run;
  }

  @override
  Future<void> enable() => _serial(_enable);

  @override
  Future<void> disable() => _serial(_disable);

  Future<void> _enable() async {
    if (!Platform.isLinux) return WakelockPlus.enable();
    if (_cookie != null || _viaPortal) return;
    try {
      final bus = _bus ??= DBusClient.session();
      final reply = await DBusRemoteObject(bus, name: 'org.freedesktop.ScreenSaver', path: DBusObjectPath('/org/freedesktop/ScreenSaver'))
          .callMethod('org.freedesktop.ScreenSaver', 'Inhibit', [const DBusString('Playhead TV'), const DBusString('Playing a channel')],
              replySignature: DBusSignature('u'));
      _cookie = reply.returnValues.single.asUint32();
    } catch (e) {
      Log.warn('screen', 'ScreenSaver inhibit unavailable, falling back to the portal', error: e);
      _viaPortal = true;
      await WakelockPlus.enable();
    }
  }

  Future<void> _disable() async {
    if (!Platform.isLinux) return WakelockPlus.disable();
    if (_viaPortal) {
      _viaPortal = false;
      return WakelockPlus.disable();
    }
    final cookie = _cookie;
    if (cookie == null) return;
    _cookie = null;
    await DBusRemoteObject(_bus!, name: 'org.freedesktop.ScreenSaver', path: DBusObjectPath('/org/freedesktop/ScreenSaver'))
        .callMethod('org.freedesktop.ScreenSaver', 'UnInhibit', [DBusUint32(cookie)], replySignature: DBusSignature.empty);
  }
}
