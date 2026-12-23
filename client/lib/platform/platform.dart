// The composition root: the one [Platform] the running process uses.
//
// `main()` installs the platform once (`Platforms.install(createPlatform())`);
// everything else reads [Platforms.current], which lazily builds the default
// for the target (native on the VM, web on a browser) so a harness that boots
// a page or a domain test without `main()` still has one. A test replaces it
// with a fake (`Platforms.install(fake)`) and restores it with `null`.
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'platform_io.dart' if (dart.library.js_interop) 'platform_web.dart' as impl;
import 'ports.dart';

export 'ports.dart';

/// Builds the platform this binary targets.
Platform createPlatform() => impl.createPlatform();

abstract final class Platforms {
  static Platform? _installed;

  /// The platform in force.
  static Platform get current => _installed ??= createPlatform();

  /// Replaces the platform (tests, composition roots); null restores the
  /// default for the target.
  @visibleForTesting
  static void install(Platform? platform) => _installed = platform;
}
