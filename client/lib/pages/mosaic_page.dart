// Mosaic screen: the home shown when there's no watched-channel history yet
// (see `_InitialRouteResolver` in main.dart), and the destination of the Home
// key from the player. Visual model: an old satellite-TV waiting screen —
// channel logos around the edge, one "live" channel playing in the middle
// (here decorative: its own VideoPlayerController, without the player's
// crossfade/preload engine).
//
// Layout: a FRAME of up to 12 tiles (`mosaicRingSlots`) surrounds the featured
// video, which occupies the central 2x2 block of a 4x4 grid. The frame fills
// the screen vertically (mosaic_layout.dart) and everything in it scales with
// it and with the app-wide UiScale (widgets/mosaic_frame.dart). Navigation is
// spatial (mosaic_nav.dart): each arrow goes to the nearest occupied tile in
// that direction, the featured block being one target. Literal
// (arrowLeft/Right/Up/Down) + Enter, bypassing KeyBindingsService/InputAction —
// a deliberate decision, a 2D grid is a different context from the linear
// player (see AGENTS.md).
//
// Back (`InputAction.back`, Esc by default) is the one remappable key here: it
// opens the "Exit Playhead TV?" confirmation, the only way to leave the app.
// Cancel has the focus; Back or Cancel closes it; Exit tears down (preview
// controller, display wake lock, syncer) and terminates (services/app_exit.dart).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../video/playback_capability.dart';
import '../video/playback_plan.dart';
import '../video/video_engine.dart';
import '../util/controller_lifecycle.dart';

import '../cache/offline_runtime.dart';
import '../plugin/channel_filter.dart';
import '../cache/schedule_sync.dart';
import '../main.dart';
import '../playhead_api.dart';
import '../services/perf_trace.dart';
import '../services/loudness_probe.dart';
import '../services/loudness_service.dart';
import '../ui/form_factor.dart';
import '../ui/app_routes.dart';
import '../ui/ui_scale.dart';
import '../mosaic_nav.dart';
import '../mosaic_tiles.dart';
import '../tv/tv_nav.dart';
import '../tv/tv_theme.dart';
import '../widgets/exit_dialog.dart';
import '../widgets/channel_logo.dart';
import '../widgets/mosaic_frame.dart';
import '../widgets/phone_mosaic_view.dart';
import '../input/input_action.dart';
import '../platform/platform.dart';
import '../services/app_exit.dart';
import '../services/screen_awake.dart';
import '../services/settings_service.dart';
import 'settings_page.dart';
import '../log/log.dart';

class MosaicPage extends StatefulWidget {
  const MosaicPage({super.key});

  @override
  State<MosaicPage> createState() => _MosaicPageState();
}

/// How long the mosaic waits before asking a plugin for the featured channel's
/// stream. A plugin-backed preview is not free: the host starts an extractor and
/// a remux for it, so a visit that lasts a second (Back, then straight into
/// another channel) must not start one. Long enough to skip a passing look,
/// short enough that a viewer who stays gets the picture.
const mosaicPluginPreviewDwell = Duration(milliseconds: 2500);

class _MosaicPageState extends State<MosaicPage> with WidgetsBindingObserver {
  late OfflineRuntime _runtime;
  late SettingsService _settings;
  KeyBindingsService? _keyBindings;
  bool _exitDialogOpen = false;
  // True while focus is inside the top bar: the page's key handler then leaves
  // arrows to Flutter's directional traversal so Left/Right walk the tabs and
  // Down returns to the mosaic.
  bool _topBarFocused = false;
  int _tileFocusBeforeTopBar = 0;

  bool _loading = true;
  String? _error;

  List<PlayheadChannel> _allChannels = [];
  PlayheadChannel? _featured;
  List<MosaicTile> _tiles = [];
  List<FocusNode> _focusNodes = [];
  // Live focus: the frame/column listens per tile, so moving the ring does not
  // rebuild the page (or every tile's widget tree) on every arrow.
  final ValueNotifier<int> _focus = ValueNotifier<int>(0);
  // The previous arrow move (where it came from and which way), so the exact
  // opposite arrow returns to the origin (mosaic_nav.dart, `returnTo`).
  ({int from, MosaicDirection direction})? _lastMove;

