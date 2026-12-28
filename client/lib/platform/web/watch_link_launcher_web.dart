// Browser half of the "Continue watching in the app" CTA: builds the Android
// intent (or the custom scheme elsewhere) and navigates the current tab to it.
// A user tap is the gesture Chrome requires for an intent:// navigation.
import 'package:web/web.dart' as web;

import '../../services/app_links.dart';

Future<bool> openWatchAppLink({
  required String channelId,
  String? serverUrl,
}) async {
  final ua = web.window.navigator.userAgent.toLowerCase();
  final android = ua.contains('android');
  String fallback = '';
  try {
    fallback = web.window.location.href;
  } catch (_) {}
  final link = buildWatchAppLink(
    channelId: channelId,
    serverUrl: serverUrl,
    android: android,
    fallbackUrl: fallback,
  );
  try {
    web.window.location.assign(link);
    return true;
  } catch (_) {
    return false;
  }
}
