// What the guide shows for one channel's entries: only programs get a cell,
// plus one "No programming" cell for a stretch of fallback filler too long to
// belong to a programme; preroll, midroll, postroll, tail and fallback entries
// are hidden and the time they occupy is attributed to a neighbouring program,
// so the grid has no false holes. Pure and dependency-free (type imports only);
// the same rules live in client/lib/epg_guide.dart.
//
// Attribution, per hidden entry:
//  - a preroll extends the NEXT program backwards (its displayed start moves
//    earlier);
//  - a postroll, midroll, tail or fallback extends the PREVIOUS program
//    forwards (its displayed end moves later);
//  - with no program on that side, it goes to the other neighbour; with none
//    there either, the entry stays unattributed (see the fallback rule below).
// A neighbour only absorbs an entry that touches it (within `toleranceMs`,
// counting what it already absorbed), so a real gap next to a filler is never
// painted over.
//
// The segments of one split item (program entries sharing a `split_group`,
// with the item's midroll breaks between them) are ONE program: a single cell
// from the first segment's start to the last segment's end, the later segments
// and the breaks between them absorbed by it. The cell's entry is the first
// segment, so title and art come from it.
//
// A tail can last hours, so its attribution is capped: the previous program
// absorbs at most the first `TAIL_ATTRIBUTION_CAP_MS` of a run of tail
// entries, measured from the start of the run. The rest of the tail is
// attributed to no program (not to the next one either) and shows as a cell of
// its own, because the airtime happened and a hole reads as a cut programme.
// A tail with no previous program can only fall to the next program when it
// fits in the cap as a whole.
//
// A fallback is the channel's own filler for airtime it has nothing scheduled
// for. Consecutive fallback clips that touch are ONE run (a 90-minute hole is
// 1,080 ten-second idents), and a neighbour absorbs a run only as a whole, and
// only when the run fits in `FALLBACK_ATTRIBUTION_CAP_MS` (10 minutes): filler
// short enough is the space between two programmes and belongs to the one
// before it. A longer run cannot be attributed to anything — it is the channel
// with nothing on — so it is one cell drawn as `NO_PROGRAMMING_LABEL`, never a
// cell per clip.
import type { EpgEntryKind } from './types.ts'

export const HIDDEN_GUIDE_KINDS: ReadonlySet<EpgEntryKind> = new Set(['preroll', 'midroll', 'postroll', 'tail', 'fallback'])

export function isHiddenGuideKind(kind: EpgEntryKind): boolean {
  return HIDDEN_GUIDE_KINDS.has(kind)
}

interface TimedEntry {
  kind: EpgEntryKind
  start_at: number
  end_at: number
  // Ties the segments of one airing of a split item together (see above).
  split_group?: string | null
}

// One visible cell: the entry plus the span the guide draws for it, which is
// the entry's own span widened by the hidden entries attributed to it. The
// entry's own start_at/end_at stay the real airtime; "on air now" for a cell is
// `displayStart <= now < displayEnd`, so a live filler counts as its program.
export interface GuideCell<T extends TimedEntry> {
  entry: T
  displayStart: number
  displayEnd: number
  absorbed: T[]
  // True for a run of fallback filler no program could take: the cell stands for
  // airtime with nothing scheduled, titled NO_PROGRAMMING_LABEL.
  noProgramming: boolean
}

const DEFAULT_TOLERANCE_MS = 1000

// How much of a tail the previous program absorbs (30 minutes). The client's
// guide and OSD use the same value (`defaultTailAttributionCap`).
export const TAIL_ATTRIBUTION_CAP_MS = 30 * 60 * 1000

// The longest run of fallback filler a program absorbs (10 minutes); past it the
// run is the channel with nothing scheduled. Same value as the client's
// `defaultFallbackAttributionCap`.
export const FALLBACK_ATTRIBUTION_CAP_MS = 10 * 60 * 1000

// What a cell says when the channel had nothing scheduled for the airtime and no
// program it could be attributed to. UI text, English like the rest of the
// interface, and the same string the client uses.
export const NO_PROGRAMMING_LABEL = 'No programming'

