import 'package:client/pages/settings_page.dart';
import 'package:client/services/animation_settings.dart';
import 'package:client/services/settings_service.dart';
import 'package:client/ui/ui_scale.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiScaleOverride.notifier.value = null;
  });

  testWidgets('Select on "Interface size" cycles the choice, saves it and applies it', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => UiScaleHost(child: child!),
      home: const SettingsPage(),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-picture-tile')));
    await tester.pumpAndSettle();

    String value() => tester.widget<Text>(find.byKey(const Key('settings-ui-scale-value'))).data!;
    expect(value(), 'Automatic');

    await tester.tap(find.byKey(const Key('settings-ui-scale-tile')));
    await tester.pumpAndSettle();
    expect(value(), '85%');
    expect(UiScaleOverride.notifier.value, 0.85);
    expect((await SettingsService.create()).uiScaleOverride, 0.85);

    // The factor in force follows the choice: 85% of what 1080p asks for (1.0).
    final context = tester.element(find.byKey(const Key('settings-picture-page')));
    expect(UiScale.of(context), closeTo(0.85, 1e-9));

    for (var i = 0; i < uiScaleSteps.length; i++) {
      await tester.tap(find.byKey(const Key('settings-ui-scale-tile')));
      await tester.pumpAndSettle();
    }
    expect(value(), 'Automatic');
    expect(UiScaleOverride.notifier.value, isNull);
    expect((await SettingsService.create()).uiScaleOverride, isNull);
  });

  testWidgets('reachable with the six buttons: Down to the row, Select', (tester) async {
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => UiScaleHost(child: child!),
      home: const SettingsPage(),
    ));
    await tester.pumpAndSettle();
    // The Interface size row lives in Picture & overlays; open it with the
    // six-button navigation (Down to the TvFocusable card, Select).
    Key? focusedTile() {
      Key? found;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
        final k = e.widget.key;
        if (k is ValueKey<String> &&
            k.value.startsWith('settings-') &&
            k.value.endsWith('-tile')) {
          found = k;
          return false;
        }
        return true;
      });
      return found;
    }

    for (var i = 0; i < 8; i++) {
      if (focusedTile() == const Key('settings-picture-tile')) break;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    expect(focusedTile(), const Key('settings-picture-tile'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings-picture-page')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const Key('settings-ui-scale-value'))).data, '85%');
  });

  // The two animation switches, and the order between them: the master one wins.
  testWidgets('the animation switches save, apply at once and the master wins', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    addTearDown(() {
      AnimationSettings.allAllowed.value = true;
      AnimationSettings.guideScroll.value = true;
    });
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => UiScaleHost(child: child!),
      home: const SettingsPage(),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-picture-tile')));
    await tester.pumpAndSettle();

    String value(String key) => tester.widget<Text>(find.byKey(Key('settings-$key-value'))).data!;
    expect(value('animations'), 'On');
    expect(value('guide-scroll'), 'On');

    await tester.tap(find.byKey(const Key('settings-guide-scroll-tile')));
    await tester.pumpAndSettle();
    expect(value('guide-scroll'), 'Off');
    expect(AnimationSettings.allAllowed.value, isTrue, reason: 'the master switch was not touched');
    expect(AnimationSettings.guideScrollAllowed, isFalse,
        reason: 'the fine switch alone stops the guide glide');
    expect((await SettingsService.create()).guideScrollAnimation, isFalse);

    // The master switch off turns everything off, and the fine switch cannot
    // bring it back: the tile says so and stops taking input.
    await tester.tap(find.byKey(const Key('settings-animations-tile')));
    await tester.pumpAndSettle();
    expect(value('animations'), 'Off');
    expect(value('guide-scroll'), 'Off (animations are off)');
    expect(AnimationSettings.allAllowed.value, isFalse);
    expect((await SettingsService.create()).animationsAllowed, isFalse);
    expect(AnimationSettings.guideScrollAllowed, isFalse);
    expect(tester.widget<ListTile>(find.byKey(const Key('settings-guide-scroll-tile'))).onTap, isNull);

    // And back: the fine choice was remembered rather than rewritten.
    await tester.tap(find.byKey(const Key('settings-animations-tile')));
    await tester.pumpAndSettle();
    expect(value('animations'), 'On');
    expect(value('guide-scroll'), 'Off');
  });
}
