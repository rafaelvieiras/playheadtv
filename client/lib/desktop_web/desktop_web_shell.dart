// Desktop-web shell: persistent nav rail, top bar, the Watch stage controls,
// the context rail, the Channels list and the grouped Settings root. The video
// itself is positioned by the player page above this layer; the shell never
// mounts or removes it.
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
import '../pages/settings_picture_page.dart';
import '../pages/settings_playback_page.dart';
import '../pages/settings_sound_page.dart';
import '../pages/settings_system_page.dart';
import '../pages/setup_page.dart';
import '../phone/phone_schedule.dart';
import '../playhead_api.dart';
import '../services/timeshift.dart';
import '../ui/desktop_web_layout.dart';
import '../ui/desktop_web_theme.dart';
import '../ui/ui_scale.dart';
import '../user_volume.dart';
import '../widgets/app_icons.dart';
import '../widgets/channel_logo.dart';
import 'desktop_web_components.dart';
import 'desktop_web_transport.dart';

class DesktopWebShellLayer extends StatefulWidget {
  final DesktopWebGeometry geometry;
  final ValueListenable<DesktopWebSection> section;
  final ValueChanged<DesktopWebSection> onSelectSection;
  final List<PlayheadChannel> channels;
  final ScheduleCache? cache;
  final String? currentChannelId;
  final PlayheadChannel? displayChannel;
  final String? programTitle;
  final void Function(int index) onTuneIndex;
  final ValueListenable<TimeshiftState> timeshift;
  final ValueListenable<UserVolumeState> userVolume;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onUserVolumeChanged;
  final VoidCallback onPreviousProgram;
  final VoidCallback onRewind;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onFastForward;
  final VoidCallback onNextProgram;
  final VoidCallback onGoLive;
  final VoidCallback onOpenSubtitles;
  final VoidCallback onOpenAudio;
  final VoidCallback onToggleDimmer;
  final VoidCallback onOpenDimmerLevel;
  final VoidCallback? onOpenInApp;
  final DateTime Function() now;

  const DesktopWebShellLayer({
    super.key,
    required this.geometry,
    required this.section,
    required this.onSelectSection,
    required this.channels,
    required this.cache,
    required this.currentChannelId,
    required this.displayChannel,
    this.programTitle,
    required this.onTuneIndex,
    required this.timeshift,
    required this.userVolume,
    required this.onToggleMute,
    required this.onUserVolumeChanged,
    required this.onPreviousProgram,
    required this.onRewind,
    required this.onTogglePlayPause,
    required this.onFastForward,
    required this.onNextProgram,
    required this.onGoLive,
    required this.onOpenSubtitles,
    required this.onOpenAudio,
    required this.onToggleDimmer,
    required this.onOpenDimmerLevel,
    this.onOpenInApp,
    this.now = DateTime.now,
  });

  @override
  State<DesktopWebShellLayer> createState() => _DesktopWebShellLayerState();
}

