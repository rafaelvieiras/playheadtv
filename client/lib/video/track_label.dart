// Human-readable labels for audio/subtitle track options. Pure so the OSD,
// the track picker and their unit tests agree on how a track is named.
import 'language_code.dart';
import 'video_engine.dart';

/// A label for one track at [index] (its position in the list it came from).
///
/// Prefers the track's own title, then the media server's display title, and
/// otherwise builds one from the metadata the app actually has (language,
/// codec, channel layout). Only a track with no metadata at all falls back to
/// a positional name.
String trackLabel(TrackInfo track, int index) {
  final title = _clean(track.title);
  if (title != null) return title;
  final display = _clean(track.displayTitle);
  if (display != null) return display;
  final parts = <String>[];
  final language = languageDisplayLabel(track.language);
  if (language != null) parts.add(language);
  if (track is AudioTrackInfo) {
    final codec = _clean(track.codec);
    if (codec != null) parts.add(codec.toUpperCase());
    final channels = _channelLayout(track.channels);
    if (channels != null) parts.add(channels);
  } else if (track is SubtitleTrackInfo) {
    final codec = _clean(track.codec);
    if (codec != null) parts.add(codec.toUpperCase());
  }
  if (parts.isNotEmpty) return parts.join(' · ');
  return 'Track ${index + 1}';
}

String? _clean(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

String? _channelLayout(int channels) {
  switch (channels) {
    case 1:
      return 'Mono';
    case 2:
      return 'Stereo';
    case 6:
      return '5.1';
    case 8:
      return '7.1';
    default:
      return channels > 0 ? '${channels}ch' : null;
  }
}
