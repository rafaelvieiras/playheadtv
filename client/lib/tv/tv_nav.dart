// Tab navigation for the television shell. Home is the root; Guide, Channels
// and Settings are pushed from it, and switching between them replaces the
// current tab so Back still returns to Home.
import 'package:flutter/material.dart';

import '../pages/mosaic_page.dart';
import '../pages/settings_page.dart';
import '../pages/tv_channels_page.dart';
import '../pages/tv_guide_page.dart';
import '../ui/app_routes.dart';
import 'tv_theme.dart';

void openTvTab(
  BuildContext context,
  TvTab tab, {
  String? currentChannelId,
  TvTab? active,
  bool replace = true,
}) {
  if (tab == active) return;
  if (tab == TvTab.home) {
    Navigator.of(context).pushAndRemoveUntil(
      playheadRoute(builder: (_) => const MosaicPage()),
      (route) => false,
    );
    return;
  }
  final target = switch (tab) {
    TvTab.guide => TvGuidePage(currentChannelId: currentChannelId),
    TvTab.channels => TvChannelsPage(currentChannelId: currentChannelId),
    TvTab.settings => const SettingsPage(),
    TvTab.home => const MosaicPage(),
  };
  final route = playheadRoute(builder: (_) => target);
  if (replace) {
    Navigator.of(context).pushReplacement(route);
  } else {
    Navigator.of(context).push(route);
  }
}
