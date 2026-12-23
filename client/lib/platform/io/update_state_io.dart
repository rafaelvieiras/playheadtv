// Reading and writing the update state file on a filesystem (state.json in the
// install's state directory). The data shape is pure (`update/update_state.dart`).
import 'dart:convert';
import 'dart:io';

import '../../update/update_state.dart';

/// Reads the state; a missing or corrupt file is an empty state (never an
/// error: the update machinery must not stop the app from starting).
UpdateState readUpdateState(File file) {
  try {
    return UpdateState.fromJson(jsonDecode(file.readAsStringSync()));
  } on Object {
    return const UpdateState();
  }
}

/// Writes atomically (temp file + rename), creating the directory.
void writeUpdateState(UpdateState state, File file) {
  file.parent.createSync(recursive: true);
  final tmp = File('${file.path}.tmp');
  tmp.writeAsStringSync(jsonEncode(state.toJson()));
  tmp.renameSync(file.path);
}

/// `state.write(stateFile)` reads naturally at the call sites.
extension UpdateStateFile on UpdateState {
  void write(File file) => writeUpdateState(this, file);
}
