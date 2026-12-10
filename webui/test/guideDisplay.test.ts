import assert from 'node:assert/strict'
import { test } from 'node:test'

import { buildGuideCells } from '../src/lib/guideDisplay.ts'

type Kind = 'program' | 'preroll' | 'midroll' | 'postroll' | 'tail' | 'fallback'
// Times are in seconds to keep the cases readable.
const e = (id: string, kind: Kind, start: number, end: number) => ({ id, kind, start_at: start * 1000, end_at: end * 1000 })
const spans = (cells: ReturnType<typeof buildGuideCells<ReturnType<typeof e>>>) =>
  cells.map((c) => [c.entry.id, c.displayStart / 1000, c.displayEnd / 1000])

test('programs only: nothing changes', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 100), e('b', 'program', 100, 200)])
  assert.deepEqual(spans(cells), [['a', 0, 100], ['b', 100, 200]])
})

test('preroll extends the next program backwards', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 100), e('pre', 'preroll', 100, 110), e('b', 'program', 110, 200)])
  assert.deepEqual(spans(cells), [['a', 0, 100], ['b', 100, 200]])
  assert.deepEqual(cells[1].absorbed.map((x) => x.id), ['pre'])
})

test('postroll, midroll and tail extend the previous program forwards', () => {
  const cells = buildGuideCells([
    e('a', 'program', 0, 100),
    e('mid', 'midroll', 100, 110),
    e('b', 'program', 110, 200),
    e('post', 'postroll', 200, 210),
    e('t1', 'tail', 210, 220),
    e('t2', 'tail', 220, 230),
  ])
  assert.deepEqual(spans(cells), [['a', 0, 110], ['b', 110, 230]])
  assert.deepEqual(cells[1].absorbed.map((x) => x.id), ['post', 't1', 't2'])
})

test('postroll then preroll between programs split at the boundary', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 100), e('post', 'postroll', 100, 110), e('pre', 'preroll', 110, 120), e('b', 'program', 120, 200)])
  assert.deepEqual(spans(cells), [['a', 0, 110], ['b', 110, 200]])
})

test('tail with no previous program falls back to the next one', () => {
  const cells = buildGuideCells([e('t', 'tail', 0, 10), e('a', 'program', 10, 100)])
  assert.deepEqual(spans(cells), [['a', 0, 100]])
})

test('preroll with no next program falls back to the previous one', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 100), e('pre', 'preroll', 100, 110)])
  assert.deepEqual(spans(cells), [['a', 0, 110]])
})

test('a tail with no program at all is still a cell', () => {
  // Nothing carries it, but something aired: hiding it leaves the viewer with a
  // hole where a program of the timeline was missing.
  assert.deepEqual(spans(buildGuideCells([e('t', 'tail', 0, 10)])), [['t', 0, 10]])
})

// A fallback is the channel's own filler for airtime it has nothing scheduled
// for. Short enough, it is the space between two programmes and belongs to the
// one before it; longer, it is the channel with nothing on and becomes ONE
// "No programming" cell, never a cell per clip.
test('a fallback short enough extends the previous program', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 600), e('f', 'fallback', 600, 900), e('b', 'program', 900, 1500)])
  assert.deepEqual(spans(cells), [['a', 0, 900], ['b', 900, 1500]])
  assert.deepEqual(cells[0].absorbed.map((x) => x.id), ['f'])
  assert.equal(cells[0].noProgramming, false)
})

test('a fallback run longer than the cap is one "No programming" cell', () => {
  // A 90 minute hole of 10 second idents: 540 entries, one cell.
  const clips = []
  for (let t = 0; t < 5400; t += 10) clips.push(e(`f${t}`, 'fallback', 600 + t, 610 + t))
  const cells = buildGuideCells([e('a', 'program', 0, 600), ...clips, e('b', 'program', 6000, 6600)])
  assert.deepEqual(cells.map((c) => c.entry.id), ['a', 'f0', 'b'])
  assert.deepEqual(spans(cells), [['a', 0, 600], ['f0', 600, 6000], ['b', 6000, 6600]])
  assert.equal(cells[1].noProgramming, true)
  // The rest of the run is carried by that one cell, not listed.
  assert.equal(cells[1].absorbed.length, clips.length - 1)
})

