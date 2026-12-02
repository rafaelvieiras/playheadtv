// Typed API hooks for the catalogue and series listings (issue #142): what is in
// the catalogue, and what of it airs. The airing summary of a row comes from the
// same call — the backend joins the materialised window once — so a listing page
// never needs a second request per row.
//
// The filters and formatters are in lib/listing.ts (pure, testable); this module
// only wires them to the API.
import { useQuery } from '@tanstack/react-query'

import { api, getPage } from '@/lib/http'
import { listingQuery, seriesCoveragePath, type ListingState } from '@/lib/listing'
import type { CatalogItem, CatalogItemAirings, SeriesCoverage, SeriesSummary } from '@/lib/types'

export const catalogKeys = {
  items: (query: string) => ['catalog-items', query] as const,
  one: (id: string) => ['catalog-item', id] as const,
  series: (query: string) => ['series-listing', query] as const,
  airings: (id: string) => ['catalog-item-airings', id] as const,
  coverage: (mediaSourceID: string, externalID: string, title: string) =>
    ['series-coverage', mediaSourceID, externalID, title] as const,
}

/** One page of the catalogue, with each item's airing summary. */
export function useCatalogItems(state: ListingState) {
  const query = listingQuery(state)
  return useQuery({
    queryKey: catalogKeys.items(query),
    queryFn: () => getPage<CatalogItem[]>(`/catalog-items?${query}`),
    // The guide moves with every materialisation, so a page left open must not
    // keep claiming an item airs forever.
    staleTime: 5 * 60_000,
    placeholderData: (previous) => previous,
  })
}

/** One page of the series rollup. The series listing has no kind filter. */
export function useSeriesListing(state: ListingState) {
  const query = listingQuery(state, { kind: false })
  return useQuery({
    queryKey: catalogKeys.series(query),
    queryFn: () => getPage<SeriesSummary[]>(`/series?${query}`),
    staleTime: 5 * 60_000,
    placeholderData: (previous) => previous,
  })
}

/** One catalogue item, for the read-only detail the listing rows open. */
export function useCatalogItem(id: string | undefined) {
  return useQuery({
    queryKey: catalogKeys.one(id ?? ''),
    queryFn: () => api.get<CatalogItem>(`/catalog-items/${id}`),
    enabled: !!id,
  })
}

/** Every airing of one item in the guide, with the digest summary. */
export function useCatalogItemAirings(id: string | undefined) {
  return useQuery({
    queryKey: catalogKeys.airings(id ?? ''),
    queryFn: () => api.get<CatalogItemAirings>(`/catalog-items/${id}/airings?limit=200`),
    enabled: !!id,
    // The guide moves with every materialisation.
    staleTime: 5 * 60_000,
  })
}

/**
 * The coverage of one series: how much of it airs, and when the rotation will
 * have shown all of it. `externalID` empty means the source has none, and the
 * title resolves it — the answer says which one was used (matched_by).
 */
export function useSeriesCoverage(mediaSourceID: string | undefined, externalID: string, title: string) {
  const path = seriesCoveragePath(mediaSourceID ?? '', externalID, title)
  return useQuery({
    queryKey: catalogKeys.coverage(mediaSourceID ?? '', externalID, title),
    queryFn: () => api.get<SeriesCoverage>(path),
    enabled: !!mediaSourceID && (!!externalID || !!title),
    staleTime: 5 * 60_000,
  })
}
