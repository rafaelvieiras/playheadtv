// Labels, filters, the query string and the hooks of the library screen (issue
// #153): one card per series, per movie and per other item, with the cover the
// media source holds.
//
// Catalog and Series used to be two screens, but they list the same thing — the
// catalogue — from two angles (items, and the rollup of a series). The library is
// the single screen: a series is one card, a film is one card, and the episodes
// are what a series card opens.
//
// Pure on purpose — no runtime imports — so the filters can be tested without a
// server or a DOM (test/library.test.ts). The hooks that call the API live in
// lib/libraryListing.ts, the same split lib/listing.ts uses.
import type { LibraryCard } from '@/lib/types'

/** How the grid is narrowed. `kind` is the shape of the card, not of an item. */
export type LibraryKind = 'browse' | 'all' | 'series' | 'movie' | 'other'

export const LIBRARY_KIND_LABELS: Record<LibraryKind, string> = {
  browse: 'Series and films',
  all: 'Everything',
  series: 'Series',
  movie: 'Films',
  other: 'Clips and others',
}

export const LIBRARY_AIRING_LABELS: Record<string, string> = {
  any: 'Any',
  airs: 'On air',
  never: 'Never on air',
}

export const LIBRARY_SORT_LABELS: Record<string, string> = {
  title: 'Title',
  added: 'Recently added',
  airings: 'Most aired',
  duration: 'Longest',
}

export type LibrarySort = 'title' | 'added' | 'airings' | 'duration'

export interface LibraryState {
  q: string
  kind: LibraryKind
  genre: string
  airing: string
  sort: LibrarySort
  mediaSourceId: string
  page: number
}

export const LIBRARY_PAGE_SIZE = 60

export const EMPTY_LIBRARY: LibraryState = {
  q: '',
  kind: 'browse',
  genre: '',
  airing: 'any',
  sort: 'title',
  mediaSourceId: '',
  page: 1,
}

/** The query string GET /library understands, skipping whatever is the default. */
export function libraryQuery(state: LibraryState): string {
  const params = new URLSearchParams()
  if (state.q.trim() !== '') params.set('q', state.q.trim())
  if (state.kind !== 'browse') params.set('kind', state.kind)
  if (state.genre.trim() !== '') params.set('genre', state.genre.trim())
  if (state.airing !== 'any') params.set('airing', state.airing)
  if (state.sort !== 'title') params.set('sort', state.sort)
  if (state.mediaSourceId !== '') params.set('media_source_id', state.mediaSourceId)
  params.set('limit', String(LIBRARY_PAGE_SIZE))
  params.set('offset', String((state.page - 1) * LIBRARY_PAGE_SIZE))
  return params.toString()
}

/** The route that serves one card's art. `tag` is the source's image version. */
export function libraryCardItemsPath(kind: string, groupKey: string): string {
  return `/library/${encodeURIComponent(kind)}/${encodeURIComponent(groupKey)}/items`
}

/** The coverage page of a series card, or null when its source keys series by title. */
export function seriesCoverageRoute(card: LibraryCard): string | null {
  const external = card.series_external_id
  if (!external) return null
  return `/series/${encodeURIComponent(card.media_source_id)}/${encodeURIComponent(external)}`
}

/** "19 episodes · ~23 min each" or "1h 48min", what the card's subtitle says. */
export function cardSubtitle(card: LibraryCard, durationLabel: string): string {
  if (card.kind === 'series') {
    const episodes = card.episode_count === 1 ? '1 episode' : `${card.episode_count} episodes`
    return `${episodes} · ~${durationLabel} each`
  }
  return durationLabel
}