test('a fallback exactly at the cap still belongs to the previous program', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 600), e('f', 'fallback', 600, 1200), e('b', 'program', 1200, 1800)])
  assert.deepEqual(spans(cells), [['a', 0, 1200], ['b', 1200, 1800]])
})

test('the fallback cap is a parameter', () => {
  const entries = [e('a', 'program', 0, 600), e('f', 'fallback', 600, 1200), e('b', 'program', 1200, 1800)]
  const cells = buildGuideCells(entries, 1000, 1_800_000, 300_000)
  assert.deepEqual(spans(cells), [['a', 0, 600], ['f', 600, 1200], ['b', 1200, 1800]])
  assert.equal(cells[1].noProgramming, true)
})

test('a short fallback with only a program after it goes to that one', () => {
  assert.deepEqual(spans(buildGuideCells([e('f', 'fallback', 0, 300), e('a', 'program', 300, 900)])), [['a', 0, 900]])
})

test('a long fallback with no program at all is still one cell of its span', () => {
  const cells = buildGuideCells([e('f1', 'fallback', 0, 1800), e('f2', 'fallback', 1800, 3600)])
  assert.deepEqual(spans(cells), [['f1', 0, 3600]])
  assert.equal(cells[0].noProgramming, true)
})

test('two fallback runs separated by a real gap are two decisions', () => {
  const cells = buildGuideCells([
    e('a', 'program', 0, 600),
    e('f1', 'fallback', 600, 900),
    e('b', 'program', 900, 1500),
    e('f2', 'fallback', 3000, 8400),
  ])
  assert.deepEqual(spans(cells), [['a', 0, 900], ['b', 900, 1500], ['f2', 3000, 8400]])
  assert.equal(cells[2].noProgramming, true)
})

test('a short fallback next to a tail joins the program the tail went to', () => {
  const cells = buildGuideCells([e('f', 'fallback', 0, 50), e('t', 'tail', 50, 60), e('a', 'program', 60, 100)])
  assert.deepEqual(spans(cells), [['a', 0, 100]])
  assert.equal(cells[0].noProgramming, false)
})

test('a real gap next to a filler is not painted over', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 100), e('t', 'tail', 500, 510)])
  // The program does not grow over the gap, and the filler 400 minutes away is a
  // cell of its own rather than part of it.
  assert.deepEqual(spans(cells), [['a', 0, 100], ['t', 500, 510]])
})

test('now inside a hidden filler belongs to the program it was attributed to', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 100), e('post', 'postroll', 100, 110), e('b', 'program', 110, 200)])
  const now = 105_000
  const live = cells.filter((c) => c.displayStart <= now && now < c.displayEnd)
  assert.deepEqual(live.map((c) => c.entry.id), ['a'])
})

test('input order does not matter and the input is not mutated', () => {
  const input = [e('b', 'program', 110, 200), e('pre', 'preroll', 100, 110), e('a', 'program', 0, 100)]
  const copy = structuredClone(input)
  assert.deepEqual(spans(buildGuideCells(input)), [['a', 0, 100], ['b', 100, 200]])
  assert.deepEqual(input, copy)
})

// A 20 minute episode with three 5 minute fillers is ONE 35 minute program
// (times in seconds: 20 min = 1200, 5 min = 300).
test('a 20 minute episode with preroll, postroll and midroll displays as one 35 minute program', () => {
  const cells = buildGuideCells([
    e('pre', 'preroll', 0, 300),
    e('a', 'program', 300, 1500),
    e('post', 'postroll', 1500, 1800),
    e('mid', 'midroll', 1800, 2100),
    e('pre2', 'preroll', 2100, 2400),
    e('b', 'program', 2400, 3600),
  ])
  assert.deepEqual(spans(cells), [['a', 0, 2100], ['b', 2100, 3600]])
  assert.equal((cells[0].displayEnd - cells[0].displayStart) / 60000, 35)
  assert.deepEqual(cells[0].absorbed.map((x) => x.id), ['pre', 'post', 'mid'])
})

