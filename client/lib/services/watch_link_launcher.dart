import 'watch_link_launcher_stub.dart'
    if (dart.library.js_interop) '../platform/web/watch_link_launcher_web.dart' as impl;

/// Opens the native app on a channel from the browser CTA.
Future<bool> openWatchAppLink({
  required String channelId,
  String? serverUrl,
}) => impl.openWatchAppLink(channelId: channelId, serverUrl: serverUrl);
