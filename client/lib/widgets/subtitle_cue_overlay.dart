// Paints the caption cues the Android Media3 host forwards to Dart. The host
// player cannot draw cues into its Flutter texture surface: libmdk/fvp paint
// their own subtitles, so only engines implementing [SubtitleCueSource] use
// this overlay.
import 'package:flutter/material.dart';

import '../video/video_engine.dart';

class SubtitleCueOverlay extends StatelessWidget {
  const SubtitleCueOverlay({super.key, required this.source});

  final SubtitleCueSource source;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      key: const Key('subtitle-cue-overlay'),
      child: ValueListenableBuilder<List<SubtitleCue>>(
        valueListenable: source.subtitleCues,
        builder: (context, cues, _) {
          if (cues.isEmpty) return const SizedBox.shrink();
          return LayoutBuilder(
            builder: (context, constraints) {
              final height = constraints.maxHeight;
              final width = constraints.maxWidth;
              final fontSize = (height * 0.05).clamp(10.0, 72.0);
              final bottom = (height * 0.06).clamp(8.0, 96.0);
              final maxWidth = width * 0.86;
              final visible = <Widget>[];
              for (final cue in cues) {
                final text = cue.text;
                if (text != null && text.trim().isNotEmpty) {
                  visible.add(
                    Container(
                      margin: EdgeInsets.only(top: fontSize * 0.25),
                      constraints: BoxConstraints(maxWidth: maxWidth),
                      padding: EdgeInsets.symmetric(
                        horizontal: fontSize * 0.55,
                        vertical: fontSize * 0.22,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x99000000),
                        borderRadius: BorderRadius.circular(fontSize * 0.2),
                      ),
                      child: Text(
                        text,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: fontSize,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                          shadows: const [
                            Shadow(color: Colors.black, blurRadius: 2),
                          ],
                        ),
                      ),
                    ),
                  );
                }
                final imageBytes = cue.imageBytes;
                if (imageBytes != null && imageBytes.isNotEmpty) {
                  visible.add(
                    Padding(
                      padding: EdgeInsets.only(top: fontSize * 0.25),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: maxWidth,
                          maxHeight: height * 0.22,
                        ),
                        child: Image.memory(
                          imageBytes,
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                          filterQuality: FilterQuality.medium,
                        ),
                      ),
                    ),
                  );
                }
              }
              if (visible.isEmpty) return const SizedBox.shrink();
              return Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, bottom),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: visible,
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
