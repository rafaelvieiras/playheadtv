// The pool keeps exactly two native players, and a channel change is a role swap
// rather than a create plus a destroy.
//
// The criterion this file exists for: twenty zaps must build two players and
// release none. Before the pool the twenty-first zap built its twenty-first
// native player, which is the churn that killed libmdk's read thread with a
// SIGSEGV (`PacketCache::seek` inside `open`) on 2026-12-10 and 2026-12-11.
import 'package:client/video/playback_pool.dart';
import 'package:client/video/video_engine.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    useVideoEngine(null);
  });

  test('20 channel changes build one player and dispose none of them', () async {
    final engine = _CountingEngine(repointable: true);
    final pool = PlaybackPool(engine);

    // The player's own loop: the unit on air is given back before the next one is
    // acquired, and the next one must get the very same native player.
    VideoPlayback? first;
    for (var zap = 0; zap < 20; zap++) {
      final playback = await pool.acquire(Uri.parse('http://host/live/$zap.ts'));
      first ??= playback;
      expect(identical(playback, first), isTrue,
          reason: 'zap $zap built a player instead of reusing the parked one');
      await pool.release(playback);
    }

    expect(engine.created, 1, reason: 'zapping must not build a native player');
    expect(pool.created, 1);
    expect(pool.reused, 19);
    expect(engine.disposed, isEmpty, reason: 'a parked player is not disposed');
    expect(pool.overflow, 0);
  });

  test('two units at once are two players, and the third is a role swap', () async {
    final engine = _CountingEngine(repointable: true);
    final pool = PlaybackPool(engine);

    final onAir = await pool.acquire(Uri.parse('http://host/a.ts'));
    final next = await pool.acquire(Uri.parse('http://host/b.ts'));
    expect(engine.created, 2);
    expect(identical(onAir, next), isFalse);

    // The crossfade ends: the outgoing one goes back and is what the next
    // preload gets.
    await pool.release(onAir);
    final following = await pool.acquire(Uri.parse('http://host/c.ts'));
    expect(identical(following, onAir), isTrue,
        reason: 'the parked player is the one the next item plays in');
    expect(engine.created, 2, reason: 'two slots is the whole pool');
    expect(engine.repoints, ['http://host/c.ts']);
  });

  test('a third unit while both slots are busy is not a silent third player',
      () async {
    final engine = _CountingEngine(repointable: true);
    final pool = PlaybackPool(engine);

    await pool.acquire(Uri.parse('http://host/a.ts'));
    await pool.acquire(Uri.parse('http://host/b.ts'));
    final overflow = await pool.acquire(Uri.parse('http://host/c.ts'));
    expect(pool.overflow, 1);
    expect(pool.owns(overflow), isFalse);

    await pool.release(overflow);
    expect(engine.disposed, ['http://host/c.ts'],
        reason: 'a playback the pool does not own is released for real');
    expect(pool.size, 2);
  });

  test('an overflow playback keeps the local route flags', () async {
    final engine = _CountingEngine(repointable: true);
    final pool = PlaybackPool(engine);
    await pool.acquire(Uri.parse('http://host/a.ts'));
    await pool.acquire(Uri.parse('http://host/b.ts'));
    final overflow = await pool.acquire(
      Uri.parse('http://host/c.ts'),
      localTranscode: false,
      localRemux: true,
    );
    expect(pool.overflow, 1);
    expect(engine.createdRoutes.last,
        {'localTranscode': false, 'localRemux': true},
        reason: 'the overflow path must keep the remux route decided before it');
    await pool.release(overflow);
  });
  test('an engine that cannot repoint keeps the old behaviour', () async {
    final engine = _CountingEngine(repointable: false);
    final pool = PlaybackPool(engine);

    for (var i = 0; i < 3; i++) {
      final playback = await pool.acquire(Uri.parse('http://host/$i.ts'));
      await pool.release(playback);
    }
    expect(engine.created, 3);
    expect(engine.disposed, hasLength(3));
    expect(pool.size, 0, reason: 'a slot of no use is not kept');
    expect(engine.repoints, isEmpty);
  });

  test('a broken player frees its slot', () async {
    final engine = _CountingEngine(repointable: true);
    final pool = PlaybackPool(engine);

    final broken = await pool.acquire(Uri.parse('http://host/a.ts'));
    await pool.discard(broken);
    expect(engine.disposed, ['http://host/a.ts']);
    expect(pool.size, 0);

    await pool.acquire(Uri.parse('http://host/b.ts'));
    expect(engine.created, 2, reason: 'the slot a broken player held is rebuilt');
  });

  test('disposeAll releases the players and empties the pool', () async {
    final engine = _CountingEngine(repointable: true);
    final pool = PlaybackPool(engine);
    await pool.acquire(Uri.parse('http://host/a.ts'));
    await pool.acquire(Uri.parse('http://host/b.ts'));

    await pool.disposeAll();
    expect(engine.disposed, hasLength(2));
    expect(pool.size, 0);
    expect(pool.busy, 0);
  });
}

class _CountingEngine implements VideoEngine {
  _CountingEngine({required this.repointable});

  final bool repointable;
  int created = 0;
  final List<String> disposed = [];
  final List<String> repoints = [];
  final List<Map<String, bool>> createdRoutes = [];

  @override
  String get name => 'counting';

  @override
  String get decoderSummary => 'none';

  @override
  bool get supportsPairedAudio => true;

  @override
  bool get opensAtPosition => true;

  @override
  void register() {}

  @override
  VideoPlayback createNetwork(
    Uri uri, {
    Uri? audioUri,
    bool localTranscode = false,
    bool localRemux = false,
  }) {
    created++;
    createdRoutes.add({'localTranscode': localTranscode, 'localRemux': localRemux});
    return _playback(uri.toString());
  }

  @override
  VideoPlayback createAsset(String assetPath) => _playback(assetPath);

  // An engine that owns its player hands out a playback that can be pointed
  // elsewhere; one built on a plugin hands out a playback that cannot, and the
  // pool has to notice the difference by itself.
  VideoPlayback _playback(String source) => repointable
      ? _CountingPlayback(source, this)
      : _PlainPlayback(source, this);
}

class _PlainPlayback implements VideoPlayback {
  _PlainPlayback(this.source, this._engine);

  final _CountingEngine _engine;

  @override
  String source;

  bool _parked = false;

  @override
  PlaybackState get state =>
      _parked ? PlaybackState.uninitialized : const PlaybackState(isInitialized: true);

  @override
  MediaTracks get tracks => MediaTracks.none;

  @override
  Future<void> open({String label = 'initialize', Duration? startAt}) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seekTo(Duration position) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setLooping(bool looping) async {}

  @override
  void selectAudio(List<int> tracks) {}

  @override
  void selectSubtitles(List<int> tracks) {}

  @override
  void tune(PlaybackTuning tuning) {}

  @override
  Widget buildView() => const SizedBox.shrink();

  @override
  Future<void> dispose() async {
    _engine.disposed.add(source);
  }
}

class _CountingPlayback extends _PlainPlayback implements RepointablePlayback {
  _CountingPlayback(super.source, super.engine);

  @override
  Future<void> repoint({
    Uri? uri,
    Uri? audioUri,
    String? assetPath,
    Size? frameSize,
    bool localTranscode = false,
    bool localRemux = false,
  }) async {
    source = (uri ?? Uri.parse(assetPath ?? '')).toString();
    _engine.repoints.add(source);
  }

  @override
  Future<void> park() async {
    _parked = true;
  }
}
