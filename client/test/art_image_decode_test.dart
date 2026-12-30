// An image with a known box is decoded at the size it is drawn (logical size
// times device pixel ratio), not at the source resolution: a wide wordmark
// decoded for a 44 px logo slot would otherwise hold megabytes of pixels in
// the image cache per channel.
import 'package:client/widgets/art_image.dart';
import 'package:client/widgets/channel_logo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('artDecodeSize bounds a contain box at the device pixel ratio', () {
    expect(
      artDecodeSize(width: 200, height: 80, pixelRatio: 2, fit: BoxFit.contain),
      (width: 400, height: 160),
    );
    expect(
      artDecodeSize(width: null, height: 40, pixelRatio: 3, fit: BoxFit.contain),
      (width: null, height: 120),
    );
  });

  test('artDecodeSize leaves a cover image with both dimensions at intrinsic size', () {
    expect(
      artDecodeSize(width: 200, height: 100, pixelRatio: 2, fit: BoxFit.cover),
      (width: null, height: null),
    );
    expect(
      artDecodeSize(width: 200, height: null, pixelRatio: 2, fit: BoxFit.cover),
      (width: 400, height: null),
    );
  });

  testWidgets('a logo image asks the cache for a resized provider', (tester) async {
    tester.view.physicalSize = const Size(400, 300);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: ChannelLogo(
            'http://example.test/logo.png',
            height: 40,
            width: 100,
            imageKey: const Key('logo-image'),
            fallback: (_) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
    final image = tester.widget<Image>(find.byKey(const Key('logo-image')));
    final provider = image.image;
    expect(provider, isA<ResizeImage>());
    final resize = provider as ResizeImage;
    expect(resize.width, 200);
    expect(resize.height, 80);
    expect(resize.policy, ResizeImagePolicy.fit);
  });
}
