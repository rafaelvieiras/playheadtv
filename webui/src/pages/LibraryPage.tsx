import { useState } from 'react'
import { Link } from 'react-router-dom'

import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Dialog, DialogContent, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Input } from '@/components/ui/input'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table'
import { Loading, QueryError } from '@/components/QueryError'
import { COVER_SIZES, coverSrcSet, coverUrlAt } from '@/lib/coverImage'
import { formatDateTime } from '@/lib/format'
import { formatDurationMs } from '@/lib/filler'
import {
  EMPTY_LIBRARY,
  LIBRARY_AIRING_LABELS,
  LIBRARY_KIND_LABELS,
  LIBRARY_PAGE_SIZE,
  LIBRARY_SORT_LABELS,
  cardSubtitle,
  seriesCoverageRoute,
  type LibraryKind,
  type LibrarySort,
  type LibraryState,
} from '@/lib/library'
import { useLibraryCardItems, useLibraryCards } from '@/lib/libraryListing'
import { hasNextPage, pageSummary } from '@/lib/listing'
import { useDebounced } from '@/lib/useDebounced'
import type { LibraryCard } from '@/lib/types'

/**
 * The library (issue #153): everything the media sources hold, as a grid of
 * covers — one card per series, one per film.
 *
 * It replaces the two screens that listed the same thing from two angles (the
 * catalogue listed items, so a 262-series library was 13,800 rows of episode, and
 * the series view listed the rollup). Episodes are not browseable material: they
 * are what a series card opens. The cards themselves are published by the
 * materialization (backend/internal/library), so this screen is a read.
 *
 * Filtering never blanks what is on screen: the previous page stays while the
 * next one loads, dimmed, with the count saying it is updating. The search box is
 * debounced, because ten requests for ten keystrokes is what made this feel slow.
 */
