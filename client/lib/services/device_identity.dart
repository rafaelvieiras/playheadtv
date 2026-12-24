// The device identity sent with POST /pair: a display name the approval page
// shows and one of the backend's known platforms. The mapping is unit-tested
// with injected values; the running platform's own values come from the
// platform port.
import '../platform/platform.dart';

/// Platforms the backend's device registration accepts (internal/domain/tenant.go).
/// A value outside this list is rejected there, so the client must map to one
/// of them before sending.
const List<String> backendPlatforms = <String>[
  'linux',
  'windows',
  'android',
  'android_tv',
  'ios',
  'tvos',
  'web',
];

/// Maps the running platform and a display name to the pairing request.
class DeviceIdentity {
  const DeviceIdentity._();

  /// Whether this is an Android TV and the hardware model name, asked of the
  /// Android side. Anything else (other platforms, a failing channel) yields a
  /// plain device with no model, so pairing never depends on it.
  /// What the last [detect] found, for the code that runs before the first frame
  /// and cannot wait for another platform round trip (the Settings defaults, which
  /// are read at boot).
  static bool get isTelevision => _isTelevision;
  static bool _isTelevision = false;

  static Future<({bool isTv, String? model})> detect() async {
    try {
      final identity = await Platforms.current.detectDeviceIdentity();
      _isTelevision = identity.isTv;
      return identity;
    } catch (_) {
      return (isTv: false, model: null);
    }
  }

  /// The default display name when the hostname is empty or unusable.
  static const String defaultName = 'Playhead TV client';

  /// Longest device name accepted (matches [PairingApi.maxNameLength]).
  static const int maxNameLength = 64;

  /// Maps a Dart operating system string (see `Platform.operatingSystem`) to a
  /// backend platform. [isAndroidTv] upgrades android when the build knows it
  /// runs on a TV; the client cannot detect that reliably in Dart today, so it
  /// defaults to plain android.
  static String platform({String? operatingSystem, bool isAndroidTv = false}) {
    final os = (operatingSystem ?? Platforms.current.operatingSystem).toLowerCase();
    switch (os) {
      case 'linux':
        return 'linux';
      case 'windows':
        return 'windows';
      case 'android':
        return isAndroidTv ? 'android_tv' : 'android';
      case 'ios':
        return 'ios';
      case 'macos':
        // No macOS entry on the backend; the closest Apple target is ios.
        return 'ios';
      case 'web':
        return 'web';
      default:
        return 'linux';
    }
  }

  /// A human-readable name for the approval page. The hostname is only a label
  /// and is never sent anywhere else; a hostile or empty value falls back to
  /// [defaultName]. Bounded to [maxNameLength] and stripped of anything that is
  /// not a plain name character.
  static String name({String? hostname}) {
    final raw = (hostname ?? _safeHostname()).trim();
    final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9._\- ]'), '').trim();
    if (cleaned.isEmpty) return defaultName;
    return cleaned.length > maxNameLength
        ? cleaned.substring(0, maxNameLength)
        : cleaned;
  }

  static String _safeHostname() {
    try {
      return Platforms.current.hostname;
    } catch (_) {
      return '';
    }
  }
}
