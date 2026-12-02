import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'

// The API serves an image only to an authenticated caller, and an `<img src>`
// cannot send the session token. A path taken off a response object and put
// straight into `src` is therefore a 401 and a broken image — which is what the
// library covers did when they shipped, even though the helper that fixes it
// (`useAuthedImageUrl`) already existed. This test walks the JSX and fails on
// that shape, because no unit test of a pure module can see it.
//
// Two ways out are legitimate and both are allowed here: fetch the bytes with the
// session and show a blob (`useAuthedImageUrl`), or point at a URL the API signed
// for this exact path (lib/coverImage.ts). What is never allowed is a raw field
// of a response in `src`.

const ROOT = new URL('../src', import.meta.url).pathname

/** `src={card.cover_url}` — a bare field of an object, nothing done to it. */
const FIELD_IN_SRC = /<img[^>]*\ssrc=\{([^}]*)\}/g
const BARE_FIELD = /^[a-z_$][\w$]*\??\.[a-z_$][\w$]*(\?\.[a-z_$][\w$]*)*$/i
const LOOKS_LIKE_A_RESPONSE_URL = /\.[a-z_]*url\b/i

function violations(source: string): string[] {
  const found: string[] = []
  for (const match of source.matchAll(FIELD_IN_SRC)) {
    const expression = match[1].trim()
    if (!LOOKS_LIKE_A_RESPONSE_URL.test(expression)) continue
    // A call is a decision somebody made about those bytes (sign them, fetch them
    // with the session); a bare field is the accident this test exists for.
    if (!BARE_FIELD.test(expression)) continue
    // Turning the field into a blob URL somewhere above is the fix; the file has
    // to be the one importing the helper for that to be true.
    if (source.includes('useAuthedImageUrl')) continue
    found.push(expression)
  }
  return found
}

test('the check catches a response url used as an image source', () => {
  assert.deepEqual(violations('<img src={card.cover_url} alt="" />'), ['card.cover_url'])
  assert.deepEqual(violations('<img src={coverUrl} alt="" />'), [])
  // Signed at the source: the URL is transformed on its way into src.
  assert.deepEqual(violations('<img src={coverUrlAt(card.cover_url, 240)} />'), [])
  assert.deepEqual(
    violations("import { useAuthedImageUrl } from '@/lib/storedImage'\n<img src={coverUrl} />"),
    [],
  )
})

test('no image source is an authenticated path straight off a response', () => {
  const offending: string[] = []
  const walk = (dir: string) => {
    for (const entry of readdirSync(dir)) {
      const path = join(dir, entry)
      if (statSync(path).isDirectory()) {
        walk(path)
        continue
      }
      if (!entry.endsWith('.tsx')) continue
      for (const expression of violations(readFileSync(path, 'utf8'))) {
        offending.push(`${path.slice(ROOT.length + 1)}: src={${expression}}`)
      }
    }
  }
  walk(ROOT)

  assert.deepEqual(offending, [], 'use useAuthedImageUrl (lib/storedImage) for these')
})
