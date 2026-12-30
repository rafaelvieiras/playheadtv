// The phone shell (variant E, "Guide first") shared by the web and native
// mobile clients: persistent bottom tabs for
// TV, Guide, Channels and Settings, a compact picture with a quiet OSD, the
// channel agenda as the main card under it and the touch-first channel strip.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../cache/schedule_cache.dart';
import '../dimmer.dart';
import '../pages/controls_mapping_page.dart';
import '../pages/offline_cache_page.dart';
import '../pages/plugins_page.dart';
import '../pages/server_url_page.dart';
import '../pages/settings_playback_page.dart';
import '../pages/settings_picture_page.dart';
import '../pages/settings_sound_page.dart';
import '../pages/settings_system_page.dart';
import '../pages/setup_page.dart';
import '../playhead_api.dart';
import '../services/timeshift.dart';
import '../ui/phone_layout.dart';
import '../ui/phone_theme.dart';
import '../version.dart';
import '../widgets/app_icons.dart';
import '../widgets/channel_logo.dart';
import 'phone_components.dart';
import 'phone_schedule.dart';
import 'phone_transport.dart';

class PhoneShellLayer extends StatelessWidget {
  final PhoneGeometry geometry;
  final ValueListenable<int> tab;
  final ValueChanged<int> onSelectTab;
  final List<PlayheadChannel> channels;
  final ScheduleCache? cache;
  final String? currentChannelId;
  final PlayheadChannel? displayChannel;
  final VoidCallback onOpenTimeline;
  final VoidCallback onOpenSubtitles;
  final VoidCallback onOpenAudio;
  final VoidCallback onToggleDimmer;
  final VoidCallback onOpenDimmerLevel;
  final void Function(int index) onTuneIndex;
  final Future<void> Function()? onRefresh;
  /// Web only: opens the native app on the current channel; null hides the CTA.
  final VoidCallback? onOpenApp;
  final ValueListenable<TimeshiftState> timeshift;
  final VoidCallback onPreviousProgram;
  final VoidCallback onRewind;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onFastForward;
  final VoidCallback onNextProgram;
  final VoidCallback onGoLive;
  final DateTime Function() now;

