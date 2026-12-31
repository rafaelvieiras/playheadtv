// Tier-1 on-screen track picker (issue #3's stream selector, tier 1 — see
// AGENTS.md's "6-button baseline" and
// services/stream_selection_resolver.dart's TierOneOverride): the required
// 6-button-only path to pick, for the currently playing channel, which
// audio/subtitle track to use. Same non-setState convention as
// widgets/epg_overlay.dart: the parent (_ChannelPlayerPageState in
// main.dart) gates this behind a ValueNotifier<bool>
// (_trackPickerOpenNotifier) + ValueListenableBuilder — the video widgets
// underneath are never rebuilt by opening/closing this (see AGENTS.md's
// GL-texture gotcha for why that's load-bearing, not style).
//
// Navigation, same "row vs column" split already used by EpgOverlay
// (moveRow/moveColumn): raw Up/Down (bypassing InputAction, captured by
// the parent — they must NOT fall through to an actual channel switch while
// this is open) move focus within the currently active panel (Audio or
// Subtitle); raw Left/Right (bypassing InputAction, same 2D-grid exception
// already used for the EPG's column navigation) switch which panel is
// active — there are only 2 panels, so both directions just toggle. Select
// picks the focused option; Back closes without applying anything.
//
// `singlePanel` shows only `initialPanel` (the OSD's CC and audio buttons each
// open their own picker); Left/Right then do nothing. The two-panel layout is
// kept for the optional `trackSelector` accelerator.
//
// Touch: a tap on an option picks it (the same `onSelect` Select gives), a tap
// outside the panel closes the picker (the same `onClose` Back gives), and a
// phone floors each row at `OsdMetrics.minTapTarget`. The TV keeps its row
// height exactly, which is what its frozen goldens record.
import 'package:flutter/material.dart';

import '../tv/tv_theme.dart';
import '../ui/form_factor.dart';
import '../ui/osd_metrics.dart';
import '../ui/ui_scale.dart';

/// One selectable entry in a panel. `index` is the position in the SAME list
/// `getMediaInfo()` returned it from (`info.audio[index]`/
/// `info.subtitle[index]`) — the same indices `setAudioTracks`/
/// `setSubtitleTracks` and `TrackCandidate` (stream_selection_resolver.dart)
/// already use. `index == -1` only appears in the Subtitle panel: the
/// virtual "None" entry (explicitly disables subtitles).
class TrackOption {
  final int index;
  final String label;
  const TrackOption({required this.index, required this.label});
}

enum TrackSelectorPanel { audio, subtitle }

class TrackSelectorOverlay extends StatefulWidget {
  final List<TrackOption> audioOptions;
  final List<TrackOption> subtitleOptions;
  final int initialAudioFocusIndex;
  final int initialSubtitleFocusIndex;
  final TrackSelectorPanel initialPanel;
  final bool singlePanel;
  final void Function(TrackSelectorPanel panel, TrackOption option) onSelect;
  final VoidCallback onClose;

  const TrackSelectorOverlay({
    required Key key,
    required this.audioOptions,
    required this.subtitleOptions,
    this.initialAudioFocusIndex = 0,
    this.initialSubtitleFocusIndex = 0,
    this.initialPanel = TrackSelectorPanel.audio,
    this.singlePanel = false,
    required this.onSelect,
    required this.onClose,
  }) : super(key: key);

  @override
  State<TrackSelectorOverlay> createState() => TrackSelectorOverlayState();
}

class TrackSelectorOverlayState extends State<TrackSelectorOverlay> {
  late TrackSelectorPanel _activePanel;
  late int _focusedAudio;
  late int _focusedSubtitle;
  late int _selectedAudio;
  late int _selectedSubtitle;

  @override
  void initState() {
    super.initState();
    _activePanel = widget.initialPanel;
    _focusedAudio = widget.initialAudioFocusIndex.clamp(0, _lastIndex(widget.audioOptions));
    _focusedSubtitle = widget.initialSubtitleFocusIndex.clamp(0, _lastIndex(widget.subtitleOptions));
    // The initial focus is the track the player is currently using; the TV
    // Variant B modal keeps that row marked as Selected while focus moves.
    _selectedAudio = _focusedAudio;
    _selectedSubtitle = _focusedSubtitle;
  }

