// Translates the app's track-list positions (what the picker, the engines and
// StreamSelectionResolver address) into the absolute stream indexes a media
// server's PlaybackInfo request addresses. Kept pure so the mapping is tested
// without a player or a network call.
import '../video/video_engine.dart';
import 'stream_selection_resolver.dart';

/// Maps [selection] against [tracks]. Subtitles are always explicit: a `-1`
/// means "no subtitle", so a server transcode removes the subtitle instead of
/// falling back to the item's default track.
({int? audio, int subtitle}) streamIndexesForSelection(
  MediaTracks tracks,
  StreamSelection selection,
) {
  final audioTracks = selection.audioTracks;
  final audio = (audioTracks != null && audioTracks.isNotEmpty)
      ? tracks.audioStreamIndexAt(audioTracks.first)
      : null;
  var subtitle = -1;
  if (selection.subtitleTracks.isNotEmpty) {
    final index = tracks.subtitleStreamIndexAt(selection.subtitleTracks.first);
    if (index != null) subtitle = index;
  }
  return (audio: audio, subtitle: subtitle);
}
