// Cover art for the library grid.
//
// The listing hands back a cover URL that already carries a signature (the API
// signs it, see internal/api/imagesig.go), so a plain `<img>` can load it without
// a session. That is what makes a real `srcset` possible: the browser picks the
// width it needs, loads it lazily and keeps it in its own cache, instead of the
// page fetching each poster in JavaScript and holding a blob per tile.
//
// The server never enlarges art: asking for a width at or above the source's own
// returns the source size, re-encoded to WebP.

/** Widths the grid asks for. Each is one WebP the server keeps on disk. */
export const COVER_WIDTHS = [160, 240, 320, 480] as const

/**
 * The same cover URL at another width. Only `w` is added; the signature covers
 * the path, not the query, so it stays valid for every width.
 */
export function coverUrlAt(url: string, width: number): string {
  const [path, query = ''] = url.split('?')
  const params = new URLSearchParams(query)
  params.set('w', String(width))
  return `${path}?${params.toString()}`
}

/** The `srcset` for a cover, one candidate per width the server renders. */
export function coverSrcSet(url: string, widths: readonly number[] = COVER_WIDTHS): string {
  return widths.map((width) => `${coverUrlAt(url, width)} ${width}w`).join(', ')
}

/**
 * `sizes` for the grid: two columns on a phone up to six inside the 1024 px
 * content column, measured from the grid's own breakpoints and gap.
 */
export const COVER_SIZES =
  '(min-width: 1280px) 149px, (min-width: 1024px) 182px, (min-width: 768px) 168px, (min-width: 640px) 187px, 45vw'
