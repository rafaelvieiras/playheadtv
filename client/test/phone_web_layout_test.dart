import 'package:client/phone/phone_player_osd.dart';
import 'package:client/ui/form_factor.dart';
import 'package:client/ui/phone_theme.dart';
import 'package:flutter/material.dart';
import 'package:client/ui/phone_layout.dart';
import 'package:flutter_test/flutter_test.dart';

PhoneGeometry geo(Size size, {EdgeInsets safe = EdgeInsets.zero, double scale = 0.93}) =>
    PhoneGeometry.of(screen: size, safe: safe, uiScale: scale);

void main() {
  test('portrait: the picture is 16:9 inside the padded column and clears the bars', () {
    final g = geo(const Size(390, 844));
    expect(g.contentLeft, 0);
    expect(g.contentWidth, 390);
    expect(g.videoRect.left, g.horizontalPadding);
    expect(g.videoRect.width, closeTo(390 - 2 * g.horizontalPadding, 0.01));
    expect(g.videoRect.height / g.videoRect.width, closeTo(9 / 16, 0.0001));
    expect(g.videoRect.top, greaterThan(g.topBarHeight));
    expect(g.homeVideoPlaceholderHeight, closeTo(g.videoRect.bottom - g.topBarHeight, 0.01));
    expect(g.actionsTop - g.videoRect.bottom,
        closeTo(g.transportGap * 2 + g.transportHeight, 0.01));
    expect(g.actionsTop + 56 + g.tabBarHeight, lessThan(g.contentHeight));
  });

  test('a cutout shifts the column down and centres it within the safe area', () {
    final g = geo(const Size(430, 932), safe: const EdgeInsets.only(top: 47, bottom: 34));
    expect(g.contentTop, 47);
    expect(g.videoRect.top, greaterThan(47 + g.topBarHeight));
    expect(g.tabBarHeight, greaterThan(34));
    expect(g.contentLeft + g.contentWidth / 2, closeTo(215, 0.01));
  });

  test('wide viewport: the column is capped and centred', () {
    final g = geo(const Size(900, 800));
    expect(g.contentWidth, lessThanOrEqualTo(PhoneGeometry.maxContentWidth));
    expect(g.contentLeft + g.contentWidth / 2, closeTo(450, 0.01));
    expect(g.videoRect.left, greaterThanOrEqualTo(g.contentLeft));
    expect(g.videoRect.right, lessThanOrEqualTo(g.contentLeft + g.contentWidth));
  });

  test('landscape phone: the picture shrinks so the action row and tabs fit', () {
    final g = geo(const Size(780, 360), scale: 0.857);
    expect(g.contentWidth, lessThan(400));
    expect(g.videoRect.bottom, lessThan(g.actionsTop));
    expect(g.actionsTop + 48 + g.tabBarHeight, lessThanOrEqualTo(g.contentHeight + 0.01),
        reason: 'actions ${g.actionsTop} + tabs ${g.tabBarHeight} must fit ${g.contentHeight}');
    expect(g.videoRect.height / g.videoRect.width, closeTo(9 / 16, 0.0001));
  });

  testWidgets('phone UI is selected by form factor without a web check', (tester) async {
    for (final factor in ClientFormFactor.values) {
      var selected = false;
      await tester.pumpWidget(
        ClientFormFactorHost(
          child: Builder(
            builder: (context) {
              selected = isPhoneUi(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      ClientFormFactorState.notifier.value = factor;
      await tester.pump();
      expect(selected, factor == ClientFormFactor.phone, reason: '$factor');
    }
    ClientFormFactorState.notifier.value = ClientFormFactor.tv;
  });

  test('quality label names the frame, not the letterbox height', () {
    expect(phoneQualityLabelFor(width: 1920, height: 816), 'HD · 1080p');
    expect(phoneQualityLabelFor(width: 1280, height: 720), 'HD · 720p');
    expect(phoneQualityLabelFor(width: 3840, height: 1600), '4K');
    expect(phoneQualityLabelFor(width: 640, height: 480), '640p');
    expect(phoneQualityLabelFor(width: 0, height: 0), isNull);
  });
}
