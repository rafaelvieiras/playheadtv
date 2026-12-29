// Unit test for the page-side Matroska window planner in
// web/ffmpeg/playhead_transcoder.js. It is pure JS (no browser), so the Node
// test runs beside the Flutter suite:
//
//   node client/test/transcoder_window_test.cjs
//
// Regression: a window that already reached the end of the file was not
// marked as the end, so the transcode pump asked for the same last cluster
// again with a moving timelineEnd — a short MKV bumper issued thousands of
// range requests and left the channel loading.
const assert = require('node:assert/strict');
const { buildMkvWindow } = require('../web/ffmpeg/playhead_transcoder.js');

const index = {
  total: 2000,
  segmentDataStart: 100,
  segmentId: new Uint8Array([0x18, 0x53, 0x80, 0x67]),
  ebmlHeader: new Uint8Array([0x1a, 0x45, 0xdf, 0xa3]),
  infoRaw: new Uint8Array(4),
  tracksRaw: new Uint8Array(4),
  cues: [
    { time: 0, pos: 0, track: 1 },
    { time: 1190, pos: 100, track: 1 },
    { time: 6094, pos: 400, track: 1 },
    { time: 29000, pos: 1500, track: 1 },
  ],
  audioTracks: [2],
  videoCodec: 'V_MPEG4/ISO/AVC',
};

// A normal window before the last keyframe is not EOF.
const first = buildMkvWindow(index, 0, 3, true);
assert.equal(first.eof, false, 'a window ending at the next keyframe is not EOF');
assert.equal(first.timelineStart, 0);
assert.equal(first.timelineEnd, 6.094);

// Walk the pump exactly as the Dart player does: the next window starts at
// the previous timelineEnd. It must reach EOF in a bounded number of windows.
let start = 0;
let windows = 0;
let sawEof = false;
while (windows < 20) {
  const windowInfo = buildMkvWindow(index, start, 3, true);
  windows++;
  if (windowInfo.eof) {
    sawEof = true;
    break;
  }
  assert.ok(
    windowInfo.timelineEnd > start,
    `a non-EOF window must advance the timeline (start=${start}, end=${windowInfo.timelineEnd})`,
  );
  start = windowInfo.timelineEnd;
}
assert.equal(sawEof, true, 'the pump must be told when it reached the end of the file');
assert.ok(windows < 20, `the pump must stop at EOF, not refetch the tail forever (windows=${windows})`);

// A window whose start is past the last cue is the tail to EOF, never a
// fabricated next window.
const tail = buildMkvWindow(index, 30, 3, true);
assert.equal(tail.eof, true, 'a window past the last cue is EOF');
assert.equal(tail.timelineStart, 29);

console.log('transcoder window tests passed');

// The worker's FFmpeg arguments are pure JS too. The copied-window path must
// trim to the exact source span and use fragmented-MP4 flags that keep B-frame
// and AAC timestamps aligned; without them MSE leaves a gap at a window
// boundary and playback freezes forever (channel 200, 2026-12-27).
(async () => {
  const { buildTranscodeArgs } = await import('../web/ffmpeg/transcode_args.js');
  const args = buildTranscodeArgs({
    parts: [new Uint8Array([1])],
    inputName: 'in.mkv',
    outputName: 'out.mp4',
    start: 7200,
    duration: 3,
    seek: 0,
    audioIndex: 0,
    copyVideo: true,
    timelineStart: 7200,
    timelineEnd: 7206,
  });
  const tAt = args.indexOf('-t');
  assert.ok(tAt >= 0, 'a copied window must be trimmed with -t');
  assert.equal(
    args[tAt + 1],
    '6',
    'the trim must cover the source cue window, not the requested 3s window',
  );
  const movAt = args.indexOf('-movflags');
  assert.ok(movAt >= 0, 'the worker must pass MP4 mux flags');
  const flags = args[movAt + 1];
  for (const flag of ['dash', 'negative_cts_offsets', 'delay_moov']) {
    assert.ok(
      flags.indexOf(flag) >= 0,
      `copied-window mux flags must include ${flag} (got ${flags})`,
    );
  }
  const videoCopyAt = args.indexOf('-c:v');
  assert.equal(args[videoCopyAt + 1], 'copy', 'the remux keeps H.264 copy');

  // The full local transcode still seeks into the rebuilt window and trims to
  // the requested duration.
  const transcode = buildTranscodeArgs({
    parts: [new Uint8Array([1])],
    inputName: 'in.mkv',
    outputName: 'out.mp4',
    start: 7203.5,
    duration: 4,
    seek: 1.5,
    audioIndex: 0,
    copyVideo: false,
    timelineStart: 7203.5,
    timelineEnd: 7207.5,
  });
  assert.equal(transcode[transcode.indexOf('-ss') + 1], '1.5');
  assert.equal(transcode[transcode.indexOf('-t') + 1], '4');
  assert.equal(transcode[transcode.indexOf('-c:v') + 1], 'libx264');

  // Dynamic output profile fields: the scale filter never upscales, the fps
  // and bitrate caps are passed, and crf is honoured.
  const tuned = buildTranscodeArgs({
    parts: [new Uint8Array([1])],
    inputName: 'in.mkv',
    outputName: 'out.mp4',
    start: 7200,
    duration: 4,
    seek: 0,
    audioIndex: 0,
    copyVideo: false,
    maxHeight: 360,
    maxFps: 24,
    videoBitrateKbps: 650,
    crf: 31,
  });
  const vfAt = tuned.indexOf('-vf');
  assert.ok(vfAt >= 0, 'a tuned transcode must scale the output');
  assert.equal(
    tuned[vfAt + 1],
    "scale=w=-2:h='min(ih,360)'",
    'the scale filter caps height without upscaling',
  );
  assert.equal(tuned[tuned.indexOf('-r') + 1], '24');
  assert.equal(tuned[tuned.indexOf('-crf') + 1], '31');
  assert.equal(tuned[tuned.indexOf('-maxrate') + 1], '650k');
  assert.equal(tuned[tuned.indexOf('-bufsize') + 1], '1300k');
  console.log('transcoder argument tests passed');
})().catch((error) => {
  console.error(error);
  process.exit(1);
});


// The app can choose a non-default audio stream from the item's canonical
// tracks; the worker must map that ordinal instead of always the first audio.
(async () => {
  const { buildTranscodeArgs } = await import('../web/ffmpeg/transcode_args.js');
  const args = buildTranscodeArgs({
    parts: [new Uint8Array([1])],
    inputName: 'in.mkv',
    outputName: 'out.mp4',
    start: 10,
    duration: 3,
    seek: 0,
    audioIndex: 1,
    copyVideo: true,
    timelineStart: 10,
    timelineEnd: 13,
  });
  const mapIndexes = [];
  for (let i = 0; i < args.length - 1; i++) {
    if (args[i] === '-map') mapIndexes.push(args[i + 1]);
  }
  assert.ok(mapIndexes.includes('0:a:1?'), `selected audio stream must be mapped (got ${mapIndexes})`);
  assert.ok(!mapIndexes.includes('0:a:0?'), 'the default audio stream must not be mapped after selecting another');
  console.log('selected audio stream arg test passed');
})();
