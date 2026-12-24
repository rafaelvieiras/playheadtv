// The browser answer to "can this browser play it?".
import '../platform/web/media_capability_probe.dart';
import 'playback_capability.dart';

PlaybackCapability defaultPlaybackCapability() => MediaCapabilityProbe();
