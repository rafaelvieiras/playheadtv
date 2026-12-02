import { useMemo, useState } from 'react'
import { Link, useSearchParams } from 'react-router-dom'

import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table'
import { Loading, QueryError } from '@/components/QueryError'
import { Dialog, DialogContent, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import {
  AIRING_LABELS,
  CATALOG_KIND_LABELS,
  EMPTY_LISTING,
  LISTING_SORT_LABELS,
  hasNextPage,
  pageSummary,
  type AiringFilter,
  type ListingSort,
  type ListingState,
} from '@/lib/listing'
import { useCatalogItem, useCatalogItemAirings, useCatalogItems } from '@/lib/catalogListing'
import { formatDateTime } from '@/lib/format'
import { formatDurationMs } from '@/lib/filler'
import type { CatalogItem } from '@/lib/types'

/**
 * The catalogue screen (issue #142): what the sources hold, and what of it
 * reaches the guide. Before this the operator could not answer either question
 * from the application — the item list had no screen, and nothing said whether an
 * item airs.
 *
 * Filtering by "never airs" is the expensive question, and it is answered by the
 * server in one pass over the materialised window (not one lookup per item), so
 * the page stays a plain read.
 */
export function CatalogPage() {
  // The series view links here with the series id, so the initial state comes
  // from the URL rather than being reset to the whole catalogue.
  const [params] = useSearchParams()
  const [state, setState] = useState<ListingState>(() => ({
    ...EMPTY_LISTING,
    seriesExternalId: params.get('series_external_id') ?? '',
  }))
  const { data, isLoading, isError, error, refetch, isFetching } = useCatalogItems(state)
  const [opened, setOpened] = useState<string | undefined>(undefined)

  const items = data?.items
  const total = data?.total ?? null
  const summary = useMemo(() => pageSummary(total, state.page), [total, state.page])
  const update = (patch: Partial<ListingState>) => setState((prev) => ({ ...prev, ...patch, page: 1 }))

  return (
    <div className="flex flex-col gap-6">
      <div className="flex items-start justify-between gap-4">
        <div>
          <h1 className="text-xl font-semibold">Catalogue</h1>
          <p className="text-sm text-muted-foreground">
            Everything the media sources hold, with how often each item airs in the materialised guide. Filter by “Never
            airs” to find what nothing is using.
          </p>
        </div>
        <Button asChild variant="outline" size="sm">
          <Link to="/series" data-testid="catalog-to-series">
            Series view
          </Link>
        </Button>
      </div>

      <div className="flex flex-wrap items-end gap-3">
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Search
          <Input
            className="w-64"
            placeholder="Title or series"
            value={state.q}
            data-testid="catalog-search"
            onChange={(e) => update({ q: e.target.value })}
          />
        </label>
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Kind
          <Select value={state.kind === '' ? 'all' : state.kind} onValueChange={(v) => update({ kind: v === 'all' ? '' : v })}>
            <SelectTrigger className="w-40" aria-label="Kind" data-testid="catalog-kind">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="all">Everything</SelectItem>
              {Object.entries(CATALOG_KIND_LABELS).map(([value, label]) => (
                <SelectItem key={value} value={value}>
                  {label}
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
            data-testid="catalog-genre"
            onChange={(e) => update({ genre: e.target.value })}
          />
        </label>
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Airing
          <Select value={state.airing} onValueChange={(v) => update({ airing: v as AiringFilter })}>
            <SelectTrigger className="w-48" aria-label="Airing" data-testid="catalog-airing">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {(Object.keys(AIRING_LABELS) as AiringFilter[]).map((value) => (
                <SelectItem key={value} value={value}>
                  {AIRING_LABELS[value]}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </label>
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Sort
          <Select value={state.sort} onValueChange={(v) => update({ sort: v as ListingSort })}>
            <SelectTrigger className="w-44" aria-label="Sort" data-testid="catalog-sort">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {(Object.keys(LISTING_SORT_LABELS) as ListingSort[]).map((value) => (
                <SelectItem key={value} value={value}>
                  {LISTING_SORT_LABELS[value]}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </label>
        {state.seriesExternalId !== '' && (
          <Button variant="outline" size="sm" onClick={() => update({ seriesExternalId: '' })} data-testid="catalog-clear-series">
            Series: {state.seriesExternalId} ✕
          </Button>
        )}
      </div>

      {isLoading && <Loading />}
      {isError && (
        <QueryError subject="the catalogue" error={error} onRetry={() => void refetch()} stale={items !== undefined} />
      )}

      {items && (
        <>
          <Table label="Catalogue items">
            <TableHeader>
              <TableRow>
                <TableHead>Title</TableHead>
                <TableHead>Kind</TableHead>
                <TableHead className="text-right">Duration</TableHead>
                <TableHead>Genres</TableHead>
                <TableHead className="text-right">Airings</TableHead>
                <TableHead>Next airing</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {items.length === 0 && (
                <TableRow>
                  <TableCell colSpan={6} className="text-center text-muted-foreground" data-testid="catalog-empty">
                    Nothing matches these filters. {state.airing === 'never' ? 'Everything in the catalogue airs.' : ''}
                  </TableCell>
                </TableRow>
              )}
              {items.map((item) => (
                <TableRow key={item.id} data-testid="catalog-row">
                  <TableCell className="max-w-96">
                    <button
                      type="button"
                      className="truncate text-left hover:underline"
                      onClick={() => setOpened(item.id)}
                      data-testid="catalog-item-title"
                    >
                      {item.title}
                    </button>
                    {item.series_title && (
                      <div className="text-xs text-muted-foreground" data-testid="catalog-item-series">
                        {item.series_external_id ? (
                          <button
                            type="button"
                            className="hover:underline"
                            onClick={() => update({ seriesExternalId: item.series_external_id ?? '' })}
                          >
                            {item.series_title}
                          </button>
                        ) : (
                          item.series_title
                        )}
                      </div>
                    )}
                  </TableCell>
                  <TableCell className="text-muted-foreground">{item.kind}</TableCell>
                  <TableCell className="text-right tabular-nums">{formatDurationMs(item.duration_ms)}</TableCell>
                  <TableCell className="max-w-64 truncate text-muted-foreground">{item.genres || '—'}</TableCell>
                  <TableCell className="text-right tabular-nums" data-testid="catalog-item-airings">
                    {item.airings ?? 0}
                  </TableCell>
                  <TableCell className="text-muted-foreground" data-testid="catalog-item-next">
                    {item.next_airing_at ? formatDateTime(item.next_airing_at) : 'Never'}
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>

          <div className="flex items-center justify-between text-sm text-muted-foreground">
            <span data-testid="catalog-page-summary">{summary ?? `${items.length} shown`}</span>
            <div className="flex gap-2">
              <Button
                variant="outline"
                size="sm"
                disabled={state.page <= 1 || isFetching}
                onClick={() => setState((prev) => ({ ...prev, page: Math.max(prev.page - 1, 1) }))}
                data-testid="catalog-prev"
              >
                Previous
              </Button>
              <Button
                variant="outline"
                size="sm"
                disabled={!hasNextPage(total, state.page) || isFetching}
                onClick={() => setState((prev) => ({ ...prev, page: prev.page + 1 }))}
                data-testid="catalog-next"
              >
                Next
              </Button>
            </div>
          </div>
        </>
      )}

      <CatalogItemDetail id={opened} onClose={() => setOpened(undefined)} />
    </div>
  )
}

/**
 * What one item is, read-only: the listing rows open this because the fields that
 * explain an item (cast, overview, source ids) would not fit in a row and nothing
 * else in the app showed them.
 */
export function CatalogItemDetail({ id, onClose }: { id: string | undefined; onClose: () => void }) {
  const { data: item, isLoading, isError, error, refetch } = useCatalogItem(id)
  return (
    <Dialog open={!!id} onOpenChange={(open) => !open && onClose()}>
      <DialogContent className="max-w-2xl" data-testid="catalog-item-dialog">
        <DialogHeader>
          <DialogTitle>{item?.title ?? 'Catalogue item'}</DialogTitle>
        </DialogHeader>
        {isLoading && <Loading />}
        {isError && <QueryError subject="the item" error={error} onRetry={() => void refetch()} />}
        {item && (
          <>
            <CatalogItemFacts item={item} />
            <CatalogItemAirings id={item.id} />
          </>
        )}
      </DialogContent>
    </Dialog>
  )
}

function CatalogItemFacts({ item }: { item: CatalogItem }) {
  const facts: [string, string][] = [
    ['Kind', item.kind],
    ['Duration', formatDurationMs(item.duration_ms)],
    ['Series', item.series_title ?? '—'],
    ['Season / episode', item.season_number != null ? `${item.season_number} / ${item.episode_number ?? '—'}` : '—'],
    ['Genres', item.genres || '—'],
    ['Year', item.production_year ? String(item.production_year) : '—'],
    ['Added', item.date_added ? formatDateTime(item.date_added) : '—'],
    ['External id', item.external_id],
    ['Media source', item.media_source_id],
    ['Cast', item.cast && item.cast.length > 0 ? item.cast.map((c) => c.name).join(', ') : '—'],
    ['Directors', item.directors && item.directors.length > 0 ? item.directors.map((d) => d.name).join(', ') : '—'],
  ]
  return (
    <div className="flex flex-col gap-3">
      {item.overview && <p className="text-sm text-muted-foreground">{item.overview}</p>}
      <dl className="grid grid-cols-[10rem_1fr] gap-x-4 gap-y-1 text-sm">
        {facts.map(([label, value]) => (
          <div key={label} className="contents">
            <dt className="text-muted-foreground">{label}</dt>
            <dd className="break-words">{value}</dd>
          </div>
        ))}
      </dl>
    </div>
  )
}

/**
 * Every airing of the item in the guide, and the digest summary above it: an
 * item that never airs says so here, with the count, instead of leaving the
 * operator to guess from an empty table (issue #142, phase 2).
 */
function CatalogItemAirings({ id }: { id: string }) {
  const { data, isLoading, isError, error, refetch } = useCatalogItemAirings(id)
  if (isLoading) return <Loading />
  if (isError) return <QueryError subject="its airings" error={error} onRetry={() => void refetch()} />
  if (!data) return null
  return (
    <div className="flex flex-col gap-2" data-testid="catalog-item-airings">
      <div className="text-sm">
        <span className="font-medium">{data.summary.airings}</span> airing(s) in the window on{' '}
        <span className="font-medium">{data.summary.channels}</span> channel(s)
        {data.summary.next_airing_at ? (
          <span className="text-muted-foreground"> · next {formatDateTime(data.summary.next_airing_at)}</span>
        ) : (
          <span className="text-muted-foreground"> · nothing scheduled from now on</span>
        )}
        {data.total > data.airings.length && (
          <span className="text-muted-foreground"> · showing the first {data.airings.length}</span>
        )}
      </div>
      {data.summary.airings === 0 ? (
        <p className="text-sm text-muted-foreground">Nothing in any block, filler pool or criteria item airs it.</p>
      ) : (
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>When</TableHead>
              <TableHead>Channel</TableHead>
              <TableHead>Kind</TableHead>
              <TableHead>From</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {data.airings.map((a) => (
              <TableRow key={a.id} data-testid="catalog-item-airing">
                <TableCell className="whitespace-nowrap">{formatDateTime(a.start_at)}</TableCell>
                <TableCell className="whitespace-nowrap">{a.channel.name}</TableCell>
                <TableCell>{a.kind}</TableCell>
                <TableCell className="max-w-48 truncate text-muted-foreground">
                  {a.block_name ?? (a.schedule_item_id ? 'schedule item' : '—')}
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      )}
    </div>
  )
}
