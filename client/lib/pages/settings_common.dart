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
import '../ui/ui_scale.dart';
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
