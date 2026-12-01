import type { MediaSource } from '@/lib/types'

// How the last pull sweep of a source ended (issue #115). The backend records
// the failure reason on the row, so the operator no longer has to open the
// container log to learn why a library stopped updating.
export type SyncHealth =
  | { kind: 'never' }
  | { kind: 'ok'; at: number }
  | { kind: 'failed'; at: number | null; error: string }

// syncHealth reads the three columns migration 0033 added: a stored error wins
// (it is the state that needs action), then a successful sync, then never. A
// stored error is cleared by the next successful sweep on the backend side, so
// this is never a stale flag the operator has to dismiss by hand.
export function syncHealth(source: MediaSource): SyncHealth {
  if (source.last_sync_error !== null && source.last_sync_error !== '') {
    return { kind: 'failed', at: source.last_sync_started_at, error: source.last_sync_error }
  }
  if (source.last_synced_at !== null) return { kind: 'ok', at: source.last_synced_at }
  return { kind: 'never' }
}

// canPull is the condition the backend enforces on POST .../pull-sync: only a
// Jellyfin or plugin source in pull mode is listable by the server itself.
export function canPull(source: MediaSource): boolean {
  return source.sync_mode === 'pull' && (source.type === 'jellyfin' || source.type === 'plugin')
}

// pullSyncPath is the manual sync endpoint. `full` asks for the whole remote
// catalog, which is the only sweep that also removes items deleted remotely: a
// plain sync is incremental when the source's state allows one.
export function pullSyncPath(id: string, full = false): string {
  return `/media-sources/${id}/pull-sync${full ? '?full=1' : ''}`
}
