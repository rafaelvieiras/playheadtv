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
