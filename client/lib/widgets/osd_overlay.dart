// Channel OSD: the info bar shown over the video — channel logo, program
// title, `number · name · start–end`, stream chips, the transport control
// row, a progress bar, the CC / audio-track buttons and a "Channels" section
// with the most recently watched channels for quick access. Clock (local time + when the current program ends) sits in the
// top-right corner.
//
// Same non-setState convention as widgets/epg_overlay.dart: the parent
// (_ChannelPlayerPageState in main.dart) shows/hides it through a
// ValueNotifier<bool> + ValueListenableBuilder, never setState — see
// AGENTS.md's GL-texture gotcha. This widget only owns its own ticker (the
// progress bar and clock) and its own focus state.
//
// Focus mode (6-button baseline): while the OSD is merely displayed (auto-show
// at channel start/switch) it is passive and Up/Down still switch channel.
// Select shows it and arms it; the first arrow after that turns on `focusMode`
// (a second Select instead opens the full EPG). In focus mode the parent
// relays the raw arrows to `move` and Select to `activateFocused`, and the
// focused control is outlined.
// Controls that do nothing yet (play/pause, previous/next, rewind/fast-
// forward) are rendered dimmed and skipped by focus.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../video/video_engine.dart';

import '../cache/offline_runtime.dart';
import '../dimmer.dart';
import '../log/diag.dart';
import '../osd_subject.dart';
import '../services/timeshift.dart';
import '../ui/form_factor.dart';
import '../ui/osd_metrics.dart';
import '../ui/ui_scale.dart';
import 'app_icons.dart';
import 'art_image.dart';
import 'channel_logo.dart';

/// A recently watched channel offered in the OSD's "Channels" section.
class OsdChannelShortcut {
  final String id;
  final int number;
  final String name;
  final String? artUrl;
  const OsdChannelShortcut({required this.id, required this.number, required this.name, this.artUrl});
}

// Focus items are plain strings: the two track buttons, then one entry per
// recent channel (`channel:<id>`).
const _captions = 'captions';
const _audio = 'audio';
// The dimmer toggle, and (only while dimmed) its level chip: Select on the
// chip opens the level dialog, the 6-button way to it from the OSD.
const _dimmer = 'dimmer';
// The on-screen log toggle: only drawn by a build that carries the log (the
// log peek define), so a plain release has no such control.
const _debugLog = 'debug-log';
const _dimmerLevel = 'dimmer-level';
const _channelPrefix = 'channel:';
// Transport controls (issue #18): play/pause, previous/next program, rewind
// and fast-forward, plus the Back to Live escape hatch while off-live.
const _playPause = 'play-pause';
const _previousProgram = 'previous-program';
const _nextProgram = 'next-program';
const _rewind = 'rewind';
const _fastForward = 'fast-forward';
const _goLive = 'go-live';

class ChannelOsd extends StatefulWidget {
  final int channelNumber;
  final String channelName;
  final String? channelArtUrl;
  // The image id of the channel's uploaded logo, drawn in place of the channel
  // name (null: the name is printed, with the guide art in the leading badge).
  final String? channelLogoImageId;
  final String itemLabel;
  final String? nextItemLabel;
  final DateTime startAt;
  final DateTime endAt;
  // When true, the progress bar and the time readout run on the wall clock
  // across the displayed span [startAt, endAt] (a program plus its filler, as
  // the guide draws it) instead of following the clip on air.
  final bool progressByClock;
  // Re-reads what the OSD describes on every tick, so a subject that changes
  // with the clock (a tail past its attribution cap becomes the channel's)
  // updates without the parent rebuilding. When given, it wins over the
  // item/next/start/end props above, which stay as the fallback.
  final OsdSubject? Function()? resolveSubject;
  // Where the picture is in the schedule (see main.dart `_picturePlayhead`):
  // the progress bar and the elapsed time follow it, so a program that begins
  // reads 0:00 even when the wall clock is a little ahead of the picture. Null
  // result (or no callback): the wall clock.
  final DateTime? Function()? playhead;
  final VideoPlayback? controller;
  final ValueListenable<bool> focusMode;
  /// Null keeps the transport row in its old dimmed, unwired test state.
  final ValueListenable<TimeshiftState>? timeshift;
  final VoidCallback? onTogglePlayPause;
  final VoidCallback? onRewind;
  final VoidCallback? onFastForward;
  final VoidCallback? onPreviousProgram;
  final VoidCallback? onNextProgram;
  final VoidCallback? onGoLive;
  final VoidCallback onOpenSubtitles;
  final VoidCallback onOpenAudio;
  final VoidCallback onToggleDimmer;
  final VoidCallback onOpenDimmerLevel;
  // The on-screen log toggle (log peek builds only): whether to draw it at
  // all, whether it is currently on, and what a Select does. A null visibility
  // means "no such build", and the control is skipped.
  final bool showDebugLogButton;
  final ValueListenable<bool>? debugLogVisible;
  final VoidCallback? onToggleDebugLog;
  final List<OsdChannelShortcut> recentChannels;
  final void Function(String channelId) onSelectChannel;

