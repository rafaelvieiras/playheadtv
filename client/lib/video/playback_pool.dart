// The two playbacks the player keeps alive for the whole session.
//
// Why: the app used to build a native player for every tune-in and release it
// again on the next one. On libmdk that churn is the path that corrupts the
// packet cache — the read thread has died with SIGSEGV inside
// `PacketCache::seek`/`FrameReaderImpl::seekTo` while a player was being opened
// or released (2026-12-10 and 2026-12-11, `pc-travamentos`), and on a television
// box it also costs two GL cycles and two textures per channel change.
//
// So the pool holds two slots. One plays what is on air, the other either waits
// or holds the next item the preload prepared; a channel change is a role swap,
// never a create or a destroy. Only the engines that own their native player can
// do this (`VideoEngine.reusesPlaybacks`); on the plugin-based ones the pool
// behaves exactly like the code it replaced — create on acquire, dispose on
// release — so nothing above here has to know which engine is in force.
//
// Two is not arbitrary: the player's own state machine never holds more than the
// unit on air and the one being prepared (the gap slate and the mosaic preview are
// assets, and they are created directly by their owners). A third request is a bug
// in that machine, not a reason to build a third player — it is answered with a
// playback the pool does not own, and counted, so the log says so.
import 'dart:async';

import 'package:flutter/widgets.dart' show Size;

import '../log/diag.dart';
import '../log/log.dart';
import '../util/controller_lifecycle.dart';
import 'video_engine.dart';

/// The playbacks of one engine, two of them, reused.
class PlaybackPool {
  PlaybackPool(this._engine, {this.capacity = 2});

  final VideoEngine _engine;

  /// How many native players the pool is allowed to keep.
  final int capacity;

  final List<VideoPlayback> _slots = <VideoPlayback>[];
  final Set<VideoPlayback> _busy = <VideoPlayback>{};

  /// Native players built by the pool since the app started. With
  /// [VideoEngine.reusesPlaybacks] this stops at [capacity] and stays there.
  int get created => _created;
  int _created = 0;

  /// Times an acquire was answered with a slot that already existed.
  int get reused => _reused;
  int _reused = 0;

  /// Times an acquire found every slot busy, so the caller got a playback the
  /// pool does not own. Zero in a healthy session; anything else means the state
  /// machine held more than two units at once.
  int get overflow => _overflow;
  int _overflow = 0;

  /// Releases of a playback the pool does not own (the overflow ones, and the
  /// assets of other owners that go through [release] by mistake).
  int get discarded => _discarded;
  int _discarded = 0;

  /// The slots that exist, busy or not. For tests and the debug overlay.
  int get size => _slots.length;
  int get busy => _busy.length;
  bool owns(VideoPlayback playback) => _slots.contains(playback);

  /// A line for the log and the diagnostics overlay.
  String get stats =>
      'players=$size busy=$busy created=$_created reused=$_reused '
      'overflow=$_overflow discarded=$_discarded';

  /// The playback to open [uri] in: an idle slot pointed at it, a new slot, or —
  /// when the engine cannot repoint or both slots are busy — a playback of its
  /// own that [release] will dispose.
  Future<VideoPlayback> acquire(
    Uri uri, {
    Uri? audioUri,
    Size? frameSize,
    bool localTranscode = false,
    bool localRemux = false,
  }) async {
    for (final slot in _slots) {
      if (_busy.contains(slot)) continue;
      if (slot is! RepointablePlayback) break;
      // Marked busy before the await: a repoint that has to drop a player would
      // otherwise let a second acquire take the same slot.
      _busy.add(slot);
      await Diag.trackAsync(
        'pool.repoint',
        () => slot.repoint(
          uri: uri,
          audioUri: audioUri,
          frameSize: frameSize,
          localTranscode: localTranscode,
          localRemux: localRemux,
        ),
      );
      _reused++;
      Log.debug('pool', 'reused a player for ${_inline(uri)} ($stats)');
      return slot;
    }
    if (_slots.length < capacity) {
      final slot = trackController(
        _engine.createNetwork(
          uri,
          audioUri: audioUri,
          localTranscode: localTranscode,
          localRemux: localRemux,
        ),
      );
      _slots.add(slot);
      _busy.add(slot);
      _created++;
      Log.info('pool', 'created player $_created for ${_inline(uri)} ($stats)');
      return slot;
    }
    _overflow++;
    Log.warn(
      'pool',
      'both players are busy, so ${_inline(uri)} gets one of its own '
      '($stats)',
    );
    return trackController(
      _engine.createNetwork(
        uri,
        audioUri: audioUri,
        localTranscode: localTranscode,
        localRemux: localRemux,
      ),
    );
  }

  /// Gives [playback] back. A slot is parked (stopped, silent, native player
  /// kept) and stays for the next [acquire]; anything else is disposed as before.
  Future<void> release(VideoPlayback playback) async {
    if (!_slots.contains(playback)) {
      _discarded++;
      await discardController(playback);
      return;
    }
    _busy.remove(playback);
    if (playback is! RepointablePlayback) {
      // An engine whose player cannot be pointed elsewhere: the slot is of no use
      // to anyone, so it goes away exactly as before there was a pool.
      _slots.remove(playback);
      await disposeController(playback);
      return;
    }
    await playback.park();
    Log.debug('pool', 'parked a player ($stats)');
  }

  /// Gives [playback] back as broken: released for real, its slot freed so the
  /// next acquire builds a fresh native player. For the paths that know the
  /// engine failed (an open that threw, a decoder that refused the file) — a
  /// parked playback that cannot play is a slot that fails again later.
  Future<void> discard(VideoPlayback playback) async {
    _busy.remove(playback);
    if (_slots.remove(playback)) {
      Log.debug('pool', 'discarding a broken player ($stats)');
    } else {
      _discarded++;
    }
    await discardController(playback);
  }

  /// Releases every slot. Called when the player page goes away.
  Future<void> disposeAll() async {
    final slots = List<VideoPlayback>.of(_slots);
    _slots.clear();
    _busy.clear();
    for (final slot in slots) {
      await discardController(slot);
    }
  }
}

/// The source with anything after the host dropped: a log line must never carry
/// a token from a stream url.
String _inline(Uri uri) => '${uri.host}${uri.path}';