class _DesktopWebShellLayerState extends State<DesktopWebShellLayer> {
  late DateTime _now = widget.now();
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
  void didUpdateWidget(covariant DesktopWebShellLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cache != widget.cache) _bindCache();
    if (oldWidget.cache != widget.cache ||
        oldWidget.channels != widget.channels ||
        oldWidget.currentChannelId != widget.currentChannelId ||
        oldWidget.displayChannel?.id != widget.displayChannel?.id ||
        oldWidget.now != widget.now) {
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
      for (final channel in widget.channels)
        phoneChannelSchedule(widget.cache, channel, _now),
    ];
  }

  String _title(DesktopWebSection section) => switch (section) {
    DesktopWebSection.watch => 'Watch',
    DesktopWebSection.guide => 'Guide',
    DesktopWebSection.channels => 'Channels',
    DesktopWebSection.settings => 'Settings',
  };

  String _subtitle(DesktopWebSection section) {
    final display = widget.displayChannel;
    switch (section) {
      case DesktopWebSection.watch:
        if (display == null) return 'Tuning channels…';
        final title = widget.programTitle;
        return title != null && title.isNotEmpty
            ? '${display.number} · ${display.name} — $title'
            : '${display.number} · ${display.name}';
      case DesktopWebSection.guide:
        return 'Live schedule · ${widget.channels.length} channels';
      case DesktopWebSection.channels:
        final tuned = display == null ? '' : ' · ${display.number} tuned';
        return '${widget.channels.length} channels$tuned';
      case DesktopWebSection.settings:
        return 'Connection, player and device';
    }
  }

  @override
  Widget build(BuildContext context) {
    final geo = widget.geometry;
    return ValueListenableBuilder<DesktopWebSection>(
      valueListenable: widget.section,
      builder: (context, section, _) {
        return Stack(
          key: const Key('desktop-web-shell'),
          children: [
            const Positioned.fill(child: DesktopBackdrop()),
            Positioned.fromRect(
              rect: geo.navRect,
              child: DesktopNavRail(
                geometry: geo,
                section: section,
                onSelectSection: widget.onSelectSection,
                displayChannel: widget.displayChannel,
                programTitle: widget.programTitle,
              ),
            ),
            Positioned.fromRect(
              rect: geo.topBarRect,
              child: DesktopTopBar(
                geometry: geo,
                title: _title(section),
                subtitle: _subtitle(section),
                channel: section == DesktopWebSection.watch
                    ? widget.displayChannel
                    : null,
                showCloseGuide: section == DesktopWebSection.guide,
                onCloseGuide: () =>
                    widget.onSelectSection(DesktopWebSection.watch),
                onOpenInApp: widget.onOpenInApp,
                now: widget.now,
              ),
            ),
            if (section == DesktopWebSection.watch) ..._watchChildren(section),
            if (section == DesktopWebSection.channels)
              Positioned.fromRect(
                rect: geo.bodyRect,
                child: _ChannelsSection(
                  geometry: geo,
                  schedules: _schedules,
                  activeId: widget.displayChannel?.id ?? widget.currentChannelId,
                  onTuneIndex: widget.onTuneIndex,
                ),
              ),
            if (section == DesktopWebSection.settings)
              Positioned.fromRect(
                rect: geo.bodyRect,
                child: _SettingsSection(geometry: geo),
              ),
          ],
        );
      },
    );
  }

  List<Widget> _watchChildren(DesktopWebSection section) {
    final geo = widget.geometry;
    final rail = geo.railRect;
    final strip = geo.stripRect;
    return [
      Positioned.fromRect(
        rect: geo.transportRect,
        child: DesktopWebTransportBar(
          timeshift: widget.timeshift,
          userVolume: widget.userVolume,
          onToggleMute: widget.onToggleMute,
          onUserVolumeChanged: widget.onUserVolumeChanged,
          onPreviousProgram: widget.onPreviousProgram,
          onRewind: widget.onRewind,
          onTogglePlayPause: widget.onTogglePlayPause,
          onFastForward: widget.onFastForward,
          onNextProgram: widget.onNextProgram,
          onGoLive: widget.onGoLive,
        ),
      ),
      Positioned.fromRect(
        rect: geo.actionsRect,
        child: _ActionsRow(
          onOpenSubtitles: widget.onOpenSubtitles,
          onOpenAudio: widget.onOpenAudio,
          onToggleDimmer: widget.onToggleDimmer,
          onOpenDimmerLevel: widget.onOpenDimmerLevel,
        ),
      ),
      if (rail != null)
        Positioned.fromRect(
          rect: rail,
          child: _Rail(
            geometry: geo,
            agenda: _agenda,
            schedules: _schedules,
            displayChannel: widget.displayChannel,
            activeId: widget.displayChannel?.id ?? widget.currentChannelId,
            onTuneIndex: widget.onTuneIndex,
          ),
        ),
      if (strip != null)
        Positioned.fromRect(
          rect: strip,
          child: _ChannelStrip(
            geometry: geo,
            schedules: _schedules,
            activeId: widget.displayChannel?.id ?? widget.currentChannelId,
            onTuneIndex: widget.onTuneIndex,
          ),
        ),
    ];
  }
}

class _ActionsRow extends StatelessWidget {
  final VoidCallback onOpenSubtitles;
  final VoidCallback onOpenAudio;
  final VoidCallback onToggleDimmer;
  final VoidCallback onOpenDimmerLevel;

