import { cn } from '@/lib/utils'

// The wordmark is the art from the sign-off screen (brand/logo-playheadtv.png):
// a CRT that spells PLAY HEAD, with the channel number written by hand.
//
// It is not shipped as one file. `npm run build` runs scripts/brand-images.mjs,
// which writes the sizes the UI actually uses into public/brand/ — a 40 px slot
// on a 2x screen asks for 96 px, not the 605 px master. The files are palette
// PNGs because this art is two colours: measured against WebP at the same size,
// the palette PNG is half the bytes and exact (192 px: 5.7 KB against 12.3 KB).
const BRAND_BASE = `${import.meta.env.BASE_URL}brand/`

/** Widths emitted by scripts/brand-images.mjs, ascending. */
export const WORDMARK_WIDTHS = [48, 96, 192, 384, 605] as const

/** The master's aspect ratio, so the slot reserves its space before the bytes land. */
const INTRINSIC = { width: 605, height: 569 }

function wordmarkSrcSet(): string {
  return WORDMARK_WIDTHS.map((w) => `${BRAND_BASE}logo-${w}.png ${w}w`).join(', ')
}

type BrandMarkProps = {
  className?: string
  /** The CSS width the mark occupies, so the browser picks the smallest file. */
  sizes: string
  /** Above the fold: load it now instead of waiting for the scroll position. */
  priority?: boolean
}

/** The mark alone, for the sidebar and the sign-in screen. */
export function BrandMark({ className, sizes, priority }: BrandMarkProps) {
  return (
    <img
      src={`${BRAND_BASE}logo-192.png`}
      srcSet={wordmarkSrcSet()}
      sizes={sizes}
      width={INTRINSIC.width}
      height={INTRINSIC.height}
      alt=""
      aria-hidden="true"
      decoding="async"
      loading={priority ? 'eager' : 'lazy'}
      fetchPriority={priority ? 'high' : 'auto'}
      className={cn('crt-glow h-auto w-auto select-none', className)}
      draggable={false}
      data-testid="brand-mark"
    />
  )
}

/**
 * The mark plus the name, for the sidebar header. The text stays in the
 * accessible tree — the art says "PLAY HEAD tv" but a screen reader gets the
 * product's written name, and the picture is decoration.
 */
export function BrandLockup({ className, compact }: { className?: string; compact?: boolean }) {
  const markHeight = compact ? 'h-8' : 'h-10'
  // The mark is 605x569, so its width is ~1.06x its height; a sizes hint that is
  // close to that keeps the browser from picking a file twice the slot.
  const sizes = compact ? '34px' : '43px'
  return (
    <span className={cn('flex items-center gap-2', className)}>
      <BrandMark className={markHeight} sizes={sizes} priority />
      <span className="flex flex-col leading-none">
        <span className="text-sm font-semibold tracking-tight">Playhead TV</span>
        <span className="mt-0.5 text-[10px] font-medium uppercase tracking-[0.18em] text-muted-foreground">
          Admin
        </span>
      </span>
    </span>
  )
}
