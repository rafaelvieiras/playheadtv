// Non-browser platforms never show the web CTA; opening a watch link is a
// silent no-op there.
Future<bool> openWatchAppLink({
  required String channelId,
  String? serverUrl,
}) async =>
    false;
