// The session marker the diagnostics renew while the app runs: a small JSON
// file that is removed on a clean stop, so one left behind means the previous
// run ended without closing (a kill, an ANR, a power cut).
abstract class SessionMarker {
  /// Reads the marker left by a previous run and removes it. Null when there is
  /// none (or it cannot be read).
  String? takePrevious();

  /// Writes atomically and synchronously: used where the process may not get
  /// another turn (starting up, going to the background).
  void writeNow(String contents);

  /// Writes atomically off the caller's thread. [current] is checked before
  /// publishing: when it returns false (a stop happened while the write was in
  /// flight) the write is dropped instead of recreating a removed marker.
  Future<void> write(String contents, {required bool Function() current});

  /// Removes the marker (a clean stop).
  void remove();
}
