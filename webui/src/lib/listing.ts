// The catalogue and series listings (issue #142): the filters, the order and the
// paging that GET /catalog-items and GET /series understand, plus the small
// formatters the two pages share.
//
// Pure on purpose — no imports — so the filters can be tested without a server or
// a DOM (test/listing.test.ts). The hooks that call the API live in
// lib/catalogListing.ts, and the display name of an item in lib/catalog.ts.
import type { SeriesSummary } from '@/lib/types'


/** Whether a listing asks for everything, the items that air, or the ones that never do. */
export type AiringFilter = 'any' | 'airs' | 'never'

/** The order a listing returns its page in. */
export type ListingSort = 'title' | 'duration' | 'added' | 'airings'

export const AIRING_LABELS: Record<AiringFilter, string> = {
  any: 'Any item',
  airs: 'Airs in the guide',
  never: 'Never airs',
}

export const LISTING_SORT_LABELS: Record<ListingSort, string> = {
  title: 'Title',
  duration: 'Duration',
  added: 'Recently added',
  airings: 'Airings',
}

export const CATALOG_KIND_LABELS: Record<string, string> = {
  movie: 'Movies',
  episode: 'Episodes',
  other: 'Other',
}

/** Filters and page the catalogue and series listings share. */
export interface ListingState {
  q: string
  kind: string
  genre: string
  seriesExternalId: string
  airing: AiringFilter
  sort: ListingSort
  page: number
}

export const PAGE_SIZE = 50

export const EMPTY_LISTING: ListingState = {
  q: '',
  kind: '',
  genre: '',
  seriesExternalId: '',
  airing: 'any',
  sort: 'title',
  page: 1,
}

/**
 * The query string for a listing, skipping the defaults so that the URL of an
 * unfiltered page stays short and a shared link stays readable. Pure, so the
 * filters can be tested without a server.
 */
export function listingQuery(state: ListingState, options: { kind?: boolean } = {}): string {
  const params = new URLSearchParams()
  if (state.q.trim() !== '') params.set('q', state.q.trim())
  if (options.kind !== false && state.kind !== '') params.set('kind', state.kind)
  if (state.genre.trim() !== '') params.set('genre', state.genre.trim())
  if (state.seriesExternalId.trim() !== '') params.set('series_external_id', state.seriesExternalId.trim())
  if (state.airing !== 'any') params.set('airing', state.airing)
  if (state.sort !== 'title') params.set('sort', state.sort)
  params.set('limit', String(PAGE_SIZE))
  const offset = (Math.max(state.page, 1) - 1) * PAGE_SIZE
  if (offset > 0) params.set('offset', String(offset))
  return params.toString()
}

/**
 * How the page describes its own slice: "1–50 of 15,554", or null without a
 * total. The grouping is pinned to en-US, like lib/format.ts, so the separator
 * does not follow the machine's locale.
 */
export function pageSummary(total: number | null, page: number, pageSize = PAGE_SIZE): string | null {
  if (total === null) return null
  if (total === 0) return '0 items'
  const n = (value: number) => value.toLocaleString('en-US')
  const first = (Math.max(page, 1) - 1) * pageSize + 1
  const last = Math.min(first + pageSize - 1, total)
  return `${n(first)}–${n(last)} of ${n(total)}`
}

/** Whether the total leaves anything for the next page. */
export function hasNextPage(total: number | null, page: number, pageSize = PAGE_SIZE): boolean {
  return total !== null && Math.max(page, 1) * pageSize < total
}

/** The share of a series the guide shows, as a percentage, or null when it holds no episodes. */
export function coverageShare(summary: Pick<SeriesSummary, 'episodes_airing' | 'episode_count'>): number | null {
  if (summary.episode_count <= 0) return null
  return Math.round((summary.episodes_airing / summary.episode_count) * 100)
}

/**
 * The path of a series coverage request: media source plus the source-native id,
 * or the title when the source has none — the backend takes "-" in the id
 * position and the title as a query parameter, and says in the answer which one
 * resolved it (issue #142, phase 2).
 */
export function seriesCoveragePath(mediaSourceID: string, externalID: string, title: string): string {
  const source = encodeURIComponent(mediaSourceID)
  if (externalID) return `/series/${source}/${encodeURIComponent(externalID)}/coverage`
  return `/series/${source}/-/coverage?title=${encodeURIComponent(title)}`
}
