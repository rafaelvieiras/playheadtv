import { test } from 'node:test'
import assert from 'node:assert/strict'

import { COVER_SIZES, COVER_WIDTHS, coverSrcSet, coverUrlAt } from '../src/lib/coverImage.ts'

const SIGNED =
  '/library/series/9f74/cover?tag=abc123&exp=1798774852&sig=0f1e2d3c4b5a69788796a5b4c3d2e1f0'

test('a width is added without losing the signature', () => {
  const url = coverUrlAt(SIGNED, 320)
  assert.match(url, /^\/library\/series\/9f74\/cover\?/)
  assert.match(url, /tag=abc123/)
  assert.match(url, /sig=0f1e2d3c4b5a69788796a5b4c3d2e1f0/)
  assert.match(url, /w=320/)
})

test('an unsigned path still gains the width', () => {
  assert.equal(coverUrlAt('/library/movie/x/cover', 160), '/library/movie/x/cover?w=160')
})

test('the srcset lists every width, ascending, with w descriptors', () => {
  const set = coverSrcSet(SIGNED)
  const parts = set.split(', ')
  assert.equal(parts.length, COVER_WIDTHS.length)
  for (const [i, part] of parts.entries()) {
    assert.match(part, new RegExp(`w=${COVER_WIDTHS[i]} ${COVER_WIDTHS[i]}w$`))
  }
})

test('sizes names the content column, not the viewport', () => {
  // The grid lives inside max-w-5xl, so a 1920 px window still draws 149 px tiles.
  assert.match(COVER_SIZES, /min-width: 1280px\) 149px/)
  assert.ok(COVER_SIZES.endsWith('45vw'))
})
