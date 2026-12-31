// Standalone television Guide tab: the same EpgOverlay the player opens over
// the picture, with the redesign's top bar and no video behind it.
import 'package:flutter/material.dart';

import 'package:flutter/services.dart';

import '../cache/offline_runtime.dart';
import '../input/input_action.dart';
import '../playhead_api.dart';
import '../plugin/channel_filter.dart';
import '../tv/tv_nav.dart';
import '../tv/tv_theme.dart';
import '../ui/app_routes.dart';
import '../widgets/epg_overlay.dart';
import '../main.dart' show ChannelPlayerPage;

class TvGuidePage extends StatefulWidget {
  const TvGuidePage({super.key, this.currentChannelId});
  final String? currentChannelId;

  @override
  State<TvGuidePage> createState() => _TvGuidePageState();
}

class _TvGuidePageState extends State<TvGuidePage> {
  bool _loading = true;
  String? _error;
  OfflineRuntime? _runtime;
  KeyBindingsService? _keyBindings;
  List<PlayheadChannel> _channels = const [];
  String? _currentId;
  final GlobalKey<EpgOverlayState> _epgKey = GlobalKey<EpgOverlayState>();
  final FocusNode _pageFocus = FocusNode(debugLabel: 'tv-guide');

  @override
  void dispose() {
    _pageFocus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final action = _keyBindings?.resolve(event.logicalKey);
    if (action == InputAction.back) {
      if (event is KeyDownEvent) Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    if (action == InputAction.select) {
      _epgKey.currentState?.handleSelectKeyEvent(event);
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _epgKey.currentState?.moveRow(1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _epgKey.currentState?.moveRow(-1);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _epgKey.currentState?.moveColumn(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _epgKey.currentState?.moveColumn(1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final runtime = await OfflineRuntime.ensure();
      await runtime.refreshAvailability();
      final playable = playableChannels(runtime.cache.channels(), runtime.availability);
      if (!mounted) return;
      setState(() {
        _runtime = runtime;
        _keyBindings = KeyBindingsService(runtime.settings);
        _channels = playable.visible;
        _currentId = widget.currentChannelId ??
            (_channels.isEmpty ? null : _channels.first.id);
        _loading = false;
        _error = _channels.isEmpty ? 'No channels available.' : null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pageFocus.requestFocus();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Failed to load the guide: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final runtime = _runtime;
    return Scaffold(
      key: const Key('tv-guide-page'),
      backgroundColor: TvColors.bg,
      body: Focus(
        focusNode: _pageFocus,
        autofocus: true,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned.fill(child: TvBackdrop()),
          SafeArea(
            child: Column(
              children: [
                TvTopBar(
                  active: TvTab.guide,
                  meta: _channels.isEmpty ? null : '${_channels.length} channels',
                  onSelect: (tab) => openTvTab(
                    context,
                    tab,
                    currentChannelId: _currentId,
                    active: TvTab.guide,
                  ),
                ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null || runtime == null || _currentId == null
                          ? Center(
                              child: Text(
                                _error ?? 'No channels available.',
                                style: const TextStyle(color: TvColors.muted),
                              ),
                            )
                          : KeyedSubtree(
                              key: const Key('epg-overlay'),
                              child: EpgOverlay(
                                key: _epgKey,
                                channels: _channels,
                                cache: runtime.cache,
                                currentChannelId: _currentId!,
                                onSelectLiveChannel: (channelId) {
                                  Navigator.of(context).pushReplacement(
                                    playheadRoute(
                                      builder: (_) => ChannelPlayerPage(initialChannelId: channelId),
                                    ),
                                  );
                                },
                                onClose: () => Navigator.of(context).maybePop(),
                              ),
                            ),
                ),
                if (!_loading && _error == null)
                  const TvHintBar(items: [
                    ('OK', 'Watch live'),
                    ('D-pad', 'Browse guide'),
                    ('Back', 'Close guide'),
                  ]),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}
