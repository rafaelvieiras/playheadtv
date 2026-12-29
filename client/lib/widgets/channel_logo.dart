// The logo uploaded for a channel (PUT /channels/{id}/logo), drawn wherever the
// client would otherwise print the channel's name: the guide's channel column
// and the OSD header. The bytes come from the art cache (the syncer prefetches
// one file per channel with the backend's credentials), so a channel watched
// offline still shows its logo.
//
// A channel without a logo — or one whose image is not on disk yet and cannot
// be downloaded — falls back to whatever the caller prints instead (normally
// the channel name), never to an empty space: the logo replaces the name, it
// never hides the channel. It never takes focus or pointer events.
import '../services/perf_trace.dart' show perfTraceNoImages;
import 'package:flutter/material.dart';

import '../cache/offline_runtime.dart';
import '../playhead_api.dart';
import 'art_image.dart';

/// Test hook for [channelLogoUrl]: when set, it answers instead of the shared
/// runtime, so a widget test can exercise the logo-slot path without opening a
/// backend runtime. Every real run leaves it null.
@visibleForTesting
String? Function(PlayheadChannel channel)? channelLogoUrlOverrideForTest;

/// The URL of a channel's logo, or null when it has none (or when the shared
/// runtime, which knows the backend address, is not available: a widget test
/// then just draws the fallback).
String? channelLogoUrl(PlayheadChannel channel) {
  final imageId = channel.logoImageId;
  if (imageId == null || imageId.isEmpty) return null;
  final override = channelLogoUrlOverrideForTest;
  if (override != null) return override(channel);
  return OfflineRuntime.current?.api.channelLogoUrl(imageId);
}

/// The channel's uploaded logo in a bounded slot, or null when the channel has
/// no logo to try. [height] sets the logo height; [maxWidth] bounds a wide
/// wordmark. The caller keeps drawing the channel's number and name; the
/// optional [fallback] fills the slot when the image cannot be loaded.
Widget? channelLogoNode(
  PlayheadChannel channel, {
  required double height,
  double? maxWidth,
  double? width,
  required Key imageKey,
  WidgetBuilder? fallback,
}) {
  final url = channelLogoUrl(channel);
  if (url == null) return null;
  return LogoBox(
    maxHeight: height,
    maxWidth: maxWidth,
    child: ChannelLogo(
      url,
      height: height,
      width: width,
      imageKey: imageKey,
      fallback: fallback ?? (_) => const SizedBox.shrink(),
    ),
  );
}

class ChannelLogo extends StatelessWidget {
  final String url;

  /// Height the logo is drawn at (the width follows its aspect ratio, capped
  /// to the space the caller gives it). Already UiScale-adjusted.
  final double height;

  /// Width of the box the logo is drawn in, when the caller wants the mark to
  /// fill a slot rather than sit at the size its aspect ratio gives it. The
  /// image keeps its own ratio inside that box (`BoxFit.contain`), centred, so
  /// a portrait mark and a 5:1 wordmark both land in the middle.
  final double? width;

  /// Key given to the inner [Image] (tests find it by key).
  final Key? imageKey;

  /// What the caller shows instead when the image cannot be loaded: normally
  /// the channel name it replaces.
  final WidgetBuilder fallback;

  const ChannelLogo(this.url, {
    super.key,
    required this.height,
    this.width,
    this.imageKey,
    required this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    // Measurement build only (PLAYHEADTV_NO_IMAGES): the same screen with the
    // image work removed, so the difference between the two runs is what the
    // images cost.
    if (perfTraceNoImages) return fallback(context);
    return ArtImage(
      url,
      imageKey: imageKey,
      fit: BoxFit.contain,
      width: width,
      height: height,
      headers: OfflineRuntime.current?.api.authHeaders ?? const {},
      fallback: fallback,
    );
  }
}

/// Size box that keeps a logo inside [maxHeight] without stretching it: a
/// Container with a fixed height and a bounded width, so the image scales by
/// its own aspect ratio inside it.
class LogoBox extends StatelessWidget {
  final double maxHeight;
  final double? maxWidth;
  final Widget child;

  const LogoBox({super.key, required this.maxHeight, this.maxWidth, required this.child});

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: maxWidth ?? double.infinity),
      child: child,
    );
  }
}
