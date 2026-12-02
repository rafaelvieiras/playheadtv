import assert from 'node:assert/strict'
import test from 'node:test'

import {
  EMPTY_LISTING,
  PAGE_SIZE,
  coverageShare,
  hasNextPage,
  listingQuery,
  pageSummary,
  seriesCoveragePath,
  type ListingState,
} from '../src/lib/listing.ts'

// The listing pages build their request from this function, so what it sends is
// what the backend filters by (issue #142). These tests pin the shape: defaults
// left out, filters carried, paging in offsets.

function state(patch: Partial<ListingState> = {}): ListingState {
  return { ...EMPTY_LISTING, ...patch }
}

test('an unfiltered listing sends only the page size', () => {
  assert.equal(listingQuery(state()), `limit=${PAGE_SIZE}`)
})

test('the filters travel in the query string', () => {
  const q = listingQuery(
    state({ q: ' the office ', kind: 'episode', genre: 'Comedy', seriesExternalId: 'office', airing: 'never', sort: 'airings' }),
  )
  const params = new URLSearchParams(q)
  assert.equal(params.get('q'), 'the office', 'the search is trimmed')
  assert.equal(params.get('kind'), 'episode')
  assert.equal(params.get('genre'), 'Comedy')
  assert.equal(params.get('series_external_id'), 'office')
  assert.equal(params.get('airing'), 'never')
  assert.equal(params.get('sort'), 'airings')
})

test('the series listing never sends a kind, which it does not have', () => {
  const q = listingQuery(state({ kind: 'episode' }), { kind: false })
  assert.equal(new URLSearchParams(q).get('kind'), null)
})

test('airing and sort are left out when they are the defaults', () => {
  const params = new URLSearchParams(listingQuery(state({ airing: 'any', sort: 'title' })))
  assert.equal(params.get('airing'), null)
  assert.equal(params.get('sort'), null)
})

test('page 1 has no offset, page 3 starts at two pages', () => {
  assert.equal(new URLSearchParams(listingQuery(state({ page: 1 }))).get('offset'), null)
  assert.equal(new URLSearchParams(listingQuery(state({ page: 3 }))).get('offset'), String(2 * PAGE_SIZE))
  // A page below 1 is still the first page, not a negative offset.
  assert.equal(new URLSearchParams(listingQuery(state({ page: 0 }))).get('offset'), null)
})

test('the page summary counts the slice, not the page size', () => {
  assert.equal(pageSummary(null, 1), null)
  assert.equal(pageSummary(0, 1), '0 items')
  assert.equal(pageSummary(30, 1), '1–30 of 30')
  assert.equal(pageSummary(15554, 1), '1–50 of 15,554')
  assert.equal(pageSummary(15554, 2), '51–100 of 15,554')
  // The last page is short and says so.
  assert.equal(pageSummary(15554, 312), '15,551–15,554 of 15,554')
})

test('the next page exists while the total outlasts the current one', () => {
  assert.equal(hasNextPage(null, 1), false)
  assert.equal(hasNextPage(PAGE_SIZE, 1), false)
  assert.equal(hasNextPage(PAGE_SIZE + 1, 1), true)
  assert.equal(hasNextPage(2 * PAGE_SIZE, 2), false)
  assert.equal(hasNextPage(2 * PAGE_SIZE + 1, 2), true)
})

test('the coverage share is the episodes airing over the episodes held', () => {
  assert.equal(coverageShare({ episodes_airing: 6, episode_count: 200 }), 3)
  assert.equal(coverageShare({ episodes_airing: 0, episode_count: 8 }), 0)
  assert.equal(coverageShare({ episodes_airing: 8, episode_count: 8 }), 100)
  assert.equal(coverageShare({ episodes_airing: 0, episode_count: 0 }), null)
})

test('a series coverage path carries the external id, or the title when the source has none', () => {
  assert.equal(seriesCoveragePath('src-1', 'office', 'The Office'), '/series/src-1/office/coverage')
  assert.equal(
    seriesCoveragePath('src/2', '', 'The Office'),
    '/series/src%2F2/-/coverage?title=The%20Office',
  )
  assert.equal(seriesCoveragePath('src 1', 'a/b', 'x'), '/series/src%201/a%2Fb/coverage')
})
