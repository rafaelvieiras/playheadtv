// Shared chrome for the Settings root and its subpages.
//
// Every Settings page is a UiScaled Scaffold with a single scrollable column:
// the rows are plain ListTiles, so Up/Down move focus and Select activates the
// focused row with the six-button remote model. Back (Esc by default) pops the
// page. The Focus wrapper only catches Back bubbling up from a row; it is never
// a traversal target itself.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../input/input_action.dart';
import '../services/settings_service.dart';
import '../desktop_web/desktop_web_components.dart';
import '../tv/tv_theme.dart';
import '../ui/desktop_web_theme.dart';
import '../ui/form_factor.dart';
import '../ui/ui_scale.dart';
import '../widgets/app_icons.dart';
import '../widgets/focus_reveal.dart';

/// The small uppercase label above a group of settings rows.
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        context.ui(16),
        context.ui(18),
        context.ui(16),
        context.ui(6),
      ),
      child: Semantics(
        header: true,
        child: Text(
          label.toUpperCase(),
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
          ),
        ),
      ),
    );
  }
}

/// The television chrome shared by the Settings subpages: the ink backdrop,
/// a back button with the page's stable key, the title with its stable key and
/// the page body below.
class TvSettingsSubpage extends StatelessWidget {
  const TvSettingsSubpage({
    super.key,
    required this.pageKey,
    required this.title,
    required this.body,
    this.actions = const [],
    this.showBack = true,
  });

  final String pageKey;
  final String title;
  final Widget body;
  final List<Widget> actions;
  final bool showBack;

  @override
  Widget build(BuildContext context) {
    final p = context.ui(1);
    return Scaffold(
      key: Key(pageKey),
      backgroundColor: TvColors.bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned.fill(child: TvBackdrop()),
          SafeArea(
            child: Theme(
              data: tvSettingsTheme(context),
              child: Column(
                children: [
                  Container(
                    padding: EdgeInsets.fromLTRB(
                      64 * p,
                      24 * p,
                      64 * p,
                      20 * p,
                    ),
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: TvColors.line)),
                    ),
                    child: Row(
                      children: [
                        if (showBack) ...[
                          Container(
                            decoration: BoxDecoration(
                              color: TvColors.surface2,
                              borderRadius: BorderRadius.circular(10 * p),
                              border: Border.all(color: TvColors.lineStrong),
                            ),
                            child: BackButton(
                              key: Key('$pageKey-back'),
                              color: TvColors.text,
                              style: IconButton.styleFrom(
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10 * p),
                                ),
                                minimumSize: Size(48 * p, 48 * p),
                              ),
                              onPressed: () => Navigator.of(context).maybePop(),
                            ),
                          ),
                          SizedBox(width: 18 * p),
                        ],
                        Expanded(
                          child: Text(
                            title,
                            key: Key('$pageKey-title'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: TvColors.text,
                              fontSize: 32 * p,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.8 * p,
                              height: 1.0,
                            ),
                          ),
                        ),
                        for (final action in actions) ...[
                          SizedBox(width: 12 * p),
                          action,
                        ],
                      ],
                    ),
                  ),
                  Expanded(child: body),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The television scrollable column for settings rows. All rows are built (no
/// lazy list) so D-pad focus traversal can reach every row, and [FocusReveal]
/// keeps the focused row inside the viewport when the window is small.
class TvSettingsListBody extends StatelessWidget {
  const TvSettingsListBody({
    super.key,
    required this.children,
    this.ordered = false,
  });

  final List<Widget> children;
  final bool ordered;

  @override
  Widget build(BuildContext context) {
    final p = context.ui(1);
    final rows = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final child in children)
          Padding(
            padding: EdgeInsets.only(bottom: 10 * p),
            child: child is ListTile || child is ValueListenableBuilder<dynamic>
                ? _TvSettingsRow(child: child)
                : child,
          ),
      ],
    );
    return FocusReveal(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(64 * p, 20 * p, 64 * p, 32 * p),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 1180 * p),
            child: ordered
                ? FocusTraversalGroup(
                    policy: OrderedTraversalPolicy(),
                    child: rows,
                  )
                : rows,
          ),
        ),
      ),
    );
  }
}

