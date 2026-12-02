// Typed API hooks for one catalogue item: its detail, its airings and a series'
// coverage (issue #142). The listings themselves moved to lib/library.ts when the
// catalogue and series screens became the library grid (issue #153); what is left
// here is what a card opens.
import { useQuery } from '@tanstack/react-query'

import { api } from '@/lib/http'
import { seriesCoveragePath } from '@/lib/listing'
import type { CatalogItem, CatalogItemAirings, SeriesCoverage } from '@/lib/types'

export const catalogKeys = {
  one: (id: string) => ['catalog-item', id] as const,
  airings: (id: string) => ['catalog-item-airings', id] as const,
  coverage: (mediaSourceID: string, externalID: string, title: string) =>
    ['series-coverage', mediaSourceID, externalID, title] as const,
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
