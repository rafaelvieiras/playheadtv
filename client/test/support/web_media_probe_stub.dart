// VM stand-in for the Chrome-only capability probe harness.
import 'package:client/video/playback_capability.dart';

PlaybackCapability? createBrowserMediaProbe() => null;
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
}) => null;