  const PhoneShellLayer({
    super.key,
    required this.geometry,
    required this.tab,
    required this.onSelectTab,
    required this.channels,
    required this.cache,
    required this.currentChannelId,
    required this.displayChannel,
    required this.onOpenTimeline,
    required this.onOpenSubtitles,
    required this.onOpenAudio,
    required this.onToggleDimmer,
    required this.onOpenDimmerLevel,
    required this.onTuneIndex,
    this.onRefresh,
    this.onOpenApp,
    required this.timeshift,
    required this.onPreviousProgram,
    required this.onRewind,
    required this.onTogglePlayPause,
    required this.onFastForward,
    required this.onNextProgram,
    required this.onGoLive,
    this.now = DateTime.now,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        const Positioned.fill(child: ColoredBox(color: PhoneColors.bg)),
        const Positioned.fill(child: PhoneBackdrop()),
        Positioned(
          left: geometry.contentLeft,
          top: geometry.contentTop,
          width: geometry.contentWidth,
          height: geometry.contentHeight,
          child: ValueListenableBuilder<int>(
            valueListenable: tab,
            builder: (context, active, _) {
              final Widget body = switch (active) {
                0 => PhoneHomeTab(
                  geometry: geometry,
                  channels: channels,
                  cache: cache,
                  currentChannelId: currentChannelId,
                  displayChannel: displayChannel,
                  onSelectTab: onSelectTab,
                  onOpenSubtitles: onOpenSubtitles,
                  onOpenAudio: onOpenAudio,
                  onToggleDimmer: onToggleDimmer,
                  onOpenDimmerLevel: onOpenDimmerLevel,
                  onTuneIndex: onTuneIndex,
                  onOpenApp: onOpenApp,
                  timeshift: timeshift,
                  onPreviousProgram: onPreviousProgram,
                  onRewind: onRewind,
                  onTogglePlayPause: onTogglePlayPause,
                  onFastForward: onFastForward,
                  onNextProgram: onNextProgram,
                  onGoLive: onGoLive,
                  now: now,
                ),
                1 => PhoneGuideTab(
                  geometry: geometry,
                  channels: channels,
                  cache: cache,
                  currentChannelId: currentChannelId,
                  onSelectTab: onSelectTab,
                  onOpenTimeline: onOpenTimeline,
                  onTuneIndex: onTuneIndex,
                  now: now,
                ),
                2 => PhoneChannelsTab(
                  geometry: geometry,
                  channels: channels,
                  cache: cache,
                  currentChannelId: currentChannelId,
                  onSelectTab: onSelectTab,
                  onTuneIndex: onTuneIndex,
                  now: now,
                ),
                _ => PhoneSettingsTab(
                  geometry: geometry,
                  onSelectTab: onSelectTab,
                ),
              };
              final refresh = onRefresh;
              return Column(
                children: [
                  Expanded(
                    child: refresh == null
                        ? body
                        : RefreshIndicator(
                            key: const Key('phone-refresh'),
                            onRefresh: refresh,
                            color: PhoneColors.accent,
                            backgroundColor: PhoneColors.surface2,
                            strokeWidth: 2.2,
                            displacement: 26,
                            // The phone tab bars are fixed: only the vertical
                            // list directly under the shell scrolls, so pull
                            // to refresh belongs to that list and never
                            // reloads the page (which would cut playback).
                            notificationPredicate: (notification) =>
                                notification.depth == 0,
                            child: body,
                          ),
                  ),
                  PhoneTabBar(
                    geometry: geometry,
                    active: active,
                    onSelect: onSelectTab,
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// TV / home tab
// ---------------------------------------------------------------------------

class PhoneHomeTab extends StatefulWidget {
  final PhoneGeometry geometry;
  final List<PlayheadChannel> channels;
  final ScheduleCache? cache;
  final String? currentChannelId;
  final PlayheadChannel? displayChannel;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenSubtitles;
  final VoidCallback onOpenAudio;
  final VoidCallback onToggleDimmer;
  final VoidCallback onOpenDimmerLevel;
  final void Function(int index) onTuneIndex;
  final VoidCallback? onOpenApp;
  final ValueListenable<TimeshiftState> timeshift;
  final VoidCallback onPreviousProgram;
  final VoidCallback onRewind;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onFastForward;
  final VoidCallback onNextProgram;
  final VoidCallback onGoLive;
  final DateTime Function() now;

  const PhoneHomeTab({
    super.key,
    required this.geometry,
    required this.channels,
    required this.cache,
    required this.currentChannelId,
    required this.displayChannel,
    required this.onSelectTab,
    required this.onOpenSubtitles,
    required this.onOpenAudio,
    required this.onToggleDimmer,
    required this.onOpenDimmerLevel,
    required this.onTuneIndex,
    this.onOpenApp,
    required this.timeshift,
    required this.onPreviousProgram,
    required this.onRewind,
    required this.onTogglePlayPause,
    required this.onFastForward,
    required this.onNextProgram,
    required this.onGoLive,
    this.now = DateTime.now,
  });

  @override
  State<PhoneHomeTab> createState() => _PhoneHomeTabState();
}

class _PhoneHomeTabState extends State<PhoneHomeTab> {
  DateTime _now = DateTime.now();
  List<PhoneProgramRow> _agenda = const [];
  List<PhoneChannelSchedule> _schedules = const [];
  Timer? _ticker;
  StreamSubscription<CacheChange>? _cacheSub;

  @override
  void initState() {
    super.initState();
    _refresh();
    _bindCache();
    _ticker = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted) return;
      setState(_refresh);
    });
  }

  @override
  void didUpdateWidget(PhoneHomeTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cache != widget.cache) _bindCache();
    if (oldWidget.cache != widget.cache ||
        oldWidget.channels != widget.channels ||
        oldWidget.currentChannelId != widget.currentChannelId ||
        oldWidget.displayChannel?.id != widget.displayChannel?.id) {
      _refresh();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _cacheSub?.cancel();
    super.dispose();
  }

  void _bindCache() {
    _cacheSub?.cancel();
    final cache = widget.cache;
    if (cache == null) return;
    _cacheSub = cache.changes.listen((_) {
      if (mounted) setState(_refresh);
    });
  }

  void _refresh() {
    _now = widget.now();
    final displayId = widget.displayChannel?.id ?? widget.currentChannelId ?? '';
    _agenda = phoneAgenda(widget.cache, displayId, _now, limit: 4);
    _schedules = [
      for (final c in widget.channels)
        phoneChannelSchedule(widget.cache, c, _now),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final geo = widget.geometry;
    final s = geo.scale;
    final display = widget.displayChannel;
    final currentRow = _agenda.isNotEmpty && _agenda.first.isCurrent
        ? _agenda.first
        : null;
    final activeStripId = display?.id ?? widget.currentChannelId;
    return Column(
      children: [
        PhoneTopBar(
          geometry: geo,
          now: widget.now,
          onSettings: () => widget.onSelectTab(3),
        ),
        SizedBox(height: geo.homeVideoPlaceholderHeight),
        SizedBox(height: geo.transportGap),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: geo.horizontalPadding),
          child: SizedBox(
            height: geo.transportHeight,
            child: PhoneTransportBar(
              timeshift: widget.timeshift,
              onPreviousProgram: widget.onPreviousProgram,
              onRewind: widget.onRewind,
              onTogglePlayPause: widget.onTogglePlayPause,
              onFastForward: widget.onFastForward,
              onNextProgram: widget.onNextProgram,
              onGoLive: widget.onGoLive,
            ),
          ),
        ),
        SizedBox(height: geo.transportGap),
        SizedBox(
          height: math.max(48, 48 * s),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: geo.horizontalPadding),
            child: Row(
              children: [
                PhoneActionButton(
                  buttonKey: const Key('phone-action-guide'),
                  icon: AppIcons.guide,
                  label: 'Guide',
                  primary: true,
                  onTap: () => widget.onSelectTab(1),
                ),
                SizedBox(width: 7 * s),
                PhoneActionButton(
                  buttonKey: const Key('phone-action-channels'),
                  icon: AppIcons.channels,
                  label: 'Channels',
                  onTap: () => widget.onSelectTab(2),
                ),
                SizedBox(width: 7 * s),
                PhoneActionButton(
                  buttonKey: const Key('phone-action-cc'),
                  icon: AppIcons.captions,
                  label: 'CC',
                  onTap: widget.onOpenSubtitles,
                ),
                SizedBox(width: 7 * s),
                PhoneActionButton(
                  buttonKey: const Key('phone-action-audio'),
                  icon: AppIcons.audioTrack,
                  label: 'Audio',
                  onTap: widget.onOpenAudio,
                ),
                SizedBox(width: 7 * s),
                ValueListenableBuilder<bool>(
                  valueListenable: Dimmer.active,
                  builder: (context, dim, _) => PhoneActionButton(
                    buttonKey: const Key('phone-action-dimmer'),
                    icon: AppIcons.dimmer,
                    label: dim ? 'Dimmer on' : 'Dimmer',
                    active: dim,
                    onTap: widget.onToggleDimmer,
                    onLongPress: widget.onOpenDimmerLevel,
                  ),
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: 8 * s),
        Expanded(
          child: ListView(
            key: const Key('phone-home-scroll'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              geo.horizontalPadding,
              0,
              geo.horizontalPadding,
              16 * s,
            ),
            children: [
              if (widget.onOpenApp != null && display != null) ...[
                _openInAppCta(context),
                SizedBox(height: 10 * s),
              ],
              _onAirCard(context, display, currentRow),
              SizedBox(height: 14 * s),
              PhoneSectionTitle(
                'Switch channel',
                trailing: '${widget.channels.length} channels',
              ),
              SizedBox(height: 8 * s),
              SizedBox(
                height: math.max(112, 134 * s),
                child: _channelStrip(activeStripId),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _openInAppCta(BuildContext context) {
    final s = widget.geometry.scale;
    return Material(
      key: const Key('phone-open-app-cta'),
      color: PhoneColors.primary,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(13 * s),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onOpenApp,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: math.max(52, 54 * s)),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 12 * s,
              vertical: 10 * s,
            ),
            child: Row(
              children: [
                Container(
                  width: 30 * s,
                  height: 30 * s,
                  decoration: BoxDecoration(
                    color: const Color(0x1A050B14),
                    borderRadius: BorderRadius.circular(9 * s),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    AppIcons.openInApp,
                    size: 17 * s,
                    color: PhoneColors.onPrimary,
                  ),
                ),
                SizedBox(width: 10 * s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Continue watching in the app',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: PhoneColors.onPrimary,
                          fontSize: phoneFont(12.5, s),
                          fontWeight: FontWeight.w800,
                          height: 1.15,
                        ),
                      ),
                      SizedBox(height: 2 * s),
                      Text(
                        'Plays this channel natively without browser transcoding',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: const Color(0xC7050B14),
                          fontSize: phoneFont(10.5, s, min: 11),
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(width: 6 * s),
                Icon(
                  AppIcons.chevronRight,
                  size: 18 * s,
                  color: PhoneColors.onPrimary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _onAirCard(
    BuildContext context,
    PlayheadChannel? display,
    PhoneProgramRow? currentRow,
  ) {
    final s = widget.geometry.scale;
    final kicker = display == null
        ? 'NOW ON AIR'
        : 'TODAY ON ${display.number} · ${display.name}';
    final range = currentRow == null
        ? ''
        : '${phoneHhmm(currentRow.start)}–${phoneHhmm(currentRow.end)}';
    final logo = display == null
        ? null
        : channelLogoNode(
            display,
            height: 20 * s,
            maxWidth: 72 * s,
            imageKey: const Key('phone-on-air-logo'),
          );
    return PhoneCard(
      key: const Key('phone-on-air-card'),
      padding: EdgeInsets.fromLTRB(12 * s, 13 * s, 12 * s, 4 * s),
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF0C1727), Color(0xFF08111D)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 6 * s),
            child: Row(
              children: [
                if (logo != null) ...[
                  logo,
                  SizedBox(width: 6 * s),
                ],
                Expanded(
                  child: Text(
                    kicker.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: PhoneColors.accent,
                      fontSize: phoneFont(10, s, min: 11),
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                if (range.isNotEmpty) ...[
                  SizedBox(width: 8 * s),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        AppIcons.clock,
                        size: 14 * s,
                        color: PhoneColors.muted,
                      ),
                      SizedBox(width: 4 * s),
                      Text(
                        range,
                        style: TextStyle(
                          color: PhoneColors.muted,
                          fontSize: phoneFont(11, s, min: 11.5),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: 2 * s),
          if (_agenda.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 6 * s,
                vertical: 14 * s,
              ),
              child: Text(
                'Guide not available yet.',
                style: TextStyle(
                  color: PhoneColors.muted,
                  fontSize: phoneFont(12, s),
                ),
              ),
            )
          else
            for (var i = 0; i < _agenda.length; i++)
              _agendaRow(context, _agenda[i], last: i == _agenda.length - 1),
        ],
      ),
    );
  }

  Widget _agendaRow(
    BuildContext context,
    PhoneProgramRow row, {
    required bool last,
  }) {
    final s = widget.geometry.scale;
    return Container(
      key: Key('phone-agenda-${row.start.millisecondsSinceEpoch}'),
      padding: EdgeInsets.symmetric(horizontal: 6 * s, vertical: 10 * s),
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(bottom: BorderSide(color: PhoneColors.line)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 46 * s,
            child: Padding(
              padding: EdgeInsets.only(top: 2 * s),
              child: Text(
                phoneHhmm(row.start),
                style: TextStyle(
                  color: row.isCurrent
                      ? PhoneColors.accent
                      : PhoneColors.muted,
                  fontSize: phoneFont(11.5, s),
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          SizedBox(width: 10 * s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Flexible(
                      child: Text(
                        row.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: PhoneColors.text,
                          fontSize: phoneFont(13, s),
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                    ),
                    if (row.isCurrent) ...[
                      SizedBox(width: 5 * s),
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: 5 * s,
                          vertical: 2 * s,
                        ),
                        decoration: BoxDecoration(
                          color: PhoneColors.accent,
                          borderRadius: BorderRadius.circular(5 * s),
                        ),
                        child: Text(
                          'NOW',
                          style: TextStyle(
                            color: PhoneColors.onPrimary,
                            fontSize: phoneFont(9, s, min: 10),
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.7,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (row.meta.isNotEmpty) ...[
                  SizedBox(height: 3 * s),
                  Text(
                    row.meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: PhoneColors.muted,
                      fontSize: phoneFont(11.5, s),
                    ),
                  ),
                ],
                if (row.isCurrent) ...[
                  SizedBox(height: 7 * s),
                  FractionallySizedBox(
                    widthFactor: 0.86,
                    child: PhoneProgressBar(value: row.progress),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _channelStrip(String? activeId) {
    if (_schedules.isEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Text(
          'Channels are loading…',
          style: TextStyle(
            color: PhoneColors.muted,
            fontSize: phoneFont(12, widget.geometry.scale),
          ),
        ),
      );
    }
    final s = widget.geometry.scale;
    final n = _schedules.length;
    var activeIndex = widget.channels.indexWhere((c) => c.id == activeId);
    if (activeIndex < 0) activeIndex = 0;
    // Start at the channel being watched so the active card is visible and
    // the strip reads as "current, then next channels" instead of starting
    // at channel 4 while 304 is tuned.
    final order = [for (var k = 0; k < n; k++) (activeIndex + k) % n];
    return ListView.separated(
      key: const Key('phone-channel-strip'),
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: 2 * s),
      itemCount: n,
      separatorBuilder: (_, _) => SizedBox(width: 8 * s),
      itemBuilder: (context, position) {
        final index = order[position];
        final info = _schedules[index];
        return _channelCard(
          context,
          index,
          info,
          info.channel.id == activeId,
        );
      },
    );
  }

  Widget _channelCard(
    BuildContext context,
    int index,
    PhoneChannelSchedule info,
    bool active,
  ) {
    final s = widget.geometry.scale;
    final c = info.channel;
    final nowTitle = info.current?.title ?? info.nextTitle;
    final nameText = Text(
      c.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: PhoneColors.text,
        fontSize: phoneFont(11.5, s),
        fontWeight: FontWeight.w700,
        height: 1.15,
      ),
    );
    final logoNode = channelLogoNode(
      c,
      height: 20 * s,
      maxWidth: 72 * s,
      imageKey: Key('phone-channel-card-logo-${c.id}'),
      fallback: (_) => nameText,
    );
    final logo = logoNode == null
        ? null
        : Semantics(label: c.name, child: logoNode);
    final timeLabel = info.current != null
        ? '${phoneHhmm(info.current!.start)}–${phoneHhmm(info.current!.end)}'
        : info.nextStart != null
        ? 'from ${phoneHhmm(info.nextStart!)}'
        : '';
    return SizedBox(
      width: math.max(126, 134 * s),
      child: Material(
        color: PhoneColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12 * s),
          side: BorderSide(
            color: active ? PhoneColors.accent : PhoneColors.line,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('phone-channel-card-${c.id}'),
          onTap: () => widget.onTuneIndex(index),
          child: Padding(
            padding: EdgeInsets.all(10 * s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    PhoneChannelBadge(text: '${c.number}'),
                    SizedBox(width: 7 * s),
                    Expanded(child: logo ?? nameText),
                  ],
                ),
                SizedBox(height: 7 * s),
                Expanded(
                  child: Text(
                    nowTitle ?? 'No program info',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: PhoneColors.muted,
                      fontSize: phoneFont(11, s),
                      height: 1.3,
                    ),
                  ),
                ),
                if (timeLabel.isNotEmpty)
                  Text(
                    timeLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: PhoneColors.muted,
                      fontSize: phoneFont(10, s, min: 10.5),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Guide tab
// ---------------------------------------------------------------------------

class PhoneGuideTab extends StatefulWidget {
  final PhoneGeometry geometry;
  final List<PlayheadChannel> channels;
  final ScheduleCache? cache;
  final String? currentChannelId;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenTimeline;
  final void Function(int index) onTuneIndex;
  final DateTime Function() now;

  const PhoneGuideTab({
    super.key,
    required this.geometry,
    required this.channels,
    required this.cache,
    required this.currentChannelId,
    required this.onSelectTab,
    required this.onOpenTimeline,
    required this.onTuneIndex,
    this.now = DateTime.now,
  });

  @override
  State<PhoneGuideTab> createState() => _PhoneGuideTabState();
}

class _PhoneGuideTabState extends State<PhoneGuideTab> {
  DateTime _now = DateTime.now();
  List<PhoneChannelSchedule> _infos = const [];
  Timer? _ticker;
  StreamSubscription<CacheChange>? _cacheSub;

  @override
  void initState() {
    super.initState();
    _refresh();
    _bindCache();
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      setState(_refresh);
    });
  }

  @override
  void didUpdateWidget(PhoneGuideTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cache != widget.cache) _bindCache();
    if (oldWidget.cache != widget.cache ||
        oldWidget.channels != widget.channels ||
        oldWidget.currentChannelId != widget.currentChannelId) {
      _refresh();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _cacheSub?.cancel();
    super.dispose();
  }

  void _bindCache() {
    _cacheSub?.cancel();
    final cache = widget.cache;
    if (cache == null) return;
    _cacheSub = cache.changes.listen((_) {
      if (mounted) setState(_refresh);
    });
  }

  void _refresh() {
    _now = widget.now();
    _infos = [
      for (final c in widget.channels)
        phoneChannelSchedule(widget.cache, c, _now),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final geo = widget.geometry;
    final s = geo.scale;
    return Column(
      children: [
        PhoneScreenHeader(
          geometry: geo,
          title: 'Guide',
          subtitle: '${widget.channels.length} channels · now & next',
          badge: 'Today ${phoneClockLabel(_now)}',
          badgeIcon: AppIcons.calendarDays,
          onBack: () => widget.onSelectTab(0),
        ),
        Expanded(
          child: ListView(
            key: const Key('phone-guide-list'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(bottom: 16 * s),
            children: [
              SizedBox(height: 4 * s),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: geo.horizontalPadding),
                child: Row(
                  children: [
                    const PhoneChip(
                      leading: 'All',
                      label: 'channels',
                      active: true,
                    ),
                    SizedBox(width: 7 * s),
                    PhoneChip(
                      icon: AppIcons.guide,
                      label: 'Timeline',
                      onTap: widget.onOpenTimeline,
                    ),
                  ],
                ),
              ),
              SizedBox(height: 10 * s),
              if (_infos.isEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: geo.horizontalPadding,
                    vertical: 24 * s,
                  ),
                  child: Text(
                    'Channels are loading…',
                    style: TextStyle(
                      color: PhoneColors.muted,
                      fontSize: phoneFont(12, s),
                    ),
                  ),
                )
              else
                for (var i = 0; i < _infos.length; i++)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      geo.horizontalPadding,
                      0,
                      geo.horizontalPadding,
                      8 * s,
                    ),
                    child: _guideRow(context, i, _infos[i]),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _guideRow(
    BuildContext context,
    int index,
    PhoneChannelSchedule info,
  ) {
    final s = widget.geometry.scale;
    final c = info.channel;
    final active = c.id == widget.currentChannelId;
    final row = info.current;
    final logo = channelLogoNode(
      c,
      height: 28 * s,
      maxWidth: 44 * s,
      imageKey: Key('phone-guide-row-logo-${c.id}'),
    );
    final subParts = <String>[c.name];
    if (info.nextTitle != null) {
      final at = info.nextStart == null
          ? ''
          : ' at ${phoneHhmm(info.nextStart!)}';
      subParts.add('Next: ${info.nextTitle}$at');
    }
    return Material(
      color: active ? PhoneColors.surface2 : PhoneColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12 * s),
        side: BorderSide(
          color: active ? PhoneColors.accent : PhoneColors.line,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('phone-guide-row-${c.id}'),
        onTap: () => widget.onTuneIndex(index),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: math.max(56, 64 * s)),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 11 * s,
              vertical: 10 * s,
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 46 * s,
                  child: Text(
                    '${c.number}',
                    style: TextStyle(
                      color: active ? PhoneColors.accent : PhoneColors.muted,
                      fontSize: phoneFont(15, s),
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                SizedBox(width: 10 * s),
                if (logo != null) ...[
                  logo,
                  SizedBox(width: 8 * s),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row?.title ?? 'No program info',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: PhoneColors.text,
                          fontSize: phoneFont(13, s),
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                      SizedBox(height: 2 * s),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (info.nextTitle != null) ...[
                            Icon(
                              AppIcons.skipNext,
                              size: 13 * s,
                              color: PhoneColors.muted,
                            ),
                            SizedBox(width: 4 * s),
                          ],
                          Flexible(
                            child: Text(
                              subParts.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: PhoneColors.muted,
                                fontSize: phoneFont(11.5, s),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (row != null) ...[
                        SizedBox(height: 6 * s),
                        PhoneProgressBar(value: row.progress),
                      ],
                    ],
                  ),
                ),
                if (row != null) ...[
                  SizedBox(width: 8 * s),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        'ends',
                        style: TextStyle(
                          color: PhoneColors.muted,
                          fontSize: phoneFont(10, s, min: 10.5),
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            AppIcons.clock,
                            size: 13 * s,
                            color: PhoneColors.muted,
                          ),
                          SizedBox(width: 3 * s),
                          Text(
                            phoneHhmm(row.end),
                            style: TextStyle(
                              color: PhoneColors.muted,
                              fontSize: phoneFont(11, s, min: 11),
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Channels tab
// ---------------------------------------------------------------------------

class PhoneChannelsTab extends StatefulWidget {
  final PhoneGeometry geometry;
  final List<PlayheadChannel> channels;
  final ScheduleCache? cache;
  final String? currentChannelId;
  final ValueChanged<int> onSelectTab;
  final void Function(int index) onTuneIndex;
  final DateTime Function() now;

  const PhoneChannelsTab({
    super.key,
    required this.geometry,
    required this.channels,
    required this.cache,
    required this.currentChannelId,
    required this.onSelectTab,
    required this.onTuneIndex,
    this.now = DateTime.now,
  });

  @override
  State<PhoneChannelsTab> createState() => _PhoneChannelsTabState();
}

class _PhoneChannelsTabState extends State<PhoneChannelsTab> {
  DateTime _now = DateTime.now();
  List<PhoneChannelSchedule> _infos = const [];
  Timer? _ticker;
  StreamSubscription<CacheChange>? _cacheSub;

  @override
  void initState() {
    super.initState();
    _refresh();
    _bindCache();
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      setState(_refresh);
    });
  }

  @override
  void didUpdateWidget(PhoneChannelsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cache != widget.cache) _bindCache();
    if (oldWidget.cache != widget.cache ||
        oldWidget.channels != widget.channels ||
        oldWidget.currentChannelId != widget.currentChannelId) {
      _refresh();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _cacheSub?.cancel();
    super.dispose();
  }

  void _bindCache() {
    _cacheSub?.cancel();
    final cache = widget.cache;
    if (cache == null) return;
    _cacheSub = cache.changes.listen((_) {
      if (mounted) setState(_refresh);
    });
  }

  void _refresh() {
    _now = widget.now();
    _infos = [
      for (final c in widget.channels)
        phoneChannelSchedule(widget.cache, c, _now),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final geo = widget.geometry;
    final s = geo.scale;
    PlayheadChannel? tuned;
    for (final c in widget.channels) {
      if (c.id == widget.currentChannelId) {
        tuned = c;
        break;
      }
    }
    final sub = tuned == null
        ? '${widget.channels.length} channels'
        : '${widget.channels.length} channels · ${tuned.number} tuned';
    return Column(
      children: [
        PhoneScreenHeader(
          geometry: geo,
          title: 'Channels',
          subtitle: sub,
          badge: 'Live',
          onBack: () => widget.onSelectTab(0),
        ),
        Expanded(
          child: ListView(
            key: const Key('phone-channels-list'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              geo.horizontalPadding,
              4 * s,
              geo.horizontalPadding,
              16 * s,
            ),
            children: [
              if (_infos.isEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 24 * s),
                  child: Text(
                    'Channels are loading…',
                    style: TextStyle(
                      color: PhoneColors.muted,
                      fontSize: phoneFont(12, s),
                    ),
                  ),
                )
              else
                for (var i = 0; i < _infos.length; i++)
                  Padding(
                    padding: EdgeInsets.only(bottom: 7 * s),
                    child: _channelRow(context, i, _infos[i]),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _channelRow(
    BuildContext context,
    int index,
    PhoneChannelSchedule info,
  ) {
    final s = widget.geometry.scale;
    final c = info.channel;
    final active = c.id == widget.currentChannelId;
    final row = info.current;
    final logo = channelLogoNode(
      c,
      height: 28 * s,
      maxWidth: 44 * s,
      imageKey: Key('phone-channel-row-logo-${c.id}'),
    );
    final trailing = active
        ? 'ON AIR'
        : row != null
        ? phoneHhmm(row.end)
        : '';
    return Material(
      color: active ? PhoneColors.surface2 : PhoneColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12 * s),
        side: BorderSide(
          color: active ? PhoneColors.accent : PhoneColors.line,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('phone-channel-row-${c.id}'),
        onTap: () => widget.onTuneIndex(index),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: math.max(48, 62 * s)),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 11 * s,
              vertical: 10 * s,
            ),
            child: Row(
              children: [
                PhoneChannelBadge(text: '${c.number}', active: active),
                SizedBox(width: 9 * s),
                if (logo != null) ...[
                  logo,
                  SizedBox(width: 8 * s),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: PhoneColors.text,
                          fontSize: phoneFont(12.5, s),
                          fontWeight: FontWeight.w700,
                          height: 1.15,
                        ),
                      ),
                      SizedBox(height: 3 * s),
                      Text(
                        row?.title ?? info.nextTitle ?? 'No program info',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: PhoneColors.muted,
                          fontSize: phoneFont(11.5, s),
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailing.isNotEmpty) ...[
                  SizedBox(width: 8 * s),
                  Text(
                    trailing,
                    style: TextStyle(
                      color: active ? PhoneColors.accent : PhoneColors.muted,
                      fontSize: phoneFont(10.5, s, min: 11),
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Settings tab
// ---------------------------------------------------------------------------

class _SettingsSpec {
  final String keyName;
  final IconData icon;
  final String title;
  final String subtitle;
  final WidgetBuilder builder;
  const _SettingsSpec({
    required this.keyName,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.builder,
  });
}

class PhoneSettingsTab extends StatelessWidget {
  final PhoneGeometry geometry;
  final ValueChanged<int> onSelectTab;

  const PhoneSettingsTab({
    super.key,
    required this.geometry,
    required this.onSelectTab,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    return Column(
      children: [
        PhoneScreenHeader(
          geometry: geometry,
          title: 'Settings',
          subtitle: 'Connection, player and device',
          badge: 'v$appVersion',
          onBack: () => onSelectTab(0),
        ),
        Expanded(
          child: ListView(
            key: const Key('phone-settings-list'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(top: 4 * s, bottom: 16 * s),
            children: [
              _group(
                context,
                'Connection',
                const [
                  _SettingsSpec(
                    keyName: 'connection',
                    icon: AppIcons.connection,
                    title: 'Connection',
                    subtitle: 'Media server and Playhead TV addresses',
                    builder: _buildSetup,
                  ),
                  _SettingsSpec(
                    keyName: 'server',
                    icon: AppIcons.server,
                    title: 'Server',
                    subtitle: 'Change server or pair this device again',
                    builder: _buildServerUrl,
                  ),
                  _SettingsSpec(
                    keyName: 'plugins',
                    icon: AppIcons.plugin,
                    title: 'Plugins',
                    subtitle: 'Content sources outside the media server',
                    builder: _buildPlugins,
                  ),
                  _SettingsSpec(
                    keyName: 'offline',
                    icon: AppIcons.offlineCache,
                    title: 'Offline cache',
                    subtitle: 'Saved guide and images for offline playback',
                    builder: _buildOffline,
                  ),
                ],
              ),
              _group(
                context,
                'Player',
                const [
                  _SettingsSpec(
                    keyName: 'playback',
                    icon: AppIcons.play,
                    title: 'Playback',
                    subtitle: 'Preload, channel change, picks and playback',
                    builder: _buildPlayback,
                  ),
                  _SettingsSpec(
                    keyName: 'picture',
                    icon: AppIcons.interfaceSize,
                    title: 'Picture & overlays',
                    subtitle: 'Interface size, banner, clock, dimmer and animations',
                    builder: _buildPicture,
                  ),
                  _SettingsSpec(
                    keyName: 'sound',
                    icon: AppIcons.volume,
                    title: 'Sound',
                    subtitle: 'Level the channels and loudness limits',
                    builder: _buildSound,
                  ),
                ],
              ),
              _group(
                context,
                'Device',
                const [
                  _SettingsSpec(
                    keyName: 'controls',
                    icon: AppIcons.controls,
                    title: 'Remap controls',
                    subtitle: 'Keyboard, remote and gamepad bindings',
                    builder: _buildControls,
                  ),
                  _SettingsSpec(
                    keyName: 'system',
                    icon: AppIcons.settings,
                    title: 'System',
                    subtitle: 'Full screen, log level and diagnostics',
                    builder: _buildSystem,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _group(
    BuildContext context,
    String label,
    List<_SettingsSpec> specs,
  ) {
    final s = geometry.scale;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        geometry.horizontalPadding,
        8 * s,
        geometry.horizontalPadding,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(6 * s, 8 * s, 6 * s, 7 * s),
            child: Text(
              label.toUpperCase(),
              style: TextStyle(
                color: PhoneColors.muted,
                fontSize: phoneFont(10, s, min: 11),
                fontWeight: FontWeight.w800,
                letterSpacing: 1.1,
              ),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: PhoneColors.surface,
              borderRadius: BorderRadius.circular(14 * s),
              border: Border.all(color: PhoneColors.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < specs.length; i++) ...[
                  _row(context, specs[i]),
                  if (i != specs.length - 1)
                    const Divider(
                      height: 1,
                      thickness: 1,
                      color: PhoneColors.line,
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, _SettingsSpec spec) {
    final s = geometry.scale;
    return Material(
      color: PhoneColors.surface,
      child: InkWell(
        key: Key('phone-settings-${spec.keyName}'),
        onTap: () => Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: spec.builder)),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: math.max(48, 54 * s)),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 12 * s,
              vertical: 10 * s,
            ),
            child: Row(
              children: [
                Container(
                  width: 30 * s,
                  height: 30 * s,
                  decoration: BoxDecoration(
                    color: PhoneColors.surface2,
                    borderRadius: BorderRadius.circular(9 * s),
                  ),
                  alignment: Alignment.center,
                  child: Icon(spec.icon, size: 16 * s, color: PhoneColors.accent),
                ),
                SizedBox(width: 10 * s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        spec.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: PhoneColors.text,
                          fontSize: phoneFont(12.5, s),
                          fontWeight: FontWeight.w600,
                          height: 1.2,
                        ),
                      ),
                      SizedBox(height: 2 * s),
                      Text(
                        spec.subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: PhoneColors.muted,
                          fontSize: phoneFont(10.5, s, min: 11),
                          height: 1.25,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(width: 6 * s),
                Icon(
                  AppIcons.chevronRight,
                  size: 18 * s,
                  color: PhoneColors.muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static Widget _buildSetup(BuildContext context) => const SetupPage();
  static Widget _buildServerUrl(BuildContext context) => const ServerUrlPage();
  static Widget _buildPlugins(BuildContext context) => const PluginsPage();
  static Widget _buildOffline(BuildContext context) => const OfflineCachePage();
  static Widget _buildPlayback(BuildContext context) =>
      const PlaybackSettingsPage();
  static Widget _buildPicture(BuildContext context) =>
      const PictureSettingsPage();
  static Widget _buildSound(BuildContext context) => const SoundSettingsPage();
  static Widget _buildControls(BuildContext context) =>
      const ControlsMappingPage();
  static Widget _buildSystem(BuildContext context) => const SystemSettingsPage();
}