export function buildGuideCells<T extends TimedEntry>(
  entries: readonly T[],
  toleranceMs = DEFAULT_TOLERANCE_MS,
  tailCapMs = TAIL_ATTRIBUTION_CAP_MS,
  fallbackCapMs = FALLBACK_ATTRIBUTION_CAP_MS,
): GuideCell<T>[] {
  const sorted = [...entries].sort((a, b) => a.start_at - b.start_at || a.end_at - b.end_at)
  const cells = new Map<T, GuideCell<T>>()
  // The cell of each split group met so far: a later segment of the group joins
  // it instead of getting a cell of its own.
  const groupCell = new Map<string, GuideCell<T>>()
  for (const e of sorted) {
    if (isHiddenGuideKind(e.kind)) continue
    const group = e.kind === 'program' ? e.split_group : undefined
    const existing = group ? groupCell.get(group) : undefined
    if (existing) {
      existing.displayEnd = Math.max(existing.displayEnd, e.end_at)
      existing.absorbed.push(e)
      cells.set(e, existing)
    } else {
      const cell: GuideCell<T> = { entry: e, displayStart: e.start_at, displayEnd: e.end_at, absorbed: [], noProgramming: false }
      cells.set(e, cell)
      if (group) groupCell.set(group, cell)
    }
  }
  const done = new Set<T>()

  // Whether the nearest visible entry before each hidden one is a program: a
  // tail that has one never falls to the next program.
  const hasPreviousProgram = new Map<T, boolean>()
  let lastVisibleIsProgram = false
  for (const e of sorted) {
    if (cells.has(e)) lastVisibleIsProgram = e.kind === 'program'
    else hasPreviousProgram.set(e, lastVisibleIsProgram)
  }
  // Where the run of tail entries absorbed by a program starts.
  const tailStart = new Map<GuideCell<T>, number>()

  // The run of fallback clips each clip belongs to, so the cap is measured on
  // the whole run rather than clip by clip.
  interface FallbackRun {
    start: number
    end: number
    clips: T[]
  }
  const runOf = new Map<T, FallbackRun>()
  const runs: FallbackRun[] = []
  let run: FallbackRun | undefined
  for (const e of sorted) {
    if (e.kind !== 'fallback') {
      run = undefined
      continue
    }
    if (run && e.start_at <= run.end + toleranceMs) {
      run.end = Math.max(run.end, e.end_at)
      run.clips.push(e)
    } else {
      run = { start: e.start_at, end: e.end_at, clips: [e] }
      runs.push(run)
    }
    runOf.set(e, run)
  }
  const shortRun = (e: T) => {
    const r = runOf.get(e)
    return !r || r.end - r.start <= fallbackCapMs
  }

  // Walks the entries toward `dir` ('next' = from the end backwards, so the
  // nearest following visible entry is known) and hands every hidden entry in
  // `pick` to the nearest visible entry on that side when it is a program that
  // touches it.
  const attribute = (pick: (e: T) => boolean, dir: 'next' | 'previous') => {
    const order = dir === 'next' ? [...sorted].reverse() : sorted
    let neighbour: GuideCell<T> | undefined
    for (const e of order) {
      const cell = cells.get(e)
      if (cell) {
        neighbour = e.kind === 'program' ? cell : undefined
        continue
      }
      if (done.has(e) || !pick(e) || !neighbour) continue
      // A fallback run is attributed whole or not at all, and only when it is
      // short enough to read as the space between two programmes.
      if (e.kind === 'fallback' && !shortRun(e)) continue
      if (dir === 'next') {
        if (e.end_at < neighbour.displayStart - toleranceMs) continue
        if (e.kind === 'tail' && (hasPreviousProgram.get(e) || neighbour.entry.start_at - e.start_at > tailCapMs)) continue
        neighbour.displayStart = Math.min(neighbour.displayStart, e.start_at)
        neighbour.absorbed.unshift(e)
      } else {
        if (e.start_at > neighbour.displayEnd + toleranceMs) continue
        let end = e.end_at
        if (e.kind === 'tail') {
          const limit = (tailStart.get(neighbour) ?? e.start_at) + tailCapMs
          if (e.start_at >= limit) continue
          if (!tailStart.has(neighbour)) tailStart.set(neighbour, e.start_at)
          end = Math.min(end, limit)
        }
        neighbour.displayEnd = Math.max(neighbour.displayEnd, end)
        neighbour.absorbed.push(e)
      }
      done.add(e)
    }
  }

  attribute((e) => e.kind === 'preroll', 'next')
  attribute((e) => e.kind !== 'preroll', 'previous')
  attribute((e) => e.kind === 'preroll', 'previous')
  attribute((e) => e.kind !== 'preroll', 'next')

  // Whatever part of a tail no program carried still aired: past the cap the
  // tail is a cell of its own, so a row reads as the program and then what
  // followed it, with nothing missing.
  for (const e of sorted) {
    if (e.kind !== 'tail' || cells.has(e)) continue
    let owner: GuideCell<T> | undefined
    for (const c of cells.values()) {
      if (c.absorbed.includes(e)) {
        owner = c
        break
      }
    }
    if (!owner) {
      cells.set(e, { entry: e, displayStart: e.start_at, displayEnd: e.end_at, absorbed: [], noProgramming: false })
      continue
    }
    if (e.end_at <= owner.displayEnd) continue
    cells.set(e, {
      entry: e,
      displayStart: owner.displayEnd,
      displayEnd: e.end_at,
      absorbed: [],
      noProgramming: false,
    })
  }

  // A run of fallback clips no program could take is airtime with nothing
  // scheduled: ONE cell across the whole run, titled "No programming". Listing
  // its clips one by one is what put 1,080 cells of a ten-second ident in a
  // 90-minute hole.
  for (const r of runs) {
    if (r.clips.some((c) => done.has(c) || cells.has(c))) continue
    const first = r.clips[0]
    const cell: GuideCell<T> = {
      entry: first,
      displayStart: r.start,
      displayEnd: r.end,
      absorbed: r.clips.slice(1),
      noProgramming: true,
    }
    for (const c of r.clips) cells.set(c, cell)
  }

  // A merged cell is reached through each of its segments; it is listed once,
  // at its first. Its absorbed entries (segments and breaks) read in time order.
  return sorted.flatMap((e) => {
    const cell = cells.get(e)
    if (!cell || cell.entry !== e) return []
    cell.absorbed.sort((a, b) => a.start_at - b.start_at)
    return [cell]
  })
}

// The cells for "show filler": every entry, each drawn at its own real span.
export function allEntriesAsCells<T extends TimedEntry>(entries: readonly T[]): GuideCell<T>[] {
  return [...entries]
    .sort((a, b) => a.start_at - b.start_at || a.end_at - b.end_at)
    .map((e) => ({ entry: e, displayStart: e.start_at, displayEnd: e.end_at, absorbed: [], noProgramming: false }))
}
