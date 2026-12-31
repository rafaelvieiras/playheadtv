// Television Channels tab: every live channel as a 5x3 grid of focusable cards,
// one page at a time (15 per page). Refined to the Variant C layout.
import 'package:flutter/material.dart';

import '../cache/offline_runtime.dart';
import '../main.dart' show ChannelPlayerPage;
import '../playhead_api.dart';
import '../plugin/channel_filter.dart';
import '../tv/tv_nav.dart';
import '../tv/tv_theme.dart';
import '../ui/app_routes.dart';
import '../ui/ui_scale.dart';
import '../widgets/channel_logo.dart';

class TvChannelsPage extends StatefulWidget {
  const TvChannelsPage({super.key, this.currentChannelId});
  final String? currentChannelId;

  @override
  State<TvChannelsPage> createState() => _TvChannelsPageState();
}

class _TvChannelsPageState extends State<TvChannelsPage> {
  static const int _pageSize = 15;
  bool _loading = true;
  String? _error;
  OfflineRuntime? _runtime;
  List<PlayheadChannel> _channels = const [];
  int _page = 0;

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
      final channels = [...playable.visible]..sort((a, b) => a.number.compareTo(b.number));
      setState(() {
        _runtime = runtime;
        _channels = channels;
        _loading = false;
        _error = channels.isEmpty ? 'No channels available.' : null;
        final index = channels.indexWhere((c) => c.id == widget.currentChannelId);
        _page = index < 0 ? 0 : index ~/ _pageSize;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Failed to load channels: $e';
      });
    }
  }

  String? _nowTitle(String channelId) {
    final runtime = _runtime;
    if (runtime == null) return null;
    final now = DateTime.now().toUtc();
    final entries = runtime.cache.entriesInRange(channelId, now, now.add(const Duration(minutes: 1)));
    if (entries.isEmpty) return null;
    return entries.first.displayTitle;
  }

  void _watch(PlayheadChannel channel) {
    Navigator.of(context).pushReplacement(
      playheadRoute(builder: (_) => ChannelPlayerPage(initialChannelId: channel.id)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = _channels.isEmpty ? 1 : ((_channels.length + _pageSize - 1) ~/ _pageSize);
    final currentPage = _page.clamp(0, pages - 1);
    final start = currentPage * _pageSize;
    final end = (start + _pageSize).clamp(0, _channels.length);
    final visible = _channels.sublist(start, end);
    final currentIndex = _channels.indexWhere((c) => c.id == widget.currentChannelId);
    final currentId = currentIndex >= 0 ? _channels[currentIndex].id : null;
    return Scaffold(
      key: const Key('tv-channels-page'),
      backgroundColor: TvColors.bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned.fill(child: TvBackdrop()),
          SafeArea(
            child: Column(
              children: [
                TvTopBar(
                  active: TvTab.channels,
                  meta: _channels.isEmpty ? null : '${_channels.length} channels',
                  onSelect: (tab) => openTvTab(
                    context,
                    tab,
                    currentChannelId: currentId,
                    active: TvTab.channels,
                  ),
                ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null
                          ? Center(child: Text(_error!, style: const TextStyle(color: TvColors.muted)))
                          : Padding(
                              padding: EdgeInsets.fromLTRB(
                                context.ui(64), context.ui(34), context.ui(64), 0),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Channels',
                                              style: TextStyle(
                                                color: TvColors.text,
                                                fontSize: context.ui(42),
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                            SizedBox(height: context.ui(6)),
                                            Text(
                                              pages == 1
                                                  ? 'All ${_channels.length} live channels.'
                                                  : 'Page ${currentPage + 1} of $pages',
                                              style: TextStyle(color: TvColors.muted, fontSize: context.ui(18)),
                                            ),
                                          ],
                                        ),
                                      ),
                                      TvChip(
                                        _channels.isEmpty
                                            ? '0 live'
                                            : '${start + 1}\u2013$end of ${_channels.length}',
                                        accent: true,
                                      ),
                                    ],
                                  ),
                                  SizedBox(height: context.ui(22)),
                                  Expanded(
                                    child: GridView.builder(
                                      key: const Key('tv-channels-grid'),
                                      itemCount: visible.length,
                                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: 5,
                                        mainAxisSpacing: context.ui(14),
                                        crossAxisSpacing: context.ui(14),
                                        childAspectRatio: 1.18,
                                      ),
                                      itemBuilder: (context, index) {
                                        final channel = visible[index];
                                        final logo = channelLogoUrl(channel);
                                        final title = _nowTitle(channel.id);
                                        final isPlaying = channel.id == currentId;
                                        return TvFocusable(
                                          key: Key('tv-channel-tile-${channel.id}'),
                                          onActivate: () => _watch(channel),
                                          radius: 14,
                                          gradient: const LinearGradient(
                                            begin: Alignment.topLeft,
                                            end: Alignment.bottomRight,
                                            colors: [Color(0xFF14283D), Color(0xFF07121F)],
                                          ),
                                          border: Border.all(
                                            color: isPlaying ? TvColors.accent : TvColors.lineStrong,
                                            width: context.ui(isPlaying ? 2 : 1.5),
                                          ),
                                          child: Padding(
                                            padding: EdgeInsets.all(context.ui(16)),
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Text(
                                                      'CH ${channel.number}',
                                                      style: TextStyle(
                                                        color: TvColors.muted,
                                                        fontSize: context.ui(15),
                                                        fontWeight: FontWeight.w600,
                                                      ),
                                                    ),
                                                    const Spacer(),
                                                    if (isPlaying) const TvLivePill(label: 'Watching'),
                                                  ],
                                                ),
                                                Expanded(
                                                  child: Center(
                                                    child: TvChannelMark(
                                                      logoUrl: logo,
                                                      name: channel.name,
                                                      number: channel.number,
                                                      height: context.ui(60),
                                                      width: context.ui(150),
                                                      fallbackFontSize: 30,
                                                    ),
                                                  ),
                                                ),
                                                Text(
                                                  title ?? channel.name,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(color: TvColors.text, fontSize: context.ui(16)),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                ),
                if (!_loading && _error == null)
                  const TvHintBar(items: [
                    ('OK', 'Watch channel'),
                    ('D-pad', 'Browse channels'),
                    ('Back', 'Close'),
                  ]),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
