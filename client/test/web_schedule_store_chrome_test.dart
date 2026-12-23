// The IndexedDB schedule store against the browser's real IndexedDB through the
// shared contract suite:
//
//   flutter test --platform chrome test/web_schedule_store_chrome_test.dart
//
// On the VM there is no browser IndexedDB: the test is skipped there (the VM
// suite runs the same contract over idb_shim's in-memory factory in
// web_schedule_store_test.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_browser.dart' show idbFactoryNative;
import 'package:idb_shim/idb_shim.dart' show kIdbDartIsWeb;

import 'support/idb_store_harness.dart';
import 'support/schedule_store_contract.dart';

void main() {
  if (!kIdbDartIsWeb) {
    test('IndexedDB browser contract', () {}, skip: 'run with: flutter test --platform chrome test/web_schedule_store_chrome_test.dart');
    return;
  }
  var next = 0;
  runScheduleStoreContract(
    'IndexedDB (browser)',
    () => IdbStoreHarness.open(factory: idbFactoryNative, dbName: 'ptv_contract_${next++}_${DateTime.now().microsecondsSinceEpoch}'),
  );
}
