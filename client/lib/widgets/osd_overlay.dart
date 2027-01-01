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
import '../tv/tv_theme.dart';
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
// Quiet actions of the Variant C player deck.
const _channelsAction = 'channels';
const _settingsAction = 'settings';
// Quick settings modal rows (opened by the Settings action).
const _qsSubtitles = 'qs:subtitles';
const _qsAudio = 'qs:audio';
const _qsDimmer = 'qs:dimmer';
const _qsTimeout = 'qs:timeout';
const _qsDebug = 'qs:debug';
const _qsAllSettings = 'qs:all-settings';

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
  // Variant C player additions. All optional so existing callers compile
  // unchanged; main.dart wires them once its OSD/Back handling is updated.
  final VoidCallback? onOpenChannels;
  // The quick settings modal's "All settings" row (and a hook for a parent
  // that wants to know the full settings screen was requested).
  final VoidCallback? onOpenSettings;
  // Current OSD timeout label (e.g. '5 s') and the callback that cycles it
  // through 5/10/30 seconds.
  final String? osdTimeoutLabel;
  /// Optional live label for the quick settings timeout row, so cycling the
  /// timeout updates the value without rebuilding the player page.
  final ValueListenable<String>? osdTimeoutLabelListenable;
  final VoidCallback? onCycleOsdTimeout;
  final VoidCallback? onToggleDebugOverlay;
  // Whether the debug overlay is currently on. A listenable, like
  // `debugLogVisible`, so a D-key toggle reaches the switch without the
  // player page rebuilding around the video surface.
  final ValueListenable<bool>? debugOverlayVisible;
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
    this.onOpenChannels,
    this.onOpenSettings,
    this.osdTimeoutLabel,
    this.osdTimeoutLabelListenable,
    this.onCycleOsdTimeout,
    this.onToggleDebugOverlay,
    this.debugOverlayVisible,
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
  ClientFormFactor _formFactor = ClientFormFactor.tv;
  bool _quickPanelOpen = false;
  String? _focusedBeforeQuickPanel;

  bool get _isTv => _formFactor == ClientFormFactor.tv;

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
    widget.debugOverlayVisible?.addListener(_onDebugOverlayChanged);
    Dimmer.active.addListener(_onDimmerChanged);
    Dimmer.level.addListener(_onDimmerChanged);
    widget.visible?.addListener(_onVisibilityChanged);
    if (widget.visible?.value ?? true) _startTicker();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _formFactor = ClientFormFactorScope.of(context);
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
      // A hidden OSD must not keep the quick settings modal (or its focus)
      // alive: reopening the OSD starts from the compact state again.
      if (_quickPanelOpen || _focused != null) {
        setState(() {
          _quickPanelOpen = false;
          _focused = null;
        });
      }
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

  void _onDebugOverlayChanged() {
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
    if (oldWidget.debugOverlayVisible != widget.debugOverlayVisible) {
      oldWidget.debugOverlayVisible?.removeListener(_onDebugOverlayChanged);
      widget.debugOverlayVisible?.addListener(_onDebugOverlayChanged);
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
    widget.debugOverlayVisible?.removeListener(_onDebugOverlayChanged);
    Dimmer.active.removeListener(_onDimmerChanged);
    Dimmer.level.removeListener(_onDimmerChanged);
    widget.visible?.removeListener(_onVisibilityChanged);
    _tickTimer?.cancel();
    _tick.dispose();
    super.dispose();
  }

  // Entering focus mode starts on the primary control of the Variant C
  // transport (Play/Pause) when it is wired; otherwise the first row.
  // Leaving it clears the outline.
  void _onFocusModeChanged() {
    final rows = _rows();
    String? next;
    if (widget.focusMode.value) {
      if (_isTv && !_quickPanelOpen && rows.any((r) => r.contains(_playPause))) {
        next = _playPause;
      } else {
        next = rows.firstOrNull?.firstOrNull;
      }
    }
    setState(() => _focused = next);
  }

  bool get _offLive => widget.timeshift?.value.isOffLive ?? false;

  List<String> _transportItems() {
    if (!_m.transportRow) return const [];
    // Visual order of the Variant C transport (Play/Pause starts focused when
    // entering focus mode, see _onFocusModeChanged).
    return [
      if (widget.onPreviousProgram != null) _previousProgram,
      if (widget.onRewind != null) _rewind,
      if (widget.onTogglePlayPause != null) _playPause,
      if (widget.onFastForward != null) _fastForward,
      if (widget.onNextProgram != null) _nextProgram,
      if (_offLive && widget.onGoLive != null) _goLive,
    ];
  }

  List<String> _quickPanelItems() => const [
        _qsSubtitles,
        _qsAudio,
        _qsDimmer,
        _qsTimeout,
        _qsDebug,
        _qsAllSettings,
      ];

  // Focusable rows, top to bottom. On the television the Variant C deck has a
  // transport row (only while focus mode expands it), a quiet action row and
  // the recent channel cards; while the quick settings modal is open its rows
  // are the only focus targets. The phone keeps its original rows unchanged.
  List<List<String>> _rows() {
    final tracks = widget.controller == null
        ? MediaTracks.none
        : effectiveTracksOf(widget.controller!);
    final hasSubtitles = tracks.subtitle.isNotEmpty;
    final hasAudioChoice = tracks.audio.length > 1;
    final transport = _transportItems();
    if (_isTv && _quickPanelOpen) {
      return [for (final item in _quickPanelItems()) [item]];
    }
    if (_isTv) {
      final quiet = [
        if (widget.onOpenChannels != null) _channelsAction,
        if (hasSubtitles) _captions,
        if (hasAudioChoice) _audio,
        _dimmer,
        if (Dimmer.active.value) _dimmerLevel,
        _settingsAction,
        if (widget.showDebugLogButton && widget.debugLogVisible != null) _debugLog,
      ];
      return [
        if (widget.focusMode.value && transport.isNotEmpty) transport,
        if (quiet.isNotEmpty) quiet,
        [for (final c in widget.recentChannels) '$_channelPrefix${c.id}'],
      ].where((r) => r.isNotEmpty).toList();
    }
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

  /// Whether the quick settings modal is open. Exposed so main.dart can make
  /// Back close the modal first.
  bool get modalOpen => _quickPanelOpen;

  /// Closes the quick settings modal and restores the previous focus.
  void closeModal() {
    if (!_quickPanelOpen) return;
    _quickPanelOpen = false;
    final rows = _rows();
    final restore = _focusedBeforeQuickPanel;
    final next = widget.focusMode.value
        ? ((restore != null && rows.any((r) => r.contains(restore)))
            ? restore
            : rows.firstOrNull?.firstOrNull)
        : null;
    setState(() => _focused = next);
  }

  void _openQuickPanel() {
    if (_quickPanelOpen) return;
    _focusedBeforeQuickPanel = _focused;
    setState(() {
      _quickPanelOpen = true;
      _focused = _quickPanelItems().first;
    });
  }

  void _tapQuickItem(String item) {
    if (!mounted) return;
    setState(() => _focused = item);
    _activateItem(item);
  }

  /// Relayed by the parent on Select while in focus mode.
  void activateFocused() {
    final focused = _focused;
    if (focused != null) _activateItem(focused);
  }

  void _activateItem(String focused) {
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
    } else if (focused == _channelsAction) {
      widget.onOpenChannels?.call();
    } else if (focused == _settingsAction) {
      _openQuickPanel();
    } else if (focused == _qsSubtitles) {
      closeModal();
      widget.onOpenSubtitles();
    } else if (focused == _qsAudio) {
      closeModal();
      widget.onOpenAudio();
    } else if (focused == _qsDimmer) {
      widget.onToggleDimmer();
    } else if (focused == _qsTimeout) {
      widget.onCycleOsdTimeout?.call();
    } else if (focused == _qsDebug) {
      widget.onToggleDebugOverlay?.call();
    } else if (focused == _qsAllSettings) {
      closeModal();
      widget.onOpenSettings?.call();
    } else if (focused.startsWith(_channelPrefix)) {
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
    if (_isTv) return _buildTv(context);
    return _buildLegacy(context);
  }

  static String _tvSpan(Duration d) {
    if (d <= Duration.zero) return '0m';
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    if (h > 0) return m > 0 ? '${h}h ${m}m' : '${h}h';
    if (m > 0) return '${m}m';
    return '${d.inSeconds}s';
  }

  static String _elapsedLabel(Duration position, Duration duration) => duration > Duration.zero
      ? '${_fmtDuration(position)} / ${_fmtDuration(duration)}'
      : _fmtDuration(position);

  Widget _tvProgressBar({required double progress, required double buffered, required double height}) {
    final p = progress.clamp(0.0, 1.0);
    final b = buffered.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(_u(height)),
      child: SizedBox(
        height: _u(height),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0x30EEF1F3)),
            Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: b,
                heightFactor: 1,
                child: const ColoredBox(key: Key('osd-buffered'), color: Color(0x33EEF1F3)),
              ),
            ),
            LinearProgressIndicator(
              key: const Key('osd-progress'),
              value: p,
              minHeight: _u(height),
              backgroundColor: Colors.transparent,
              valueColor: const AlwaysStoppedAnimation<Color>(TvColors.accent),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tvMetaChip(String text) => Container(
        padding: EdgeInsets.symmetric(horizontal: _u(10), vertical: _u(3)),
        decoration: BoxDecoration(
          color: const Color(0x0F9FD0E6),
          borderRadius: BorderRadius.circular(_u(999)),
          border: Border.all(color: TvColors.line),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: TvColors.text,
            fontFamily: 'monospace',
            fontSize: _u(16),
            fontWeight: FontWeight.w800,
            letterSpacing: _u(0.96),
          ),
        ),
      );

  Widget _tvTransportButton(
    Key key,
    IconData icon,
    String label, {
    bool enabled = true,
    bool focused = false,
    bool primary = false,
    bool warn = false,
    VoidCallback? onTap,
  }) {
    // Play/Pause is the primary control of the expanded transport, but the
    // light pill is a focus state: once focus moves to another control the
    // button must look like the rest of the transport again.
    final highlighted = primary && focused;
    final fg = highlighted ? TvColors.onPrimary : (warn ? TvColors.warn : TvColors.text);
    final iconColor = highlighted ? TvColors.onPrimary : (warn ? TvColors.warn : TvColors.accent);
    final borderColor = focused ? TvColors.focus : (warn ? const Color(0x73FFB454) : TvColors.line);
    final bg = highlighted ? TvColors.primary : const Color(0xB808111D);
    Widget box = Container(
      key: key,
      height: _u(48),
      padding: EdgeInsets.symmetric(horizontal: _u(focused ? 12 : 14)),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(_u(12)),
        border: Border.all(color: borderColor, width: _u(focused ? 3 : 1)),
        boxShadow: focused
            ? [
                BoxShadow(color: const Color(0x299FD0E6), spreadRadius: _u(4)),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: _u(20), color: iconColor),
          SizedBox(width: _u(8)),
          Text(label, style: TextStyle(color: fg, fontSize: _u(18), fontWeight: FontWeight.w700)),
        ],
      ),
    );
    if (!enabled) box = Opacity(opacity: 0.3, child: box);
    if (onTap == null || !enabled) return box;
    return GestureDetector(onTap: onTap, child: box);
  }

  Widget _tvQuietAction(
    Key key,
    IconData icon,
    String label, {
    required bool focused,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) {
    final color = focused ? TvColors.text : const Color(0x7AEEF1F3);
    final box = Container(
      key: key,
      padding: EdgeInsets.symmetric(horizontal: _u(10), vertical: _u(8)),
      decoration: BoxDecoration(
        color: focused ? TvColors.surface3 : Colors.transparent,
        borderRadius: BorderRadius.circular(_u(10)),
        border: Border.all(color: focused ? TvColors.focus : Colors.transparent, width: _u(3)),
        boxShadow: focused
            ? [
                BoxShadow(color: const Color(0x1F9FD0E6), spreadRadius: _u(4)),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: _u(18), color: focused ? TvColors.accent : const Color(0x7AEEF1F3)),
          SizedBox(width: _u(8)),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: _u(17),
              fontWeight: FontWeight.w600,
              letterSpacing: _u(0.17),
            ),
          ),
        ],
      ),
    );
    if (onTap == null && onLongPress == null) return box;
    return GestureDetector(onTap: onTap, onLongPress: onLongPress, child: box);
  }

  Widget _tvChannelCard(OsdChannelShortcut c, {required bool focused}) {
    final url = c.artUrl;
    Widget fallback() => Icon(AppIcons.channels, color: TvColors.muted, size: _u(20));
    final card = Container(
      key: Key('osd-recent-${c.id}'),
      width: _u(170),
      margin: EdgeInsets.only(right: _u(12)),
      padding: EdgeInsets.all(_u(focused ? 6 : 8)),
      decoration: BoxDecoration(
        color: focused ? TvColors.surface3 : const Color(0x8C101C2B),
        borderRadius: BorderRadius.circular(_u(10)),
        border: Border.all(color: focused ? TvColors.focus : TvColors.line, width: _u(focused ? 3 : 1)),
        boxShadow: focused
            ? [
                BoxShadow(color: const Color(0x1F9FD0E6), spreadRadius: _u(4)),
              ]
            : null,
      ),
      child: Row(
        children: [
          Container(
            width: _u(36),
            height: _u(36),
            decoration: const BoxDecoration(color: Color(0x1F9FD0E6), shape: BoxShape.circle),
            clipBehavior: Clip.antiAlias,
            alignment: Alignment.center,
            child: url == null ? fallback() : ArtImage(url, fallback: (_) => fallback()),
          ),
          SizedBox(width: _u(8)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${c.number}',
                  style: TextStyle(
                    color: TvColors.accent,
                    fontFamily: 'monospace',
                    fontSize: _u(14),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: _u(2)),
                Text(
                  c.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: TvColors.text, fontSize: _u(14), fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return GestureDetector(onTap: () => widget.onSelectChannel(c.id), child: card);
  }

  Widget _tvChevron() => Icon(AppIcons.chevronRight, color: TvColors.muted, size: _u(19));

  Widget _tvDimMeter(double fraction) => SizedBox(
        width: _u(122),
        height: _u(6),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(_u(99)),
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Color(0x24EEF1F3)),
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: fraction.clamp(0.0, 1.0),
                heightFactor: 1,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: [TvColors.accentStrong, TvColors.accent]),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _tvSwitch({required bool on}) => Container(
        width: _u(44),
        height: _u(26),
        padding: EdgeInsets.all(_u(3)),
        decoration: BoxDecoration(
          color: on ? const Color(0x429FD0E6) : const Color(0x14EEF1F3),
          borderRadius: BorderRadius.circular(_u(99)),
          border: Border.all(color: on ? const Color(0x859FD0E6) : TvColors.lineStrong),
        ),
        alignment: on ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: _u(18),
          height: _u(18),
          decoration: BoxDecoration(shape: BoxShape.circle, color: on ? TvColors.accent : TvColors.muted),
        ),
      );

  Widget _tvQuickRow({
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool focused,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    final row = Container(
      key: key,
      constraints: BoxConstraints(minHeight: _u(72)),
      padding: EdgeInsets.symmetric(
        horizontal: _u(focused ? 15 : 16),
        vertical: _u(focused ? 11 : 12),
      ),
      decoration: BoxDecoration(
        color: focused ? TvColors.surface3 : const Color(0x94101C2B),
        borderRadius: BorderRadius.circular(_u(12)),
        border: Border.all(color: focused ? TvColors.focus : TvColors.line, width: _u(focused ? 3 : 2)),
        boxShadow: focused
            ? [
                BoxShadow(color: const Color(0x1F9FD0E6), spreadRadius: _u(4)),
              ]
            : null,
      ),
      child: Row(
        children: [
          Container(
            width: _u(42),
            height: _u(42),
            decoration: BoxDecoration(
              color: const Color(0x149FD0E6),
              borderRadius: BorderRadius.circular(_u(10)),
              border: Border.all(color: const Color(0x2B9FD0E6)),
            ),
            alignment: Alignment.center,
            child: Icon(icon, color: TvColors.accent, size: _u(21)),
          ),
          SizedBox(width: _u(14)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: TvColors.text,
                    fontSize: _u(22),
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                    letterSpacing: _u(-0.22),
                  ),
                ),
                SizedBox(height: _u(4)),
                Text(subtitle, style: TextStyle(color: TvColors.muted, fontSize: _u(15), height: 1.3)),
              ],
            ),
          ),
          if (trailing != null) ...[
            SizedBox(width: _u(14)),
            trailing,
          ],
        ],
      ),
    );
    return GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: row);
  }

  Widget _tvQuickAllRow() {
    final focused = _focused == _qsAllSettings;
    final row = Container(
      key: const Key('osd-qs-row-all-settings'),
      padding: EdgeInsets.symmetric(
        horizontal: _u(focused ? 12 : 14),
        vertical: _u(focused ? 10 : 12),
      ),
      decoration: BoxDecoration(
        color: focused ? TvColors.surface3 : const Color(0x129FD0E6),
        borderRadius: BorderRadius.circular(_u(12)),
        border: Border.all(
          color: focused ? TvColors.focus : const Color(0x389FD0E6),
          width: _u(focused ? 3 : 1),
        ),
        boxShadow: focused
            ? [
                BoxShadow(color: const Color(0x1F9FD0E6), spreadRadius: _u(4)),
              ]
            : null,
      ),
      child: Row(
        children: [
          Container(
            width: _u(40),
            height: _u(40),
            decoration: BoxDecoration(
              color: const Color(0x1A9FD0E6),
              borderRadius: BorderRadius.circular(_u(10)),
              border: Border.all(color: const Color(0x339FD0E6)),
            ),
            alignment: Alignment.center,
            child: Icon(AppIcons.settings, color: TvColors.accent, size: _u(21)),
          ),
          SizedBox(width: _u(14)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'All settings',
                  style: TextStyle(
                    color: TvColors.accent,
                    fontSize: _u(21),
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                  ),
                ),
                SizedBox(height: _u(4)),
                Text(
                  'Connection, playback, picture, sound and device',
                  style: TextStyle(color: TvColors.muted, fontSize: _u(15), height: 1.3),
                ),
              ],
            ),
          ),
          SizedBox(width: _u(12)),
          _tvChevron(),
        ],
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _tapQuickItem(_qsAllSettings),
      child: row,
    );
  }

  Widget _tvQuickPanel(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final top = _u(140);
    final maxWidth = _u(600);
    final available = screen.width - _u(128);
    final panelWidth = available > 0 && available < maxWidth ? available : maxWidth;
    final debugOn = widget.debugOverlayVisible?.value ?? false;
    final dimActive = Dimmer.active.value;
    final dimFraction = dimActive ? Dimmer.level.value / 100.0 : 0.0;
    final dimLabel = dimActive ? dimLevelLabel(Dimmer.level.value) : 'Off';
    final timeoutLabel = widget.osdTimeoutLabel ?? '5 s';
    final valueStyle = TextStyle(
      color: TvColors.text,
      fontSize: _u(19),
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final rows = <Widget>[
      _tvQuickRow(
        key: const Key('osd-qs-row-subtitles'),
        icon: AppIcons.captions,
        title: 'Subtitles',
        subtitle: 'Default subtitle track',
        focused: _focused == _qsSubtitles,
        onTap: () => _tapQuickItem(_qsSubtitles),
        trailing: _tvChevron(),
      ),
      _tvQuickRow(
        key: const Key('osd-qs-row-audio'),
        icon: AppIcons.volume,
        title: 'Audio',
        subtitle: 'Track for this channel',
        focused: _focused == _qsAudio,
        onTap: () => _tapQuickItem(_qsAudio),
        trailing: _tvChevron(),
      ),
      _tvQuickRow(
        key: const Key('osd-qs-row-dimmer'),
        icon: AppIcons.dimmer,
        title: 'Dim screen',
        subtitle: 'Darken the video only',
        focused: _focused == _qsDimmer,
        onTap: () => _tapQuickItem(_qsDimmer),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _tvDimMeter(dimFraction),
            SizedBox(width: _u(14)),
            Text(dimLabel, style: valueStyle),
          ],
        ),
      ),
      _tvQuickRow(
        key: const Key('osd-qs-row-timeout'),
        icon: AppIcons.timer,
        title: 'OSD timeout',
        subtitle: 'Hide controls after idle',
        focused: _focused == _qsTimeout,
        onTap: () => _tapQuickItem(_qsTimeout),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.osdTimeoutLabelListenable != null)
              ValueListenableBuilder<String>(
                valueListenable: widget.osdTimeoutLabelListenable!,
                builder: (context, label, _) => Text(label, style: valueStyle),
              )
            else
              Text(timeoutLabel, style: valueStyle),
            SizedBox(width: _u(12)),
            _tvChevron(),
          ],
        ),
      ),
      _tvQuickRow(
        key: const Key('osd-qs-row-debug'),
        icon: AppIcons.diagnostics,
        title: 'Debug overlay',
        subtitle: 'Player stats on screen',
        focused: _focused == _qsDebug,
        onTap: () => _tapQuickItem(_qsDebug),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _tvSwitch(on: debugOn),
            SizedBox(width: _u(14)),
            Text(debugOn ? 'On' : 'Off', style: valueStyle),
          ],
        ),
      ),
    ];
    final panel = Container(
      key: const Key('osd-quick-settings'),
      width: panelWidth,
      padding: EdgeInsets.all(_u(24)),
      decoration: BoxDecoration(
        color: const Color(0xF508111D),
        borderRadius: BorderRadius.circular(_u(18)),
        border: Border.all(color: TvColors.lineStrong),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Player controls',
                      style: TextStyle(
                        color: TvColors.accent,
                        fontSize: _u(16),
                        fontWeight: FontWeight.w700,
                        letterSpacing: _u(1.44),
                      ),
                    ),
                    SizedBox(height: _u(7)),
                    Text(
                      'Quick settings',
                      style: TextStyle(
                        color: TvColors.text,
                        fontSize: _u(40),
                        fontWeight: FontWeight.w800,
                        letterSpacing: _u(-1.6),
                        height: 1,
                      ),
                    ),
                  ],
                ),
              ),
              GestureDetector(
                onTap: closeModal,
                child: Container(
                  key: const Key('osd-quick-settings-close'),
                  height: _u(40),
                  padding: EdgeInsets.symmetric(horizontal: _u(15)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(_u(999)),
                    border: Border.all(color: TvColors.line),
                  ),
                  child: Text(
                    'Close',
                    style: TextStyle(color: TvColors.muted, fontSize: _u(16), fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: _u(14)),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    if (i > 0) SizedBox(height: _u(8)),
                    rows[i],
                  ],
                  SizedBox(height: _u(10)),
                  _tvQuickAllRow(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: closeModal,
            child: const ColoredBox(key: Key('osd-quick-settings-scrim'), color: Color(0x5202040A)),
          ),
        ),
        Positioned(
          top: top,
          right: _u(64),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: screen.height - top - _u(56)),
            child: panel,
          ),
        ),
      ],
    );
  }

  Widget _buildTv(BuildContext context) {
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
    final chips = _chips();
    final tracks = widget.controller == null ? MediaTracks.none : effectiveTracksOf(widget.controller!);
    final hasSubtitles = tracks.subtitle.isNotEmpty;
    final hasAudioChoice = tracks.audio.length > 1;
    final focusMode = widget.focusMode.value;
    _stateSignature = _signatureOf(subject, _rows(), chips);
    final insets = MediaQuery.viewPaddingOf(context);

    final clock = RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: _tick,
        builder: (context, _, _) => Container(
          padding: EdgeInsets.symmetric(horizontal: _u(18), vertical: _u(11)),
          decoration: BoxDecoration(
            color: const Color(0xC20A1421),
            borderRadius: BorderRadius.circular(_u(999)),
            border: Border.all(color: TvColors.lineStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.clock, color: TvColors.accent, size: _u(18)),
              SizedBox(width: _u(10)),
              Text(
                _hhmm(widget.now()),
                key: const Key('osd-clock'),
                style: TextStyle(
                  color: TvColors.text,
                  fontSize: _u(21),
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (!channelOnly) ...[
                Container(
                  margin: EdgeInsets.only(left: _u(14)),
                  padding: EdgeInsets.only(left: _u(12)),
                  decoration: const BoxDecoration(
                    border: Border(left: BorderSide(color: TvColors.lineStrong)),
                  ),
                  child: Text(
                    'Ends ${_hhmm(endAt)}',
                    key: const Key('osd-ends-at'),
                    style: TextStyle(
                      color: TvColors.muted,
                      fontSize: _u(17),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    final sceneBug = Container(
      padding: EdgeInsets.fromLTRB(_u(12), _u(10), _u(16), _u(10)),
      decoration: BoxDecoration(
        color: const Color(0xAD050B14),
        borderRadius: BorderRadius.circular(_u(14)),
        border: Border.all(color: const Color(0x24EEF1F3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            key: const Key('osd-channel-logo'),
            height: _u(40),
            child: Center(
              child: TvChannelMark(
                logoUrl: logoUrl,
                name: widget.channelName,
                number: widget.channelNumber,
                height: _u(40),
                width: _u(120),
                fallbackFontSize: 22,
              ),
            ),
          ),
          SizedBox(width: _u(12)),
          Text(
            'CH ${widget.channelNumber}',
            key: const Key('osd-channel-number'),
            style: TextStyle(
              color: TvColors.muted,
              fontFamily: 'monospace',
              fontSize: _u(15),
              fontWeight: FontWeight.w600,
              letterSpacing: _u(0.3),
            ),
          ),
        ],
      ),
    );

    final metaStyle = TextStyle(
      color: const Color(0xC2EEF1F3),
      fontSize: _u(20),
      fontWeight: FontWeight.w500,
    );
    Widget metaItem(IconData icon, Widget text) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: _u(17), color: TvColors.accent.withValues(alpha: 0.82)),
            SizedBox(width: _u(7)),
            text,
          ],
        );
    final meta = Wrap(
      spacing: _u(14),
      runSpacing: _u(6),
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (!channelOnly)
          metaItem(
            AppIcons.clock,
            Text(
              '${_hhmm(startAt)} – ${_hhmm(endAt)}',
              key: const Key('osd-program-times'),
              style: metaStyle.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
        if (widget.channelName.isNotEmpty)
          metaItem(
            AppIcons.videoEngine,
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: _u(340)),
              child: Text(widget.channelName, maxLines: 1, overflow: TextOverflow.ellipsis, style: metaStyle),
            ),
          ),
        if (!channelOnly)
          metaItem(
            AppIcons.timer,
            Text(
              _tvSpan(endAt.difference(startAt)),
              style: metaStyle.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
        for (final c in chips) _tvMetaChip(c),
        if (nextItemLabel != null)
          metaItem(
            AppIcons.skipNext,
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: _u(360)),
              child: Text(
                'Up next: $nextItemLabel',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: metaStyle.copyWith(color: const Color(0xA6EEF1F3)),
              ),
            ),
          ),
      ],
    );

    final compactTimeline = Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: _u(760)),
        child: Container(
          height: _u(52),
          padding: EdgeInsets.fromLTRB(_u(7), 0, _u(16), 0),
          decoration: BoxDecoration(
            color: const Color(0x8C08111D),
            borderRadius: BorderRadius.circular(_u(999)),
            border: Border.all(color: const Color(0xD91C2B3D)),
          ),
          child: ValueListenableBuilder<int>(
            valueListenable: _tick,
            builder: (context, _, _) {
              final parts = _progressParts(
                channelOnly: channelOnly,
                progressByClock: progressByClock,
                startAt: startAt,
                endAt: endAt,
              );
              final playEnabled = widget.onTogglePlayPause != null;
              Widget play = Container(
                key: const Key('osd-btn-play-pause'),
                width: _u(38),
                height: _u(38),
                decoration: const BoxDecoration(color: Color(0x14EEF1F3), shape: BoxShape.circle),
                alignment: Alignment.center,
                child: Icon(
                  timeshiftState.paused ? AppIcons.play : AppIcons.pause,
                  color: TvColors.accent,
                  size: _u(18),
                ),
              );
              if (!playEnabled) {
                play = Opacity(opacity: 0.3, child: play);
              } else {
                play = GestureDetector(onTap: widget.onTogglePlayPause, child: play);
              }
              return Row(
                children: [
                  play,
                  SizedBox(width: _u(14)),
                  Expanded(
                    child: _tvProgressBar(
                      progress: parts.progress,
                      buffered: parts.bufferedFraction,
                      height: 6,
                    ),
                  ),
                  SizedBox(width: _u(14)),
                  Text(
                    _elapsedLabel(parts.position, parts.duration),
                    key: const Key('osd-elapsed'),
                    style: TextStyle(
                      color: const Color(0xADEEF1F3),
                      fontSize: _u(15),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );

    final timesStyle = TextStyle(
      color: const Color(0xADEEF1F3),
      fontSize: _u(17),
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final expandedTimeline = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: _u(8),
          runSpacing: _u(8),
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _tvTransportButton(
              const Key('osd-btn-previous'),
              AppIcons.skipPrevious,
              'Prev',
              enabled: widget.onPreviousProgram != null,
              focused: _focused == _previousProgram,
              onTap: widget.onPreviousProgram,
            ),
            _tvTransportButton(
              const Key('osd-btn-rewind'),
              AppIcons.rewind,
              '10s',
              enabled: widget.onRewind != null,
              focused: _focused == _rewind,
              onTap: widget.onRewind,
            ),
            _tvTransportButton(
              const Key('osd-btn-play-pause'),
              timeshiftState.paused ? AppIcons.play : AppIcons.pause,
              timeshiftState.paused ? 'Play' : 'Pause',
              primary: true,
              enabled: widget.onTogglePlayPause != null,
              focused: _focused == _playPause,
              onTap: widget.onTogglePlayPause,
            ),
            _tvTransportButton(
              const Key('osd-btn-fast-forward'),
              AppIcons.fastForward,
              '10s',
              enabled: widget.onFastForward != null,
              focused: _focused == _fastForward,
              onTap: widget.onFastForward,
            ),
            _tvTransportButton(
              const Key('osd-btn-next'),
              AppIcons.skipNext,
              'Next',
              enabled: widget.onNextProgram != null,
              focused: _focused == _nextProgram,
              onTap: widget.onNextProgram,
            ),
            if (offLive && widget.timeshift != null)
              ValueListenableBuilder<int>(
                valueListenable: _tick,
                builder: (context, _, _) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: _u(8),
                      height: _u(8),
                      decoration: const BoxDecoration(color: TvColors.warn, shape: BoxShape.circle),
                    ),
                    SizedBox(width: _u(8)),
                    Text(
                      timeshiftStatusLabel(timeshiftState, widget.now().toUtc()),
                      key: const Key('osd-timeshift-status'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: TvColors.warn,
                        fontSize: _u(16),
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            if (offLive && widget.timeshift != null && widget.onGoLive != null)
              _tvTransportButton(
                const Key('osd-btn-go-live'),
                AppIcons.goLive,
                'Go live',
                warn: true,
                focused: _focused == _goLive,
                onTap: widget.onGoLive,
              ),
          ],
        ),
        SizedBox(height: _u(14)),
        RepaintBoundary(
          child: ValueListenableBuilder<int>(
            valueListenable: _tick,
            builder: (context, _, _) {
              final parts = _progressParts(
              channelOnly: channelOnly,
              progressByClock: progressByClock,
              startAt: startAt,
              endAt: endAt,
            );
            final pct = (parts.progress * 100).round();
            final remaining = parts.duration - parts.position;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _tvProgressBar(
                  progress: parts.progress,
                  buffered: parts.bufferedFraction,
                  height: 6,
                ),
                SizedBox(height: _u(8)),
                Row(
                  children: [
                    Text(_hhmm(startAt), style: timesStyle),
                    SizedBox(width: _u(12)),
                    Text(
                      _elapsedLabel(parts.position, parts.duration),
                      key: const Key('osd-elapsed'),
                      style: timesStyle,
                    ),
                    SizedBox(width: _u(12)),
                    Expanded(
                      child: Text(
                        '$pct% · ${remaining > Duration.zero ? _tvSpan(remaining) : '0m'} left',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: timesStyle.copyWith(color: TvColors.muted),
                      ),
                    ),
                    SizedBox(width: _u(12)),
                    Text(_hhmm(endAt), style: timesStyle),
                  ],
                ),
              ],
            );
            },
          ),
        ),
      ],
    );

    final quietActions = <Widget>[
      _tvQuietAction(
        const Key('osd-btn-channels'),
        AppIcons.channels,
        'Channels',
        focused: _focused == _channelsAction,
        onTap: widget.onOpenChannels,
      ),
      if (hasSubtitles)
        _tvQuietAction(
          const Key('osd-btn-captions'),
          AppIcons.captions,
          'Subtitles',
          focused: _focused == _captions,
          onTap: widget.onOpenSubtitles,
        ),
      if (hasAudioChoice)
        _tvQuietAction(
          const Key('osd-btn-audio'),
          AppIcons.volume,
          'Audio',
          focused: _focused == _audio,
          onTap: widget.onOpenAudio,
        ),
      _tvQuietAction(
        const Key('osd-btn-dimmer'),
        AppIcons.dimmer,
        'Dimmer',
        focused: _focused == _dimmer,
        onTap: widget.onToggleDimmer,
        onLongPress: widget.onOpenDimmerLevel,
      ),
      if (Dimmer.active.value)
        _tvQuietAction(
          const Key('osd-btn-dimmer-level'),
          AppIcons.dimmer,
          dimLevelLabel(Dimmer.level.value),
          focused: _focused == _dimmerLevel,
          onTap: widget.onOpenDimmerLevel,
        ),
      _tvQuietAction(
        const Key('osd-btn-settings'),
        AppIcons.settings,
        'Settings',
        focused: _focused == _settingsAction,
        onTap: _openQuickPanel,
      ),
      if (widget.showDebugLogButton && widget.debugLogVisible != null)
        _tvQuietAction(
          const Key('osd-btn-debug-log'),
          AppIcons.debugLog,
          widget.debugLogVisible!.value ? 'Logs on' : 'Logs off',
          focused: _focused == _debugLog,
          onTap: widget.onToggleDebugLog,
        ),
    ];

    final bottomDeck = Container(
      padding: EdgeInsets.fromLTRB(
        _u(64) + insets.left,
        0,
        _u(64) + insets.right,
        _u(40) + insets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: _u(950)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  itemLabel,
                  key: const Key('osd-item-title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: TvColors.text,
                    fontSize: _u(52),
                    fontWeight: FontWeight.w800,
                    letterSpacing: _u(-2.3),
                    height: 1,
                    shadows: [
                      Shadow(color: const Color(0x80000000), blurRadius: _u(26), offset: Offset(0, _u(4))),
                    ],
                  ),
                ),
                SizedBox(height: _u(10)),
                meta,
              ],
            ),
          ),
          SizedBox(height: _u(18)),
          if (focusMode) expandedTimeline else compactTimeline,
          if (widget.recentChannels.isNotEmpty) ...[
            SizedBox(height: _u(16)),
            Row(
              children: [
                Text(
                  'Channels',
                  key: const Key('osd-channels-title'),
                  style: TextStyle(color: TvColors.text, fontSize: _u(16), fontWeight: FontWeight.w700),
                ),
                SizedBox(width: _u(14)),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final c in widget.recentChannels)
                          _tvChannelCard(c, focused: _focused == '$_channelPrefix${c.id}'),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
          SizedBox(height: _u(10)),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: _u(8),
              runSpacing: _u(4),
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.end,
              children: quietActions,
            ),
          ),
        ],
      ),
    );

    Widget fade(Widget child, [Key? key]) {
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
        Positioned.fill(
          child: IgnorePointer(
            child: fade(
              Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x1402040A), Color(0x9E02040A), Color(0xF002040A)],
                    stops: [0.24, 0.62, 1.0],
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: _u(56) + insets.top,
          left: _u(64) + insets.left,
          child: fade(RepaintBoundary(child: sceneBug)),
        ),
        Positioned(
          top: _u(56) + insets.top,
          right: _u(64) + insets.right,
          child: fade(clock, const Key('osd-clock-fade')),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: fade(bottomDeck, const Key('osd-panel-fade')),
        ),
        if (_quickPanelOpen)
          Positioned.fill(
            child: fade(RepaintBoundary(child: _tvQuickPanel(context))),
          ),
      ],
    );
  }

  Widget _buildLegacy(BuildContext context) {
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