  /// The wall clock; tests pass a fixed one.
  final DateTime Function() now;

  /// Whether the OSD is on screen. The timer below keeps the progress bar live,
  /// and it has no business rebuilding an OSD at zero opacity twice a second for
  /// a whole evening: measured on a TV box, that was the frame the picture lost
  /// once a second. Null means always (the tests and the embedded uses).
  final ValueListenable<bool>? visible;

  /// Whether the full-screen guide is open. The guide covers the OSD (90%
  /// scrim), so fading two layers out behind it is work nobody sees; when this
  /// flips true while the guide opens, the OSD hides in the same frame.
  final ValueListenable<bool>? guideOpen;

  const ChannelOsd({
    required Key key,
    required this.channelNumber,
    required this.channelName,
    required this.channelArtUrl,
    this.channelLogoImageId,
    required this.itemLabel,
    required this.nextItemLabel,
    required this.startAt,
    required this.endAt,
    this.progressByClock = false,
    this.resolveSubject,
    this.playhead,
    this.positionOffset,
    required this.controller,
    required this.focusMode,
    this.timeshift,
    this.onTogglePlayPause,
    this.onRewind,
    this.onFastForward,
    this.onPreviousProgram,
    this.onNextProgram,
    this.onGoLive,
    required this.onOpenSubtitles,
    required this.onOpenAudio,
    required this.onToggleDimmer,
    required this.onOpenDimmerLevel,
    this.visible,
    this.guideOpen,
    this.showDebugLogButton = false,
    this.debugLogVisible,
    this.onToggleDebugLog,
    required this.recentChannels,
    required this.onSelectChannel,
    this.now = DateTime.now,
  }) : super(key: key);

  /// Where the playback started inside the item, read on every build: a
  /// callback, not a value, because this widget is built once and kept across
  /// the player's rebuilds (AGENTS.md, "Client app structure") — a value passed
  /// at construction would stay at whatever it was on the first frame.
  final Duration Function()? positionOffset;

  @override
  State<ChannelOsd> createState() => ChannelOsdState();
}

/// The position the OSD shows. A playback whose source already began at an
/// offset reports its position from that stream's own zero, so the offset is
/// added back and the result never runs past the end.
Duration osdPosition({required Duration engine, required Duration offset, required Duration duration}) {
  final sum = engine + offset;
  if (sum.isNegative) return Duration.zero;
  if (duration > Duration.zero && sum > duration) return duration;
  return sum;
}

class ChannelOsdState extends State<ChannelOsd> {
  // Pixels at 1080p scaled to this screen (the app-wide UiScale). Reading it
  // subscribes only this widget, never the player page.
  double _u(double px) => context.ui(px);

  // This family's design units (lib/ui/osd_metrics.dart). Read from the
  // inherited scope, so only this widget rebuilds when either changes.
  OsdMetrics get _m => OsdMetrics.of(context.formFactor);

  /// A design size with this family's touch floor. Zero on a television, so a
  /// control keeps exactly the box it had before the phone existed.
  double _tap(double px) => context.uiTouch(px, min: _m.minTapTarget);

  Timer? _tickTimer;
  String? _focused;

  // The clock, progress and status are the only things that change every tick.
  // They listen to this counter, so a 2 Hz tick does not rebuild the header,
  // the transport, the channel cards or their images (the whole overlay used
  // to rebuild twice a second while visible, which cost the TV a frame).
  final ValueNotifier<int> _tick = ValueNotifier<int>(0);
  String _stateSignature = '';

