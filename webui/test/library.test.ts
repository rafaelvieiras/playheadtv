// The library screen's pure half (issue #153): the query string the grid sends,
// the subtitle of a card, and the paths a card opens.
import assert from 'node:assert/strict'
import test from 'node:test'

import {
  EMPTY_LIBRARY,
  LIBRARY_PAGE_SIZE,
  cardSubtitle,
  libraryCardItemsPath,
  libraryQuery,
  seriesCoverageRoute,
} from '../src/lib/library.ts'
import type { LibraryCard } from '../src/lib/types.ts'

function card(overrides: Partial<LibraryCard> = {}): LibraryCard {
  return {
    kind: 'series',
    media_source_id: 'ms',
    group_key: 'office',
    title: 'The Office',
    episode_count: 19,
    duration_ms: 1_300_000,
    genres: 'Comedy',
    added_at: 1,
    airings: 40,
    channels: 2,
    cover_url: '/library/series/office/cover?tag=t',
    series_external_id: 'office',
    ...overrides,
  }
}

test('the default query asks for the first page of series and films, and says so', () => {
  const query = new URLSearchParams(libraryQuery(EMPTY_LIBRARY))
  // browse is the default the backend already applies, so it is not sent.
  assert.equal(query.get('kind'), null)
  assert.equal(query.get('q'), null)
  assert.equal(query.get('limit'), String(LIBRARY_PAGE_SIZE))
  assert.equal(query.get('offset'), '0')
})

test('every filter the screen offers reaches the server', () => {
  const query = new URLSearchParams(
    libraryQuery({
      ...EMPTY_LIBRARY,
      q: '  the office  ',
      kind: 'movie',
      genre: 'Comedy',
      airing: 'never',
      sort: 'airings',
      page: 3,
    }),
  )
  assert.equal(query.get('q'), 'the office', 'the search term is trimmed')
  assert.equal(query.get('kind'), 'movie')
  assert.equal(query.get('genre'), 'Comedy')
  assert.equal(query.get('airing'), 'never')
  assert.equal(query.get('sort'), 'airings')
  assert.equal(query.get('offset'), String(2 * LIBRARY_PAGE_SIZE), 'page 3 starts at the third page')
})

test('the card subtitle says what the card groups, not one item of it', () => {
  assert.equal(cardSubtitle(card(), '22min'), '19 episodes · ~22min each')
  assert.equal(cardSubtitle(card({ kind: 'movie', episode_count: 1 }), '1h 48min'), '1h 48min')
  // A one-episode series is not "1 episodes".
  assert.equal(cardSubtitle(card({ episode_count: 1 }), '22min'), '1 episode · ~22min each')
})

test('a card opens the coverage page only when its source keys the series', () => {
  assert.equal(seriesCoverageRoute(card()), '/series/ms/office')
  assert.equal(seriesCoverageRoute(card({ series_external_id: null })), null, 'a title-keyed series has no route')
  // The ids travel through the path escaped, because a Jellyfin id may not be a
  // plain path segment, and an unescaped one would be a different route.
  assert.equal(
    seriesCoverageRoute(card({ media_source_id: 'a/b', series_external_id: 'x y' })),
    '/series/a%2Fb/x%20y',
  )
})

test('the items path escapes both halves of the card identity', () => {
  assert.equal(libraryCardItemsPath('series', 'office'), '/library/series/office/items')
  assert.equal(libraryCardItemsPath('series', 'a/b c'), '/library/series/a%2Fb%20c/items')
})
