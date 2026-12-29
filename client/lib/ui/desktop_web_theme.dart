// Desktop web visual tokens and theme. The palette is the same ink/ice-blue
// language the variant E phone layout uses; the desktop adaptation adds the
// app-shell surfaces (cards, input fields, cards for ListTiles) and keeps CSS
// pixels as its design unit (autoUiScale returns 1.0 for desktopWeb).
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'phone_theme.dart';

/// Tokens shared with the phone layout, named for the admin brand they come
/// from. Values are aliases so there is one source of truth.
abstract final class AdminColors {
  static const Color bg = PhoneColors.bg;
  static const Color surface = PhoneColors.surface;
  static const Color surface2 = PhoneColors.surface2;
  static const Color surface3 = PhoneColors.surface3;
  static const Color line = PhoneColors.line;
  static const Color lineStrong = PhoneColors.lineStrong;
  static const Color text = PhoneColors.text;
  static const Color muted = PhoneColors.muted;
  static const Color accent = PhoneColors.accent;
  static const Color accentStrong = PhoneColors.accentStrong;
  static const Color primary = PhoneColors.primary;
  static const Color onPrimary = PhoneColors.onPrimary;
  static const Color danger = PhoneColors.danger;
  static const Color livePillBg = PhoneColors.livePillBg;
  static const Color livePillLine = PhoneColors.livePillLine;
  static const Color liveText = PhoneColors.liveText;
  static const Color warn = PhoneColors.warn;
  static const Color warnPillBg = PhoneColors.warnPillBg;
  static const Color warnPillLine = PhoneColors.warnPillLine;
  static const Color warnText = PhoneColors.warnText;

  // Desktop-only surfaces/states.
  static const Color navBg = Color(0xF2050B14);
  static const Color pillBg = Color(0x0F9FD0E6);
  static const Color hoverSurface = surface2;
  static const Color hoverLine = lineStrong;
  static const Color focus = accent;
  static const Color scrim = Color(0xF203080F);
}

double desktopFont(double base, double scale, {double min = 11}) =>
    math.max(min, base * scale);

ThemeData buildDesktopWebTheme() {
  const scheme = ColorScheme.dark(
    primary: AdminColors.accent,
    onPrimary: AdminColors.onPrimary,
    secondary: AdminColors.primary,
    onSecondary: AdminColors.onPrimary,
    error: AdminColors.danger,
    onError: AdminColors.onPrimary,
    surface: AdminColors.surface,
    onSurface: AdminColors.text,
    outline: AdminColors.line,
  );
  const body = TextStyle(
    fontFamily: 'Geist',
    color: AdminColors.text,
    fontSize: 13,
    height: 1.3,
  );
  return ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'Geist',
    textTheme: const TextTheme(
      bodyLarge: body,
      bodyMedium: body,
      bodySmall: TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.muted,
        fontSize: 12,
        height: 1.3,
      ),
      titleMedium: TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.text,
        fontSize: 16,
        fontWeight: FontWeight.w700,
      ),
      titleLarge: TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.text,
        fontSize: 20,
        fontWeight: FontWeight.w800,
      ),
      labelLarge: TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.text,
        fontSize: 12,
        fontWeight: FontWeight.w700,
      ),
    ),
    scaffoldBackgroundColor: AdminColors.bg,
    canvasColor: AdminColors.bg,
    dividerColor: AdminColors.line,
    focusColor: AdminColors.accent.withValues(alpha: 0.20),
    hoverColor: const Color(0x0AFFFFFF),
    appBarTheme: const AppBarTheme(
      backgroundColor: AdminColors.bg,
      foregroundColor: AdminColors.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    listTileTheme: ListTileThemeData(
      tileColor: AdminColors.surface,
      selectedTileColor: AdminColors.surface2,
      iconColor: AdminColors.accent,
      textColor: AdminColors.text,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AdminColors.line),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      titleTextStyle: const TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.text,
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
      ),
      subtitleTextStyle: const TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.muted,
        fontSize: 11.5,
      ),
      horizontalTitleGap: 12,
      minLeadingWidth: 28,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AdminColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AdminColors.line),
      ),
      titleTextStyle: const TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.text,
        fontSize: 18,
        fontWeight: FontWeight.w800,
      ),
      contentTextStyle: const TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.text,
        fontSize: 13,
        height: 1.35,
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AdminColors.surface2,
      contentTextStyle: TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.text,
        fontSize: 12.5,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AdminColors.surface,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AdminColors.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AdminColors.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AdminColors.accent, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AdminColors.danger),
      ),
      labelStyle: const TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.muted,
        fontSize: 12,
      ),
      hintStyle: const TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.muted,
        fontSize: 12,
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AdminColors.surface2,
      selectedColor: AdminColors.surface3,
      disabledColor: AdminColors.surface,
      side: const BorderSide(color: AdminColors.lineStrong),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      labelStyle: const TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.text,
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
      ),
      secondaryLabelStyle: const TextStyle(
        fontFamily: 'Geist',
        color: AdminColors.text,
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? AdminColors.surface2
              : states.contains(WidgetState.hovered)
              ? const Color(0xFFE8F1F5)
              : states.contains(WidgetState.pressed)
              ? const Color(0xFFC9DCE6)
              : AdminColors.primary,
        ),
        foregroundColor: const WidgetStatePropertyAll(AdminColors.onPrimary),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(
            fontFamily: 'Geist',
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        minimumSize: const WidgetStatePropertyAll(Size(44, 36)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        foregroundColor: const WidgetStatePropertyAll(AdminColors.accent),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(
            fontFamily: 'Geist',
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: const WidgetStatePropertyAll(AdminColors.text),
        overlayColor: WidgetStatePropertyAll(
          AdminColors.accent.withValues(alpha: 0.14),
        ),
        minimumSize: const WidgetStatePropertyAll(Size(36, 36)),
      ),
    ),
  );
}