  @override
  void initState() {
    super.initState();
    widget.focusMode.addListener(_onFocusModeChanged);
    widget.timeshift?.addListener(_onTimeshiftChanged);
    Dimmer.active.addListener(_onDimmerChanged);
    Dimmer.level.addListener(_onDimmerChanged);
    widget.visible?.addListener(_onVisibilityChanged);
    if (widget.visible?.value ?? true) _startTicker();
  }

  void _startTicker() {
    _tickTimer?.cancel();
    _tickTimer = Timer.periodic(const Duration(milliseconds: 500), (_) => _onTick());
  }

  void _onVisibilityChanged() {
    if (widget.visible?.value ?? true) {
      _startTicker();
      _onTick();
    } else {
      _tickTimer?.cancel();
      _tickTimer = null;
    }
  }

  void _onTick() {
    if (!mounted) return;
    final next = _currentSignature();
    if (next != _stateSignature) {
      setState(() => _stateSignature = next);
    } else {
      _tick.value++;
    }
  }

  String _signatureOf(OsdSubject? subject, List<List<String>> rows, List<String> chips) =>
      '${subject?.channelOnly}|${subject?.key}|${subject?.program.displayTitle}|'
      '${subject?.start.millisecondsSinceEpoch}|${subject?.end.millisecondsSinceEpoch}|'
      '${subject?.next?.displayTitle}|${rows.map((r) => r.join(',')).join(';')}|${chips.join(',')}|'
      '${widget.debugLogVisible?.value}|$_offLive';

  String _currentSignature() {
    final subject = widget.resolveSubject?.call();
    return _signatureOf(subject, _rows(), _chips());
  }

  @visibleForTesting
  int get debugTickCount => _tick.value;

  // Repaints the dimmer button/chip. Only this widget rebuilds, never the page.
  void _onDimmerChanged() {
    if (mounted) setState(() {});
  }

