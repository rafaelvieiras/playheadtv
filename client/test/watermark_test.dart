import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:client/playhead_api.dart';
import 'package:client/watermark.dart';
import 'package:client/widgets/watermark_overlay.dart';
import 'package:client/platform/io/sqlite_schedule_cache.dart';

// A valid 1x1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  group('EpgWatermark parsing', () {
    test('reads a full object', () {
      final w = EpgWatermark.tryParse({'image_id': 'i1', 'position': 'top_left', 'opacity_pct': 40, 'size_pct': 12})!;
      expect(w.imageId, 'i1');
      expect(w.position, WatermarkPosition.topLeft);
      expect(w.opacityPct, 40);
      expect(w.sizePct, 12);
      expect(w.opacity, closeTo(0.4, 1e-9));
      expect(w.heightIn(1000), 120);
    });

    test('anything unusable is no watermark', () {
      expect(EpgWatermark.tryParse(null), isNull);
      expect(EpgWatermark.tryParse('x'), isNull);
      expect(EpgWatermark.tryParse({'position': 'top_left'}), isNull);
      expect(EpgWatermark.tryParse({'image_id': ''}), isNull);
      expect(EpgWatermark.tryParse({'image_id': 5}), isNull);
    });

    test('options are clamped and an unknown corner is the default one', () {
      final w = EpgWatermark.tryParse({'image_id': 'i', 'position': 'middle', 'opacity_pct': 500, 'size_pct': 1})!;
      expect(w.position, WatermarkPosition.bottomRight);
      expect(w.opacityPct, 100);
      expect(w.sizePct, watermarkMinSizePct);
      final big = EpgWatermark.tryParse({'image_id': 'i', 'opacity_pct': -3, 'size_pct': 99})!;
      expect(big.opacityPct, 0);
      expect(big.sizePct, watermarkMaxSizePct);
      final bare = EpgWatermark.tryParse({'image_id': 'i'})!;
      expect(bare.opacityPct, watermarkDefaultOpacityPct);
      expect(bare.sizePct, watermarkDefaultSizePct);
    });

    test('an entry carries it through JSON, and an old backend has none', () {
      final entry = EpgEntry.fromJson({
        'id': 'e',
        'kind': 'program',
        'catalog_item_id': 'c',
        'start_at': 1000,
        'end_at': 2000,
        'watermark': {'image_id': 'img', 'position': 'bottom_left', 'opacity_pct': 55, 'size_pct': 9},
      });
      expect(entry.watermark, const EpgWatermark(imageId: 'img', position: WatermarkPosition.bottomLeft, opacityPct: 55, sizePct: 9));
      expect(EpgEntry.fromJson(entry.toJson()).watermark, entry.watermark);
      expect(entry.shifted(const Duration(hours: 1), idPrefix: 'x-').watermark, entry.watermark);

      final old = EpgEntry.fromJson({'id': 'e', 'kind': 'program', 'catalog_item_id': 'c', 'start_at': 1000, 'end_at': 2000});
      expect(old.watermark, isNull);
      expect(old.toJson().containsKey('watermark'), isFalse);
    });

    test('a malformed watermark never breaks the entry', () {
      final entry = EpgEntry.fromJson({
        'id': 'e',
        'kind': 'program',
        'catalog_item_id': 'c',
        'start_at': 1000,
        'end_at': 2000,
        'watermark': {'image_id': 7},
      });
      expect(entry.watermark, isNull);
    });
  });

  test('the offline cache keeps an entry watermark', () {
    final cache = SqliteScheduleCache.inMemory(clock: () => DateTime.utc(2030, 1, 1, 12));
    addTearDown(cache.close);
    cache.replaceChannels([PlayheadChannel(id: 'c1', number: 1, name: 'One')]);
    final start = DateTime.utc(2030, 1, 1, 12);
    cache.applySnapshot({
      'c1': [
        EpgEntry(
          id: 'e1',
          kind: 'program',
          catalogItemId: 'x',
          startAt: start,
          endAt: start.add(const Duration(hours: 1)),
          externalId: 'ext',
          title: 'T',
          watermark: const EpgWatermark(imageId: 'img', position: WatermarkPosition.topRight, opacityPct: 30, sizePct: 5),
        ),
      ],
    }, from: start.subtract(const Duration(hours: 1)));
    final got = cache.entries('c1', start, start.add(const Duration(hours: 2)));
    expect(got.single.watermark?.imageId, 'img');
    expect(got.single.watermark?.position, WatermarkPosition.topRight);
  });

  group('WatermarkOverlay', () {
    late File file;
    setUpAll(() {
      final dir = Directory.systemTemp.createTempSync('wm_overlay');
      file = File('${dir.path}/w.png')..writeAsBytesSync(_png);
    });

    Future<void> pump(WidgetTester tester, ValueNotifier<EpgWatermark?> source, {WatermarkImageResolver? resolve}) async {
      await tester.binding.setSurfaceSize(const Size(1000, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Stack(children: [
          const Positioned.fill(child: ColoredBox(color: Colors.black)),
          WatermarkOverlay(source: source, resolve: resolve ?? (_) => FileImage(file)),
        ]),
      ));
      await tester.pump();
    }

    testWidgets('draws nothing without a watermark', (tester) async {
      final source = ValueNotifier<EpgWatermark?>(null);
      await pump(tester, source);
      expect(find.byKey(const Key('watermark-image')), findsNothing);
    });

    testWidgets('size is a percent of the height, in the chosen corner, with the chosen opacity', (tester) async {
      final source = ValueNotifier<EpgWatermark?>(
        const EpgWatermark(imageId: 'a', position: WatermarkPosition.topLeft, opacityPct: 40, sizePct: 10),
      );
      await pump(tester, source);
      final image = find.byKey(const Key('watermark-image'));
      expect(image, findsOneWidget);
      expect(tester.getSize(image).height, closeTo(50, 0.5)); // 10% of 500
      expect(tester.widget<Opacity>(find.byKey(const Key('watermark-opacity'))).opacity, closeTo(0.4, 1e-9));
      final topLeft = tester.getTopLeft(image);
      expect(topLeft.dx, closeTo(32, 0.5));
      expect(topLeft.dy, closeTo(32, 0.5));

      source.value = const EpgWatermark(imageId: 'a', position: WatermarkPosition.bottomRight, opacityPct: 100, sizePct: 20);
      await tester.pump();
      final br = tester.getBottomRight(find.byKey(const Key('watermark-image')));
      expect(br.dx, closeTo(1000 - 32, 0.5));
      expect(br.dy, closeTo(500 - 32, 0.5));
      expect(tester.getSize(find.byKey(const Key('watermark-image'))).height, closeTo(100, 0.5));
    });

    testWidgets('with no watermark it does not shrink a Stack of positioned children', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Stack(children: [
            const Positioned.fill(child: ColoredBox(key: Key('behind'), color: Colors.black)),
            WatermarkOverlay(source: ValueNotifier<EpgWatermark?>(null), resolve: (_) => FileImage(file)),
            const Positioned.fill(child: ColoredBox(key: Key('front'), color: Colors.transparent)),
          ]),
        ),
      ));
      expect(tester.getSize(find.byKey(const Key('front'))), const Size(1000, 500));
    });

    testWidgets('going back to none removes it', (tester) async {
      final source = ValueNotifier<EpgWatermark?>(const EpgWatermark(imageId: 'a'));
      await pump(tester, source);
      expect(find.byKey(const Key('watermark-image')), findsOneWidget);
      source.value = null;
      await tester.pump();
      expect(find.byKey(const Key('watermark-image')), findsNothing);
    });

    testWidgets('an image that cannot be had is no watermark, never an error', (tester) async {
      final source = ValueNotifier<EpgWatermark?>(const EpgWatermark(imageId: 'a'));
      await pump(tester, source, resolve: (_) => null);
      expect(find.byKey(const Key('watermark-image')), findsNothing);
      await pump(tester, source, resolve: (_) => throw StateError('boom'));
      expect(find.byKey(const Key('watermark-image')), findsNothing);
      await pump(tester, source, resolve: (_) async => null);
      expect(find.byKey(const Key('watermark-image')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('it does not take pointer events', (tester) async {
      var taps = 0;
      final source = ValueNotifier<EpgWatermark?>(const EpgWatermark(imageId: 'a', sizePct: 40));
      await tester.binding.setSurfaceSize(const Size(1000, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Stack(children: [
          Positioned.fill(child: GestureDetector(onTap: () => taps++, child: const ColoredBox(color: Colors.black))),
          WatermarkOverlay(source: source, resolve: (_) => FileImage(file)),
        ]),
      ));
      await tester.pump();
      await tester.tapAt(tester.getCenter(find.byKey(const Key('watermark-image'))));
      expect(taps, 1);
    });
  });
}
