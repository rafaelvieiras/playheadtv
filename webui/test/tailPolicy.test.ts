import assert from 'node:assert/strict'
import test from 'node:test'

import {
  LIST_MODE_LABELS,
  RETIRED_TAIL_POLICY_NOTE,
  TAIL_POLICY_CHOICES,
  TAIL_POLICY_LABELS,
} from '../src/lib/types.ts'

// The retired policy is not a choice any more (issue #162): a programme airs
// whole or does not air at all, so nothing in the editor offers to cut one.
test('the retired cut policy is not offered', () => {
  assert.deepEqual([...TAIL_POLICY_CHOICES].sort(), ['filler', 'skip'])
  assert.equal(Object.hasOwn(TAIL_POLICY_LABELS, 'cut'), false)
})

test('every choice has a label, and no others', () => {
  assert.deepEqual(Object.keys(TAIL_POLICY_LABELS).sort(), [...TAIL_POLICY_CHOICES].sort())
  for (const choice of TAIL_POLICY_CHOICES) {
    assert.ok(TAIL_POLICY_LABELS[choice].length > 0)
  }
})

// A row that still stores 'cut' keeps behaving as filler, and the editor has to
// say so instead of quietly showing a different policy.
test('the note for a stored cut names the retirement and the behaviour', () => {
  assert.match(RETIRED_TAIL_POLICY_NOTE, /retired/)
  assert.match(RETIRED_TAIL_POLICY_NOTE, /fill it with filler/)
})

test('list modes are unchanged by the retirement', () => {
  assert.deepEqual(Object.keys(LIST_MODE_LABELS).sort(), ['once', 'repeat'])
})
