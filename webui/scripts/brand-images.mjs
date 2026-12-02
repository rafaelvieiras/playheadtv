#!/usr/bin/env node
// Build-time image pipeline for the brand assets.
//
// The wordmark is served at four sizes (32 px in the mobile header, 40 px in the
// sidebar, 160 px on the sign-in screen, and the tab/PWA icons), on screens from
// 1x to 3x. Shipping one 605 px PNG made every one of those containers download
// the same 15 KB and let the browser shrink it. This runs from `prebuild`, so
// `npm run build` — and therefore the Docker build — always emits the variants
// from brand/logo-playheadtv.png, and nothing is resized at request time.
//
// Output goes to public/brand/ and is committed: a checkout without Node (a bare
// `go build` or `go test`) still has the files it needs, because they are already
// there.
import { mkdir, readdir, rm, stat, writeFile } from 'node:fs/promises'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

import sharp from 'sharp'

const here = path.dirname(fileURLToPath(import.meta.url))
const root = path.resolve(here, '..')
const source = path.join(root, 'brand', 'logo-playheadtv.png')
const out = path.join(root, 'public', 'brand')

// Widths the UI actually asks for, ending at the master's own 605 px: the
// largest covers a 160 px slot on a 3x screen with room to spare, and going
// past the source would only resample it.
const WORDMARK_WIDTHS = [48, 96, 192, 384, 605]
// The app icons are square plates, not the wordmark: a launcher crops to a
// circle or a squircle and the wordmark's antennas reach both corners.
const ICON_SIZES = [64, 192, 512]
const INK = '#050b14'

const kb = (bytes) => `${(bytes / 1024).toFixed(1)} KB`

async function emitWordmark() {
  const meta = await sharp(source).metadata()
  const buf = await sharp(source).png().toBuffer()
  // Format measured, not assumed: this art is flat black and white line work, so
  // a 16-colour palette PNG is half the size of the best WebP of the same size
  // (192 px: 5.7 KB against 12.3 KB at q80) and it is exact. WebP wins on
  // photographs — the covers — not on two-colour drawings.
  const written = []
  for (const width of WORDMARK_WIDTHS) {
    const png = await sharp(buf)
      .resize({ width, withoutEnlargement: true })
      .png({ compressionLevel: 9, palette: true, colours: 16 })
      .toBuffer()
    await writeFile(path.join(out, `logo-${width}.png`), png)
    written.push({ width, bytes: png.length })
  }
  console.log(`brand: wordmark from ${meta.width}x${meta.height}, 16-colour palette PNG`)
  for (const w of written) console.log(`  logo-${w.width}  ${kb(w.bytes).padStart(8)}`)
}

async function emitIcons() {
  // A square, ink-backed plate: a transparent icon turns into a white box on a
  // light browser tab and disappears on a dark one.
  const trimmed = await sharp(source).trim().toBuffer()
  for (const size of ICON_SIZES) {
    const plate = await sharp({
      create: { width: size, height: size, channels: 4, background: INK },
    })
      .composite([
        {
          input: await sharp(trimmed)
            .resize({ width: Math.round(size * 0.86), height: Math.round(size * 0.86), fit: 'inside' })
            .toBuffer(),
          gravity: 'centre',
        },
      ])
      .png({ compressionLevel: 9, palette: true, colours: 32 })
      .toBuffer()
    await writeFile(path.join(out, `icon-${size}.png`), plate)
    console.log(`  icon-${size}  png ${kb(plate.length).padStart(8)}`)
  }
}

async function main() {
  await rm(out, { recursive: true, force: true })
  await mkdir(out, { recursive: true })
  await emitWordmark()
  await emitIcons()
  const files = await readdir(out)
  let total = 0
  for (const file of files) total += (await stat(path.join(out, file))).size
  console.log(`brand: ${files.length} files, ${kb(total)} total in public/brand/`)
}

main().catch((err) => {
  console.error('brand: failed to build the image variants:', err.message)
  process.exit(1)
})
