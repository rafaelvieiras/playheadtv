// Deep links that open the app straight on a channel. The web CTA carries the
// current channel id (and the backend URL as a pairing hint when the app is
// still unconfigured); Android delivers the URI through `playheadtv/links`,
// and the pure parser/builder below stay testable without a platform channel.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform/platform.dart';
import 'pairing_boot.dart';

/// Android application id the browser intent targets.
const String androidAppPackage = 'io.github.rafaelvieiras.playheadtv.client';

/// The URI scheme Android and the browser share.
const String watchLinkScheme = 'playheadtv';
const String watchLinkHost = 'watch';

@immutable
class WatchLink {
  final String channelId;
  final String? server;

  const WatchLink({required this.channelId, this.server});

  @override
  bool operator ==(Object other) =>
      other is WatchLink &&
      other.channelId == channelId &&
      other.server == server;

  @override
  int get hashCode => Object.hash(channelId, server);

  @override
  String toString() => 'WatchLink(channelId: $channelId, server: $server)';
}

/// Parses `playheadtv://watch?channel=<id>[&server=<backend>]`. Unknown
/// schemes, missing/oversized ids and non-http(s) servers return null.
WatchLink? parseWatchLink(String raw) {
  final text = raw.trim();
  if (text.isEmpty || text.length > 4096) return null;
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  if (uri.scheme.toLowerCase() != watchLinkScheme) return null;
  if (uri.host.toLowerCase() != watchLinkHost) return null;
  if (uri.path.isNotEmpty && uri.path != '/') return null;
  final channel = (uri.queryParameters['channel'] ?? '').trim();
  if (channel.isEmpty || channel.length > 128) return null;
  if (!RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(channel)) return null;
  final rawServer = (uri.queryParameters['server'] ?? '').trim();
  final normalizedServer = rawServer.isEmpty
      ? ''
      : ServerUrlResolver.normalize(rawServer);
  if (rawServer.isNotEmpty && normalizedServer.isEmpty) return null;
  final server = normalizedServer.isEmpty ? null : normalizedServer;
  return WatchLink(channelId: channel, server: server);
}

/// The in-app URI carried by the Android intent. Both values are query-encoded
/// and the server is omitted when it is empty or not a valid http(s) URL.
String buildWatchUri({required String channelId, String? serverUrl}) {
  final server = serverUrl == null ? '' : ServerUrlResolver.normalize(serverUrl);
  return Uri(
    scheme: watchLinkScheme,
    host: watchLinkHost,
    queryParameters: {
      'channel': channelId,
      if (server.isNotEmpty) 'server': server,
    },
  ).toString();
}

/// Android Chrome understands `intent://...#Intent;...;end` and opens the
/// package directly; browsers on other platforms use the custom scheme.
String buildWatchAppLink({
  required String channelId,
  String? serverUrl,
  required bool android,
  String? fallbackUrl,
}) {
  final watch = buildWatchUri(channelId: channelId, serverUrl: serverUrl);
  if (!android) return watch;
  final watchUri = Uri.parse(watch);
  final query = watchUri.hasQuery ? '?${watchUri.query}' : '';
  final fallback = fallbackUrl == null || fallbackUrl.isEmpty
      ? ''
      : 'S.browser_fallback_url=${Uri.encodeComponent(fallbackUrl)};';
  return 'intent://$watchLinkHost$query#Intent;scheme=$watchLinkScheme;'
      'package=$androidAppPackage;${fallback}end';
}

/// Pending watch request shared between the platform channel, the boot
/// resolver and the player page. The player consumes it once it has channels.
abstract final class AppLinks {
  static const MethodChannel _channel = MethodChannel('playheadtv/links');
  static final ValueNotifier<WatchLink?> pendingLink =
      ValueNotifier<WatchLink?>(null);
  static bool _started = false;

  /// Wires the Android channel once and asks for the launch intent again when
  /// called later (the engine may not answer the first call before its first
  /// frame). No-op outside Android; every failure stays silent so a missing
  /// link channel never blocks boot.
  static Future<void> ensureStarted() async {
    if (!Platforms.current.isAndroid) return;
    if (!_started) {
      _started = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'link') {
          _accept(call.arguments is String ? call.arguments as String : null);
        }
        return null;
      });
    }
    if (pendingLink.value != null) return;
    try {
      final initial = await _channel.invokeMethod<String>('getInitialLink');
      _accept(initial);
    } catch (_) {}
  }

  static void _accept(String? raw) {
    if (raw == null) return;
    final link = parseWatchLink(raw);
    if (link != null) pendingLink.value = link;
  }

  /// Consumes the pending request, if any, and empties the slot.
  static WatchLink? takePending() {
    final link = pendingLink.value;
    if (link != null) pendingLink.value = null;
    return link;
  }

  static void clear() {
    pendingLink.value = null;
  }
}
