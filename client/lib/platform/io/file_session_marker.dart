// The session marker on a filesystem: `session.json` in the log directory,
// written atomically (temp file + rename) so a run that dies mid-write leaves
// the previous marker intact instead of half of one.
import 'dart:async';
import 'dart:io';

import '../../log/session_marker.dart';

/// The blocking atomic write, for the two moments that cannot wait: starting up
/// and going to the background. Writes through a temporary file and renames, so a
/// run that dies mid-write leaves the previous marker intact instead of half of
/// one.
///
/// The asynchronous form is used while the app runs: on Android the marker sits
/// on the external store (`/sdcard/Android/data/...`, FUSE), where the
/// synchronous write measured about 900 ms on a television box — once every ten
/// seconds, on the UI isolate, which the viewer sees as the picture stopping
/// while the sound goes on.
void writeAtomicSync(File target, String contents) {
  final tmp = File('${target.path}.tmp');
  tmp.writeAsStringSync(contents);
  tmp.renameSync(target.path);
}

/// [SessionMarker] in [dir]: `session.json`.
class FileSessionMarker implements SessionMarker {
  final Directory dir;

  const FileSessionMarker(this.dir);

  File get _file => File('${dir.path}/session.json');
  File get _tmp => File('${_file.path}.tmp');

  @override
  String? takePrevious() {
    final file = _file;
    if (!file.existsSync()) return null;
    try {
      return file.readAsStringSync();
    } catch (_) {
      return null;
    } finally {
      try {
        file.deleteSync();
      } catch (_) {}
    }
  }

  void _ensureDir() {
    if (!dir.existsSync()) dir.createSync(recursive: true);
  }

  @override
  void writeNow(String contents) {
    _ensureDir();
    writeAtomicSync(_file, contents);
  }

  @override
  Future<void> write(String contents, {required bool Function() current}) async {
    _ensureDir();
    final tmp = _tmp;
    await tmp.writeAsString(contents);
    if (!current()) {
      await tmp.delete();
      return;
    }
    await tmp.rename(_file.path);
  }

  @override
  void remove() {
    final file = _file;
    if (file.existsSync()) file.deleteSync();
  }
}
