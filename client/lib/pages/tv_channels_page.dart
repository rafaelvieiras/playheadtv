// Television Channels tab: every live channel as a 5x3 wall of focusable cards,
// one page at a time (15 per page). Variant C/B layout from
// design/android-tv-mockups: top bar, page header with an accessible pager and
// the channel cards (number, logo or initials, what is on air).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../cache/offline_runtime.dart';
import '../input/input_action.dart';
import '../main.dart' show ChannelPlayerPage;
import '../playhead_api.dart';
import '../plugin/channel_filter.dart';
import '../tv/tv_nav.dart';
import '../tv/tv_theme.dart';
import '../ui/app_routes.dart';
import '../ui/ui_scale.dart';
import '../widgets/app_icons.dart';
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
  KeyBindingsService? _keyBindings;
  List<PlayheadChannel> _channels = const [];
  int _page = 0;

  /// The tile that takes focus when the screen opens: the channel being
  /// watched, when it is in the list, else the first one. Autofocus is only
  /// needed once; later page changes keep the focus on the pager control.
  String? _initialFocusChannelId;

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
        _keyBindings = KeyBindingsService(runtime.settings);
        _channels = channels;
        _loading = false;
        _error = channels.isEmpty ? 'No channels available.' : null;
        final index = channels.indexWhere((c) => c.id == widget.currentChannelId);
        _page = index < 0 ? 0 : index ~/ _pageSize;
        _initialFocusChannelId = index < 0
            ? (channels.isEmpty ? null : channels.first.id)
            : channels[index].id;
      });
      // Only the first frame needs autofocus; later page changes must leave the
      // focus on the pager control that changed the page.
      WidgetsBinding.instance.addPostFrameCallback((_) => _initialFocusChannelId = null);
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

  void _goToPage(int page) {
    if (_channels.isEmpty) return;
    final pages = (_channels.length + _pageSize - 1) ~/ _pageSize;
    final next = page.clamp(0, pages - 1);
    if (next != _page) setState(() => _page = next);
  }

  void _goBack() {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      unawaited(navigator.maybePop());
    } else {
      openTvTab(
        context,
        TvTab.home,
        currentChannelId: widget.currentChannelId,
        active: TvTab.channels,
      );
    }
  }

  KeyEventResult _onPageKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final action = _keyBindings?.resolve(key) ?? (backKeyAliases.contains(key) ? InputAction.back : null);
    if (action == InputAction.back) {
      _goBack();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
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
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onPageKey,
      child: Scaffold(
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
                    meta: _loading ? null : '${_channels.length} channels',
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
                            ? Focus(
                                autofocus: true,
                                child: Center(
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(horizontal: context.ui(64)),
                                    child: Text(
                                      _error!,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: TvColors.muted, fontSize: context.ui(20)),
                                    ),
                                  ),
                                ),
                              )
                            : Padding(
                                padding: EdgeInsets.fromLTRB(
                                  context.ui(64),
                                  context.ui(20),
                                  context.ui(64),
                                  0,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    _header(
                                      context,
                                      currentPage: currentPage,
                                      pages: pages,
                                      start: start,
                                      end: end,
                                    ),
                                    SizedBox(height: context.ui(14)),
                                    Expanded(child: _grid(context, visible, currentId)),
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
      ),
    );
  }

  Widget _header(
    BuildContext context, {
    required int currentPage,
    required int pages,
    required int start,
    required int end,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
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
                  letterSpacing: context.ui(-1.5),
                  height: 1,
                ),
              ),
              SizedBox(height: context.ui(8)),
              Text(
                'Page ${currentPage + 1} of $pages',
                style: TextStyle(
                  color: TvColors.muted,
                  fontSize: context.ui(20),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        SizedBox(width: context.ui(20)),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TvChip(
              _channels.isEmpty ? '0 of 0' : '${start + 1}\u2013$end of ${_channels.length}',
              accent: true,
            ),
            SizedBox(width: context.ui(14)),
            _pagerButton(
              context,
              key: const Key('tv-channels-prev'),
              icon: AppIcons.chevronLeft,
              semanticLabel: 'Previous page',
              enabled: currentPage > 0,
              onActivate: () => _goToPage(currentPage - 1),
            ),
            SizedBox(width: context.ui(10)),
            _pagerDots(context, pages, currentPage),
            SizedBox(width: context.ui(10)),
            _pagerButton(
              context,
              key: const Key('tv-channels-next'),
              icon: AppIcons.chevronRight,
              semanticLabel: 'Next page',
              enabled: currentPage < pages - 1,
              onActivate: () => _goToPage(currentPage + 1),
            ),
          ],
        ),
      ],
    );
  }

  Widget _pagerButton(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String semanticLabel,
    required bool enabled,
    required VoidCallback onActivate,
  }) {
    return TvFocusable(
      key: key,
      onActivate: onActivate,
      radius: 10,
      color: TvColors.surface2,
      semanticLabel: semanticLabel,
      child: SizedBox(
        width: context.ui(44),
        height: context.ui(44),
        child: Icon(
          icon,
          size: context.ui(20),
          color: enabled ? TvColors.text : TvColors.muted,
        ),
      ),
    );
  }

  Widget _pagerDots(BuildContext context, int pages, int currentPage) {
    final dot = context.ui(10);
    final active = context.ui(28);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < pages; i++)
          Padding(
            padding: EdgeInsets.only(left: i == 0 ? 0 : context.ui(8)),
            child: Container(
              width: i == currentPage ? active : dot,
              height: dot,
              decoration: BoxDecoration(
                color: i == currentPage ? TvColors.accent : TvColors.lineStrong,
                borderRadius: BorderRadius.circular(context.ui(99)),
              ),
            ),
          ),
      ],
    );
  }

  Widget _grid(BuildContext context, List<PlayheadChannel> visible, String? currentId) {
    final gap = context.ui(14);
    Widget cell(int index) {
      if (index >= visible.length) return const SizedBox.expand();
      final channel = visible[index];
      final isPlaying = channel.id == currentId;
      return _tile(context, channel, isPlaying: isPlaying);
    }

    Widget row(int row) => Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var col = 0; col < 5; col++) ...[
              if (col > 0) SizedBox(width: gap),
              Expanded(child: cell(row * 5 + col)),
            ],
          ],
        );

    return Column(
      key: const Key('tv-channels-grid'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: row(0)),
        SizedBox(height: gap),
        Expanded(child: row(1)),
        SizedBox(height: gap),
        Expanded(child: row(2)),
        SizedBox(height: context.ui(12)),
      ],
    );
  }

  Widget _tile(BuildContext context, PlayheadChannel channel, {required bool isPlaying}) {
    final logo = channelLogoUrl(channel);
    final hasLogo = logo != null;
    final title = _nowTitle(channel.id);
    final mark = TvChannelMark(
      logoUrl: logo,
      name: channel.name,
      number: channel.number,
      height: context.ui(52),
      width: hasLogo ? context.ui(220) : null,
      fallbackFontSize: hasLogo ? 26 : 18,
      imageKey: Key('tv-channel-logo-${channel.id}'),
    );
    final center = hasLogo
        ? mark
        : Container(
            constraints: BoxConstraints(minWidth: context.ui(56), minHeight: context.ui(40)),
            padding: EdgeInsets.symmetric(horizontal: context.ui(10)),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0x149FD0E6),
              borderRadius: BorderRadius.circular(context.ui(8)),
              border: Border.all(color: TvColors.lineStrong),
            ),
            child: mark,
          );
    final content = Padding(
      padding: EdgeInsets.all(context.ui(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'CH ${channel.number}',
                style: TextStyle(
                  color: TvColors.accent,
                  fontSize: context.ui(17),
                  fontWeight: FontWeight.w700,
                  letterSpacing: context.ui(0.4),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const Spacer(),
              if (isPlaying) const TvChip('Watching', accent: true),
            ],
          ),
          SizedBox(height: context.ui(24)),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: center,
            ),
          ),
          if (hasLogo)
            Text(
              title ?? channel.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: const Color(0xD6EEF1F3),
                fontSize: context.ui(20),
                fontWeight: FontWeight.w600,
              ),
            )
          else ...[
            Text(
              channel.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: TvColors.text,
                fontSize: context.ui(25),
                fontWeight: FontWeight.w700,
                height: 1.05,
              ),
            ),
            if (title != null) ...[
              SizedBox(height: context.ui(4)),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: TvColors.muted,
                  fontSize: context.ui(17),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ],
      ),
    );
    final semanticLabel = title == null
        ? 'Channel ${channel.number} ${channel.name}'
        : 'Channel ${channel.number} ${channel.name}: $title';
    return TvFocusable(
      key: Key('tv-channel-tile-${channel.id}'),
      autofocus: channel.id == _initialFocusChannelId,
      onActivate: () => _watch(channel),
      applyDecoration: false,
      semanticLabel: semanticLabel,
      builder: (context, focused, child) => Container(
        width: double.infinity,
        height: double.infinity,
        clipBehavior: Clip.antiAlias,
        decoration: tvFocusDecoration(
          context,
          focused: focused,
          radius: 14,
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF14283D), Color(0xFF07121F)],
          ),
          border: Border.all(
            color: focused
                ? TvColors.focus
                : (isPlaying ? const Color(0x739FD0E6) : TvColors.line),
            width: context.ui(focused ? 3 : 2),
          ),
        ),
        child: child,
      ),
      child: content,
    );
  }
}