  // The preview arrives asynchronously: a notifier lets the featured tile
  // rebuild alone instead of rebuilding the whole mosaic when it becomes ready.
  final ValueNotifier<VideoPlayback?> _preview = ValueNotifier<VideoPlayback?>(null);
  final ValueNotifier<int> _previewPulse = ValueNotifier<int>(0);
  // Bumped whenever the preview is torn down because the app left the screen,
  // so a preview still opening at that moment is discarded when it finishes.
  int _previewGeneration = 0;
  bool _appHidden = false;

  final FocusNode _pageFocusNode = FocusNode();

  /// Ring on a television and on the desktop, one column on a phone.
  ///
  /// Followed, not snapshotted: the form factor is decided at boot, and this page
  /// can be built before the platform has answered (the probe is asynchronous),
  /// in which case the default `tv` would leave a phone showing the ring until
  /// the next start. `_onFormFactorChanged` re-lays the tiles out once the answer
  /// arrives. It is never re-derived from a resize, which is the rule in
  /// docs/ARCHITECTURE.md "Client form factors".
  MosaicLayoutMode _layoutMode = _modeFor(ClientFormFactorState.notifier.value);

  static MosaicLayoutMode _modeFor(ClientFormFactor factor) => switch (factor) {
    ClientFormFactor.phone => MosaicLayoutMode.list,
    ClientFormFactor.tv || ClientFormFactor.desktopWeb => MosaicLayoutMode.ring,
  };

  @override
  void initState() {
    super.initState();
    // Perf window: the first frames of the mosaic (the tiles, plus the preview
    // opening behind them).
    PerfTrace.begin('mosaic_open');
    PerfTrace.endIn(const Duration(milliseconds: 600));
    WidgetsBinding.instance.addObserver(this);
    ClientFormFactorState.notifier.addListener(_onFormFactorChanged);
    _bootstrap();
  }

  // The platform answered (or changed its mind): the tiles of the other family
  // are a different list, so they are rebuilt, focus included.
  void _onFormFactorChanged() {
    final mode = _modeFor(ClientFormFactorState.notifier.value);
    if (!mounted || mode == _layoutMode) return;
    _layoutMode = mode;
    if (_allChannels.isEmpty) return;
    setState(_resolveTiles);
    if (_focusNodes.isNotEmpty) {
      final index = (_focus.value < 0 ? 0 : _focus.value).clamp(0, _focusNodes.length - 1);
      _focusNodes[index].requestFocus();
    }
  }

