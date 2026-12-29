import 'dart:math' as math;

import 'package:client/ui/desktop_web_theme.dart';
import 'package:client/ui/phone_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  test('admin tokens alias the phone palette values', () {
    expect(AdminColors.bg, PhoneColors.bg);
    expect(AdminColors.surface, PhoneColors.surface);
    expect(AdminColors.line, PhoneColors.line);
    expect(AdminColors.text, PhoneColors.text);
    expect(AdminColors.muted, PhoneColors.muted);
    expect(AdminColors.accent, PhoneColors.accent);
    expect(AdminColors.primary, PhoneColors.primary);
    expect(AdminColors.danger, PhoneColors.danger);
    expect(AdminColors.warn, PhoneColors.warn);
  });

  test('desktop theme uses Geist, ink surfaces and card ListTiles', () {
    final theme = buildDesktopWebTheme();
    expect(theme.brightness, Brightness.dark);
    expect(theme.colorScheme.primary, AdminColors.accent);
    expect(theme.colorScheme.surface, AdminColors.surface);
    expect(theme.scaffoldBackgroundColor, AdminColors.bg);
    expect(theme.textTheme.bodyMedium?.fontFamily, 'Geist');
    expect(theme.textTheme.bodyMedium?.color, AdminColors.text);
    expect(theme.textTheme.titleLarge?.fontWeight, FontWeight.w800);
    expect(theme.listTileTheme.tileColor, AdminColors.surface);
    final shape = theme.listTileTheme.shape as RoundedRectangleBorder?;
    expect(shape?.borderRadius, BorderRadius.circular(12));
    expect(shape?.side.color, AdminColors.line);
    expect(theme.dialogTheme.backgroundColor, AdminColors.surface);
    expect(theme.inputDecorationTheme.focusedBorder?.borderSide.color, AdminColors.accent);
    expect(theme.chipTheme.backgroundColor, AdminColors.surface2);
    expect(theme.filledButtonTheme.style?.backgroundColor?.resolve({}), AdminColors.primary);
  });

  test('text and accent tokens meet contrast on the ink surfaces', () {
    expect(_contrast(AdminColors.text, AdminColors.surface), greaterThan(7));
    expect(_contrast(AdminColors.muted, AdminColors.surface), greaterThan(4.5));
    expect(_contrast(AdminColors.accent, AdminColors.surface), greaterThan(4.5));
    expect(_contrast(AdminColors.onPrimary, AdminColors.primary), greaterThan(7));
    expect(_contrast(AdminColors.text, AdminColors.bg), greaterThan(7));
  });
}
