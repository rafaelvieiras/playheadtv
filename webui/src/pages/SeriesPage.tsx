import { useMemo, useState } from 'react'
import { Link } from 'react-router-dom'

import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table'
import { Loading, QueryError } from '@/components/QueryError'
import {
  AIRING_LABELS,
  EMPTY_LISTING,
  LISTING_SORT_LABELS,
  coverageShare,
  hasNextPage,
  pageSummary,
  type AiringFilter,
  type ListingSort,
  type ListingState,
} from '@/lib/listing'
import { useSeriesListing } from '@/lib/catalogListing'
import { formatDateTime } from '@/lib/format'
import { formatDurationMs } from '@/lib/filler'

/**
 * The series view (issue #142): one row per series, with the number that matters
 * — how many of its episodes the guide actually shows. A series with 200 episodes
 * that airs 6 in the window is covered; one with 8 episodes and none airing is
 * not scheduled at all, and that is the difference this page exists to show.
 */
export function SeriesPage() {
  const [state, setState] = useState<ListingState>(EMPTY_LISTING)
  const { data, isLoading, isError, error, refetch, isFetching } = useSeriesListing(state)

  const series = data?.items
  const total = data?.total ?? null
  const summary = useMemo(() => pageSummary(total, state.page), [total, state.page])
  const update = (patch: Partial<ListingState>) => setState((prev) => ({ ...prev, ...patch, page: 1 }))

  return (
    <div className="flex flex-col gap-6">
      <div className="flex items-start justify-between gap-4">
        <div>
          <h1 className="text-xl font-semibold">Series</h1>
          <p className="text-sm text-muted-foreground">
            Every series the sources hold, and how much of it the guide shows. A series that never airs is either not in
            any block or is squeezed out of it.
          </p>
        </div>
        <Button asChild variant="outline" size="sm">
          <Link to="/catalog" data-testid="series-to-catalog">
            Catalogue view
          </Link>
        </Button>
      </div>

      <div className="flex flex-wrap items-end gap-3">
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Search
          <Input
            className="w-64"
            placeholder="Series title"
            value={state.q}
            data-testid="series-search"
            onChange={(e) => update({ q: e.target.value })}
          />
        </label>
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Genre
          <Input
            className="w-40"
            placeholder="e.g. Comedy"
            value={state.genre}
            data-testid="series-genre"
            onChange={(e) => update({ genre: e.target.value })}
          />
        </label>
        <label className="flex flex-col gap-1 text-xs text-muted-foreground">
          Airing
          <Select value={state.airing} onValueChange={(v) => update({ airing: v as AiringFilter })}>
            <SelectTrigger className="w-48" aria-label="Airing" data-testid="series-airing">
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
            <SelectTrigger className="w-44" aria-label="Sort" data-testid="series-sort">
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
      </div>

      {isLoading && <Loading />}
      {isError && (
        <QueryError subject="the series" error={error} onRetry={() => void refetch()} stale={series !== undefined} />
      )}

      {series && (
        <>
          <Table label="Series">
            <TableHeader>
              <TableRow>
                <TableHead>Series</TableHead>
                <TableHead className="text-right">Episodes</TableHead>
                <TableHead className="text-right">Airing</TableHead>
                <TableHead className="text-right">Airings</TableHead>
                <TableHead className="text-right">Channels</TableHead>
                <TableHead>Next airing</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {series.length === 0 && (
                <TableRow>
                  <TableCell colSpan={6} className="text-center text-muted-foreground" data-testid="series-empty">
                    Nothing matches these filters. {state.airing === 'never' ? 'Every series airs.' : ''}
                  </TableCell>
                </TableRow>
              )}
              {series.map((s) => {
                const share = coverageShare(s)
                return (
                  <TableRow key={`${s.media_source_id}\u0000${s.series_external_id ?? s.series_title}`} data-testid="series-row">
                    <TableCell className="max-w-96">
                      {(
                        // The coverage page is the answer to "why does this
                        // series look like this": how much of it airs, where,
                        // and when the rotation will have gone round. A source
                        // that keys series by title has no external id, and the
                        // page takes the title instead.
                        <Link
                          to={
                            s.series_external_id
                              ? `/series/${encodeURIComponent(s.media_source_id)}/${encodeURIComponent(s.series_external_id)}`
                              : `/series/${encodeURIComponent(s.media_source_id)}/-?title=${encodeURIComponent(s.series_title)}`
                          }
                          className="truncate hover:underline"
                          data-testid="series-title"
                        >
                          {s.series_title}
                        </Link>
                      )}
                      <div className="text-xs text-muted-foreground">
                        {formatDurationMs(s.total_duration_ms)} of episodes
                        {s.series_external_id && <span> · {s.series_external_id}</span>}
                      </div>
                    </TableCell>
                    <TableCell className="text-right tabular-nums" data-testid="series-episodes">
                      {s.episode_count}
                    </TableCell>
                    <TableCell className="text-right tabular-nums" data-testid="series-episodes-airing">
                      {s.episodes_airing}
                      <span className="text-muted-foreground">{share === null ? '' : ` (${share}%)`}</span>
                    </TableCell>
                    <TableCell className="text-right tabular-nums">{s.airings}</TableCell>
                    <TableCell className="text-right tabular-nums" data-testid="series-channels">
                      {s.channels}
                    </TableCell>
                    <TableCell className="text-muted-foreground" data-testid="series-next">
                      {s.next_airing_at ? formatDateTime(s.next_airing_at) : 'Never'}
                    </TableCell>
                  </TableRow>
                )
              })}
            </TableBody>
          </Table>

          <div className="flex items-center justify-between text-sm text-muted-foreground">
            <span data-testid="series-page-summary">{summary ?? `${series.length} shown`}</span>
            <div className="flex gap-2">
              <Button
                variant="outline"
                size="sm"
                disabled={state.page <= 1 || isFetching}
                onClick={() => setState((prev) => ({ ...prev, page: Math.max(prev.page - 1, 1) }))}
                data-testid="series-prev"
              >
                Previous
              </Button>
              <Button
                variant="outline"
                size="sm"
                disabled={!hasNextPage(total, state.page) || isFetching}
                onClick={() => setState((prev) => ({ ...prev, page: prev.page + 1 }))}
                data-testid="series-next"
              >
                Next
              </Button>
            </div>
          </div>
        </>
      )}
    </div>
  )
}