test('filler at the start only: the preroll belongs to the program after it', () => {
  assert.deepEqual(spans(buildGuideCells([e('pre', 'preroll', 0, 300), e('a', 'program', 300, 1500)])), [['a', 0, 1500]])
})

test('filler in the middle: a midroll between two programs belongs to the one before it', () => {
  assert.deepEqual(spans(buildGuideCells([e('a', 'program', 0, 1200), e('mid', 'midroll', 1200, 1500), e('b', 'program', 1500, 2700)])), [
    ['a', 0, 1500],
    ['b', 1500, 2700],
  ])
})

test('filler at the end only: the postroll belongs to the program before it', () => {
  assert.deepEqual(spans(buildGuideCells([e('a', 'program', 0, 1200), e('post', 'postroll', 1200, 1500)])), [['a', 0, 1500]])
})

test('two adjacent fillers go to the same program', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 1200), e('post', 'postroll', 1200, 1500), e('mid', 'midroll', 1500, 1800), e('b', 'program', 1800, 3000)])
  assert.deepEqual(spans(cells), [['a', 0, 1800], ['b', 1800, 3000]])
  assert.deepEqual(cells[0].absorbed.map((x) => x.id), ['post', 'mid'])
})

test('a first entry that is a filler whose program started before the window goes to the next one', () => {
  // The previous program is not in the list (it lies before the window).
  assert.deepEqual(spans(buildGuideCells([e('post', 'postroll', 0, 300), e('b', 'program', 300, 1500)])), [['b', 0, 1500]])
})

// The tail cap is 30 minutes (1800 s). A tail's attribution is measured from
// the start of its run; what lies past it belongs to no program.
test('a tail shorter than the cap is absorbed whole', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 1200), e('t', 'tail', 1200, 2400)])
  assert.deepEqual(spans(cells), [['a', 0, 2400]])
  assert.deepEqual(cells[0].absorbed.map((x) => x.id), ['t'])
})

test('a tail exactly at the cap is absorbed whole', () => {
  assert.deepEqual(spans(buildGuideCells([e('a', 'program', 0, 1200), e('t', 'tail', 1200, 3000)])), [['a', 0, 3000]])
})

test('a longer tail is absorbed for the cap only, the rest is its own cell', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 1200), e('t', 'tail', 1200, 9000), e('b', 'program', 9000, 9600)])
  assert.deepEqual(spans(cells), [['a', 0, 3000], ['t', 3000, 9000], ['b', 9000, 9600]])
  assert.deepEqual(cells[0].absorbed.map((x) => x.id), ['t'])
  assert.deepEqual(cells[1].absorbed, [])
})

test('back-to-back tail entries share one cap', () => {
  const cells = buildGuideCells([
    e('a', 'program', 0, 1200),
    e('t1', 'tail', 1200, 1800),
    e('t2', 'tail', 1800, 3000),
    e('t3', 'tail', 3000, 3600),
    e('b', 'program', 3600, 4200),
  ])
  assert.deepEqual(spans(cells), [['a', 0, 3000], ['t3', 3000, 3600], ['b', 3600, 4200]])
  assert.deepEqual(cells[0].absorbed.map((x) => x.id), ['t1', 't2'])
  assert.deepEqual(cells[1].absorbed, [])
})

test('the cap runs from the start of the tail, not from the end of the program', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 1200), e('post', 'postroll', 1200, 1500), e('t', 'tail', 1500, 9000)])
  assert.deepEqual(spans(cells), [['a', 0, 3300], ['t', 3300, 9000]])
})

test('a tail with no previous program falls to the next one only when it fits the cap', () => {
  assert.deepEqual(spans(buildGuideCells([e('t', 'tail', 0, 1800), e('a', 'program', 1800, 2400)])), [['a', 0, 2400]])
  assert.deepEqual(spans(buildGuideCells([e('t', 'tail', 0, 3600), e('a', 'program', 3600, 4200)])), [['t', 0, 3600], ['a', 3600, 4200]])
})

