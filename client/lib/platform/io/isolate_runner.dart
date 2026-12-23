import 'dart:async';
import 'dart:isolate';

import '../ports.dart';

/// [BackgroundRunner] on the Dart VM: an isolate per call (`Isolate.run`), so
/// JSON, SQLite and directory scans never hold the isolate that draws.
class IsolateRunner implements BackgroundRunner {
  const IsolateRunner();

  @override
  Future<T> run<T>(FutureOr<T> Function() action) => Isolate.run(action);
}
