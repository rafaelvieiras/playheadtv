# Architecture

This document captures the backend design decisions behind
[`migrations/0001_init.sql`](../backend/migrations/0001_init.sql) and the
`internal/domain` package. It assumes the client-side channel assembly
principle from the [README](../README.md) — the backend never touches video,
only scheduling metadata.

## Tenancy and pricing tiers

Two ways to run Playhead TV, same code and schema for both:

- **Self-hosted** (free): the user runs the backend on their own infra. A
  single implicit `tenant` row.
- **Cloud-sync** (paid, ~US$9/year reference price): for users who don't want
  to host anything (e.g. they only have access to someone else's shared
  Jellyfin/Plex). One `tenant` row per paying customer, multi-tenant from the
  start — the schema never assumed single-tenant and grew a tenant column
  later. Self-hosted users can also pay the same fee as an optional donation;
  same flow, no functional difference.

## Storage backend

- **Self-hosted default**: a local SQLite file. Zero external dependency.
- **Cloud-sync**: [Cloudflare D1](https://developers.cloudflare.com/d1/), a
  managed, globally-replicated SQLite, reached over its **HTTP query API**
  from a normal long-running Go process. The backend does **not** run inside
  a Cloudflare Worker/V8 isolate — Go has no native Workers runtime. D1 is
  just an external database over HTTPS here, chosen for low operational
  overhead (no Postgres instance to run/back up).
- Both are exposed behind one `storage.DB` interface
  (`backend/internal/storage/db.go`) so the domain layer never branches on
  deployment tier.

## Backend resource constraints

Driven by the cloud-sync tier running on a metered, serverless-adjacent
database (D1):

- The backend only stores and syncs metadata — no video processing, and no
  heavy computation in the request path either (see "EPG materialization"
  below: the one expensive computation is done asynchronously, ahead of
  time, never on a `GET`).
- Reads are cache-first. `GET /epg` is the highest-traffic endpoint by far
  and is designed to be servable from a CDN cache without touching D1 at all
  (see "Edge caching").
- No long-lived connections (no WebSocket). Sync between devices doesn't
  need one — see "Why no realtime sync is needed" below.

## Authoring happens in the web UI + MCP, not in playback clients

Channel/block/schedule authoring is done through the backend's own web UI and
through MCP tools (`github.com/modelcontextprotocol/go-sdk`) — both operate
on the same REST-backed data layer. Playback clients (desktop/mobile/TV) are
kept as thin as possible: resolve the materialized EPG, play it with
preload+crossfade, and optionally relay catalog metadata (see "Media
sources" below). This was a deliberate scope cut: better authoring UX on a
proper web UI, and MCP tools need to operate on this data regardless, so
duplicating authoring UI into every client platform bought nothing.

### MCP surface: everything the web UI can do

The MCP server (`/mcp`, `internal/mcpserver`) covers every REST operation the
web UI uses, one tool per operation. Two kinds of tool exist:

- Hand-written tools that share a domain package with the REST handlers
  (`internal/cutruleset`, `internal/breaktemplate`, `internal/blockitem`,
  `internal/catalogsync`, `internal/series`).
- Thin REST-backed tools (`rest.go`, `rest_tools.go`): the tool builds a
  request for the REST route and runs it in-process through
  `api.RequireAuth(mux)` with the caller's own `Authorization` header (no
  network hop). Validation, status codes and error messages, the
  materializer trigger of a schedule-changing write, and the auth decision
  are therefore the REST handler's, with no second implementation to keep in
  step. A REST error comes back as a tool error carrying its message and
  status; a list result is `{"items": [...]}`.

Conventions:

- **Destructive tools** (every `delete_*` and `reset_channel_epg`) require
  the argument `confirm=true`; without it the call is rejected with a clear
  message before anything runs. The convention is in each tool's description
  and input schema.
- **Authorization**: the REST layer has no permission model beyond "a valid
  app_user session" (there is one user per tenant; device tokens are refused
  on everything but the playback reads). Devices, stream preferences and
  media source credentials therefore need exactly that session, over MCP as
  over REST, and a device token cannot reach `/mcp`. A real permission model
  belongs to the Auth roadmap item and will apply to both surfaces at once.
- **Secrets**: read tools never return media source credentials or device
  tokens (the domain types do not serialize them). A credential is
  write-only (`register_media_source`, `update_media_source`); a device
  token is returned once, by `create_device`.
- **Parity is enforced**: `mcpserver.RouteTools` maps each REST route to its
  tool and `NoMCPCounterpart` lists the routes deliberately without one
  (login/logout, bootstrapping the user, the password reset consume route,
  `GET /me`, the preference staleness poll), each with a reason. `TestEveryRESTRouteHasAnMCPTool` takes the route
  list from `api.Routes()` (recorded from the same code that registers the
  routes) and fails on a route in neither list, so a new web UI capability
  cannot ship without its tool.

## Admin shell

The admin SPA (`webui/`) is served by the Go binary under `/admin/`, on the
same origin as the API, and it is a surface an operator has to be able to use
from a phone as well as from a desktop. Four decisions make that true, and
each one replaced a defect measured in a Playwright pass:

- **The sidebar is a drawer below `md`.** A fixed 224 px sidebar left `main`
  166 px wide on a 390 px viewport, which clipped the page title, the primary
action and every table. `NAV_ITEMS` (`components/Layout.tsx`) is rendered
twice — by the `md:` sidebar and by the drawer over `components/ui/sheet.tsx`
— and never as a second literal list.
- **The shell owns the viewport, `main` owns the scroll.** `h-svh` on the
container with `overflow-y-auto` and `min-w-0` on `main`; without it the
sidebar stretched to the document height and scrolled away on a long page,
leaving an empty column, and the document itself scrolled instead of the
content column.
- **One save contract, and it is where the eye is.** `components/SaveBar.tsx`
is rendered by every editor that has unsaved edits. It is `fixed` over the
bottom edge — a `sticky bottom-*` bar only pins while its natural position is
below the fold, and six editors place it mid-page, where it scrolled away
exactly when it was needed — and it owns the two leave guards:
`useBlocker` for in-app navigation and `beforeunload` for a reload or a closed
tab. The route table is therefore a **data router** (`createBrowserRouter` in
`src/router.tsx`); `useBlocker` does not exist on a plain `BrowserRouter`, so
reverting that migration would silently drop the in-app guard.
- **A 4xx is a final answer.** The `QueryClient` retries 5xx only. The default
of three attempts turned every 404/409 into 7–10 s of "Loading…" before the
same message (a bogus collection id cost four requests).

Two smaller rules keep the phone usable without per-page work: the primitives
carry a 44 px touch floor below `sm` (`max-sm:min-h-11` on `button`,
`max-sm:h-11` on `input`/`select`/`combobox`/`tabs`), and `--ring` is the
foreground value because every `ring-ring/50` utility halves it — the light
grey token it replaced was ≈1.5:1 against white, below the 3:1 non-text
contrast minimum.

Three more rules keep a screen honest about what it knows:

- **A failed request is a branch, not a sentence.** `components/QueryError.tsx`
  shows the status and the server's message, offers the `refetch`, and says when
  what is on screen is the previous answer. It is a live region (`Alert` sets
  `role="alert"`), and it replaces the data-dependent body instead of sitting
  above it: the guide used to draw "No programming" on every row while `/epg`
  had failed, `/plugins` showed "No plugin installed" beside its own error, and
  a failed pool-item read rendered as a pool with no items — an invitation to
  re-add what is already there.
- **Validation belongs to the field it is about.** Forms are `noValidate` (the
  native bubble picks a control the operator did not forget: in the schedule
  dialog it covered "Active" while the missing Block select stayed unmarked),
  each error renders under its `Field` with `aria-invalid` and
  `aria-describedby`, and one submit reports every problem. The floating
  `SaveBar` carries the server's refusal, not field validation.
- **One guide grid.** There were two: `pages/EpgPage.tsx` drew a bare one and
  `components/ChannelGuide.tsx` drew the good one (kind tints, legend, hidden
  filler count, day labels, timezone line). Both now render
  `components/GuideGrid.tsx`; the page gained what only the channel had, and the
  channel kept the corner thumbnail it draws while the player runs. Cells are
  buttons with a spoken name ("The Last Projectionist, Movie, 10:30 PM to 12:24
  AM, Retro Movies"), so the detail panel and the keyboard reach the same
  airing. Zoom is a real control because fitting an 8.5 h window into a 1216 px
  card is 1.6 px per minute — a useful overview and a useless default, so the
  automatic fit only holds while it stays at 3 px per minute or more.
- **The query field list is the server's list.** `lib/query.ts`'s `FIELDS`
  mirrors `queryFields` in `internal/catalogsync/query.go`. It was missing
  `media_source_id`, and the builder substituted `FIELDS[0]` for a field it did
  not know, so opening a collection built from a whole plugin-backed source
  showed "Kind / is / (blank)" and any edit saved `kind=movie` over it. An
  unknown field now keeps its own name and is never rewritten.
- **Two answers the backend learned to give the admin UI.** `blocks` are read
  with `usage_items`/`usage_schedules` (a subquery over `schedule_item`) and
  `DELETE /blocks/{id}` refuses with `409` naming the schedules, instead of
  failing on the foreign key as a `500` the operator could not act on. And a
  channel write is validated in the handler, not only in the form: `number >= 1`
  and a timezone that `time.LoadLocation` resolves (never `Local`), because a
  REST or MCP caller does not go through a form and a timezone typo shifts every
  future EPG time of that channel. That validation is not the last line of
  defence: the materializer resolves the zone through `channelLocation`
  (`internal/materializer/location.go`), which warns — once per channel and
  zone — when the stored name is empty or does not resolve, and the binary
  embeds the zone database (`time/tzdata`), so a runtime without
  `/usr/share/zoneinfo` cannot shift a grid either (issue #126).
- **Confirms are named, red and boring.** `components/ConfirmDialog.tsx` is the
  only destructive confirm: the title names the target, the action carries the
  verb and `variant="destructive"`, the pending state replaces the verb, and the
  backdrop does not dismiss it. It replaced fifteen hand-written dialogs, of
  which the safe-looking black primary beat the red row button that opened them.

## Password recovery

There is one `app_user` per tenant and no e-mail, so a forgotten password is
recovered by whoever controls the server, in two halves.

1. **`server reset-password [--email <address>] [--ttl <duration>]`** (same
   binary as `server healthcheck`; in a container,
   `docker exec <container> /server reset-password`, no shell needed in the
   distroless image). It stores a random single-use token and prints it once,
   with the page that accepts it. The token lives in the `password_reset` table
   as a SHA-256 hash plus an expiry, one row per user: running the command
   again replaces the pending token. `--ttl` defaults to 15 minutes and is
   bounded to 1 minute - 1 hour. `--email` is optional while exactly one user
   exists and required afterwards. The command never prints or stores a
   password and never writes the token to a log; the token goes to stdout only.
2. **`POST /password-resets/consume`** with `{token, new_password}`
   (unauthenticated, like login; the token is the credential). It applies the
   same minimum length as `POST /app-users`, compares the presented token's
   hash with every pending hash in constant time (`crypto/subtle`), then in one
   transaction sets the new bcrypt hash, deletes **every session** of the user
   and deletes the token. Device tokens are kept (they are the playback
   clients' credentials) and the response says so. An unknown, expired, used or
   burned token all answer the same `400`. Abuse limits: at most 10 attempts
   per client address and 5 per token value per 15 minutes (`429`, in memory;
   the address is the connection peer, forwarding headers are not trusted), and
   5 wrong tokens burn the pending one (run the command again). The route has
   no MCP counterpart on purpose (`NoMCPCounterpart`).

The web UI page `/admin/reset-password` takes the token from the URL fragment
(`#token=...`, which a browser never sends to a server, so no access log or
proxy sees it), from a query string, or from a field, plus the new password
twice. It removes the token from the address bar on load, the admin responses
carry `Referrer-Policy: no-referrer`, and it links to sign-in afterwards.

**How the command reaches SQLite.** It opens its own short-lived connection to
the file named by `PLAYHEADTV_DB_PATH`, not an admin channel of the running
server. The database is in WAL mode, so a second process can write beside the
server; `storage.Open` sets `busy_timeout` (5 s) so either side waits for the
other's short write instead of failing. The server keeps one writer connection
(`SetMaxOpenConns(1)`) and a separate four-connection read-only pool: reads do
not queue behind the materializer's or pullsync's multi-row write transactions
(the split fixed multi-second `GET /stream-preferences/config` latency and 10 s
client timeouts measured while those workers ran). Keep the database directory
on a local filesystem: SQLite WAL maps its `-shm` index, and on a FUSE path
(a FUSE `shfs` share on Unraid) that mmap hit SIGBUS inside `walIndexAppend`
and corrupted the DB twice (26/dez/2026). The container mounts `/data` from a
local cache-only path, never the FUSE share. This
needs no extra listener or credential
(having the data directory is the authority), works with the server running or
stopped, and works from outside the container. The command never creates a
database (a missing file is an error) and applies migrations only when the
`password_reset` table is absent, as the server would at its next boot.

## Media sources

A `media_source` is a Jellyfin/Plex/local-folder library, or a **plugin-backed**
source (below). Only `jellyfin` and `plugin` are implemented in v1; the `type`
column and `catalog_item` cache are already source-agnostic so adding
Plex/local-folder later doesn't touch scheduling tables at all. **A channel can
mix items from different media sources in the same schedule** — every
scheduling table (`block_item`, `filler_pool_item`) references `catalog_item.id`,
never a source's native ID.

### Plugins (migration `0028`)

Some sources cannot be implemented in this repository: taking video from a
third-party site means an extractor that site changes constantly, and its legal
footing is not this project's to grant. The core therefore implements the
*host* half only — install, verify, run and talk to an out-of-process plugin —
and never any site-specific code. The full contract is
[`docs/PLUGINS.md`](PLUGINS.md); what matters architecturally:

- A plugin artifact is a `tar.gz` with a `plugin.json` manifest and an
  executable. Its SHA-256 (from the registry) is verified before extraction,
  and the manifest's id/version must match the registry entry that named it.
- The host protocol is JSON-RPC over the plugin's stdin/stdout: `info`,
  `catalog.list` (paged, shaped exactly like the push-sync payload),
  `media.resolve` (a short-lived playable URL), `shutdown`.
- `media_source.type = 'plugin'` names `plugin_id` (plus an optional
  `plugin_min_version` and its own `plugin_config_json`), and is always a
  **pull** source: the backend lists it on the same sweep that lists Jellyfin,
  so the grid materializes with no client online. The backend image never
  ships an extractor; installing a plugin is what adds one, at runtime.
- The backend is also a **caching mirror** of the registry: `GET /plugins`
  rewrites artifact URLs to `/plugins/{id}/{version}/{os}-{arch}`, which serves
  the verified bytes (ETag = SHA-256, immutable), so a desktop client installs
  from the backend it is already paired with.
- Because the client resolves URLs at playback time, `GET /epg` carries a
  `requires` list per entry (the plugin and minimum version behind its catalog
  item). A client without that plugin hides the channel instead of tuning into
  an error, and says so in Settings. Android cannot execute a downloaded file
  (W^X since API 29), so there the plugin is a separate APK the client binds to
  — reserved in the contract, not implemented yet.

### Reachability: pull vs push

Self-hosted backends and cloud-sync backends alike may need to browse a
user's Jellyfin catalog to power the authoring web UI — this is a stronger
requirement than the client's own "can I reach Jellyfin to play this file"
check, because now the *backend* needs connectivity to enumerate the catalog.
Self-hosted almost always can (same infra). Cloud-sync often can't: many
users only expose Jellyfin over a mesh VPN (e.g. NetBird) with no public
route.

`media_source.sync_mode` is decided automatically by a connectivity probe run
when the source is registered:

- **`pull`**: the backend queries the source directly, on demand or on a
  light periodic refresh.
- **`push`**: the backend can't reach the source. The web UI shows a prompt
  asking the user to open a Playhead TV client on a device that *can* reach
  it, to sync catalog metadata. `local_folder` sources on cloud-sync are
  always `push` by definition — there is no network path from Cloudflare to
  a home NAS filesystem.

Push sync is incremental, mirroring the EPG revision pattern in the opposite
direction (client → backend instead of backend → client): the client tracks
a local checkpoint per source (the latest `DateModified`/`updatedAt` it has
seen) and only uploads what changed since then via
`POST /media-sources/{id}/catalog-sync` (batched upserts/deletes). The
trigger is automatic and silent whenever the app is foregrounded with that
source reachable and the internet up, plus a manual "sync now" action.

Pull sync is the mirror image, and the backend does all of it itself:
`internal/pullsync.Syncer` (structurally the same background-worker shape as
`internal/materializer` — `Trigger`/`Start`/`Run`, plus a synchronous
`SyncOne` for the manual path) calls the real Jellyfin API
(`GET {base_url}/Items?Recursive=true&IncludeItemTypes=Movie,Episode,Video`,
paginated, authenticated with the source's decrypted credential, see "Jellyfin
authentication" below), maps `Movie`/`Episode` items into `catalog_item`
(`RunTimeTicks / 10_000 = duration_ms`; `SeriesName` only on episodes).
`Video` is what Jellyfin tags every item in a `homevideos`-type library
(no dedicated item type for that kind of clip) — mapped to
`CatalogOther`, with no genre/series metadata to speak of, good enough for
curating into a `filler_pool` by hand (e.g. a network's bumpers/
interstitials/promos). Runs on a fixed 15-minute periodic tick
(`pullInterval`, not configurable — same rationale as
`materializer.tickInterval`) plus an opportunistic, non-blocking trigger
right after `POST`/`PUT /media-sources` results in a jellyfin source in pull
mode, and a manual "Sync now" button in the web UI
(`POST /media-sources/{id}/pull-sync`, synchronous — returns the item
upsert/delete counts directly). The upsert/delete/`last_synced_at` SQL is
shared between push and pull via `internal/catalogsync`, not duplicated. See
"Pull sweep: budget, retries and incrementality" below for how a sweep decides
what to list and what it costs.
Also captures `genres`/`production_year` on every item: for a Movie both come
straight off the item itself, but an Episode's own `Genres` always comes back
empty from Jellyfin, so its genre is inherited from the parent series via one
extra `GET /Items/{seriesId}` per unique `SeriesId` seen that sync (a `userId`
is required on that call by this Jellyfin version, resolved once per sync
from the first entry of `GET /Users`).
Both syncs have an MCP tool (`sync_media_source_catalog`,
`pull_sync_media_source`) for parity with the web UI.


#### Pull sweep: budget, retries and incrementality (migration `0033`, issue #115)

A sweep used to be one unconditional thing: list the whole remote catalog under
a fixed 5-minute budget, then write. A ~15,000 item library needs ~300s for the
listing alone, so it failed permanently as soon as it grew or the remote disks
got busy, and the error it produced (`decode jellyfin /Items response: context
deadline exceeded`) was the same text the per-request 10s timeout produced, so
nothing said which limit had expired or how far the sweep got.

Four things changed, none of them altering what a successful sweep produces:

- **The budget grows with the work.** `sweepFloor` (5 min) is the smallest
  budget; once the first page reports `TotalRecordCount`, the ceiling becomes
  `pages × perPageBudget` (15s per page, covering the request, its retries and
  the apply behind it). A catalog of 15,400 items gets 77 × 15s ≈ 19 min, and a
  small one keeps the floor. `PLAYHEADTV_PULLSYNC_TIMEOUT` replaces the
  derivation with a fixed value — the escape hatch for an operator who would
  rather set it by hand; an unparsable value is logged and ignored rather than
  turning every sweep into an instant failure.
- **A page is retried.** `pageAttempts` (3) with a doubling `pageRetryDelay`,
  but only for failures that can improve: a timeout, a reset connection, a 5xx,
  a 429. A 401 fails at once — retrying a rejected key only delays the message
  the operator has to act on. A page that still fails names itself: `page 70
  (StartIndex 13800): ... status 503`.
- **An expired budget says so and reports progress**: `sweep budget 19m15s
  expired while listing: 70/77 pages, 14,000/15,400 items`, or `... while
  applying: 9,000 items after 77/77 pages`. The budget is checked between pages
  and every `applyBatch` (200) writes rather than by a context deadline, because
  the limit is not known when the sweep starts.
- **The apply is one transaction.** It used to be one implicit transaction per
  item on a single connection: ~15,000 serialized commits, the largest cost of a
  sweep, and a failure in the middle left a catalog that was neither the old one
  nor the new one. Now a sweep either lands whole or leaves everything as it
  was, which is the property the operator assumed it had.

What a sweep lists is decided by `scopeFor` from the row's watermarks, read from
the database rather than from the caller's copy (a stale copy made every sweep
full):

| state | scope | deletes |
|---|---|---|
| operator asked for `full`, or no `last_synced_at`, or no `last_full_sync_at` | full | yes |
| `last_full_sync_at` older than `fullSweepInterval` (6h) | full | yes |
| otherwise | incremental | no |

An incremental sweep sends `MinDateLastSaved` — `last_synced_at` minus
`incrementalOverlap` (5 min), because the filter is a timestamp on a server whose
clock is not ours and an item saved while the previous sweep ran must not fall
between the two. Jellyfin answering the whole catalog because it ignores the
filter stays correct (it just costs what it used to). Because an incremental
sweep cannot see what left the library, deletions wait for the next full one —
which is what `fullSweepInterval` and `POST /media-sources/{id}/pull-sync?full=1`
exist for. `SyncResult.mode` says which one ran, so "0 removed" is never
ambiguous.

The row records how the sweep went (migration `0033`): `last_sync_started_at` is
stamped before the listing (a sweep that hangs is visible), `last_sync_error`
holds why the last one failed and is cleared by `catalogsync.TouchLastSynced` on
success, and `last_full_sync_at` is stamped by a successful full sweep. A
plugin-backed source has no remote filter to hand over, so its sweeps are always
full.

#### Jellyfin authentication

Jellyfin 12 disables the legacy authorization mechanisms by default: the
`X-Emby-Token` and `X-MediaBrowser-Token` headers and the `api_key` query
parameter answer `401`, and the `/emby/` route prefix is gone (`404`). Only the
current forms are used, so the same code works on 10.10+ and 12.x:

- **Backend** (`internal/pullsync`): every request goes through
  `newJellyfinRequest`, which sends `Authorization: MediaBrowser Token="<key>"`.
  No call may set a legacy header or query parameter. A `401` wraps
  `ErrJellyfinAuth` ("jellyfin rejected the API key"), which `SyncOne` returns
  as is, so `POST /media-sources/{id}/pull-sync` answers `502` with that
  message and the background worker logs it. On `GET /MediaSegments/{id}` a
  `401` is an auth error too (the lookups stop and the log says why); only
  `403`, `404`, `405` and `501` mean "no segments API for this key/server".
- **Client**: libmdk takes only a URL, so the key stays in the query string,
  spelled `ApiKey` (`streamUrl`, `jellyfinImageUrl`; the mosaic preview, the
  EPG art and the art cache reuse them). `api_key` is not accepted by 12.x.
- `GET /Users` with the key and the mandatory `userId` on `GET /Items/{id}`
  behave the same on both versions.
- Tested against Jellyfin 10.11.11 and 12.2.0 (minimum supported: 10.10, which
  introduced media segments). The stream and primary-image routes are
  anonymous on these versions, so the client's `ApiKey` is about staying valid
  if that changes, not a measured requirement today. An operator who cannot
  move yet can set `EnableLegacyAuthorization` to `true` in the Jellyfin
  server configuration as a stopgap; upstream marks it temporary.

### Catalog metadata (migration `0009`)

Beyond what scheduling needs, `catalog_item` caches descriptive metadata so
the UI, MCP and later criteria matching can use it. Both sync directions
write it through `catalogsync.Upsert`, which replaces the whole stored
snapshot of the item (a field a sync leaves out is cleared).

- **Single-valued facts are plain nullable columns:** `season_number` (0 =
  specials), `episode_number`, `episode_number_end`, `series_external_id`,
  `season_name`, `original_title`, `sort_title`, `premiere_date` and
  `date_added` (epoch ms, UTC), `overview`, `tagline`, `content_rating`,
  `community_rating`, `critic_rating`, `imdb_id`/`tmdb_id`/`tvdb_id`, and the
  technical info `width`, `height`, `video_codec`, `container`, `bitrate`.
  Season/episode numbering and `series_external_id` are mapped for episodes
  only.
- **Art is references only:** `image_primary_tag`, `image_backdrop_tag`,
  `image_thumb_tag` and `series_image_primary_tag` (the parent series' primary
  tag, a fallback for episodes) are Jellyfin image tags. The backend never
  fetches, stores or serves images; clients download and cache art from the
  media server like they do video.
- **Everything queryable is normalized and per tenant:** dimension tables
  `person`, `studio`, `tag`, `genre`, `language` (columns `tenant_id`, `id`,
  `name`, `name_norm`; unique on `(tenant_id, name_norm)`, where `name_norm`
  is `catalogsync.FoldText`, so spelling differing only in case/accents is one
  row and the first spelling seen is kept for display) and link tables
  `catalog_item_person` (`kind` actor/director, `role`, billing `position`),
  `catalog_item_studio`, `catalog_item_tag`, `catalog_item_genre`,
  `catalog_item_language` (`kind` audio/subtitle). `tenant_id` leads every
  primary key and index, in both directions of each link, and links cascade
  with their `catalog_item`. Dimension rows nobody links to any more are not
  garbage-collected.
- **JSON only for descriptive data:** `production_locations` (array of
  strings) and `chapters` (array of `{name, start_ms}`).
- **People are capped** at `catalogsync.MaxPeople` (10) per item, directors
  first, then main cast in the source's order, enforced for push and pull alike.
- The comma-separated `genres` column is unchanged and still what dynamic
  blocks and pools match against. `catalog_item_genre` is filled in parallel
  from it and nothing reads it yet.
- Re-syncing an item diffs its links per table: stale links are deleted, new
  ones inserted, a changed role/position updated, unchanged links cost no write.

Pull sync requests, in addition to the original `Fields`, `Overview`,
`Taglines`, `OriginalTitle`, `SortName`, `ProviderIds`, `Studios`, `Tags`,
`People`, `ProductionLocations`, `Chapters`, `MediaStreams` and
`MediaSources`. Technical info comes from item-level `Width`/`Height`/
`Container` when present, else the first video stream and first media source;
audio/subtitle languages from the item's streams. Episodes inherit from their
series (the same single `GET /Items/{seriesId}` per unique series that
already provided genres, now with `Fields=Genres,Studios,Tags,People,
ProductionLocations`): genres, studios, tags, content rating, production
locations, directors and cast (each only when the episode has none of its own)
and the series' primary image tag. Overview, ratings, dates, provider ids and
numbering are never inherited. Cost of requesting `People`/`MediaStreams`/
`MediaSources` on a large library's first sync has not been measured.

Push sync (`POST /media-sources/{id}/catalog-sync`) accepts the same fields
optionally, using the response field names (plus `genres` and
`production_year`), with `cast: [{name, role}]` and `directors: [{name}]`.

`GET /catalog-items` returns every scalar field plus the compact lists
(`studios`, `tags`, `audio_languages`, `subtitle_languages`; omitted when
empty). `GET /catalog-items/{id}` and the MCP `get_catalog_item` tool
additionally return `cast`, `directors` (each `{name, type, role}`),
`production_locations` and `chapters`. MCP `search_catalog` returns the list
shape. Title search is still a table scan over `search_text`, moving it to
FTS5 is a follow-up once catalogs grow.

`media_source.last_synced_at` is surfaced in the web UI (both pull and push)
so staleness is visible, not hidden.

### Catalog queries (migration `0012`)

A query is a versioned JSON condition tree, the one stored form of a
collection's query (see "Collections"; before migration `0014` it lived in
`block.criteria`, `filler_pool.criteria` and the spec of a `criteria` block
item): `{"version": 1, ...}` plus exactly one of `all: [node]`, `any: [node]`,
`not: node` or a condition `{field, op, value}` at every level. Parsing is
strict (`catalogsync.ParseQuery`): unknown keys, fields or operators, wrong
value shapes, empty groups and trees deeper than 6 levels or larger than 64
nodes are rejected, and the stored form is the canonical re-serialization. Every
value is a bind argument and every identifier comes from a fixed field table,
so compiling to SQL (`Query.Where`) is injection-safe. The old fixed shape is
refused with a pointer to the new one.

Fields and operators:

- Curated lists, exact match on the normalized name (`FoldText`, so case and
  accents are ignored) through the link and dimension tables of migration
  `0009`, never a substring: `genre`, `studio`, `tag`, `audio_language`,
  `subtitle_language`; operators `equals`, `in`.
- Free text, accent- and case-insensitive `contains` (`%`/`_` are literal):
  `title` (the catalog search text, so it also reads the series title),
  `overview` (the folded copy in `catalog_item.overview_norm`), `person`
  (cast or director).
- Enumerations, exact: `kind` (movie, episode), `content_rating`; `equals`, `in`.
- Numbers: `year`, `duration` (minutes), `community_rating`, `critic_rating`,
  `season_number`, `episode_number`; dates `premiere_date`, `date_added`
  (`YYYY-MM-DD`, UTC, compared by whole day); operators `equals`, `lt`, `lte`,
  `gt`, `gte`, `between` (inclusive).

A condition never matches an item that lacks the field, so `not` of a
comparison includes such items. Dynamic blocks and pools resolve a query to
every match ordered by title, as before.

Startup backfills (`search_text`, `overview_norm`, genre links) run
synchronously, before the server listens, in batched transactions
(`catalogsync.BackfillBatchSize` rows per commit through `storage.DB.Transact`),
with their own 30-minute budget independent of the short deadline of the rest
of startup, logging progress. They are resumable and idempotent (only rows
still missing the derived data are touched, in id order). Running them before
listening, instead of in the background, was chosen because queries and the
materializer would otherwise see half-filled derived data (a genre or text
match silently missing), which is worse than a slower first boot; batching
makes that boot take seconds per 50k items.

Migration of existing criteria: SQL cannot compare matched sets, so
`catalogsync.MigrateLegacyCriteria` runs at startup (after backfilling genre
links and `overview_norm` for rows that predate them). For each legacy value it
translates to a tree (genres become an exact `genre` condition) and compares the
matched set before (the old substring rule) and after. Equal sets: the value is
rewritten. Any difference, or an untranslatable value: nothing is applied, the
legacy value keeps resolving as before, and a `criteria_migration_review` row
records both counts and the items that would be added or dropped. They are listed by
`GET /criteria-migration-review` (MCP `list_criteria_migration_review`) and the
block and pool editors; applying one is a normal PUT with the proposed (or an
edited) query, which clears the row. A held value is re-evaluated at every
startup.

Criteria block items (`item_type = 'criteria'`, `block_item.spec` =
`{collection_id, playback_order, seed, amount}`; see "Collections") live in manual blocks next to catalog
and series items. A visit airs `amount` matches (`{mode: count, count: N}`,
required, `{mode: all}`, which must be chosen explicitly: every match once, or
`{mode: duration, minutes: N}` for a time budget, exactly as a series item),
then the rotation moves on. Orders: `title` (the default), `release_date`,
`random`, `shuffle`. The materializer walks them with the same cursor as a
series (`seriesRun`: `series_cursor`, `epg_entry.source_block_item_id` and
`series_cycle`, seed mixed with the channel id), the matches playing the part
of episodes (items with a non-positive duration are left out), so `all` is "the
rest of the playback cycle". The collection's query is re-evaluated on every materializer
run. Changing the order restarts the item; changing the collection or amount keeps
the cursor. A random item can differ between a dry-run and a later reset.

**Interleaved by series** is a fifth order (`interleaved`) for criteria items
and for dynamic blocks: round-robin across the series the matches belong to.
Each match belongs to a series (media source plus external id, else title; a
movie, a bumper or an episode with no series is a one-item series). A round
visits every series once in turn, each airing `per_round` episodes (default 1)
in natural order (season, episode; specials first, missing numbers last); the
rounds repeat. `series_order` sequences the series within a round: `title`
(default), `release_date` (earliest premiere), `shuffle` (fixed within a
cycle) or `random` (fresh each round, never opening with the series that
closed the previous round). `on_exhaustion` is `restart` (default) or `drop`
and says what happens when one series runs out of episodes:

- `restart`: that series restarts from its own first episode, on its own, and
  keeps taking its turn in the following rounds while longer series continue.
  Short series loop repeatedly and the rotation never degenerates to the
  longest series alone; the rounds never reset. A turn of `per_round` episodes
  that straddles the end of a series simply continues from its first episode.
  Without an end of its own, a "series end" visit (criteria item amount `all`)
  stops at a boundary: the moment every series has completed a pass of its
  episodes since the previous boundary (so it lasts as long as the longest
  series' pass, the shorter ones looping meanwhile).
- `drop`: that series leaves the rounds for good and the others continue; once
  every series is exhausted the block follows its usual end-of-list behavior: a
  dynamic block loops (every series starts over, round 0), while a `count`
  visit of a criteria item in a manual block ends there instead of rolling
  into the next cycle.

The walk is the series cursor above with one more persisted column,
`epg_entry.series_round`; for an interleaved walk `series_cycle` is the pass
of that episode's own series (for `drop` it is the same for every series, the
global cycle). Per-series pass state, the boundary and the position in the
rounds are all rebuilt by replaying the persisted rows, so regeneration is
idempotent and no extra column or migration was needed: rows written before
this meaning (one global cycle for every series) read correctly, each series
taking its own pass off them. A reset moves the cursor origin so everything
restarts, and the seed mixes the channel id so two channels differ. A catalog
change mid-run behaves sensibly: a series gained joins when its turn in the
round comes up (from its first episode, and it must complete a pass before the
next boundary), a removed one leaves with no hole. Switching a block between
`restart` and `drop` mid-run keeps the cursor; going to `drop` may start the
rotation over once.

A dynamic block's order is `block.playback_order` — `title` (the default and
exactly the old behavior), `release_date`, `random`, `shuffle` or `interleaved`
(issue #102) — with `interleave_spec` (JSON) and a `playback_seed` (migrations
`0013`, `0029`; PUT is a full replace, omitted means `title`). Every order but
`title` is walked as one stand-in criteria item, exactly like a criteria block
item: `title` plays the resolved `block_item` rows, the others load their own
matches and air until the slot ends. Since a dynamic block's `block_item` rows
are recreated on every catalog change, its cursor is `block_cursor` (per
channel and block) and its entries record the block id in
`source_block_item_id`. The seed is kept while the order is the same, so a
regeneration resumes the same sequence, and it mixes the channel id, so two
channels never shuffle alike. Changing the order (or `per_round`/`series_order`)
restarts the cursor.

## Catalogue coverage (issue #142)

Two questions the operator could not answer from the application: *what is in my
catalogue*, and *what of it never airs*. `GET /catalog-items` and `GET /series`
answer both, the web UI has a page for each (`/catalog` and `/series`), and the
MCP tools `search_catalog` and `search_series` carry the same filters and the same
rollup, so an agent and an operator see one answer, not two.

**What a row carries.** Besides the `catalog_item` columns, each item row has
`airings` (how many entries of the materialised window name the item) and
`next_airing_at` (the start of the next one, null when nothing is scheduled from
now on). A series row has `episode_count`, `episodes_airing` (distinct episodes
the window shows), `airings`, `next_airing_at` and `channels` (how many channels
air at least one of its episodes). `episodes_airing` is the number that judges a
series: a long series in rotation cannot show 200 episodes in a week, while a
series with eight episodes and none airing is not scheduled at all.

**Where it is computed: in a published digest, not per request.** The first cut
of this aggregated the window inside the listing, once per request per page. On a
seeded catalogue of the production shape that measured 32–63 ms; on the real box,
with a 139 MB database on `shfs` and a materialization running alongside, it
measured 0.5–1.8 s — and the catalogue and series screens each asked for it on
every page, filtered or not. The aggregate moved to the end of a materialization,
which is the only thing that can change it, and the listings became lookups.

`internal/coverage/digest.Refresh` fills two tables (migration `0036`) —
`internal/coverage` re-exports it as `coverage.Refresh` for the materializer, and
the publication is its own package because the tests of `internal/series` and
`internal/catalogsync` need to publish a digest, and `internal/coverage` imports
both of those packages to size a rotation:

- `catalog_coverage(tenant_id, catalog_item_id, airings, next_airing_at,
  channels)` — one row per item that airs. An item with no row is an item that
  never airs, which is what makes `airing=never` a `LEFT JOIN … IS NULL` and not a
  second scan.
- `series_coverage(tenant_id, media_source_id, series_external_id, series_title,
  channels)` — the channels a series reaches, counted over the series: two
  episodes on the same channel are one channel, so this cannot be summed from the
  item digest.

The publication is one ordered pass over `epg_entry` (20,000 entries in 60 ms on a
laptop; the production window is one to two seconds, once per run) inside one
transaction, so no reader ever sees it half replaced. `Materializer.publishCoverage`
calls it after `bumpRevision`, in both the scheduled run and `ResetChannel`, and
logs a failure instead of failing the run: a stale digest under-reports what airs,
it does not break the guide.

The digest is as fresh as the last run, which is also as fresh as the guide a
reading of the grid would see. Between the very first start of the server and the
end of its first run both tables are empty, so every item reads as never airing —
`Start` runs once immediately, so that is the length of one materialization, not a
steady state.

`catalogsync.CoverageJoin` is the join both listings use,
`LEFT JOIN catalog_coverage v ON v.tenant_id = c.tenant_id AND
v.catalog_item_id = c.id` — a primary-key probe per row. `airing` (`any`, `airs`,
`never`) is then a join condition. `next_airing_at` is re-checked against the
query's own now (`CASE WHEN v.next_airing_at >= ? …`), because the digest is as old
as the last run and must not claim an airing that has already started.

The size of the filtered set — `X-Total-Count`, the "1–50 of 15,554" of a page —
is its own statement (`ListingFilter.CountSQL`) and not a `COUNT(*) OVER ()` on the
page. The window function forces the page query to read and sort **every** matching
row before returning the first fifty: on the production catalogue that was 687 ms
against 7 ms for the same page, and it also defeated the title index the page order
would otherwise use. Counted apart it costs 10–40 ms, and the page stops at fifty
rows (`TestThePageStopsAtFiftyRows` pins both halves of that: the index, and the
absence of a sort).

The series rollup keeps its `COUNT(*) OVER ()`, for the opposite reason: it groups
the whole catalogue anyway, so the total costs nothing on top — measured 0.74 s with
it against 1.32 s as a page query plus a separate count over the same groups. The
next step for that page, if the half second ever matters, is publishing the rollup
the way this section publishes the item digest.

### How and when one item appears (phase 2)

`GET /catalog-items/{id}/airings` is the lookup that index was added for: one page
of the item's entries, resolved to the channel, the block and block item, the
schedule item and the rotation position the materializer wrote on the entry.

`epg_entry.source_block_item_id` has two meanings (see migration 0029): a block
item for a manual or series block, and the schedule item itself for a schedule item
that walks a collection, which has no block item at all. The query resolves both
with primary-key joins and coalesces the answer, so a caller does not have to know
which kind of authoring produced an entry — and a fallback entry, which has
neither, comes back with nulls instead of a guess. The total is its own statement,
for the reason above: an item that airs four hundred times must not make the page
read all four hundred.

### How much of a series airs, and when it will have gone round (phase 2)

`GET /series/{media_source_id}/{external_id}/coverage` answers the question the
series screen raises: the guide shows 19 of 51 episodes — when will it have shown
the rest? Identity is (media source, external id); a source that keys series by
title only passes `-` and `?title=`, and the answer says which one resolved it
(`matched_by`), because a title match is exactly the ambiguity phase 3 has to
surface.

The date is computed from the grid, not from a fresh walk of the authoring: the
materializer writes `series_cycle` on every series entry, so the coverage reads the
cycle in progress, how many distinct episodes it has shown, and when it started and
last aired. Then:

- a **later cycle already in the window**, with the previous one having shown the
  whole rotation, means the wrap is a fact: `shown_by` is the start of that later
  cycle and the source is `grid`;
- otherwise the date is extrapolated from the pace of the cycle in progress
  (`last airing + pace × episodes still to show`) and the source is `estimated`;
- no cycle at all is `undetermined`, and a series no block item names is
  `unscheduled` — no date, because there is nothing to measure.

The series-level date is the latest one (a series is only fully shown when the
slowest walk carrying it has gone round) and its source is the weakest among the
occurrences that have a date. An occurrence with none — a collection walk, whose
rotation size the criteria decide — contributes no date, so it does not degrade
the label of a date another occurrence does measure.

The rotation size is the block item's spec after its slice and the block's season-0
option, which is what makes the number honest: a `first: 2` slice caps the rotation
at two episodes, so the answer says the walk will have gone round in two, while the
share shown stays a share of the series.

The projection is a projection of what the guide does, not of what the authoring
asks for: a budget that squeezes episodes out slows the pace, and the pace is what
the estimate uses.

Migration `0035` adds `idx_epg_entry_catalog_item (tenant_id, catalog_item_id,
start_at)`: `tenant_id` first so the equality keeps the group order, which is what
turns the publication pass into an ordered covering index scan instead of an index
scan plus a temporary B-tree for the `GROUP BY`. Without that index —
`(catalog_item_id, start_at)`, as the issue first proposed — the planner satisfied
the equality from another index and sorted the whole window.
`TestRefreshGroupsTheWindowInIndexOrder` pins the publication plan and
`TestListingReadsTheDigestByItem` pins the read plan, the way
`TestEpisodesQueryUsesTheSeriesIndex` pins the series one (issue #135) — the same
trap: an index that satisfies the `ORDER BY` for free makes the planner read the
whole tenant.

## The library grid (issue #153)

The catalogue and the series view were two screens listing the same thing from
two angles, and neither was how anyone browses a library. The catalogue listed
items, so a 262-series library was 13,800 rows of individual episode, and the
series view listed the rollup — you had to know which question you were asking
to pick a screen. They are one screen now, and it is a grid of covers.

The unit of that screen is a **card**, published by the run into `library_card`
(migration `0037`):

- `series` — the episodes grouped by (media source, series external id, or the
  folded series title when the source has none), with the episode count, the
  average episode duration, and the genres deduplicated across the episodes;
- `movie` and `other` — one row per item, because a film is its own card.

Episodes never have a card. That is the whole shape of the screen: a series is
one thing to programme, and its episodes are what the card opens
(`GET /library/{kind}/{group_key}/items`), a probe on
`idx_catalog_item_series_ext` for a series with an external id — only a series the
source keys by title falls back to folding the column, and that expression cannot
use an index (`TestTheEpisodeListReadsTheSeriesIndex` pins the plan).

The publication happens at the end of a materialization, after the coverage
digests and for the same reason: grouping 13,800 episodes costs about half a
second of disk (it is the aggregate `GET /series` used to pay on every request),
and the library is the screen that opens first. A read is an ordered scan of
~1,700 rows by `idx_library_card_title`. `airings` and `channels` are read off the
two coverage digests (summed per series, and the channels of the series rather
than of its episodes), so the two publications must stay in that order: digest
first, cards second. A failure is logged and leaves the previous cards in place,
like the digest.

`title_norm` is folded once at publication (`catalogsync.FoldText`) instead of
folding the table in the query, which is what makes a search for "esponja" find
"Bob Esponja" as a plain `LIKE` scan over 1,700 rows.

### Where the covers come from

The backend stores Jellyfin **image tags**, never bytes, so the grid has to fetch
each poster from the media source — and the source's API key must not reach a
browser. `GET /library/{kind}/{group_key}/cover` therefore proxies it: it reads
the card's `cover_external_id` and `cover_tag`, decrypts the source credential,
fetches `Items/{id}/Images/Primary?tag=…&maxHeight=400` with a `MediaBrowser
Token` header, and streams the bytes back with `Cache-Control: public,
max-age=86400`.

The tag is the version: a poster replaced at the source changes its tag, the
card's cover URL carries it, and a browser holding yesterday's picture asks for
the new one. On top of that the backend keeps a bounded FIFO cache
(`imageCacheEntries`), because a page asks for sixty posters at once and a scroll
asks for sixty more. It is a FIFO and not an LRU on purpose: the access pattern is
"many once, a few again", so recency beyond arrival order buys nothing and a FIFO
cannot have a subtle bug.

A series card prefers the series' own art and falls back to an episode's
thumbnail: a source whose series has no poster still has episode stills, and a
card with the wrong art beats a card with none. A card the source has no art for
carries no `cover_url` at all, and the grid draws a placeholder — not a broken
image and not an error.

#### The size the page draws, not the size the source holds

A source poster is whatever its owner scanned: 267 x 400 and 47 KB in the
catalogue this was written against, for a tile drawn at 149 CSS px. The browser
can scale that down; it cannot make the bytes smaller. So the cover route takes
`?w=` and answers with a WebP at that width — 24 KB at 240 px, half the source —
rendered by `internal/imgproxy` and **kept on disk**, not in memory: sixty posters
a page, sixty more on the next one, and holding them decoded would cost far more
than the disk they occupy.

Three things bound what this costs:

- **A semaphore around decode-and-encode**, sized `NumCPU/2` capped at 4, which is
  the only moment a whole image exists in RAM. A 267 x 400 poster decodes to about
  1 MB; the cap keeps four of them alive at once instead of sixty.
- **A pixel ceiling** on the source (`MaxSourcePixels`, 40 MP): a file that would
  decode to hundreds of megabytes is refused before the decoder runs, and the
  source bytes are served instead.
- **A disk budget** (`PLAYHEADTV_IMAGE_CACHE_MB`, 256 MiB by default) swept in
  least-recently-written order, down to 80% of it. The directory lives next to the
  database (`<dbPath dir>/images`) but is disposable: wiping it costs re-encoding,
  never data, and the backup script copies the database and the key, not this.

The client opts in and the opt-in is what keeps it honest: without `?w=` and an
`Accept` that mentions WebP the route returns the source bytes untouched.
Re-encoding a JPEG the source already optimised makes it *bigger* (measured: 40 KB
against the 47 KB original for a full-size pass), so anything that is not a
browser — an MCP tool, a measurement script — gets exactly what the source holds.

#### Why the cover URL is signed

An `<img src>` cannot send `Authorization`, and that is the whole reason the first
version of this grid fetched sixty posters in JavaScript and held a blob per tile.
That worked, but it cost a fetch per tile, no `srcset` and no HTTP cache.

The listing therefore signs each cover **path** (HMAC-SHA256 with the same key the
credentials are encrypted with, six hours, `internal/api/imagesig.go`), and
`RequireAuth` accepts a valid signature for an image path with no session. What the
signature grants is one path: a signature copied onto another route, an edited one
or an expired one is a 401. With that in place the grid is a plain
`<img srcset sizes loading="lazy">` (`webui/src/lib/coverImage.ts`), the browser
picks the width from the layout, and the server renders exactly those widths.

The wordmark is the other half of the same idea and it happens at **build** time:
`npm run build` runs `webui/scripts/brand-images.mjs`, which emits the sizes the UI
uses (48, 96, 192, 384, 605 px) as 16-colour palette PNGs plus three square icons.
Palette PNG rather than WebP is a measurement, not a preference: this art is two
colours, and at 192 px the palette PNG is 5.7 KB against 12.3 KB for WebP at q80.
Nothing about the logo is resized at request time.

### What the screen does not do

It does not decide that something is a series. A source may hold a course — a
folder per module, video files inside — in a library typed as films, and report
every file as `Movie`. Grouping those by their folder would make this application
the authority on what a series is, from a heuristic on paths, and it would invent
series names the source does not have. The right place for that classification is
the source (a course is not a film, and the media server is what knows it); the
library screen shows what the source says, and says it plainly.

### Feedback

Filtering never blanks the grid: the page asks React Query to keep the previous
answer (`placeholderData`) and dims it while the next one loads, with the count
saying "updating…". The search box is debounced by 300 ms — before this, ten
keystrokes were ten requests and the grid flickered through nine answers nobody
asked for. The first load draws twelve skeleton cards.

The series rollup still groups the catalogue once per request (500 series over
15,000 episodes: ~70 ms) and joins the digests before aggregating, so
`episode_count` and `total_duration_ms` stay per-episode numbers instead of
multiplying by the number of airings or channels; its `airing` filter is a `HAVING`
because "the series airs" is a property of the group.

**What `airing=never` means here.** It reads the grid: the items with no entry in
the materialised window. That is not yet the same as "nothing can ever air this" —
an item inside a block whose budget squeezes it out airs in no window, and so does
one that is only eligible as filler of a pool whose rules are never used. Telling
those apart needs the authoring configuration, not the grid, which is phase 3 of
the issue; phase 1 says what is *not being shown*, and the copy on both pages says
so.

The openings a series reaches were the other half of that phase:
`GET /catalog-items/{id}/airings` and `GET /series/{source}/{id}/coverage` answer
them from the rotation actually in force (above).

## Scheduling model

Loosely inspired by ErsatzTV's Block Schedule + filler model
(PreRoll/MidRoll/PostRoll/Tail/Fallback), chosen over Tunarr's flat time
slots for finer control (a commercial only mid-block, a bumper only at the
edges):

- **`block`**: a reusable programming template — an ordered list of
  `catalog_item`s (`block_item`). A block's `block_item` rows are either
  curated by hand (the default, via `POST`/`PUT`/`DELETE /blocks/{id}/items`) or,
  when `block.collection_id` is set (a collection, see "Collections"), owned
  entirely by
  `catalogsync.ResolveDynamicBlocks`: it recomputes that block's membership
  against the current `catalog_item` table every time the catalog changes,
  sharing the matching query with `ResolveDynamicPools` (one evaluation per
  distinct collection). This is how a real 24/7 genre channel (e.g.
  "Comedy Movies") gets built: a dynamic `block` scheduled via one
  `schedule_item`, not a `filler_pool`/`filler_rule` misuse — `filler_pool`
  stays reserved for commercials/bumpers/station IDs (see below). The
  materializer treats a dynamic block differently from a manual one: instead
  of airing its item list once per `schedule_item` occurrence, it loops
  that list continuously (`internal/materializer/expand.go`'s
  `fillLoopingBlock`) to fill the entire window up to the next occurrence
  (or the materialized window's end for the last one), and every entry it
  emits is tagged `kind=program` — real programming, not filler. The block
  and channel filler rules apply per program, exactly as for a continuous
  item (see "Continuous schedule items and grid stability"): preroll before
  each program, postroll after it, midroll between two consecutive programs,
  tail for what is left before the next occurrence. A manual block plays its
  list per its own `list_mode` (see "Manual block list mode").
- **Series block items** (migration `0010`): `block_item.item_type` is
  `catalog` (one catalog item, as before, optional `trim_duration_ms`) or
  `series`. Type-specific data lives in the JSON `spec` column, so further
  kinds add a type value and a spec shape. A series spec is
  `{media_source_id, series_external_id?, series_title?, playback_order, seed,
  slice, slice_seed}`: the series is its media source plus external id (else
  title), `seed` makes shuffle/random reproducible and is never served, `slice`
  optionally narrows the series (below) and `slice_seed` makes its random
  sample reproducible (never served either). Series items live in
  manual blocks only (filler pools keep single items or criteria) and take no
  trim: every episode plays in full. `GET /series?q=` lists the catalog's
  series with episode count and total duration; block item responses carry a
  `series` view with the live episode count and total duration.
  **Slice.** `slice` defines the series' episode universe for the item: the
  materializer re-resolves it on every run, so it tracks the library, and the
  cursor, `amount`, `playback_order`, midroll and the rest all work on the
  sliced set exactly as on a whole series. An item without a slice airs the
  whole series, as before. Operators (all optional; none set means no slice):
  `seasons` (list) and/or `season_from`..`season_to` (a union), `exclude_specials`
  (drops season 0; superseded by the block's `include_specials`, see "Season 0
  (specials)" below, and still accepted), `episode_from`..
  `episode_to`, `skip_first`, `skip_last`, `first` or `last` (never both),
  `sample`. They apply in that order, each to what the previous left: season
  filter, episode range, skip, first/last, sample. Season and episode
  ranges are inclusive and go by real number, so gaps in the library's numbering
  are simply absent; a multi-episode file (`episode_number_end`) is in an episode
  range when any of its numbers is. `skip_*`, `first`, `last` and `sample` count
  files by position in the series' original order (season, episode), so a
  multi-episode file counts once. Episodes without a season number fall out of
  any season filter, and those without an episode number out of an episode
  range; they only take part in position-based operators. `sample` keeps N
  episodes chosen by a hash of (`slice_seed`, episode id), kept in original
  order: stable for a seed and barely moved by library changes; the seed is
  created with the slice and kept while the slice keeps sampling. Dynamic blocks
  and criteria items have no slice (they query `season_number`/`episode_number`).
  Validation (400): negative numbers, a non-positive count, a reversed range,
  `first` with `last`, `exclude_specials` with season 0 listed (or a range
  ending at 0 alone; a slice-internal contradiction, unrelated to the block option), and a slice that currently matches no episode. An empty
  slice object is no slice. `PUT /blocks/{id}/items/{item_id}` with `slice`
  replaces it (`{}` clears it); a changed slice restarts the item's cursor like
  a playback order change. `POST /series/slice-preview` (and MCP
  `preview_series_slice`) counts what a slice would leave
  (`episode_count`, `total_duration_ms`, `series_episode_count`) without storing
  anything; block item views carry the sliced count and duration. If a library
  change leaves the slice with no episode, the item is skipped like an empty
  series.
  A series item airs, per visit of the block rotation, the amount in its
  spec `amount` `{mode, count?, minutes?}`: `count` (N >= 1 episodes; 1 for an
  item created without an amount), `slot_end` (until its boundary, the next
  schedule occurrence reserving postroll or the end of the window, cycle after
  cycle, so items after it in the block never air; in a continuous block the
  rotation stays on it), `series_end` (the rest of the playback cycle in
  progress, then the rotation moves on and the next visit opens a new cycle; a
  `random` series, which has no cycles, airs as many episodes as it holds) or
  `duration` (a time budget of `minutes` per visit, see "A time budget per
  block item" below).
  The cursor is shared across visits, so one-episode visits walk the series
  across rotation loops, days and regenerations. The end of the slot always
  wins: an episode that would not end before it is not scheduled, the visit
  ends there and the block's remaining items do not air; a visit cut that way
  starts afresh (full amount) at the next gap. In a manual block a
  `count`/`series_end` visit hands over to the next item, and when the list
  ends it plays once or starts again per the block's `list_mode`. Midroll
  applies to episodes exactly as to catalog items (series items, criteria
  items and interleaved dynamic blocks alike, through the same
  `pickFiller`): one break between two consecutive episodes of a visit and
  one between a visit and the next item of the block (never after the block's
  last item), subject to the same fit rule (a break that fits is aired even if
  the next episode then does not, and the slot end always wins). Breaks carry
  no `source_block_item_id`, so the cursor rebuild never counts them as
  episodes. In a looping block (continuous item, dynamic block) a
  break goes between any two consecutive programs, episodes and plain catalog
  items alike, including across two visits. In a continuous block the entry completing a visit
  stores the unwrapped next rotation index and the others the item's own, and
  a regeneration whose kept head ends mid-visit counts the trailing adjacent
  entries still carrying the item's index to resume it. A spec without
  `amount` (stored before it existed; migration `0011` writes `slot_end` into
  them) is `slot_end`.
  Orders: `original` is season then episode
  (specials first, missing numbers last), `release_date` is premiere date
  (missing last), `random` picks any episode each time, `shuffle` plays every
  episode once per cycle in an order that is a hash of (seed, cycle, episode
  id) with the seed mixed with the channel id (two channels never shuffle
  alike); a new cycle never opens with the previous cycle's last episode. An
  episode a catalog sync adds mid-cycle is unplayed, so it takes its hashed
  place among the ones still to play; a removed one just leaves.
  No cursor is stored apart from `series_cursor.origin_ms` (per channel and
  item; moved to "now" by `reset-epg` and by a playback order change). Each
  `epg_entry` a series item produces records `source_block_item_id` and
  `series_cycle`, and every run rebuilds the cursor (cycle, episodes played in
  it, count) from those rows since the origin, so grid regeneration continues
  where it stopped. A slot that already started keeps the episode its row
  holds even if the catalog changed; later slots are recomputed. Slots that end
  before the origin (an occurrence under way when the item was added) are
  skipped without using up episodes. One cap (`maxSeriesEntries`, 20000)
  bounds the entries a single expansion emits; slots skipped before the origin
  and entries already over (before "now") do not count towards it (they have a
  separate, larger bound), hitting it logs a warning with the block item and
  channel ids. Series steps are O(1) (counters, not scans of the series), so a
  capped expansion of 1-second episodes completes in about a second.
- **`filler_pool`**: a named collection of filler content (commercials,
  bumpers, station IDs). **`filler_rule`** scopes a filler kind
  (preroll/midroll/postroll/tail/fallback) to a channel or a single block,
  drawing from a pool with a selection strategy (sequential/random/weighted);
  tail and fallback rules also carry `max_fit_attempts` (see "Block tail and
  the fill cascade").
  A pool's `filler_pool_item` rows are either curated by hand (the default,
  via `POST`/`PUT`/`DELETE /filler-pools/{id}/items`) or, when `filler_pool.collection_id`
  is set (a collection, see "Collections"), owned entirely by
  `catalogsync.ResolveDynamicPools`: it recomputes that pool's membership
  against the current `catalog_item` table every time the catalog changes
  (both push's `catalog-sync` handler and pull's `SyncOne` call it right after
  their own upserts/deletes), so a "genre X" pool always reflects whatever
  currently matches, with no manual re-run. A channel that should just be a
  24/7 loop of one genre needs no `block`/schedule at all — a dynamic
  `filler_pool` plus one `filler_rule` (`kind=fallback`, `scope_type=channel`)
  is enough, since `internal/materializer/expand.go`'s `fillFallbackGap`
  already drains a channel's fallback pool continuously to fill any window
  with no schedule covering it.
- **`schedule_item` target** (issue #100): an item names a `block_id` or a
  `collection_id`, never both and never neither (a table CHECK). A collection
  item is the shortest way to say "this rule, 24/7, in this order": it carries
  its own `playback_order` (the orders a criteria block item accepts) and needs
  no block, no block item and no wrapper of any kind. The materializer walks it
  as a single criteria item whose id is the schedule item's own, so
  `epg_entry.source_block_item_id` holds that id and the existing rebuild of a
  walk from its own rows works unchanged; its cursor lives in
  `schedule_item_cursor` (per channel and item — `series_cursor` and
  `block_cursor` both key on a block or a block item, with a foreign key to it).
  A reset or an order change moves that origin to "now", like every other walk.
  In `catalog_item` terms it airs "all matches" per visit, which for the single
  item of the loop is the whole collection, over and over.

- **`channel.loop`** (issue #103): `POST /channels` (and `PUT /channels/{id}` on
  a channel with no schedule) accepts `loop: {collection_id, playback_order}`
  and creates the supporting `schedule` (named `Loop · <channel>`) plus its one
  continuous collection item in the same request, answering
  `{channel, schedule_id, schedule_item_id}` so nothing is hidden and the author
  can graduate to a full schedule by editing what was created. A repeated
  identical create is a no-op that answers the same ids; a channel that already
  has a schedule is refused with a 409 instead of being silently replaced.

- **`schedule`** / **`schedule_item`** / **`channel.schedule_id`** (issue #7,
  the ErsatzTV Schedule/Playout split — see
  `docs/competitive-analysis/ersatztv.md` section 4): `schedule` is a
  reusable, named group of rules, not tied to any channel. `schedule_item` is
  one rule inside it — when a block airs, either weekly recurring
  (`days_of_week` + `start_time_local`, resolved against `channel.timezone` —
  the zone the channel names, never the server's; the zone database ships inside
  the binary, and an unresolvable name is warned about once, not applied
  silently)
  or a one-off absolute `start_at` (this is `schedule_entry`'s old shape,
  before this split, minus the `channel_id` it used to carry directly).
  A weekly item holds a *list* of weekdays (0 = Sunday .. 6, at least one, no
  duplicates, stored sorted as one comma-separated column and served as a JSON
  array) and one start time: "Thursday and Friday at 22:00" or "every day at
  18:00" is one row, one write and one grid reset. The materializer expands it
  into one occurrence per listed day, each following the usual overrun and
  boundary rules; a once or continuous item has an empty list. Items that
  already exist separately for the same block and time are not merged
  automatically.
  `channel.schedule_id` is which `schedule` (if any) drives a channel; the
  same `schedule` can be assigned to more than one channel — each one still
  materializes (and tracks) its own `epg_entry` rows independently, playing
  the "Playout" role ErsatzTV gives a separate entity (not needed here: the
  materializer's per-channel, fully-regenerated-window design already covers
  it — see "EPG materialization" below). A channel with no `schedule_id` at
  all relies solely on its channel-scoped fallback filler rule, same as
  today. The one piece of per-`Run()` bookkeeping the materializer keeps
  in-memory (`fillLoopingBlock`'s dynamic-block rotation cursor,
  `internal/materializer/expand.go`) is keyed by `channelID + "|" + blockID`,
  not just `blockID`, specifically so two channels sharing one `schedule`
  (and therefore one dynamic block) don't silently share loop position —
  the concrete instance of ErsatzTV's "channels may not have the same
  content playing at the same time" guarantee this project actually needed.

### Programming plan (export and import)

`GET /programming-plan` exports the whole grid as one deterministic JSON
document and `POST /programming-plan` applies one back (issue #101). This is the
answer to "the grid is a dependency graph, so authoring it object by object is
the reason a migration becomes a script nobody can reuse".

- The document carries no numeric ids, no credentials and no paths: a
  collection, block or schedule is referenced by name, a catalog item by media
  source name + external id. Two exports of the same instance are byte
  identical (collections by name, blocks by name, schedules by name, channels by
  number).
- An import resolves references in dependency order (collections → blocks →
  schedules → channels), matches objects by name (channels by number) and is
  idempotent: importing the same document twice changes nothing. `dry_run=true`
  returns the full report (`created`, `updated`, `skipped`, `rejected` with the
  reason) without writing. `on_conflict=update|skip|reject` decides what happens
  to an object that already exists; the default is `update`.
- A rejected object rejects the objects that depend on it, with the missing name
  in the reason, and the HTTP status tells the caller (`422` when anything was
  rejected). A dry run resolves the dependencies it would have created, so the
  report of a fresh instance is complete instead of a cascade of "not in the
  plan".
- The item lists of a block or schedule are a full replace, like their REST
  writing is: an import deletes the rows and writes the document's. Materialized
  rows that point at a replaced schedule item are detached first (`epg_entry`
  has no `ON DELETE` action), and the affected channels are regenerated at the
  end when anything was written.
- Filler pools, rules and break templates are NOT part of the plan yet: they
  hang off blocks by id and their own scoping is a second graph. A plan exports
  and imports programming only.

None of the above is ever read directly by a client. It's authoring input to
EPG materialization.

### A time budget per block item (issue #122)

A block is a rotation, and `amount` counted items: there was no way to say "this
show owns 30 minutes". So a fixed grid (a 30-minute sitcom strand, a
half-hour news block) had to be authored as one block per show plus one
`schedule_item` per slot — the grid lived in the schedule, outside the block,
and the strand's block-scoped break templates stopped matching (the workaround
was one cloned template per block).

`amount` gains a fourth mode, `{"mode": "duration", "minutes": N}` (1 to 1440),
for series and criteria items. The visit then has a **hard end of its own**:
`budgetEnd = min(visitStart + N, the visit's boundary)`, where the boundary is
the same one every other amount already respects (the next occurrence with
postroll reserved, the `duration_minutes` of issue #120, or the end of the
window). One manual block with six budgeted series items is the grid, and the
strand keeps its identity, so its bumpers keep working untouched.

- **Who owns the boundary.** The budget owns the *item*'s end; the occurrence
  boundary still owns the block's. When the budget runs past the boundary the
  boundary wins (`min` above), exactly as an item that does not fit is dropped
  today (issue #10): a schedule item's nominal start is never delayed.
- **The remainder is filled per item, not per occurrence.** That is the part
  that did not exist: after the visit, the block's own **tail** rule fills
  `cursor -> budgetEnd`, and the next item starts exactly on `budgetEnd`. Filler
  inside a 30-minute window is the normal case (8 minutes of bumpers after a
  22-minute episode), not a leftover. A tail rule that cannot fill the whole
  remainder leaves the usual short gap; the next item still starts on the
  boundary, so the grid does not drift.
- **An episode never straddles a budget, and the budget gives before the
  programme does (issue #127).** An episode starts only if it ends at or before
  `budgetEnd`; the visit then stops there and the tail closes the rest. Two
  things give way, in this order, so that the grid holds:
  1. **The midrolls inside the episode.** A cut episode carries the breaks
     between its segments, and those breaks are part of what has to fit: an
     airing that would end past `budgetEnd` because of a break drops that break
     (the last one first) and plays through the cut instead. This is the case
     that showed up in production — a 25-minute episode plus its three midrolls
     is 30 minutes and did not fit the 28 the budget had left, and dropping the
     breaks kept both the episode and the grid.
  2. **The episode's own tail, and only for the visit's first airing.** If the
     item does not fit even with no break at all, the first airing of the visit
     is cut at `budgetEnd` instead of airing whole: an item that aired nothing
     would leave its whole window to filler and push every following item late,
     which is exactly the drift this section exists to prevent. A later episode
     of the same visit is dropped as before — a 6-minute sliver of a show is
     worse than not airing it.

  Both are logged once per block item per pass (`warnBudgetSqueeze`) and
  reported as a `budget-fit` warning on `GET /channels/{id}/epg-warnings`,
  naming how many midrolls were skipped and how many seconds were cut, because
  the grid no longer says anything about a show that does not fit its slot:
  whoever authored the block has to see it, in the page where they author it
  and not only in a log they do not read (issue #132). The collector keeps the
  worst case per block item, since the warning path expands a week at a time. A **unit** (a programme with its preroll and
  postroll, in a continuous block) cannot be cut, so its first airing keeps the
  old tolerated overrun (`warnBudgetSlip`).
- **The break between two items belongs to the visit it closes (issue
  #127).** `emitSeries` airs a midroll between two episodes of the visit; the
  break that separates the visit from the *next item* of the block is its exit
  break, and it is reserved out of the budget **before** the episodes air:
  `contentEnd = budgetEnd - breakLength`, the tail fills `cursor -> contentEnd`,
  and the break occupies `contentEnd -> budgetEnd`. Without that reservation the
  break aired *after* `budgetEnd` and every visit overran by its length, so the
  whole grid slid 2-3 minutes per item.
- **Preroll, postroll and cuts are unchanged.** A cut episode takes the breaks'
  time inside the visit, and `segmenter.splitWithin` is what keeps that time
  inside the deadline (see the two steps above). The postroll of the *block* is still reserved before
  the occurrence boundary (issue #10), so a budgeted item's `budgetEnd` is
  already inside what the block can use and its own exit break needs no further
  reservation. A budget too short to hold the break and anything else stops the
  block there, as a break that does not fit before the boundary always did.
- **The budget is a deadline, so the break is resolved at it.** The exit break's
  template is picked at `budgetEnd` — the instant it airs, and where the
  block-scoped windows of issue #121 are evaluated — not at `contentEnd`, which
  is only known once the break's length is.
- **Resume needs nothing new.** `series_round`/`series_cycle` already rebuild the
  walk from the rows that aired, and a manual block's visit start is recomputed
  from the occurrence start on every run (the walk is deterministic from the
  block's first item), so the budget is `visitStart + N` on the regenerated run
  too. No column was added: `epg_entry` keeps what it has, and a kept head
  cannot strand a half-spent budget because the run recomputes it.
- **Preview agrees with the committed run** by construction: `?preview=true`
  calls the same `expandChannel`; nothing about the budget is time-of-run.
- **`count` stays exactly as it is.** A block that mixes `count` and `duration`
  items works: the counted visit hands over where it always did, the budgeted
  one hands over on its boundary. In a looping block (continuous item, dynamic
  block) a budgeted visit also ends on its budget and the tail closes it, so an
  endless walk keeps the same cadence instead of drifting.
- **Not in scope.** A budget on a plain catalog item (it has no episodes to
  stop between, so it would mean cutting it), cutting an episode to fit, and
  splitting a block item across slots.

## EPG materialization

A channel's assigned `schedule` (its `schedule_item` rows) + `block`/
`block_item` + `filler_rule`/`filler_pool_item` are expanded asynchronously
into flat `epg_entry` rows — concrete
`catalog_item` + `start_at`/`end_at` pairs — by a background process:

- Triggered immediately on any write to a scheduling table (schedule
  change → regenerate affected channels).
- Rolled forward on a timer so a window always stays materialized ahead of
  "now", independent of writes. The window is 48h by default and configurable
  with `PLAYHEADTV_EPG_WINDOW` (a Go duration such as `72h`, between 1h and
  720h; an invalid value is logged and ignored). A hosted deployment may want
  it longer: it is how long a client can play with no backend (see "Client
  offline cache"). The materializer horizon and `GET /epg/meta`'s `window_ms`
  both come from it.
- Implemented as an in-process goroutine/queue in the Go server — not a
  Cloudflare Cron/Queue, since the backend is a normal long-running process
  either way (self-hosted or cloud-sync), not a Worker.

This is the one non-trivial computation in the whole backend, and it never
runs on a request path. A run is bounded by a generous overall timeout and each
channel by its own 30 s budget; a channel's rows are rewritten (delete and
inserts) in one transaction, so a timeout or failure leaves its previous
materialization intact.

### Overrun policy (issue #10)

A `schedule_item` occurrence's nominal start is a hard boundary the
*previous* occurrence's content is never allowed to push past — the
"delay the next occurrence" behavior this project started with was replaced
by "stop before end": a manual block's program items (and any `midroll`
between them) that don't fit before the next occurrence's nominal start are
dropped, in playback order, down to zero items if even the first one alone
doesn't fit — there's no client-side support for trimming a single item
mid-playback, so dropping whole trailing items is the only lever available.
`postroll` (the block's sign-off) always plays in full and is reserved for
up front: its duration is picked before the item loop runs, so items stop
early enough to leave it room, rather than being computed after and
potentially pushed past the boundary itself. This only applies when a real
next occurrence exists in the current materialization window — the window's
own end (`windowEnd`) is just how far this particular run happened to
compute ahead to, not a commitment the schedule made, so the last occurrence
in a window plays out in full exactly as before (the next `Run()` picks up
the continuation). A dynamic (looping) block never had this problem to begin
with — `fillLoopingBlock` already stops exactly at the boundary by
construction (a program unit that does not fit whole before it is not aired,
after giving up its breaks: see "The breaks give before the programme" below).

A schedule item can impose that boundary on itself with
`duration_minutes` (migration `0031`): see "A window that ends by itself"
below for how it enters this same policy.

### A window that ends by itself (migration `0031`, issue #120)

`schedule_item.duration_minutes` (`1..1440`, nullable) is how long an
occurrence claims the channel. Before it, an item had a start and no end: it
aired until the **next occurrence of the schedule**, so "this window runs from
21:00 to 21:30" could only be authored by planting a second item at 21:30
pointing somewhere else — a closer item that owned content it should not, and a
guide that showed three items where the operator authored two windows.

- **One boundary, not two.** The self-imposed end goes through the same
  machinery as a next occurrence: `occurrence.NominalEnd` is filled in
  `buildOccurrences`, and `expandChannel` takes the earlier of it and the next
  occurrence's nominal start. The overrun policy above (#10) then applies
  unchanged — trailing items that do not fit are dropped, `postroll` is
  reserved for up front, the tail fills up to the end and a residue is reported
  as usual. A duration that let an item overrun would be worse than no duration
  at all, so a length longer than the distance to the next occurrence is clamped
  by that occurrence and logged, never overlapped.
- **Where it is allowed.** `weekly` and `once` only: `continuous` is the layer
  that fills gaps and has no window of its own, so a duration on it is refused
  (`400`, and the same rule in `create_schedule_item`). Missing/NULL is the
  behaviour every item had before this column existed, which is why the
  regression test (`TestExpandChannel_NoDurationKeepsTheWholeItemList`) asserts
  the exact times of the same input without it.
- **What it replaces.** The 21:00–01:00 night strand no longer needs the weekly
  item planted at 01:00 whose only job was to make the 21:00 one stop: it is one
  item with `duration_minutes = 240`. `source_schedule_item_id` already tags the
  entries, so `GET /epg` and the client need no change.
- **Not the same as a block-item budget.** A duration ends the *schedule item's*
  airing; how a block spends that time is still its own list (a whole program
  that does not fit gives up its breaks first and is dropped only when the
  programme itself is too long, never trimmed to fill: issue #147, below).

### The breaks give before the programme (issue #147)

A unit — a programme with its preroll and postroll, and the breaks inside it —
is aired only if the whole of it fits before the limit it has to respect (the
boundary of its slot, or a budget). That rule alone turned the end of a slot
into a run of idents: on the channel this was written from, the last unit of a
night needed 29.3 minutes with its two breaks and the slot had 26.8, so the unit
was dropped **whole** and the tail filler covered twenty-six minutes — with
twenty-four-minute episodes in the very same block, and a warning that read "no
whole programme fits the end of its slot" while a programme plainly did.

`breakLoop.unit` now sheds before it drops, cheapest part first, and only ever
takes time off the **breaks** — the programme is never shortened by this path:

1. **The breaks inside the episode**, last one first, through the same
   `splitWithin` the budget uses. The episode plays on through the cut, so it
   airs whole with fewer midrolls than authored.
2. **The unit's postroll**, when even a break-free episode does not fit with it.
3. **The unit itself**, when the programme does not fit before the limit even
   with no breaks at all: the slot is the tail's, as before.

The preroll and the break owed before the programme are not shed: they decide
*when* the programme starts, and the episode is planned from that instant, so
moving them would re-plan the visit. What a visit gave up is reported as
`breaks-shed` on `GET /channels/{id}/epg-warnings` (block, the worst visit's
midroll count, how much filler it was, how many slots of the window), because
the guide shows a programme airing with one break and cannot show that three
were authored.

The third outcome this shedding left — a **piece** of the programme, either a
`block.tail_policy` of `cut` airing the next programme's first minutes or a
budget trimming the last episode — is gone (issue #162). A programme airs whole
or does not air at all, so a slot's leftover has two outcomes, never three: a
whole programme, or the tail. What a boundary may take from a block is breaks,
never minutes of a programme; the policy and `auto_fit` are described under
"Never air a truncated programme" below.

Note for anyone touching the loader: `storage.scan` maps a row by the snake case
of the struct field name and **ignores `db:"…"` tags**, so a field named
`TailPoli` scans nothing from a `tail_policy` column — silently, with a zero
value.

### Season 0 (specials) of a block (migration `0023`)

`block.include_specials` (REST/MCP `include_specials`, default `false`) decides
whether the episodes of season 0 of a series can air from the block. Off, they
are left out of everything season-based the block selects: a dynamic block's
matches (title and interleaved orders), its criteria items and its series items.
Only an episode of a series with `season_number = 0` is concerned: movies, items
without a series (even an episode with season 0 and no series title) and
episodes with no season number are never affected. A manual block's plain
catalog items are explicit picks and are not filtered.

- **Where it is applied.** The materializer owns the filter: `loadSeriesRuns`
  passes the option to `series.Episodes` / `blockitem.Episodes` (series items,
  criteria items, interleaved dynamic walks), and `loadChannelInput` drops the
  special `block_item` rows of a dynamic block played by title (those rows hold
  the block's resolved membership, which still lists the specials, as does
  `GET /blocks/{id}/items`). The filter runs before a series slice, so `first 5`
  counts the remaining episodes.
- **Existing blocks.** The migration column default turns the option off for
  every existing block: their specials leave the guide at the next
  regeneration. Past entries already on air are not rewritten.
- **Cursors.** Changing the option keeps every cursor (`series_cursor`,
  `block_cursor`), like a catalog change does: the set of episodes grows or
  shrinks and the walk continues from its persisted position; an episode
  that left the set is simply not found any more. (A slice change, by contrast,
  restarts the item's cursor.) The write triggers a regeneration. On
  `PUT /blocks/{id}` an omitted `include_specials` keeps the stored value.
- **`exclude_specials`.** The series slice flag is superseded by the block
  option (specials are out by default). It is still accepted and still drops
  season 0 when the block includes specials; the two never conflict.
- **Open question: an explicit season 0.** A slice that names season 0
  (`seasons` containing 0, a `season_from` of 0, or a `season_to` of 0 with no
  higher start) is honored even when the block does not include specials: the
  explicit selection wins over the default (`series.NamesSeasonZero`). A range
  that only happens to cover 0 (`season_to: 3` alone) does not name it, so
  season 0 stays out. This is the implemented choice, flagged for the maintainer
  to confirm; the alternative is to make the block option an absolute gate.
- **Counts.** Block item views (`series.episode_count`, criteria
  `match_count`) and `POST /series/slice-preview` (optional `include_specials`,
  default off) report what the block would air. The query previews
  (`POST /catalog-items/preview-criteria`, `GET /collections/{id}/preview`, which
  the dynamic block editor shows) describe a query, not a block, and still count
  season 0.

### Manual block list mode (migration `0015`)

`block.list_mode` says what a manual block does when its item list ends:
`repeat` (the default for a new block) starts again from the first item,
`once` airs the list a single time. It describes the content, so it applies the
same whether the block is scheduled with a time or as a continuous item. A
dynamic block has no mode (it always loops its matches by its own rules);
the API serves `list_mode` on manual blocks only and rejects it on a dynamic
one with a 400, as it does any value other than `repeat`/`once`. On
`PUT /blocks/{id}` an omitted `list_mode` keeps the stored one (the rest of the
PUT stays a full replace); the web UI and MCP `create_block`/`update_block`
expose it the same way.

- **Timed item** (weekly or once): with `repeat`, every lap of the list starts
  from the first item and the block keeps airing until the next occurrence (the
  window's end when there is none). The overrun policy is unchanged: an item
  that would not end before the next occurrence (minus a reserved postroll) is
  not scheduled, which ends the block, and the `tail` filler takes what is left.
  Midroll goes between consecutive items, including from the last item of a lap
  to the first of the next. A `repeat` block that runs up to the window's end
  has no postroll yet (it has not ended). Each occurrence restarts the list at
  its first item, so a regenerated occurrence is identical and no rotation
  position is stored for it; series items keep their own persisted cursors
  across laps, occurrences and runs. `once` is the behavior from before the
  setting: one pass, then tail/fallback.
- **Continuous item**: the rotation already wrapped indefinitely, which is now
  `repeat`. With `once` it airs the list a single time and then the channel's
  fallback filler takes over; the rotation position persisted in
  `epg_entry.rotation_next` is the unwrapped index, so `len(items)` means "the
  list has been played" and survives runs and restarts (`reset-epg` plays it
  again).
- **Series items** inside a repeating list behave as in a looping block: a
  `count`/`series_end` visit airs its amount and the walk moves on to the next
  item, a `slot_end` visit stays on the item until the boundary (items after it
  never air), and the cursor carries across laps. `maxSeriesEntries` still
  bounds what one item emits.
- **Guards.** A lap that airs nothing (an empty block, only empty series, items
  without a positive duration) ends the block instead of looping, items with a
  non-positive duration are skipped in a repeating list, and one occurrence
  emits at most `maxRepeatEntries` (20000) entries. A scheduled `repeat` block
  none of whose items can air raises the `repeat-empty` epg warning
  (`GET /channels/{id}/epg-warnings`).
- **Migration.** Every existing block becomes `repeat`. The migration also
  fills `block_list_mode_review` with the manual blocks that have items and are
  referenced by a weekly or once schedule item (their grid may now differ: a
  list shorter than its slot used to end and now starts over). They are logged
  at startup and served by the read-only `GET /blocks/list-mode-review`
  (`[{block_id, block_name, schedules: [{schedule_id, schedule_name}]}]`, only
  blocks still `repeat` and still timed). Writing `list_mode` on the block (or
  deleting it, or making it dynamic) settles its review; the web UI shows a
  notice on the blocks list and on the block editor with "Play once" / "Keep
  repeating" buttons. A rename does not settle it.

### Continuous schedule items and grid stability

A `schedule_item` with `recurrence_type = continuous` has no time: it is the
base layer of a channel, airing in every span the timed items leave (and
rotating through its block, whole programs only, with a residual too short for
the next program handed to the channel's fallback rule). At most one per
schedule, enforced by the API (`409` otherwise). A timed item still starts at
its nominal time; the continuous item resumes right after it where its
rotation left off.

The channel and block filler rules apply to a continuous item (and, the same
way, to a dynamic block scheduled with a timed item) around each *program*, a
catalog item or an episode of a series/criteria item:

    [preroll] program [postroll] [midroll] [preroll] program [postroll] ...

- **preroll** before each program, **postroll** after it, **midroll** between
  two consecutive programs (after the postroll, before the next preroll), none
  before the first program of a span or after the last one.
- A program is aired as a *unit* with its preroll and postroll (and the
  midroll owed before it) only if the whole unit ends before the span does, so
  no filler is left orphaned at a boundary.
- **tail** only covers what is left of the span when whole units no longer fit
  (before the next timed item or the window's end); the channel's fallback rule
  then fills whatever the tail leaves. A manual block under a timed item is
  unchanged.
- Fillers are whole pool items chosen by the existing rule resolution (block
  scope over channel scope) and selection strategies. There is no limit on how
  much filler may sit between two programs beyond what the rules impose;
  `GET /channels/{id}/epg-warnings` reports `filler-ratio` when the longest
  items of the preroll, midroll and postroll pools add up to more than 50% of the
  shortest program of the block.
- Guards: a program or filler with a non-positive duration airs nothing, and
  one fill emits at most `maxLoopEntries` (50000) entries, so near-zero lengths
  cannot spin; `maxSeriesEntries` still bounds series and the channel/run
  timeouts still apply.

Changed behavior: a dynamic block under a timed item used to air the preroll
once at the top of the occurrence, no postroll/tail, and a midroll only between
series episodes. Already-materialized grids keep that shape until the
materializer next regenerates the channel (the normal run, or any schedule/
filler edit); there is no data migration.

The persisted position after a program or filler is on the entries
(`rotation_next`), and a kept head that ends in the middle of a unit is resumed
exactly: the last kept entry's kind (preroll, program, postroll, midroll) says
which part of the unit is still owed.

A channel whose schedule has a continuous item is not fully regenerated on
every run. The materializer keeps the rows already materialized that start
before `now + freeze margin` (3h by default, `PLAYHEADTV_EPG_FREEZE_MARGIN`
overrides it, exposed as `freeze_margin_ms` in `GET /epg/meta`) and only
recomputes what starts after, continuing from the end of the last kept row.
The rotation position is persisted on the entries themselves
(`epg_entry.rotation_next`, the block-item index the next program takes), so
it survives runs and restarts and never depends on in-memory state. Channels
with only timed items keep the full-window regeneration described above.
A gap inside the kept head (nothing on air, or a hole between two kept rows)
is not preserved: the run drops the kept rows from the hole onwards and
regenerates them from the current schedule.

`POST /channels/{id}/reset-epg` force-resets one channel: it discards the
materialized future and the entry on the air, clears the persisted rotation
(it restarts from the first block item) and regenerates synchronously. It is
the way a change inside the freeze margin takes effect early. The web UI
exposes it on the channel list behind a confirmation dialog.

Schedule edits trigger the same reset automatically, for every channel they
affect: creating, updating or deleting a schedule item resets every channel
using its schedule, and assigning, swapping or clearing a channel's schedule
resets that channel (REST and MCP alike). The reset runs synchronously inside
the request, like the endpoint above, and waits at most for a materializer run
already in progress (they share one mutex). Catalog-only changes (sync,
catalog edits) never reset; they keep the freeze margin.

### Base schedule (migration `0024`)

A channel may reference a second schedule, `channel.base_schedule_id`
(nullable, next to `schedule_id`, never the same schedule: validated by the
REST and MCP writes and by a `CHECK`). Exactly two layers exist:

- the **pinned** layer is the channel's `schedule_id`, expanded exactly as
  described above (timed items, overrun policy, its own preroll/midroll/
  postroll/tail);
- the **base** layer is the base schedule, which plays real programming
  (its own blocks, its own filler chain, any recurrence including a
  continuous item) in every gap the pinned layer leaves, in place of the
  continuous item and plain fallback filler.

The pinned layer always wins. The base is expanded over the whole window as
if it ran all the time underneath, by the same code as any schedule, with a
selection state of its own, and the pinned layer then takes from it what falls
in the spans it leaves empty (the spans that used to go to
`fillFallbackGap`). Nothing about the base is stored per channel: what airs at
an instant is a function of the stored configuration, so a full-window
regeneration is deterministic and the base continues, when a pinned occurrence
(with its postroll and tail) ends, at the position it would have had anyway,
not where it left off.

Taking a span from the base (`baseGapFiller` in `expand.go`):

- entries inside the span are used as they are;
- a program that began before the span continues from where it is: its entry
  starts with the span and `item_offset_ms` says how far into the file;
- a program running past the span's end does not air at all, so the pinned
  occurrence starts on time and no fragment reaches the guide: its remainder
  never plays in that span, and a piece of it is the fragment issue #162
  retired. The span goes to the fallback filler below; the last span of the
  window is not a boundary, so the airing that runs past it is kept and the
  next run continues it;
- a program with less than a minute of it left in the span is dropped, and
  so is any preroll/midroll/postroll/tail that is not wholly inside the span;
- what the drops leave empty goes to the channel's fallback rule (whole
  fillers that fit), and the base layer's own holes (a timed base schedule
  with no continuous item) are filled by that rule too. Filler is thus only
  what the base does not cover.

The configuration warnings follow the same rule: with a base schedule a slot's
leftover that the base airs is not an `unfilled-slot`, and only a span the base
itself leaves empty before the next pinned item is reported (a channel fallback
rule silences it, as without a base). The channel's "no fallback filler" notice
then speaks of time the base schedule does not cover.

With no base schedule nothing changes. With one, the pinned schedule's own
continuous item does not air in the gaps (the base owns them), and the
continuous item whose rotation is persisted for grid stability is the base
schedule's, so the freeze margin applies to the base layer. Known limits: the
persisted rotation position is that of the last base entry before the frozen
head's end, so when that end falls inside a pinned occurrence the base
programs hidden under it are walked again from there; a series or criteria
item walked by both layers (the same block in both schedules) shares its
cursor, which is rebuilt from the entries that aired.

Authoring: the channel's Deco tab in the web UI has an optional "Base
schedule" select; the MCP tools are
`assign_channel_base_schedule` and the `base_schedule_id` field of
`update_channel`. The client reads only the materialized guide, where base
entries are ordinary `program`/`preroll`/... entries, so it needs no change.

### Watermark (migration `0025`)

A channel and a block may each carry a watermark: a small image the client
draws over the player. It is a client-rendered overlay (the backend never
transcodes), so a watermark is configuration the backend stores and resolves
and the client paints.

**Settings.** One `watermark` row per owner (`owner_type` channel or block;
no row means the default of the level). Every owner has a `mode`:

- `inherit`: a block uses its channel's watermark; for a channel it means none.
- `disable`: no watermark. For a block, none while its programs, and the filler
  that decorates them, are on air.
- `override`: the owner's own image and options.

A channel is therefore "on" only in `override` with an image; the web UI shows
it as Off/On. Options (same at both levels): `position` (`top_left`,
`top_right`, `bottom_left`, `bottom_right`; default `bottom_right`),
`opacity_pct` (0-100; default 70) and `size_pct` (percent of the player's
height, 2-40; default 8; the image keeps its aspect ratio and is never wider
than 40% of the width).

**Image.** Uploaded by the web UI or the MCP tool, inside the JSON body as
base64 (`image_base64`), PNG, JPEG or WebP only, at most 1 MiB decoded. The
type is decided by sniffing the bytes (`http.DetectContentType`), never by an
extension or a declared type, so an SVG (a document that can carry script) or
anything else is rejected (`415`, too large `413`). The bytes are stored in
the database. Every upload gets a fresh `image_id`, the immutable identity of
the bytes and of their URL, `GET /watermarks/{image_id}/image`, served with its
content type, `Cache-Control: private, max-age=31536000, immutable`, an `ETag`,
`nosniff` and a `default-src 'none'; sandbox` CSP. A device token may read it
(like `/epg` and `/channels`). Deleting a channel or a block deletes its row
and with it the image; `DELETE .../watermark` clears one explicitly.

**Resolution (per guide entry, in the backend).** `GET /epg` and the
epg-preview carry on each entry that has one a `watermark` object
`{image_id, position, opacity_pct, size_pct}`, omitted when none applies (so a
guide with no watermark configured is byte-identical to before). The entry's
block is that of the schedule item that produced it
(`epg_entry.source_schedule_item_id`):

1. a block in `override` with an image: its own;
2. a block in `disable`: none;
3. a block in `inherit` (or with no row), and an entry with no schedule item
   (a channel fallback): the channel's, if it is on.

Filler (preroll, midroll, postroll, tail) carries the source schedule item of
the program it decorates, so it follows that block whatever the scope of its
filler rule; only an entry with no source (a channel fallback in a gap) takes
the channel's directly. A block `override` with no image yet resolves to none.
A grouped tail carries the watermark of its first clip. The base schedule's
entries are ordinary entries of the base schedule's own items, so they resolve
by their block like any other.

**Why per entry, not a channel plus block table.** The client already holds
exactly the on-air entry and reads only the guide; resolving server-side
keeps the rule in one place, adds one optional object to an array it already
downloads, needs no second request and no new cache table, and the entry
JSON in the offline cache simply carries it (`scheduleCacheSchemaVersion` is
4, moved for the channel logo). The cost is a little repeated JSON per entry, small next to the titles
and art tags.

**Compatibility.** The `watermark` field is optional on every entry. An older
client ignores it; a newer client against an older backend sees none and draws
nothing. Neither can fail, so `buildinfo.APIVersion` is not bumped.

**Client.** `WatermarkOverlay` (`client/lib/widgets/watermark_overlay.dart`)
is a child of the player's `Stack` above the video and below the loading
spinner, the OSD, the EPG and the dimmer. It listens to the player's
`_watermarkNotifier`, a `ValueNotifier` set from the on-air entry's
`program.watermark` wherever `_currentIndex` takes a value
(`_syncWatermark`), never `setState`, so a program change never rebuilds the
video widgets. It is pointer-transparent and never focusable, so no 6-button
flow is affected. Its margin is scaled with `UiScale` (`context.ui`) and its
size is relative to the player's height. It is not shown on the gap slate
(the notifier is cleared when a hold starts), not while a channel loads
(cleared on a channel switch) and not on the mosaic previews (the mosaic does
not use the widget). The image comes from the art cache, keyed by its URL: the
syncer prefetches the images of the cached entries (with the device token, a
few small files) after each refresh, and the overlay falls back to one
download when it is not on disk; a failed download, a missing image or an
undecodable file means no watermark, never an error. A settings change reaches
the player with the next guide refresh; a refresh that leaves the on-air
program in place does not redraw it, so the new settings show from the next
program on.

**Authoring.** Channel Deco tab: a "Watermark" section (Off/On, then image,
corner, opacity and size only when On). Block editor: a "Watermark" select
(Inherit the channel's / No watermark / Use its own) that reveals the same
controls only for "Use its own". Each section saves with its own button. MCP:
`get_channel_watermark`, `set_channel_watermark`, `clear_channel_watermark` and
the same three for a block (`get_block_watermark`, ...); the image goes in
`image_base64`. The watermark is deliberately its own resource, not fields of
`PUT /channels/{id}` and `PUT /blocks/{id}` (full replaces that would clear it
on every unrelated edit and carry a multi-hundred-KiB body).

Known limits: one watermark image per owner (no per-program, no animated
image); the size is relative to the player area, not to the letterboxed
picture inside it; changing a watermark does not reset the grid, so it takes
effect at the next guide refresh and program change.

### Channel logo (migration `0027`)

A channel may carry a logo: the image the playback client draws **in place of
the channel name**. It appears in the guide's channel column and details panel,
the legacy OSD/banner/mosaic, and the new desktop-web and phone UI (Watch OSD,
nav now-playing card, top-bar channel line, agenda headings, rail/Channels rows,
channel strips, and the phone on-air/Guide/Channels lists) — a self-hosted
installation shows its own channel brands instead of plain text. It is not the
watermark's sibling twice over: there is no position, opacity or size, because
the client lays the logo out in the layout it already has.

**Storage and identity.** Three columns on `channel` (`logo_image_id`,
`logo_content_type`, `logo_image`), not a table of their own: a logo can never
outlive its channel, deleting the channel deletes it, and no join is added to
the channel read every client does. `channelColumns` (in `internal/api`,
`internal/materializer` and `internal/mcpserver`) selects `logo_image_id` and
never the bytes, so listing channels stays cheap.

**Routes.** `PUT /channels/{id}/logo` takes `{"image_base64": "..."}` (PNG,
JPEG or WebP, at most 1 MiB decoded, sniffed by content — the same rules and
the same helpers as a watermark, `SniffImage` in `internal/api/image.go`; SVG
is refused as a document that can carry script); `image_base64` is required,
unlike a watermark's, since an upload without an image would only re-stamp the
row. `GET /channels/{id}/logo` returns
`{channel_id, image_id, content_type, updated_at}`; `DELETE /channels/{id}/logo`
clears it; `GET /channel-logos/{image_id}/image` serves the bytes with
`Cache-Control: private, max-age=31536000, immutable`, an `ETag`, `nosniff`, a
`default-src 'none'; sandbox` CSP, and accepts a device token (that is how the
playback client reads it). Uploading and clearing are authoring, so they need
an app_user session, exactly like the channel itself.

**Cache-busting is the id.** Every upload writes a fresh `logo_image_id`, which
`GET /channels` exposes as `logo_image_id`, and that is what the client turns
into the image URL. The art cache never revalidates a file it already has, so a
URL that changed with the image is what makes replacing a logo visible at all;
the previous id stops resolving (`404`).

**Client.** `PlayheadChannel.logoImageId` carries it; `PlayheadApi.channelLogoUrl`
builds the absolute URL; the syncer prefetches one file per channel into the art
cache **with the device token** next to the posters and the watermarks, so a
channel watched offline still draws its logo. `ChannelLogo`
(`client/lib/widgets/channel_logo.dart`, an `ArtImage` with the backend's
headers) is drawn across those surfaces through `channelLogoNode`; channel rows
reserve a fixed logo slot so names stay aligned, and a channel without a logo
keeps its number/name or a muted channel icon as fallback.

**In the guide's channel column** the row reads `number [logo] name`: a small
number (13 px, muted, fixed width), a fixed 92x44 logo slot, then the name at
15 px, clipped with an ellipsis (the row keeps the `epg-channel-name-<id>` key).
The number is deliberately smaller than the name — it is the row's address, not
its identity — and shrinking it is what buys the logo the height it needs to be
recognisable. The slot has a fixed width instead of shrinking to the image:
logos arrive in whatever aspect ratio they were uploaded in (square brand marks
next to 16:9 wordmarks), and a box that followed each one would start the name
at a different x on every row. The logo is centred inside the slot and keeps its
own ratio (`BoxFit.contain`), so a square and a wide mark take the same room and
the names line up. A logo that is not on disk yet and cannot be downloaded
leaves the slot empty; the name is drawn either way, it no longer stands in for
the logo.

**In the OSD header** the logo takes the name's place and the leading guide-art
badge is dropped, since drawing the same image twice in one line is noise. A
channel without a logo is unchanged there: guide art plus the upper-cased name.

**On the mosaic** the tiles name their channel the same way, through one
function (`channelTitle` in `client/lib/widgets/mosaic_frame.dart`): a channel
with a logo draws the logo where `number — name` would be — the placeholder of a
tile that has no art, and the phone column's rows — and a channel without one
keeps the text. The featured tile is the exception, below. The tile's art is never replaced: a logo stands in for the
name, not for a picture. On the phone's column the row drops the number column
and the name, and keeps what is on air underneath, since a program title is not
the channel's name. A logo that cannot be loaded falls back to the text the tile
would otherwise print, never to an empty tile.

**The featured tile draws no logo.** It is the one cell with a picture in it,
and it keeps `number — name` on its plate, the label it always had. Two
reasons, in the order they were learned: a logo over the moving picture reads as
a logo on top of the channel, and the featured cell is where the mosaic's own
preview lives, whose composition is still the least reliable surface in the
client (see "The mosaic's featured-tile preview"). A logo is not worth either;
the ring and the phone's rows, with nothing playing under them, still trade the
name for it. `featuredLabel` therefore never calls `channelTitle`, and the space
a logo used there is not reserved.

The logo is *fitted* into a box, never drawn at its own size inside a maximum
one. A channel logo is a wordmark — 2:1 to 4:1 wide, 512x177 is a typical
upload — so a max-height box keeps the intrinsic size of the file and the mark
came out as a 139x48 speck in a 230 px tile. The placeholder gives it 86 % of
the cell's width and 72 % of its height (`FittedBox`), which fills the width for
a wordmark and the height for a square mark, and scales in both directions. The
featured label and the phone row size it the same way, just smaller.

**Web UI.** The logo is uploaded in the channel's Deco tab
(`webui/src/components/ChannelLogoSection.tsx`: preview, save, replace, remove,
PNG/JPEG/WebP up to 1 MiB) and drawn in the EPG page's channel column. Both go
through `webui/src/lib/storedImage.ts`, which fetches the bytes with the session
token and hands back an object URL — an `<img src>` cannot send that header — and
revokes it on change. Storing the id in the cached channel JSON is
why `scheduleCacheSchemaVersion` moved to 4 (an older file is recreated and
refilled by the next sync).

**Authoring.** MCP: `get_channel_logo`, `set_channel_logo` (image in
`image_base64`) and `clear_channel_logo`. There is no web UI section for it yet.

Known limits: one raster image per channel (no SVG, no animated logo, no
per-program logo); the client scales it to fit a fixed height, so a very wide
wordmark and a square badge share the same box; it is not drawn on the mosaic
tiles or in the OSD's recent-channel cards, which keep their text names.

### Deco tab

A channel's decorative behavior is authored in one place, the **Deco** tab of
the channel page (`?tab=deco`). It is a composition over existing resources,
not an entity: no table, no endpoint, no MCP tool of its own.

- **Common controls**, always visible and all optional: Base schedule (the
  channel's `base_schedule_id`, saved with `PUT /channels/{id}`), Watermark
  (`WatermarkSection`, its own resource) and Fallback filler (one
  channel-scoped `fallback` filler rule: picking a pool creates or repoints
  it, "None" deletes it). A new channel has none of the three and plays its
  schedule with an empty gap where nothing is scheduled.
- **Advanced**, collapsed unless the channel already has rules beyond the
  plain fallback: it embeds `ChannelFillerRules` (per-kind rules, scope,
  selection strategy, position, several pools, break templates) and links to
  the global Filler pools and Filler rules pages. The decision lives in
  `webui/src/lib/deco.ts` (`hasAdvancedRules`): any per-kind rule of the
  channel, any rule of a block in its schedule, several fallbacks, or a
  fallback with a non-default strategy or fit attempts. In that last case the
  simple control defers to Advanced instead of hiding options it cannot show.
- **Block overrides** stay in the block editor (watermark select, block-scoped
  rules); the tab only points at it.

The Settings tab keeps the channel fields and the pinned schedule, with a
pointer to Deco instead of the base schedule and watermark controls.

### Block tail and the fill cascade (migration `0017`)

What a slot (a timed occurrence, or the continuous item's stretch before the
next timed item) airs is decided in layers, each covering only what the one
before left:

1. **Items**: the block's own content, whole items only, never cut short (a
   manual block per its list mode, a dynamic block or continuous item looping).
2. **Tail filler**: the resolved `tail` rule (block scope over channel scope)
   fills `[end of items, next occurrence)` with `kind=tail` entries. This
   applies to manual blocks, dynamic blocks and the continuous item alike.
3. **Fallback**: the channel-scoped `fallback` rule fills whatever the tail
   left, up to the next occurrence.
4. **Gap**: with no rule that applies (or nothing in the pool short enough),
   the rest has no `epg_entry`.

A tail or fallback fill picks whole pool items. `filler_rule.max_fit_attempts`
(1 to 20, default 1, validated on write with a 400, ignored by the other
kinds) says how many candidates in a row it may reject for not fitting before
giving up on the rest of the span:

- A rejected pick is replaced by another candidate: the next ones in order for
  `sequential`, a draw without replacement for `random`/`weighted`. The fill
  keeps going with whatever fits while time is left; the attempts bound
  consecutive misses, not the number of items aired. With 1 it stops at the
  first miss.
- Skipped candidates do not use up a `sequential` rotation slot: the rotation
  advances past the item that actually aired, and a stretch in which nothing
  fits leaves it where it was. Consequence: with 1 attempt, a sequential pool
  whose next item is longer than every residual never rotates past it; raise
  the attempts to let shorter items through.
- A residual shorter than the shortest item of the pool is not attempted at
  all. The cost of attempts is bounded by the limit, and the 50000-entry cap
  per fill still applies.

Tail entries stay `kind=tail`, so the guide hides them and `group_tail=1`
groups a run of them whatever block produced it. The guide/OSD attribution cap
for a tail (30 minutes) is unrelated and unchanged. The last timed occurrence
of a manual block has no next item, so its tail runs to the end of the
materialized window; the next regeneration continues from there.

`GET /channels/{id}/epg-warnings` reports `unfilled-slot` for a block whose
slot can end with a minute or more that nothing covers (items, tail and the
channel fallback considered, a real next timed item required). It expands a
week of the stored configuration read-only to find it, and is informational:
the web UI shows it in the channel guide next to the other block warnings.

The mirror case is `tail-filler` (issue #108): the leftover **is** covered, by
the tail, and the guide has no way to say so — which is how a channel ends up
airing twenty minutes of 30-second idents at midnight with nothing on the page
or in the log calling it filler. The expansion records each stretch the tail
filled when it reaches `tailRunMin` (5 minutes), with the number of items, and
the warning names the longest one per block. Below it a run reads as a normal
break between programmes. Both warnings come from the same walk and the same
sinks (`channelInput.Residuals`, `.TailRuns`), so they cannot disagree about how
much of a slot the block filled: if the count of covered minutes plus the
residual does not add up to the leftover, one of them is wrong. A long run is
also the authoring signal that nothing in the pool fits: the tail is doing what
it was told with the items it has.

### Never air a truncated programme (issue #162)

The `cut` policy aired a piece of the programme that did not fit, and `cut` is
retired. Two minutes of an episode is not television, and the guide could not
even say it was a fragment: the entry reads as a two-minute programme.

So a programme airs **whole or does not air at all**, and a slot's leftover has
two outcomes, never three:

1. **A whole programme with its full break set**, while it fits.
2. **The same programme with fewer breaks**, when it fits alone but not with its
   breaks: the in-episode midrolls go, last one first (`splitWithin`), and the
   programme airs whole. This is `breaks-shed`. It holds on every path that walks
   a block: the looping unit (`breakLoop.unit`), a pinned occurrence, and a
   duration visit's own budget.
3. **The tail**: the block's tail filler covers the leftover with whole pool
   items, the channel fallback takes whatever the pool cannot, and
   `tail-filler`/`unfilled-slot` report it.

`block.tail_policy` decides only between covering that leftover and leaving the
hole:

- `filler` (the default, and what every block did before the column existed):
  the tail covers it with whole pool items, however many short ones it takes.
- `skip`: nothing covers it. The grid keeps the hole (players hold the last frame
  or idle until the next item) and `unfilled-slot` reports it, which is the
  honest version of the same picture.

A row that still stores the retired `cut` reads as `filler` and reports
`tail-policy-retired`, naming the block: the fragment it used to author no longer
airs, and editing the block is what stops the warning. The column keeps the value
and its CHECK constraint so old rows and old JSON bodies round-trip, and
`block.tail_cut_limit_ms` is dead for the same reason — nothing reads it. Writing
`cut` through the API or the MCP tool is a **400** carrying the reason, instead of
storing a value that no longer means what it says.

`block.auto_fit` (migration `0040`, off by default) lets the materializer go one
step further than "the programme that does not fit loses its own breaks": it may
also give up the pending midroll before the next programme, and it may give up
the block's postroll sign-off — never the preroll, which is what opens the block
— when that is what fits one more whole programme. The block then ends on the
programme instead of after it, and `breaks-shed` says so. The programme is never
what gets traded: the setting trades breaks for programming, not programming for
a fragment.

**A block that airs mostly filler is reported** (`filler-share`). The measure is
the slot the block really got: minutes of programme, minutes of filler and the
slot's own length, taken from the same walk that collects the other warnings
(`channelInput.Occupancy`, filled per occurrence). The threshold is 40% of the
slot's airtime and the message carries the numbers — programme, filler, slot, how
many programmes aired and how much filler each of them took — plus what to
change: shorter breaks, `auto_fit`, or a longer window. A slot that airs **no**
programme is not reported by it: `tail-filler` and `unfilled-slot` already say
that, and repeating it would bury the case this warning exists for, a block that
has a programme to air and cannot fit the next one.

This is also why a duration budget no longer trims the episode it cannot hold:
an episode that does not fit even without its breaks does not air, the tail
covers up to the budget end, and `budget-fit` names it. `segmenter.trimAtCuts`,
the primitive the retired `cut` and #141's `trim` shared, is gone with them.

### Break templates (migration `0018`)

A `preroll`, `midroll` or `postroll` filler rule inserts one pool item at a
program boundary. A **break template** replaces that single item with an ordered
list of steps, for example `[single bumper from pool A] -> [fill 4 min from
pool B] -> [single bumper from pool C]`. The plain rules are the degenerate
one-step case and are neither migrated nor rewritten: with no template in play
the expansion is the same code path with one part per break.

Model: two tables, `break_template` (scope `channel`/`block`, `scope_id`,
`kind` in preroll/midroll/postroll, `name`, `position`, `window_start_local`,
`window_end_local`, `subject_series`) and `break_template_step` (`position`,
`step_type`, `filler_pool_id`, `selection_strategy`, `target_ms`,
`max_fit_attempts`). Rows rather than JSON on `filler_rule` because a step
references a pool (a real foreign key, so a pool in use cannot be deleted from
under a template, as for rules), the steps are edited and ordered individually,
and each step id keys its own sequential rotation. A step is:

- `single`: one item drawn from the pool by the selection strategy, exactly as a
  plain rule does (an empty pool or a non-positive duration skips the step);
- `fill`: whole items of the pool until `target_ms` is filled, through the same
  `fitPicker` as the tail and fallback fills, so `max_fit_attempts` applies and a
  skipped candidate keeps its rotation slot. The target is a fixed length chosen
  by the author, never derived from the slot. What no candidate fits stays
  unfilled (the break is a little shorter); items are never cut short.

Limits (400 on write, REST and MCP share `internal/breaktemplate`): 1 to 10
steps, `target_ms` 1 to 3,600,000, `max_fit_attempts` 1 to 20, every pool must
exist, a name up to 100 characters. A `fill` step emits at most 1000 items per
break (`maxFillStepParts`).

**Precedence** at a boundary of kind K for a block (`resolveBreak`), with the
instant the break would air and the channel's timezone in hand:

1. a template whose **daypart window** covers that instant (migration `0032`,
   issue #121), the block's own before the channel's: an open window is a
   presentation the author turned on for that part of the day, so it outranks
   configuration that says nothing about time;
2. otherwise the ladder that existed before windows: the block's own
   configuration beats the channel's (block template, then block rule), and
   only then the channel's (template, then rule);
3. within one step of that ladder, a template beats a plain rule of the same
   kind, and the lowest `position` wins among equals;
4. across those, the **series filter** of migration `0038` (issue #163): within
   one step of the ladder a template that names the boundary's series beats one
   that names none, and `position` decides only among templates of the same
   specificity. See below.

So with no window anywhere, a block rule still beats a channel template and a
block template beats everything at channel scope; while a channel window is
open it covers the blocks airing inside it, which is what lets one night
template serve a strand authored as one block per show instead of one cloned
template per block. `tail` and `fallback` are not boundary kinds, take no
template and have no window: a tail rule is "whatever closes the slot" and its
pool is already scoped.

Emitted entries keep the hidden kinds (`preroll`, `midroll`, `postroll`); no new
entry kind exists, so the `epg_entry.kind` constraint, the 30-minute guide
attribution, `group_tail` and the OSD behave as before. Each part is its own
entry, back to back; in the continuous and dynamic loops every part carries the
break's rotation position (the program and all parts of its postroll carry the
position after it), so a resume reads the last row.

Block length: breaks may lengthen a block; the tail still absorbs the remainder
to land on the next slot. A unit (`[mid][pre] program [post]`) airs only if all
of it, template parts included, fits before the limit; a manual block under a
timed item reserves the whole postroll break before the next occurrence, as it
does for a single postroll, and a midroll or preroll break that does not fit
stops the block's content.

Resume (grid stability, continuous items): a kept head can end between two parts
of one template break, which cannot say which steps are owed. When the last
kept row is a preroll/midroll/postroll governed by a template, the kept head
grows to the end of the contiguous run of break rows that follow it
(`extendKeptThroughBreak`), so the whole break the previous generation laid down
stays as it was and the generation resumes from a stage that owes whole breaks
only. Plain single-item breaks never need this. As with any pool, a
regeneration restarts the in-memory sequential rotations (accepted v1 limit).

Cost and bounds: the `filler-ratio` warning counts a template's worst case (sum
over steps of the longest pool item for a single step, the target for a fill step
that some pool item can fit). The 50,000-entry cap of a looping fill counts every
part, since each is an entry; it is checked per unit, so one unit can overshoot
by at most 3 breaks x 10 steps x 1000 parts. Measured on a week of one channel
with 3-minute programs, a midroll template of single + 4 min fill + single and a
20,000-item pool: about 9,000 entries in 10 ms (sequential), 13 ms (random) and
120 ms (weighted, which scans the pool per pick).

REST: `POST/GET /break-templates`, `GET/PUT/DELETE /break-templates/{id}` (a PUT
replaces the template and its steps); MCP: `create_break_template`,
`list_break_templates`; web UI: Break templates (list and step editor).
Break templates cover the boundaries between programs; the breaks inside an
item, between its segments, are the next section.

### Series filter on a break template (migration `0038`, issue #163)

A break used to be scoped to a channel or a block and to nothing else, so a
bumper that names one series ("Estamos de volta com Pokemon") could only be
wired to the whole block or the whole channel. On a block that airs more than one
series it then aired at every series' break, and one block per show was the only
way out.

`break_template.subject_series` is a JSON array of series keys, `'[]'` by
default and `'[]'` meaning "every boundary". One entry matches either
`catalog_item.series_external_id` or its `series_title` (trimmed,
case-insensitive, `domain.SeriesRef.MatchesSeries`), because the media sources do
not all send an external id; an item without a series — a film, a special —
is matched on its own title. Empty entries, duplicates and blanks are dropped and
the list is capped at 20 names of 200 characters on write.

The match is against the programme the boundary **belongs to**: the one about to
air for a preroll, the one that just ended for a postroll and for a midroll (a
midroll with nothing behind it, the first programme of a span, falls back to the
programme ahead). Inside a split programme every segment is the same item, so the
in-episode midroll uses the programme being split (`planBreaks` reads it from
`prog.CatalogItemID`).

The series of an airing comes from `channelInput.CatalogSeries`, one entry per
catalogue item the channel can air, read in the same row as the duration
(`catalogDurationCache`) and threaded to `pickBreak` as `end, next` series refs.
A walked series item answers from its `spec` instead, since its episodes are not
chosen until the walk runs and they are all one series.

Filtering the **template** rather than a step is deliberate: steps run in order,
so a filtered step beside an unfiltered fallback step would air two bumpers back
to back at the boundary where the filter matches. One winner per boundary, as the
ladder already guarantees. Plain `filler_rule`s are not filtered: they stay "the
one item that closes the slot".

REST and MCP share the field (`breaktemplate.Input.SubjectSeries`); the web UI
offers a chip list with the tenant's series as suggestions (`GET /series?q=`) and
the list page shows the filter per template.

**Which side of the boundary is read** (migration `0039`, issue #165).
`break_template.subject_on` is `'ended'` (default, and the meaning of every row
written before the column) or `'next'`. A break always sits between two
programmes, and which one a bumper names is a property of the bumper: "estamos de
volta com X" names the one that ended, "a seguir, X" names the one that has not
started yet. The filter compares against the side it names
(`BreakTemplate.SubjectRef`), so an up-next clip can be scoped to a series at all.

- **Unknown side means no match.** A boundary can have nothing on the next side:
  the postroll that closes a block reserves its length before the walk decides
  what follows, and so does the postroll a fill leaves owed — both pass a zero
  ref. A named template then does not match, and the boundary keeps the
  unfiltered template of the same scope, exactly like a subject miss. Failing
  closed onto the generic bumper beats guessing the wrong programme.
- **Where the next programme is known.** Between two items of a block
  (`midBreak`), at a budgeted visit's exit break, at the preroll of a block's
  first item, and between the episodes of a series visit (the next episode is the
  same series). Inside a split programme both sides are the programme being
  split, so a next-side filter reads the show, not the item after it.
- **One field, one winner.** `subject_on` decides which programme the filter
  reads; it never adds a second template to a boundary. Two templates that both
  match still resolve by specificity and position, as before.
- **Validation.** `subject_on` without `subject_series` is refused on write: a
  side that filters nothing is a field that looks like it does something.
  Interfaces: the editor's "Match the series of" picker next to the chips, and
  the list page prints `Next: X` when the side is not the default.

### Daypart on a break template (migration `0032`, issue #121)

`break_template.window_start_local` + `window_end_local` (`"HH:MM"`, both set or
both nil, read in `channel.timezone`) limit a template to a part of the day. A
template with no window applies always, which is every row written before the
columns existed, so nothing changes where nobody sets one.

- **Semantics.** The start is inclusive, the end exclusive, and a start later
  than the end **wraps over midnight** — 21:00 to 01:00 is the case the feature
  exists for. `start == end` is refused on write (a zero-length daypart says
  nothing) and nothing else is: the window is a plain local-time interval, not a
  schedule, so it needs no duration and no weekday.
- **Why a window instead of a "strand" object.** A night strand authored as one
  block per show (the only way to write a fixed 30-minute grid) used to clone its
  three templates onto every block — six blocks meant 18 rows to keep in sync,
  and every reshuffle multiplied them — or lose its identity to the channel's
  template. One windowed channel template covers all of them.
- **Resolution is per break, not per occurrence.** `pickBreak(at)` resolves the
  template at the instant the break would air, so one block occurrence spanning
  a window boundary uses each template on its own side, and the continuous
  item's 24/7 gap does too. Both templates keep their own fill pickers and
  sequential rotations while a source moves between them.
- **Filler-ratio warning.** With more than one template able to win during a
  day, the warning counts the worst candidate of the scope level that wins
  (block's when it has any of the kind, the channel's otherwise), so it still
  reports an upper bound instead of one arbitrary template.
- **Not in scope.** Windows on `filler_rule` (the tail rule is "whatever closes
  the slot", and its pool is already scoped), a "block group" object, and
  per-weekday presentations.

### Items played in segments (migration `0020`)

One catalog item can be played in segments: cut at some offsets, with the
midroll break of its block (or channel) between consecutive segments. Where to
cut is a separate concern (the cut-point time model); this section is the
mechanism.

Model, in `epg_entry`:

- `item_offset_ms INTEGER NOT NULL DEFAULT 0` (`>= 0`): where in the catalog
  item the entry starts playing. It plays for `end_at - start_at` from there, so
  a segment's own span is its duration and may be shorter than the item's.
  Every entry that is not a later segment has offset 0.
- `split_group TEXT` (NULL for an entry that is not a segment): the same opaque
  value on every segment of one airing of an item, derived from the airing
  itself — `splitGroupFor` (`internal/materializer/cuts.go`) builds
  `<channel>|<item>|<airing start ms>`. It must not be the writing pass's entry
  id: every pass that rewrites part of a grid re-plans the airing from its own
  start and invents new ids, so an id-derived group changes whenever a pass
  crosses the airing (a `reset-epg` that keeps the aired head, a head that
  stops between two segments) and the guide then draws one program twice — the
  aired segments keep the old group and the rewritten ones carry the new
  (issue #119, measured on a live grid: 61 such airings in one day, and the
  future grid always clean, because a pass that writes a whole airing stamps
  one group on all of it). The breaks between segments are ordinary `midroll`
  entries and carry no group; a segment is a `program` entry like any other.
  A group written by an older build is repaired in place by the next pass
  (`healSplitGroups`, one read per channel per pass, no write when the groups
  already agree).

Why an explicit group and not "consecutive entries of the same item separated
only by hidden breaks": the same item can legitimately air twice in a row (a
one-item repeating block), and a window or a client cache that starts at a
later segment would have no way to tell a continuation from a new airing. The
key makes the tie survive any slicing of the rows. The offset alone is not
enough either: a later segment has offset greater than 0, but an airing the
window cut at its start looks the same.

`GET /epg` (raw and enriched, `group_tail` or not) and the MCP `preview_epg`
add both fields, omitted when they have no value (offset 0, no group), so the
payload and the `ETag` of a guide without segments are unchanged. A segment is
enriched from its item like any entry (`duration_ms` is the item's length).

Materializer (`internal/materializer/cuts.go`):

- `CutPlanner` is the seam: `PlanCuts(CutItem{CatalogItemID, DurationMs, ChannelID, BlockID}) []int64`
  returns the ordered offsets at which a break goes (none = the item plays
  whole). The default planner never cuts (the server installs `RuleSetCuts`) (`Materializer.SetCutPlanner`). The result is normalized (sorted,
  de-duplicated, nothing within `minSegmentMs` (1s) of an end or of another
  cut, at most `maxCutsPerItem` (20)), and a cut whose break resolves to
  nothing (no midroll configured, empty pool) is skipped, so a planner can be
  naive. It must be deterministic for the same item.
- `segmenter.split` turns the planned program entry into segments plus breaks:
  the first segment keeps the entry's id and fields, the others copy them with a
  fresh id, their own span and offset, and the break between two segments is
  `pickBreak` of the midroll source (plain rule or break template). Every place
  that emits a program calls it: the manual block list, the continuous and
  dynamic loops (inside the unit, between preroll and postroll) and series
  episodes (both walks).
- The space the breaks add is taken from the slot like any other break: each
  caller checks the whole span against its limit (overrun policy, unit-must-fit,
  strict series fit), and the entry caps count every part.
- Resume (continuous items): a kept head that ends between the segments of one
  item cannot say how much of the item has aired, so it grows to the end of the
  last segment of that item (`extendKeptThroughSplit`, after the break
  extension). Series cursors are rebuilt from the rows with offset 0 only, and a
  count visit counts an episode at its offset-0 row and treats later segments
  like midrolls.
- The real planner is `RuleSetCuts` (see "Cut points"); the seam is also what
  the tests plug a fixed planner into.

Client playback of a segment: `ChannelEntry.itemOffset` is the entry's
`item_offset_ms`. Every controller created for the entry seeks to the offset
plus whatever it joins in the middle of (`_createController`: a tune-in inside
the segment, or a resync after running behind), and the transition timer fires at
the segment's end (its own `end_at - start_at`), not at the item's. The
dual-controller design needs no new mechanism: seg1, the break and seg2 are three
consecutive units, so while the break plays the preload creates a second
controller on the same file, seeked to the resume point, and the normal
crossfade brings it in. The outgoing segment keeps playing the film past its cut
for the length of the 800 ms crossfade (the stream is not trimmed); that is
accepted rather than worth a stop timer. The offline cache stores both fields (`scheduleCacheSchemaVersion` 2).

Guide and OSD: the guide (`buildGuideCells`, client and web UI, same cases)
draws the segments of a group as ONE program: a cell from the first segment's
start to the last one's end, whose entry is the first segment (title, art, the
OSD's announcement key), with the later segments and the breaks between them
absorbed. "Live", focus, navigation and the OSD's progress (wall clock over the
merged span) all work on that cell. A window that holds only a later segment
shows that segment as a program of its own. Everything else, the tail cap
included, is unchanged for items without segments.

### Cut points (migration `0019`)

A break template airs at a program boundary. Cutting inside an item needs two
things: a way for an `epg_entry` to start at an offset into its item, and a
rule for where the cuts fall. This section is the second, the **cut-point time
model**: `internal/cutplan` (pure: no storage, clock or randomness) plus the
stored, authored `cut_rule_set`. The materializer reads the stored sets through
the `CutPlanner` seam (see "Wiring" below).

Rule set: scoped like a `filler_rule` (`channel` or `block`, `scope_id`, `name`,
`position`; a block's own set beats its channel's, then the lowest `position`,
see `cutplan.PickSet`). One table, `cut_rule_set`, with the rules as a JSON
`config` column (`domain.CutConfig`): they have no foreign keys and are always
read and written whole. The config is an ordered `rules` list, an optional
`default` strategy and set-wide `guards`.

Rule selection: the first rule whose selector matches the item wins. A selector
is `kinds` (movie/episode/other, empty = any), a duration range
`[min_duration_ms, max_duration_ms)` (0 = open) and `has_chapters` (unset = any;
an item has chapters when it has at least two, i.e. a boundary after 0). No
matching rule: the set's `default` strategy, or no cut at all when there is none.

Strategies (the `type` of a rule's `strategy`):

- `interval`: every `every_ms` from the start (1 minute to 24 hours);
- `percentage`: at each of `percentages` (above 0, below 100, ascending) of the
  duration;
- `offsets`: at the explicit `offsets_ms`;
- `phased`: ordered `phases`, each `every_ms` until its end, the last running to
  the end of the item. A phase cuts at its own start plus multiples of its
  cadence (so "every 40 min until the last 20 min, then every 5 min" on a
  150-minute film gives 40, 80, 120, then 135, 140, 145). Bounded phases end
  with `until_ms` (from the start) or `until_before_end_ms` (from the end), all
  of the same kind, strictly ordered, so phases cannot overlap and the order
  never depends on the item's duration;
- `chapter`: `roles` `after_intro` (the end of the item's first Jellyfin
  `Intro` media segment when it has one, see "Media segments" below; else the
  chapter boundary after the first chapter named
  intro/opening/prologue/cold open/teaser, else after the first chapter when it
  ends within 10 minutes) and `middle` (the chapter boundary
  nearest the middle, or the middle itself when none is within the tolerance),
  snapped within `snap_tolerance_ms` (5 minutes by default);
- `none`: an explicit "do not cut".

Any rule's `snap_tolerance_ms` also moves the cuts of the non-chapter
strategies onto the nearest chapter boundary within that distance, once the item
has chapters.

Guard rails (set-wide `guards`, overridable field by field in a rule's own
`guards`; 0 takes the default): `min_segment_ms` (3 minutes) between cuts and
to the edges, `min_from_start_ms` and `min_from_end_ms` (3 minutes), and
`max_breaks` (10, at most 50; the earliest are kept). Cuts are sorted,
de-duplicated and thinned in that order, so an item too short for them gets no
cut. The output is a pure function of the rules, the item's kind and duration
and its chapters and media segments: regenerating the guide never moves a break.

Fallback chain: a `chapter` strategy that finds no intro segment or chapters (or
none of its roles resolves) uses its own `fallback` (a percentage, interval, offsets, phased
or none strategy), else one built-in cut at 50%: an item is never left uncut
for lack of data unless the author chose `none`. A fallback result thinned to
nothing by the guard rails is not retried; an item that is too short stays
uncut.

Validation (400 on write, REST and MCP share `internal/cutruleset`): at most
20 rules, bounds and ordering of every strategy, stray fields for the type,
phases (1 to 5, ordered, non-overlapping, same bound kind), a selector whose
minimum is below its maximum, and a rule that an earlier rule already covers
completely ("rule 3 can never match: rule 1 ...").

Consumption contract: `cutplan.Planner` adapts a stored set to
`CutOffsets(item domain.CatalogItem, durationMs int64) []int64` (ordered offsets
into what airs, empty for none; `durationMs` is the occurrence's effective
duration after a block's trim). Chapters and media segments come from
`item.Chapters` and `item.Segments`, which the catalog list queries leave empty:
a caller that wants chapter or segment cuts loads them first, otherwise the
planner takes the no-data path.

Wiring (`internal/materializer/rule_cuts.go`, installed by `cmd/server`):
`RuleSetCuts(db)` is the `CutPlanner` backed by the stored sets. Each time the
materializer loads a channel's input it asks the planner for a snapshot
(`BeginPass`): the tenant's sets are read once (one small query, none = no
planner, so a tenant without sets pays nothing and generates exactly what it
did before), and the snapshot answers `PlanCuts` per item: `cutplan.PickSet`
chooses the set for the airing's channel and block, the catalog item's `kind`
(and its stored `chapters`, only when a rule can use them: a `chapter` strategy,
`has_chapters` or a snap tolerance; and its stored `media_segments`, only when a
rule has the `after_intro` role, `cutplan.UsesSegments`) is read once per
distinct item per snapshot, and `Plan.CutsMs` is returned. An item no set governs is not looked up at all.
A failed lookup is logged and the item is not cut; materialization never fails
on it. Chapters are persisted by the pull sync (`catalog_item.chapters`), so
chapter strategies work on a synced Jellyfin library.

`Plan.Source` says what decided the cuts: `rule` or `default` (a non-chapter
strategy), `segment` (a chapter strategy resolved a cut, at least `after_intro`,
from an Intro media segment), `chapter` (resolved from the chapters alone),
`fallback` or `builtin` (a chapter strategy found neither), `none`. The preview
and the web UI show it per sample ("via the intro segment").

Media segments (migration `0021`, `catalog_item.media_segments`): a JSON array
of `{type, start_ms, end_ms}` (types `intro`, `outro`, `recap`, `preview`,
`commercial`), exposed by `GET /catalog-items/{id}`, MCP `get_catalog_item` and
the push sync input as `segments`. NULL means never looked up, `[]` looked up
with none. The planner uses the first Intro (by start) that has a positive
length, starts inside the item and ends before its end; the cut is its end and
is not snapped to chapters. The pull sync reads them from Jellyfin 10.10+
(`GET /MediaSegments/{itemId}`, one request per item, no bulk endpoint), bounded
because of that: only for a tenant with a cut rule that has `after_intro`, only
movies and episodes, at most 2000 items never looked up per sync plus a rotating
window of 200 already looked up (so a large library is refreshed over several
syncs), four requests at a time, a 60 second deadline for the phase, and the
phase stops at the first sign of a server without the API (401/403/404/405/501
before any success) or after five failures in a row. Whatever was not looked up
keeps its stored value; a missing API, a failure or an item without segments
never fails the sync. A rule set created after the last sync gets its segments
from the next sync (periodic or manual). The segment calls were exercised
against a fake server; they have not been run against a real Jellyfin.

Every write to a rule set (REST create/update/delete, MCP `create_cut_rule_set`)
triggers the materializer like a break template does. It is a normal
regeneration: a timed channel is regenerated whole, while a continuous channel
keeps the head frozen by the freeze margin (and an item already started or
split inside it), so a changed set takes effect from the first airing after the
head.

REST: `POST/GET /cut-rule-sets`, `GET/PUT/DELETE /cut-rule-sets/{id}` (a PUT
replaces the set) and `POST /cut-rule-sets/preview` (rules plus a sample item:
kind, `duration_ms`, optional chapters and media `segments`; returns `cuts_ms`, `segments_ms`, the
matching `rule_index`, `source` and notes, storing nothing); MCP:
`create_cut_rule_set`, `list_cut_rule_sets`, `preview_cut_plan`; web UI: Cut
rules (list, rule editor and a live preview for sample items).

### Authoring endpoints (item editing, previews)

- `PUT /blocks/{id}/items/{item_id}` with `{position?, trim_duration_ms?}`
  (at least one): `position` is the 0-based target index, the block's
  positions are rewritten contiguous (0..N-1), `trim_duration_ms` must be
  positive; an absent/null field is left unchanged. 400 on a bad value,
  404 on unknown block/item, 409 on a dynamic block. Triggers a (debounced)
  regeneration like the other item writes.
- `PUT /filler-pools/{id}/items/{item_id}` with `{weight}` (positive
  integer): manual pools only, 409 on a dynamic pool.
- `POST /catalog-items/preview-criteria` with a condition tree as the body
  (or `{"collection_id": "..."}`; same validation as a collection's query): returns
  `{match_count, total_duration_ms, sample}` where `sample` is up to 20
  matching catalog items ordered by title. It uses the same matching clause
  (`catalogsync.Query.Where`) as dynamic block/pool resolution and persists
  nothing.
- `GET /channels/{id}/epg-preview?start&end` (epoch millis, both optional,
  same overlap filter as `GET /epg`): a dry-run of `reset-epg`. It runs the
  materializer's own loader and expansion (`Materializer.PreviewReset`) from
  the stored configuration as if the grid were reset now (rotations from the
  start, no freeze margin) and returns the entries in the same JSON shape as
  `GET /epg`. Nothing is written: `epg_entry` and `epg_revision` are
  untouched. Entry ids are throwaway, and random/weighted filler picks may
  differ from a later real reset. It takes `group_tail=1` like `GET /epg` (the
  admin guide uses it); the clips of a run cut by `start`/`end` are the ones
  inside the window, since a preview has no stored rows to complete it from.
- `GET /channels/{id}/epg-warnings`: problems in the channel's stored
  configuration that leave parts of its grid silently empty, as
  `[{kind, block_id, block_item_id?, message}]` (empty list when none). Today:
  `criteria-error` (a criteria item or dynamic block whose query fails to
  evaluate), `series-error` (an unreadable series spec), `filler-ratio` (the
  fillers configured between two programs of a continuous item or dynamic block
  can exceed half of its shortest program; informational), `budget-fit` (a
  duration amount's budget cannot hold the programme it was given, so the visit
  gave up midrolls, ended without airing the episode at all, or — for a unit,
  which is never shortened or dropped past the boundary — slipped past it; the
  message names what the budget took and what to change), `tail-filler` (no whole
  programme fits the end of a slot, so the tail covers five minutes or more
  there; the message names the longest run and how many items it took. A block
  whose `tail_policy` is `skip` reports less of it, because `unfilled-slot`
  reports the hole instead), `breaks-shed` (a programme airs with fewer breaks
  than authored, because that is what fitted), `filler-share` (a block's slot is
  more than 40% filler, with the programme, filler and slot lengths in the
  message) and `tail-policy-retired` (a block still stores the retired `cut`
  policy; it behaves as filler until the row is edited).
  It runs the
  materializer's own loader, which also logs each such item as an error with
  its ids; the item airs nothing until fixed. The admin guide shows them next
  to the other block warnings, and `preview_channel_grid_reset` returns the same
  list as `warnings`.

  Cost (issue #135): normally nothing. Every materialization pass already loads
  the channel, already knows which visits it had to squeeze (`budget-fit`),
  already collects the stretches its slots were left with (`unfilled-slot`) and
  the ones the tail covered (`tail-filler`), because the expansion that writes
  the grid is the one that fills the `warningSinks` — `channelInput.Budget`,
  `.Residuals` and `.TailRuns`. The pass publishes that list
  (`publishWarnings`) keyed on the
  `epg_revision` it just bumped, so a read is a map hit — one row for the
  revision. `Trigger` (which every authoring write calls) drops the entries, so
  the list an operator sees after saving describes the configuration they saved,
  and the revision catches anything that misses the trigger within one tick.

  A channel the pass did not reach (it failed, or the run budget cut it off) has
  no published entry, and neither has a tenant that was never materialized: the
  read then computes the list, loading the channel and expanding
  `residualScanWindow` — a week, because a shorter horizon could miss a weekly
  item entirely and report nothing. Both paths assemble the answer through
  `channelWarnings`, one definition, so a published list and a computed one
  cannot drift apart. Nothing is written either way.

  What decided the cost was not the horizon but the query plan of the series
  load: `ORDER BY id` on `catalog_item` is satisfied for free by
  `idx_catalog_item_tenant_id (tenant_id, id)`, so the planner picked that index
  and read every row of the tenant instead of the few dozen of the series
  (15,554 rows, ~440 ms per series item on a network filesystem; 16 series items
  made `/epg-warnings` take minutes). `series.AllEpisodes` and
  `blockitem.Episodes` sort the rows in memory instead, which keeps the query on
  the partial indexes `idx_catalog_item_series_ext` / `idx_catalog_item_series_title`;
  `TestEpisodesQueryUsesTheSeriesIndex` pins the plan. Any new catalog query that
  wants a partial index should avoid an `ORDER BY` the tenant index can satisfy,
  or it will read the whole tenant.
- MCP equivalents: `update_block_item`, `update_filler_pool_item`,
  `preview_criteria`, `preview_channel_grid_reset`.

### Collections (migration `0014`)

A `collection` is a tenant-scoped, named, reusable catalog query: `id`,
`name`, `description`, the condition tree (`query`) and timestamps, and
nothing else. Dynamic blocks (`block.collection_id`), dynamic filler pools
(`filler_pool.collection_id`) and criteria block items (`collection_id` inside
`block_item.spec`) reference one by id; there are no inline queries any more.
Playback order, amount, interleave settings and seeds stay on the block or
item, so one collection can be played in different orders by different users.
Names are labels, not unique (the migration names a collection after its
first owner, and a block and a pool may share a name); `tenant_id` leads
`idx_collection_tenant_name`, `idx_block_collection` and
`idx_filler_pool_collection`. `block_item` has no `tenant_id`, so the
expression index `idx_block_item_collection` (on
`json_extract(spec, '$.collection_id')`, partial to criteria items) leads with
the collection id; the usage query joins `block` to filter by tenant. The
foreign keys are `NO ACTION`, the safety net behind the API's 409; the API
also checks that a referenced collection belongs to the tenant (a collection
of another tenant is indistinguishable from a missing one: 404/400).

Source of truth: once an owner has a collection, the collection is the only
query it evaluates. The old `criteria` columns (`block`, `filler_pool`) and
the embedded `query` of a criteria item's spec are **deprecated**, kept and
never dropped in this version: they are the pre-migration snapshot, the way
back from a failed migration, and are no longer updated (editing a collection
does not touch them). They are read only while `collection_id` is NULL, i.e.
for a row still held for review. A block or pool counts as dynamic when
`collection_id IS NOT NULL OR criteria IS NOT NULL` (the API exposes
`dynamic`, `collection_id` and `collection_name` and never `criteria`);
reverting one to manual through the API clears both. They go in a later
version.

Migration (`catalogsync.MigrateToCollections`, at startup after
`MigrateLegacyCriteria`, inside the 30-minute upgrade budget): every dynamic
block, filler pool and criteria item without a collection gets one. Owners are
taken in a stable order (tenant, name, id; blocks, then pools, then criteria
items named "<block> - item N") and owners whose canonical trees (`Query.JSON()`
equality, so child order matters) are identical within a tenant share ONE
collection, named after the first. For every owner the matched set of its
stored query ("before") is compared with the collection's ("after", signatures
of the ordered ids, evaluated once per distinct query) and the stored collection
text is read back and checked against the compared tree; any mismatch, or a
stored query that does not parse, applies nothing, keeps the owner on its stored
query and records a `criteria_migration_review` row (counts, differing items;
`owner_type` is now `block`, `filler_pool` or `block_item`), exactly like the
legacy review. Writes go in transactions of 200 owners; it is idempotent and
re-runnable (only owners without a collection are looked at, an existing
collection with the identical tree is reused) and logs progress. Legacy-format
rows (the pre-tree shape) are skipped: they stay held until their proposal is
applied. `POST /criteria-migration-review/apply` (`{owner_type, owner_id,
query?}`, MCP `apply_criteria_review_proposal`) creates or reuses a
collection from the proposal (or the query sent, required when a legacy value
has no translation) and points the owner at it; the legacy snapshot stays.

`ResolveDynamic` groups the dynamic pools and blocks by collection and
evaluates each distinct collection once per pass, however many blocks and pools
use it (`ResolveCollection` does the same for one edited collection). The
materializer reads a dynamic block's query with a join on the collection
(`COALESCE(collection.query, block.criteria)`), and a criteria item resolves its
collection with one primary-key read per item per run; neither adds per-row
cost to query evaluation.

REST: `POST/GET /collections`, `GET/PUT/DELETE /collections/{id}`,
`GET /collections/{id}/usage` (blocks, filler pools and criteria items that
use it), `GET /collections/{id}/preview`. `PUT` replaces name, description and
query; a changed query re-resolves the dynamic blocks and pools that use it and
triggers the materializer, and criteria items follow it live. `DELETE` of a
collection in use is 409 with the usage listed in `{error, usage}`. Breaking
change to the request shapes (the web UI and MCP are the only clients):
`POST/PUT /blocks` and `/filler-pools` take `collection_id` instead of
`criteria` (a non-null `criteria` is a 400 pointing here), criteria block items
take `criteria.collection_id` instead of `criteria.query`, and
`PUT /blocks/{id}/items/{item_id}` takes `collection_id` instead of `query`;
responses carry `collection_id`, `collection_name` and `dynamic` instead of
`criteria`. `POST /catalog-items/preview-criteria` still takes a bare tree (the
collection editor's live preview) and also `{"collection_id": "..."}`. MCP:
`create_collection`, `update_collection`, `delete_collection`,
`list_collections`, `get_collection`, `get_collection_usage`,
`apply_criteria_review_proposal`; `create_block`/`update_block`,
`create_filler_pool`, `add_block_item` and `update_block_item` take
`collection_id`; `preview_criteria` takes a tree or a collection id.

Web UI: a Collections page (list with usage counts, create, delete showing the
409 and the users) and a collection editor (query builder with live preview, the
usage panel, and a confirmation listing the users before a changed query of a
shared collection is saved). The dynamic block editor, the new-block dialogs,
the schedule item's create-block panel, the filler pool editor and the criteria
item add/change panels pick a collection (with "New collection" inline); the
query builder lives only in the collection editor. The review banner's "apply
the proposal" produces a collection.

### API

- `GET /epg`: the full materialized schedule for every channel in the
  tenant, over the materialization window (`PLAYHEADTV_EPG_WINDOW`, 48h by
  default; past entries are kept, so a client passes `start`). This is the
  "XMLTV" of the project, as JSON — one bulk fetch instead of a client polling
  per-channel or per-minute. Query: `channel_id`, `start`/`end` (epoch
  millis, overlap filter) and `group_tail=1`. The response is a JSON array
  ordered by channel then start, and carries everything a client needs to
  show and play an entry with no further request:
  - Every entry keeps the stored fields (`id`, `tenant_id`, `channel_id`,
    `kind`, `catalog_item_id`, `start_at`, `end_at`, `source_schedule_item_id`,
    `generated_at`) and adds, each one omitted when absent: `media_source_id`,
    `external_id` (the source's own item id, what the stream and image URLs
    are built from), `item_kind` (the catalog kind, not the entry `kind`),
    `title`, `series_title`, `season_number`, `episode_number`,
    `episode_number_end`, `series_external_id`, `duration_ms` (the item's own
    length; `end_at - start_at` is what is scheduled), `watermark` (the
    resolved watermark, see "Watermark") and the image tags
    `image_primary_tag`, `image_backdrop_tag`, `image_thumb_tag`,
    `series_image_primary_tag`. The backend never serves images: a client
    builds `<media server>/Items/<external_id or series_external_id>/Images/
    Primary?tag=<tag>` itself. Required for playing (the fields clients have
    always used) versus optional (everything added): a client treats the
    additions as optional and, when `external_id`/`title` are missing (a
    backend that predates them), looks the catalog item up per id.
  - Without `group_tail` there is one row per stored `epg_entry`, tail clips
    included. With `group_tail=1` each run of back-to-back `tail` entries of
    one channel (no other kind, gap or channel in between) is replaced by one
    item: `{id (first clip's entry id), tenant_id, channel_id, kind: "tail",
    title: "Tail", start_at, end_at, clips: [{id, catalog_item_id,
    external_id, title, start_at, end_at, duration_ms}, ...]}`, clips in
    playing order, none omitted: a run cut by the requested window is
    completed on both sides, so the same run has the same id and span through
    any window and a client can play the whole block, and keep playing it
    offline, from this one item. A group has no `catalog_item_id`. Grouping is
    opt-in because it changes the shape of the array (a client that only
    understands flat entries would play one clip for the whole block); the
    stored rows are never grouped. `fallback` entries are not grouped.
  - Cache validators: `ETag` (`"<epg revision>-<hash of the body>"`, so it
    also moves when catalog metadata changes without a new revision),
    `Cache-Control: no-cache` (storable, always revalidated), `Vary:
    Authorization, Accept-Encoding`, `X-Epg-Revision`; `If-None-Match` gets
    `304`. A body over 4 KiB is gzip-compressed for a client that sends
    `Accept-Encoding: gzip` (the representation then has a `-gzip` ETag
    suffix); a tail run of hours of 10-second clips is mostly repetition and
    compresses roughly 6-7x.
- Guide display (client and web UI, not the API): `GET /epg` keeps returning
  every kind, since playback needs them, but the viewers only draw `program`
  entries, plus one "No programming" cell per stretch of fallback filler that
  cannot be attributed (see below). A hidden entry's time is attributed to a
  neighbouring program, whose cell is drawn over the widened span: a `preroll`
  extends the next program backwards; a `postroll`, `midroll`, `tail` (a grouped
  run counts as one) or `fallback` extends the previous program forwards. With
  no program on that side the other neighbour takes it; with none there either,
  or when it does not touch the neighbour (a real gap sits between them), the
  entry is left out and its time shows as a gap. A fallback is the channel's own
  filler for airtime it has nothing scheduled for, and it is hidden like the rest
  because what fills a hole is not what the hole was: back-to-back fallback clips
  are ONE run, a neighbour absorbs a run whole and only when the whole run fits
  in `fallbackAttributionCap` (10 minutes), and a longer run — airtime no
  programme can be stretched over — is one cell titled "No programming" across
  the whole run (`GuideCell.noProgramming`), not a cell per clip. That label is the
  one title measured before it is laid out: a narrow cell cannot hold "No
  programming" on one line, and wrapping broke the second word wherever the room
  ran out ("No progr" over "amming") without the paragraph ever reporting itself
  truncated, since both lines did fit. Narrower than the label, the cell gets it
  broken at its own space, the long word ellipsized like any other. The run matters
  because a channel with nothing scheduled airs a short ident back to back: a
  90-minute hole is nine hundred cells of it, each with the ident's title, and the
  guide then reads as the ident having been programmed. The displayed span is separate from the
  real one: a cell keeps its entry's own `start_at`/`end_at`, and "on air
  now" (live highlight, progress, select-to-tune) is decided on the displayed
  span, so a live filler counts as the program it was attributed to. The cell
  and the client's details panel show the displayed span. The player OSD
  follows the same rule (`client/lib/osd_subject.dart`, built on
  `buildGuideCells`): while a hidden entry is on air it describes the program
  the guide attributes that entry to, never the filler. Its title, "Ends" time,
  start-end times and progress all use the program's displayed span (progress
  runs across program plus filler, read at where the on-air picture is in the
  schedule: the unit's start plus its controller position net of the file
  offset, so a program that begins reads 0:00 even when the wall clock is a
  little ahead of the picture; the wall clock is the fallback while the
  position is unknown, e.g. on the gap slate), "Up next" is the next
  visible program, and it only re-announces when the attributed program
  changes, so a filler of the same program (or another clip of a tail) never
  pops it again. A hidden entry nothing could be attributed to is described as
  itself; a "No programming" cell is the channel's, exactly like a tail past its
  cap, whichever clip of the run is on air. When the filler already on air at tune-in
  belongs to a program that ended before the first fetched entry, the client
  reads the entries before it from the cache to find that program. A `tail`
  can last hours, so it is attributed to the previous program only for its
  first 30 minutes (`tailAttributionCap` / `TAIL_ATTRIBUTION_CAP_MS`, one
  constant per platform), measured from the start of the run of tail entries
  (a postroll before it does not eat the budget). Past the cap the rest of the
  tail belongs to no program, not to the next one either: the guide shows it
  as a gap (no live cell, nothing to select-to-tune), and the OSD shows the
  channel's number and name as its title, with no program times, no "Ends"
  and no progress ("Up next" stays). A tail with no previous program (nothing
  before it, or a fallback in the way) can still fall to the next program, but
  only when the whole tail fits in the cap. The cap applies to tails only;
  preroll, midroll and postroll are short and keep their rule. The OSD's
  subject is re-read on its own tick, so it flips to the channel when the cap
  passes without any entry change. The guide and the OSD feed
  `buildGuideCells` the same context: the cache entries from
  `guideContextLookback` (2h) before their first instant, which covers the
  cap plus the filler between a program's end and its tail with a wide margin
  (the cache query returns anything overlapping the span, so the program's own
  length does not matter) and stays inside `cachePastRetention` (6h); the
  guide drops the cells that end before its window. The web UI's "Show filler"
  toggle (UI state only) draws every entry at its real span instead. The rules are one pure function per platform
  (`client/lib/epg_guide.dart`, `webui/src/lib/guideDisplay.ts`) with the
  same unit tests. There is no per-channel or per-block setting.
- `GET /epg/meta`: `{revision, valid_until, freeze_margin_ms, window_ms}` only —
  cheap enough to poll often. `window_ms` is the materialization window
  (`PLAYHEADTV_EPG_WINDOW`): the most programming a client can hold, which it
  caps with its own limit (see "Client offline cache"). Clients keep a copy of
  every channel's guide locally and refresh it incrementally: one small body of
  per-channel tokens (`GET /epg/changes`) and a tail of what came after the copy
  they hold, see below.

### Edge caching

This is a deployment concern, not part of the API contract. For cloud-sync,
the Go server sits behind Cloudflare's ordinary reverse-proxy CDN
(orange-cloud DNS) and serves `GET /epg` with standard `Cache-Control`
headers; the cached response is purged when `epg_revision` changes, so D1 is
only read on an actual schedule change, never on a routine poll. Self-hosted
deployments may or may not sit behind any CDN — `GET /epg`/`GET /epg/meta`
work the same either way.

### Why no realtime sync is needed

Because the EPG is deterministic (wall-clock time + a materialized
timeline), any device computes "what's playing now" the same way any TV
tuner would: look up the `epg_entry` covering the current instant. Two
devices watching the same channel land on the same position without any
session/state server in the loop — this is what makes the "no WebSocket"
constraint free rather than a limitation.

## Client platform ports

The client has one domain and one codebase for every target (native clients
today, a browser from roadmap issue #188): sync, EPG reads, the mosaic, channel
switching, stream selection, the playback pool and the playout state are plain
Dart. Only the edges that need the operating system sit behind ports
(`lib/platform/ports.dart`), reached through `Platforms.current`
(`lib/platform/platform.dart`, the composition root).

**Why.** A second client in another language (TypeScript for a browser) would
re-implement the rules that matter most — sync and its frontier bookkeeping, the
window reads, stream selection, pool/crossfade — and the copies would drift.
Abstraction is limited to the edges: `http`, `shared_preferences`, `crypto`,
Flutter widgets and timers are used directly; no port is created without a
second implementation (the web one) or a test fake.

**Ports.** `Platform` (operating system and environment, `openScheduleStore`,
`openArtStore`, `readConfig`, `initLogging`, `createSessionMarker`,
`screenAwake`, `appWindow`, `appExit`, `detectDeviceIdentity`, `sampleProcess`,
`currentRssBytes`, `createTempDir`, `perfTraceSink`, `scheduleHealthConfirmation`,
`updateNoticeEnvironment`, `background`) plus the domain-owned seams:
`ScheduleCache` (`lib/cache/schedule_cache.dart`: the store contract; the
SQLite implementation is `SqliteScheduleCache` in
`lib/platform/io/sqlite_schedule_cache.dart`, and the apply shapes are in
`lib/cache/snapshot_apply.dart` with the SQLite apply in
`lib/platform/io/sqlite_snapshot_apply.dart`), `ArtStore`
(`lib/cache/art_store.dart`; `FileArtCache` on disk), `LogSink`
(`lib/log/log_sink.dart`; `LogFile` on disk), `SessionMarker`
(`lib/log/session_marker.dart`; `FileSessionMarker`), `BackgroundRunner`
(`Isolate.run` on the VM, inline where there are no isolates),
`ScreenAwake`, `AppWindow`, `AppExit`, `PlaybackCapability` (the engine probe)
and `VideoEngine` (the video engine seam, see "Client video engine"). Where a
platform lacks a feature the getter returns `null` (or a capability says so)
instead of an implementation with empty methods: on the web that is no wake
lock, no window to resize, no session marker, no perf trace file, no updater.

**Composition.** `createPlatform()` in `lib/platform/platform.dart` uses a
conditional import: `platform_io.dart` on the VM, `platform_web.dart` when
`dart.library.js_interop` is available. `IoPlatform` wires the native
implementations (`lib/platform/io/`: SQLite store, file art cache, file log
sink and mobile log directory, config file, `/proc` sample, perf trace file,
session marker, D-Bus/wakelock screen lock, method channels, update state and
notice environment, process exit and desktop window), with `IsolateRunner` for
off-main work. `WebPlatform` (roadmap #188) reports the absent capabilities
(no session marker, window, exit, updater or process counters), serves the
schedule store and the art cache from IndexedDB (#190, #191), logs to a console
mirror and an in-memory ring, reads config from browser storage and the URL
query, keeps a browser device name and takes the Screen Wake Lock when the
browser offers it (see "Web platform services" below), and plays media through
`WebVideoEngine` over one `<video>` element per playback (#192; see "Web video
engine" below). `tool/web_platform_check.dart` still compiles the port surface
alone. A harness or a domain test replaces the platform with a fake
(`Platforms.install(fake)`, restored with `null`), the same shape as
`playbackCapability` and `useVideoEngine`.

**The boundary is enforced.** `client/test/platform_boundary_test.dart` scans
`lib/` and fails when a file outside the platform implementation allowlist
imports `dart:io`, `dart:ffi`, `dart:isolate`, `dart:js_interop`,
`dart:ui_web`, `package:sqlite3`, `package:fvp`, `package:video_player*`,
`package:path_provider`, `package:dbus`, `package:idb_shim`, `package:web` or a
platform implementation file (`platform_io.dart`, `platform/io/...`,
`platform/web/...`, with `platform.dart` allowed as the conditional selector),
and checks the allowlist against the files that actually import a platform
package so it does not rot. The native video engine boundary has its own test
(`video_engine_boundary_test.dart`). `test/platform_ports_test.dart` runs a full
sync against `MemoryScheduleStore` (a pure in-memory `ScheduleCache`) with no
`dart:io` import, and `test/support/memory_schedule_store.dart` is the second
store implementation other domain tests can use.

## Client offline cache

**The apply runs off the UI isolate.** Applying a snapshot
(`SnapshotApply`, `lib/platform/io/sqlite_snapshot_apply.dart`) is SQLite plus a `jsonEncode`
per entry, and on a TV box that held the UI isolate for 16 to 22 seconds per
sync: the picture stopped for exactly that long while the sound kept playing (the
player is native). Slicing it per channel, batching the rows and committing once
only moved the time around — 4.7 s, 5.2 s, 6.7 s — because the blocking calls
stayed on the same isolate. The refresh now calls
`ScheduleCache.applySnapshotInBackground`, which opens a **second connection
inside a background isolate** (`Isolate.run`) and writes there. The database runs
in WAL, so a reader on the UI isolate never waits for the writer and the writer
never stops a frame; the caller sees the new rows as soon as the future
completes. An in-memory cache (tests) has no file to open there and falls back to
the synchronous path.

- **Storage.** One SQLite file (`schedule_<hash of the backend address>.db`
  under the app support directory; one file per backend address, so pointing
  the app at another backend never shows or wipes the first one's schedule),
  the same engine on Linux/Windows now and Android/Android TV later. The
  package is [`sqlite3`](https://pub.dev/packages/sqlite3) (3.x), which
  bundles SQLite through Dart build hooks (native assets) for every Flutter
  target, so there is no per-platform plugin, system library or ABI to
  manage; `path_provider` finds the directories. Tables: `meta` (validator,
  revision, last sync time, backend window), `channel` (the channel list, in
  `number` order) and `epg_entry` (one row per entry, its JSON being the
  backend's own `GET /epg?group_tail=1` shape: titles, source ids, art tags,
  and for a grouped tail EVERY individual clip) and `channel_sync` (how far each
  channel's copy reaches and the token of its mutable head, which is what makes
  the next refresh incremental). `PRAGMA user_version` is the
  cache schema version (`scheduleCacheSchemaVersion`): opening a file of
  another version recreates it empty and the next sync refills it. That bump
  and the "Clear cache" action in Settings are the only things that ever empty
  the cache: a network or auth error never does.
- **Images.** The posters of the cached window and the channel logos are files
  in an `art` folder under the app cache directory, one per URL (named by a
  hash of it, since a URL carries the media server key), with a size cap
  (96 MiB) and least-recently-used eviction (a file's modification time is its
  last use). The art comes from the media server (or wherever a logo points),
  never from the backend, so it is shown from disk with the backend down.
  `ArtImage` reads the file when it is there and the network otherwise.
- **Refresh.** The only code that asks the backend for schedule data is the
  background `ScheduleSyncer`. It runs at startup, every 15 minutes
  (`--dart-define=EPG_SYNC_INTERVAL_MINUTES`) and, after a failure, again every
  30 seconds until one succeeds (this is how a returning connection is noticed
  on every platform, with no connectivity plugin).
- **Refresh is incremental, and has to be.** The guide is ~30k entries for a
  48h window and a box took 26 seconds to compare and write all of them — for a
  sync where one channel had moved. Refreshing the whole window was also *always*
  a full download: the payload was anchored to "now", so its far end slid with
  the clock and no validator could ever match. A refresh is now three small
  steps, and the parts of the guide that cannot change are never sent again:
  1. `GET /epg/changes?start=&end=` for the **mutable head** — from the top of
     the previous hour to a margin past the backend's `freeze_margin_ms` (the
     part of the guide an author can still rewrite, rounded up to the hour so
     the range does not slide). The answer is one token per channel, a hash of
     what each row *is* (id, times, item, kind), so a swapped program with
     identical times still moves it. A channel whose token matches the stored
     one is neither fetched nor written.
  2. `GET /epg?channels=a,b&start=&end=` for the head of the channels whose token
     moved (often none), applied with `SnapshotApplyMode.replaceRange`: only the
     rows overlapping that range are dropped and rewritten.
  3. `GET /epg?start=<tail>&end=<horizon>` for everything after the earliest
     point this client's copy reaches, applied with `SnapshotApplyMode.append`:
     new programming is not a correction, so nothing stored is removed for it.
     `GET /epg/changes` reports `horizon_ms`, so the tail is a real range and not
     a guess from the window — capped at the window the cache keeps
     (`horizonEnd`). The backend's horizon is its window **plus** the frozen head
     it materialises on top, so recording it uncapped put the frontier past the
     rows the apply stores: the tail was downloaded, dropped on the way in, and
     never asked for again (client 0.11.1). A copy that recorded one is repaired
     on the first refresh after the fix by lowering that end to the last row the
     channel really holds.
  A cold start with nothing stored skips steps 1 and 2 and brings the window in
  one request. A cold start *with* the guide already stored — what an upgrade
  from a client that predates `channel_sync` looks like — does not pay that: it
  reads where each channel's copy ends straight from the rows (`storedEnds`),
  treats every channel as moved because it holds no token, and so refreshes the
  head of all of them plus the tail after the horizon it had reached. The
  difference is 23 MB and an 11-second write versus about 2 MB and one second,
  paid once per device. The write still happens on a background isolate (see
  above),
  and the SQLite file stays in WAL. Offline tolerance is unchanged: the client
  still holds every channel for the whole window, which is what lets it play with
  the backend gone. Against a backend that predates the enriched `GET /epg`, the
  syncer resolves the missing source ids and titles once, before storing.
- **Reads.** The player's working set (the program on air plus the next N),
  the EPG grid, the mosaic and channel switching read only the cache; the
  rolling per-slice fetching is now a view over it. The channel list and the
  stream-selection rules (`StreamPreferencesService`, which keeps its own
  copy in `shared_preferences` and degrades to "no preference" when absent;
  an unreachable backend is never cached as an answer) are the other things
  read at runtime.
- **Window.** The effective window is the smaller of the backend's
  (`window_ms`, 48h assumed when absent) and the client's own limit (a
  setting, 48h by default, Settings -> Offline cache). Reads never go past it
  and a sync stores nothing past it. A raised limit simply makes the tail fetch
  reach further the next time it runs.
- **Cache exhausted** (offline for longer than the window; the backend is
  asked once more to tell this from "the backend really has nothing"): the
  client's own setting, in `shared_preferences`, decides. *Loop the last known
  programming* (default) replays the last 24h of what the cache holds as
  time-shifted copies, in order, over and over; *hold the slate* crossfades
  into the local slate and waits. There is no backend setting for this.
- **Reconnect.** A refresh that brings a different schedule applies it exactly
  like an admin grid reset on the channel on air (`reset-epg` regenerates the
  on-air entry): if what is on air differs from what the new schedule has on
  air now (item and span), the player reloads the channel and switches to it;
  otherwise only the programs after the one on air are replaced in place,
  without restarting it, and only when no preload is parked for the old next
  one (the next change or refresh retries). A channel playing the exhausted
  fallback leaves it as soon as the cache has real programming again.
- **Auth.** A hosted sync uses the device token. A rejected or expired token
  (`401`/`403`) is a failed refresh like any other: the cache is kept, playback
  continues from it, and the next attempt (30 seconds later) sends the
  configured credentials again, so the cache is refreshed as soon as the
  backend accepts them. The device token is static configuration today, so
  there is no token renewal flow.
- **Six buttons.** Settings -> Offline cache (Up/Down move the focus, Select
  changes a value or runs an action, Back leaves) holds the exhausted-cache
  setting, the window limit, "Sync now" with the age of the copy and how long
  playback could go on without the backend, and "Clear cache" behind a
  confirmation.

### Web schedule store (IndexedDB, #190)

The web client gives the domain the same `ScheduleCache` contract as the native
store, persisted in IndexedDB (`lib/platform/web/indexeddb_schedule_cache.dart`,
`idb_shim`). A browser has neither FFI nor isolates and the domain reads the
guide synchronously, so the store splits in two:

- **Model in memory, persisted in IndexedDB.** `ScheduleModel`
  (`lib/cache/memory_schedule_store.dart`) holds channels, entries, the
  per-channel sync state, requirements and meta, and implements the reads and
  the apply rules (`fork()` makes a copy, `applySnapshot()` returns the net row
  writes and the resulting requirements). `MemoryScheduleStore` is the model
  alone (tests, and the degraded mode when IndexedDB is unavailable). Opening
  the web store reads the whole database once into the model: `meta`
  (keyPath `key`), `channels` (`id`, `position`, `json`), `entries` (keyPath
  `['channel_id', 'id']`, values `channel_id, id, start_at, end_at, json`, and
  the `by_channel_time` index on `['channel_id', 'start_at', 'end_at']`) and
  `channel_sync` (`channel_id`, `end_at`, `token`). A database of another
  schema version is deleted and recreated empty, like SQLite's `PRAGMA
  user_version` mismatch (the next sync refills it).
- **One transaction per apply, previous copy kept on failure.**
  `applySnapshotInBackground` applies to a fork of the model and writes the net
  deletes, the puts and the requirements record in one read/write transaction;
  only after the transaction completes does the fork become the live model and
  the change stream fire. A failed transaction leaves the previous copy in
  memory and in IndexedDB. Bookkeeping writes (`replaceChannels`,
  `saveChannelSync`, `markSynced`, `setBackendWindow`, `clear`, the synchronous
  `applySnapshot` used by tests) update the model immediately and are chained
  on a write queue (`flush()` waits for it).
- **Storage lifecycle.** On the first open `platform_web.dart` asks for
  persistent storage (`navigator.storage.persist()`, best effort; a refusal is
  logged and the store still works, the browser may just evict it). If
  IndexedDB cannot be opened at all (private mode, refused, corrupt), the
  platform falls back to `MemoryScheduleStore`: the client keeps working while
  the backend is reachable. If a write transaction fails while the store is
  live, the previous copy stays served and the syncer's failure path retries on
  its own interval.
- **Contract suite.** `test/support/schedule_store_contract.dart` runs the same
  flows against every implementation: fresh sync fills the window and records
  `storedEnds`, `channelSync`, revision and requirements; an incremental refresh
  replaces only the channel whose mutable head moved; the tail appends and
  advances the frontier; a window roll drops nothing inside the past retention;
  a failed refresh leaves the copy intact; the copy and the bookkeeping survive
  reopening the store; `clear` empties it. It runs against SQLite on the VM
  (`schedule_store_contract_sqlite_test.dart`), against IndexedDB over
  idb_shim's in-memory factory (`web_schedule_store_test.dart`), and against the
  browser's real IndexedDB under `flutter test --platform chrome
  test/web_schedule_store_chrome_test.dart` (the CI browser step).

**Measured (Chrome IndexedDB, `test/bench/web_schedule_store_bench.dart`).**
52 channels, 48 h, 150 s entries: **59,904 entries**, JSON **30.98 MB**.
Cold fill (channels + whole window in one append per channel + sync state and
marker + flush): **7,614 ms** (one-time per install). Incremental refresh (one
channel's mutable head replaced, 1,152 entries): **390 ms**. Guide read of one
channel's 6 h window (144 entries): **54 µs/call** average over 1,000 calls
(synchronous, from memory). Reopening the store (59,904 entries loaded from
IndexedDB into the model): **1,853 ms**. Command: `flutter test --platform
chrome test/bench/web_schedule_store_bench.dart` (not part of the default
suite; the file does not end in `_test.dart`).

### Web platform services (browser, #191)

With the schedule store and art cache on IndexedDB, the browser composition
serves the remaining domain ports with what a page has and reports what it
does not:

- **Log.** `MemoryLogSink` (`lib/log/memory_log_sink.dart`) keeps a bounded
  ring (1000 lines / 128 KiB, oldest dropped) and never claims a file: the
  browser platform configures it at the startup level (from
  `lib/log/startup_level.dart`), mirrors every enabled line to the browser
  console, and exposes the ring through `Log.ring` (`RingLogSink`). The
  Diagnostics page shows "Kept in memory (browser console; no log file here)"
  and a **Recent log** dialog with the ring text instead of the file bundle
  action; a platform with neither file nor ring keeps the existing message and
  action. Redaction is the logger's, so secrets never reach the ring or the
  console.
- **Config.** `lib/config/web_config.dart` parses the browser config:
  localStorage `playheadtv_config` is the same JSON object a native
  `config.json` holds, and URL query parameters add or override known keys
  (`playhead_base_url`, `jellyfin_url`, `jellyfin_api_key`, ...), coerced to the
  type each setting expects (bool/int/double/comma-separated list). Unknown
  query parameters and malformed values are ignored; malformed stored JSON is
  empty; malformed percent-encoding is ignored. Precedence is unchanged from
  `AppConfig`: test override, build define, this browser config (query over
  stored), then the typed connection in Settings.
- **Identity and pairing.** `WebPlatform.hostname` is a browser name
  `browser-<8 hex>` generated once and kept in localStorage
  `playheadtv_device_id` (a tab has no OS hostname; the name is what the
  approval page shows). Pairing is the existing `POST /pair` -> PIN -> poll
  flow; on approval the connection (Jellyfin URL and key, Playhead TV URL and
  device token) is stored through `SettingsService` / `shared_preferences`,
  which on the web is localStorage under `flutter.connection_*`. The token is
  read from there on the next boot and sent as `Authorization: Bearer` on API
  calls.
- **Screen wake / window / exit / updater.** `WebScreenAwake`
  (`lib/platform/web/web_services.dart`) requests a `screen` wake lock only
  when `navigator.wakeLock` exists, releases it on disable and swallows a
  denied or background request (one shared instance, so the exit flow releases
  the same sentinel); without the API `screenAwake` is null. A page has no
  resizable window and cannot close its own tab, so `appWindow` and `appExit`
  are null: the Settings full-screen row is hidden and Back on the mosaic does
  not open the exit dialog. `updateNoticeEnvironment` has a null release
  source and state, so no update banner or changelog shows; a new build is
  served by the web host. There is no process sample, RSS counter, session
  marker or performance-trace file; frame timings and Stopwatches still work
  (web `performance.now`), and the diagnostics page shows what exists.
- **Art cache.** `IndexedDbArtStore` (`lib/platform/web/indexeddb_art_store.dart`,
  schema version 2, stores `meta` and `data` keyed by `artKeyFor(url)` so the
  URL and its API key never sit in browser storage) loads only metadata at
  open; `cachedImage` returns an `ImageProvider` that reads the bytes from
  IndexedDB when drawn. `fetch` downloads with the caller's headers and writes
  data and metadata in one transaction, keeps the 96 MiB LRU cap and the
  one-minute failure cooldown, and falls back to `MemoryArtStore` when
  IndexedDB cannot be opened.
- **Web video engine.** See "Web video engine" below for `WebVideoEngine`,
  the browser probe and the measured playback numbers.
- **Tests and validation.** `test/web_platform_chrome_test.dart` runs in
  Chrome over the real localStorage/URL/IndexedDB: config, browser identity
  persistence, log ring and console mirror, capability flags and the art bytes.
  `test/web_capabilities_test.dart` checks the Settings full-screen and video
  engine rows are hidden, the Diagnostics tile says in-memory and Diagnostics
  shows the ring dialog on a browser-like platform; `test/web_config_test.dart`,
  `test/memory_log_sink_test.dart` and `test/web_art_store_test.dart` cover the
  pure pieces and the memory/idb stores on the VM. The real shell is
  `client/web/` (see "Flutter web target" below): `test/web_boot_chrome_test.dart`
  boots `main()` in Chrome to the Server address screen, and the built bundle
  was driven in Chromium 151 and Firefox 162 against a same-origin mock
  backend: Server address -> pairing PIN -> channel list, storing the device
  token in localStorage, opening `playheadtv_schedule_*` and `playheadtv_art`,
  and calling `/channels`, `/epg/changes` and `/epg` with the bearer token.

### Web video engine (browser, #192)

`WebVideoEngine` (`lib/video/engines_web.dart`, selected by the conditional
import in `lib/video/video_engine.dart`) creates `WebVideoPlayback`
(`lib/video/web_playback.dart`) playbacks. Each owns one `HTMLVideoElement`
created before the widget exists, and one shared platform-view factory serves
every playback: `buildView` registers the factory once (idempotent) and passes
the element id through `HtmlElementView.creationParams`, while a live map in
`web_playback.dart` holds the element until `dispose()` removes it. Opening
happens before the first frame and the element survives rebuilds. Do not
register a unique view type per playback: Flutter Web's
`PlatformViewManager._factories` map never unregisters a factory, and a closure
that captures the element retains a detached `<video>` forever (measured on 88
rapid channel changes: 22 videos created, 1 connected, CDP DOM nodes 234 -> 976
after GC). The video fills its layout (`object-fit:
contain`, pointer events off; Flutter overlays keep the taps). The native
engine names stay as aliases so the selector, config and labels compile
unchanged; `supportsPairedAudio` is false, `opensAtPosition` is true (the
engine sets the requested position itself, direct or transcoded),
`maxConcurrentDecoders` comes from the probe. The track menu is fed by the
item's canonical metadata (see "Tracks" below), not by `<video>` itself.

- **Lifecycle.** `open` sets `src` (or resolves an asset through
  `ui_web.assetManager.getAssetUrl`), calls `load()` and waits for
  `loadedmetadata` or `error`; media error codes 3/4 become
  `UnsupportedMediaException`, everything else `StateError` (the player's
  existing "never build a player" and runtime-failure paths). `repoint` changes
  the source without replacing the element and `park` pauses, mutes and keeps
  it, so `PlaybackPool` reuses the same DOM element across channel changes (20
  repoints measured: `created=1, reused=20, overflow=0`, live elements 1 → 0
  after dispose). `play` calls `HTMLMediaElement.play()`. A browser autoplay
  policy refusal (`NotAllowedError`) keeps the source loaded and retries on the
  next pointer or key gesture. Chrome can also reject a pending `play()` with
  `AbortError` when the Flutter platform view leaves the document and is
  reinserted during a channel switch; that case retries by itself once the
  element is connected (only the autoplay refusal waits for a gesture). The
  browser can pause a playing element when the platform view enters the
  document or while it is detached; a `pause` listener resumes when
  `_wantPlay` is still true, and a 500 ms watchdog checks `currentTime` so a
  pause that never fires an event is still recovered. The watchdog also
  reloads the source at the current position when the clock stops advancing for
  2.5 s with the media ready, so a frozen frame is not mistaken for playing
  (the app's own `pause()`/`park()` clear `_wantPlay` first and are never
  resumed). `pause`, `seek`, `volume`, `loop` map
  to the element properties; `state` reads live `currentTime`, `duration`,
  `buffered`, `videoWidth/Height`, `ended`, `readyState` and
  `getVideoPlaybackQuality().droppedVideoFrames` (`audioUnderruns` is unknown).
  `tracks` is empty, which is what hides the OSD track buttons instead of
  offering dead controls; `dispose` cancels the error watcher, removes `src`,
  calls `load()`, removes the element and drops its id from the shared view
  map.
- **Capability probe.** `MediaCapabilityProbe`
  (`lib/platform/web/media_capability_probe.dart`) implements the
  `PlaybackCapability` seam used by the player and the mosaic preview. The pure
  mapping (`lib/platform/web/media_capability_format.dart`) turns the catalog's
  ffprobe fields (`video_codec`, `audio_codec`, `audio_channels`, `container`,
  `width`, `height`) into browser MIME/codec strings: H.264 (`avc1.42E01E`),
  AAC (`mp4a.40.2`), HEVC, VP8/VP9/AV1, Opus/Vorbis/FLAC/MP3 are probed; MKV
  and AVI/FLV/MPEG-TS containers and AC3/EAC3/DTS/TrueHD audio are refused
  before any browser call; missing or unknown metadata is `unknown` (playback
  attempted). A probe calls `navigator.mediaCapabilities.decodingInfo` with
  `type: 'file'`, the source's width/height/bitrate/framerate and audio
  channels, and falls back to `HTMLVideoElement.canPlayType` when the API is
  absent or rejects the configuration; answers cache per full metadata shape.
  In desktop Chrome 151: H.264/AAC MP4 → supported, MKV and AC3 → unsupported,
  missing metadata → unknown.
- **Pool budget and crossfade.** `PlaybackCapability.maxConcurrentDecoders` is
  2 natively and 2 in the web probe after two simultaneous `<video>` elements
  were measured in desktop Chrome 151 (both played 1.06 s of a 1.5 s clip in
  1.1 s, 0 frames dropped, 22/21 frames); a browser that cannot hold two is a
  hard cut: with the probe returning 1 the player skips the preload timer and
  `_resumeAt` parks the old element before opening the next one (measured with
  a 2-program schedule: one element, same DOM node after the boundary,
  `created=1, reused=1`, no second player). With 2 the pool preloads the next
  item (`created=2`) and the existing 800 ms crossfade runs over both HTML
  elements (measured: 2 elements in the DOM and playing during the ramp, no
  page errors, active element swapped). `PlaybackPool`'s capacity follows the
  budget; when one decoder is available it is 1 and the pool hands back the
  same parked slot.
- **Mosaic preview.** The featured tile asks the same probe before creating its
  decorative player; an unsupported item leaves the placeholder and requests no
  stream. An unsupported item on a channel creates no player at all, the
  `UnplayableNotice` card shows, and the channel resumes after the programme
  ends.
- **Measured in desktop Chrome 151 headless (local mock backend, 160x120
  H.264/AAC MP4 fixture, 12 s):** first preview metadata 26–32 ms; first channel
  item `initialize: loaded … in 60–89 ms` (item opened 62–91 ms, channel on air
  169–248 ms from load start); dropped frames 0–2 of 38–65 over ~1.7–2.3 s
  (software-rendered headless); two elements simultaneously: 0 dropped of
  22/21; unsupported MKV item: 0 `<video>` elements and 0 stream requests until
  the next programme (8 s later) started the valid MP4 (61 ms open, no page
  errors). Tests: `test/web_media_capability_chrome_test.dart`,
  `test/web_video_engine_chrome_test.dart` (Chrome, real MP4 fixture),
  `test/media_capability_format_test.dart`, `test/epg_clip_metadata_test.dart`
  (VM); the CI Chrome step runs both Chrome files.

### Flutter web target and bundle (#194)

`client/web/` is the Flutter web shell: `index.html` (title "Playhead TV",
description, theme colour `#050b14`, dark color-scheme, viewport-fit, apple
touch icon, black body with no overscroll), `manifest.json` (name, standalone
display, colours, 192/512 icons and maskable variants), and `favicon.png`. The
five web icon files are generated by `client/tool/brand_icons.py` from
`webui/brand/logo-playheadtv.png` alongside the Android/Linux icons; the
maskable variants keep the wordmark inside the 70% safe zone. The identity gate
in CI (`brand_icons.py --check`) covers them too.

- **No service worker.** `client/tool/package_web.sh <version> [out]` runs
  `flutter build web --release --pwa-strategy=none --no-web-resources-cdn
  --dart-define=PLAYHEADTV_CLIENT_VERSION=<version>`, removes the unregistered
  `flutter_service_worker.js` artifact and verifies the bootstrap does not call
  `_flutter.loader.load({...})` with service-worker settings. A reload always
  fetches the current build; the static host's ordinary HTTP caching applies,
  and no old build is pinned in the browser. CanvasKit is bundled locally
  instead of fetched from the CDN. The version define is checked in
  `main.dart.js` and is the same `PLAYHEADTV_CLIENT_VERSION` contract as the
  Linux/Android packages. `PLAYHEADTV_OFFICIAL_URL` (optional) is forwarded as
  `--dart-define=PLAYHEADTV_OFFICIAL_URL` and checked in `main.dart.js`; a
  fresh browser then goes straight to pairing for that server instead of the
  Server address form. The script writes `playheadtv-web-<version>.tar.gz`
  and a SHA-256 checksums file (top directory
  `playheadtv-web-<version>/`, extract under the reverse proxy). CI builds it
  with `tool/package_web.sh 0.0.0 /tmp/playheadtv-web-dist` and syntax-checks
  the script; `client/build/web` also remains usable directly. Serve it behind
  the backend's TLS reverse proxy on the same origin (no CORS configuration) or
  on another origin listed in `PLAYHEADTV_ALLOWED_ORIGINS` (`#193`).
- **Keyboard.** A browser tab uses the same `KeyBindingsService` and six-button
  actions as the native clients: arrows navigate/switch, Enter selects, digits
  jump to a channel, Escape/Backspace go back. `LogicalKeyboardKey.backspace`
  joins `backKeyAliases`; `isTextEditingFocused()` makes `resolve` and
  `BackKeyGuard` ignore it while a text field has focus, so it deletes text
  instead of leaving the screen. Flutter web handles the focus traversal where
  it is, including the first-run Server address page; a tab has no system Back
  and no exit dialog (`appExit` is null), so Back on the mosaic stays put.
- **Form factor and capabilities.** `main.dart` passes `Platforms.current.isWeb`
  as both `isMobilePlatform` and `isWeb` to `resolveFormFactor`, so a narrow
  browser viewport (shortest side <500 dp, e.g. a phone browser) gets the phone
  layout and a desktop viewport gets the desktop-web layout, resolved once at
  boot like the other platforms. Native-only controls stay hidden or are
  replaced on the web: Settings hides the full-screen row (System) and the
  Android-only video engine row (Playback), adds the browser background
  playback and Picture-in-picture rows to Playback, and its Diagnostics tile
  says "Recent log in memory"; Diagnostics
  shows the ring dialog instead of a file-bundle action, no update banner or
  changelog appears (`releaseSource`/`readState` null), the mosaic Back has no
  exit dialog, and the `video_engine`/fullscreen settings have no browser
  effect. Settings -> Plugins remains available because it calls the backend
  with the device token (installing is session-only admin and is never offered
  by the client); Settings -> Remap controls and Offline cache use the browser
  stores.
- **Tests and validation.** `test/web_boot_chrome_test.dart` runs `main()` in
  headless Chrome, waits for `server-url-page` and checks Escape on the first
  screen leaves it in place (CI step "Web boot smoke"); VM tests cover the
  Backspace text-edit guard (`test/backspace_text_edit_test.dart`), keyboard
  aliases (`test/select_key_aliases_test.dart`), the web Settings/Diagnostics
  rows (`test/web_capabilities_test.dart`) and the browser form factor rule
  (`test/form_factor_test.dart`). In Chromium 151 and Firefox 162 the built
  bundle paired against a same-origin mock backend: Server address page -> type
  the same origin -> pairing PIN `ABCD-EFGH` -> approval -> mosaic listing
  Channel One/Two, with `flutter.connection_playhead_device_token` stored and
  `/channels`, `/epg/changes` and `/epg` requested with `Authorization: Bearer`
  (page errors 0; the local IndexedDB databases `playheadtv_schedule_*` and
  `playheadtv_art` were created).

### Web playback parity (#195)

The browser uses the same decisions and paths as the native clients; browser
differences stay in `PlaybackCapability`, `VideoEngine`/`VideoPlayback` and the
capability rows, not in scattered `isWeb` checks in `main.dart`.

- **What plays, and when it is refused before a player is built.** The
  capability check maps the catalog's ffprobe metadata to browser MIME/codec
  shapes (`media_capability_format.dart`): H.264/AAC in MP4 is probed through
  `navigator.mediaCapabilities.decodingInfo` (with `video.canPlayType` as
  fallback), and MKV/AVI/FLV/MPEG-TS containers as well as AC3/EAC3/DTS/TrueHD
  audio are refused as unsupported up front (`Log.info('codec', 'browser
  cannot play ...')`). `main.dart`'s `_createControllerOnce` then takes the
  same path as a native decoder refusal: no player is created, the channel
  enters `_enterUnplayableWait`, `UnplayableNotice` says why and until when,
  and it resumes by itself at the next programme (`Log.warn('player', 'cannot
  play unit ...')`). A source that fails during `open` with
  `MEDIA_ERR_DECODE`/`MEDIA_ERR_SRC_NOT_SUPPORTED` throws
  `UnsupportedMediaException`, so a runtime failure reaches the same notice
  path (#109) instead of retrying a broken format; unknown/missing metadata is
  `unknown` (played, never refused).
- **Continuous programmes and pool reuse.** The same MP4/H.264/AAC fixture
  plays through its end, is parked and repointed to the next programme on one
  `<video>` element: `web_video_engine_chrome_test.dart` proves the next item
  advances with `pool.created == 1` and only one live element. The 20-zap
  reuse test keeps `created == 1, reused == 20, overflow == 0`; pool counters
  only create when no parked slot exists (a one-decoder browser falls back to a
  hard cut and still reuses its single element).
- **Tracks.** `WebVideoPlayback.tracks` (the engine's own list) stays
  `MediaTracks.none` because `<video>` exposes no container streams, and
  `WebVideoEngine.supportsPairedAudio` is false. The player attaches the
  item's canonical streams from Jellyfin `PlaybackInfo.MediaStreams` through
  `CanonicalTrackPlayback`/`effectiveTracksOf` on browser direct/local routes,
  so the OSD/picker show the real audio/subtitle lists and the stream-selection
  cascade runs against them. The local FFmpeg remux/transcode path maps the
  chosen audio ordinal (`audioIndex`); a direct `<video>` source cannot switch
  audio or render subtitles and says so instead of pretending. The debug
  overlay and Diagnostics report what the engine exposes.
- **Diagnostics and performance on the web.** `DiagnosticsPage` gained two
  non-interactive rows: **Video engine** (`browser <video> · browser media
  stack`) and **Player capabilities** (`players at once: 2 · paired audio: no ·
  opens at position: yes`, built by `engineCapabilitiesLabel` from the same
  `videoEngine`/`playbackCapability` seams). The debug overlay shows the engine,
  decoder preference, players-at-once and paired-audio rows; `PerfStats` frame
  timing and `VideoStallTracker` still report (timers work in a tab), while
  `ProcessStats.available` is false on the web because `sampleProcess()` is
  null there, so the System section says "not available here" instead of
  showing fake 0% CPU / 0 MB RSS. Log file paths are replaced by the in-memory
  ring (see "Web platform services"), and no platform-channel/missing-plugin
  exception reaches the page.
- **Validation.** `test/web_media_capability_chrome_test.dart` (MP4 supported,
  MKV/AC3 unsupported, missing metadata unknown, decodingInfo size/channels,
  canPlayType fallback, cache, 2-player budget); `test/web_video_engine_chrome_test.dart`
  (open/play/end, continuous next programme on one element, 20 repoints
  `created=1/reused=20`, unsupported source throws `UnsupportedMediaException`,
  cleanup); `test/web_parity_chrome_test.dart` (Diagnostics engine/capability
  rows and no platform exception; debug overlay capabilities and "not available
  here" process metrics). #192's same-origin mock-backend run already covered
  the full channel: supported MP4 aired, an unsupported MKV item made no stream
  request and showed the notice, and the next programme resumed.

## Settings screen structure

`SettingsPage` is a short root with three sections and a flat list of rows on
each leaf page, so the remote model (Up/Down move focus, Select activates,
Back pops) is unchanged:

- **Connection**: Connection (`SetupPage`), Server (`ServerUrlPage`), Plugins,
  Offline cache.
- **Player**: Playback, Picture & overlays, Sound.
- **Device**: Remap controls, System.

`Playback` holds preload lead, channel switch delay, Select/guide shortcuts,
the optional transcode choice, the Android video engine and — on the browser —
Continue in the background and Picture-in-picture. `Picture & overlays` holds
interface size, live picture in the guide, animations, channel-change fade,
banner time/corner, dimmer level and the always-on clock with its opacity and
size. `Sound` holds leveling, target and max boost. `System` holds start in
full screen (desktop only), log level and Diagnostics. Every moved row keeps
its `settings-*` key, value and conditional visibility; `SettingsScaffold` and
the `SettingsPageState` mixin in `pages/settings_common.dart` provide the
shared UiScaled/FocusReveal frame, Back handling and settings load, and
`test/settings_sections_test.dart` pins the grouping and the browser rows.

## Web background playback and Picture-in-Picture

The browser player keeps two browser-only behaviors behind
`SettingsService.backgroundPlaybackEnabled` and
`SettingsService.pictureInPictureEnabled` (both `true` by default and only
shown on the web in Settings -> Playback):

- **Background playback.** `shouldSuspendForLifecycle`
  (`lib/services/playback_lifecycle.dart`) keeps the existing teardown on
  `hidden`/`paused` for native platforms, but the web player sets
  `_keepPlayingInBackground` from the setting and skips `_suspendPlayback()`.
  Returning to the tab therefore does not reload the channel. The `<video>`
  element's audio keeps the tab in the foreground exemption of the Page
  Visibility timer throttling while it is audible; a browser that throttles
  must still keep the element clock advancing. The mosaic preview still stops
  when the app hides.
- **Picture-in-Picture.** `WebVideoPlayback` implements the optional
  `PictureInPicturePlayback` seam (`lib/video/video_engine.dart`) and leaves
  `HTMLVideoElement.disablePictureInPicture` false while the setting is on
  (true when off). One Media Session `enterpictureinpicture` handler is
  registered per page and picks the most recently played eligible playback;
  it is installed even when the setting is off and then does nothing, which
  also blocks Chrome 142+'s browser-initiated Auto PiP. Chrome 134+ desktop may
  call the handler when the user switches tabs (eligibility: handler
  registered, audible media, audio focus, top-frame media, Media Engagement
  Index or a site permission; Chrome may show a permission prompt), and
  Chrome Android 105+ exposes the standard `requestPictureInPicture` API.
  The decorative mosaic preview and the gap slate call
  `setPictureInPictureEnabled(false)` so they never become candidates. Closing
  the PiP window pauses the channel through the playback's
  `setOnPictureInPictureClosed` callback instead of leaving audio running in a
  hidden tab; returning to the tab (`visibilityState` becomes visible, the
  "back to tab" control) keeps playing in the page. The decision is the pure
  `shouldPauseOnPictureInPictureLeave` policy
  (`lib/video/picture_in_picture_policy.dart`). The common Chrome PiP path is
  covered by `test/web_video_engine_chrome_test.dart` and the
  settings/lifecycle/policy by the VM tests.

## Client dimmer

A software dimmer lowers the picture's brightness: `DimmerOverlay`
(`client/lib/widgets/dimmer_overlay.dart`) is a black layer of adjustable
opacity, the last child of the player page's `Stack`, so it covers the video,
the OSD, the EPG and the pickers alike. It ignores pointers and never takes
focus. It is driven by `Dimmer.active`/`Dimmer.level` (`lib/dimmer.dart`)
through a `ListenableBuilder`, never `setState` on the page (GL-texture rules).
The mosaic has no layer.

- **Level.** 10 to 80% in steps of 10, 50 by default (`dim_level_percent` in the
  config file, else the user's saved level from Settings -> Dim level or the
  dialog).
- **Persistence.** Both the level and the on/off toggle are saved
  (`dim_level_percent`, `dim_active`), so an update, a crash or a power cycle
  brings the picture back as the viewer left it and nobody has to find the
  button again after every install. An installation nobody dimmed has no
  `dim_active` and starts undimmed, which is what a first run should look
  like; a viewer who dims and then dislikes the dark start turns it off once
  and that is remembered too.
- **OSD.** A dimmer button sits next to the audio and subtitle buttons. In OSD
  focus mode Select toggles the dim. While dimmed, a level chip appears beside
  the button: Select on it opens the level dialog, the six-button path from the
  OSD. Holding Select on the button (or a long press with a pointer) opens the
  same dialog: an accelerator only.
- **Dialog.** Left/Down lower, Right/Up raise, Select saves, Back cancels
  (restoring the previous state). The dim shows live behind it; saving leaves
  the dimmer on. Settings -> Dim level opens the same dialog.

## Client always-on clock

The OSD already shows the local time in its top-right corner, but only while it
is on screen. The always-on clock keeps it there with the OSD closed: a setting
(`Settings -> Always show the clock`), on or off, off until chosen.

- **Where.** `ClockOverlay` (`client/lib/widgets/clock_overlay.dart`) is a
  `Positioned` child of the player's `Stack`, last but one: above the video, the
  watermark, the OSD, the guide and the dimmer (a dimmed picture is exactly when
  you want the time). It is drawn on the player only, never on the mosaic, and
  it stays hidden whenever it would duplicate one of those.
- **When.** It steps aside while the OSD is visible (the OSD draws its own clock
  in the same corner) and while the full-screen guide is open (which has its own
  time header). Both are `ValueListenables` the page already owns
  (`_osdVisibleNotifier`, `_epgOpenNotifier`), so nothing here calls `setState`
  on the player page (GL-texture rules).
- **Look.** Opacity from 20 to 100% in steps of one choice (default 80) and a
  size factor over the OSD clock's font size, 0.6 to 2.0 (default 1.0). Both are
  percent-styled in Settings and persisted (`clock_opacity_percent`,
  `clock_scale`); the state is `ClockOverlaySettings` (`lib/clock.dart`), seeded
  from `SettingsService` at boot the way the dimmer's level is. The text carries
  a black shadow so it stays readable over bright picture at low opacity; no
  background box is drawn.
- **Ticks.** A one-second timer that only calls `setState` when the minute it
  shows actually changed, so the widget repaints twice an hour at most.
- **Not configurable.** The corner is fixed (top-right, where the OSD puts its
  own clock) and the color is the player's white: the feature exists to keep the
  time visible, not to become a widget editor.

## Channel change: the banner and the delay

The delay commits through `_switchToChannelIndex(..., immediate: true)`: arming a
second time from the commit restarted the delay against itself, so the switch looped
for ever and the guide never advanced (found by tracing `_armPendingSwitch`, which
re-armed its own target in a tight loop). The announcement (`_pendingChannel`) is
published through `_announceNotifier`, not a plain field: nothing rebuilt the OSD
when it changed, so a press that armed a switch left the OSD showing the old channel
until something else happened to rebuild the page.


A channel change used to be immediate in the worst possible way: the picture
went black, a spinner appeared, and the only thing on screen said
`1001 · Dizzy Channel`. It now takes three steps, and each one exists for a
reason a viewer can feel.

**1. The banner** (`lib/widgets/channel_banner.dart`). Selecting another channel
puts a compact card in a corner — channel logo, number and name, the program on
air with its synopsis and its `start–end` span — instead of the full-width OSD.
It is drawn from the offline cache, so it is right before anything is opened: the
guide already knows what is on the channel, and the stream is only how it is
watched. Corner and lifetime are Settings (`Channel banner corner`, `Channel
banner time`); the default is top-left and 6 s counted from the moment the new
picture is up, not from the key press, so a slow source does not eat the
announcement. A hard cap (`bannerHardLifetime`) still removes the card when a
channel never comes up at all, and the spinner says the rest.

**2. The delay** (`lib/channel_switch.dart`, Settings -> `Channel switch delay`,
3 s by default, `Off` available). It applies only to channel surfing with the
UP/DOWN keys (and the equivalent swipe): between the key press and the picture
there is a window in which the previous channel keeps playing. Nothing is
opened, nothing is torn down, and a second press simply restarts the window with
a new target: a viewer surfing five channels in three seconds contacts the media
server zero times, and the banner walks through the channels while the picture
stays on the one they were watching.

A channel picked from the EPG, the channel lists, a typed number, a watch link or
the OSD's recent-channel cards is a choice, not a surf, and tunes at once. Select
pressed while a change is still waiting out its delay also commits the announced
channel at once instead of opening the OSD. Surfing away and back to the channel
still on air before the delay ends cancels the announcement without tearing down
or reopening the stream that never stopped.

**3. No head start, and that is deliberate.** The delay hides the *decision*, not
the load: the real load starts when the delay ends, and the picture of the channel
being left gives way to the spinner then (the banner keeps announcing the target,
so what is on screen still says which channel is coming). The obvious improvement
— open the next channel behind the old picture and swap when it is ready, so the
change looks instant — was implemented and removed: it kept two controllers alive
across the switch, and on fvp/libmdk that wedged the frame pipeline in the one
suite that guards a channel switch right after a live `setAudioTracks` (the test's
own `pump` never returned). Pausing the outgoing controller, not drawing it, and
drawing it as a third video layer all stalled the same way. A slow switch is a
slow switch; a frozen player is a bug. Anyone who wants the head start back has to
find a way to keep the outgoing controller on its own surface and element (its
own Stack slot, no detach, no second `VideoSurface`) — and prove it with that
suite.

**The OSD works while a channel loads.** It used to be a reduced line because
the OSD needs a program to describe, and `channel` only exists once the load
finished. It now reads the *guide*: `_pendingSubject` is resolved with the same
`buildGuideCells`/`osdSubjectFor` pair the guide uses, so Select over the
spinner shows the real OSD (progress bar on the wall clock, CC/audio buttons
skipped because there are no tracks yet). Select's own behaviour also changed:
with the OSD out of the way a short press opens it and a hold (>500 ms) opens the
guide directly, which is the 6-button path to the guide from a playing channel.

**The banner is not the OSD.** The OSD is what Select opens: it still carries the
transport row, the CC/audio buttons, the dimmer and the recent channels, and it
is still what an internal program transition announces (`_showOsd` on a
crossfade). Only the *automatic* announcement of a channel change moved to the
corner.

The OSD closes itself after the configured timeout (5, 10 or 30 s) in every
state: live, paused/off-live, focus mode and with the quick settings modal open.
The modal closes in the same step, so the next Select starts from the compact
OSD again instead of reopening an orphaned panel.

## The guide's channel column and details panel

The channel column identifies a row the way the reference guides do: the logo
leads (a fixed 96x48 slot, so the text starts at the same x on every row), the
number sits small above the name, and the channel on air gets a tint plus a
4 px accent edge on its left. The number never leaves, so the guide stays
navigable by number, and a channel without a logo simply starts its text where
the logo would end.

The details panel describes the focused program with what the backend already
sends on `/epg` (`overview`, `content_rating`, `community_rating`,
`production_year`, `genres`, `video_codec`, `audio_codec`, `audio_channels`,
`bitrate`, plus the art tags): the item's backdrop (else its series') behind a
dark gradient, the series logo on the left and the channel's own logo on the
right, the title, `start–end · number name · how much is left`, then a row of
bordered chips (year, rating, `HEVC 720p`, `AAC Stereo`, the length, the
community score) and the synopsis. The synopsis box reserves a fixed height for
its three (or six, expanded) lines, so the panel does not resize as the focus
moves along the guide — and the progress slot is reserved the same way.

Opening the guide centres the channel on air in the list instead of leaving it
wherever it happens to be: `_centerRow` clamps to the list's own ends, so a
channel near the top or the bottom shows no empty space.

## The OSD's buffer indicator

`PlaybackState.bufferedUntil` already existed (both engines report it); the OSD's
progress bar now draws it. The bar is the playhead, the segment behind the played
part is "already here", and the gap between them is what the network still owes.
It answers the question a viewer actually asks when a picture stops: a freeze
with a healthy buffer ahead is a decode/render problem, a freeze at the edge of
the buffer is the network. An engine that cannot report a buffer draws the old
plain bar, and a buffer that only covers what has played promises nothing extra.

## Client boot: what runs before the first frame

The boot is measured, not estimated: `BootTrace` marks each phase and logs
`boot: phases (ms since start)`. Numbers from a desktop run (release build,
warm cache, backend on the LAN):

| phase | measured |
|---|---|
| launcher: release check at GitHub (`prepare`) | 650-900 ms, budget 120 s |
| process start to `main()` (Flutter engine, GL) | ~210 ms |
| `main()` to first frame | 6-9 ms |
| offline runtime open (`runtime_open`) | 44-892 ms (warm/cold page cache) |
| channel load (`runtime_open` to `channel_on_air`) | 136-932 ms |
| backend on the LAN (`/healthz`) | 0.8 ms |

Two things follow from that table, and both are implemented:

- **No network before the picture.** The release check is the only network call
  the start used to wait for; it now runs after the app is starting (see
  "Headless auto-update"). A prefetched DNS/TCP connection would buy nothing
  here (0.8 ms on a LAN), so there is none.
- **The offline runtime opens early.** `main()` starts
  `OfflineRuntime.ensure()` (only for a configured install — a pairing run has
  no business opening a schedule cache) before the engine is registered, so its
  SQLite open overlaps the engine start and the first frame. Every later caller
  gets the same instance: `ensure()` hands back the future already in flight,
  so this costs nothing and cannot open a second cache.

### Boot prefetch (the channel's own resolve, before the UI)

The expensive half of starting a channel is not in the app: on a plugin-backed
channel it is one backend call, `GET /catalog-items/{id}/play`, which waits for
an extractor run (250-350 ms when the plugin's cache is warm, seconds when it is
not). Everything that call needs is known before the first frame — prefs say
which channel, the guide is on disk — so `prefetchFirstChannel()`
(`client/lib/main.dart`) resolves it in parallel with `runApp` and the page's
own boot, and stores the answer in `StreamCache`, which is the same cache the
player's `_entrySource` reads. The work is therefore reused, not merely warmed.

The rules it follows, each one there to avoid making something else worse:

- Only for the channel the app goes **straight into** (`lastWatchedChannelId`).
  A mosaic start has no route yet, and pre-resolving a guess would cost the host
  an extractor run for a channel nobody opens.
- Only the **head unit**, computed by `headUnitOf` — the same choice
  `_loadAndPlayChannel` makes (the program on air expanded by
  `unitsOfProgram`, joined where it already started), so the prefetched url is
  for the item and position playback will actually ask for.
- Only when that unit needs a plugin at all: a media-server item is a plain url.
- Only through the **normal mode order** (`pair` first), so a prefetch never
  opens a remux process on the host for nothing.
- Never awaited and never retried: anything that fails (no cache, offline,
  extractor down) just loads the old way one settle later.

## Plugin playback cache

A plugin-backed item has no url until somebody asks the backend, and that answer
is expensive on the host (an extractor run, plus a remux process for `remux`),
so it is kept in memory for `pluginStreamReuse` (45 s) by
[`StreamCache`](client/lib/cache/stream_cache.dart). It is deliberately not part
of the offline cache: nothing survives the process and nothing is written to
disk, because the url carries the plugin's token, expires, and a `remux` stream
exists only while its process does.

The cache is keyed by the item and by the **position bucket** the request falls
in (`streamPositionBucket`, 2 s), which is what lets a resolve started at boot
(when `now` is not yet the position playback will use) be the one playback
uses. A shared answer never changes what the picture should show:

- a `pair` (or a `single` file) is the item from its own zero and the player
  seeks to the position it wants, so sharing costs nothing;
- a `remux` is cut where it was asked to start, so a reused one plays from the
  position it was cut at — at most one bucket behind the wall clock, the same
  slop `epgSyncTolerance` already allows between the guide and the picture, and
  the player reads every position from that stream's own start
  (`_playbackOffset`), so the OSD stays consistent with what is on screen.

A url is dropped the moment an open with it fails (`forget`), whatever the reuse
window says.

## Leveling the channels

A channel change used to be a level jump: over 30 s windows, a sample of the
library spans 9.5 dB between two channels and up to 10 dB inside one film. The
client levels it with a static gain per piece of audio (ReplayGain, not a
compressor): nothing is re-encoded and the audio path is untouched.

- **Where the number comes from.** The device measures it (`LoudnessChannel.kt`
  over `Media3Probe.kt`): ExoPlayer reads the stream, the platform MediaCodec
  decodes it, and a `ForwardingAudioSink` reads a duplicate of every decoded
  buffer, so nothing is heard and the audio continues untouched. The measurement
  is ITU-R BS.1770: K-weighting, 400 ms blocks with 75 % overlap, a -70 LUFS
  absolute gate and a -10 LU relative gate.
- **Why on the device.** Not a shortcut — the accurate path. The platform
  decoder applies Dolby downmix/dialnorm, so an ffmpeg measurement behind the
  backend lands up to 8 dB away from what a viewer hears (AC3 -7.8 dB, EAC3
  -3.9 dB, measured on the same windows).
- **A position can be asked for.** ExoPlayer seeks by reading the container
  index with range requests, which is how a tune-in mid-programme already works.
  `MediaExtractor` cannot seek over HTTP on the same box (its sample time stays
  at 0), so a probe built on it can only read a file's head.
- **Two numbers, and the lift follows the item.** The mix carries a *boost*
  (`AudioPreamp.kt`, a `LoudnessEnhancer` on audio session 0) and the player
  carries a *volume* (`min(10^((target - LUFS - boost)/20), 10^((-1 - peak -
  boost)/20))`, both terms attenuations, the smaller wins: the average level and
  the peak ceiling). The boost is `target - LUFS` of the quietest item alive, 0
  when everything is loud enough, and capped by
  `loudness_max_boost_db` (15 by default).
- **Why the boost had to stop being a constant.** It used to be a fixed +12 dB
  (this installation ran +9). A player volume stops at 1, so the loudest the app
  could ever deliver was `item + pre-amp`: every item quieter than
  `target - 9` played below the target with nothing left to lift it. Measured on
  the device over 13 consecutive transitions: **7 reported gain 0.0 dB** — the
  ceiling — and the quietest item of the session (-39.4 LUFS) played at -30.4
  against a -18 target. That is what "the app is quieter than everything else, so
  the television volume gets raised, so every other app is too loud" was.
- **One boost, many volumes.** The effect sits on the output mix, so
  overlapping items share one number: the quietest of the set decides and
  re-computes every live player's volume. During a crossfade both sides take the
  same boost and each one's volume keeps its own item on the target, so a quiet
  bumper does not fight the film it is fading into. Attaching the effect to the
  mix instead of a player session is what keeps `video_player_android`
  unpatched. Where the platform refuses it, `hasControl()` is false and leveling
  degrades to attenuation only.
- **The cap is audible, the level is physics.** Past +15 dB the limiter is doing
  most of the work on a quiet item, which is heard as pumping; and an item with a
  16.7 dB crest cannot reach a -14 target without clipping whatever the cap says.
  Both cases end 3-10 dB under the target, on purpose, instead of pumping or
  clipping.
- **Defaults**: `loudness_target_lufs` -14 (the level the streaming services sit
  at, so the app needs the same television volume as everything else) and
  `loudness_max_boost_db` 15. An install that updated from the fixed pre-amp
  model carries `-18`, which was chosen *next to* a +12 dB lift and is therefore
  the old policy rather than a choice: it is replaced by the new default once
  (`SettingsService.loudnessTargetLufs`, and only while `loudness_max_boost` has
  never been written), otherwise the update would keep playing 4 dB under its own
  target.
- **Nothing known is not nothing needed.** An empty set of levels — a channel
  change before its first measurement — keeps the boost in force instead of
  dropping it to zero. Measured on a device before this rule: +11.9 dB fell to 0
  and rose to +15 within 2.7 s of the switch, a 27 dB step in the middle of it.
- **What is remembered is the measurement, never a volume.** A volume only means
  anything next to the boost it was computed against, and the boost moves with
  every item, so the device stores `LUFS|peak` per item (and per channel, for the
  boot case). The prefix changed with the meaning
  (`loudness_level_item_`), so an installation that measured under the old model
  simply measures again instead of trusting a number that now means something
  else.
- **How it is applied**:
  - during the preload the item is measured at its start and remembered, so the
    800 ms crossfade into it carries the right level instead of a correction
    heard seconds later;
  - an item measured before enters at its own level, its boost and volume applied
    together, and nothing is decoded;
  - a channel change enters from the channel's own prior — its last level — when
    nothing is playing yet (a boot), and from the volume in force when something
    is, so the change does not jump. With nothing known at all it enters at the
    level of the loudest material the library holds: the correction can then only
    go up, so the error is always on the quiet side. The point being watched is
    measured (5 s of audio) and the correction ramps in — over 2 s up, over 4 s
    down;
  - a window with too little signal (under 4 blocks) keeps the current level;
  - a mid-programme window levels that playback only; it is not stored as the
    item's level, so an unlucky quiet scene cannot become the item's gain;
  - before an item's level is remembered, a second window is measured at 40 % of
    the item. Two windows of the same item differ by 2.6 dB typically and 9.8 dB
    at p90; past 6 dB they are not describing the same audio (a malformed file
    measured 14 dB apart at two offsets), and the item is then left unleveled
    rather than remembered with a guess. When they agree, the remembered level
    takes the louder average and the higher peak: a level is trusted forever, so
    each half takes the side that needs less help;
  - a different audio track is a different master — one film carries a 2.0 dub at
    -6.2 LUFS and a 5.1 track at -26.9 — so choosing another track forgets the
    item's level and levels again at the current position.
- **Config**: `loudness_enabled` (default true), `loudness_target_lufs` (-14) and
  `loudness_max_boost_db` (15). All three are also settable in Settings, since
  Android has no config file to edit. `loudness_preamp_db` (the old fixed lift)
  is not read at all: as a ceiling, a stored 9 would cap a quiet item 6 dB under
  the target, which is the bug this replaced.

Cost on the box (Amlogic S905X over 5 GHz): 5 s of audio takes 2.6-4.6 s of wall
clock, 10 s takes 5-10 s, and a probe running while a channel plays drops no
frame. The preload measures two windows, which fits in the 20 s preload lead.

Three things keep that affordable, because a channel of bumpers is measured a lot:

- **the window follows the item** (`loudnessMeasureWindow`): half of what is left
  of the item, never more than 5 s and never less than 2 s. A 5 s bumper is
  measured on 2.5 s instead of decoding past its end for a full window;
- **the probe decodes faster than real time** (`PROBE_SPEED`, 4x). Only the wall
  clock changes: the metering sink reads the decoded buffers *before* the sink
  applies the speed, so the content is the same;
- **the player lives on its own thread** (`playheadtv-probe`), because the speed
  is wasted if the stop is late. Measured on the device with the player on the
  main thread: the "enough audio" signal was posted there, the stop waited for
  the app to come back, and the probe decoded **27.8 s of a 5 s window in 7.5 s
  of wall clock** — the faster it decoded, the further it ran ahead. On its own
  thread the same measurement is `decoded=5.02s, blocks=47` in 2.2-3.8 s,
  including connecting to the server, and a measurement never competes with the
  frame the viewer is watching. The sink also stops counting at the window, so
  the meter's number is the window that was asked for.

## Client preload lead

The client prepares the next unit (creates and initializes its controller) a
"lead" before the current one ends. The configured lead is 20 s by default,
5 to 60 s (`preload_lead_seconds` in the config file, or Settings -> Preload
lead, which steps through fixed choices with Select). `lib/preload_lead.dart`
holds the pure policy:

- **Adaptive.** `PreloadLeadTracker` keeps the duration of the last four preload
  attempts (create + initialize, failures included). The effective lead is
  `max(configured, 2 x slowest + 2 s)`, capped at 90 s (or the configured value
  when larger), so a slow library gets more time without tuning and the lead
  decays back as fast preloads replace the slow samples.
- **Short items.** An item shorter than the lead preloads right after it starts;
  the `minTransitionInterval` floor still applies to a malformed clip shorter
  than 5 s, but a positive remainder of a real clip (a channel tuned in or a
  resync near its end) is kept as measured. Clamping 0.47 s left of a 5 s
  filler to 5 s froze the channel on its ended frame, and repeating that after
  each late seek turned it into a slideshow of final frames (`transitionDelay`
  in `lib/preload_lead.dart`, unit-tested).
- **No dead stop.** A failed attempt is retried after 1, 2, 4, 8 s, then every
  16 s, and the status shows an error only after four failures, without ever
  giving up. When the transition arrives before the preload is ready, the
  current item (or the gap slate) stays on screen and the crossfade happens as
  soon as the preload is ready. One preload runs at a time per channel; a
  channel switch drops any attempt in flight and disposes its controller.
- **Promotion.** The parked controller has not read anything since it was
  opened, so the connection it holds can be closed as idle; the engine reports
  that only when the item is asked to play, which is the transition itself. So
  the incoming item is started (and judged, by `judgePromotion` in
  `lib/playback_promotion.dart`) before the fade begins: an item that shows
  progress is promoted at once, a failure reopens the same unit
  (`playbackPromotionAttempts` = 2) and, still failing, the channel resumes it
  with a hard cut. The fade never starts on an item that has not shown a
  picture, the item on screen keeps the screen meanwhile, and no unit is ever
  skipped. The same promotion runs before the slate leaves after a gap hold,
  where the item waited even longer.
- **End of a crossfade.** The transition follows the schedule entry, not the
  file, so the outgoing file may still have material left. Its volume is set to
  zero, it is paused and disposed (through the GL queue) when the ramp ends,
  whatever its platform calls do (each is bounded and never throws), so at most
  one controller is audible. The next transition is timed from the moment the
  incoming item started (minus the point it joined at after a resync), so
  transitions do not drift by the length of the ramp.

## Cannot play it here: the media, not the channel

A self-hosted library is not one format. The measured case is a 320x240 MPEG-4
Part 2 file in an AVI (954 of them in one library): ordinary on a desktop, and on
one set-top box the platform decoder `OMX.amlogic.mpeg4.decoder.awesome` refuses
to instantiate (`OMX_ErrorInsufficientResources`, `-12`) while Media3 reports
`format_supported=YES` and then fails the renderer. Media3 has no decoder
fallback unless the player asks for one, and the `video_player` plugin does not,
so the item can never start.

**The channel says so and does not play it.** Opening an entry the device cannot
decode is not a source failure to be retried - it is a permanent answer, and
retrying it is what turned one bad episode into 49 players in fifteen minutes, a
full 160 MB Java heap and a process aborted by the ART.

- **Ask before opening.** `lib/video/playback_capability.dart` is the seam;
  `CodecProbe.kt` answers it from `MediaCodecList.findDecoderForFormat` - a
  registry lookup, so no codec instance is created and nothing has to be cleaned
  up. The codec name comes from the guide: `GET /epg` carries `video_codec`,
  `container`, `width` and `height` per entry and per tail clip (all optional;
  an older backend sends none, and "no answer" always means "try it").
- **`unsupported` means no player at all.** `_createControllerOnce` throws
  `UnsupportedMediaException` before any engine object exists, and `retryOpen` is
  told not to retry it.
- **A decoder that refuses is the same answer.** `isUnsupportedMediaError`
  recognises `MediaCodecVideoRenderer error`, `Decoder init failed` and the
  libmdk equivalents in an open failure: that unit is added to the player's
  session set of unplayable ids and takes the same path.
- **The waiting state.** `_enterUnplayableWait` tears down both slots and any
  parked preload (the reason a decoder refuses is often that none is free),
  clears `_onAir` so the picture watchdog cannot reopen, and draws
  `PlayerUnplayableNotice` where the picture would be: what cannot play, why, and
  when the channel is back. A timer at the end of that program reloads the
  channel, so the viewer does nothing.
- **Nothing else may spin on it.** The preload stops trying an unplayable unit,
  the transition puts the channel into the waiting state instead of fading into
  it, and the hard-cut path (`_resumeAt`) does the same. The preload also has a
  bounded budget ([`preloadMaxAttempts`]) now: "never gives up" meant a new
  player and a new MediaCodec every sixteen seconds for as long as the item was
  due, and `_awaitPreload` had to be taught to give up with it instead of
  spinning on a completed future.

The reopen budget follows the same rule. `PictureLostWatcher` gets
`playbackPictureLostReopensBeforeGivingUp` reopenings, but the counter used to be
cleared by a controller that merely *opened*: an item whose engine died three
seconds in reported healthy, zeroed the budget and reopened the channel seven
times in eight minutes. It is now cleared only after
`playbackHealthyBeforeReset` of a position that is really advancing.

`android:largeHeap="true"` is the safety net, not the fix: on the measured box
`dalvik.vm.heapgrowthlimit` is 160 MB, and a churn bug that reaches the ceiling
ends with `SIGABRT` on the raster thread.

A transcode is deliberately not the answer here: the client asks the media server
for the file as it is, and a program it cannot decode is reported, not
transcoded.

## Channel timeshift

`TimeshiftState` (`client/lib/services/timeshift.dart`) gives the player a
virtual timeline: `virtualNow = wallUtc - offset` while playing, or a frozen
instant while paused. The state lives in a `ValueNotifier` on
`_ChannelPlayerPageState` (never `setState`, GL-texture rule) and is read by the
player, the desktop OSD and the phone UI.

- **Pause and resume.** Pausing freezes the virtual instant, cancels the advance
  timer, pauses the active controller and makes the stalled-picture watchdog
  ignore the intentional stop. Resuming installs the paused duration as lag,
  plays the same media and re-arms the transition timer from the current
  position, so the viewer stays behind live with the standard off-live UI.
- **Seek.** Rewind/fast-forward moves 10 seconds bounded by the current
  `ChannelEntry` start/end. Direct and local-transcode sources seek in place;
  a Jellyfin server-transcoded stream starts at the requested `StartTimeTicks`
  (the resolver carries it on the final stream URL, see "Client video engine"),
  so a seek outside the stream reloads the channel timeline at the target
  instant. The OSD progress and program transitions follow the virtual clock.
- **Program skip.** Previous/next program reads the cached guide around the
  current program (`previousProgramBefore` / `nextProgramAfter`,
  `client/lib/epg_navigation.dart`) and reloads the timeline at the neighbour's
  start, skipping hidden filler entries. Back to Live first tries an in-place
  seek to the live wall position when the source is direct/local and the live
  edge is still inside the current unit (`goLiveInPlaceTarget`); it resumes the
  paused player and keeps the media element mounted. Server-transcoded streams
  and live edges in another unit reload at the wall clock.
- **Reset boundaries.** Switching channel, leaving the player or a fresh
  lifecycle resume resets the offset to live. While off-live the cache
  reconciliation and wall-clock resync are suppressed; the viewer keeps the
  chosen timeline until Back to Live or a channel change.
- **Feedback.** The desktop OSD shows the status (`PAUSED`, `BEHIND LIVE
  m:ss`, `AHEAD OF LIVE`) and a Go live action alongside the enabled transport
  row; the phone shell adds a transport bar under the picture and the quiet
  live pill switches to an amber off-live label with a Go live button. The
  phone audio/OSD/logic stays shared between web and native builds.

## Client video engine

The client talks to the video engine only through `lib/video/video_engine.dart`:

- `VideoEngine` creates playbacks (`createNetwork`, `createAsset`), does the
  one-time process setup (`register()`, called from `main()`) and names itself
  and its decoder policy for the debug overlay. `videoEngine` is the one in use;
  `useVideoEngine` replaces it (a test double, or a per-platform choice at
  startup) before any playback exists.
- `VideoPlayback` is one media being played or prepared: `open`, `play`,
  `pause`, `seekTo`, `setVolume`, `setLooping`, a `state` snapshot
  (`PlaybackState`: initialized, playing, buffering, position, duration,
  buffered-until, frame size, volume), the `tracks` it found (`MediaTracks`),
  `selectAudio`/`selectSubtitles`, `tune` and `dispose`. `VideoSurface` draws one.
- The fvp engine hands libmdk a decoder priority (desktop: `CUDA > VAAPI >
  VDPAU > FFmpeg`; Android keeps the platform order). `setVideoDecoderPreference`
  replaces it before `register()`, from `video_decoders` in the config file or
  `PLAYHEADTV_VIDEO_DECODERS`. It is a support knob, not a preference: a machine
  can crash or stall inside one decoder — measured on a desktop where the CUDA
  path logged `cuCtxPushCurrent` errors and then segfaulted inside `libmdk.so`
  with `libnvcuvid.so` mapped in the core dump — and the owner must be able to
  drop that name without waiting for a build. The order in force is logged at
  boot (`[video] decoders: …`) and shown by `decoderSummary`.

- **The native mdk SDK is pinned, not nightly.** The fvp CMake step downloads
  `mdk-sdk-linux-x64.tar.xz` from the sourceforge *nightly* folder unless a
  checksum is given, so the same client commit built to different native code on
  different days. On 2026-12-10 the nightly (mdk 0.40.1) reached the release and
  then segfaulted inside `libmdk.so.0` before the first frame on an Ubuntu 24.04
  machine with a GTX 1050 Ti — the app would not even open, while the same Dart
  code on mdk 0.38.0 played. `client/tool/package_linux.sh` therefore exports
  `FVP_DEPS_URL` and `FVP_DEPS_SHA256` (0.38.0, from the mdk-sdk GitHub
  release) before the Linux build; the release workflow and any local packaging
  run inherit it, and the checksum is the one the download is verified against.
  Bump both together and play the result on a real GPU before releasing. The
  checksum is per archive, and only the Linux build is pinned here (Android
  builds its own SDK archive); the version is logged by the packaging script.
- **The native libraries are re-pointed at their own directory.** mdk 0.40
  links against libc++ and ships it with a `RUNPATH` of `$:$/lib:$/../lib:…`
  (the `$ORIGIN` never made it through CMake), so the loader cannot resolve
  `libc++.so.1` from the bundle's `lib/`: `RUNPATH` is not transitive, and the
  client's own `$ORIGIN/lib` does not apply to a library's dependencies. The
  packaging script sets `$ORIGIN` on each `libmdk*.so*`/`libffmpeg.so*` with
  `patchelf`, which keeps the bundle self-contained for the tar.gz, the AppImage
  and the .deb alike.

- **A tune-in opens at its position; it does not seek to it.** libmdk takes the
  start position in `prepare(position:)`, and a seek issued right after an open
  is the native path that kills the read thread: on 2026-12-10 and 2026-12-11 the
  desktop client died with `SIGSEGV` (`general protection fault` in later runs)
  inside `libmdk.so.0`, and the symbolized stack is
  `FrameReaderImpl::seekTo -> scheduleForAll -> std::__tree_min` iterating a
  `std::set<int>` whose root was already garbage, on the thread the SDK names
  `mdk.read`. A core from the same family shows the other end of it:
  `PacketCache::seek` inside `PacketIOWrapper::initCache`, that is, a *new*
  player being opened while the previous one was torn down. `VideoPlayback.open`
  therefore takes `startAt`, and `VideoEngine.opensAtPosition` says whether the
  engine honours it: true for `MdkEngine` (which passes it to `prepare`), false
  for the plugin-based engines, which keep the old open-then-seek behaviour. The
  upstream SDK has had no commit since `v0.40.1` (2026-11-06), and that release
  is the one that does not start at all here, so there is no version to run to.
- **The client has its own libmdk player** (`lib/video/mdk_playback.dart`,
  selected with `video_engine: mdk`): `mdk.Player` plus its own `Texture`, and no
  `video_player` plugin in the middle. It exists for the position at open and
  because the native player's lifetime then belongs to the client — which is what
  the two-player pool needs (each `open` otherwise creates a packet cache and a
  read thread, and the crash lives in exactly that creation/destruction overlap).
  A pair (a plugin's separate audio) is attached after the first prepare and
  followed by a second `prepare(position:)`, because attaching the external audio
  resets the prepared media.
- Tracks are app-owned types (`AudioTrackInfo`, `SubtitleTrackInfo`,
  `VideoTrackInfo`), not the engine's. `selectAudio`/`selectSubtitles` take the
  0-based position in the matching list of `MediaTracks`, never the container's
  absolute stream number; the stream-selection resolver and the track picker use
  the same positions. A `TrackInfo` may also carry the media server's absolute
  `streamIndex`, display title, codec/channels and default/external/forced flags.
  For a media-server transcode and for browser routes (where `<video>` exposes no
  tracks), the player attaches the item's canonical Jellyfin `MediaStreams` via
  `CanonicalTrackPlayback`/`effectiveTracksOf`; the cascade and picker read those
  tracks, the resolver maps the chosen list positions back to the server's
  `AudioStreamIndex`/`SubtitleStreamIndex` (subtitle burn-in for server
  transcode), and a track change reopens the transcode at the current timeline
  position. Tier-1 overrides persist by track identity, so a raw index is never
  applied to a different item. Native engines keep their own lists: Media3 maps
  selection by the original group/track reference, libmdk reads `mediaInfo` live
  and paired fvp/mdk exposes the external audio track.
- **Where the stream begins is the mode's business, not the engine's.** A
  `remux` is produced at the position it was asked for, so the player opens it
  where it is and the OSD adds that offset back (`_playbackOffset`); a `pair` or
  a `single` file is the item from its own zero, so the player seeks and adds
  nothing. `_entrySource` returns the difference as `startOffset`, and
  `_createController` carries it back out of the open instead of assuming it from
  `_needsPlugin`.
- Engine-specific tuning is the engine's business. `tune(PlaybackTuning)` carries
  what the app wants (the read-ahead window); the engine adds whatever it needs
  on its own (`FvpVideoEngine` sets `avsync.audio=0`, see AGENTS.md).
- **The native lifecycle serialization belongs to the engine.** `FvpVideoEngine`
  routes `open` and `dispose` through the shared FIFO (`serializeGlOp`, with its
  stall valve) because libmdk's GL threads are process-global; `lib/main.dart`
  and the mosaic never call `serializeGlOp`. A new engine decides for itself
  whether it needs a queue.
- **A playback can carry a second, audio-only source** (`createNetwork(uri,
  audioUri:)`), which is how a plugin's `pair` is played (`docs/PLUGINS.md`
  "Modes"). `FvpVideoEngine` attaches it with mdk's `setExternalAudio` **after**
  `initialize`, then activates the track: preparing a media url resets the
  external media (mdk's own note on `setMedia`), so attaching it first is silent.
  The caller's `seekTo` runs after the attach and mdk applies it to the whole
  timeline — measured on a real pair, a tune-in 5874 s into an item had its audio
  correlate 0.96 with that position and 0.09 with the file's start, and the
  picture opens in ~300 ms. mdk does not list the external track in
  `getMediaInfo()`, so `tracks` (the overlay, the audio picker) show no audio for
  a pair, which is right for one track. `VideoEngine.supportsPairedAudio` decides
  whether the player offers `pair` at all (`pluginPlaybackModes`). `ExoVideoEngine`
  reports true as well, through a player of its own — see "Paired playback on
  Android" below.
- Three implementations exist, all in `lib/video/`: `FvpVideoEngine` (libmdk,
  every platform), `ExoVideoEngine` (ExoPlayer/Media3 through
  `video_player_android`, Android only; see "ExoPlayer engine" below) and
  `Media3Engine` (the host's own Media3 player, Android only; see "The host's own
  Media3 player" below). The default is per platform: libmdk on the desktop,
  `Media3Engine` on Android. It was libmdk on Android too, until a television box
  was measured: there it never reached AMediaCodec and decoded 1080p in software,
  **two frames per second** with three of four cores busy, against Media3's 24
  frames per second on the hardware decoder with the app at 56% of one core. Both
  remaining engines stay selectable through `video_engine`. They share
  `ControllerPlayback`, the playback control, state and view on top of the
  `video_player` plugin's controller. Only `lib/video/` imports `fvp` or
  `video_player`; `test/video_engine_boundary_test.dart` fails when anything else
  does (its one exception is the ExoPlayer engine test, which fakes the plugin). The crossfade A/B model, the gap slate and the mosaic
  preview are unchanged and sit on top of this seam.

### ExoPlayer engine

`ExoVideoEngine` exists because libmdk's Android path can leave a TV box with
sound and a black picture, while ExoPlayer drives the platform MediaCodec the
way those boxes' decoders are built for. It is opt-in and never chosen for the
user:

- **Choosing it.** `PLAYHEADTV_VIDEO_ENGINE` (environment), else `video_engine`
  in the config file, else the choice saved in Settings -> "Video player"
  (Android only, applies at the next start), else `fvp`. `exo` anywhere but
  Android, and any unknown value, fall back to `fvp` with a warning in the log;
  the app never fails to start for a bad engine name
  (`resolveVideoEngineKind`, `selectVideoEngine`).
- **Languages.** Stream rules are authored against the three-letter tag a
  container carries (`por`, `eng`), which libmdk reports. Media3 reports the
  shortest form (`pt`, `en-US`). `canonicalLanguage` (`language_code.dart`) maps
  it back to ISO 639-2/B, so the same file resolves to the same track whichever
  engine plays it. Add a pair there when a language is missing; an unknown tag
  passes through unchanged.
- **Tracks.** The plugin reads tracks asynchronously and `tracks` is
  synchronous, so `open()` reads them once. `selectAudio` takes the position in
  that list, translated to the plugin's `groupIndex_trackIndex` id.
- **Limits of the plugin** (not of the app). Embedded subtitles are not exposed:
  `tracks.subtitle` is empty, so the OSD's CC button is dimmed and a rule that
  demands a subtitle language does not match. The read-ahead window cannot be
  tuned. One audio track plays at a time. There is no software fallback: a codec
  the device cannot decode does not play.
- **Audio focus.** Players are created with `mixWithOthers`, so none asks for
  audio focus; otherwise the crossfade's incoming player would make ExoPlayer
  pause the one fading out.
- **No GL queue.** The serialization around create/dispose is libmdk's problem
  (process-global GL threads) and stays in `FvpVideoEngine`; ExoPlayer instances
  are independent.

### The host's own Media3 player

`Media3Engine` is the same ExoPlayer as `ExoVideoEngine`, but the app builds the
player itself (`client/android/app/src/main/kotlin/.../Media3Players.kt`, channel
`playheadtv/media3`) instead of going through `video_player_android`. It exists
because four things the app needs on a television are not expressible in that
plugin's API, and three of them are the only evidence an audio/video problem
leaves behind:

- **Dropped video frames and audio underruns.** Media3 reports both through its
  analytics listener; the plugin reports neither. A picture that drops frames and
  a sound card that asks for samples and finds none are a playback that is about
  to look or sound wrong, and neither is an error — nothing else in the app can
  see them. They travel in `PlaybackState.droppedVideoFrames` /
  `PlaybackState.audioUnderruns` (null on an engine that cannot count, which is
  every other one) and from there into the diagnostics sample.
- **The read-ahead window.** `tune(PlaybackTuning)` becomes a `DefaultLoadControl`
  with the app's four numbers. Media3 reads it when the player is built, and the
  app tunes before it opens, so it lands; a tuning after the open is kept for the
  next playback instead of being dropped silently (the plugin ignores it
  entirely).
- **The subtitle track list and cues.** `Media3Engine` lists `C.TRACK_TYPE_TEXT`
  groups with their language and label, which is what a stream rule matching a
  subtitle language and the OSD's track picker need. The host does not draw
  captions into its texture surface; it forwards each `CueGroup` over the
  channel (text plus PNG-encoded bitmap cues) and the client's
  `SubtitleCueOverlay` paints them over the video, so a server transcode is not
  needed for embedded subtitles. `selectSubtitles` records the choice and enables
  text selection on the player.
- **One player, every shape.** A single URL, a plugin's `pair` (merged with
  `MergingMediaSource`, as `PairedVideos.kt` already did) and an app asset go
  through the same session, so the pair path stops being a second implementation
  to keep in step.

What it keeps from the pair player, because those are the parts that were proved
on a device: the texture comes from `SurfaceProducer` and the host owns it; audio
focus is not requested (`handleAudioFocus = false`) since the crossfade fades two
players itself; `create` answers only when the media is ready, with the track
lists in the answer; state arrives as samples every 200 ms and at every change;
and the position still passes through `PlayheadClock`.

Choosing it: it is the **default on Android** since 0.10.24, after a television
box was measured playing libmdk in software at two frames per second against this
player's twenty-four on the hardware decoder. `video_engine` in the config file
(or Settings -> "Video player", which steps through `fvp` -> `exo` -> `media3`)
still picks another one; the plugin engines stay for a device where this player is
the one that misbehaves.

### Paired playback on Android

A `pair` (a video url and an audio url, `docs/PLUGINS.md` "Modes") does not go
through `video_player_android`: that plugin opens one media source per player, and
a second player would be a second picture. ExoPlayer itself merges — so the app
builds that player on the Android side and takes only the texture from Flutter.

- **The seam is the same.** `ExoPairedPlayback` (`lib/video/exo_paired_playback.dart`)
  implements `VideoPlayback`; `ExoVideoEngine.createNetwork(uri, audioUri: ...)`
  returns it, and `supportsPairedAudio` is true. Nothing above `lib/video/` knows
  the pair is handled differently.
- **One timeline.** The host merges the two sources with
  `MergingMediaSource` (`client/android/app/src/main/kotlin/.../PairedVideos.kt`,
  channel `playheadtv/paired`), so a single `seekTo` moves both — which is what a
  tune-in in the middle of an item needs: the audio of that point, not of the
  file's start.
- **Open means open.** The host answers `create` only once the merged timeline is
  ready, and the answer carries the track lists, so a caller reading `tracks`
  right after an `open` that returned does not depend on a later message. State
  then arrives as samples every 200 ms and at every change; the position still
  passes through `PlayheadClock` (see "A playing position that keeps time").
- **Same limits as the one-source path**, and one more: `media3`'s load control
  is not reachable, so `tune` is a no-op, and subtitles are not exposed (an audio
  track list is: `selectAudio` addresses `currentTracks` the way the app already
  addresses tracks).
- **Audio focus** is not requested (`handleAudioFocus = false`), for the same
  reason the one-source path passes `mixWithOthers`: the crossfade fades two
  players itself.
- **Proved on a device, not in a unit test.** `integration_test/exo_pair_test.dart`
  plays a pair whose two files carry one track each (the video file has no audio,
  the audio file no picture), so a playback that reports both kinds of track can
  only have opened both; it also seeks and requires the position to advance from
  there. On the lab: `client/tool/run_android_suites.sh exo_pair_test`.

The playback surface stays a single, never-rebuilt widget per playback (see the
GL-texture gotcha in AGENTS.md): `buildView()` is called once per
`VideoSurface` build and the player places it through the same
`ValueListenableBuilder` structure as before.

### The two players the app keeps

Every engine above is used through one more thing: `PlaybackPool`
(`lib/video/playback_pool.dart`), which holds **two** playbacks for the whole
session and hands them out instead of building one per item.

- **Why.** Until 0.11.0 a channel change built a native player and released the
  previous one. On libmdk that churn is the path that corrupted its packet cache:
  the read thread died with SIGSEGV inside `PacketCache::seek` while a player was
  being opened, in `FrameReaderImpl::seekTo` while one was being seeked
  (2026-12-10 and 2026-12-11, "Client video engine" above). It also costs two GL
  cycles and two textures per zap on a device whose whole budget is one picture.
- **Who can do it.** A playback that owns its native player — libmdk through
  `MdkPlayback`, and the host Media3 player — implements `RepointablePlayback`:
  `repoint` points it at another source and `park` stops and silences it without
  giving it up. The plugin engines cannot (`video_player`'s controller takes its
  url in the constructor), so for them the pool creates on acquire and disposes on
  release, which is exactly the old behaviour. The pool notices which is which by
  asking the playback, not the engine, so no engine has to declare a capability it
  does not use.
- **Two is the whole state machine's budget.** The unit on air plus the unit the
  preload is preparing is everything the player ever holds at once: the gap slate
  and the mosaic preview are assets with their own owners. So an acquire that
  finds both slots busy is a bug in that machine, and it is answered with a
  playback the pool does not own, plus a `pool:` warning and an `overflow`
  counter — never with a silent third native player.
- **A picture surface has a shape, and it cannot change.** mdk makes one texture
  per player at the first source's frame size and cannot resize it (fvp: "we don't
  support dynamic texture size change"), and asking for a second texture on the
  same player hangs. So a source whose frame size has another shape is not reused:
  `repoint` compares the dimensions the schedule already carries with the size the
  texture has, and drops the native player *before* the open when they differ. The
  pool then opens it exactly as a tune-in always did. A schedule without
  dimensions leaves the picture in a foreign-shaped texture, which is worth the
  `mdk:` warning it logs.
- **A parked player is not a broken one.** Releases that follow a failure (an open
  that threw, a decoder that refused the file, a promotion that never started
  playing) go through `discard`, which frees the slot so the next item gets a
  fresh native player; a playback that cannot play is worse than one that must be
  built.
- **What the logs say.** `pool: created player N for host/path (players=… busy=…
  created=… reused=… overflow=…)` on every build, `pool: parked a player` on every
  release, and `pool.repoint` as a diagnostic span. The number of `created` lines
  in a session is the number of native players it built: two, unless something
  went wrong, and the log names which.

## Client controller lifecycle (leaving the player)

Every `VideoPlayback` (the engine-neutral handle, see "Client video engine") the client creates (the player's crossfade pair,
preloads, the gap slate, the mosaic preview) is registered by
`lib/util/controller_lifecycle.dart` until its dispose has finished, and every
dispose goes through `disposeController` (the engine queues its own native
teardown).

- **Leaving invalidates everything.** `_ChannelPlayerPageState.dispose()` bumps
  `_loadGeneration` (the same counter a channel switch bumps), so every load,
  preload, crossfade and gap hold still in flight sees it has been superseded
  after its next await.
- **A late controller is discarded.** A source can take many seconds to open (a
  cold library file). A controller whose open, seek or `play()` finishes after
  the page is gone, or after the channel changed, is never attached: it is
  silenced, paused and disposed (`discardController`), so nothing stays audible
  over another screen and no connection or GL queue slot is held. The same
  holds for the mosaic preview when the mosaic is left while it opens. A
  controller whose preparation fails is disposed where it was created.
- **Re-entering is a fresh start.** The next load queues its own `initialize()`
  behind the abandoned one in the GL queue, bounded by `glOpQueueTimeout`.
  `leave_during_load_test.dart` covers leaving during a slow open and playing the
  channel again.

## Client logging

The client has one logger, `Log` (`lib/log/`, pure Dart: no file system, the
updater CLI uses the same code). The file sink is a port: `LogFile` implements
`LogSink` (`lib/log/log_file.dart`) and `Platforms.current.initLogging`
(`lib/platform/platform_io.dart`) configures it from the install's log
directory; the diagnostics' `session.json` goes through the `SessionMarker`
port (`lib/platform/io/file_session_marker.dart` on disk). Call sites use
`Log.error/warn/info/debug/trace(tag, message)`
with a component tag (`player`, `preload`, `crossfade`, `gl`, `controller`,
`sync`, `cache`, `mosaic`, `update`, ...); nothing in app code calls `print` or
`debugPrint`.

**Levels.** `error` is a failure (no media titles or paths), `warn` something
unexpected that was handled (a retry, a fallback; no titles or paths either),
`info` lifecycle summaries (a channel loaded and on air with the time it took, a
crossfade done, a sync outcome, an update outcome), `debug` step-by-step detail
(preload attempts, controller create/dispose, GL queue waits, scheduling) and
`trace` very chatty detail. A message is written when its level is at or above
the active one. A message may be a `String Function()` that is only built when
the level is on.

**Defaults and precedence.** A packaged build (it carries a release version,
`PLAYHEADTV_CLIENT_VERSION`) logs `warn` and above — the warnings are the useful
half of a report from a device nobody can attach to (a retry, a fallback, a
stream that had to be reopened); a local build (`0.0.0-dev`, what `flutter run`
gives) logs `debug`. Sources, first valid one wins:

1. the `PLAYHEADTV_LOG_LEVEL` environment variable,
2. the `--dart-define=PLAYHEADTV_LOG_LEVEL=` of the build,
3. the `log_level` key of `config.json`,
4. the build default above.

The packaging scripts pass no log define, so a release starts at `warn` unless
the user's environment or config says otherwise. A build that carries the
device's pairing token (`--dart-define=PLAYHEADTV_DEVICE_TOKEN=`) is the owner's
own device and falls back to `debug` instead of `warn`: it records the full
picture without being a different kind of build. Explicitness still wins — a
`log_level` in the config or a `PLAYHEADTV_LOG_LEVEL` define overrides both. On top of that, Settings
has a "Log level" choice (Error, Warn, Info, Debug) that applies at once and only
until the app restarts: it is never saved, so a forgotten verbose client goes back
to the configured level on its own (`Log.setRuntimeLevel`; `Log.configuredLevel`
is what it returns to).

**Console mirror.** Writing to the platform console is real I/O on the writer's
thread, so it is opt-in and carries only what a live stream is for: `warn` and
`error` lines plus one compact heartbeat every ten seconds (so a healthy session
still shows that the mirror is connected). It turns on with
`--dart-define=PLAYHEADTV_LOG_PEEK=true` or, without rebuilding, by creating a
`console-on` file in the log directory
(`adb shell touch /sdcard/Android/data/<package>/files/logs/console-on`), then
reading it with `adb logcat`. The file keeps every level either way.

**On-screen peek.** A build with
`--dart-define=PLAYHEADTV_LOG_PEEK=true` records every level, mirrors the log to
the platform console and draws its last lines in a band at the bottom of the
player (`_LogPeek` in `lib/main.dart`). That build exists for a device whose log
file cannot be read, so the band would otherwise be stuck on screen; the OSD
carries a "Logs on/off" button (`osd-btn-debug-log`, drawn only by such a build)
that hides and shows it at runtime, and the choice is remembered
(`debug_log_visible`). Hiding the band stops the drawing and its one-second
tail read, never the log itself — the file and the console keep receiving
lines. A build without the define never shows the band and never draws the
button, so a release behaves exactly as before.

**File.** On Android the log goes to the app's external files directory,
`/sdcard/Android/data/<package>/files/logs/`: the support directory is private
and `run-as` needs a debuggable build, so a shipped app's log could never leave
the device, which is exactly why a freeze on the box used to leave nothing
behind. The adb shell reads that directory without root, so one
`adb pull /sdcard/Android/data/<package>/files/logs .` takes the whole history of
a session. Everywhere else `playheadtv.log` goes to the install's state directory, next to `update.log`
and `state.json`: the install root of the tar.gz install (`PLAYHEADTV_ROOT`),
`${XDG_STATE_HOME:-~/.local/state}/playheadtv` for the AppImage and any other
run, `%LOCALAPPDATA%\playheadtv` on Windows (`logDirectory` in
`lib/log/log_location.dart`). With no usable directory the log stays in memory
(the debug overlay still shows it). Lines are queued in memory and written by a
short timer, never on the calling path, so logging cannot block the UI or raster
threads; the queue is bounded and a failing disk switches file logging off
instead of failing on every line. The app rotates at 20 MB and keeps six
rotated files (120 MB at most, days of use), because the report arrives long
after the freeze; the updater CLI keeps its own much smaller budget. The updater
CLI appends to the same file (tag `update`).

**Diagnostics.** `lib/log/diag.dart` answers the questions a television leaves
open, on a clock, without anyone watching:

- **A sample a second** (`debug`, tag `diag`): the engine's snapshot (playing,
  buffering, position, buffered ahead), the media clock against the monotonic
  wall clock, the frame counters of the last second (frames, jank, worst build
  and raster), the process RSS every ten samples, and the context the player
  keeps current (channel, program title and id, whether the guide is open).
- **A freeze watchdog**: a 250 ms timer that notices the gap it could not keep.
  Each line reports the gap on the monotonic clock **and** the advance of the
  wall clock: equal advances mean the isolate was blocked, an advance far beyond
  them means the device was suspended through it, and only the first is a bug in
  the app.
  A gap of 700 ms or more is a `warn` line with the context, flushed to disk
  before the app can die inside the same freeze. A gap of two seconds or more
  also carries the frame window the stall cut short (frames, jank, worst build
  and raster): a busy raster thread and a block in Dart look the same in the
  timeline and have different fixes.
- **Drift**: position advance against wall advance, per one-second window. A
  window that spans a pause, a seek or more than five seconds is dropped instead
  of counted. Three consecutive windows above 200 ms are a `warn` line, because
  that is the offset a viewer hears as audio ahead of or behind the picture.
- **The behaviour trail**: every line that is written is also kept in a bounded
  ring (300 lines). An `error` line carries the newest twelve as `[trail]` lines,
  so the path that led to the failure travels with the failure instead of
  costing a round of guessing.
- **A session marker** (`session.json`, renewed every ten seconds, removed on a
  clean stop): the next start reads it. A marker left saying `foreground` means
  the previous run died while the viewer was watching it — a kill, an ANR, a
  power cut — and the line it produces carries when it was last alive and what it
  was playing. A marker saying `background` is routine on Android and logs at
  `info`.

  The renewal is **asynchronous**. The marker lives next to the log, which on
  Android is the external store (`/sdcard/Android/data/...`, FUSE); a
  synchronous write plus rename there measured about 900 ms on a television
  box, once every ten seconds, on the UI isolate — the diagnostics were causing
  the picture to stop while the sound went on, and then reporting that freeze as
  the app's. A renewal still in flight when the next one is due is dropped
  instead of queued (the file is rewritten from live state anyway), a write
  slower than 200 ms logs itself, and a renewal that lands after `stop` deletes
  its temporary file instead of resurrecting a marker the next start would read
  as a kill. The two places that cannot wait — starting up and going to the
  background — still write synchronously.

The cost is bounded and does not grow with the length of a session: one timer a
second that reads six numbers and builds a line only when the level accepts it,
one 250 ms timer that compares two clocks, one ten-second file renewal that does
not block the isolate, and one frame-timing callback that adds integers. No per-frame work and no allocation on the frame path; every
message is a closure, so a level that drops it never builds the text.

**Redaction.** The logger redacts, not the call sites: the Jellyfin API key and
device token the app holds (also URL-encoded), URL parameters named like `ApiKey`,
`api_key`, `token`, `access_token`, `X-Emby-Token` and `password`, and
`Authorization` header values are replaced by `<redacted>` before a line is stored
or shown. This is a safety net; a message should still not carry a secret. Long
messages are cut at 4000 characters.

**Privacy.** Call sites still put no media titles into `error` and `warn`
messages; the diagnostics add them on purpose, because "it froze on this one" is
what makes a report reproducible. They appear in the sampled context (channel,
program title and id) and in the behaviour trail, which means an `error` line can
carry them through its twelve `[trail]` lines. Paths, ids of the media server and
exception text from the platform can include a server address. The log file is
never sent anywhere: a user shares it voluntarily, after reading it, and the
bundle header says so.

**Sharing.** Settings -> Diagnostics shows the log path and the active level and
has "Create log bundle", which concatenates the rotated files (oldest first) into
`playheadtv-log-bundle.txt` in the same directory and confirms with a toast; it
is operable with the six buttons. The debug overlay (`D`) shows the active level and
the last ten lines (from the logger's in-memory tail, on the overlay's own refresh,
never a rebuild of the player page). The bug report issue template asks for that
bundle. In Diagnostics the Log level row is focusable (the page opens on it; "Log
file" is informational) and Select cycles the level exactly like Settings -> Log
level: until the app restarts, never saved. The debug overlay stays read-only.

**Focus conventions for pages.** A widget that only catches Back from a
focused row (a page-level `Focus(onKeyEvent: ...)` or `KeyboardListener`) must be
non-focusable (`canRequestFocus: false, skipTraversal: true`). A focusable one
covers the whole page, so Down on the last row lands on it (no row highlighted,
Up/Down/Select dead, only Back works). Key events still bubble through it from the
focused row. The page then needs an `autofocus` row of its own. Down on the last
row and Up on the first keep focus on that row (Up on the first may reach the
AppBar controls).

**Backend.** The Go backend uses the same level names through
`PLAYHEADTV_LOG_LEVEL` (`internal/logging`). Unset, nothing changes: messages
go through the standard logger exactly as before. Set, they are filtered by level
and written by a structured text handler on stderr.

## Client window (full screen)

The client opens in full screen by default on desktop, so a TV or console-style
setup needs no one to maximize it and a remote has no way to.

- **Seam.** `AppWindow` (`client/lib/services/app_window.dart`) is the platform
  port, `FullScreenController` the policy over it: edge-triggered (a repeated
  request for the state already applied does nothing) and never throwing, so a
  window the platform will not resize cannot stop the app. The native
  implementation (`NativeAppWindow`, one method channel) lives in
  `client/lib/platform/io/io_services.dart` and is returned by
  `Platforms.current.appWindow`. Pages never touch the window; tests replace the
  interface (`appWindowOverride`) with a fake.
- **Implementation.** One method channel, `playheadtv/window`, with one method,
  `setFullScreen(bool)`. The Linux runner (`linux/runner/my_application.cc`) serves
  it with `gtk_window_fullscreen`/`gtk_window_unfullscreen`; the channel is
  registered before the view starts the engine, so it exists when Dart's `main()`
  runs. No Flutter plugin and no extra Dart package were added: a window-management
  package would bring a plugin per platform (and its own window handling) for what
  is a single boolean. A Windows runner has to serve the same channel
 ; there is no `windows/`
  runner yet. Android and Android TV are always full screen: `supportsFullScreen`
  is false, the controller does nothing and Settings hides the row.
- **Startup.** `main()` applies the setting before `runApp`. The runner shows its
  window on the first Flutter frame, and a GTK window asked for full screen before
  it is mapped appears already full screen, so there is no visible resize.
- **Setting.** `SettingsService.startFullScreen`, saved by the Settings row
  "Start in full screen" (Select flips it, six buttons) and applied at once. With
  nothing saved, the installation's default decides: `PLAYHEADTV_FULLSCREEN`, else
  `start_fullscreen` in the config file, else on. A saved choice always wins over
  that default. The toggle is not widget state of the player page.

### Exit flow

There is no window chrome to rely on (a TV, a remote, a launcher that starts the
client and takes the screen back when it ends), so leaving is part of the app.

- **Flow.** `Back` (`InputAction.back`, Esc by default) on the mosaic opens a
  confirmation, "Exit Playhead TV?", with **Cancel** focused. `Back` again or
  Cancel closes it; Select on **Exit** leaves. The dialog is its own focus scope
  and needs only Up/Down/Left/Right/Select/Back. The player's `Back` chain is
  unchanged (close the EPG, hide an armed OSD, then the mosaic): exiting is always
  one more `Back` from the mosaic, never from the player. The mosaic's
  no-channels error screen handles `Back` the same way, so it is never a dead end.
- **Seam.** `AppExit` (`client/lib/services/app_exit.dart`) is the platform
  port; the native implementation (`ProcessAppExit`, in
  `client/lib/platform/io/io_services.dart`, returned by
  `Platforms.current.appExit`) does `exit(0)` on the desktop targets and
  `SystemNavigator.pop()` on Android (on Android TV the platform's own `Back`
  handling must be respected; whether the dialog stays there is open until that
  build exists). `AppExitController` is the policy:
  it runs the teardown steps in order, each bounded by a timeout and never allowed
  to stop the exit, then calls `terminate()`, once. Pages never call `exit()`;
  tests replace the interface (`appExitOverride`) so a suite never kills its own
  process.
- **Teardown order.** The mosaic's preview controller (taken out of the tree, then
  disposed through `serializeGlOp`), the display wake lock (`releaseScreenAwake`),
  then the syncer and the cache (`OfflineRuntime.reset`), then terminate. The
  player page is not alive at that point: its own dispose already released its
  controllers and the lock.
- **Not done.** No dedicated "quit" `InputAction` (an optional accelerator) and no
  "don't ask again" option.

### Mosaic geometry, navigation and UI scale

- **Frame.** `computeMosaicLayout` (`lib/mosaic_layout.dart`) sizes the 4x4 frame
  of 16:9 cells from the LayoutBuilder constraints: it fills the height minus a
  small safe margin (2% per side by default, `mosaic_safe_margin_percent` in the
  config file), centred, and falls back to fitting the width when the window is
  too narrow. Only layout boxes change on a resize; the preview controller and its
  texture are not recreated.
- **Navigation.** `mosaicNavigate` (`lib/mosaic_nav.dart`) is a pure function over
  the grid: each arrow goes to the nearest occupied tile that way (gap along the
  axis, then offset across it), the featured 2x2 block being one target. With
  nothing that way, a frame tile still enters the block when the block's centre
  lies that way, else the focus stays. The opposite arrow of the last move
  returns to its origin. The raw arrows stay outside `InputAction`.
- **UI scale.** `UiScale` (`lib/ui/ui_scale.dart`), provided once above the
  Navigator, is the shortest window side over 1080 (clamped 0.6 to 3). A Settings
  choice ("Interface size") **multiplies** that factor — 85/100/115/130% — and
  never replaces it: the same choice then reads the same on a 4K television, on a
  1080p desktop window and on a phone. It used to be an absolute factor, which is
  exactly how it went wrong: a 150% chosen on a 4K set drew everything at 150% of
  a 1080p layout on a 1080p desktop, where the automatic factor is 1.0. The old
  key (`ui_scale_override`) is deleted at startup (`SettingsService.create`), so
  an upgraded install starts from Automatic instead of carrying the wrong
  number. Sizes are written as pixels at 1080p and read with `context.ui(px)`;
  stock Material pages and dialogs use `UiScaled`. Applied to every client
  screen: the mosaic, the OSD, the EPG overlay (rows, channel column, header and
  details panel, including the preview slot, which is measured rather than
  recomputed — see "Guide display"), the track picker, the update banner and
  changelog, Settings, Remap controls, Offline cache and the dialogs.
  A choice is capped by what fits the window (`maxFitUiScale`: the OSD needs
  `uiScaleFitHeight`/`uiScaleFitWidth` design pixels), so a large choice on a
  small window cannot overflow it; the automatic factor needs no cap.
- **The window opens at most of the screen it is on**, not at a fixed size
  (`linux/runner/my_application.cc`: 85% of the monitor's work area, clamped to
  1280x720 - 2560x1440, centred). A fixed 1280x720 window on a 4K set is a
  postage stamp, and on a 1080p desktop it left the layout at a size nobody
  chose. The UI scale derives from the window, so this is the other half of the
  same rule: the layout reads the same on any display, at that display's size.

### First-run screens on a phone

The eight phone slices (docs/PHONE_UI_PLAN.md) covered the home, the player, the
OSD, the guide, the overlays and the mosaics — every screen a *configured*
install reaches. A real phone found the gap on the way in: an install that has
not paired yet lands on `ServerUrlPage`, `PairingPage` or `SetupPage`, and those
three still drew a desktop form. Measured on a 393 dp phone, at the phone scale
the app had already chosen: the primary action ("Continue") was 65x35 dp, sized
by its own label, below the 48 dp a thumb needs; and `SetupPage`'s two buttons
in a `Row` were 135 px wider than the screen.

What they use now, and why it is not an `if (isPhone)` in each page:

- `FirstRunMetrics` (`lib/ui/first_run_metrics.dart`) says what a family needs:
  `tv` (intrinsic-width actions, no floor — a no-op, so the television layout is
  byte-identical) and `phone` (full-width actions, a 48 dp finger floor).
  `FirstRunAction` (`lib/widgets/first_run_action.dart`) is the phone half.
- The pages branch on that object for *layout* only; every size still comes from
  `context.ui(...)` through `UiScale`, and every text still scales.
- All three bodies are `FocusReveal` -> `SingleChildScrollView` -> `Column`, not
  `ListView`: same rule as the Settings pages (a row the viewport drops is a row
  the focus cannot come back to), and it is what makes the last action reachable
  in landscape with the keyboard up.
- `test/phone_first_run_test.dart` holds the contract: at 360x780 and 780x360
  nothing overflows, every control is at least a finger tall, every control can be
  scrolled into the window, and every action is at least 60% of the content width
  — plus one case asserting the *television* still gets intrinsic-width buttons on
  a single line, so the phone branch cannot quietly move it.

## Client form factors

Design plan for the phone UI: `PHONE_UI_PLAN.md`. What exists today is only the
seam, deliberately with no visual change.

- **Three layout families, one codebase.** `ClientFormFactor`
  (`lib/ui/form_factor.dart`) is `tv`, `phone` or `desktopWeb`. `resolveFormFactor`
  takes the window size, whether the platform reports a television (the
  `playheadtv/device` channel's `tv` flag, already asked once at boot for
  pairing), whether the platform is a handheld/mobile platform at all (Android,
  iOS, or the browser — a web page has only its viewport) and whether it is a
  browser (`isWeb`). A television is always `tv`. A native non-mobile platform is
  always `tv`, whatever the window size, which keeps every desktop golden and
  suite on the 10-foot layout. A browser's shortest side under 500 dp gets
  `phone`; a browser at 500 dp or wider gets `desktopWeb` (the variant E visual
  system adapted to a wide viewport; see "Desktop web layout (variant E)").
  Native mobile keeps `phone` below 500 dp and `tv` above it.
- **The television flag has two sources, and the size guard is only a
  fallback.** `MainActivity` answers `tv` from `UiModeManager.currentModeType`
  **or** the package features the store itself uses (`FEATURE_LEANBACK`,
  `FEATURE_TELEVISION`). Size alone cannot decide: measured on the lab's Android
  TV emulator, the screen is 1920x1080 at density 320, i.e. **960x540 dp** logical,
  and the image declares `android.hardware.touchscreen`, so both a "small screen"
  and a "has a touchscreen" test point at a handheld. A first cut that trusted
  the flag without a second source classified the lab TV as a phone, which
  `osd_test` caught by asking for the OSD's transport row. `phoneMaxShortestSide`
  is therefore 500 dp — above every phone (at most 430 dp) and below a 1080p box
  at 320 dpi — and the boot probe's timeout is 2 s, not 250 ms, because a timeout
  falls back to `tv` and a phone that times out gets a layout it cannot use. A
  720p box at 320 dpi is 640x360 dp and cannot be told from a phone by size at
  all: the flag has to answer, which is why it has two sources.
- **Resolved once, at boot, before the first page builds**, by
  `_InitialRouteResolverState` (one bounded platform-channel call, 250 ms cap,
  falling back to `tv`). A form factor is never re-derived from a resize: a
  resized desktop window must not change the app's personality, and a flip after
  the player page is up would rebuild the tree around a live video surface (the
  GL-texture gotcha). Rotation is safe by construction — it changes width and
  height, never the shortest side, so the answer does not move.
  `android:configChanges` already lists `orientation|screenSize`, so the Activity
  is not recreated and the channel keeps playing.
- **Provided above the UI scale**, because the scale depends on it:
  `ClientFormFactorHost` sits above `UiScaleHost` in `MaterialApp.builder`, both
  passing the Navigator through as `child:`, so a page below never rebuilds when
  either value changes.
- **Per-screen metrics instead of per-page branching.** The channel OSD reads
  `OsdMetrics` (`lib/ui/osd_metrics.dart`): 57 design units per family, with
  `OsdMetrics.tv` equal to the literals the widget used before the phone existed
  — the `osd_*.png` goldens match byte for byte, which is what makes the
  television claim falsifiable. The phone drops the transport row (five buttons
  disabled in every build) and the recent-channel strip, and applies
  `context.uiTouch(px, min: m.minTapTarget)` — floor 0 on a television, so no
  television pixel moves, and 48 dp on a phone. Measured on the phone metrics: the
  panel takes 18.5% of the height in portrait (360x780) and 40.2% in landscape
  (780x360), the smallest glyph drawn is 12.9 dp (the television's 11 px chip
  resolved to 6.6 dp at the old 0.6 scale), and every control is a 48 dp box.
  Tests: `client/test/phone_layout_golden_test.dart` (goldens in
  `client/test/goldens/phone_*.png`, deliberately a separate file from the
  frozen television ones).
- **The lab knows which layout a suite asserts.** `run_android_suites.sh` had
  one suite list plus `DESKTOP_ONLY`; it now has three sets, because a suite that
  asserts the ten-foot layout fails on a phone *for the reason it exists* and
  would read as a regression: `DESKTOP_ONLY` (needs the backend on the same
  machine), `TV_ONLY` (`mosaic_nav_scale_test`, `epg_layout_test`,
  `settings_navigation_visual_test`) and `PHONE_ONLY` (`phone_touch_test`,
  `phone_layout_test`). A general sweep skips the sets that do not match the
  profile; naming one by hand with the wrong profile is an error, not a
  four-minute run that ends in a red nobody should act on. `run_gui_suites.sh`
  keeps the matching `ANDROID_ONLY` for the desktop container.
  `tool/suite_map.tsv` gained the new files, so `--changed` reaches the phone
  suites from a change to `client/lib/ui/*`, `player_gestures.dart`,
  `system_bars.dart`, `dimmer_level_dialog.dart` or the mosaic.
- **An overlay a finger can open must be an overlay a finger can leave.** Four
  were reachable by tap and operable only by key, which is the one outcome the
  phone work must never ship, and all four are fixed the same way: the tap calls
  the method the key calls, never a second meaning.
  `TrackSelectorOverlay` picks an option on tap and closes on a tap outside the
  panel (the same `onSelect`/`onClose` Select and Back give); its rows are
  floored at a touch target through `context.uiTouch(px, min: minTapTarget)`, so
  the television's rows keep the height its frozen golden records.
  `DimmerLevelDialog` gained `-`/`+` beside the value plus Cancel/Save, inside
  `ExcludeFocus`: the dialog's own `Focus` owns every key, and a button that
  could take the focus would swallow Select. Its content is scrollable and the
  steps sit beside the value, because a 360 dp-tall window overflowed by 99 px
  with a second button row. `UpdateOverlay`'s banner and changelog are wrapped in
  plain `GestureDetector`s — no `FocusNode`, so "never takes focus" still holds —
  and the hint text now says "Tap or Select". The guide's cells got their `onTap`
  with `GuideMetrics`.
- **The mosaic becomes a column on a phone, and the two decisions behind it
  are pure modules.** `buildMosaicTiles` (`lib/mosaic_tiles.dart`) picks the
  tiles and their order for a `MosaicLayoutMode`: `ring` is the television's
  frame, capped at its twelve cells with a random fill of the empty ones;
  `list` is the phone's column, which holds **every** channel because a column
  has no cells to run out of, keeps the "most recently watched first" order (it
  means something there) and then falls back to channel number, which is how a
  viewer finds one. `mosaicMove` (`lib/mosaic_nav.dart`) is the arrow: the same
  two-dimensional walk in ring mode, one row at a time in list mode, where Left
  and Right mean nothing. `MosaicPage.build` picks a view and nothing else
  branches. The phone's `PhoneMosaicView`
  (`lib/widgets/phone_mosaic_view.dart`) draws the featured channel as a 16:9
  card capped at 40 % of the height — a landscape phone is 360 dp tall and a
  full-width card would be 438 — with "on now" from the cache under each name.
  Every row is built eagerly so every row can hold focus, and a move scrolls the
  focused row into view (`Scrollable.ensureVisible`) instead of hoping traversal
  does; a tap is the same outcome as Select on that row. The preview rules do not
  change at all: still one decorative `VideoPlayback`, still
  `mosaicPluginPreviewDwell` before a plugin resolve, still torn down on
  `hidden`/`paused`, still never holding the wake lock.
- **Touch is a layer, not a mode.** `PlayerGestureLayer`
  (`lib/widgets/player_gestures.dart`) is one `Positioned.fill` child of the
  player's Stack: above the video and the watermark, below the OSD, the spinner,
  the error banner and the guide, so every one of those keeps the taps it
  already had (a widget test pins that ordering). A tap toggles the OSD — it
  skips the "armed" state, which exists only to disambiguate Select from the
  arrows on a remote; a horizontal fling switches channel (left is next, the
  picture follows the finger) and only counts above `gestureFlingVelocity`
  (300 px/s), so a slip is not a channel change; a swipe up opens the guide; a
  swipe down does nothing, because a linear channel has nothing coherent to do
  with it. It is disabled while the guide or a track picker is open. Every
  callback calls the same page method the key path calls, which is what keeps
  touch additive for a television with a mouse rather than a second meaning.
  Rejected in the plan, for the record: double-tap to seek (a linear channel has
  no seek, and it collides with tap-to-show-OSD), edge swipes (Android reserves
  them), pull-to-refresh (only the syncer writes the cache).
- **The guide gets the same seam, with numbers that are not cosmetic.**
  `GuideMetrics` (`lib/ui/guide_metrics.dart`) carries the visible span, the
  channel column, the row height and the header height; `GuideMetrics.tv` is
  exactly what the overlay used as module constants, so the television baselines
  do not move. The grid is proportional, and that is what the phone broke: 220
  design px of channel column and a 3 h span put a half-hour program at **24 dp**
  on a 360 dp-wide screen — narrower than a touch target and too narrow for a
  title. `GuideMetrics.phone` is a 90 min span and a 72 px column, which brings
  the same cell to ~90 dp in portrait and ~230 dp in landscape, and drops the
  channel name (`number [logo]` only) because 72 px cannot hold both. The row
  height stays 84: a list of channels is no more compact on a phone.
- **Two touch paths in the guide.** A tap on a program focuses it and tunes when
  its displayed span covers now — the outcome Select on the focused cell has, so
  a drag never tunes by accident (a drag does not fire a tap). A horizontal drag
  on the grid moves the time axis one pixel per pixel, without animation while
  the finger is down, bounded like the arrows; it is a
  `HitTestBehavior.translucent` detector around the grid, so it catches a drag
  started on empty row space while the cells keep their own taps and the
  vertical `ListView` keeps vertical drags. Deliberately **not** in this slice:
  pinch to change the span (a new affordance, and a scale recognizer would fight
  the vertical list for the arena — it needs its own design), a Close button (the
  system Back gesture already closes the guide and is in the six-button set), and
  flipping `EpgThumbnailSetting`'s default per form factor (it stays a Settings
  row the viewer controls).
- **The player is immersive; the surfaces inside it read `viewPadding`.**
  `SystemBarsController` (`lib/services/system_bars.dart`) hides the bars with
  `immersiveSticky` while the player page is on screen and gives them back with
  `edgeToEdge` when it leaves — from `initState`, `didChangeAppLifecycleState`
  and `dispose`, never from `build`, and edge-triggered so a rebuild cannot
  churn the window. It has the same shape as `ScreenAwakeController` (a tiny
  platform interface, a tested policy, a `@visibleForTesting` override) and is a
  no-op off a mobile platform. Because the bars are hidden, `padding` reads
  zero on the player: the OSD panel, the OSD clock, the always-on clock and the
  guide's body read `MediaQuery.viewPaddingOf` instead, which still reports a
  cutout and a gesture handle. `android:windowLayoutInDisplayCutoutMode =
  shortEdges` lets the window use the notch area — a 16:9 picture letterboxes
  inside it anyway. Every inset is zero on a television and on the desktop, so
  the frozen goldens do not move; `phone_layout_golden_test.dart` pins a cutout
  case with a fake `viewPadding` instead. The mosaic is the one full-bleed
  screen with no AppBar, so it wraps its body in `SafeArea`.
- **Scale per family.** `autoUiScale` uses a 420 dp reference and a 0.85-1.3
  range for a phone (stock Material sizes; the 1080p reference would put every
  phone on the 0.6 floor and shrink body text to ~9.6 sp). `maxFitUiScale` uses
  the phone panel's own budget (`uiScaleFitHeightPhone`/`uiScaleFitWidthPhone`)
  — with the television budget, a plain 100% choice on a 360 dp screen was capped
  *below* the automatic factor, so the cap made it worse instead of preventing an
  overflow. `context.uiTouch(px)` applies Material's 48 dp minimum after the
  multiplication, for anything a finger must hit; a television measures nothing,
  so it keeps the plain `ui(px)`.
- **Not built yet, per the plan:** the per-screen metrics objects (`OsdMetrics`,
  `GuideMetrics`), the phone mosaic list view, the touch gesture layer, system
  bars and safe areas, and touch handlers on the overlays that only answer to a
  key today (the track picker, the dimmer level dialog, the update banner and the
  guide cells).

## Phone layout (variant E)

The variant E redesign is scoped to the handheld form factor
(`context.isPhone`, `isPhoneUi` in `lib/ui/phone_theme.dart`): it runs on the
browser and on native mobile builds. The television and desktop layouts, their
goldens and the old phone mosaic remain untouched; native phones boot straight
into the tabbed player instead of the mosaic. On the phone:

- **Theme.** The `MaterialApp` builder wraps the body in `buildPhoneTheme()`
  only for `isPhoneUi`: ink `#03080f` background, surface `#0a1421`, line
  `#1c2b3d`, text `#eef1f3`, muted `#90a4b8`, ice accent `#9fd0e6`, primary
  `#d9e8ef`, danger `#ff5b52`, Geist type (`assets/fonts/GeistVariable.ttf`,
  OFL) and the CRT ring backdrop (`PhoneBackdrop`). Settings subpages, dialogs
  and the track picker inherit it. The logo mark is `assets/phone/brand-mark.png`.
- **Shell and tabs.** `PhoneShellLayer` (`lib/phone/phone_shell.dart`) sits in
  the player Stack behind the video layer. A `ValueNotifier<int> _phoneTab` in
  `_ChannelPlayerPageState` drives TV -> Guide -> Channels -> Settings without
  rebuilding the player page or the video surface. `_setPhoneTab` quiets the
  OSD and banner on leaving TV; Back on a non-TV tab returns to TV. A fresh
  phone boot (web or native) goes straight to `ChannelPlayerPage` instead of
  the old mosaic. The top bar badge reads `WEB` on the browser and `APP` on
  native mobile. Back on the TV tab opens the exit confirmation on native
  instead of navigating to the legacy mosaic; the browser has no exit action,
  so Back does nothing there. `_tuneFromPhoneList` jumps to TV and tunes the
  picked channel at once.
- **Geometry.** `PhoneGeometry` (`lib/ui/phone_layout.dart`) is pure: a centred
  column capped at 480 dp, safe-area offsets, top bar / tab bar heights, the
  16:9 `videoRect`, the transport bar row under it, and a landscape height cap
  that shrinks the column so the transport, action row and tabs always fit a
  360 dp-tall phone. The television path never builds it.
- **TV tab.** The home tab draws the top bar (brand, clock pill, Settings
  button), leaves a placeholder for the video layer, draws the action row
  (Guide primary, Channels, CC, Audio, Dimmer with long-press level), the
  tuned channel's on-air agenda card (time, title, meta, NOW tag and progress
  bar) and a horizontal channel strip whose cards start at the tuned channel.
  The video layer itself is `Positioned.fromRect` in `videoRect`, clipped to
  14 dp, with `PlayerGestureLayer` inside it (tap toggles the quiet OSD,
  horizontal fling changes channel, swipe up opens Guide) and `PhoneVideoOsd`
  (Live pill, frame-based quality pill such as `HD · 1080p`, channel badge and
  name, Controls hint when hidden, and the off-live status replacing LIVE).
  Under the picture `PhoneTransportBar` provides previous/next program, 10 s
  rewind/fast-forward, play/pause and Go live while off-live. The existing
  full-screen gesture layer, OSD
  and always-on clock are skipped for phone-web; the spinner is centred in the
  video rect. While another tab or the open guide covers the picture the video
  surface stays mounted in `videoRect` at opacity zero with pointers ignored
  (the gesture layer and quiet OSD are omitted): removing the widget from the
  tree detached the browser `<video>` element and froze `currentTime` in the
  Guide/Settings tabs (measured 2026-12-27), while the mounted hidden surface
  kept advancing 2.59 s in 2.5 s with the Guide open. The full-width channel
  banner is skipped on phone; `_armPendingSwitch` shows the quiet OSD for the
  target instead, and the web background/PiP policy still applies. On the web
  the TV tab also shows the **Continue watching in the app** CTA (hidden on
  native, where the viewer is already in the app): it calls
  `openWatchAppLink` with the current channel id and backend URL, navigating to
  `playheadtv://watch?channel=<id>&server=<url>` (or an Android
  `intent://watch...#Intent;scheme=playheadtv;package=...;end`). Android's
  `playheadtv/links` channel delivers the URI; `AppLinks` parses it and the
  player either uses it as the boot channel or tunes it live. A warm link
  navigates back to the player first. The television/desktop platforms never
  receive the CTA.
- **Guide and Channels.** `lib/phone/phone_schedule.dart` reads the same
  offline `ScheduleCache` and `buildGuideCells` attribution as the television
  guide, returning current/next rows with progress and metadata. The Guide tab
  lists all channels (number, current programme, channel name and next
  programme at its time, progress, end time) plus a Timeline chip that opens
  the existing `EpgOverlay`; the Channels tab is the touch-first full list with
  the tuned channel marked `ON AIR`. Both subscribe to the cache change stream
  and refresh on a 30 s timer, so a sync that arrives after boot fills the rows.
- **Settings tab.** `PhoneSettingsTab` draws grouped Connection, Player and
  Device cards on the admin palette; each row pushes the existing Settings
  subpage (Playback, Picture & overlays, Sound, System and the rest), which
  keeps every `settings-*` key and behavior from `SettingsRoot`. The bottom
  bar remains visible on the root.
- **Pull to refresh.** The web shell keeps `overflow: hidden` and
  `overscroll-behavior: none` on the document so the app fills the viewport and
  no browser bounce appears; Flutter also consumes the touch gesture, so the
  browser's own pull-to-refresh never fires. The phone tabs therefore expose an
  in-app gesture: `PhoneShellLayer` wraps the tab body in a `RefreshIndicator`
  (`Key('phone-refresh')`) and every tab's vertical list uses
  `AlwaysScrollableScrollPhysics`. Releasing a downward pull on a list calls
  `_refreshPhoneData` in `main.dart`, which runs `ScheduleSyncer.syncNow()` and
  `OfflineRuntime.refreshAvailability()` and logs the outcome; the cache change
  stream repaints the tabs, and the stream/video element is never reloaded or
  remounted. `test/phone_web_shell_test.dart` drags the Guide list and asserts
  the callback runs once.
- **Tests.** `test/phone_web_layout_test.dart` pins the geometry, quality label
  and that the form factor alone selects the phone UI; `test/phone_web_schedule_test.dart`
  pins the cache rows; `test/phone_web_shell_test.dart` pins the shell tabs,
  agenda/strip order, channel tuning callbacks, the app CTA (hidden when not
  supplied, thumb-sized when shown), Timeline/action hooks, settings navigation,
  pull to refresh, touch targets and landscape/360 dp overflow;
  `test/app_links_test.dart` pins watch-link parsing and the Android intent.
  The preview used to review the variant ran against the production backend
  through a same-origin local proxy; production validation uses the normal web
  bundle probe.

## Desktop web layout (variant E)

The variant E visual system is also the desktop web client, adapted to a wide
browser rather than copied from the phone. It runs only for
`context.isDesktopWeb` (`ClientFormFactor.desktopWeb`: browser viewport with a
shortest side of 500 dp or more). Native television/desktop keeps the 10-foot
layout and the phone keeps its tabbed layout; neither changes.

- **App shell, not phone tabs.** `DesktopWebShellLayer`
  (`lib/desktop_web/desktop_web_shell.dart`) draws three regions over the admin
  backdrop (`DesktopBackdrop`): a persistent left nav rail (brand + WEB, Watch,
  Guide, Channels, Settings, and a Now Playing card while away from Watch), a
  top bar (section title, current channel/programme subtitle, Close guide while
  in Guide, Open in app, clock pill), and the section body. Sections are a
  `ValueNotifier<DesktopWebSection>` in `_ChannelPlayerPageState`, kept in
  lockstep with `_epgOpenNotifier`; switching sections never calls `setState` on
  the player page.
- **Watch.** A 16:9 video card with a 1 px line border and 16 px radius, a quiet
  OSD (live/off-live and quality pills, channel badge, logo and name, and
  programme title on a bottom gradient), a persistent transport bar (previous,
  rewind 10 s, play/pause primary, fast-forward 10 s, next, mute/unmute and a
  volume slider, and Go live with the off-live status), an action row
  (Subtitles, Audio, Dimmer, Level) and, at 1200 px and wider, a right context
  rail with the channel agenda and the full channel list. The rail's agenda card
  stays fixed at the top (scrolling internally only on very short viewports) and
  the channel list fills and scrolls inside the remaining height; the active
  channel is centered on first layout, on active-channel changes and when the
  list viewport changes, while periodic cache/ticker rebuilds keep the viewer's
  scroll position. Below 1200 px the rail collapses and a horizontal channel
  strip (starting on the tuned channel) sits under the actions. The quiet OSD
  reveals on channel change, tap or pointer hover and auto-hides; the legacy
  `ChannelOsd`, `ChannelBanner`, full-screen `PlayerGestureLayer` and
  `ClockOverlay` are not drawn on desktop web. Off-live keeps the quiet OSD and
  the Go live button visible through the same timeshift notifiers as the phone.
  The volume and mute state is a `UserVolumeState` notifier persisted as
  `user_volume`/`user_muted`; the player leaves the loudness/crossfade gain
  untouched and engines compose it with the viewer level through the optional
  `UserVolumePlayback` seam (`WebVideoPlayback` sets the element volume/muted;
  fvp/mdk/Media3/paired implementations are ready for native controls).
- **Guide, Channels, Settings.** Guide mounts the existing `EpgOverlay` at the
  body rect next to the nav/top bar. `GuidePalette` (`lib/ui/guide_palette.dart`)
  replaces the hard-coded TV colours with admin tokens for desktop web while
  `GuidePalette.tv` reproduces every legacy literal exactly; `GuideMetrics.desktopWeb`
  uses a 236 px channel column, 76 px rows, 3 h span and a 168 px preview slot.
  Focus/scroll/clock notifiers, title deferral, preview measurement and pointer
  behaviour are unchanged. Channels is a wide list with now/next, progress and
  ON AIR state; clicking tunes and returns to Watch. Settings is a grouped card
  root with the existing `settings-*` keys; `SettingsScaffold` renders a
  desktop-web header and centered card column for the subpages (Playback,
  Picture & overlays, Sound, System), while bespoke pages inherit the
  desktop-web theme (`buildDesktopWebTheme` in `lib/ui/desktop_web_theme.dart`:
  Geist, ink/ice tokens, card ListTiles, inputs, dialogs, buttons).
- **Geometry and breakpoints.** `DesktopWebGeometry`
  (`lib/ui/desktop_web_layout.dart`) is pure and recomputed from the window on
  resize (the form factor itself never changes). Effective width is
  `logicalWidth / uiScale`: expanded nav 220 px at 1440+, icon-only nav 72 px
  at 900-1439, 64 px at 640-899, 56 px below 640;
  right rail 360 px at 1680+, 304 px at 1200-1679; below 1200 px no rail and a
  100 px channel strip when height permits. Video width/height stay 16:9, are
  centered in the stage when height-limited (ultrawide), and never overlap the
  transport/actions. The desktop-web automatic UI scale is 1.0 (CSS pixels);
  Interface size still multiplies it inside 0.85-1.3.
- **Boot, video mount and Back.** A desktop-web boot goes straight to
  `ChannelPlayerPage` (no mosaic ring); Back on Watch is a no-op and never pushes
  `MosaicPage`. The video surface stays the first child of the page Stack and is
  positioned by `desktopWebVideoPlacement` (Watch at `videoRect`; Guide with a
  thumbnail at the preview slot shifted by `guideRect.topLeft`; otherwise hidden
  at `videoRect` with opacity 0 and pointers ignored). It is never unmounted
  when changing sections, so the browser `<video>` keeps playing across
  Guide/Channels/Settings (measured: one video element, `currentTime` advanced
  2.02 s in 2 s while Settings was open). The loading spinner, unplayable notice
  and watermark are drawn inside the video card on desktop web.
- **Keyboard and pointer.** Tab/Enter/Space work as normal browser controls with
  a 2 px ice focus ring. Global playback bindings (arrows switch channel, digits
  jump, remappable accelerators) act only while the video/page node owns focus;
  clicking the picture returns focus there. Enter on the page opens Guide;
  Escape closes the track picker, leaves Guide or another section back to Watch,
  and is a no-op on Watch. Hover raises cards/rows to surface2 + lineStrong.
- **Tests.** `test/desktop_web_layout_test.dart` pins breakpoints, 16:9 and
  placement; `test/desktop_web_shell_test.dart` pins nav, transport, Go live,
  actions, agenda, strip ordering, Channels tuning, Settings navigation and no
  overflow at 1440x900, 1280x720, 1024x768, 800x600, 500x800 and 1440x500;
  `test/desktop_web_theme_test.dart` pins tokens/theme/contrast;
  `test/guide_palette_test.dart` and `guide_metrics_test.dart` pin the EPG
  palette/metrics seam. Existing phone and TV golden suites stay unchanged.

## Guide performance and start-up

Measured on an Android TV box (a low-end quad-core), where the frame budget is
tight: the guide took a single 115-170 ms frame to open and its Left/Right moves
dropped about 30% of frames, almost all of it widget *build* time (raster stayed at
11-18 ms). The cause was structural: the focus (`row`, `col`), the horizontal scroll
and the clock lived in `EpgOverlayState` and every change was a `setState`, which
rebuilt every visible row and every cell.

- **Focus, scroll and clock are notifiers, not state** (`lib/widgets/epg_overlay.dart`).
  The focus is one `ValueNotifier<(row, col)>`; a `_FocusSelector` rebuilds only the
  cells and rows whose look changes (the one that lost focus and the one that gained
  it). The horizontal scroll is an `AnimationController`; each row's cells sit on one
  layer that only gets a `Transform.translate`, so the scroll repaints the header and
  moves that layer and rebuilds no cell. The clock is a notifier read by the progress
  bars, the "now" marker, the header and the details panel; the grid itself is rebuilt
  only when a program starts or ends (`_nextBoundary`).
- **`setState` on the overlay is now rare**: a cache refresh, a window extension and a
  program going live. Never for a key press.
- **A held arrow keeps moving the focus** along the grid, one cell or row at a time
  (`_epgHoldRepeat` in `lib/main.dart`): key repeats are applied at most once per
  `epgHoldRepeatInterval` and the rest are dropped, so the pace is steady and nothing
  queues up after the key is released. It applies to the four arrows only; Select, Back and
  every other screen still ignore repeats.
- **Cells are drawn without a clip layer.** `Clip.antiAlias` costs an off-screen layer per
  cell on every repaint; the cells use `Clip.none` (the content sits inside the border).
  On the TV box this took the raster p95 from 14-19 ms to about 13 ms. Opening the guide
  still has one slow frame (build of the visible rows); building the rows in stages was
  tried and made the first frames worse (more, longer frames), so it was dropped.
- **Cell titles fill in after the first frame.** Laying out the ~100 titles was about half of
  the slow frame that opens the guide (measured by blanking them: worst frame ~130 ms to ~78 ms;
  with no grid at all ~50 ms). `_titleRows` grows by `_titleRowsPerFrame` rows per frame, nearest
  the focused row first, and any key press shows the rest. Only a title (a leaf) is deferred; a
  row or cell deferred the same way was tried and was worse (more frames, a longer build). The
  worst opening frame is now ~80 ms on the TV box. Tests that read titles wait a few frames after
  the guide loads.
- **The preview lives inside the details panel, and it is a setting** ("Show channel thumbnail in
  the guide", Settings, on by default; `EpgThumbnailSetting`, `lib/epg_thumbnail.dart`). The panel
  reserves a 16:9 slot at its right (`GuideMetrics.detailsPreviewHeight`; zero on a phone, whose
  panel is 360 dp wide), and the video is shrunk into exactly that rectangle — measured from the
  slot (`EpgOverlay.previewRect`) and read back by the player page
  (`_epgPreviewRect`), never recomputed from constants on both sides. The guide paints its
  backdrop as one clipped layer with that rectangle cut out (`HoleClipper`,
  `PathOperation.difference`), and the panel clips its own backdrop the same way: the picture
  shows through a real window instead of sitting in a black hole above the panel, which is what
  the old corner placement looked like — a band of nothing across the top of the screen, with the
  grid pushed down for it. Painting never feeds back into layout: the panel's hole is computed
  from the panel's own constraints, so measuring and painting cannot chase each other. Off: no
  slot, no hole, the guide covers the whole screen with an opaque layer. The video widgets are
  neither moved nor rebuilt either way (the GL texture gotcha). It made no difference to the slow
  opening frame, which is build time, not video.
- **The details panel carries the channel, not a program cover.** The channel's logo (or its name
  when it has none) occupies a slot whose height is reserved either way, so moving the focus
  cannot make the panel jump. The program's backdrop is the item's own fanart, else its **series'
  fanart fetched by id** (`Images/Backdrop/0` — the tag is not on an episode's metadata; measured
  against a real library: 200, `image/jpeg`), and **never its poster**: a cover stretched behind
  the synopsis reads as a mistake, and a series without fanart is better served by the plain dark
  panel. The program's progress is a bar the size of punctuation, between the two times it
  describes; the panel's full-width bar is gone, because the guide needs that height for programs
  and the times already say what the bar means.
- **Focus hierarchy in the grid.** Every row but the one whose details are on screen carries a 20%
  black wash, and a program that already aired carries another 10%, so the focused channel and the
  live column read first at a glance. It is a wash and not `Opacity`: a translucent rectangle
  paints, an `Opacity` costs a `saveLayer` for a whole row of cells on a device that cannot afford
  it (`_dimmed` in `epg_overlay.dart`).
- **Boot phases.** `BootTrace` (`lib/services/perf_trace.dart`) marks the phases of the
  start (`main`, `player_init`, `runtime_open`, `sync_done`/`warm_start`,
  `channel_on_air`) and logs them as one `boot` line. `PerfTrace` (opt-in, built with
  `--dart-define=PLAYHEADTV_PERF_TRACE=true`) records frame timings per window
  (`epg_open`, `epg_navigate`) on a device; `tool/mibox_perf.sh` drives it over adb.
- **A warm start does not wait for the network.** When the on-disk cache already
  holds upcoming programs for the channel to tune, `_bootstrapChannels` plays from
  it right away. The startup refresh still runs in the background; if it brings a
  different schedule, `_onCacheChange` applies it (reloading when what is on air
  changed, else in place), as it always did. Only a first run, or a channel with
  nothing cached, waits for the backend (`startupSyncWait`). The stream rules are
  waited for only when none were ever fetched. Before this, every start paid up to
  `startupSyncWait` (2 s) plus the rules request (up to 3 s) in front of the picture
  whenever the backend was slow or far.
- **The launch window is black** (`LaunchTheme`), like the app, so a TV does not show a
  white screen before the first Flutter frame.

## Headless GUI suites in containers

The GUI integration suites (`client/integration_test/`) need a desktop session and
are disturbed by anything that takes OS focus. `client/tool/run_gui_suites.sh`
runs each suite in its own container instead, so a contributor needs only Docker
and CI needs no display.

- One container per suite, `-j N` in parallel. The image
  (`client/test/docker/Dockerfile`: Ubuntu 24.04, pinned Flutter and Go, Mesa
  llvmpipe, ffmpeg, Xvfb, openbox, D-Bus) is built on first use; the Flutter
  version must match `.github/workflows/`, the Go version is read from
  `backend/go.mod`. `client/test/docker/entry.sh` gives each container a private
  HOME/XDG, an Xvfb of 1920x1080x24, a private D-Bus session and a window
  manager, and sets `CUDA_VISIBLE_DEVICES=-1`, `LIBVA_DRIVER_NAME=dummy`,
  `LIBGL_ALWAYS_SOFTWARE=1` and `LP_NUM_THREADS=2`. No audio device by default
  (a PulseAudio null sink made the suites less stable; `WITH_AUDIO=1` opts in).
- Each run uses a snapshot (`git archive HEAD`, or `--worktree`) copied inside
  the container, never the live checkout. `--worktree` takes the tracked files
  **and the new ones** (`git ls-files --others --exclude-standard`): it took only
  tracked files at first, so a file the tree had gained arrived as a missing
  import and a working change failed the build at 12 s, which reads like a
  product failure (hit on 2026-11-10, twice, before the cause was obvious).
  Containers are named, limited
  (2 CPUs, 4 GB, 1 GB shm) and removed on timeout. The pub and Go caches live in
  the named volumes `playheadtv-gui-pub` and `playheadtv-gui-go`
  (`run_gui_suites.sh --prune` removes them).
- The Mesa shader cache is a third named volume (`playheadtv-gui-mesa`,
  `MESA_SHADER_CACHE_DIR`) and must stay warm. libmdk reads a stale shader on
  its raster thread (`VideoShader::update`, called from `renderVideo`; the
  pointer it reads is freed memory), a race that a cold llvmpipe shader cache
  widens: with an empty cache the second app boot of a process segfaults at its
  first channel switch, almost every time, and with a warm one it does not. A
  fresh `$HOME` reproduces it on a plain host under `xvfb-run` as well, so it
  is not container specific; the Mesa version does not matter. The runner primes
  the volume once per image with a throwaway suite run. Never disable the shader
  cache for these runs.
- A failing suite is retried once only when its log matches an environmental
  signature (the app died or never started) and holds no assertion failure. The
  summary labels PASS, FLAKY (passed on the retry), FAIL and TIMEOUT; artifacts
  per suite and attempt are the log, the JSON results, the backend log, an
  optional screen recording (`-r`) and the host kernel's segfault lines when
  readable.
- `.github/workflows/gui-suites.yml` shards these desktop suites across a matrix
  on a hosted runner. It is manual or nightly (`workflow_dispatch` and a `schedule`
  entry), never on push or pull request, to save Actions minutes; the suites are
  run locally with `client/tool/run_gui_suites.sh`. A failing shard fails the
  workflow. It validates the desktop build only: the Android suites need the lab
  in `AGENTS.md` "Android validation" (emulator with `/dev/kvm`, host backend and
  media), so this workflow says nothing about Android.
- Limits: Docker does not validate real GPU rendering or the texture path,
  hardware decoders, input devices and remotes, window-manager fullscreen and
  focus, audio output, the `org.freedesktop.ScreenSaver` service or the
  launcher/AppImage packaging, and software decode changes frame timing.
  libmdk's raster thread can still crash under software GL (`did not complete`
  in the log, a `libmdk` segfault in the kernel log) when the shader cache is
  cold or the machine is overloaded; keep parallelism modest and keep a manual
  desktop pass.

## Releases and updates

The backend and the client are released separately, each from its own tag,
and talk through a small versioned contract. Operating steps are in
[`RELEASING.md`](RELEASING.md) and `deploy/README.md`; this section records
the design.

### Versioning

- **Backend release**: `vX.Y.Z` tags. The version is injected at link time into
  `internal/buildinfo.Version` (`-ldflags -X`; the Dockerfile takes `VERSION`
  and `COMMIT` build args) and is `dev` for any build without it.
- **Client release**: `client-vX.Y.Z` tags, a separate sequence in the same
  repository. The client knows its own version from
  `--dart-define=PLAYHEADTV_CLIENT_VERSION` (set by the packaging script);
  `pubspec.yaml`'s `version` is not used for releases. An Android build for a
  device needs that define too — without it the app believes it is `0.0.0-dev`,
  which is the local-development build: it turns `debug` logging on, offers
  itself an update it already has, and reports `0.0.0-dev` in the trace. Nothing
  in the installed package shows the difference (`versionName` comes from
  `pubspec.yaml` and stays `0.9.2`); the string in `libapp.so` is the only proof:

  ```
  flutter build apk --release --target-platform android-arm \
    --dart-define=PLAYHEADTV_CLIENT_VERSION=0.9.5 \
    --dart-define-from-file=<defines with the server and device token>
  ```
- **API version**: an integer, `buildinfo.APIVersion`, bumped only for a change
  an older client cannot cope with (a removed or reshaped field or endpoint);
  additive changes keep it. It is served by the public `GET /version`
  (`{"version", "api_version", "commit"}`), next to `GET /healthz`.
- **Compatibility range**: the client declares
  `minSupportedApiVersion`..`maxSupportedApiVersion`
  (`client/lib/update/compat.dart`) and reads `GET /version` at start. Outside
  the range it shows a one-button dialog (Select dismisses it) saying which side
  to update; it never stops or crashes. A backend that is unreachable or
  predates `/version` is "unknown" and is never a reason to warn: the offline
  cache keeps working. Raise the max when a client release was verified against
  a newer backend API; raise the min when a client drops an old one.

### Backend image

A `vX.Y.Z` tag runs `.github/workflows/backend-release.yml`: build, vet and
test as a gate, then one multi-arch image (`linux/amd64`, `linux/arm64`) pushed
to `ghcr.io/<owner>/<repo>-backend` with the immutable tags `vX.Y.Z` and
`sha-<commit>`, a `latest` that follows the newest release, and a GitHub Release.
`vX.Y.Z` is the tag to pin when a deployment must not move; `latest` is for one
that follows releases, and it still only changes when the image is pulled and
the container recreated. The Dockerfile
cross-compiles with the build platform's Go toolchain (`GOOS`/`GOARCH` from
`TARGETOS`/`TARGETARCH`) instead of emulating the target, and the final stage is
distroless, which is why the server has a `healthcheck` subcommand (probes the
local `/healthz`) for container healthchecks.

Deployment is a Compose project synced by a GitOps manager (`deploy/`): the
image tag in the operator's repository is the single source of truth for what
runs. Migrations run at start, before the server listens, and are forward-only,
so a rollback after a migration is a restore of a backup taken before it.

### Client package

`client/tool/package_linux.sh` (the script CI runs on a `client-vX.Y.Z` tag,
`.github/workflows/client-release.yml`) builds the Linux x86_64 bundle with
Flutter, compiles the updater (`client/tool/updater.dart`) to a standalone
executable and writes `playheadtv-client-X.Y.Z-linux-x64.tar.gz` plus
`playheadtv-client-X.Y.Z-checksums.txt` (SHA-256, `sha256sum` format); the
workflow then adds the AppImage (see "AppImage") and signs the checksums file
(`.sig`, see "Signed releases"). The archive holds one directory: `bundle/` (the Flutter bundle, libmdk included,
and `playheadtv-updater`), the launcher `playheadtv`, `install.sh`, a desktop
entry template and `config.example.json`. Only linux/amd64 is built.

Installed layout, under one user-writable root (default
`~/.local/share/playheadtv`):

```
<root>/playheadtv          launcher (shared by all versions, not swapped)
<root>/config.json         settings: backend URL, device token, auto_update, ...
<root>/state.json          update state: pending marker, rolled-back versions
<root>/current  -> versions/X.Y.Z
<root>/previous -> versions/X.Y.Z
<root>/versions/X.Y.Z/     one extracted package
<root>/staging/            download and extraction scratch, wiped each run
```

Settings come from the config file (`PLAYHEADTV_CONFIG`, set by the launcher to
`<root>/config.json`; otherwise `$XDG_CONFIG_HOME/playheadtv/config.json`).
`AppConfig` resolves each value as: test override, then a non-empty
`--dart-define`, then the config file, then the default
(`client/lib/config/config_file.dart`), so a development build is unchanged.

### Crash supervision (desktop launcher)

A process killed by a signal cannot report it: no dialog, no log line, no
exception, nothing. The native video engine (`fvp`/libmdk) can die on a
teardown/create race (a use-after-free on its raster thread or on a reader
thread, reproduced on the desktop 2026-11-05 — see the `docs/ROADMAP.md` entry),
and from the user's side the app simply vanished.

So the launcher (`packaging/linux/playheadtv`) and the AppImage entry point
(`packaging/appimage/AppRun`) no longer `exec` the app: they run it as a child
and stay its parent. A zero exit is the user quitting and is passed straight
through. A non-zero exit that is not a signal is the app's own decision and is
passed through too. A *signal* death prints to stderr, shows a desktop
notification when `notify-send` exists, and starts the app again — at most
`PLAYHEADTV_CRASH_RESTARTS` times (default 3), `PLAYHEADTV_CRASH_DELAY` seconds
apart (default 3), so a crash on every start cannot become an invisible loop.
This is supervision, not app logic: every update decision still lives in the
Dart updater, and the app itself is unchanged by it. `client/tool/test_launcher.sh`
covers the matrix (restart, budget, non-signal exit, AppRun).

Nothing inside the app can do this job: recovering from a SIGSEGV needs a
process that is still alive.

### Headless auto-update

Where the logic lives, and why. The launcher script only does what must work
when the new app cannot: run the updater's two halves with a timeout and ignore
their status, fall back to `previous` if `current` is not runnable, then run the
app under a small supervisor. Everything that decides anything (check, compare,
download, verify, extract, swap, rollback) is Dart in `client/lib/update/`,
compiled to a standalone executable shipped inside the bundle
(`dart compile exe`, no display, no Flutter), so that

- it is unit-tested end to end against a fake release server and real
  `tar.gz` packages, instead of untestable shell;
- rollback of a version that crashes at launch still works, because the
  updater is a separate process from the app and runs before it;
- the app itself only has one job, to confirm it started healthy
  (`confirmPendingHealthy`, after 15 s of staying up, when started by the
  launcher). Updating a running Flutter app from inside is deliberately not
  done: it would need the app to restart itself and would leave nothing to
  recover a crashing start.

**The updater runs in two halves, and only the first one is on the boot path.**
`preflight` (steps 1 below) is local file work — a marker read and, at worst, a
symlink swap — and runs before the app. `prepare` (steps 2-4, which is where the
network is) is started by the launcher *after* the app is already starting, in
the background, and the launcher only waits for it when the app exits. Measured
reason: the release listing alone costs 0.65-0.9 s on a desktop connection
(dns 63 ms, connect 218 ms), against a whole in-app boot of ~1.0-1.3 s, and its
budget is 120 s — a slow or unreachable release server used to put two minutes
of black screen in front of the picture. A swap that finishes while the app runs
is simply what the next start runs; the app is never restarted behind the user's
back. The rollback half has to stay in front: it is what protects a start from a
version that cannot come up.

`playheadtv-updater preflight` / `prepare` on every start, in that order:

1. **Resolve a pending update** (`preflight`). After a swap, `state.json` holds a pending
   marker (new version, previous version, time). If it was confirmed, it is
   cleared and older versions are pruned. If it is still unconfirmed past the
   15 s window, the update is rolled back (`current` is pointed at the previous
   version) and that version is recorded as failed and not offered again (a
   newer release is). Inside the window nothing is done. A marker for a version
   that is not the installed one is stale and dropped. This runs even when
   auto-update is disabled.
2. **Check** the releases of the repository over HTTPS (`prepare`): the newest
   non-draft, non-prerelease `client-vX.Y.Z` release that has both assets of
   its own version (the repository also holds backend releases, so
   `/releases/latest` is not used; a release without a signature is still
   picked, so that step 3 refuses it visibly instead of it silently not
   existing). Stable is the only channel; any other value
   of `update_channel` logs and uses stable. `auto_update: false` in the config
   file, or `PLAYHEADTV_AUTO_UPDATE=0`, skips the check.
3. If the release is newer than `current`, **authenticate** it (see "Signed
   releases"): fetch the checksums file and its signature (assets must be HTTPS)
   and verify the signature, before anything else is downloaded. Then
   **download** the package, **verify** its SHA-256 against its line in the
   now-trusted checksums file, **extract** into `staging/` and check the bundle
   is complete.
4. **Swap**: move the directory to `versions/X.Y.Z`, write the pending marker,
   repoint `previous`, then repoint `current`, each by creating a temporary
   symlink and `rename(2)`-ing it over the old one (atomic: `current` always
   names a complete version). The launcher then starts the new version.

The flow is written once, over an update target (`client/lib/update/install_target.dart`):
`TarballTarget` is the layout above, `AppImageTarget` is "AppImage" below. A
target says which asset to download, how to put the verified file in place and
how to take it back; the check, authentication, hash, pending marker, health
confirmation and rollback bookkeeping are the same code for both.

Failure rules: every failure (offline, a bad answer, a failed download, a
missing or invalid signature, a checksum mismatch or a missing checksum line, a
bad package, a timeout of the whole step, an error while swapping) leaves the
installed version untouched, cleans `staging/`, and the launcher starts the
installed version. The whole step is bounded (120 s in the updater, 150 s by the
launcher's `timeout`), so a slow link delays a start by at most that and never
blocks it.

Known limits: the release listing is read unauthenticated, so the repository
must be public and the GitHub API rate limit (per IP) applies. A signature
proves the release was made by the holder of the signing key, not that the
release is free of bugs. The launcher and `install.sh` are not updated by the
updater (reinstall to change them). A user who quits within the first 15 s after
an update is treated as a crash and rolled back once. A download that cannot
finish within the budget is retried from the start at the next launch.

### Signed releases

A checksum protects against a corrupt download, not a tampered release: whoever
can edit a release can edit its checksums file too. So the **checksums file is
signed once** (Ed25519, one detached signature, the `.sig` asset: base64 of the
64-byte signature). The checksums file lists the SHA-256 of every downloadable
artifact (the tar.gz and the AppImage), so that one signature covers them all,
and the per-artifact hash then only has to match the signed list. The signature
is checked over the exact bytes fetched, before the artifact is downloaded
(`client/lib/update/signature.dart`, pure Dart via `package:cryptography`, so the
updater executable needs no native library).

- The client **pins public keys** in one place, `client/lib/update/pinned_keys.dart`
  (a list: a signature is accepted when any pinned key verifies it, which is how
  a new key is introduced before the old one is retired, see `RELEASING.md`). The
  private key exists only as the repository secret `CLIENT_SIGNING_KEY`; the
  release workflow signs with it, refuses to release when its public half is not
  pinned, and verifies the signature it just made.
- A missing, malformed or wrong-key signature, or a checksums file that no
  longer matches its signature, is a **refusal** (`signatureRejected`): logged,
  nothing downloaded, the installed version untouched. A missing signature is
  never a warning.
- A build that pins **no key** (the list ships empty until the maintainer pins
  the real one) refuses every update and says so, instead of silently skipping
  verification. The packaging script asks the compiled updater (`playheadtv-updater
  keys`) and refuses to package such a build, and the release workflow fails on
  it. The only escape is an explicit development switch at compile time
  (`--dart-define=PLAYHEADTV_ALLOW_UNSIGNED_UPDATES=true`, which the scripts only
  set for `ALLOW_UNSIGNED_DEV=1`); it applies only while no key is pinned, logs a
  warning on every use, and a build with a pinned key ignores it.
- Forks that sign their own releases pin their own key (edit the list, or
  `--dart-define=PLAYHEADTV_UPDATE_PUBLIC_KEYS=<key>[,<key>]`).

### AppImage

`client/tool/package_appimage.sh` builds `playheadtv-client-X.Y.Z-linux-x64.AppImage`
from the same Flutter bundle, **beside** the tar.gz (which stays the default
format), and appends its hash to the checksums file, so it is covered by the
signature. An AppImage is the type2 runtime (an ELF executable) with a squashfs
image appended; the script builds the squashfs with `mksquashfs` and concatenates
it behind a **pinned static runtime** (versioned release, SHA-256 verified before
use), instead of running `appimagetool`, which is itself an AppImage and would
bring in the host-FUSE requirement the format is meant to avoid. The static
runtime carries its own FUSE and squashfs support, so no `libfuse2` is needed on
the host (the kernel's FUSE and a `fusermount3`/`fusermount` helper still are, or
the file can be run with `--appimage-extract-and-run`).

Inside, `AppRun` plays the part of the launcher: it runs the same updater, with
`--appimage $APPIMAGE --version <VERSION file> --state-dir <dir>`, then starts
the app. The state (`state.json`, `update.log`) lives in
`${XDG_STATE_HOME:-~/.local/state}/playheadtv`; the config is looked up like for
any run without a launcher (`PLAYHEADTV_CONFIG`, else
`${XDG_CONFIG_HOME:-~/.config}/playheadtv/config.json`, created from the example
on first start).

The update replaces the AppImage **file**: the new one is downloaded and verified
into a staging directory next to it (same filesystem), the current file is
hard-linked to `<name>.previous` (the rollback copy), and the new file is renamed
over the AppImage path, atomically. The running process keeps the old inode, so
nothing breaks mid-session; `AppRun` then starts the file now at `$APPIMAGE`
(once, guarded by `PLAYHEADTV_REEXEC`, so a swap or a rollback takes effect at
once). The pending marker, the 15 s health confirmation (the app confirms in the
AppImage state file) and the rollback (the `.previous` file renamed back, the bad
version recorded as failed) are the tar.gz logic. Limits: a folder the user
cannot write to cannot be updated (the update fails early, before downloading),
and an AppImage whose own `AppRun` or updater cannot start at all has no outside
launcher to roll it back (the `.previous` file is still there to rename by hand).

### Update notices (banner and changelog)

Two small pieces of UI tell the user about updates. Both are best effort in the
offline-safe style of the client: an unreachable GitHub, a repository that
answers 404, a missing or corrupt state file are silent, and a development build
(`0.0.0-dev`) shows nothing.

- **Install kind** (`install_kind.dart`, a pure function over environment
  markers and the running binary's path): `tarball` (the launcher's
  `PLAYHEADTV_ROOT` contains the binary), `appImage` (`APPIMAGE`),
  `sandbox` (`FLATPAK_ID` or `SNAP`), `systemPackage` (a path under `/usr`,
  `/opt`, `/snap`), else `unknown` (a source build, a manual copy). Classifying
  the running process is native (`lib/platform/io/update_io.dart`).
- **Reader.** `UpdateNoticeEnvironment` takes a `readState` callback and a
  `ReleaseSource` (the listing interface in `release_source.dart`); the native
  environment built by `lib/platform/io/update_io.dart` supplies the state file
  (`update_state_io.dart`; the data shape is `update_state.dart`), the GitHub
  listing and the `auto_update` setting. Downloading an asset and unpacking a
  tarball are native (`download_io.dart`), used by the updater only. A platform
  without an updater (the web branch) returns an environment with no state and
  no source, so nothing is shown.
- **Banner** (`update_banner.dart`, `update_notices.dart`): the release listing
  the updater already uses feeds it, once per start. For a newer release the
  message follows the kind: tar.gz or AppImage with auto-update on, "installs
  automatically the next time Playhead TV starts" (or, when the updater already
  swapped a version in, "installed, restart"); auto-update off, how to apply it
  (turn `auto_update` on, or download the new package/AppImage); a system
  package, a sandbox and an unknown install, the matching generic instruction
  (the package manager, `flatpak update`, the releases page). A dismissed
  version is remembered (`SettingsService`) and not shown again until a newer
  release exists.
- **Changelog after an update**: when the updater swaps a version in it records
  the previous and new version and the release body in `state.json`
  (`last_update`). The running app shows it once (remembered per version) when
  its version is that one. The body is untrusted text: it is sanitised
  (control characters dropped, truncated to 4000 characters) and drawn as a
  plain `Text`, never parsed as markup or turned into links. A rolled back
  version's record is cleared. The release workflow generates the body
  (`client/tool/release_notes.sh`: the commits that touched `client/` or
  `shared/` since the previous `client-v*` tag, then the install text), so it is
  never empty.

The widget (`widgets/update_overlay.dart`) sits above the Navigator
(`MaterialApp.builder`), is driven by a `ValueNotifier`, and never rebuilds a
page. It does not take focus: while visible, an early key handler claims only
Select (dismiss; for a banner, remember the version), Back (close; a banner
comes back next start) and, for a changelog that overflows, raw Up/Down to
scroll; every other key reaches the page below untouched, and playback is never
interrupted. Unattended, the banner leaves after 25 s (and is not remembered as
dismissed), the changelog after 90 s (it counts as shown from the moment it
appears).

## Authentication and browser access (#193)

Every API request except the public bootstrap/session/pairing endpoints, health
and version carries a credential the client already holds: the native clients
send `Authorization: Bearer <device token>` (or a session token for authoring),
and the browser does the same from its stored device token. The browser client
never uses a cookie session: the token lives in browser storage (the Flutter
`shared_preferences` / localStorage `flutter.connection_*` keys) and is attached
by the HTTP client; `Set-Cookie`/`Cookie` plays no part in browser auth, and no
CORS response sets `Access-Control-Allow-Credentials`. `GET /pin` stays a
server-rendered page for the human approving a pairing; `POST /pair`,
`POST /pair/poll`, `POST /pair/credentials` and `POST /pin/approve` are the
same endpoints for a browser as for a native client.

A browser page on another origin is refused by default: the backend emits no
CORS headers. Set `PLAYHEADTV_ALLOWED_ORIGINS` to a comma-separated list of
exact origins (`https://tv.example.com`, `http://localhost:5173`) to allow
them. Entries are `scheme://host[:port]`, normalized to lower case, an optional
trailing slash is accepted, and duplicate entries are ignored. Wildcards,
paths, query strings, fragments and credentials are rejected at startup with a
warning and never become an allowed origin. An unset/empty value keeps the
API same-origin only; serving the web build from the same origin as the API
(behind the same reverse proxy as `/admin/`) needs no CORS configuration.

`internal/api/cors.go` wraps `RequireAuth` from the outside, so an allowed
preflight is answered before auth and error responses still reach the browser.
An allowed origin gets `Access-Control-Allow-Origin: <that exact origin>` and
`Vary: Origin`; preflights (`OPTIONS` with `Access-Control-Request-Method`)
answer `204` with methods `GET, POST, PUT, DELETE, OPTIONS` and headers
`Authorization, Content-Type, If-None-Match, Range`. Actual responses expose
`ETag, Content-Range, Retry-After, X-Epg-Revision` (the last is the revision the
cache stores; browsers hide non-safelisted response headers otherwise). A
`401`/`403` carries those CORS headers too, so the client sees the HTTP status
and message rather than a network error. Requests from an origin not in the
list get no `Access-Control-*` headers (and a preflight is not answered with
`204`). `GET /epg/changes` now also carries `Cache-Control: no-cache`, an
`ETag` and `Vary: Authorization`; `If-None-Match` answers `304` with no body,
like `GET /epg`. Tests: `internal/api/cors_test.go` (origin parser, preflight,
disallowed origin, CORS on 401, device-bearer reads of `/epg/changes` and
conditional `/epg` 200/304).

A paired playback device reads the shared stream-selection rules as well:
`GET /stream-preferences/config` and `GET /stream-preferences/meta` accept a
device token, and `/meta` for a device reports the revision of the shared
`stream_preference_rule` rows (a device has no personal preference row). The
`PUT` routes and `GET`/`PUT /stream-preferences/me` stay session-only; the
client reads only the global/channel tiers with its device token, so it no
longer calls `/me` and gets no 401 during startup. Tests:
`internal/api/auth_test.go` and `test/stream_preferences_service_test.dart`.
The service shares one in-flight fetch per channel, remembers an unreachable
failure for 10 s instead of retrying it on every zap, and passes its 3 s budget
into the HTTP request (including the request-slot wait) so a timed-out request
does not keep holding a connection slot. A channel load waits at most 250 ms
for tier-3 rules and starts with what it has; a late answer is cached for the
next load. The six-request gate in `PlayheadApi` and the per-channel cache are
what keep rapid zapping from turning optional rules into playback stalls.

## Device pairing

An unconfigured client has no credentials, so it connects through one of two
public paths instead of asking the user to type a server address, a device
token and a media-server key:

- **Credentials sign-in (`POST /pair/credentials`)** for clients where typing
  is easy (web, desktop, phone): the screen starts on **Sign in**, the user
  types the `app_user` e-mail and password, and the same response returns a
  device-scoped token plus the Jellyfin address and key. No PIN, no second
  page, and never an admin session token; the route applies the same
  constant-time/bcrypt credential check, per-address rate limit, body limit and
  generic failure as `/pin/approve`. While the server has no Jellyfin media
  source configured it answers `422` and the client asks for the Jellyfin URL
  and API key inline, then saves them once (`saveJellyfinConfigIfAbsent`).
- **PIN pairing** for televisions and remotes, where typing credentials is
  awkward: the screen starts on **Pairing code** and follows the four steps
  below.

The client screen always offers both modes as tabs (`Sign in` / `Pairing
code`), defaulting to `Sign in` except on a television. The rest of this
section describes the PIN path.

1. The client calls `POST /pair` (public) with its display name and platform and
   receives an 8-character PIN (shown `XXXX-XXXX`, from an alphabet without
   look-alike characters), a 64-hex poll secret and a 10 minute lifetime. The PIN
   and the poll secret are stored only as hashes; the poll secret never leaves
   the device.
2. The client shows the PIN and a QR code of `<server>/pin?code=<PIN>`.
3. On a phone or computer the user opens `GET /pin`: a tiny server-rendered form
   (no JavaScript, no external requests; `Content-Security-Policy`,
   `Referrer-Policy: no-referrer`, `X-Frame-Options: DENY`, `Cache-Control:
   no-store`). The user types the PIN (prefilled from the QR), signs in with an
   `app_user` e-mail and password and approves. Only while the server has no
   media-server configuration yet does the form also ask for the Jellyfin
   address and API key.
4. The client polls `POST /pair/poll` with the poll secret. Once approved, that
   one response carries the device token and the Jellyfin address and key, and
   the pairing row is deleted in the same transaction. A second poll is a 404.

The device token is minted at poll time, with the same code path as device
registration, and is never stored in clear: nothing in the database can hand the
token out twice. The Jellyfin address and key reuse the encrypted `media_source`
row; `GET/PUT /server-config/jellyfin` (and the matching MCP tools) read and
change them, and a read never returns the key, only whether one is set and its
last characters. Today there is one such configuration for the single tenant;
per-profile or per-user media-server tokens would hang off the same tenant key.

Abuse limits: a per-address rate limit on `POST /pair`, `POST /pair/poll`,
`POST /pair/credentials` and `POST /pin/approve`, a cap on pending pairings, a
per-pairing failed-approval
counter that deletes the pairing after a few wrong tries, constant-time
comparisons, generic error messages that do not reveal whether a PIN or an
e-mail exists, and lazy cleanup of expired rows. None of the secrets is logged
or put in a URL.

The authenticated device token is minted through the same `newDevice` path
for both modes, stored only as its hash, and gets the web/desktop platform
label (`web` is a valid platform alongside the native ones). The admin Devices
page lists and revokes it the same way.

Client side: the app is built with an optional official server address
(`--dart-define=PLAYHEADTV_OFFICIAL_URL`). When the connection is not configured
it opens the connect screen for that server, or for one the user chose earlier;
without either it first asks for a server address. "Select another server" on the
connect screen and Settings > Server reach the address screen, and "Enter details
manually" keeps the old manual setup. The decision is a pure function in
`client/lib/services/pairing_boot.dart`; the mode default is
`defaultConnectMode` in `client/lib/pages/pairing_page.dart`.

The web sign-in fields are a real HTML platform view (`WebCredentialsForm`,
`lib/platform/web/web_credentials_form.dart`), not Flutter `TextField`s: a
password manager needs the e-mail and password inputs to exist in the DOM
before focus, with `autocomplete="username"` and `autocomplete="current-password"`
and associated labels. The form syncs `input`/`change`/`blur` and submit events
into the Flutter controllers and reads the DOM again on submit for managers that
fill without an input event; the UI button submits the native form so password
managers still see a submit event. Native builds keep the Material fields inside
an `AutofillGroup` and call `TextInput.finishAutofillContext(shouldSave: true)`
after a successful sign-in. On the web the connect page holds a semantics
handle while it is visible, exposes the two modes as buttons with selected
state, and labels the PIN, QR code, error live region and loading state; an
early capture-phase key handler in `client/web/index.html` keeps Tab in visual
order (`E-mail` -> `Password` -> `Connect`) and activates Flutter semantic
buttons with Enter/Space, because Flutter web's own
capture-phase Tab handler otherwise skips native HTML inputs. A second early
script, `client/web/credentials_keyboard.js`, stops keydown/keyup propagation
for fields inside `#playheadtv-sign-in` (except Tab and Enter): Flutter web's
global keyboard binding otherwise dispatches Backspace, Delete and the arrow
keys to the Flutter focus tree and calls `preventDefault()`, so the native
password input accepted typing but could not erase or move the caret. Node
test: `test/credentials_keyboard_test.cjs`; Chrome tests:
`test/web_credentials_form_chrome_test.dart`.

## Status

The schema, domain types, SQLite storage layer, REST API, EPG materializer,
auth, Jellyfin pull sync, MCP server and admin web UI are implemented; see
[`ROADMAP.md`](ROADMAP.md) for the current checklist and what is still open
(D1 storage, Plex/local-folder sources, push-sync relay, Android/Android TV
builds).


## Codec support: client capabilities, local WASM and media-server fallback

The client never assumes a file format is playable just because a source lists
it. `ClientCapabilities` (`client/lib/video/client_capabilities.dart`) is the
abstract profile: effective video/audio codecs and containers, the native
direct-play lists (what a media server may direct-play), and `local_transcode`.
Web reports the browser-native lists when the FFmpeg WASM fallback is not
present and the FFmpeg decode lists plus `local_transcode=true` when it is; VM
targets report their platform lists. A device sends it with `PUT
/client-capabilities` (device token; handler requires the device context, not a
session). The backend stores the JSON on the device row (migration 0042), and
`GET /epg` annotates each item and tail clip with `source_type`,
`transcode_fallback`, `transcode_user_choice` and `client_supports` (computed
from the reporting device's profile; unknown metadata is attempted). This is
media-source agnostic: future Plex support adds a source adapter and resolver
rather than changing the guide shape.

`ClientCapabilities` answers "can this item be played?" before a player is
built. The route ladder (`decidePlaybackRoute`, `lib/video/playback_plan.dart`) is:
1. Native/direct playback when the device's `PlaybackCapability` supports the
   item (unknown metadata is attempted as direct too).
2. Local remux when the web probe offers it: the item's container is MKV and
   its video codec is browser-decodable H.264, so the client copies the video
   and converts only audio.
3. Server transcode when the web probe asks for it (`preferServerTranscode` is
   set for every remaining unsupported item), the source has
   `transcode_fallback`, and either `transcode_user_choice` is off or the
   device's per-user `transcode_unsupported` setting is on. The source adapter
   (`JellyfinPlaybackResolver`) builds a DeviceProfile from the direct-play
   lists and calls `POST /Items/{id}/PlaybackInfo` with
   `EnableDirectPlay=false`, `EnableDirectStream=false`, `EnableTranscoding=true`,
   `StartTimeTicks`; it resolves the returned `TranscodingUrl` and appends
   `StartTimeTicks` to that final stream URL when the server response omits it
   (replacing it when present), because the streaming endpoint is what actually
   seeks the encoder and some Jellyfin-compatible answers drop the position.
   A server-transcoded stream therefore begins at the requested position and
   travels as `startOffset` like a plugin remux. This is what the web phone
   uses for HEVC/MKV when the source allows it.
4. Local FFmpeg WASM re-encode when no server route is allowed or the offer
   does not prefer the server. Output is scaled to the rendered surface (height
   from display size and device pixel ratio, never upscaled) with a bitrate
   cap, 24 fps (20 in the single-threaded fallback), and an adaptive step-down
   if measured speed falls below 0.9x real time. The multi-threaded
   `@ffmpeg/core-mt` core is used when cross-origin isolated, with the
   single-threaded core as fallback.
5. Otherwise the existing unplayable notice is shown. Admin UI exposes
   `transcode_fallback` and `transcode_user_choice` (the latter requires the
   former); Settings shows the device toggle only when a loaded source allows
   it. When the viewer turns that toggle off, an HEVC item stays on the local
   WASM route instead of becoming unplayable.

`PlaybackCapability.offer` is the seam for the ladder: the native platform
answers direct (or no local fallback), the web probe adds `localRemux` when the
FFmpeg bridge is present and `localTranscode` for any remaining unsupported
shape. `ClientCapabilities` reports `local_transcode`,
`local_remux`, and the runtime WebCodecs decode lists (`webcodecs_video_decode`,
`webcodecs_audio_decode`); `PUT /client-capabilities` stores them on the device
row without a migration (the JSON column is extended). `web/webcodecs/
playhead_webcodecs_probe.js` and `WebCodecsProbe` ask
`VideoDecoder`/`VideoEncoder`/`AudioDecoder`/`AudioEncoder.isConfigSupported`
for the catalog codecs at boot and log the result; phase 2 will use it to select
a WebCodecs playback route. A measured Chromium build answers H.264/VP9/AV1
decode and software H.264 (Main profile)/VP9/AV1 encode, while HEVC and
AC3/EAC3 decode and AAC encode are absent; platforms with HEVC hardware report
it at runtime instead of being assumed.

### Web FFmpeg WASM fallback

`WebVideoPlayback` keeps its direct `<video>` path first; when
`MediaCapabilityProbe` reports `CodecSupport.localTranscode`, it selects the
local transcode path without trying to decode natively. `fetch_web_ffmpeg.sh`
downloads the pinned `@ffmpeg/core` 0.13.0 and `@ffmpeg/core-mt` 0.13.0 ESM
builds (hash-checked) into `client/web/ffmpeg` (`mt/` for the multi-threaded
core) during `package_web.sh`; the worker is
`web/ffmpeg/ffmpeg-worker.js`, coordinated by `web/ffmpeg/playhead_transcoder.js`.
The worker picks `@ffmpeg/core-mt` when the page is cross-origin isolated and
falls back to the single-threaded core otherwise. The multi-threaded core is
patched to 32 preallocated pthread workers (upstream preallocates 64) and its
FFmpeg thread count is capped at four so a phone keeps startup and memory
bounded; it then returns fragmented MP4
(`-movflags frag_keyframe+empty_moov+default_base_moof+dash+
negative_cts_offsets+delay_moov`, H.264 ultrafast + AAC stereo) in short
windows; the Dart playback appends them to a `MediaSource` with
`timestampOffset` and keeps a look-ahead pump. Each window carries the current
output profile: height capped from the rendered video surface and device pixel
ratio (never upscaling), 24 fps, a bitrate cap and CRF; if the measured speed
falls below 0.9x real time the profile steps down and playback restarts at the
current position. The FFmpeg arguments live in
`client/web/ffmpeg/transcode_args.js` so the Node test checks them without the
WASM core.

Two transport paths exist:
- **Matroska range windows (works without COOP/COEP).** The page parses the
  MKV EBML head/cues on the main thread, fetches only the clusters for the
  requested time range by HTTP Range, rebuilds a synthetic MKV from the original
  EBML/Info/Tracks plus those clusters, selects an audio track that actually has
  blocks in the range, and hands the parts to the worker. The `-ss` offset maps
  the requested position; each window returns its real timeline start. The
  parsed MKV index (head, tracks, cues) is kept in an 8-entry LRU for 5 minutes
  across playback sessions, so revisiting a channel skips the 4-7 s head/cues
  refetch measured before the cache. Each session has an `AbortController`:
  disposing it aborts in-flight range requests and the scan checks
  `session.disposed` after every await, so an abandoned zap does not keep
  fetching or parsing. The cluster scan stops at the first audio track present
  instead of walking the whole window synchronously on the page thread.
- **Cross-origin isolated bridge (all containers, including AVI/MP4).** With
  `Cross-Origin-Opener-Policy: same-origin` and
  `Cross-Origin-Embedder-Policy: credentialless` the page is
  `crossOriginIsolated`; the worker's synchronous Emscripten `XMLHttpRequest`
  is replaced by a SharedArrayBuffer/Atomics bridge to main-thread `fetch`
  range requests (`HEAD` + 1 MiB ranges). This avoids the browser blocking
  HTTP media range requests from a worker on an HTTPS page (and still works
  when Jellyfin is HTTPS). The worker uses an ordinary `FS.createLazyFile`
  path; non-Matroska files are handled this way. The static route must serve
  `/ffmpeg/*` (including `/ffmpeg/mt/*`) and `/webcodecs/*`; secrets never
  enter the bundle (the cores and probe are public).

The FFmpeg worker re-encodes locally (no server cost). The multi-threaded core
makes HEVC decode + H.264 encode practical on multi-core devices, while the
single-threaded fallback still exists for pages without cross-origin isolation;
the dynamic output profile keeps the WASM pipeline within the display's real
resolution and lowers height/fps/bitrate when it cannot sustain real time. Audio
is downmixed to 2 channels because MSE rejects multichannel AAC in this
fragmented-MP4 pipeline.

### Local MKV remux (phase 1)

When the route is `localRemux`, `WebVideoPlayback` asks the same worker for a
window with `copyVideo=true`. `playhead_transcoder.js` builds the synthetic
Matroska window from the nearest cue, keeps only the requested clusters, and
passes `copyVideo` to the worker (only when the Matroska video codec is
`V_MPEG4/ISO/AVC`): the worker emits fragmented MP4 with `-c:v copy -tag:v
avc1` and still encodes only the selected audio track to stereo AAC (`-ac 2
-b:a 64k`). Matroska Cues are filtered to the video track before selecting
windows: a Cues element carries one point per track, and an audio cue can point
at a cluster whose video keyframe is seconds later (using every cue left holes
in the copied timeline on a 1920x1080 MKV). The copied window starts at its
video cue keyframe (`timelineStart` is the cue time, not the requested
position) so the Dart playback appends it with that timestamp offset and sets
`currentTime` to the requested position; the next window continues from the
cue end and the buffered range stays contiguous. Each copied window is trimmed
with `-t` to the exact source cue span and uses `dash+negative_cts_offsets+
delay_moov`: without that, the MP4 muxer shifted the copied video track forward
by the H.264 B-frame delay and AAC padding extended the audio track, so
overlapping windows made Chrome trim the old range and leave a 0.125 s hole
(a channel 200 watch froze at 5330.074 s for the rest of the run on 2026-12-27).
The watchdog treats buffered data ahead of a paused-below-HAVE_FUTURE_DATA
clock as a gap/decoder stall (`webStallBehindBufferedData`), not as ordinary
buffering, so it reaches the 2.5 s reload path instead of resetting its timer
forever. The window with no later
keyframe (or that already reaches the end of the file) is marked `eof`; the
Dart pump stops after appending it (and also stops if a window does not advance
the timeline). Without that flag a short MKV clip kept re-fetching the same
tail cluster with a moving `timelineEnd`, filling the log with range requests
and leaving the channel on its spinner. If MSE rejects a copied window, the
playback tears it down and retries the same item with the full local transcode,
so a browser-specific profile restriction degrades instead of failing. On a
small H.264/AC3 MKV fixture with 25-frame GOPs and 25 fps, the copied window took
143-386 ms against 540 ms for the full re-encode, and the copied stream advanced
`currentTime` with a bounded buffer. `open()` carries an epoch and checks
disposed/parked/epoch after every await and before every fallback: a remux open
whose playback was disposed cannot start a local transcode fallback, log
"retrying as a local transcode", or create a second worker session. The
channel player also keeps a cancellation token per load generation: when a newer
switch (or stall release) supersedes a load, it disposes a pending
`OpenCancellable` playback immediately, freeing its pool slot and aborting the
browser fetch/worker instead of letting it hold the slot until the 20 s open
timeout. Native engines that do not opt into `OpenCancellable` keep their
existing late-abandon path.
