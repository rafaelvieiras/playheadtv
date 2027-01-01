import 'package:flutter/foundation.dart';

import 'package:client/video/video_engine.dart';
import 'package:client/widgets/subtitle_cue_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeCueSource implements SubtitleCueSource {
  _FakeCueSource(this.cues);

  final ValueNotifier<List<SubtitleCue>> cues;

  @override
  ValueListenable<List<SubtitleCue>> get subtitleCues => cues;
}

void main() {
  test('parseSubtitleCues keeps text and image cues and ignores gaps', () {
    final cues = parseSubtitleCues([
      {'text': '  '},
      {'text': 'A line'},
      {'image': Uint8List.fromList([1, 2, 3]), 'width': 320, 'height': 80},
      'not a map',
      {'text': null, 'image': []},
    ]);
    expect(cues.length, 2);
    expect(cues.first.text, 'A line');
    expect(cues.last.imageBytes, [1, 2, 3]);
    expect(cues.last.imageWidth, 320);
    expect(cues.last.imageHeight, 80);
  });

  testWidgets('the overlay paints the active cue text and clears with the cue', (tester) async {
    final source = _FakeCueSource(ValueNotifier(const <SubtitleCue>[]));
    addTearDown(source.cues.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: SizedBox(
            width: 1280,
            height: 720,
            child: SubtitleCueOverlay(source: source),
          ),
        ),
      ),
    ));
    expect(find.text('Hello'), findsNothing);

    source.cues.value = const [SubtitleCue.text('Hello')];
    await tester.pump();
    expect(find.text('Hello'), findsOneWidget);
    final text = tester.widget<Text>(find.text('Hello'));
    expect(text.textAlign, TextAlign.center);
    expect(text.style?.color, Colors.white);

    source.cues.value = const [];
    await tester.pump();
    expect(find.text('Hello'), findsNothing);
  });

  testWidgets('the overlay paints image cues (PGS/VobSub)', (tester) async {
    final source = _FakeCueSource(ValueNotifier(const <SubtitleCue>[]));
    addTearDown(source.cues.dispose);
    // 1x1 transparent PNG.
    final png = Uint8List.fromList(<int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: SizedBox(
            width: 1280,
            height: 720,
            child: SubtitleCueOverlay(source: source),
          ),
        ),
      ),
    ));
    source.cues.value = [
      SubtitleCue.image(png, imageWidth: 1, imageHeight: 1),
    ];
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
  });
}