/// Paints the redesign's row card and focus ring around a plain ListTile so
/// subpages keep their rows, keys and values without rewriting their logic.
class _TvSettingsRow extends StatefulWidget {
  const _TvSettingsRow({required this.child});

  final Widget child;

  @override
  State<_TvSettingsRow> createState() => _TvSettingsRowState();
}

class _TvSettingsRowState extends State<_TvSettingsRow> {
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_handleFocusChange);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_handleFocusChange);
    super.dispose();
  }

  void _handleFocusChange() {
    final primary = FocusManager.instance.primaryFocus?.context;
    var inside = false;
    if (primary != null) {
      inside = primary == context;
      if (!inside) {
        primary.visitAncestorElements((element) {
          if (element == context) {
            inside = true;
            return false;
          }
          return true;
        });
      }
    }
    if (inside != _focused && mounted) {
      setState(() => _focused = inside);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: tvFocusDecoration(
        context,
        focused: _focused,
        color: const Color(0x9E101C2B),
        radius: 12,
        border: Border.all(
          color: _focused ? TvColors.focus : TvColors.line,
          width: context.ui(_focused ? 3 : 2),
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: widget.child,
      ),
    );
  }
}

/// Ink/ice Material theme for the Settings subpages on a television.
ThemeData tvSettingsTheme(BuildContext context) {
  final p = context.ui(1);
  final base = Theme.of(context);
  return ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: TvColors.bg,
    canvasColor: TvColors.surface,
    dividerColor: TvColors.line,
    colorScheme: const ColorScheme.dark(
      primary: TvColors.accent,
      onPrimary: TvColors.onPrimary,
      secondary: TvColors.accent,
      onSecondary: TvColors.onPrimary,
      surface: TvColors.surface,
      onSurface: TvColors.text,
      error: TvColors.danger,
      onError: TvColors.onPrimary,
      outline: TvColors.lineStrong,
    ),
    textTheme: base.textTheme.apply(
      bodyColor: TvColors.text,
      displayColor: TvColors.text,
    ),
    iconTheme: IconThemeData(color: TvColors.accent, size: 24 * p),
    listTileTheme: ListTileThemeData(
      iconColor: TvColors.accent,
      textColor: TvColors.text,
      titleTextStyle: TextStyle(
        color: TvColors.text,
        fontSize: 21 * p,
        fontWeight: FontWeight.w600,
      ),
      subtitleTextStyle: TextStyle(
        color: TvColors.muted,
        fontSize: 17 * p,
      ),
      contentPadding: EdgeInsets.symmetric(horizontal: 16 * p, vertical: 4 * p),
      minVerticalPadding: 12 * p,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12 * p)),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: TvColors.accent),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: TvColors.surface2,
        foregroundColor: TvColors.text,
        side: const BorderSide(color: TvColors.lineStrong),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10 * p)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: TvColors.text,
        side: const BorderSide(color: TvColors.lineStrong),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10 * p)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      labelStyle: TextStyle(color: TvColors.muted, fontSize: 18 * p),
      hintStyle: TextStyle(color: TvColors.muted, fontSize: 18 * p),
      enabledBorder: OutlineInputBorder(
        borderSide: const BorderSide(color: TvColors.lineStrong),
        borderRadius: BorderRadius.circular(10 * p),
      ),
      focusedBorder: OutlineInputBorder(
        borderSide: BorderSide(color: TvColors.focus, width: 2 * p),
        borderRadius: BorderRadius.circular(10 * p),
      ),
    ),
  );
}

