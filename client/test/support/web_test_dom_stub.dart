// VM stand-in for the Chrome-only DOM helpers (never called: the Chrome test
// skips itself on the VM).
void setLocalStorage(String key, String value) {}
void removeLocalStorage(String key) {}
String? getLocalStorage(String key) => null;
void setQuery(String query) {}
