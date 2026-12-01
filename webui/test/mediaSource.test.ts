import assert from 'node:assert/strict'
import { test } from 'node:test'

import { canPull, pullSyncPath, syncHealth } from '../src/lib/mediaSource.ts'
import type { MediaSource } from '../src/lib/types.ts'

const source = (over: Partial<MediaSource> = {}): MediaSource => ({
  id: 's1',
  tenant_id: 't',
  type: 'jellyfin',
  name: 'Lib',
  base_url: 'http://jellyfin.example.com',
  sync_mode: 'pull',
  last_probe_at: null,
  last_probe_ok: null,
  last_synced_at: null,
  last_sync_started_at: null,
  last_sync_error: null,
  last_full_sync_at: null,
  created_at: 0,
  updated_at: 0,
  ...over,
})

test('a source that never synced says so', () => {
  assert.deepEqual(syncHealth(source()), { kind: 'never' })
})

test('a successful sync reports when it worked', () => {
  assert.deepEqual(syncHealth(source({ last_synced_at: 1000, last_full_sync_at: 900 })), {
    kind: 'ok',
    at: 1000,
  })
})

test('a stored error wins over a stale success, and keeps the attempt time', () => {
  assert.deepEqual(
    syncHealth(
      source({
        last_synced_at: 1000,
        last_sync_started_at: 2000,
        last_sync_error: 'pullsync: sweep budget 5m0s expired while listing: 70/77 pages',
      }),
    ),
    {
      kind: 'failed',
      at: 2000,
      error: 'pullsync: sweep budget 5m0s expired while listing: 70/77 pages',
    },
  )
})

test('an empty string is not a failure', () => {
  assert.deepEqual(syncHealth(source({ last_sync_error: '', last_synced_at: 5 })), { kind: 'ok', at: 5 })
})

test('only a pull-mode jellyfin or plugin source can be pulled', () => {
  assert.equal(canPull(source()), true)
  assert.equal(canPull(source({ type: 'plugin' })), true)
  assert.equal(canPull(source({ type: 'plex' })), false)
  assert.equal(canPull(source({ type: 'local_folder' })), false)
  assert.equal(canPull(source({ sync_mode: 'push' })), false)
})

test('the manual sync path carries full only when asked', () => {
  assert.equal(pullSyncPath('abc'), '/media-sources/abc/pull-sync')
  assert.equal(pullSyncPath('abc', true), '/media-sources/abc/pull-sync?full=1')
})