  const _ActionsRow({
    required this.onOpenSubtitles,
    required this.onOpenAudio,
    required this.onToggleDimmer,
    required this.onOpenDimmerLevel,
  });

  @override
  Widget build(BuildContext context) {
    final s = UiScale.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          DesktopActionButton(
            key: const Key('desktop-action-cc'),
            icon: AppIcons.captions,
            label: 'Subtitles',
            tooltip: 'Subtitles and captions',
            onTap: onOpenSubtitles,
          ),
          SizedBox(width: 7 * s),
          DesktopActionButton(
            key: const Key('desktop-action-audio'),
            icon: AppIcons.audioTrack,
            label: 'Audio',
            tooltip: 'Audio track',
            onTap: onOpenAudio,
          ),
          SizedBox(width: 7 * s),
          ValueListenableBuilder<bool>(
            valueListenable: Dimmer.active,
            builder: (context, dim, _) => DesktopActionButton(
              key: const Key('desktop-action-dimmer'),
              icon: AppIcons.dimmer,
              label: dim ? 'Dimmer on' : 'Dimmer',
              tooltip: dim ? 'Turn dimmer off' : 'Dim the picture',
              active: dim,
              onTap: onToggleDimmer,
            ),
          ),
          SizedBox(width: 7 * s),
          DesktopActionButton(
            key: const Key('desktop-action-level'),
            icon: AppIcons.sliders,
            label: 'Level',
            tooltip: 'Dimmer level',
            onTap: onOpenDimmerLevel,
          ),
        ],
      ),
    );
  }
}

class _Rail extends StatefulWidget {
  final DesktopWebGeometry geometry;
  final List<PhoneProgramRow> agenda;
  final List<PhoneChannelSchedule> schedules;
  final PlayheadChannel? displayChannel;
  final String? activeId;
  final void Function(int index) onTuneIndex;

  const _Rail({
    required this.geometry,
    required this.agenda,
    required this.schedules,
    required this.displayChannel,
    required this.activeId,
    required this.onTuneIndex,
  });

  @override
  State<_Rail> createState() => _RailState();
}

class _RailState extends State<_Rail> {
  final _channelScroll = ScrollController();
  final _rowKeys = <String, GlobalKey>{};
  String? _lastCenteredId;
  double? _lastCenteredViewport;
  bool _centerScheduled = false;

  @override
  void initState() {
    super.initState();
    _scheduleCenter();
  }