  // The preview plays with audio, so it must stop when the app is hidden or
  // paused (Android Home, a minimized window) and come back when it returns.
  // `inactive` (focus lost, window still visible) keeps it running.
  @override
  /// Android sends Back twice: as a key event (handled below) and as a navigation
  /// pop. The pop used to fall through to the platform, which finishes the
  /// activity, so the exit dialog appeared and the app left before anyone could
  /// answer it. `true` means "handled", and `false` leaves the key to Flutter so
  /// it can close whatever is pushed on top of this page.
  @override
  Future<bool> didPopRoute() async {
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return false;
    unawaited(_confirmExit());
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      if (_appHidden) return;
      _appHidden = true;
      _previewGeneration++;
      unawaited(_stopPreview());
    } else if (state == AppLifecycleState.resumed) {
      if (!_appHidden) return;
      _appHidden = false;
      if (mounted && !_loading && _preview.value == null) unawaited(_startPreview());
    }
  }

  Future<void> _stopPreview() async {
    final preview = _preview.value;
    if (preview == null) return;
    Log.info('mosaic', 'app hidden: stopping the preview');
    // Muted before the tree drops its surface: `disposeController` waits for a
    // frame, and a hidden app draws none, so the bound below is the real delay —
    // long enough to keep hearing the featured channel after Home went down.
    unawaited(preview.setVolume(0).catchError((_) {}));
    if (mounted) _preview.value = null;
    // Let the tree drop the surface first. A hidden app draws no frames, so
    // this wait would never end without the bound (and the preview would stay
    // alive, audible, behind the user's back).
    await WidgetsBinding.instance.endOfFrame.timeout(const Duration(milliseconds: 500), onTimeout: () {});
    await disposeController(preview);
  }

  // Settings can change the channel list under this screen: turning a plugin off
  // takes away the channels it feeds, and clearing the cache empties the list.
  // Rebuilding the frame on return is what stops the mosaic from offering — and
  // previewing — a channel that can no longer play. Nothing is touched when the
  // set is the same, so a visit that changed nothing costs no preview restart.
  Future<void> _reloadAfterSettings() async {
    final runtime = _runtime;
    await runtime.refreshAvailability();
    if (!mounted) return;
    final playable = playableChannels(runtime.cache.channels(), runtime.availability);
    final visible = playable.visible;
    final before = {for (final channel in _allChannels) channel.id};
    final after = {for (final channel in visible) channel.id};
    if (before.length == after.length && before.containsAll(after)) return;
    _previewGeneration++;
    await _stopPreview();
    if (!mounted) return;
    if (visible.isEmpty) {
      final status = runtime.syncer.status.value;
      setState(() {
        _allChannels = const [];
        _tiles = const [];
        _featured = null;
        _error = playable.allHiddenByPlugins
            ? 'No channel can play on this device yet. ${playable.reasons.join(' ')} '
                '${playable.nextStep ?? ''}'
                .trimRight()
            : status.lastSucceeded
                ? 'ERROR: no channels configured on the backend (GET /channels is empty)'
                : 'ERROR: failed to load channels: ${status.lastError}';
      });
      return;
    }
    setState(() {
      _error = null;
      _allChannels = visible;
      _resolveTiles();
    });
    unawaited(_startPreview());
  }

  Future<void> _bootstrap() async {
    try {
      final settings = await SettingsService.create();
      _keyBindings = KeyBindingsService(settings);
      // Channels come from the offline cache, so the home works with the
      // backend down. A first run has nothing cached and waits for the
      // backend; otherwise the startup refresh only gets a moment to bring
      // fresh data.
      _runtime = await OfflineRuntime.ensure();
      await _runtime.syncer.syncNow().timeout(startupSyncWait, onTimeout: () => SyncOutcome.offline);
      var channels = _runtime.cache.channels();
      if (channels.isEmpty) {
        await _runtime.syncer.syncNow();
        channels = _runtime.cache.channels();
      }
      // The same refresh the backend just did may have brought a channel whose
      // source needs a plugin.
      await _runtime.refreshAvailability();
      final playable = playableChannels(channels, _runtime.availability);
      channels = playable.visible;
      if (!mounted) return;
      if (channels.isEmpty) {
        final status = _runtime.syncer.status.value;
        setState(() {
          _loading = false;
          _error = playable.allHiddenByPlugins
              ? 'No channel can play on this device yet. ${playable.reasons.join(' ')} '
                  '${playable.nextStep ?? ''}'
                  .trimRight()
              : status.lastSucceeded
                  ? 'ERROR: no channels configured on the backend (GET /channels is empty)'
                  : 'ERROR: failed to load channels: ${status.lastError}';
        });
        return;
      }
      _settings = settings;
      _allChannels = channels;
      _resolveTiles();
      setState(() => _loading = false);
      _ensureRingFocus();
      unawaited(_startPreview());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'ERROR: failed to load channels: $e';
      });
    }
  }

  // Which tiles this form factor shows, and in what order: the pure decision
  // lives in mosaic_tiles.dart. The ring caps at the frame's cells and shuffles
  // the tail; the phone's list holds every channel in number order.
  void _resolveTiles() {
    for (final node in _focusNodes) {
      node.dispose();
    }
    final built = buildMosaicTiles(
      channels: _allChannels,
      recentIds: _settings.recentChannelIds,
      mode: _layoutMode,
    );
    _featured = built.tiles.isEmpty ? null : built.tiles[0].channel;
    _tiles = built.tiles;
    _focusNodes = List.generate(_tiles.length, (i) {
      final node = FocusNode(debugLabel: 'mosaic-tile-$i');
      // Directional traversal (top bar <-> mosaic) moves focus without going
      // through _focusIndex, so keep the ring's live focus in step with it.
      node.addListener(() {
        if (!mounted) return;
        if (node.hasPrimaryFocus && _focus.value != i) {
          // Focus arrived through directional traversal, not an arrow move.
          _lastMove = null;
          _focus.value = i;
        }
      });
      return node;
    });
    final nextFocus = _topBarFocused ? -1 : 0;
    if (_focus.value != nextFocus) _focus.value = nextFocus;
  }

  // The television page has no focusable wrapper of its own (it would become a
  // traversal target); put the initial focus on the featured cell once the
  // frame is laid out.
  void _ensureRingFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _layoutMode != MosaicLayoutMode.ring || _focusNodes.isEmpty) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null && primary != FocusManager.instance.rootScope && primary.hasFocus) return;
      final index = (_focus.value < 0 ? 0 : _focus.value).clamp(0, _focusNodes.length - 1);
      _focusNodes[index].requestFocus();
    });
  }

  void _onTopBarFocusChanged(bool focused) {
    if (!mounted) return;
    _topBarFocused = focused;
    if (focused) {
      if (_focus.value >= 0) {
        _tileFocusBeforeTopBar = _focus.value;
        _focus.value = -1;
      }
    } else if (_focus.value < 0) {
      _focus.value = _tileFocusBeforeTopBar.clamp(0, _focusNodes.isEmpty ? 0 : _focusNodes.length - 1);
    }
  }

  bool _isOnTopRow(int index) {
    if (index <= 0 || index - 1 >= mosaicRingSlots.length) return false;
    return mosaicRingSlots[index - 1].row == 0;
  }

  // Decorative preview of the featured tile: a single VideoPlayerController
  // (no preload/crossfade), with audio (default volume), started at the real
  // position of the item that would be "live" right now. Any failure here
  // (network, empty EPG, etc.) just leaves the tile on its placeholder —
  // never blocks the mosaic.
  Future<void> _startPreview() async {
    final featured = _featured;
    if (featured == null || _appHidden) return;
    final generation = _previewGeneration;
    try {
      final now = DateTime.now().toUtc();
      // From the offline cache: the first program on air or ahead.
      final entries = _runtime.cache.entries(featured.id, now, now.add(const Duration(hours: 1)));
      if (!mounted || entries.isEmpty) return;
      final entry = entries.first;
      // A grouped tail has no source id of its own: preview the clip on air.
      var externalId = entry.externalId;
      var itemStart = entry.startAt;
      var itemEnd = entry.endAt;
      var videoCodec = entry.videoCodec;
      var container = entry.container;
      var audioCodec = entry.audioCodec;
      var audioChannels = entry.audioChannels;
      var width = entry.width;
      var height = entry.height;
      if (entry.isTailGroup) {
        final clip = entry.clips.firstWhere((c) => c.endAt.isAfter(now), orElse: () => entry.clips.first);
        externalId = clip.externalId;
        itemStart = clip.startAt;
        itemEnd = clip.endAt;
        videoCodec = clip.videoCodec;
        container = clip.container;
        audioCodec = clip.audioCodec;
        audioChannels = clip.audioChannels;
        width = clip.width;
        height = clip.height;
      }
      if (!mounted) return;
      // Decorative or not, never build a player for a source this device cannot
      // play: the featured tile stays on its placeholder instead.
      final offer = await playbackCapability.offer(
        codec: videoCodec,
        container: container,
        audioCodec: audioCodec,
        audioChannels: audioChannels,
        width: width,
        height: height,
      );
      final route = decidePlaybackRoute(
        offer: offer,
        serverTranscodeAllowed: false,
      );
      if (route == PlaybackRoute.unplayable) {
        Log.debug('mosaic', 'preview skipped: ${entry.displayTitle} cannot be played here');
        return;
      }
      if (!mounted) return;

      // Where the preview begins, shared by the seek below and the loudness
      // measurement: a plugin stream already begins there, everything else is
      // seeked to the point the guide says is on air.
      var previewAt = Duration.zero;
      // An item whose source is a plugin has no media-server id at all, exactly
      // as in the player (`_entrySource` in main.dart): the url comes from the
      // backend, which runs the plugin, and it already begins at the position
      // asked for. Resolving costs the host a process, hence the dwell, and a
      // failure (plugin unreachable, item withdrawn) stays a placeholder.
      final requires = entry.requires;
      Uri source;
      Uri? audioSource;
      var alreadyPositioned = false;
      if (requires.isEmpty) {
        if (externalId == null) return;
        source = Uri.parse(streamUrl(externalId));
      } else {
        // Not `entry.externalId`: that is the source's own id (the id a plugin
        // understands), while the play route names the catalog row the guide
        // was built from.
        final catalogItemId = entry.catalogItemId;
        if (catalogItemId.isEmpty) return;
        var position = now.difference(itemStart);
        if (position < Duration.zero) position = Duration.zero;
        if (position > itemEnd.difference(itemStart)) position = itemEnd.difference(itemStart);
        position += Duration(milliseconds: entry.itemOffsetMs);
        previewAt = position;
        await Future<void>.delayed(mosaicPluginPreviewDwell);
        if (!mounted || _appHidden || generation != _previewGeneration) return;
        final stream = await _runtime.api.playUrl(catalogItemId,
            startAt: position, modes: pluginPlaybackModes(videoEngine));
        source = stream.uri;
        audioSource = stream.audioUri;
        // Only a stream the plugin produced begins where it was asked to; a pair
        // or a single file is the item from its own zero and is seeked below.
        alreadyPositioned = stream.startsAtRequestedPosition;
        if (!mounted || _appHidden || generation != _previewGeneration) return;
        Log.debug('mosaic', 'preview resolved by "${requires.first.id}" (start=${position.inSeconds}s)');
      }

      if (!alreadyPositioned) {
        previewAt = now.difference(itemStart);
        if (previewAt < Duration.zero) previewAt = Duration.zero;
        final clipDuration = itemEnd.difference(itemStart);
        if (previewAt > clipDuration) previewAt = clipDuration;
      }

      final localRemux = route == PlaybackRoute.localRemux;
      final localTranscode = route == PlaybackRoute.localTranscode;
      final controller = trackController(
        videoEngine.createNetwork(
          source,
          audioUri: audioSource,
          localTranscode: localTranscode,
          localRemux: localRemux,
        ),
      );
      // The mosaic preview is decorative: it must never become the browser's
      // Picture-in-Picture candidate while the user browses the home screen.
      if (controller is PictureInPicturePlayback) {
        (controller as PictureInPicturePlayback).setPictureInPictureEnabled(
          false,
        );
      }
      final clock = Stopwatch()..start();
      try {
        await _openPreview(controller, now, itemStart, itemEnd, alreadyPositioned: alreadyPositioned);
        Log.debug('mosaic', 'preview opened in ${clock.elapsedMilliseconds}ms');
      } catch (e) {
        Log.warn('mosaic', 'preview failed to open after ${clock.elapsedMilliseconds}ms', error: e);
        unawaited(disposeController(controller));
        return;
      }
      if (!mounted || generation != _previewGeneration) {
        // Left the mosaic (or hid the app) while the preview was opening or
        // starting: it may already be audible, so it is silenced before its
        // dispose.
        unawaited(discardController(controller));
        return;
      }
      _preview.value = controller;
      unawaited(_levelPreview(controller, entry.id, source, previewAt, itemEnd.difference(itemStart), generation));
    } catch (_) {
      // decorative — no handling beyond leaving the placeholder in place.
    }
  }

  // The featured tile is not on air: it is a decoration that happens to have
  // audio, and it used to play at the default volume while the player leveled
  // every channel (Settings -> Loudness). Same treatment here, minus the ramp:
  // the item's level from the cache when the player already measured it (no
  // decode at all), otherwise one measurement, and never louder than the
  // conservative entering gain in between.
  Future<void> _levelPreview(
    VideoPlayback controller,
    String itemId,
    Uri source,
    Duration startAt,
    Duration clipDuration,
    int generation,
  ) async {
    final settings = _settings;
    if (!(settings.loudnessEnabled ?? AppConfig.loudnessEnabled)) return;
    if (!LoudnessProbe.available) return;
    final target = settings.loudnessTargetLufs ?? AppConfig.loudnessTargetLufs;
    final maxBoost = settings.loudnessMaxBoostDb ?? AppConfig.loudnessMaxBoostDb;
    bool stillCurrent() => mounted && !_appHidden && identical(_preview.value, controller) &&
        generation == _previewGeneration;
    try {
      var level = (await LoudnessService.create()).itemLevel(itemId);
      if (level == null) {
        // Enter low, correct once: the same rule the player follows.
        await controller.setVolume(loudnessConservativeGain(targetLufs: target, boostDb: maxBoost));
        final measurement = await const LoudnessProbe().measure(
          url: source.toString(),
          startAt: startAt,
          window: loudnessMeasureWindow(clipDuration: clipDuration, startAt: startAt),
        );
        if (measurement == null || !measurement.usable) return;
        level = LoudnessLevel(lufs: measurement.lufs, peakDb: measurement.peakDb);
      }
      final volume = volumeForLevel(level, targetLufs: target, maxBoostDb: maxBoost);
      if (!stillCurrent()) return;
      await controller.setVolume(volume);
      Log.debug('mosaic', 'preview leveled to $level (volume ${volume.toStringAsFixed(3)})');
    } catch (e) {
      // Leveling is a nice-to-have: a failure leaves the preview audible.
      Log.debug('mosaic', 'preview leveling failed', error: e);
    }
  }

  Future<void> _openPreview(VideoPlayback controller, DateTime now, DateTime itemStart, DateTime itemEnd,
      {bool alreadyPositioned = false}) async {
    await controller.open(label: 'initialize-preview');
    if (!mounted) return;

    // A plugin stream was asked to begin at that position, so seeking again
    // would restart it where it already is (see `_playbackOffset` in main.dart
    // for the same rule in the player).
    var seek = alreadyPositioned ? Duration.zero : now.difference(itemStart);
    final clipDuration = itemEnd.difference(itemStart);
    if (seek < Duration.zero) seek = Duration.zero;
    if (seek > clipDuration) seek = clipDuration;
    if (seek > Duration.zero) await controller.seekTo(seek);

    controller.selectSubtitles(const []);
    controller.tune(const PlaybackTuning());
    if (!mounted) return;
    await controller.play();
    _repaintOnceThePictureIsThere(controller);
  }

  /// The preview's texture can be composited before it has a picture, and then
  /// it stays a black rectangle until something else repaints the route —
  /// measured on the desktop client: the featured tile was pure black (mean
  /// luminance 4.6) and opening the exit dialog, which repaints the layer below
  /// it, made the picture appear (75.1). Two paints after playback starts do
  /// what the dialog did, on their own, and cost one frame each.
  void _repaintOnceThePictureIsThere(VideoPlayback controller) {
    for (final delay in const [Duration(milliseconds: 300), Duration(milliseconds: 1200)]) {
      Timer(delay, () {
        if (!mounted || !identical(_preview.value, controller)) return;
        _previewPulse.value++;
      });
    }
  }

  // Spatial move (see mosaic_nav.dart); the focus stays when nothing lies that
  // way. On a phone the same arrows walk the column, one row at a time.
  void _move(MosaicDirection direction) {
    final last = _lastMove;
    final target = mosaicMove(
      mode: _layoutMode,
      tileCount: _tiles.length,
      focused: _focus.value,
      direction: direction,
      returnTo: last != null && last.direction == direction.opposite ? last.from : null,
    );
    if (target == _focus.value) return;
    _lastMove = (from: _focus.value, direction: direction);
    _focusIndex(target);
  }

  void _focusIndex(int idx) {
    if (_focus.value != idx) _focus.value = idx;
    _focusNodes[idx].requestFocus();
  }

  // Async on purpose: entering a channel creates 2 new VideoPlayerControllers
  // (the player's crossfade) — fvp/libmdk's dispose is asynchronous on the
  // native side, not just in the Dart Future, so navigating before it finishes
  // would let the creation of the new GL textures run in parallel with the
  // release of the mosaic preview's texture. Waiting for the dispose to really
  // finish before navigating avoids that overlap as a precaution.
  //
  // This is NOT the cause of the black-screen bug when entering a channel
  // (that was a Stack child without Positioned in main.dart — see the comment
  // on the EPG's ValueListenableBuilder there, isolated by reverse
  // bisection). This await was never confirmed as necessary to reproduce or
  // fix that specific bug.
  Future<void> _activateFocused() => _activate(_focus.value);

  /// A tap on a row is the same outcome as Select on it: focus, then open.
  void _tapTile(int index) {
    if (index < 0 || index >= _tiles.length) return;
    _focusIndex(index);
    unawaited(_activate(index));
  }

  Future<void> _activate(int index) async {
    final tile = _tiles[index];
    if (tile.isSettings) {
      await Navigator.of(context).push(playheadRoute(builder: (_) => const SettingsPage()));
      if (!mounted) return;
      await _reloadAfterSettings();
      return;
    }
    final channelId = tile.channel!.id;
    Log.info('mosaic', 'opening channel ${tile.channel!.number} from the mosaic');
    final preview = _preview.value;
    _preview.value = null;
    if (preview != null) {
      // Native teardown is queued by the engine (see gl_serial.dart): this await
      // alone isn't enough once the channel player's own controllers start
      // being created through the same shared queue — it guarantees this
      // dispose is strictly ordered relative to them, not just relative to
      // this function's own subsequent code.
      await disposeController(preview);
    }
    if (!mounted) return;
    Navigator.of(context)
        .pushReplacement(playheadRoute(builder: (_) => ChannelPlayerPage(initialChannelId: channelId)));
  }

  // "Exit Playhead TV?": Cancel is focused; Back (remappable) or Cancel closes
  // it, Exit returns true. A focus scope of its own, six buttons only.
  Future<bool> _askExit() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ExitDialog(
        isBack: (key) => _keyBindings?.resolve(key) == InputAction.back,
      ),
    );
    return confirmed == true;
  }

  Future<void> _confirmExit() async {
    // A page cannot close its own tab: the platform has no exit action, so
    // Back on the mosaic does nothing there instead of offering a dialog that
    // could not do what it says.
    if (Platforms.current.appExit == null) return;
    if (_exitDialogOpen) return;
    _exitDialogOpen = true;
    final confirmed = await _askExit();
    _exitDialogOpen = false;
    if (confirmed && mounted) await _exitApp();
  }

  // Teardown, in order: the preview controller (taken off the tree first, then
  // disposed through the shared GL queue), the display wake lock, the background
  // syncer and cache. The player page is never alive here (Back reaches the
  // mosaic only after the player's own dispose released its controllers).
  Future<void> _exitApp() {
    return AppExitController(steps: [
      () async {
        final preview = _preview.value;
        if (preview == null) return;
        if (mounted) _preview.value = null;
        await WidgetsBinding.instance.endOfFrame;
        await disposeController(preview);
      },
      releaseScreenAwake,
      () async => OfflineRuntime.reset(),
      Log.flush,
    ]).exit();
  }

  void _handleKeyEvent(KeyEvent event) {
    _processKeyEvent(event);
  }

  KeyEventResult _processKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final action = _keyBindings?.resolve(key);
    if (action == InputAction.back) {
      unawaited(_confirmExit());
      return KeyEventResult.handled;
    }
    if (_topBarFocused) return KeyEventResult.ignored;
    if (_tiles.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _move(MosaicDirection.left);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _move(MosaicDirection.right);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      // Up from the top row leaves the grid to the top bar through Flutter's
      // directional traversal; every other cell moves inside the mosaic.
      if (_layoutMode == MosaicLayoutMode.ring && _isOnTopRow(_focus.value)) {
        return KeyEventResult.ignored;
      }
      _move(MosaicDirection.up);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _move(MosaicDirection.down);
      return KeyEventResult.handled;
    } else if (action == InputAction.select) {
      unawaited(_activateFocused());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    ClientFormFactorState.notifier.removeListener(_onFormFactorChanged);
    WidgetsBinding.instance.removeObserver(this);
    final preview = _preview.value;
    if (preview != null) unawaited(disposeController(preview));
    for (final node in _focusNodes) {
      node.dispose();
    }
    _pageFocusNode.dispose();
    _focus.dispose();
    _preview.dispose();
    _previewPulse.dispose();
    super.dispose();
  }

  MosaicTileSpec _specFor(MosaicTile tile) {
    if (tile.isSettings) return const MosaicTileSpec.settings();
    final c = tile.channel!;
    final now = _nowInfo(c.id);
    return MosaicTileSpec.channel(
      key: Key('mosaic-tile-${c.id}'),
      number: c.number,
      name: c.name,
      artUrl: c.guideArtUrl,
      // A channel with an uploaded logo draws it where the number and the name
      // would be; one without keeps the text.
      logoUrl: channelLogoUrl(c),
      logoKey: Key('mosaic-logo-${c.id}'),
      // The ring tile and the phone column both show what is on air, from the
      // offline cache; the ring also prints its end time.
      nowTitle: now.title,
      nowEndAt: now.endAt,
    );
  }

  /// What [channelId] is showing right now and when it ends, from the offline
  /// cache. Null when the guide has nothing for it.
  ({String? title, DateTime? endAt}) _nowInfo(String channelId) {
    final now = DateTime.now().toUtc();
    final entries = _runtime.cache.entriesInRange(channelId, now, now.add(const Duration(minutes: 1)));
    if (entries.isEmpty) return (title: null, endAt: null);
    final entry = entries.first;
    return (title: entry.displayTitle, endAt: entry.endAt);
  }

  // The featured tile's picture: the preview video once it is playing, else
  // the channel's art or a placeholder. Only this builder rebuilds when the
  // preview arrives (or the two post-open repaint pulses fire).
  Widget _featuredBackground() {
    return ListenableBuilder(
      listenable: Listenable.merge([_preview, _previewPulse]),
      builder: (context, _) {
        final controller = _preview.value;
        final state = controller?.state;
        if (controller != null &&
            state != null &&
            state.isInitialized &&
            state.position > const Duration(milliseconds: 200)) {
          return FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: state.size.width,
              height: state.size.height,
              child: VideoSurface(controller),
            ),
          );
        }
        return MosaicTileArt(spec: _specFor(_tiles[0]));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        key: Key('mosaic-page'),
        backgroundColor: TvColors.bg,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(child: TvBackdrop()),
            SafeArea(child: Center(child: CircularProgressIndicator())),
          ],
        ),
      );
    }
    if (_error != null) {
      // Nothing to navigate, but Back must still be able to leave the app.
      return KeyboardListener(
        focusNode: _pageFocusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: Scaffold(
          key: const Key('mosaic-page'),
          backgroundColor: TvColors.bg,
          body: Stack(
            fit: StackFit.expand,
            children: [
              const Positioned.fill(child: TvBackdrop()),
              SafeArea(
                child: Center(
                  child: Builder(
                    builder: (context) => Padding(
                      padding: EdgeInsets.symmetric(horizontal: context.ui(64)),
                      child: Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: TvColors.text, fontSize: context.ui(20)),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    // The phone keeps its own column and black canvas untouched.
    if (_layoutMode == MosaicLayoutMode.list) {
      return KeyboardListener(
        focusNode: _pageFocusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: Scaffold(
          key: const Key('mosaic-page'),
          backgroundColor: Colors.black,
          // The mosaic is the one full-bleed screen with no AppBar: it draws its
          // own black background, so the insets are its job.
          body: SafeArea(
            child: PhoneMosaicView(
              tiles: [for (final t in _tiles) _specFor(t)],
              focusNodes: _focusNodes,
              focusedIndex: _focus.value < 0 ? 0 : _focus.value,
              focus: _focus,
              featuredBackground: _featuredBackground(),
              onSelect: _tapTile,
            ),
          ),
        ),
      );
    }
    return Focus(
      focusNode: _pageFocusNode,
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) => _processKeyEvent(event),
      child: Scaffold(
        key: const Key('mosaic-page'),
        backgroundColor: TvColors.bg,
        body: Stack(
          fit: StackFit.expand,
          children: [
            const Positioned.fill(child: TvBackdrop()),
            SafeArea(
              child: Column(
                children: [
                  TvTopBar(
                    active: TvTab.home,
                    meta: _tiles.isEmpty ? null : '${_tiles.length} of ${_allChannels.length} channels',
                    onSelect: (tab) => openTvTab(
                      context,
                      tab,
                      currentChannelId: _featured?.id,
                      active: TvTab.home,
                      replace: false,
                    ),
                    onFocusChange: _onTopBarFocusChanged,
                  ),
                  Expanded(
                    child: MosaicFrameView(
                      tiles: [for (final t in _tiles) _specFor(t)],
                      focusNodes: _focusNodes,
                      focusedIndex: _focus.value < 0 ? 0 : _focus.value,
                      focus: _focus,
                      featuredBackground: _featuredBackground(),
                      safeMargin: AppConfig.mosaicSafeMargin,
                      autofocusFeatured: true,
                    ),
                  ),
                  const TvHintBar(items: [
                    ('OK', 'Watch channel'),
                    ('D-pad', 'Move'),
                    ('Back', 'Exit…'),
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
