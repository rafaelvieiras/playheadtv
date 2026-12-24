// Catalog metadata on tail clips must survive the cache JSON and the copy
// helpers, because the browser capability probe needs the container and audio
// codec of a clip before it builds a player for it.
import 'package:client/playhead_api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 12, 23, 12);
  test('EpgClip keeps container, audio codec and channels through JSON', () {
    final clip = EpgClip(
      id: 'c1',
      catalogItemId: 'ci1',
      externalId: 'ext1',
      title: 'Clip',
      startAt: start,
      endAt: start.add(const Duration(seconds: 30)),
      durationMs: 30000,
      videoCodec: 'h264',
      container: 'mkv',
      width: 1280,
      height: 720,
      audioCodec: 'ac3',
      audioChannels: 6,
    );
    final copy = EpgClip.fromJson(clip.toJson());
    expect(copy.videoCodec, 'h264');
    expect(copy.container, 'mkv');
    expect(copy.width, 1280);
    expect(copy.height, 720);
    expect(copy.audioCodec, 'ac3');
    expect(copy.audioChannels, 6);
    final withCat = clip.withCatalog(CatalogItemInfo(id: 'ci1', externalId: 'ext1', title: 'T'));
    expect(withCat.container, 'mkv');
    expect(withCat.audioCodec, 'ac3');
    expect(withCat.audioChannels, 6);
  });

  test('a shifted tail keeps the clip shape metadata', () {
    final clip = EpgClip(
      id: 'c1',
      catalogItemId: 'ci1',
      externalId: 'ext1',
      startAt: start,
      endAt: start.add(const Duration(seconds: 30)),
      videoCodec: 'h264',
      container: 'mp4',
      audioCodec: 'aac',
      audioChannels: 2,
    );
    final epg = EpgEntry(
      id: 'tail',
      kind: 'tail',
      catalogItemId: 'ci1',
      startAt: start,
      endAt: start.add(const Duration(seconds: 30)),
      clips: [clip],
    );
    final moved = epg.shifted(const Duration(minutes: 1), idPrefix: 'loop-');
    expect(moved.clips.single.container, 'mp4');
    expect(moved.clips.single.audioCodec, 'aac');
    expect(moved.clips.single.audioChannels, 2);
  });
}