export function LibraryPage() {
  const [state, setState] = useState<LibraryState>(EMPTY_LIBRARY)
  const [search, setSearch] = useState('')
  const [opened, setOpened] = useState<LibraryCard | undefined>(undefined)
  const debouncedSearch = useDebounced(search, 300)

  // The box and the query differ for 300 ms; the filter that goes to the server is
  // the settled one.
  const effective: LibraryState = { ...state, q: debouncedSearch }
  const { data, isLoading, isError, error, refetch, isFetching } = useLibraryCards(effective)

  const cards = data?.items
  const total = data?.total ?? null
  const summary = pageSummary(total, state.page, LIBRARY_PAGE_SIZE)
  const update = (patch: Partial<LibraryState>) => setState((prev) => ({ ...prev, ...patch, page: 1 }))

  return (
    <div className="flex flex-col gap-6">
      <div>
        <h1 className="text-xl font-semibold">Library</h1>
        <p className="text-sm text-muted-foreground">
          Everything the media sources hold, one card per series and per film. A series card opens its episodes; the
          badge counts how often the guide airs it.
        </p>
      </div>

      <div className="flex flex-wrap items-end gap-3">
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Search
          <Input
            className="w-72"
            placeholder="Title or series"
            value={search}
            data-testid="library-search"
            onChange={(e) => {
              setSearch(e.target.value)
              update({ q: e.target.value })
            }}
          />
        </label>
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Kind
          <Select value={state.kind} onValueChange={(v) => update({ kind: v as LibraryKind })}>
            <SelectTrigger className="w-44" aria-label="Kind" data-testid="library-kind">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {(Object.keys(LIBRARY_KIND_LABELS) as LibraryKind[]).map((value) => (
                <SelectItem key={value} value={value}>
                  {LIBRARY_KIND_LABELS[value]}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </label>
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Genre
          <Input
            className="w-40"
            placeholder="e.g. Comedy"
            value={state.genre}
            data-testid="library-genre"
            onChange={(e) => update({ genre: e.target.value })}
          />
        </label>
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Airs
          <Select value={state.airing} onValueChange={(v) => update({ airing: v })}>
            <SelectTrigger className="w-40" aria-label="Airs" data-testid="library-airing">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {Object.entries(LIBRARY_AIRING_LABELS).map(([value, label]) => (
                <SelectItem key={value} value={value}>
                  {label}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </label>
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Sort
          <Select value={state.sort} onValueChange={(v) => update({ sort: v as LibrarySort })}>
            <SelectTrigger className="w-44" aria-label="Sort" data-testid="library-sort">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {(Object.keys(LIBRARY_SORT_LABELS) as LibrarySort[]).map((value) => (
                <SelectItem key={value} value={value}>
                  {LIBRARY_SORT_LABELS[value]}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </label>
      </div>

      {isError && (
        <QueryError subject="the library" error={error} onRetry={() => void refetch()} stale={cards !== undefined} />
      )}

      {isLoading && <LibrarySkeleton />}

      {cards && cards.length === 0 && (
        <p className="text-sm text-muted-foreground" data-testid="library-empty">
          Nothing matches these filters.{' '}
          {state.airing === 'never' ? 'Everything in the library is on air somewhere.' : ''}
        </p>
      )}

      {cards && cards.length > 0 && (
        <div
          // Dimming and disabling the pointer while a page loads is the whole
          // feedback story of this screen: the grid never disappears.
          className={
            isFetching
              ? 'grid grid-cols-2 gap-4 opacity-60 transition-opacity sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6'
              : 'grid grid-cols-2 gap-4 transition-opacity sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6'
          }
          aria-busy={isFetching}
          data-testid="library-grid"
        >
          {cards.map((card) => (
            <LibraryCardTile key={`${card.kind}/${card.group_key}`} card={card} onOpen={() => setOpened(card)} />
          ))}
        </div>
      )}

      {cards && (
        <div className="flex items-center justify-between text-sm text-muted-foreground">
          <span data-testid="library-page-summary">
            {summary ?? `${cards.length} shown`}
            {isFetching && <span className="ml-2 text-xs">updating…</span>}
          </span>
          <div className="flex gap-2">
            <Button
              variant="outline"
              size="sm"
              disabled={state.page <= 1 || isFetching}
              onClick={() => setState((prev) => ({ ...prev, page: Math.max(prev.page - 1, 1) }))}
              data-testid="library-prev"
            >
              Previous
            </Button>
            <Button
              variant="outline"
              size="sm"
              disabled={!hasNextPage(total, state.page, LIBRARY_PAGE_SIZE) || isFetching}
              onClick={() => setState((prev) => ({ ...prev, page: prev.page + 1 }))}
              data-testid="library-next"
            >
              Next
            </Button>
          </div>
        </div>
      )}

      <CardDialog card={opened} onClose={() => setOpened(undefined)} />
    </div>
  )
}

/**
 * One cover, with the facts that fit under it and nowhere else.
 *
 * The listing signs the cover URL, so a plain `<img srcset>` loads it: the browser
 * picks the width its slot needs (see lib/coverImage.ts), loads it lazily and
 * caches it. The server renders that width as WebP and keeps it on disk.
 */
function LibraryCardTile({ card, onOpen }: { card: LibraryCard; onOpen: () => void }) {
  return (
    <button
      type="button"
      onClick={onOpen}
      className="group flex flex-col gap-2 text-left"
      data-testid="library-card"
    >
      <div className="relative aspect-[2/3] w-full overflow-hidden rounded-md border bg-muted">
        {card.cover_url ? (
          <img
            src={coverUrlAt(card.cover_url, 240)}
            srcSet={coverSrcSet(card.cover_url)}
            sizes={COVER_SIZES}
            alt=""
            loading="lazy"
            decoding="async"
            className="h-full w-full object-cover transition-transform group-hover:scale-105"
            data-testid="library-card-cover"
            // A source that lost the picture leaves a broken image instead of the
            // placeholder, unless the failure hides it.
            onError={(e) => {
              e.currentTarget.style.visibility = 'hidden'
            }}
          />
        ) : (
          <div className="flex h-full w-full items-center justify-center text-xs text-muted-foreground">no art</div>
        )}
        <Badge
          variant={card.airings === 0 ? 'secondary' : 'default'}
          className="absolute right-1 top-1 text-[10px]"
          data-testid="library-card-airings"
        >
          {card.airings === 0 ? 'never' : `${card.airings}×`}
        </Badge>
      </div>
      <div className="flex flex-col gap-0.5">
        <span className="line-clamp-2 text-sm font-medium leading-tight" data-testid="library-card-title">
          {card.title}
        </span>
        <span className="text-xs text-muted-foreground" data-testid="library-card-subtitle">
          {cardSubtitle(card, formatDurationMs(card.duration_ms))}
        </span>
      </div>
    </button>
  )
}

/** Placeholder cards while the first answer is on its way. */
function LibrarySkeleton() {
  return (
    <div className="grid grid-cols-2 gap-4 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6" data-testid="library-skeleton">
      {Array.from({ length: 12 }).map((_, i) => (
        <div key={i} className="flex flex-col gap-2">
          <div className="aspect-[2/3] w-full animate-pulse rounded-md bg-muted" />
          <div className="h-3 w-3/4 animate-pulse rounded bg-muted" />
          <div className="h-2 w-1/2 animate-pulse rounded bg-muted" />
        </div>
      ))}
    </div>
  )
}

/**
 * What one card is: a series shows its episodes (with how often each airs, and a
 * link to its coverage page), a film shows its airings.
 */
function CardDialog({ card, onClose }: { card: LibraryCard | undefined; onClose: () => void }) {
  const items = useLibraryCardItems(card)
  const coverage = card ? seriesCoverageRoute(card) : null

  return (
    <Dialog open={!!card} onOpenChange={(open) => !open && onClose()}>
      <DialogContent className="max-w-3xl" data-testid="library-card-dialog">
        <DialogHeader>
          <DialogTitle>{card?.title ?? 'Library'}</DialogTitle>
        </DialogHeader>
        {card && (
          <div className="flex flex-col gap-4">
            <div className="flex flex-wrap items-center gap-3 text-sm text-muted-foreground">
              <span>{card.kind === 'series' ? 'Series' : card.kind === 'movie' ? 'Film' : 'Clip'}</span>
              <span>·</span>
              <span>{cardSubtitle(card, formatDurationMs(card.duration_ms))}</span>
              {card.genres !== '' && (
                <>
                  <span>·</span>
                  <span>{card.genres}</span>
                </>
              )}
              <span>·</span>
              <span data-testid="library-card-dialog-airings">
                {card.airings === 0
                  ? 'Never on air'
                  : `${card.airings} airing(s) on ${card.channels} channel(s)`}
                {card.next_airing_at ? ` · next ${formatDateTime(card.next_airing_at)}` : ''}
              </span>
              {coverage && (
                <Button asChild variant="outline" size="sm">
                  <Link to={coverage} data-testid="library-card-coverage-link">
                    Coverage
                  </Link>
                </Button>
              )}
            </div>

            {items.isLoading && <Loading />}
            {items.isError && (
              <QueryError subject="its items" error={items.error} onRetry={() => void items.refetch()} />
            )}
            {items.data && items.data.length > 0 && (
              <Table label={card.kind === 'series' ? 'Episodes' : 'Items'}>
                <TableHeader>
                  <TableRow>
                    <TableHead>{card.kind === 'series' ? 'Episode' : 'Title'}</TableHead>
                    <TableHead className="text-right">Duration</TableHead>
                    <TableHead className="text-right">Airings</TableHead>
                    <TableHead>Next airing</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {items.data.map((item) => (
                    <TableRow key={item.id} data-testid="library-card-item">
                      <TableCell className="max-w-96 truncate">
                        {card.kind === 'series' && item.episode_number != null && (
                          <span className="mr-2 tabular-nums text-muted-foreground">
                            S{String(item.season_number ?? 0).padStart(2, '0')}E
                            {String(item.episode_number).padStart(2, '0')}
                          </span>
                        )}
                        {item.title}
                      </TableCell>
                      <TableCell className="text-right tabular-nums">{formatDurationMs(item.duration_ms)}</TableCell>
                      <TableCell className="text-right tabular-nums">{item.airings}</TableCell>
                      <TableCell className="text-muted-foreground">
                        {item.next_airing_at ? formatDateTime(item.next_airing_at) : 'Never'}
                      </TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
            )}
          </div>
        )}
      </DialogContent>
    </Dialog>
  )
}
