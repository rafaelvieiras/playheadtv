// Typed API hooks for the library grid (issue #153). The filters, labels and
// paths are in lib/library.ts (pure, testable); this module only wires them to
// the API.
import { useQuery } from '@tanstack/react-query'

import { api, getPage } from '@/lib/http'
import { libraryCardItemsPath, libraryQuery, type LibraryState } from '@/lib/library'
import type { LibraryCard, LibraryCardItem } from '@/lib/types'

export const libraryKeys = {
  cards: (query: string) => ['library-cards', query] as const,
  items: (kind: string, groupKey: string) => ['library-card-items', kind, groupKey] as const,
}

/**
 * One page of cards. `placeholderData: previous` keeps the grid on screen while
 * the next page or filter loads — the screen dims it and says it is updating
 * instead of blanking the list the operator is looking at.
 */
export function useLibraryCards(state: LibraryState) {
  const query = libraryQuery(state)
  return useQuery({
    queryKey: libraryKeys.cards(query),
    queryFn: () => getPage<LibraryCard[]>(`/library?${query}`),
    // The guide moves with every materialisation, so an open screen must not keep
    // claiming a card airs forever.
    staleTime: 5 * 60_000,
    placeholderData: (previous) => previous,
  })
}

/** What a card groups: the episodes of a series, or the film itself. */
export function useLibraryCardItems(card: LibraryCard | undefined) {
  return useQuery({
    queryKey: libraryKeys.items(card?.kind ?? '', card?.group_key ?? ''),
    queryFn: () => api.get<LibraryCardItem[]>(libraryCardItemsPath(card!.kind, card!.group_key)),
    enabled: !!card,
    staleTime: 5 * 60_000,
  })
}