  static int _lastIndex(List<TrackOption> options) => options.isEmpty ? 0 : options.length - 1;

  List<TrackOption> get _activeOptions =>
      _activePanel == TrackSelectorPanel.audio ? widget.audioOptions : widget.subtitleOptions;
  int get _focusedIndex => _activePanel == TrackSelectorPanel.audio ? _focusedAudio : _focusedSubtitle;

  /// Called by the parent on KeyDownEvent of raw arrowDown (delta 1) /
  /// arrowUp (delta -1) — moves focus within the active panel,
  /// without wrapping (same as EpgOverlay.moveRow).
  void moveFocus(int delta) {
    final options = _activeOptions;
    if (options.isEmpty) return;
    final next = (_focusedIndex + delta).clamp(0, options.length - 1);
    setState(() {
      if (_activePanel == TrackSelectorPanel.audio) {
        _focusedAudio = next;
      } else {
        _focusedSubtitle = next;
      }
    });
  }

  /// Called by the parent on raw arrowLeft/arrowRight KeyDownEvent — only 2
  /// panels exist, so either direction just toggles which one is active.
  /// No-op if the other panel has nothing to focus (e.g. no subtitle tracks
  /// at all — the "None" entry is always present, so this only happens if
  /// the caller passed an empty subtitleOptions, which the parent never
  /// does).
  void switchPanel() {
    if (widget.singlePanel) return;
    if (widget.audioOptions.isEmpty || widget.subtitleOptions.isEmpty) return;
    setState(() {
      _activePanel = _activePanel == TrackSelectorPanel.audio ? TrackSelectorPanel.subtitle : TrackSelectorPanel.audio;
    });
  }

  void selectFocused() {
    final options = _activeOptions;
    if (options.isEmpty || _focusedIndex >= options.length) return;
    widget.onSelect(_activePanel, options[_focusedIndex]);
  }

  /// A tap on an option: it becomes the active panel's focused one and is
  /// picked, which is exactly what walking to it and pressing Select does.
  void tapOption(TrackSelectorPanel panel, int index, List<TrackOption> options) {
    if (index < 0 || index >= options.length) return;
    setState(() {
      _activePanel = panel;
      if (panel == TrackSelectorPanel.audio) {
        _focusedAudio = index;
      } else {
        _focusedSubtitle = index;
      }
    });
    widget.onSelect(panel, options[index]);
  }

  // Pixels at 1080p scaled to this screen (the shared UiScale).
  double _u(double px) => context.ui(px);

  // The same, floored at a touch target where the family asks for one (0 on a
  // television, so its rows do not move).
  double _tap(double px) => context.uiTouch(px, min: OsdMetrics.of(context.formFactor).minTapTarget);