  void _onTimeshiftChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(ChannelOsd oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusMode != widget.focusMode) {
      oldWidget.focusMode.removeListener(_onFocusModeChanged);
      widget.focusMode.addListener(_onFocusModeChanged);
    }
    if (oldWidget.timeshift != widget.timeshift) {
      oldWidget.timeshift?.removeListener(_onTimeshiftChanged);
      widget.timeshift?.addListener(_onTimeshiftChanged);
    }
    if (oldWidget.visible != widget.visible) {
      oldWidget.visible?.removeListener(_onVisibilityChanged);
      widget.visible?.addListener(_onVisibilityChanged);
      if (widget.visible?.value ?? true) {
        _startTicker();
      } else {
        _tickTimer?.cancel();
        _tickTimer = null;
      }
    }
  }

  @override
  void dispose() {
    widget.focusMode.removeListener(_onFocusModeChanged);
    widget.timeshift?.removeListener(_onTimeshiftChanged);
    Dimmer.active.removeListener(_onDimmerChanged);
    Dimmer.level.removeListener(_onDimmerChanged);
    widget.visible?.removeListener(_onVisibilityChanged);
    _tickTimer?.cancel();
    _tick.dispose();
    super.dispose();
  }

  // Entering focus mode starts on the first available control; leaving it
  // clears the outline.
  void _onFocusModeChanged() {
    setState(() => _focused = widget.focusMode.value ? _rows().firstOrNull?.firstOrNull : null);
  }

  bool get _offLive => widget.timeshift?.value.isOffLive ?? false;

  List<String> _transportItems() {
    if (!_m.transportRow) return const [];
    return [
      if (widget.onTogglePlayPause != null) _playPause,
      if (widget.onPreviousProgram != null) _previousProgram,
      if (widget.onRewind != null) _rewind,
      if (widget.onFastForward != null) _fastForward,
      if (widget.onNextProgram != null) _nextProgram,
      if (_offLive && widget.onGoLive != null) _goLive,
    ];
  }

  // Focusable rows, top to bottom: transport (when wired), [CC, audio], then
  // the recent channels. CC needs a real subtitle track and audio needs a
  // real choice (>1 track).
  List<List<String>> _rows() {
    final tracks = widget.controller == null
        ? MediaTracks.none
        : effectiveTracksOf(widget.controller!);
    final hasSubtitles = tracks.subtitle.isNotEmpty;
    final hasAudioChoice = tracks.audio.length > 1;
    final transport = _transportItems();
    return [
      if (transport.isNotEmpty) transport,
      [
        if (hasSubtitles) _captions,
        if (hasAudioChoice) _audio,
        _dimmer,
        if (Dimmer.active.value) _dimmerLevel,
        if (widget.showDebugLogButton && widget.debugLogVisible != null) _debugLog,
      ],
      [for (final c in widget.recentChannels) '$_channelPrefix${c.id}'],
    ].where((r) => r.isNotEmpty).toList();
  }

  /// Relayed by the parent from raw arrow keys while in focus mode.
  void move(int dx, int dy) {
    final rows = _rows();
    if (rows.isEmpty) return;
    var row = rows.indexWhere((r) => r.contains(_focused));
    if (row < 0) row = 0;
    var col = rows[row].indexOf(_focused ?? rows[row].first);
    if (col < 0) col = 0;
    if (dy != 0) {
      row = (row + dy).clamp(0, rows.length - 1);
      col = col.clamp(0, rows[row].length - 1);
    } else {
      col = (col + dx).clamp(0, rows[row].length - 1);
    }
    setState(() => _focused = rows[row][col]);
  }

  /// Whether the dimmer toggle holds the focus (its Select also has a hold
  /// gesture, handled by the parent).
  bool get dimmerFocused => widget.focusMode.value && _focused == _dimmer;

  /// Relayed by the parent on Select while in focus mode.
  void activateFocused() {
    final focused = _focused;
    if (focused == _playPause) {
      widget.onTogglePlayPause?.call();
    } else if (focused == _previousProgram) {
      widget.onPreviousProgram?.call();
    } else if (focused == _rewind) {
      widget.onRewind?.call();
    } else if (focused == _fastForward) {
      widget.onFastForward?.call();
    } else if (focused == _nextProgram) {
      widget.onNextProgram?.call();
    } else if (focused == _goLive) {
      widget.onGoLive?.call();
    } else if (focused == _dimmer) {
      widget.onToggleDimmer();
    } else if (focused == _dimmerLevel) {
      if (Dimmer.active.value) widget.onOpenDimmerLevel();
    } else if (focused == _captions) {
      widget.onOpenSubtitles();
    } else if (focused == _audio) {
      widget.onOpenAudio();
    } else if (focused == _debugLog) {
      widget.onToggleDebugLog?.call();
    } else if (focused != null && focused.startsWith(_channelPrefix)) {
      widget.onSelectChannel(focused.substring(_channelPrefix.length));
    }
  }

  static String _hhmm(DateTime dt) {
    final l = dt.toLocal();
    return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  static String _fmtDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '${d.inMinutes}:$s';
  }

  ({Duration position, Duration duration, double progress, double bufferedFraction}) _progressParts({
    required bool channelOnly,
    required bool progressByClock,
    required DateTime startAt,
    required DateTime endAt,
  }) {
    final Duration position;
    final Duration duration;
    if (channelOnly) {
      position = Duration.zero;
      duration = Duration.zero;
    } else if (progressByClock) {
      duration = endAt.difference(startAt);
      final elapsed = (widget.playhead?.call() ?? widget.now()).toUtc().difference(startAt);
      position = elapsed.isNegative ? Duration.zero : (elapsed > duration ? duration : elapsed);
    } else {
      position = osdPosition(
        engine: widget.controller?.state.position ?? Duration.zero,
        offset: widget.positionOffset?.call() ?? Duration.zero,
        duration: widget.controller?.state.duration ?? Duration.zero,
      );
      duration = widget.controller?.state.duration ?? Duration.zero;
    }
    final progress =
        duration.inMilliseconds > 0 ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0) : 0.0;
    // How much of the program is already on disk/in the engine's buffer, drawn
    // from the playhead to the furthest buffered instant: a picture that stops
    // with a healthy buffer is a decode/render problem, one that stops at the
    // edge of the buffer is the network — that is the difference the bar makes
    // visible. `bufferedUntil` is on the engine's own timeline; what matters is
    // how far ahead of the playhead it is, which needs no offset.
    final engineState = widget.controller?.state;
    final enginePosition = engineState?.position ?? Duration.zero;
    final engineBuffered = engineState?.bufferedUntil;
    final bufferedAhead =
        (engineBuffered != null && engineBuffered > enginePosition) ? engineBuffered - enginePosition : Duration.zero;
    final bufferedUntil = position + bufferedAhead;
    final bufferedFraction = duration.inMilliseconds > 0
        ? (bufferedUntil.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    return (position: position, duration: duration, progress: progress, bufferedFraction: bufferedFraction);
  }

  List<String> _chips() {
    final tracks = widget.controller == null
        ? MediaTracks.none
        : effectiveTracksOf(widget.controller!);
    final chips = <String>[];
    final video = tracks.video.firstOrNull;
    if (video != null) {
      final h = video.height;
      if (h >= 720) chips.add('HD');
      if (h >= 2160) {
        chips.add('4K');
      } else if (h > 0) {
        chips.add('${h}p');
      }
    }
    final audio = tracks.audio.firstOrNull;
    if (audio != null) {
      chips.add(switch (audio.channels) {
        1 => 'MONO',
        2 => 'STEREO',
        6 => '5.1',
        8 => '7.1',
        final n => '${n}CH',
      });
    }
    return chips;
  }

  Widget _chip(String text) => Container(
        margin: EdgeInsets.only(left: _u(_m.chipMarginLeft)),
        padding: EdgeInsets.symmetric(horizontal: _u(_m.chipPaddingH), vertical: _u(_m.chipPaddingV)),
        decoration: BoxDecoration(
          color: Colors.white24,
          borderRadius: BorderRadius.circular(_u(_m.chipRadius)),
        ),
        child: Text(
          text,
          style: TextStyle(color: Colors.white, fontSize: _u(_m.chipFontSize), fontWeight: FontWeight.bold),
        ),
      );

  Widget _button(
    Key key,
    IconData icon, {
    String? label,
    bool enabled = true,
    bool focused = false,
    VoidCallback? onTap,
  }) {
    Widget box = Container(
      key: key,
      constraints: BoxConstraints(minWidth: _tap(0), minHeight: _tap(0)),
      padding: EdgeInsets.symmetric(
        horizontal: _u(label == null ? _m.buttonPaddingH : _m.buttonPaddingHLabel),
        vertical: _u(_m.buttonPaddingV),
      ),
      decoration: BoxDecoration(
        color: focused ? Colors.white24 : Colors.transparent,
        border: Border.all(color: focused ? Colors.white : Colors.transparent, width: _u(_m.buttonBorder)),
        borderRadius: BorderRadius.circular(_u(_m.buttonRadius)),
      ),
      alignment: Alignment.center,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: _u(_m.buttonIconSize)),
          if (label != null) ...[
            SizedBox(width: _u(_m.buttonGap)),
            Text(label, style: TextStyle(color: Colors.white, fontSize: _u(_m.buttonLabelSize))),
          ],
        ],
      ),
    );
    // An enabled button needs no opacity layer; only the disabled look does.
    if (!enabled) box = Opacity(opacity: 0.3, child: box);
    // A tap activates the same thing Select does on the focused control. On a
    // television it is an extra path, never a replacement.
    if (onTap == null || !enabled) return box;
    return GestureDetector(onTap: onTap, child: box);
  }

  Widget _channelCard(OsdChannelShortcut c, {required bool focused}) {
    final url = c.artUrl;
    Widget fallback() => Icon(AppIcons.channels, color: Colors.white, size: _u(_m.cardIconSize));
    return Container(
      key: Key('osd-recent-${c.id}'),
      width: _u(_m.cardWidth),
      margin: EdgeInsets.only(right: _u(_m.cardMarginRight)),
      padding: EdgeInsets.all(_u(_m.cardPadding)),
      decoration: BoxDecoration(
        color: focused ? Colors.white24 : Colors.white10,
        border: Border.all(color: focused ? Colors.white : Colors.transparent, width: _u(_m.cardBorder)),
        borderRadius: BorderRadius.circular(_u(_m.cardRadius)),
      ),
      child: Row(
        children: [
          Container(
            width: _u(_m.cardThumbSize),
            height: _u(_m.cardThumbSize),
            decoration: const BoxDecoration(color: Colors.white12, shape: BoxShape.circle),
            clipBehavior: Clip.antiAlias,
            alignment: Alignment.center,
            child: url == null ? fallback() : ArtImage(url, fallback: (_) => fallback()),
          ),
          SizedBox(width: _u(_m.cardGap)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${c.number}',
                  style: TextStyle(color: Colors.white, fontSize: _u(_m.cardNumberSize), fontWeight: FontWeight.bold),
                ),
                Text(
                  c.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white70, fontSize: _u(_m.cardNameSize)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The uploaded logo's URL, or null when the channel has none (the name is
  /// printed then, with the guide art in the leading badge).
  String? get _logoUrl {
    final imageId = widget.channelLogoImageId;
    if (imageId == null || imageId.isEmpty) return null;
    final runtime = OfflineRuntime.current;
    if (runtime == null) return null;
    return runtime.api.channelLogoUrl(imageId);
  }

  Widget _logo() {
    Widget fallback() => Icon(AppIcons.channels, color: Colors.white, size: _u(_m.logoIconSize));
    final url = widget.channelArtUrl;
    return Container(
      key: const Key('osd-channel-logo'),
      width: _u(_m.logoSize),
      height: _u(_m.logoSize),
      decoration: const BoxDecoration(color: Colors.white12, shape: BoxShape.circle),
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      child: url == null ? fallback() : ArtImage(url, fallback: (_) => fallback()),
    );
  }

  /// The channel identity in the header: the uploaded logo when the channel
  /// has one, otherwise its name (upper-cased, the same key either way so a
  /// screen reader and the tests find one widget for it).
  Widget _channelName(String? logoUrl) {
    final name = Text(
      widget.channelName.toUpperCase(),
      key: const Key('osd-channel-name'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: Colors.white70, fontSize: _u(_m.nameFontSize), letterSpacing: _m.nameLetterSpacing),
    );
    if (logoUrl == null) return name;
    return LogoBox(
      maxHeight: _u(_m.inlineLogoHeight),
      maxWidth: _u(_m.inlineLogoMaxWidth),
      child: ChannelLogo(
        logoUrl,
        height: _u(_m.inlineLogoHeight),
        imageKey: const Key('osd-channel-logo-inline'),
        fallback: (_) => name,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Diag.track('osd.build', () => _build(context));

  /// How many times the OSD built: the point of the visibility check above is
  /// that a hidden OSD does not build at all.
  @visibleForTesting
  int get debugBuildCount => _buildCount;
  int _buildCount = 0;

  Widget _build(BuildContext context) {
    _buildCount++;
    final logoUrl = _logoUrl;
    final timeshiftState = widget.timeshift?.value ?? TimeshiftState.live;
    final offLive = timeshiftState.isOffLive;
    final subject = widget.resolveSubject?.call();
    final channelOnly = subject?.channelOnly ?? false;
    final itemLabel = channelOnly ? widget.channelName : (subject?.program.displayTitle ?? widget.itemLabel);
    final nextItemLabel = subject != null ? subject.next?.displayTitle : widget.nextItemLabel;
    final startAt = subject?.start ?? widget.startAt;
    final endAt = subject?.end ?? widget.endAt;
    final progressByClock = subject != null || widget.progressByClock;
    final rows = _rows();
    final chips = _chips();
    _stateSignature = _signatureOf(subject, rows, chips);
    bool has(String i) => rows.any((r) => r.contains(i));

    // The OSD is the surface most exposed to a cutout: its clock sits in the
    // top-right corner. `viewPadding` and not `padding`, because the player is
    // immersive — the bars are hidden while the notch and the gesture handle
    // are still there.
    final insets = MediaQuery.viewPaddingOf(context);
    final clock = RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: _tick,
        builder: (context, _, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(AppIcons.clock, color: Colors.white, size: _u(_m.clockFontSize)),
                SizedBox(width: _u(6)),
                Text(
                  _hhmm(widget.now()),
                  key: const Key('osd-clock'),
                  style: TextStyle(color: Colors.white, fontSize: _u(_m.clockFontSize), fontWeight: FontWeight.w500),
                ),
              ],
            ),
            if (!channelOnly)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(AppIcons.clock, color: Colors.white70, size: _u(_m.endsAtFontSize)),
                  SizedBox(width: _u(4)),
                  Text(
                    'Ends ${_hhmm(endAt)}',
                    key: const Key('osd-ends-at'),
                    style: TextStyle(color: Colors.white70, fontSize: _u(_m.endsAtFontSize)),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
    final panel = RepaintBoundary(
      child: Container(
            padding: EdgeInsets.fromLTRB(
              _u(_m.panelLeft) + insets.left,
              _u(_m.panelTop),
              _u(_m.panelRight) + insets.right,
              _u(_m.panelBottom) + insets.bottom,
            ),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00000000), Color(0xCC000000)],
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    // With an uploaded logo the badge is redundant: the logo
                    // itself takes the name's place below (see _channelName).
                    if (logoUrl == null) ...[
                      _logo(),
                      SizedBox(width: _u(16)),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            itemLabel,
                            key: const Key('osd-item-title'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: _u(_m.titleFontSize),
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          SizedBox(height: _u(_m.titleGap)),
                          Row(
                            children: [
                              Text(
                                '${widget.channelNumber}',
                                key: const Key('osd-channel-number'),
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: _u(_m.metaFontSize),
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(' · ', style: TextStyle(color: Colors.white70, fontSize: _u(_m.metaFontSize))),
                              Flexible(child: _channelName(logoUrl)),
                              if (!channelOnly)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(AppIcons.clock, color: Colors.white70, size: _u(_m.metaFontSize)),
                                  SizedBox(width: _u(4)),
                                  Flexible(
                                    child: Text(
                                      ' · ${_hhmm(startAt)}–${_hhmm(endAt)}',
                                      key: const Key('osd-program-times'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: Colors.white70, fontSize: _u(_m.metaFontSize)),
                                    ),
                                  ),
                                ],
                              ),
                              for (final c in chips) _chip(c),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: _u(_m.headerGap)),
                // Transport controls (issue #18) and the Back to Live escape
                // hatch. A phone uses its own transport bar under the picture.
                if (_m.transportRow)
                  Row(
                    children: [
                      _button(
                        const Key('osd-btn-play-pause'),
                        timeshiftState.paused ? AppIcons.play : AppIcons.pause,
                        enabled: widget.onTogglePlayPause != null,
                        focused: _focused == _playPause,
                        onTap: widget.onTogglePlayPause,
                      ),
                      _button(
                        const Key('osd-btn-previous'),
                        AppIcons.skipPrevious,
                        enabled: widget.onPreviousProgram != null,
                        focused: _focused == _previousProgram,
                        onTap: widget.onPreviousProgram,
                      ),
                      _button(
                        const Key('osd-btn-rewind'),
                        AppIcons.rewind,
                        enabled: widget.onRewind != null,
                        focused: _focused == _rewind,
                        onTap: widget.onRewind,
                      ),
                      _button(
                        const Key('osd-btn-fast-forward'),
                        AppIcons.fastForward,
                        enabled: widget.onFastForward != null,
                        focused: _focused == _fastForward,
                        onTap: widget.onFastForward,
                      ),
                      _button(
                        const Key('osd-btn-next'),
                        AppIcons.skipNext,
                        enabled: widget.onNextProgram != null,
                        focused: _focused == _nextProgram,
                        onTap: widget.onNextProgram,
                      ),
                      if (offLive && widget.timeshift != null) ...[
                        SizedBox(width: _u(_m.buttonGap)),
                        Expanded(
                          child: ValueListenableBuilder<int>(
                            valueListenable: _tick,
                            builder: (context, _, _) => Text(
                              timeshiftStatusLabel(
                                timeshiftState,
                                widget.now().toUtc(),
                              ),
                              key: const Key('osd-timeshift-status'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.amberAccent,
                                fontSize: _u(_m.buttonLabelSize),
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                        if (widget.onGoLive != null)
                          _button(
                            const Key('osd-btn-go-live'),
                            AppIcons.goLive,
                            label: 'Go live',
                            focused: _focused == _goLive,
                            onTap: widget.onGoLive,
                          ),
                      ],
                    ],
                  ),
                if (_m.transportRow) SizedBox(height: _u(_m.transportGap)),
                ValueListenableBuilder<int>(
                  valueListenable: _tick,
                  builder: (context, _, _) {
                    final parts = _progressParts(
                      channelOnly: channelOnly,
                      progressByClock: progressByClock,
                      startAt: startAt,
                      endAt: endAt,
                    );
                    final position = parts.position;
                    final duration = parts.duration;
                    return Row(
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(_u(_m.progressRadius)),
                            child: SizedBox(
                              height: _u(_m.progressHeight),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  const ColoredBox(color: Colors.white24),
                                  // What is buffered: the track from the start of the
                                  // program up to the buffer's edge, under the played
                                  // portion, so the gap between the two reads as "this
                                  // much is ready ahead".
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: FractionallySizedBox(
                                      widthFactor: parts.bufferedFraction,
                                      heightFactor: 1,
                                      child: const ColoredBox(
                                        key: Key('osd-buffered'),
                                        color: Colors.white30,
                                      ),
                                    ),
                                  ),
                                  LinearProgressIndicator(
                                    key: const Key('osd-progress'),
                                    value: parts.progress,
                                    minHeight: _u(_m.progressHeight),
                                    backgroundColor: Colors.transparent,
                                    valueColor: const AlwaysStoppedAnimation<Color>(Colors.lightBlueAccent),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (!channelOnly) ...[
                          SizedBox(width: _u(_m.elapsedGap)),
                          Text(
                            // A length the engine could not be believed about (a
                            // stream still being produced) is left out rather than
                            // shown as a total of zero.
                            duration > Duration.zero
                                ? '${_fmtDuration(position)} / ${_fmtDuration(duration)}'
                                : _fmtDuration(position),
                            key: const Key('osd-elapsed'),
                            style: TextStyle(color: Colors.white70, fontSize: _u(_m.elapsedFontSize)),
                          ),
                        ],
                      ],
                    );
                  },
                ),
                SizedBox(height: _u(_m.controlsGap)),
                Row(
                  children: [
                    if (has(_captions))
                      _button(
                        const Key('osd-btn-captions'),
                        AppIcons.captions,
                        focused: _focused == _captions,
                        onTap: widget.onOpenSubtitles,
                      ),
                    if (has(_audio))
                      _button(
                        const Key('osd-btn-audio'),
                        AppIcons.audioTrack,
                        focused: _focused == _audio,
                        onTap: widget.onOpenAudio,
                      ),
                    // Tap toggles, a long press opens the level dialog (mouse
                    // and touch accelerators; keys go through focus mode).
                    GestureDetector(
                      onTap: widget.onToggleDimmer,
                      onLongPress: widget.onOpenDimmerLevel,
                      child: _button(const Key('osd-btn-dimmer'), AppIcons.dimmer, focused: _focused == _dimmer),
                    ),
                    if (Dimmer.active.value)
                      _button(
                        const Key('osd-btn-dimmer-level'),
                        AppIcons.dimmer,
                        label: dimLevelLabel(Dimmer.level.value),
                        focused: _focused == _dimmerLevel,
                        onTap: widget.onOpenDimmerLevel,
                      ),
                    if (widget.showDebugLogButton && widget.debugLogVisible != null)
                      _button(
                        const Key('osd-btn-debug-log'),
                        AppIcons.debugLog,
                        label: widget.debugLogVisible!.value ? 'Logs on' : 'Logs off',
                        focused: _focused == _debugLog,
                        onTap: widget.onToggleDebugLog,
                      ),
                    if (nextItemLabel != null) ...[
                      SizedBox(width: _u(_m.upNextGap)),
                      Flexible(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(AppIcons.skipNext, color: Colors.white60, size: _u(_m.upNextFontSize)),
                            SizedBox(width: _u(4)),
                            Flexible(
                              child: Text(
                                'Up next: $nextItemLabel',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white60,
                                  fontSize: _u(_m.upNextFontSize),
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                if (_m.recentChannelCards && widget.recentChannels.isNotEmpty) ...[
                  SizedBox(height: _u(_m.channelsGap)),
                  Text(
                    'Channels',
                    key: const Key('osd-channels-title'),
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: _u(_m.channelsTitleFontSize),
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  SizedBox(height: _u(_m.channelsTitleGap)),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final c in widget.recentChannels)
                          GestureDetector(
                            onTap: () => widget.onSelectChannel(c.id),
                            child: _channelCard(c, focused: _focused == '$_channelPrefix${c.id}'),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
    );
    Widget fade(Widget child, Key key) {
      final visible = widget.visible;
      if (visible == null) return child;
      final guide = widget.guideOpen;
      final listenable = guide == null ? visible : Listenable.merge([visible, guide]);
      return ListenableBuilder(
        listenable: listenable,
        builder: (context, fadeChild) {
          final instant = guide?.value ?? false;
          return AnimatedOpacity(
            key: key,
            opacity: visible.value ? 1 : 0,
            duration: instant ? Duration.zero : const Duration(milliseconds: 300),
            child: fadeChild,
          );
        },
        child: child,
      );
    }
    return Stack(
      key: const Key('channel-osd'),
      children: [
        Positioned(
          top: _u(_m.clockTop) + insets.top,
          right: _u(_m.clockRight) + insets.right,
          child: fade(clock, const Key('osd-clock-fade')),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: fade(panel, const Key('osd-panel-fade')),
        ),
      ],
    );
  }
}
