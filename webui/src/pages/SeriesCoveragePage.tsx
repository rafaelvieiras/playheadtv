import { useParams, useSearchParams } from 'react-router-dom'
import { Link } from 'react-router-dom'

import { Button } from '@/components/ui/button'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table'
import { Loading, QueryError } from '@/components/QueryError'
import { useSeriesCoverage } from '@/lib/catalogListing'
import { formatDateTime } from '@/lib/format'
import { formatDurationMs } from '@/lib/filler'

/**
 * How much of one series the guide shows, and when it will have shown all of it
 * (issue #142, phase 2).
 *
 * The number that matters is `shown_by`: the instant the rotation returns to the
 * first episode. It is read off the grid when a later cycle is already
 * materialised ("grid") and extrapolated from the pace of the cycle in progress
 * otherwise ("estimated"), and the page says which — a date that pretends to be
 * a fact when it is a projection is worse than no date.
 */
export function SeriesCoveragePage() {
  const { mediaSourceID = '', externalID = '' } = useParams()
  const [params] = useSearchParams()
  const title = params.get('title') ?? ''
  const { data, isLoading, isError, error, refetch } = useSeriesCoverage(
    mediaSourceID,
    externalID === '-' ? '' : externalID,
    title,
  )

  return (
    <div className="flex flex-col gap-6">
      <div className="flex items-start justify-between gap-4">
        <div>
          <h1 className="text-xl font-semibold">{data?.series_title ?? 'Series coverage'}</h1>
          <p className="text-sm text-muted-foreground">
            How much of this series the materialised guide shows, which authoring puts it there, and when the rotation
            will have gone round.
          </p>
        </div>
        <Button asChild variant="outline" size="sm">
          <Link to="/series" data-testid="coverage-to-series">
            All series
          </Link>
        </Button>
      </div>

      {isLoading && <Loading />}
      {isError && <QueryError subject="the series coverage" error={error} onRetry={() => void refetch()} />}

      {data && (
        <>
          <dl className="grid grid-cols-[12rem_1fr] gap-x-4 gap-y-1 text-sm">
            <Fact label="Identity" value={data.matched_by === 'title' ? 'matched by title' : 'media source + external id'} />
            <Fact label="External id" value={data.series_external_id ?? '—'} />
            <Fact label="Episodes" value={`${data.episode_count} (${formatDurationMs(data.total_duration_ms)})`} />
            <Fact
              label="Shown in the window"
              value={`${data.episodes_airing} of ${data.episode_count} (${Math.round(data.share_shown * 100)}%), ${data.airings} airings on ${data.channels} channel(s)`}
            />
            <Fact label="Next airing" value={data.next_airing_at ? formatDateTime(data.next_airing_at) : 'Never'} />
            <Fact
              label="All episodes by"
              value={
                data.shown_by
                  ? `${formatDateTime(data.shown_by)} (${SHOWN_BY_LABELS[data.shown_by_source] ?? data.shown_by_source})`
                  : NO_SHOWN_BY_LABELS[data.shown_by_source] ?? 'Unknown'
              }
            />
          </dl>

          <section className="flex flex-col gap-2">
            <h2 className="text-sm font-semibold">Occurrences</h2>
            {data.occurrences.length === 0 ? (
              <p className="text-sm text-muted-foreground" data-testid="coverage-no-occurrence">
                No block item names this series, so the guide never reaches it. Nothing about its rotation can be
                measured until it is programmed.
              </p>
            ) : (
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>Channel</TableHead>
                    <TableHead>Block</TableHead>
                    <TableHead className="text-right">Per visit</TableHead>
                    <TableHead className="text-right">Rotation</TableHead>
                    <TableHead className="text-right">Cycle</TableHead>
                    <TableHead>Last airing</TableHead>
                    <TableHead>All episodes by</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {data.occurrences.map((o) => (
                    <TableRow key={`${o.channel_id}-${o.block_item_id}`} data-testid="coverage-occurrence">
                      <TableCell>{o.channel_name}</TableCell>
                      <TableCell className="max-w-64 truncate">{o.block_name ?? '—'}</TableCell>
                      <TableCell className="text-right tabular-nums">
                        {o.amount_mode === 'count' ? `${o.amount_count} episode(s)` : o.amount_mode}
                      </TableCell>
                      <TableCell className="text-right tabular-nums">
                        {o.episodes_in_cycle} / {o.rotation_size}
                      </TableCell>
                      <TableCell className="text-right tabular-nums">{o.cycle}</TableCell>
                      <TableCell className="text-muted-foreground">{formatDateTime(o.last_airing_at)}</TableCell>
                      <TableCell className="text-muted-foreground" data-testid="coverage-occurrence-shown-by">
                        {o.shown_by
                          ? `${formatDateTime(o.shown_by)} (${SHOWN_BY_LABELS[o.shown_by_source] ?? o.shown_by_source})`
                          : NO_SHOWN_BY_LABELS[o.shown_by_source] ?? 'Unknown'}
                      </TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
            )}
          </section>

          {data.episodes && data.episodes.length > 0 && (
            <section className="flex flex-col gap-2">
              <h2 className="text-sm font-semibold">Episodes</h2>
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>Episode</TableHead>
                    <TableHead className="text-right">Duration</TableHead>
                    <TableHead className="text-right">Airings</TableHead>
                    <TableHead>Next airing</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {data.episodes.map((e) => (
                    <TableRow key={e.id} data-testid="coverage-episode">
                      <TableCell className="max-w-96 truncate">{e.title}</TableCell>
                      <TableCell className="text-right tabular-nums">{formatDurationMs(e.duration_ms)}</TableCell>
                      <TableCell className="text-right tabular-nums">{e.airings}</TableCell>
                      <TableCell className="text-muted-foreground">
                        {e.next_airing_at ? formatDateTime(e.next_airing_at) : 'Never'}
                      </TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
            </section>
          )}
        </>
      )}
    </div>
  )
}

const SHOWN_BY_LABELS: Record<string, string> = {
  grid: 'read off the guide',
  estimated: 'estimate from the cycle in progress',
}

const NO_SHOWN_BY_LABELS: Record<string, string> = {
  undetermined: 'Not measurable yet: the window holds no full slot of this rotation',
  unscheduled: 'Never scheduled',
}

function Fact({ label, value }: { label: string; value: string }) {
  return (
    <div className="contents">
      <dt className="text-muted-foreground">{label}</dt>
      <dd>{value}</dd>
    </div>
  )
}
