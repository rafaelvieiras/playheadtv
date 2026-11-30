import { useState } from 'react'

import { Input } from '@/components/ui/input'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { SERIES_AMOUNT_LABELS, type SeriesAmount, type SeriesAmountMode } from '@/lib/types'

// The daypart a duration amount starts from when it is picked: half an hour is
// the slot a fixed grid is normally built on.
const DEFAULT_MINUTES = 30
// Mirrors domain.AmountMinutesMax: a day is the longest budget an item can own.
const MAX_MINUTES = 1440

// How much of a series one visit of the block rotation airs: a mode selector
// plus a number for the modes that need one ("Number of episodes", or "Minutes
// per visit" for a time budget). Controlled by `value`; every valid change is
// reported through `onChange`. The number is committed on blur/Enter, the mode
// on selection.
export function SeriesAmountControl({
  value,
  onChange,
  disabled,
  testIdPrefix,
}: {
  value: SeriesAmount
  onChange: (amount: SeriesAmount) => void
  disabled?: boolean
  testIdPrefix: string
}) {
  const current =
    value.mode === 'count' ? String(value.count ?? 1) : value.mode === 'duration' ? String(value.minutes ?? DEFAULT_MINUTES) : '1'
  const [draft, setDraft] = useState(current)
  const [error, setError] = useState<string | null>(null)

  function changeMode(mode: SeriesAmountMode) {
    setError(null)
    if (mode === 'count') onChange({ mode, count: parsedCount(draft) ?? 1 })
    else if (mode === 'duration') {
      const minutes = clampMinutes(parsedMinutes(draft))
      setDraft(String(minutes))
      onChange({ mode, minutes })
    } else onChange({ mode })
  }

  function commitNumber() {
    if (draft === current) return
    if (value.mode === 'count') {
      const n = parsedCount(draft)
      if (n === null) {
        setError('Enter a whole number, 1 or more.')
        return
      }
      setError(null)
      onChange({ mode: 'count', count: n })
      return
    }
    if (value.mode === 'duration') {
      const n = parsedMinutes(draft)
      if (n === null) {
        setError('Enter a whole number of minutes, 1 to 1440.')
        return
      }
      setError(null)
      const minutes = clampMinutes(n)
      setDraft(String(minutes))
      onChange({ mode: 'duration', minutes })
    }
  }

  return (
    <div className="flex flex-col gap-1">
      <div className="flex flex-col gap-2 sm:flex-row">
        <Select value={value.mode} onValueChange={(v) => changeMode(v as SeriesAmountMode)} disabled={disabled}>
          <SelectTrigger className="w-52" aria-label="Amount per visit" data-testid={`${testIdPrefix}-amount-mode`}>
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            {(Object.keys(SERIES_AMOUNT_LABELS) as SeriesAmountMode[]).map((m) => (
              <SelectItem key={m} value={m}>
                {SERIES_AMOUNT_LABELS[m]}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
        {value.mode === 'count' && (
          <Input
            type="number"
            min={1}
            step={1}
            className="w-24"
            aria-label="Number of episodes"
            data-testid={`${testIdPrefix}-amount-count`}
            value={draft}
            disabled={disabled}
            onChange={(e) => setDraft(e.target.value)}
            onBlur={commitNumber}
            onKeyDown={(e) => {
              if (e.key === 'Enter') commitNumber()
            }}
          />
        )}
        {value.mode === 'duration' && (
          <Input
            type="number"
            min={1}
            max={MAX_MINUTES}
            step={1}
            className="w-24"
            aria-label="Minutes per visit"
            data-testid={`${testIdPrefix}-amount-minutes`}
            value={draft}
            disabled={disabled}
            onChange={(e) => setDraft(e.target.value)}
            onBlur={commitNumber}
            onKeyDown={(e) => {
              if (e.key === 'Enter') commitNumber()
            }}
          />
        )}
      </div>
      {value.mode === 'duration' && (
        <span className="text-xs text-muted-foreground">
          The visit ends on its own boundary and the block&apos;s tail closes what the episodes leave, so the next item
          starts exactly there. An episode only starts if it fits; the first one of a visit always airs whole.
        </span>
      )}
      {error && <span className="text-xs text-destructive">{error}</span>}
    </div>
  )
}

// A positive integer, or null for anything else (empty, 0, fractions, text).
function parsedCount(text: string): number | null {
  const n = Number(text)
  return text.trim() !== '' && Number.isInteger(n) && n >= 1 ? n : null
}

// A whole number of minutes in range, or null for anything else.
function parsedMinutes(text: string): number | null {
  const n = parsedCount(text)
  return n !== null && n <= MAX_MINUTES ? n : null
}

function clampMinutes(n: number | null): number {
  if (n === null) return DEFAULT_MINUTES
  return Math.min(MAX_MINUTES, Math.max(1, n))
}