test('the part of a tail past the cap never goes to the next program', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 1200), e('t1', 'tail', 1200, 3000), e('t2', 'tail', 3000, 3300), e('b', 'program', 3300, 4000)])
  // It goes to nobody: it is its own cell, so the next program is not given
  // airtime it did not have and the row has no hole either.
  assert.deepEqual(spans(cells), [['a', 0, 3000], ['t2', 3000, 3300], ['b', 3300, 4000]])
})

test("a tail followed by the next program's preroll: the preroll still belongs to the next program", () => {
  const cells = buildGuideCells([e('a', 'program', 0, 1200), e('t', 'tail', 1200, 9000), e('pre', 'preroll', 9000, 9300), e('b', 'program', 9300, 10000)])
  assert.deepEqual(spans(cells), [['a', 0, 3000], ['t', 3000, 9000], ['b', 9000, 10000]])
  assert.deepEqual(cells[2].absorbed.map((x) => x.id), ['pre'])
})

test('the cap is a parameter', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 100), e('t', 'tail', 100, 1000)], 1000, 60_000)
  assert.deepEqual(spans(cells), [['a', 0, 160], ['t', 160, 1000]])
})

// Segments of one split item: program entries sharing a split_group, with the
// item's midroll breaks between them, are ONE program.
const seg = (id: string, start: number, end: number, group: string, offsetMs = 0) => ({
  ...e(id, 'program', start, end),
  split_group: group,
  item_offset_ms: offsetMs,
})

test('segments of one item with a midroll between them are one program', () => {
  const cells = buildGuideCells([seg('a1', 0, 100, 'g'), e('mid', 'midroll', 100, 110), seg('a2', 110, 200, 'g', 100_000)])
  assert.deepEqual(spans(cells), [['a1', 0, 200]])
  assert.deepEqual(cells[0].absorbed.map((x) => x.id), ['mid', 'a2'])
})

test('three segments, preroll before and postroll after: one program over the whole span', () => {
  const cells = buildGuideCells([
    e('pre', 'preroll', 0, 10),
    seg('a1', 10, 100, 'g'),
    e('m1', 'midroll', 100, 110),
    seg('a2', 110, 200, 'g', 90_000),
    e('m2', 'midroll', 200, 210),
    seg('a3', 210, 300, 'g', 180_000),
    e('post', 'postroll', 300, 310),
    e('b', 'program', 310, 400),
  ])
  assert.deepEqual(spans(cells), [['a1', 0, 310], ['b', 310, 400]])
})

test('the same item twice in a row without a split group stays two programs', () => {
  const cells = buildGuideCells([e('a', 'program', 0, 100), e('mid', 'midroll', 100, 110), e('b', 'program', 110, 200)])
  assert.deepEqual(spans(cells), [['a', 0, 110], ['b', 110, 200]])
})

test('two airings of one item are two programs, each with its own group', () => {
  const cells = buildGuideCells([
    seg('a1', 0, 100, 'g1'),
    e('m', 'midroll', 100, 110),
    seg('a2', 110, 200, 'g1', 100_000),
    e('m2', 'midroll', 200, 210),
    seg('b1', 210, 300, 'g2'),
    e('m3', 'midroll', 300, 310),
    seg('b2', 310, 400, 'g2', 100_000),
  ])
  assert.deepEqual(spans(cells), [['a1', 0, 210], ['b1', 210, 400]])
})

test('a window that starts at a later segment shows that segment as a program of its own', () => {
  const cells = buildGuideCells([e('m', 'midroll', 100, 110), seg('a2', 110, 200, 'g', 100_000)])
  assert.deepEqual(spans(cells), [['a2', 100, 200]])
})

test('a tail after a split item is capped from the last segment as for any program', () => {
  const cells = buildGuideCells([seg('a1', 0, 100, 'g'), e('mid', 'midroll', 100, 110), seg('a2', 110, 200, 'g', 100_000), e('t', 'tail', 200, 9000)], 1000, 60_000)
  // The part past the cap is a cell of its own, not a hole.
  assert.deepEqual(spans(cells), [['a1', 0, 260], ['t', 260, 9000]])
})
