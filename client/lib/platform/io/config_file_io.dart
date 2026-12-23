// Where the config file lives on disk, and reading it. The parsing and the
// setting precedence are pure (`lib/config/config_file.dart`).
import 'dart:io';

import '../../config/config_file.dart';

/// Where the config file is looked up, first match wins:
///  1. the PLAYHEADTV_CONFIG environment variable (the launcher sets it to
///     `<install root>/config.json`),
///  2. `$XDG_CONFIG_HOME/playheadtv/config.json`,
///  3. `$HOME/.config/playheadtv/config.json`.
/// Returns null when none can be derived. The file need not exist.
File? configFileLocation(Map<String, String> env) {
  final explicit = env['PLAYHEADTV_CONFIG'];
  if (explicit != null && explicit.isNotEmpty) return File(explicit);
  final xdg = env['XDG_CONFIG_HOME'];
  if (xdg != null && xdg.isNotEmpty) return File('$xdg/playheadtv/config.json');
  final home = env['HOME'];
  if (home != null && home.isNotEmpty) return File('$home/.config/playheadtv/config.json');
  return null;
}

/// Reads [file]; an absent or unreadable file is an empty config.
Map<String, Object?> readConfigFile(File? file) {
  if (file == null) return const {};
  try {
    return parseConfig(file.readAsStringSync());
  } on FileSystemException {
    return const {};
  }
}