  Widget _buildPanel(String title, TrackSelectorPanel panel, List<TrackOption> options, int focusedIndex) {
    final isActive = _activePanel == panel;
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: TextStyle(
              color: isActive ? Colors.white : Colors.white54,
              fontWeight: FontWeight.bold,
              fontSize: _u(20),
            ),
          ),
          SizedBox(height: _u(10)),
          if (options.isEmpty)
            Text(
              '(none available)',
              style: TextStyle(color: Colors.white38, fontSize: _u(18)),
            )
          else
            for (var i = 0; i < options.length; i++)
              GestureDetector(
                onTap: () => tapOption(panel, i, options),
                child: Container(
                key: Key('track-option-${panel.name}-${options[i].index}'),
                width: double.infinity,
                constraints: BoxConstraints(minHeight: _tap(36)),
                margin: EdgeInsets.symmetric(vertical: _u(3)),
                padding: EdgeInsets.symmetric(horizontal: _u(14), vertical: _u(9)),
                decoration: BoxDecoration(
                  color: (isActive && i == focusedIndex) ? Colors.white24 : Colors.transparent,
                  border: Border.all(
                    color: (isActive && i == focusedIndex) ? Colors.white : Colors.white12,
                    width: _u(1.5),
                  ),
                  borderRadius: BorderRadius.circular(_u(6)),
                ),
                alignment: Alignment.centerLeft,
                child: Text(
                  options[i].label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white, fontSize: _u(18)),
                ),
              ),
              ),
        ],
      ),
    );
  }

  Widget _buildTv(BuildContext context) {
    final panel = _activePanel;
    final options = _activeOptions;
    final focusedIndex = _focusedIndex;
    final selectedIndex = panel == TrackSelectorPanel.audio ? _selectedAudio : _selectedSubtitle;
    final title = panel == TrackSelectorPanel.audio ? 'Audio' : 'Subtitles';
    final note = panel == TrackSelectorPanel.audio
        ? 'Audio follows the channel default. A manual pick stays for this channel until it changes.'
        : 'Subtitles stay on for this channel until you change them.';
    final screen = MediaQuery.sizeOf(context);
    final top = _u(140);
    final right = _u(64);
    final maxWidth = _u(600);
    final available = screen.width - right - _u(64);
    final panelWidth = available > 0 && available < maxWidth ? available : maxWidth;

    final rows = <Widget>[];
    if (options.isEmpty) {
      rows.add(Text('(none available)', style: TextStyle(color: TvColors.muted, fontSize: _u(18))));
    } else {
      for (var i = 0; i < options.length; i++) {
        final option = options[i];
        final isFocused = i == focusedIndex;
        final isCurrent = i == selectedIndex;
        final row = Container(
          key: Key('track-option-${panel.name}-${option.index}'),
          constraints: BoxConstraints(minHeight: _u(76)),
          padding: EdgeInsets.symmetric(
            horizontal: _u(isFocused ? 15 : 16),
            vertical: _u(isFocused ? 12 : 13),
          ),
          decoration: BoxDecoration(
            color: isFocused ? TvColors.surface3 : const Color(0x94101C2B),
            borderRadius: BorderRadius.circular(_u(12)),
            border: Border.all(
              color: isFocused
                  ? TvColors.focus
                  : (isCurrent ? const Color(0x479FD0E6) : TvColors.line),
              width: _u(isFocused ? 3 : 2),
            ),
            boxShadow: isFocused
                ? [
                    BoxShadow(color: const Color(0x1F9FD0E6), spreadRadius: _u(4)),
                    BoxShadow(color: const Color(0x299FD0E6), blurRadius: _u(24)),
                  ]
                : null,
          ),
          child: Row(
            children: [
              Container(
                width: _u(28),
                height: _u(28),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isCurrent ? TvColors.accent : Colors.transparent,
                  border: Border.all(
                    color: isCurrent ? TvColors.accent : TvColors.lineStrong,
                    width: _u(2),
                  ),
                ),
                alignment: Alignment.center,
                child: isCurrent
                    ? SizedBox(
                        width: _u(17),
                        height: _u(17),
                        child: CustomPaint(painter: _TvCheckPainter(color: TvColors.onPrimary)),
                      )
                    : null,
              ),
              SizedBox(width: _u(15)),
              Expanded(
                child: Text(
                  option.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: TvColors.text,
                    fontSize: _u(23),
                    fontWeight: FontWeight.w700,
                    letterSpacing: _u(-0.23),
                  ),
                ),
              ),
              if (isCurrent) ...[
                SizedBox(width: _u(12)),
                Container(
                  padding: EdgeInsets.symmetric(horizontal: _u(9), vertical: _u(5)),
                  decoration: BoxDecoration(
                    color: const Color(0x1A9FD0E6),
                    borderRadius: BorderRadius.circular(_u(8)),
                    border: Border.all(color: const Color(0x479FD0E6)),
                  ),
                  child: Text(
                    'Selected',
                    style: TextStyle(color: TvColors.accent, fontSize: _u(14), fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ],
          ),
        );
        rows.add(
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => tapOption(panel, i, options),
            child: row,
          ),
        );
      }
    }

    return Stack(
      key: const Key('track-selector-overlay'),
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onClose,
            child: const ColoredBox(color: Color(0x9402040A)),
          ),
        ),
        Positioned(
          top: top,
          right: right,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: screen.height - top - _u(56)),
            child: Container(
              width: panelWidth,
              padding: EdgeInsets.all(_u(28)),
              decoration: BoxDecoration(
                color: const Color(0xF508111D),
                borderRadius: BorderRadius.circular(_u(18)),
                border: Border.all(color: TvColors.lineStrong),
                boxShadow: [
                  BoxShadow(color: const Color(0x9E000000), blurRadius: _u(90), offset: Offset(0, _u(30))),
                ],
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
                              'Track selector',
                              style: TextStyle(
                                color: TvColors.accent,
                                fontSize: _u(16),
                                fontWeight: FontWeight.w700,
                                letterSpacing: _u(1.44),
                              ),
                            ),
                            SizedBox(height: _u(7)),
                            Text(
                              title,
                              style: TextStyle(
                                color: TvColors.text,
                                fontSize: _u(40),
                                fontWeight: FontWeight.w800,
                                letterSpacing: _u(-1.6),
                                height: 1,
                              ),
                            ),
                            if (!widget.singlePanel) ...[
                              SizedBox(height: _u(8)),
                              Text(
                                'Left / Right switches Audio and Subtitles',
                                style: TextStyle(color: TvColors.muted, fontSize: _u(15)),
                              ),
                            ],
                          ],
                        ),
                      ),
                      GestureDetector(
                        onTap: widget.onClose,
                        child: Container(
                          key: const Key('track-selector-close'),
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
                  SizedBox(height: _u(18)),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < rows.length; i++) ...[
                            if (i > 0) SizedBox(height: _u(10)),
                            rows[i],
                          ],
                        ],
                      ),
                    ),
                  ),
                  SizedBox(height: _u(18)),
                  Container(
                    padding: EdgeInsets.symmetric(horizontal: _u(16), vertical: _u(14)),
                    decoration: BoxDecoration(
                      color: const Color(0x0F9FD0E6),
                      borderRadius: BorderRadius.circular(_u(12)),
                      border: Border.all(color: const Color(0x2B9FD0E6)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: _u(20),
                          height: _u(20),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: TvColors.accent, width: _u(1.5)),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            'i',
                            style: TextStyle(
                              color: TvColors.accent,
                              fontSize: _u(13),
                              fontWeight: FontWeight.w700,
                              height: 1,
                            ),
                          ),
                        ),
                        SizedBox(width: _u(10)),
                        Expanded(
                          child: Text(
                            note,
                            style: TextStyle(color: TvColors.muted, fontSize: _u(16), height: 1.4),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (context.formFactor == ClientFormFactor.tv) return _buildTv(context);
    return Stack(
      key: const Key('track-selector-overlay'),
      children: [
        // Tapping the dim area closes the picker, the way Back does: on a phone
        // the only other way out would be the system Back gesture.
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onClose,
            child: Container(color: Colors.black.withValues(alpha: 0.75)),
          ),
        ),
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: _u(720), maxHeight: _u(560)),
            child: Container(
              padding: EdgeInsets.all(_u(28)),
              decoration: BoxDecoration(
                color: Colors.grey.shade900,
                borderRadius: BorderRadius.circular(_u(16)),
                border: Border.all(color: Colors.white24),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.singlePanel
                        ? (widget.initialPanel == TrackSelectorPanel.audio ? 'Audio' : 'Subtitles')
                        : 'Track selector',
                    style: TextStyle(color: Colors.white, fontSize: _u(26), fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: _u(20)),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!widget.singlePanel || widget.initialPanel == TrackSelectorPanel.audio)
                        _buildPanel('Audio', TrackSelectorPanel.audio, widget.audioOptions, _focusedAudio),
                      if (!widget.singlePanel) SizedBox(width: _u(32)),
                      if (!widget.singlePanel || widget.initialPanel == TrackSelectorPanel.subtitle)
                        _buildPanel('Subtitle', TrackSelectorPanel.subtitle, widget.subtitleOptions, _focusedSubtitle),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TvCheckPainter extends CustomPainter {
  final Color color;
  const _TvCheckPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.16
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()
      ..moveTo(size.width * 0.2, size.height * 0.52)
      ..lineTo(size.width * 0.42, size.height * 0.72)
      ..lineTo(size.width * 0.82, size.height * 0.28);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _TvCheckPainter oldDelegate) => oldDelegate.color != color;
}
