// DOM helpers for the Chrome-only platform test.
import 'package:web/web.dart' as web;

void setLocalStorage(String key, String value) => web.window.localStorage.setItem(key, value);
void removeLocalStorage(String key) => web.window.localStorage.removeItem(key);
String? getLocalStorage(String key) => web.window.localStorage.getItem(key);

/// Sets the page's URL query (the test-only way to change location.search).
void setQuery(String query) {
  final path = web.window.location.pathname;
  web.window.history.replaceState(null, '', query.isEmpty ? path : '$path?$query');
}
