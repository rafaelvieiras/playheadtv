// The phone visual language, taken from the admin UI: ink background,
// ice-blue accent, Geist type and the CRT ring backdrop. It applies to the
// handheld (phone) form factor on the web and on native mobile; the television
// and desktop layouts keep the theme they had.
import 'package:flutter/material.dart';

import 'form_factor.dart';

abstract final class PhoneColors {
  static const Color bg = Color(0xFF03080F);
  static const Color surface = Color(0xFF0A1421);
  static const Color surface2 = Color(0xFF14202F);
  static const Color surface3 = Color(0xFF101C2B);
  static const Color line = Color(0xFF1C2B3D);
  static const Color lineStrong = Color(0xFF24374D);
  static const Color text = Color(0xFFEEF1F3);
  static const Color muted = Color(0xFF90A4B8);
  static const Color accent = Color(0xFF9FD0E6);
  static const Color accentStrong = Color(0xFF6FA9C4);
  static const Color primary = Color(0xFFD9E8EF);
  static const Color onPrimary = Color(0xFF050B14);
  static const Color danger = Color(0xFFFF5B52);
  static const Color livePillBg = Color(0x26FF5B52);
  static const Color livePillLine = Color(0x57FF5B52);
  static const Color liveText = Color(0xFFFF9B95);
  static const Color warn = Color(0xFFFFB454);
  static const Color warnPillBg = Color(0x26FFB454);
  static const Color warnPillLine = Color(0x57FFB454);
  static const Color warnText = Color(0xFFFFD08A);
}

/// True for the handheld layout on every target (browser and native mobile).
/// The form factor itself is resolved once at boot in `ui/form_factor.dart`.
bool isPhoneUi(BuildContext context) => context.isPhone;

/// Theme used below the Navigator when [isPhoneUi] is true.
ThemeData buildPhoneTheme() {
  const scheme = ColorScheme.dark(
    primary: PhoneColors.accent,
    onPrimary: PhoneColors.onPrimary,
    secondary: PhoneColors.primary,
    onSecondary: PhoneColors.onPrimary,
    error: PhoneColors.danger,
    onError: PhoneColors.onPrimary,
    surface: PhoneColors.surface,
    onSurface: PhoneColors.text,
    outline: PhoneColors.line,
  );
  return ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'Geist',
    scaffoldBackgroundColor: PhoneColors.bg,
    canvasColor: PhoneColors.bg,
    dividerColor: PhoneColors.line,
    appBarTheme: const AppBarTheme(
      backgroundColor: PhoneColors.bg,
      foregroundColor: PhoneColors.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: PhoneColors.accent,
      textColor: PhoneColors.text,
      subtitleTextStyle: TextStyle(
        fontFamily: 'Geist',
        color: PhoneColors.muted,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: PhoneColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: PhoneColors.line),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: PhoneColors.surface2,
      contentTextStyle: TextStyle(color: PhoneColors.text),
    ),
  );
}
