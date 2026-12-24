// The native answer to "can this device decode it?": Android through the
// `playheadtv/codec` channel, everything else unknown.
import 'playback_capability.dart';

PlaybackCapability defaultPlaybackCapability() => PlatformPlaybackCapability();