  @override
  void didUpdateWidget(covariant _Rail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeId != widget.activeId) _scheduleCenter();
  }

  @override
  void dispose() {
    _channelScroll.dispose();
    super.dispose();
  }

  /// Centers the active row once per active id and per channel-viewport height.
  /// The channel viewport shrinks and grows as the agenda above it fills in or
  /// changes rows; a center computed while it was taller would leave the active
  /// row at the edge (or clipped) after the agenda settles. A rebuild with the
  /// same active id and height (the 20 s ticker) does nothing, so a manual
  /// scroll is never pulled back.
  void _scheduleCenter() {
    if (_centerScheduled) return;
    _centerScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _centerScheduled = false;
      if (!mounted) return;
      final id = widget.activeId;
      if (id == null || !_channelScroll.hasClients) return;
      final viewport = _channelScroll.position.viewportDimension;
      if (_lastCenteredId == id && _lastCenteredViewport == viewport) return;
      final rowContext = _rowKeys[id]?.currentContext;
      if (rowContext == null) return;
      _lastCenteredId = id;
      _lastCenteredViewport = viewport;
      Scrollable.ensureVisible(
        rowContext,
        alignment: 0.5,
        duration: Duration.zero,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    _scheduleCenter();
    final s = widget.geometry.scale;
    final gap = 16 * s;
    return LayoutBuilder(
      builder: (context, constraints) {
        final total = constraints.maxHeight;
        final bounded = total.isFinite;
        final minChannels = math.min(
          140 * s,
          bounded ? math.max(0.0, total) : 140 * s,
        );
        final agendaMax = bounded
            ? math.max(0.0, total - gap - minChannels)
            : double.infinity;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: agendaMax),
              child: SingleChildScrollView(
                key: const Key('desktop-rail-agenda-scroll'),
                padding: EdgeInsets.zero,
                child: _AgendaCard(
                  agenda: widget.agenda,
                  displayChannel: widget.displayChannel,
                  geometry: widget.geometry,
                ),
              ),
            ),
            if (!bounded || total > gap) SizedBox(height: gap),
            Expanded(
              child: _ChannelListCard(
                geometry: widget.geometry,
                schedules: widget.schedules,
                activeId: widget.activeId,
                onTuneIndex: widget.onTuneIndex,
                controller: _channelScroll,
                rowKeyFor: (id) => _rowKeys.putIfAbsent(id, GlobalKey.new),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _AgendaCard extends StatelessWidget {
  final List<PhoneProgramRow> agenda;
  final PlayheadChannel? displayChannel;
  final DesktopWebGeometry geometry;

  const _AgendaCard({
    required this.agenda,
    required this.displayChannel,
    required this.geometry,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    final display = displayChannel;
    final current = agenda.isNotEmpty && agenda.first.isCurrent ? agenda.first : null;
    final rangeStart = agenda.isNotEmpty ? agenda.first.start : null;
    final rangeEnd = agenda.isNotEmpty ? agenda.first.end : null;
    final heading = display == null
        ? null
        : Text(
            'TODAY ON ${display.number} · ${display.name.toUpperCase()}',
            key: const Key('desktop-agenda-heading'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AdminColors.text,
              fontSize: desktopFont(11.5, s),
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              height: 1.2,
            ),
          );
    final agendaLogo = display == null
        ? null
        : channelLogoNode(
            display,
            height: 20 * s,
            maxWidth: 84 * s,
            imageKey: const Key('desktop-agenda-logo'),
          );
    return Container(
      key: const Key('desktop-agenda-card'),
      padding: EdgeInsets.all(14 * s),
      decoration: BoxDecoration(
        color: AdminColors.surface,
        borderRadius: BorderRadius.circular(14 * s),
        border: Border.all(color: AdminColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DesktopSectionTitle(
            'On now',
            trailing: current == null ? null : 'NOW',
          ),
          SizedBox(height: 8 * s),
          if (display == null || agenda.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 10 * s),
              child: Text(
                display == null
                    ? 'Tuning channels…'
                    : 'No schedule data yet for this channel.',
                style: TextStyle(
                  color: AdminColors.muted,
                  fontSize: desktopFont(12, s),
                ),
              ),
            )
          else ...[
            if (agendaLogo == null)
              heading!
            else
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  agendaLogo,
                  SizedBox(width: 8 * s),
                  Expanded(child: heading!),
                ],
              ),
            if (rangeStart != null && rangeEnd != null) ...[
              SizedBox(height: 3 * s),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(AppIcons.clock, size: 15 * s, color: AdminColors.muted),
                  SizedBox(width: 5 * s),
                  Flexible(
                    child: Text(
                      '${phoneHhmm(rangeStart)} – ${phoneHhmm(rangeEnd)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AdminColors.muted,
                        fontSize: desktopFont(11.5, s),
                        fontWeight: FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ],
            SizedBox(height: 10 * s),
            for (var i = 0; i < agenda.length; i++) ...[
              _AgendaRow(row: agenda[i], index: i, scale: s),
              if (i != agenda.length - 1)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 8 * s),
                  child: const Divider(height: 1, thickness: 1, color: AdminColors.line),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

class _AgendaRow extends StatelessWidget {
  final PhoneProgramRow row;
  final int index;
  final double scale;

  const _AgendaRow({required this.row, required this.index, required this.scale});

  @override
  Widget build(BuildContext context) {
    final s = scale;
    return Column(
      key: Key('desktop-agenda-row-$index'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 42 * s,
              child: Text(
                phoneHhmm(row.start),
                style: TextStyle(
                  color: row.isCurrent ? AdminColors.accent : AdminColors.muted,
                  fontSize: desktopFont(11, s),
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          row.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AdminColors.text,
                            fontSize: desktopFont(12.5, s),
                            fontWeight: FontWeight.w700,
                            height: 1.2,
                          ),
                        ),
                      ),
                      if (row.isCurrent) ...[
                        SizedBox(width: 6 * s),
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 6 * s,
                            vertical: 2 * s,
                          ),
                          decoration: BoxDecoration(
                            color: AdminColors.surface2,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: AdminColors.lineStrong),
                          ),
                          child: Text(
                            'NOW',
                            style: TextStyle(
                              color: AdminColors.accent,
                              fontSize: desktopFont(9.5, s, min: 10),
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (row.meta.isNotEmpty) ...[
                    SizedBox(height: 2 * s),
                    Text(
                      row.meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AdminColors.muted,
                        fontSize: desktopFont(11, s),
                      ),
                    ),
                  ],
                  if (row.isCurrent) ...[
                    SizedBox(height: 6 * s),
                    DesktopProgressBar(value: row.progress, height: 3),
                  ],
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ChannelListCard extends StatelessWidget {
  final DesktopWebGeometry geometry;
  final List<PhoneChannelSchedule> schedules;
  final String? activeId;
  final void Function(int index) onTuneIndex;
  final ScrollController controller;
  final GlobalKey Function(String id) rowKeyFor;

  const _ChannelListCard({
    required this.geometry,
    required this.schedules,
    required this.activeId,
    required this.onTuneIndex,
    required this.controller,
    required this.rowKeyFor,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    return LayoutBuilder(
      builder: (context, constraints) {
        final showTitle = constraints.maxHeight >= 32 * s;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showTitle) ...[
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 2 * s),
                child: DesktopSectionTitle(
                  'Channels',
                  trailing: '${schedules.length} channels',
                ),
              ),
              SizedBox(height: 8 * s),
            ],
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: AdminColors.surface,
                  borderRadius: BorderRadius.circular(14 * s),
                  border: Border.all(color: AdminColors.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: SingleChildScrollView(
                  key: const Key('desktop-rail-scroll'),
                  controller: controller,
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      for (var i = 0; i < schedules.length; i++) ...[
                        KeyedSubtree(
                          key: rowKeyFor(schedules[i].channel.id),
                          child: _ChannelRow(
                            key: Key('desktop-rail-channel-${schedules[i].channel.id}'),
                            logoKey: Key('desktop-rail-channel-logo-${schedules[i].channel.id}'),
                            schedule: schedules[i],
                            active: schedules[i].channel.id == activeId,
                            onTap: () => onTuneIndex(i),
                            dense: true,
                          ),
                        ),
                        if (i != schedules.length - 1)
                          const Divider(height: 1, thickness: 1, color: AdminColors.line),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ChannelRow extends StatefulWidget {
  final PhoneChannelSchedule schedule;
  final bool active;
  final VoidCallback onTap;
  final bool dense;
  final bool showNext;
  final Key? logoKey;

  const _ChannelRow({
    super.key,
    required this.schedule,
    required this.active,
    required this.onTap,
    this.dense = false,
    this.showNext = false,
    this.logoKey,
  });

  @override
  State<_ChannelRow> createState() => _ChannelRowState();
}

class _ChannelRowState extends State<_ChannelRow> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final s = UiScale.of(context);
    final schedule = widget.schedule;
    final channel = schedule.channel;
    final current = schedule.current;
    final showNext = widget.showNext && schedule.nextTitle != null;
    final minHeight = widget.dense ? 54.0 : 64.0;
    final logo = channelLogoNode(
      channel,
      height: widget.dense ? 24 * s : 30 * s,
      maxWidth: widget.dense ? 56 * s : 88 * s,
      imageKey: widget.logoKey ?? ValueKey('channel-row-logo-${channel.id}'),
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        onFocusChange: (v) => setState(() => _focused = v),
        child: Material(
          color: widget.active
              ? AdminColors.surface2
              : (_hovered ? AdminColors.hoverSurface : AdminColors.surface),
          child: InkWell(
            onTap: widget.onTap,
            focusColor: Colors.transparent,
            hoverColor: Colors.transparent,
            child: Container(
              constraints: BoxConstraints(minHeight: math.max(minHeight, minHeight * s)),
              decoration: BoxDecoration(
                border: _focused
                    ? const Border(
                        left: BorderSide(color: AdminColors.accent, width: 2),
                      )
                    : widget.active
                    ? const Border(
                        left: BorderSide(color: AdminColors.accent, width: 3),
                      )
                    : null,
              ),
              padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 8 * s),
              child: Row(
                children: [
                  Container(
                    width: 36 * s,
                    height: 26 * s,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: widget.active ? AdminColors.accent : AdminColors.surface2,
                      borderRadius: BorderRadius.circular(7 * s),
                    ),
                    child: Text(
                      '${channel.number}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: widget.active
                            ? AdminColors.onPrimary
                            : AdminColors.primary,
                        fontSize: desktopFont(11, s),
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  SizedBox(width: 9 * s),
                  SizedBox(
                    width: (widget.dense ? 44 : 64) * s,
                    height: (widget.dense ? 26 : 32) * s,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: logo ??
                          Icon(
                            AppIcons.channels,
                            size: (widget.dense ? 17 : 20) * s,
                            color: AdminColors.muted.withValues(alpha: 0.5),
                          ),
                    ),
                  ),
                  SizedBox(width: 9 * s),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                channel.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AdminColors.text,
                                  fontSize: desktopFont(widget.dense ? 12 : 13, s),
                                  fontWeight: FontWeight.w700,
                                  height: 1.2,
                                ),
                              ),
                            ),
                            if (widget.active && widget.dense) ...[
                              SizedBox(width: 6 * s),
                              Text(
                                'ON AIR',
                                style: TextStyle(
                                  color: AdminColors.accent,
                                  fontSize: desktopFont(9.5, s, min: 10),
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.6,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (current != null) ...[
                          SizedBox(height: 2 * s),
                          Text(
                            current.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AdminColors.muted,
                              fontSize: desktopFont(11, s),
                              height: 1.2,
                            ),
                          ),
                          SizedBox(height: 4 * s),
                          DesktopProgressBar(value: current.progress, height: 2.5),
                        ] else if (showNext) ...[
                          SizedBox(height: 2 * s),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                AppIcons.skipNext,
                                size: 14 * s,
                                color: AdminColors.muted,
                              ),
                              SizedBox(width: 5 * s),
                              Flexible(
                                child: Text(
                                  schedule.nextTitle!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AdminColors.muted,
                                    fontSize: desktopFont(11, s),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (!widget.dense && showNext) ...[
                          SizedBox(height: 2 * s),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                AppIcons.clock,
                                size: 13 * s,
                                color: AdminColors.muted,
                              ),
                              SizedBox(width: 4 * s),
                              Flexible(
                                child: Text(
                                  '${phoneHhmm(schedule.nextStart!)} · ${schedule.nextTitle!}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AdminColors.muted,
                                    fontSize: desktopFont(10.5, s),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (!widget.dense) ...[
                    SizedBox(width: 8 * s),
                    if (widget.active)
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: 8 * s,
                          vertical: 4 * s,
                        ),
                        decoration: BoxDecoration(
                          color: AdminColors.surface2,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AdminColors.accent),
                        ),
                        child: Text(
                          'ON AIR',
                          style: TextStyle(
                            color: AdminColors.accent,
                            fontSize: desktopFont(10, s, min: 10.5),
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.5,
                          ),
                        ),
                      )
                    else
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (current != null) ...[
                            Icon(
                              AppIcons.clock,
                              size: 14 * s,
                              color: AdminColors.muted,
                            ),
                            SizedBox(width: 4 * s),
                          ],
                          Text(
                            current != null ? phoneHhmm(current.end) : '',
                            style: TextStyle(
                              color: AdminColors.muted,
                              fontSize: desktopFont(11, s),
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChannelStrip extends StatelessWidget {
  final DesktopWebGeometry geometry;
  final List<PhoneChannelSchedule> schedules;
  final String? activeId;
  final void Function(int index) onTuneIndex;

  const _ChannelStrip({
    required this.geometry,
    required this.schedules,
    required this.activeId,
    required this.onTuneIndex,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    if (schedules.isEmpty) {
      return Center(
        child: Text(
          'Loading channels…',
          style: TextStyle(color: AdminColors.muted, fontSize: desktopFont(12, s)),
        ),
      );
    }
    final activeIndex = schedules.indexWhere((x) => x.channel.id == activeId);
    final start = activeIndex < 0 ? 0 : activeIndex;
    final ordered = [
      for (var i = 0; i < schedules.length; i++)
        (i: (start + i) % schedules.length, schedule: schedules[(start + i) % schedules.length]),
    ];
    return ListView.separated(
      key: const Key('desktop-channel-strip'),
      scrollDirection: Axis.horizontal,
      itemCount: ordered.length,
      separatorBuilder: (_, _) => SizedBox(width: 10 * s),
      itemBuilder: (context, i) {
        final entry = ordered[i];
        final schedule = entry.schedule;
        final active = schedule.channel.id == activeId;
        final current = schedule.current;
        final logo = channelLogoNode(
          schedule.channel,
          height: 18 * s,
          maxWidth: 48 * s,
          imageKey: Key('desktop-strip-logo-${schedule.channel.id}'),
        );
        return SizedBox(
          width: 148 * s,
          child: DesktopPressable(
            key: Key('desktop-strip-channel-${schedule.channel.id}'),
            onTap: () => onTuneIndex(entry.i),
            selected: active,
            semanticLabel: 'Channel ${schedule.channel.number} ${schedule.channel.name}',
            borderRadius: BorderRadius.circular(12 * s),
            padding: EdgeInsets.all(10 * s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '${schedule.channel.number}',
                      style: TextStyle(
                        color: active ? AdminColors.accent : AdminColors.muted,
                        fontSize: desktopFont(11, s),
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    SizedBox(width: 6 * s),
                    SizedBox(
                      width: 30 * s,
                      height: 18 * s,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: logo ??
                            Icon(
                              AppIcons.channels,
                              size: 13 * s,
                              color: AdminColors.muted.withValues(alpha: 0.5),
                            ),
                      ),
                    ),
                    const Spacer(),
                    if (active)
                      Text(
                        'ON AIR',
                        style: TextStyle(
                          color: AdminColors.accent,
                          fontSize: desktopFont(9, s, min: 10),
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                        ),
                      ),
                  ],
                ),
                SizedBox(height: 4 * s),
                Text(
                  schedule.channel.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AdminColors.text,
                    fontSize: desktopFont(12, s),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 3 * s),
                Text(
                  current?.title ?? schedule.nextTitle ?? 'No schedule data',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AdminColors.muted,
                    fontSize: desktopFont(10.5, s),
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ChannelsSection extends StatelessWidget {
  final DesktopWebGeometry geometry;
  final List<PhoneChannelSchedule> schedules;
  final String? activeId;
  final void Function(int index) onTuneIndex;

  const _ChannelsSection({
    required this.geometry,
    required this.schedules,
    required this.activeId,
    required this.onTuneIndex,
  });

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    final horizontal = geometry.padding;
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontal, 20 * s, horizontal, 20 * s),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 1040 * s),
          child: Container(
            key: const Key('desktop-channels-list'),
            decoration: BoxDecoration(
              color: AdminColors.surface,
              borderRadius: BorderRadius.circular(14 * s),
              border: Border.all(color: AdminColors.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: schedules.isEmpty
                ? Center(
                    child: Text(
                      'No channels available yet.',
                      style: TextStyle(
                        color: AdminColors.muted,
                        fontSize: desktopFont(12, s),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: EdgeInsets.zero,
                    itemCount: schedules.length,
                    separatorBuilder: (_, _) =>
                        const Divider(height: 1, thickness: 1, color: AdminColors.line),
                    itemBuilder: (context, i) => _ChannelRow(
                      key: Key('desktop-channel-row-${schedules[i].channel.id}'),
                      logoKey: Key('desktop-channel-row-logo-${schedules[i].channel.id}'),
                      schedule: schedules[i],
                      active: schedules[i].channel.id == activeId,
                      onTap: () => onTuneIndex(i),
                      showNext: true,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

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

class _SettingsSection extends StatelessWidget {
  final DesktopWebGeometry geometry;

  const _SettingsSection({required this.geometry});

  @override
  Widget build(BuildContext context) {
    final s = geometry.scale;
    final groups = <(String, List<_SettingsSpec>)>[
      (
        'Connection',
        const [
          _SettingsSpec(
            keyName: 'settings-connection-tile',
            icon: AppIcons.connection,
            title: 'Connection',
            subtitle: 'Media server and Playhead TV addresses',
            builder: _buildSetup,
          ),
          _SettingsSpec(
            keyName: 'settings-server-tile',
            icon: AppIcons.server,
            title: 'Server',
            subtitle: 'Change server or pair this device again',
            builder: _buildServerUrl,
          ),
          _SettingsSpec(
            keyName: 'settings-plugins-tile',
            icon: AppIcons.plugin,
            title: 'Plugins',
            subtitle: 'Content sources outside the media server',
            builder: _buildPlugins,
          ),
          _SettingsSpec(
            keyName: 'settings-offline-tile',
            icon: AppIcons.offlineCache,
            title: 'Offline cache',
            subtitle: 'Saved guide and images for offline playback',
            builder: _buildOffline,
          ),
        ],
      ),
      (
        'Player',
        const [
          _SettingsSpec(
            keyName: 'settings-playback-tile',
            icon: AppIcons.play,
            title: 'Playback',
            subtitle: 'Preload, channel change, guide picks and browser playback',
            builder: _buildPlayback,
          ),
          _SettingsSpec(
            keyName: 'settings-picture-tile',
            icon: AppIcons.interfaceSize,
            title: 'Picture & overlays',
            subtitle: 'Interface size, banner, clock, dimmer and animations',
            builder: _buildPicture,
          ),
          _SettingsSpec(
            keyName: 'settings-sound-tile',
            icon: AppIcons.volume,
            title: 'Sound',
            subtitle: 'Level the channels and loudness limits',
            builder: _buildSound,
          ),
        ],
      ),
      (
        'Device',
        const [
          _SettingsSpec(
            keyName: 'settings-controls-tile',
            icon: AppIcons.controls,
            title: 'Remap controls',
            subtitle: 'Keyboard, remote and gamepad bindings',
            builder: _buildControls,
          ),
          _SettingsSpec(
            keyName: 'settings-system-tile',
            icon: AppIcons.settings,
            title: 'System',
            subtitle: 'Full screen, log level and diagnostics',
            builder: _buildSystem,
          ),
        ],
      ),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(
        geometry.padding,
        16 * s,
        geometry.padding,
        20 * s,
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 920 * s),
          child: ListView(
            key: const Key('settings-page'),
            padding: EdgeInsets.zero,
            children: [
              for (final (label, specs) in groups) ...[
                Padding(
                  padding: EdgeInsets.fromLTRB(4 * s, 10 * s, 4 * s, 6 * s),
                  child: Text(
                    label.toUpperCase(),
                    style: TextStyle(
                      color: AdminColors.muted,
                      fontSize: desktopFont(10.5, s, min: 11),
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                Container(
                  decoration: BoxDecoration(
                    color: AdminColors.surface,
                    borderRadius: BorderRadius.circular(14 * s),
                    border: Border.all(color: AdminColors.line),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (var i = 0; i < specs.length; i++) ...[
                        _SettingsRow(spec: specs[i], scale: s),
                        if (i != specs.length - 1)
                          const Divider(
                            height: 1,
                            thickness: 1,
                            color: AdminColors.line,
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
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

class _SettingsRow extends StatelessWidget {
  final _SettingsSpec spec;
  final double scale;

  const _SettingsRow({required this.spec, required this.scale});

  @override
  Widget build(BuildContext context) {
    final s = scale;
    return DesktopPressable(
      key: Key(spec.keyName),
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: spec.builder)),
      borderRadius: BorderRadius.zero,
      borderColor: AdminColors.surface,
      color: AdminColors.surface,
      constraints: BoxConstraints(minHeight: math.max(56, 56 * s)),
      padding: EdgeInsets.symmetric(horizontal: 14 * s, vertical: 10 * s),
      semanticLabel: spec.title,
      child: Row(
        children: [
          Container(
            width: 32 * s,
            height: 32 * s,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AdminColors.surface2,
              borderRadius: BorderRadius.circular(9 * s),
            ),
            child: Icon(spec.icon, size: 17 * s, color: AdminColors.accent),
          ),
          SizedBox(width: 11 * s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  spec.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AdminColors.text,
                    fontSize: desktopFont(13, s),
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
                    color: AdminColors.muted,
                    fontSize: desktopFont(11.5, s),
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: 8 * s),
          Icon(AppIcons.chevronRight, size: 18 * s, color: AdminColors.muted),
        ],
      ),
    );
  }
}