/// The page frame shared by the Settings root and its subpages.
class SettingsScaffold extends StatelessWidget {
  const SettingsScaffold({
    super.key,
    required this.pageKey,
    required this.title,
    required this.children,
    this.keyBindings,
  });

  final String pageKey;
  final String title;
  final List<Widget> children;
  final KeyBindingsService? keyBindings;

  @override
  Widget build(BuildContext context) {
    if (context.formFactor == ClientFormFactor.tv) {
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              keyBindings?.resolve(event.logicalKey) == InputAction.back) {
            Navigator.of(context).maybePop();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: TvSettingsSubpage(
          pageKey: pageKey,
          title: title,
          body: TvSettingsListBody(children: children),
        ),
      );
    }
    if (context.isDesktopWeb) {
      final s = context.ui(1);
      return UiScaled(
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent &&
                keyBindings?.resolve(event.logicalKey) == InputAction.back) {
              Navigator.of(context).maybePop();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Scaffold(
            key: Key(pageKey),
            backgroundColor: AdminColors.bg,
            body: Stack(
              children: [
                const Positioned.fill(child: DesktopBackdrop()),
                Positioned.fill(
                  child: Column(
                    children: [
                      Container(
                        height: 56 * s,
                        padding: EdgeInsets.symmetric(horizontal: 16 * s),
                        decoration: const BoxDecoration(
                          color: AdminColors.bg,
                          border: Border(
                            bottom: BorderSide(color: AdminColors.line),
                          ),
                        ),
                        child: Row(
                          children: [
                            DesktopPressable(
                              key: Key('$pageKey-back'),
                              onTap: () => Navigator.of(context).maybePop(),
                              tooltip: 'Back',
                              semanticLabel: 'Back',
                              borderRadius: BorderRadius.circular(10 * s),
                              constraints: BoxConstraints(
                                minWidth: 36 * s,
                                minHeight: 36 * s,
                              ),
                              child: SizedBox(
                                width: 36 * s,
                                height: 36 * s,
                                child: Icon(
                                  AppIcons.chevronLeft,
                                  size: 18 * s,
                                  color: AdminColors.text,
                                ),
                              ),
                            ),
                            SizedBox(width: 10 * s),
                            Expanded(
                              child: Text(
                                title,
                                key: Key('$pageKey-title'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AdminColors.text,
                                  fontSize: 20 * s,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: 880 * s),
                            child: FocusReveal(
                              child: SingleChildScrollView(
                                padding: EdgeInsets.fromLTRB(
                                  24 * s,
                                  16 * s,
                                  24 * s,
                                  32 * s,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    for (final child in children)
                                      Padding(
                                        padding: EdgeInsets.only(bottom: 8 * s),
                                        child: child,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return UiScaled(
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              keyBindings?.resolve(event.logicalKey) == InputAction.back) {
            Navigator.of(context).maybePop();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          key: Key(pageKey),
          appBar: AppBar(
            title: Text(title),
            toolbarHeight: context.ui(kToolbarHeight),
          ),
          body: FocusReveal(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Loads the local settings store and the key bindings for a Settings page.
/// The page builds its rows once the future completes; a page opened from the
/// root is visible immediately and its rows appear in the next frame.
mixin SettingsPageState<T extends StatefulWidget> on State<T> {
  SettingsService? settings;
  KeyBindingsService? keyBindings;

  @override
  void initState() {
    super.initState();
    unawaited(loadSettings());
  }

  Future<void> loadSettings() async {
    final loaded = await SettingsService.create();
    if (!mounted) return;
    setState(() {
      settings = loaded;
      keyBindings = KeyBindingsService(loaded);
    });
    onSettingsLoaded();
  }

  /// Called after [settings] and [keyBindings] are installed, for pages that
  /// have a first-frame measurement or a timer to start.
  void onSettingsLoaded() {}

  /// Convenience for rows that only exist while the settings are loaded.
  bool get settingsReady => settings != null;
}
