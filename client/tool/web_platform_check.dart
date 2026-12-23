// Compiles the web side of the platform ports: the composition root with the
// `dart:library.js_interop` branch, proving the domain's port surface is
// selectable on a browser without pulling in `dart:io`, SQLite or an FFI
// package. Phase 1 of the web roadmap (#188); the real web client arrives in
// the later phases.
//
//   flutter build web --release -t tool/web_platform_check.dart --output /tmp/playheadtv_web_check
import 'package:client/log/log.dart';
import 'package:client/platform/platform.dart';

Future<void> main() async {
  final platform = Platforms.current;
  if (!platform.isWeb) throw StateError('the web composition was not selected');
  await platform.initLogging(file: const {}, appVersion: '0.0.0-dev', secrets: const []);
  Log.info('web', 'platform check: ${platform.operatingSystem}');
}
