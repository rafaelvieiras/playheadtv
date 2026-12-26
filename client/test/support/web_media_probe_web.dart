// Browser helpers for the Chrome capability probe tests.
import 'package:client/platform/web/media_capability_probe.dart';
import 'package:client/video/playback_capability.dart';

PlaybackCapability? createBrowserMediaProbe() => MediaCapabilityProbe();
PlaybackCapability? createTestMediaProbe({
  Future<bool?> Function(
    String videoContentType,
    String audioContentType,
    int width,
    int height,
    int? audioChannels,
  )? decodingInfo,
  String Function(String type)? canPlayType,
  int maxConcurrentDecoders = 2,
  bool ffmpegSupported = false,
}) => MediaCapabilityProbe(
  maxConcurrentDecoders: maxConcurrentDecoders,
  ffmpegSupported: () => ffmpegSupported,
  decodingInfo: decodingInfo == null
      ? null
      : ({
          required videoContentType,
          required audioContentType,
          required width,
          required height,
          audioChannels,
        }) => decodingInfo(
          videoContentType,
          audioContentType,
          width,
          height,
          audioChannels,
        ),
  canPlayType: canPlayType,
);
