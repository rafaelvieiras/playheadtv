// FFmpeg invocation for one local remux/transcode window. Pure JS so the Node
// regression test can check the flags without loading the WASM core.
//
// A copied Matroska window ends on the next video keyframe, but FFmpeg's MP4
// muxer shifts the video track forward by its B-frame delay and the AAC
// encoder can emit padding past the window. That left every copied window
// overlapping the next one in Media Source Extensions: Chrome trimmed the old
// buffered range and sometimes left a 0.125s hole, which stopped the video
// forever while the pump waited at its 24s ahead high-water mark. `-t` trims
// the output to the exact source window span, and dash/negative_cts_offsets/
// delay_moov keep both tracks aligned without edit lists.
export function buildTranscodeArgs(message) {
  const { url, start, duration, parts, inputName, outputName } = message;
  const seek = parts ? Number(message.seek) || 0 : Number(start) || 0;
  const copyVideo = Boolean(message.copyVideo);
  let outDuration = Number(duration) || 0;
  if (
    parts &&
    message.timelineStart !== undefined &&
    message.timelineStart !== null &&
    message.timelineEnd !== undefined &&
    message.timelineEnd !== null
  ) {
    const span = Number(message.timelineEnd) - Number(message.timelineStart);
    if (Number.isFinite(span) && span > 0) outDuration = span;
  }
  const audioIndex =
    message.audioIndex !== undefined ? message.audioIndex : 0;
  const args = ['-hide_banner', '-loglevel', 'warning', '-nostdin'];
  if (!copyVideo) args.push('-ss', String(seek));
  args.push('-i', `/${inputName}`);
  if (outDuration > 0) args.push('-t', String(outDuration));
  args.push('-map', '0:v:0');
  if (audioIndex !== null) {
    args.push('-map', `0:a:${audioIndex}?`, '-c:a', 'aac', '-ac', '2', '-b:a', '64k');
  }
  if (copyVideo) {
    args.push('-c:v', 'copy', '-tag:v', 'avc1');
  } else {
    args.push('-c:v', 'libx264', '-preset', 'ultrafast');
    const crf = Number(message.crf);
    args.push('-crf', String(Number.isFinite(crf) && crf > 0 ? Math.round(crf) : 28));
    const maxWidth = Math.round(Number(message.maxWidth) || 0);
    const maxHeight = Math.round(Number(message.maxHeight) || 0);
    if (maxWidth > 0 || maxHeight > 0) {
      if (maxWidth > 0 && maxHeight > 0) {
        args.push(
          '-vf',
          `scale=w='min(iw,${maxWidth})':h='min(ih,${maxHeight})':force_original_aspect_ratio=decrease:force_divisible_by=2`,
        );
      } else if (maxHeight > 0) {
        args.push('-vf', `scale=w=-2:h='min(ih,${maxHeight})'`);
      } else {
        args.push('-vf', `scale=w='min(iw,${maxWidth})':h=-2`);
      }
    }
    const fps = Number(message.maxFps) || 0;
    if (fps > 0) args.push('-r', String(Math.round(fps)));
    const bitrateKbps = Math.round(Number(message.videoBitrateKbps) || 0);
    if (bitrateKbps > 0) {
      args.push(
        '-maxrate',
        `${bitrateKbps}k`,
        '-bufsize',
        `${bitrateKbps * 2}k`,
      );
    }
  }
  args.push(
    '-movflags',
    'frag_keyframe+empty_moov+default_base_moof+dash+negative_cts_offsets+delay_moov',
    '-f',
    'mp4',
    '-y',
    `/${outputName}`,
  );
  return args;
}
