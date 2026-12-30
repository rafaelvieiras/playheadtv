// Full user-journey performance baseline: every screen and every user action
// from a cold boot to leaving Settings again, measured with the same
// [PerfProbe] as perf_boot_epg_test.dart plus a per-phase memory profile
// (RSS samples saved beside frame timings).
//
// One real PlayheadSpikeApp boot against a real Go backend (BackendFixture) and
// a real video fixture (VideoFixture), so the phases are the product's paths,
// not a mocked tree. Run on the desktop in profile mode with
// client/tool/bench_journey.sh, or on an Android target with the host backend /
// media reversed into the device (see the script for the defines).
//
// Phases are named after user actions; the same names are used by
// client/tool/bench_web_journey.py so the three environments line up in
// client/perf/baseline-*.json.
import 'package:client/log/log.dart';
import 'package:client/main.dart';
import 'package:client/platform/platform.dart';
import 'package:client/services/perf_trace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/backend_fixture.dart';
import 'support/key_focus.dart';
import 'support/perf_keys.dart';
import 'support/perf_probe.dart';
import 'support/video_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('performance: full user journey (real e2e)', () {
    late BackendFixture backend;
    late VideoFixture video;
    final channelIds = <int, String>{};

    const channelNumbers = [
      4,
      30,
      31,
      32,
      33,
      34,
      35,
      50,
      51,
      55,
      56,
      101,
      102,
      103,
      104,
      106,
    ];
    const itemsPerChannel = 8;
    const itemMs = 1800000; // 30 min: a 4 h schedule, more than the 3 h guide

    setUpAll(() async {
      backend = BackendFixture();
      video = VideoFixture();
      await video.start(audioTracks: 2, clipSeconds: 60);
      await backend.start();

      for (final number in channelNumbers) {
        final channelId = await backend.createChannel(
          number: number,
          name: 'Perf Channel $number',
        );
        channelIds[number] = channelId;
        final sourceId = await backend.createLocalFolderMediaSource(
          name: 'Perf source $number',
        );
        final ids = await backend.syncCatalogItems(sourceId, [
          for (var i = 0; i < itemsPerChannel; i++)
            {
              'external_id': 'perf-$number-$i',
              'kind': 'episode',
              'title': 'PERF $number ITEM $i',
              'duration_ms': itemMs,
            },
        ]);
        final blockId = await backend.createBlockWithItems(ids);
        await backend.createScheduleOnce(
          channelId: channelId,
          blockId: blockId,
          startAt: DateTime.now().toUtc().subtract(const Duration(seconds: 3)),
        );
      }
      // Every channel must have its guide materialized before the app boots, or
      // boot would measure the backend instead of the client.
      for (final id in channelIds.values) {
        await backend.waitForEpgEntries(
          id,
          4,
          timeout: const Duration(seconds: 120),
        );
      }
      final deviceToken = await backend.createDeviceToken();
      AppConfig.overrideForTest(
        jellyfinUrl: video.baseUrl,
        jellyfinApiKey: 'fake-test-key',
        playheadBaseUrl: backend.baseUrl,
        playheadDeviceToken: deviceToken,
        channelSwitchDelay: const Duration(seconds: 3),
      );
    });

    tearDownAll(() async {
      await backend.stop();
      await video.stop();
    });

    setUp(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
      // The server address is prefilled on the Server page so the journey can
      // reach the pairing screen with the real fixture instead of typing.
      await prefs.setString('chosen_server_url', backend.baseUrl);
    });

    Future<void> pumpUntil(
      WidgetTester tester,
      bool Function() condition, {
      Duration timeout = const Duration(seconds: 90),
      Duration step = const Duration(milliseconds: 50),
      String? failMessage,
    }) async {
      final deadline = DateTime.now().add(timeout);
      while (!condition()) {
        if (DateTime.now().isAfter(deadline)) {
          fail(failMessage ?? 'condition not met within $timeout');
        }
        await tester.pump(step);
      }
    }

    bool has(String key) => find.byKey(Key(key)).evaluate().isNotEmpty;
    bool hasPrefix(String prefix) => find
        .byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith(prefix),
        )
        .evaluate()
        .isNotEmpty;
    bool osdVisible(WidgetTester tester) {
      final finder = find.ancestor(
        of: find.byKey(const Key('channel-osd')),
        matching: find.byType(AnimatedOpacity),
      );
      if (finder.evaluate().isEmpty) return false;
      return tester.widget<AnimatedOpacity>(finder).opacity == 1;
    }

    Future<void> tapKey(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      int settleMs = 80,
    }) async {
      await perfPressKey(tester, key);
      await tester.pump(Duration(milliseconds: settleMs));
    }

    Future<void> tapUntilGone(
      WidgetTester tester,
      LogicalKeyboardKey key,
      String goneKey, {
      int settleMs = 50,
    }) async {
      await perfPressKey(tester, key);
      await pumpUntil(
        tester,
        () => !has(goneKey),
        step: const Duration(milliseconds: 50),
      );
      if (settleMs > 0) await tester.pump(Duration(milliseconds: settleMs));
    }

    Future<void> showOsd(WidgetTester tester) async {
      await pumpUntil(
        tester,
        () => !osdVisible(tester),
        timeout: const Duration(seconds: 8),
        failMessage: 'OSD never hid before showing it again',
      );
      await perfPressKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => osdVisible(tester),
        timeout: const Duration(seconds: 5),
        failMessage: 'Enter did not show the OSD',
      );
    }

    Future<void> hideOsd(WidgetTester tester) async {
      if (!osdVisible(tester)) return;
      await perfPressKey(tester, LogicalKeyboardKey.escape);
      await pumpUntil(
        tester,
        () => !osdVisible(tester),
        timeout: const Duration(seconds: 5),
        failMessage: 'Back did not hide the OSD',
      );
    }

    // An arrow-driven channel change: the banner announces the target at once,
    // the default 3 s delay runs, the picture clears to the spinner and then
    // comes back up. Waits for the real on-air state instead of a fixed sleep.
    final logLines = <String>[];
    int onAirCount() =>
        logLines.where((line) => line.contains('channel on air')).length;

    Future<void> waitNewOnAir(
      WidgetTester tester,
      int before, {
      Duration timeout = const Duration(seconds: 40),
    }) async {
      final deadline = DateTime.now().add(timeout);
      while (onAirCount() <= before) {
        if (DateTime.now().isAfter(deadline)) {
          fail(
            'no new channel on air within $timeout (onAir=${onAirCount()}, before=$before)',
          );
        }
        await tester.pump(const Duration(milliseconds: 50));
      }
      // Let the frame that flips _onAir/_currentIndex paint before closing the phase.
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<void> openSettingsFromMosaic(WidgetTester tester) async {
      await pumpUntil(
        tester,
        () => has('mosaic-tile-settings'),
        failMessage: 'mosaic did not load before Settings',
      );
      await tapKey(tester, LogicalKeyboardKey.arrowLeft);
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('settings-page'),
        failMessage: 'Settings did not open',
      );
      await pumpUntil(
        tester,
        () => has('settings-controls-tile'),
        failMessage: 'Settings rows did not build',
      );
    }

    Future<void> backToSettings(WidgetTester tester, String pageKey) async {
      // The remote's system Back pops the route even on a page with no
      // focusable row yet (Plugins with no registry); the pages' own Back
      // handler calls the same Navigator pop.
      await tester.binding.handlePopRoute();
      await pumpUntil(
        tester,
        () => !has(pageKey),
        failMessage: 'Back did not close $pageKey',
      );
      await pumpUntil(
        tester,
        () => has('settings-page'),
        failMessage: 'Back did not return to Settings',
      );
      await tester.pump(const Duration(milliseconds: 150));
    }

    testWidgets('walks every screen and action from boot to Settings and exit', (
      tester,
    ) async {
      final probe = PerfProbe('perf_journey_test');
      final boot = Stopwatch()..start();
      logLines.clear();
      Log.configure(
        level: LogLevel.info,
        extraSink: (line) => logLines.add(line),
      );

      // 1. Cold boot to the first mosaic tiles.
      BootTrace.reset();
      BootTrace.mark('test:main');
      await probe.begin('boot_to_mosaic');
      await tester.pumpWidget(const PlayheadSpikeApp());
      probe.mark('first_pump');
      await pumpUntil(
        tester,
        () => hasPrefix('mosaic-tile-'),
        timeout: const Duration(seconds: 90),
        failMessage: 'mosaic never showed tiles',
      );
      probe.mark('mosaic_tiles');
      await probe.end();
      probe.extra['cold_boot_until_mosaic_ms'] = boot.elapsedMilliseconds;

      // 2. Moving around the mosaic (the ring/dpad).
      await probe.begin('mosaic_navigate');
      for (var i = 0; i < 8; i++) {
        final key = switch (i % 4) {
          0 => LogicalKeyboardKey.arrowRight,
          1 => LogicalKeyboardKey.arrowDown,
          2 => LogicalKeyboardKey.arrowLeft,
          _ => LogicalKeyboardKey.arrowUp,
        };
        await tapKey(tester, key, settleMs: 100);
      }
      await probe.end();

      // 3. Select on the focused channel tile -> player picture up.
      var openedChannel = '4';
      await probe.begin('mosaic_open_channel');
      final onAirBefore = onAirCount();
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('channel-banner'),
        timeout: const Duration(seconds: 30),
        failMessage: 'channel banner never appeared after Select in the mosaic',
      );
      openedChannel =
          tester
              .widget<Text>(find.byKey(const Key('channel-banner-number')))
              .data ??
          '4';
      probe.mark('channel_banner');
      await waitNewOnAir(tester, onAirBefore);
      probe.mark('picture_up');
      await probe.end();

      // 4. OSD open from the playing picture.
      await probe.begin('osd_open');
      await showOsd(tester);
      await probe.end();

      // 5. OSD focus navigation through its buttons (arrows only; no activation).
      await probe.begin('osd_focus_navigate');
      await tapKey(tester, LogicalKeyboardKey.arrowLeft);
      await tapKey(tester, LogicalKeyboardKey.arrowRight);
      await tapKey(tester, LogicalKeyboardKey.arrowDown);
      await tapKey(tester, LogicalKeyboardKey.arrowUp);
      await tapKey(tester, LogicalKeyboardKey.arrowLeft);
      await hideOsd(tester);
      await probe.end();

      // 6. Select from the playing picture (OSD hidden) shows the OSD; the
      // next Select with the OSD visible opens the guide.
      await probe.begin('epg_open');
      await showOsd(tester);
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('epg-overlay'),
        failMessage: 'EPG overlay never appeared',
      );
      await pumpUntil(
        tester,
        () => has('epg-details-panel'),
        timeout: const Duration(seconds: 60),
        failMessage: 'EPG never finished loading',
      );
      probe.mark('epg_ready');
      await probe.end();

      // 7. Guide navigation across rows and columns.
      await probe.begin('epg_navigate');
      for (var i = 0; i < 6; i++) {
        await tapKey(tester, LogicalKeyboardKey.arrowDown, settleMs: 90);
      }
      for (var i = 0; i < 4; i++) {
        await tapKey(tester, LogicalKeyboardKey.arrowRight, settleMs: 90);
      }
      for (var i = 0; i < 3; i++) {
        await tapKey(tester, LogicalKeyboardKey.arrowUp, settleMs: 90);
      }
      for (var i = 0; i < 2; i++) {
        await tapKey(tester, LogicalKeyboardKey.arrowLeft, settleMs: 90);
      }
      await probe.end();

      // 8. Long press Select on a future programme expands the details panel.
      await probe.begin('epg_details');
      await tapKey(tester, LogicalKeyboardKey.arrowRight);
      await perfSendKeyDown(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 750));
      await perfSendKeyUp(tester, LogicalKeyboardKey.enter);
      await tester.pump();
      await pumpUntil(
        tester,
        () => has('epg-details-panel-expanded'),
        failMessage: 'long press did not expand details',
      );
      await probe.end();

      // 9. Back closes the guide, stays on the channel.
      await probe.begin('epg_close');
      await tapUntilGone(tester, LogicalKeyboardKey.escape, 'epg-overlay');
      await probe.end();

      // 10. Track picker: OSD -> audio button -> picker list -> select second track.
      // The first OSD row is the transport row (play/pause and seek), so one
      // Down enters focus mode on play/pause and moves to the audio button.
      await probe.begin('track_picker_open');
      await showOsd(tester);
      await tapKey(tester, LogicalKeyboardKey.arrowDown);
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('track-selector-overlay'),
        failMessage: 'track picker did not open',
      );
      await pumpUntil(
        tester,
        () => has('track-option-audio-1'),
        timeout: const Duration(seconds: 15),
        failMessage: 'track picker never listed the second audio track',
      );
      await probe.end();
      await probe.begin('track_picker_select');
      await tapKey(tester, LogicalKeyboardKey.arrowDown);
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => !has('track-selector-overlay'),
        failMessage: 'selecting a track did not close the picker',
      );
      await probe.end();

      // 11. Dimmer toggle, level dialog, cancel and off again through the OSD.
      // From the transport row: Down focuses audio, Right reaches the dimmer.
      await probe.begin('dimmer_toggle');
      await showOsd(tester);
      await tapKey(tester, LogicalKeyboardKey.arrowDown);
      await tapKey(tester, LogicalKeyboardKey.arrowRight);
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('dimmer-overlay'),
        failMessage: 'dimmer did not turn on',
      );
      await probe.end();
      await probe.begin('dimmer_dialog');
      await tapKey(tester, LogicalKeyboardKey.arrowRight);
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('dimmer-dialog'),
        failMessage: 'dim level dialog did not open',
      );
      await tapKey(tester, LogicalKeyboardKey.arrowLeft);
      await tapKey(tester, LogicalKeyboardKey.arrowLeft);
      await tapKey(tester, LogicalKeyboardKey.escape);
      await pumpUntil(
        tester,
        () => !has('dimmer-dialog'),
        failMessage: 'Back did not close the dim dialog',
      );
      await probe.end();
      await probe.begin('dimmer_off');
      await hideOsd(tester);
      await showOsd(tester);
      await tapKey(tester, LogicalKeyboardKey.arrowDown);
      await tapKey(tester, LogicalKeyboardKey.arrowRight);
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => !has('dimmer-overlay'),
        failMessage: 'dimmer did not turn off',
      );
      await probe.end();

      // 12. Debug overlay (D toggles), then the channel-change actions.
      await hideOsd(tester);
      await probe.begin('debug_overlay');
      await tapKey(tester, LogicalKeyboardKey.keyD, settleMs: 250);
      await pumpUntil(
        tester,
        () => has('debug-overlay'),
        failMessage: 'debug overlay did not open',
      );
      await tapKey(tester, LogicalKeyboardKey.keyD);
      await pumpUntil(
        tester,
        () => !has('debug-overlay'),
        failMessage: 'debug overlay did not close',
      );
      await probe.end();

      final openedIndex = channelNumbers.indexWhere(
        (n) => '$n' == openedChannel,
      );
      final nextChannel =
          '${channelNumbers[(openedIndex + 1) % channelNumbers.length]}';
      await probe.begin('channel_change');
      final beforeUp = onAirCount();
      await tapKey(tester, LogicalKeyboardKey.arrowUp);
      await pumpUntil(
        tester,
        () {
          final b = find.byKey(const Key('channel-banner-number'));
          return b.evaluate().isNotEmpty &&
              tester.widget<Text>(b).data == nextChannel;
        },
        timeout: const Duration(seconds: 10),
        failMessage:
            'channel up from $openedChannel did not announce $nextChannel',
      );
      await waitNewOnAir(tester, beforeUp);
      probe.mark('on_air');
      await probe.end();

      const digitTarget = '50';
      await probe.begin('channel_digit_jump');
      final beforeDigit = onAirCount();
      await tapKey(tester, LogicalKeyboardKey.digit5);
      await tapKey(tester, LogicalKeyboardKey.digit0);
      await pumpUntil(
        tester,
        () {
          final b = find.byKey(const Key('channel-banner-number'));
          return b.evaluate().isNotEmpty &&
              tester.widget<Text>(b).data == digitTarget;
        },
        timeout: const Duration(seconds: 10),
        failMessage: 'typing 50 did not announce channel 50',
      );
      await waitNewOnAir(tester, beforeDigit);
      probe.mark('on_air');
      await probe.end();

      // 13. Back from the player to the mosaic.
      await probe.begin('player_to_mosaic');
      await tapKey(tester, LogicalKeyboardKey.escape);
      await pumpUntil(
        tester,
        () => has('mosaic-page') && hasPrefix('mosaic-tile-'),
        failMessage: 'Back from the player did not return to the mosaic',
      );
      await probe.end();

      // 14. Mosaic -> Settings.
      await probe.begin('settings_open');
      await openSettingsFromMosaic(tester);
      await probe.end();

      // 15. Settings -> Connection (manual setup screen) and back.
      await probe.begin('setup_open');
      // The Settings root opens with Connection focused.
      await pumpUntil(
        tester,
        () => focusIsInside(const Key('settings-connection-tile')),
        failMessage: 'connection tile not focused',
      );
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('setup-page'),
        failMessage: 'setup page did not open',
      );
      await pumpUntil(
        tester,
        () => has('setup-test-button'),
        failMessage: 'setup page fields never built',
      );
      await probe.end();
      await backToSettings(tester, 'setup-page');

      // 16. Settings -> Server (server address) -> Pairing (real /pair on fixture).
      await pumpUntil(
        tester,
        () => has('settings-server-tile'),
        failMessage: 'settings did not restore',
      );
      await moveFocusTo(tester, const Key('settings-server-tile'));
      await probe.begin('server_url_open');
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('server-url-page') && has('server-url-field'),
        failMessage: 'server URL page did not open',
      );
      await probe.end();
      await probe.begin('pairing_open');
      await tapKey(tester, LogicalKeyboardKey.arrowDown);
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('pairing-page'),
        timeout: const Duration(seconds: 20),
        failMessage: 'pairing page did not open',
      );
      // The benchmark boot has no television identity, so the page starts on
      // the sign-in form; switch to the pairing code to exercise /pair.
      await pumpUntil(
        tester,
        () => has('pairing-mode-code'),
        timeout: const Duration(seconds: 20),
        failMessage: 'pairing mode selector never built',
      );
      await tester.tap(find.byKey(const Key('pairing-mode-code')));
      await tester.pump();
      await pumpUntil(
        tester,
        () => has('pairing-pin'),
        timeout: const Duration(seconds: 20),
        failMessage: 'pairing PIN never arrived',
      );
      probe.mark('pin_ready');
      await probe.end();
      // Pairing has no focused control yet; the remote's system Back is the
      // route pop the page listens for.
      await tester.binding.handlePopRoute();
      await pumpUntil(
        tester,
        () => has('settings-page'),
        timeout: const Duration(seconds: 10),
        failMessage: 'Back from pairing did not return to Settings',
      );
      await tester.pump(const Duration(milliseconds: 200));

      // 17. Settings -> Remap controls (open, navigate, capture a key, restore).
      await pumpUntil(
        tester,
        () => has('settings-controls-tile'),
        failMessage: 'settings rows missing after pairing',
      );
      await moveFocusTo(tester, const Key('settings-controls-tile'));
      await probe.begin('controls_mapping_open');
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('controls-mapping-page') && hasPrefix('remap-button-'),
        failMessage: 'controls mapping page did not open',
      );
      await probe.end();
      await probe.begin('controls_mapping_navigate');
      for (var i = 0; i < 4; i++) {
        await tapKey(tester, LogicalKeyboardKey.arrowDown, settleMs: 70);
      }
      await tapKey(tester, LogicalKeyboardKey.arrowUp);
      await probe.end();
      await probe.begin('controls_capture');
      await pumpUntil(
        tester,
        () => focusIsInsideAnyPrefix('remap-button-'),
        failMessage: 'no remap button focused',
      );
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('capturing-label'),
        failMessage: 'capture mode did not start',
      );
      await tapKey(tester, LogicalKeyboardKey.keyA);
      await pumpUntil(
        tester,
        () => !has('capturing-label'),
        failMessage: 'capture mode did not finish',
      );
      await probe.end();
      await tapKey(tester, LogicalKeyboardKey.escape);
      await pumpUntil(
        tester,
        () => has('settings-page'),
        failMessage: 'Back from controls did not return to Settings',
      );
      await tester.pump(const Duration(milliseconds: 150));

      // 18. Settings -> Offline cache (open, toggle, back).
      await moveFocusUpTo(tester, const Key('settings-offline-tile'));
      await probe.begin('offline_cache_open');
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('offline-cache-page') && has('offline-exhausted-tile'),
        failMessage: 'offline cache page did not open',
      );
      await probe.end();
      await probe.begin('offline_cache_toggle');
      await tapKey(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 250));
      await probe.end();
      await backToSettings(tester, 'offline-cache-page');

      // 19. Settings -> Plugins (open and back; fixture has no plugin registry).
      await moveFocusUpTo(tester, const Key('settings-plugins-tile'));
      await probe.begin('plugins_open');
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('plugins-page'),
        failMessage: 'plugins page did not open',
      );
      await tester.pump(const Duration(milliseconds: 500));
      await probe.end();
      await backToSettings(tester, 'plugins-page');

      // 20. Settings -> System -> Diagnostics (open, navigate to bundle/recent
      // log action, back).
      await pumpUntil(
        tester,
        () => has('settings-system-tile'),
        failMessage: 'system tile missing',
      );
      await moveFocusTo(tester, const Key('settings-system-tile'));
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('settings-system-page') && has('settings-diagnostics-tile'),
        failMessage: 'System page did not open',
      );
      await probe.begin('settings_scroll');
      await moveFocusTo(
        tester,
        const Key('settings-diagnostics-tile'),
        max: 40,
      );
      await probe.end();
      await probe.begin('diagnostics_open');
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('diagnostics-page') && has('diagnostics-engine-tile'),
        timeout: const Duration(seconds: 20),
        failMessage: 'diagnostics page did not open',
      );
      await probe.end();
      await probe.begin('diagnostics_action');
      final actionKey = has('diagnostics-ring-tile')
          ? 'diagnostics-ring-tile'
          : 'diagnostics-bundle-tile';
      await moveFocusTo(tester, Key(actionKey), max: 8);
      await tapKey(tester, LogicalKeyboardKey.enter);
      if (actionKey == 'diagnostics-ring-tile') {
        await pumpUntil(
          tester,
          () => has('diagnostics-ring-dialog'),
          timeout: const Duration(seconds: 10),
          failMessage: 'recent log dialog did not open',
        );
        await tapKey(tester, LogicalKeyboardKey.escape);
        await pumpUntil(
          tester,
          () => !has('diagnostics-ring-dialog'),
          failMessage: 'Back did not close recent log',
        );
      } else {
        await tester.pump(const Duration(milliseconds: 800));
      }
      await probe.end();
      // Diagnostics -> System -> Settings root.
      await tester.binding.handlePopRoute();
      await pumpUntil(
        tester,
        () => !has('diagnostics-page') && has('settings-system-page'),
        failMessage: 'Back from diagnostics did not return to System',
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tapKey(tester, LogicalKeyboardKey.escape);
      await pumpUntil(
        tester,
        () => has('settings-page') && !has('settings-system-page'),
        failMessage: 'Back from System did not return to Settings',
      );
      await tester.pump(const Duration(milliseconds: 150));

      // 21. A real settings action: toggle Animations off and back on.
      await probe.begin('settings_toggle');
      await moveFocusUpTo(tester, const Key('settings-picture-tile'));
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () => has('settings-picture-page') && has('settings-animations-tile'),
        failMessage: 'Picture & overlays did not open',
      );
      await pumpUntil(
        tester,
        () => focusIsInside(const Key('settings-ui-scale-tile')),
        failMessage: 'Picture & overlays did not take focus',
      );
      await moveFocusTo(
        tester,
        const Key('settings-animations-tile'),
        max: 40,
      );
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () =>
            tester
                .widget<Text>(
                  find.byKey(const Key('settings-animations-value')),
                )
                .data ==
            'Off',
        failMessage: 'Animations did not toggle off',
      );
      await tapKey(tester, LogicalKeyboardKey.enter);
      await pumpUntil(
        tester,
        () =>
            tester
                .widget<Text>(
                  find.byKey(const Key('settings-animations-value')),
                )
                .data ==
            'On',
        failMessage: 'Animations did not toggle back on',
      );
      await probe.end();
      await tapKey(tester, LogicalKeyboardKey.escape);
      await pumpUntil(
        tester,
        () => has('settings-page') && !has('settings-picture-page'),
        failMessage: 'Back from Picture & overlays did not return to Settings',
      );
      await tester.pump(const Duration(milliseconds: 150));

      // 22. Back from Settings to the mosaic, then the exit dialog (Cancel).
      await probe.begin('settings_close');
      await perfPressKey(tester, LogicalKeyboardKey.escape);
      await pumpUntil(
        tester,
        () => has('mosaic-page') && hasPrefix('mosaic-tile-'),
        failMessage: 'Back from Settings did not return to the mosaic',
      );
      await probe.end();
      await probe.begin('exit_dialog');
      await perfPressKey(tester, LogicalKeyboardKey.escape);
      if (Platforms.current.appExit != null) {
        await pumpUntil(
          tester,
          () => has('exit-dialog'),
          timeout: const Duration(seconds: 5),
          failMessage: 'Back on the mosaic did not open the exit dialog',
        );
        await perfPressKey(tester, LogicalKeyboardKey.escape);
        await pumpUntil(
          tester,
          () => !has('exit-dialog'),
          timeout: const Duration(seconds: 5),
          failMessage: 'Back did not cancel the exit dialog',
        );
      } else {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await probe.end();

      probe.extra['journey'] = {
        'channels': channelNumbers.length,
        'items_per_channel': itemsPerChannel,
        'item_minutes': itemMs ~/ 60000,
        'video_seconds': 60,
        'boot_marks_ms': {for (final m in BootTrace.marks) m.$1: m.$2},
      };
      probe.report();
    });
  });
}

bool focusIsInsideAnyPrefix(String prefix) {
  final primary = FocusManager.instance.primaryFocus;
  final ctx = primary?.context;
  if (ctx == null || primary is FocusScopeNode) return false;
  var found = false;
  void visit(Element e) {
    final k = e.widget.key;
    if (!found && k is ValueKey<String> && k.value.startsWith(prefix)) {
      found = true;
    }
  }

  if (ctx is Element) visit(ctx);
  ctx.visitAncestorElements((e) {
    visit(e);
    return true;
  });
  return found;
}

Future<void> moveFocusTo(WidgetTester tester, Key key, {int max = 32}) async {
  for (var i = 0; i <= max; i++) {
    if (focusIsInside(key)) return;
    await perfPressKey(tester, LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 70));
  }
  if (!focusIsInside(key)) {
    fail('moveFocusTo: did not reach $key within $max Down presses');
  }
}

Future<void> moveFocusUpTo(WidgetTester tester, Key key, {int max = 32}) async {
  for (var i = 0; i <= max; i++) {
    if (focusIsInside(key)) return;
    await perfPressKey(tester, LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 70));
  }
  if (!focusIsInside(key)) {
    fail('moveFocusUpTo: did not reach $key within $max Up presses');
  }
}
