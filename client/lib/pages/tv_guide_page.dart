// Standalone television Guide tab: the same EpgOverlay the player opens over
// the picture, with the redesign's top bar and no video behind it.
import 'package:flutter/material.dart';

import '../cache/offline_runtime.dart';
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
  List<PlayheadChannel> _channels = const [];
  String? _currentId;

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
        _channels = playable.visible;
        _currentId = widget.currentChannelId ??
            (_channels.isEmpty ? null : _channels.first.id);
        _loading = false;
        _error = _channels.isEmpty ? 'No channels available.' : null;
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
      body: Stack(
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
                          : EpgOverlay(
                              key: const Key('epg-overlay'),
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
    );
  }
}
