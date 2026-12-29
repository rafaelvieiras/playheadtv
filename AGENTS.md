# AGENTS.md — guidance for agents (human and LLM)

## What this is (one line)

Self-hosted simulated linear TV app: the Flutter client assembles each
channel itself (preload+crossfade against Jellyfin), the Go backend only
owns scheduling metadata — it never touches video. See `README.md` and
`docs/ARCHITECTURE.md` for the full design.

## Layout

- `client/` — Flutter, desktop-first (Linux/Windows) today, then
  Android/Android TV. Video engine: `fvp` (libmdk) behind the app-owned
  `VideoEngine`/`VideoPlayback` seam (`lib/video/video_engine.dart`, the only
  implementations `FvpVideoEngine` (default) and the opt-in Android
  `ExoVideoEngine`; `docs/ARCHITECTURE.md` "Client video engine"). Only
  `lib/video/` imports `fvp`/`video_player`
  (`test/video_engine_boundary_test.dart` enforces it): everything else uses
  `VideoPlayback`, `VideoSurface`, `MediaTracks` and `PlaybackState`.
- `backend/` — Go.
  - `internal/domain` — plain domain types, no logic.
  - `internal/storage` — the `storage.DB` abstraction (SQLite implemented;
    D1 deliberately deferred until the cloud-sync tier is actually worked
    on).
  - `internal/api` — REST handlers, one flat file per resource.
  - `migrations/` — versioned SQL, embedded into the binary via `embed.FS`.
  - `cmd/server` — entrypoint.
- `shared/` — API contracts consumed by both sides (empty so far).
- `docs/ARCHITECTURE.md` — design decisions; read it before touching the
  schema or the scheduling model. `docs/ROADMAP.md` — the actionable
  checklist, the single source of truth for "what's left" — keep it updated
  as you finish a slice, don't duplicate it here.

## Repository conventions (open source)

This is an open-source project. These rules apply to every contributor, human
or LLM, and to every artifact in the repo:

- **English only.** Code, comments, identifiers, UI strings, log/error
  messages, test names, docs, commit messages, issues and PRs are all written
  in English. The only exception is test data that deliberately exercises
  non-English input (e.g. accent-insensitive genre matching), and it must be
  explained by an English comment.
- **Commits are human-owned.** Every commit is authored by, and is the
  responsibility of, one or more humans. Never add AI/LLM/tool co-authorship
  or attribution to a commit or PR — no `Co-Authored-By:` trailer naming a
  tool or model, no "Generated with ..." footer — even if your tooling adds
  one by default. A `Co-Authored-By:` trailer for another human is fine.
  Messages are short and imperative, in English (optionally with a
  conventional prefix such as `fix(client):`).
- **No personal or infrastructure data.** Nothing in the repo (files, tests,
  fixtures, comments, commit messages, docs) may reveal a developer's or
  operator's personal details or setup: real names or e-mail addresses
  (git authorship and `LICENSE` are the only places), absolute home
  directories, hostnames, IPs, ports or paths of someone's machine,
  hardware/GPU/OS anecdotes stated as a local fact ("on my machine ..."),
  private notes/vault references, credentials, API keys, tokens or the
  contents of `.env*` files. Use placeholders (`example.com`, `<path>`) and
  environment variables. If a hardware quirk matters, state it as a
  condition ("on setups with X ...") and link the upstream issue.
  The rule covers everything published about the project, not only files:
  issues, issue and PR comments, PR descriptions, release notes, and their
  edit history. It also covers inference, not just literal values: never say
  or imply which hardware, operating system, hosting, tooling or deployment
  the maintainers or any user runs. Describe a platform or tool only as a
  supported target or a generic option ("a Linux x86_64 client", "a
  Compose-aware GitOps manager"), never as "the one in use". Write issues
  from the project's point of view, not from a person's setup. If a
  decision depends on someone's setup, record the decision itself, not
  whose setup it is.
- Quick self-check before committing:
  `git grep -nIP '[áéíóúâêôãõçÁÉÍÓÚÂÊÔÃÕÇ]'` and
  `git grep -nIE '/home/|/Users/'` should print nothing except deliberate
  multilingual test data.

## Principles that don't bend

- The backend never decodes or processes video. All channel assembly
  (preload+crossfade) happens on the client.
- Authoring (channel/block/schedule) only happens through the web UI + MCP
  (neither exists yet) — playback clients never create or edit scheduling,
  they only resolve and play it.
- A new web UI capability ships with its MCP tool (`internal/mcpserver`, map
  the route in `RouteTools`): `TestEveryRESTRouteHasAnMCPTool` fails on a REST
  route with neither a tool nor a justified `NoMCPCounterpart` entry.
- `storage.DB` is the only interface the rest of the backend sees — never
  branch on "self-hosted vs cloud-sync" outside `internal/storage`.
- **A plugin runs on the backend, never on the client.** It needs an extractor and
  a remuxer, and the devices this client targets cannot run them (a TV box cannot
  execute a downloaded binary, and the extractor is Python). `client/lib/plugin/`
  therefore holds only what a client needs to *ask*: the registry types and the
  channel filter. Playback asks the backend — `GET /catalog-items/{id}/play?start_ms=`
  — and opens the URL it gets back, on every open (preload, tune-in, resync),
  never cached: the URL carries the plugin's token, expires, and a `remux` stream
  lives only while its process does. `pluginPlaybackModes(engine)`
  (`lib/video/video_engine.dart`: `pair,remux` on an engine that can merge two
  sources, `remux` alone otherwise) travels as the `modes` query parameter, so the
  plugin answers the best picture the engine can open: a `pair` costs the host
  nothing, a `remux` costs a process. `single` is never asked for — a source's one
  muxed file can be far below the separated video track (measured: 360p against
  1080p on YouTube's) — but a plugin may still answer one and the player plays it.
  The engine that cannot merge (ExoPlayer on Android) must not prefer `single`:
  that reads as "cheapest" and costs the channel its resolution. Both engines merge a
  pair, each in its own way: `fvp` with mdk's `setExternalAudio` + `setAudioTracks`,
  *after* `initialize` (attaching first is silent), and the Android engine with its own
  Media3 player, because the `video_player` plugin it sits on opens one source per
  player (`client/android/app/src/main/kotlin/.../PairedVideos.kt`,
  `lib/video/exo_paired_playback.dart`). A `remux` stream begins where it was asked to and
  the player must not seek again; a `pair` and a `single` file begin at the item's
  own zero and are seeked by the player — `_entrySource` returns that as
  `startOffset`, which is also what the OSD adds back (`_playbackOffset`).
- **Who may change what about a plugin**: a paired device reads `/plugins` and
  `/plugin-sources`, saves a source's declared settings (`PUT .../settings`),
  and turns an installed plugin on or off or removes it (`PUT`/`DELETE
  /plugins/{id}`) — the device is the one that sees a broken plugin first, and
  those two are reversible and pull in no new code. **Installing stays with the
  admin** (`POST /plugins/{id}/install`, session only): it downloads a program
  from the registry and runs it on the backend. The client therefore never
  offers an install: a row for a plugin the backend lacks says who installs it
  (`client/lib/pages/plugins_page.dart`).
- The backend does not serve the bytes: it asks the plugin, rewrites the host of
  the URL to the address the client used (the port, path and token stay the
  plugin's) and answers `no-store`. That keeps "the backend never processes video"
  true — it hands out a link, it does not pipe or decode. A plugin that runs
  beside the backend listens on loopback by default and `PLAYHEADTV_PLUGIN_LISTEN`
  moves it.
- A plugin stream begins where the backend was told to start it, so the engine
  counts its position from that stream's own zero. Everything that reads a
  position has to add `_playbackOffset` back (the OSD does, through
  `osdPosition`); without it a viewer who tuned in 20 minutes into a program sees
  a clock stuck at the first seconds while the picture is right.
- Resolving is not free: each answer starts an extractor run and a remux on
  the host, so the client keeps a resolved url for `pluginStreamReuse` and drops
  it the moment an open with it fails, and a failing **plugin** preload backs off
  to `costlySourceRetryFloor` instead of the 1-2s a cheap source gets.
- Those answers live in `StreamCache` (`client/lib/cache/stream_cache.dart`),
  not in the player page, because `prefetchFirstChannel()` resolves the channel
  the app boots straight into *before* the first frame and the player must reuse
  that answer. The cache is keyed by item plus `streamPositionBucket` (2 s), and
  the position an answer was resolved for travels with it: a reused `remux`
  plays from where it was cut, and every read of its position goes through
  `_playbackOffset`. Never widen those two constants without re-checking that
  the OSD clock still matches the picture. Anything shared there is memory-only
  — the url carries the plugin's token and a remux dies with its process.
- A plugin-backed entry is played by its **catalog item id**, never by the source's
  own id (`entry.program.catalogItemId`, not `entry.id`, which is what a Jellyfin
  stream URL wants). And the play request is not a normal API call: it waits for an
  extractor to resolve the item and for the plugin to produce a first segment
  (9-12 s measured), so it uses `PlayheadApi.playResolveTimeout`, not the default
  10 s — with the default, every tune-in failed while the work was already done.
- **The backend image has to be able to run a plugin.** It is not distroless:
  `debian:bookworm-slim` with `ca-certificates`. A plugin is an arbitrary external
  program, and each of these was a real failure in order: `distroless/static` has no
  loader ("fork/exec ...: no such file or directory" for a file that is right there),
  `cc-debian12` still lacks `libz`, and a bare slim image has no trust store, so
  ffmpeg failed with "certificate verify failed" while the extractor worked (it
  carries its own). Keep the image able to start an unknown binary with TLS.
- A plugin listener bound to every interface reports `[::]:port` (or
  `0.0.0.0:port`) as its own address, which no player can open. The play route
  rewrites loopback **and** unspecified hosts to the address the client used; the
  plugin itself always advertises loopback with the real port.
- `media_source_id` is a queryable field (`internal/catalogsync/query.go`), so a
  channel can be built from a whole plugin-backed source: a collection whose query
  is `{"version":1,"all":[{"field":"media_source_id","op":"equals","value":"<id>"}]}`, a
  block with a `criteria` item (`amount.mode: "all"`) and a schedule with one
  `continuous` item. Listing 177 items by hand is not a programming decision.
- **No site-specific source code, ever.** Some sources (a video-sharing site,
  anything that needs an extractor) are not implemented here: they are
  external plugins, and the core only implements the host half — install,
  verify, run, JSON-RPC (`docs/PLUGINS.md`, `backend/internal/pluginhost`).
  A change that would put URL patterns, extractor logic or that site's name in
  the polling/decode path belongs in the plugin repo instead. This is a legal
  and store-publication boundary, not a style preference.
- No auth yet: every API handler runs under one fixed tenant
  (`api.DefaultTenantID = "default"`). Don't build real multi-tenant logic
  until the Auth roadmap item exists.
- A **device token** reads playback data and writes exactly one thing:
  declared plugin source settings (`GET /plugin-sources`,
  `PUT /plugin-sources/{id}/settings`). The settings a device may change are
  the ones the plugin's manifest declares (`config`, docs/PLUGINS.md) — the
  plugin names its own keys, the host never learns them, and a value of the
  wrong type or a key the plugin did not declare is refused. Everything else
  about a source stays on `/media-sources`, which is session-only. Don't move
  that route into `isDeviceOrSessionPath`'s broad cases to "make the client
  work": a settings screen is not a reason to hand a TV the authoring API.
- Catalog queries live in `collection`s: dynamic blocks, filler pools and
  criteria items reference one by `collection_id` and never carry an inline
  query. The old `criteria` columns are deprecated snapshots, read only for a
  row still held for review (`docs/ARCHITECTURE.md` "Collections").
- The EPG materializer (`internal/materializer`) expands
  `schedule_entry`/`block`/`filler_rule` into `epg_entry` rows via a
  background worker (full-window regeneration, rolling window of
  `PLAYHEADTV_EPG_WINDOW`, 48h by default — known v1 tradeoffs documented in
  `docs/ROADMAP.md`). `GET /epg` and
  `GET /epg/meta` just read the materialized `epg_entry`/`epg_revision`
  rows — don't duplicate schedule-expansion logic in the API layer, and
  don't reintroduce a "materializer doesn't exist yet" assumption.

## Web admin UI (`webui/`)

The authoring UI is served by the Go binary under `/admin/` and is a first-class surface: an
operator must be able to run every flow from a phone as well as from a desktop. It used to be
described as "desktop/mouse tooling by nature"; that is no longer true, and the layout rules below
are what keeps the claim honest (`docs/ARCHITECTURE.md` "Admin shell").

- **One navigation list, two renderings.** `NAV_ITEMS` in `components/Layout.tsx` is the only
  list of destinations: the `md:` sidebar renders it and so does the mobile drawer
  (`components/ui/sheet.tsx`). Never write a second literal navigation.
- **The shell owns the viewport.** `h-svh` on the shell plus `overflow-y-auto` on `main`; a long
  page scrolls its own column, so the sidebar never scrolls away and `main` needs `min-w-0` for
  that to hold. Below `md` the sidebar is gone and a top bar carries the drawer button.
- **`SaveBar` owns the save contract, and the two leave guards.** A page with unsaved edits renders
  `components/SaveBar.tsx` with `dirty`; the bar is fixed over the bottom edge (a `sticky` bar
  scrolls out of reach in the middle of a long form), and it is what blocks in-app navigation
  (`useBlocker`) and a reload (`beforeunload`). The route table is therefore a **data router**
  (`createBrowserRouter`, `src/router.tsx`) — `useBlocker` does not exist on `<BrowserRouter>`.
- **A 4xx is final.** `QueryClient` (`main.tsx`) retries only 5xx: retrying a not-found or a
  conflict turned every permanent error into seconds of "Loading…" before the same message.
- **Touch floor below `sm`.** The primitives carry it (`max-sm:min-h-11` on `button`, `max-sm:h-11`
  on `input`/`select`/`combobox`/`tabs`, `min-h-11` on a nav row), so a new screen inherits 44 px
  targets instead of re-deriving them. Don't add a per-page `size` just for a phone.
- **Focus is visible at 3:1.** `--ring` (`index.css`) is the foreground value because every
  `ring-ring/50` utility halves it; a light grey token fails the non-text contrast minimum.
- **A failed request has its own branch, and it is the only thing drawn.** `components/QueryError.tsx`
  is that branch: the reason (status and server message), a `Retry` that calls `refetch`, and
  `stale` when an earlier answer is still on screen. `Alert` inside it carries `role="alert"`, so
  the failure is announced. The body of a page is never rendered from a failed query — the guide
  used to print "Could not load the programming guide." above six rows claiming "No programming",
  and `/plugins` showed "No plugin installed" next to its own error. A read that fails must not
  look like an empty collection of things either: `FillerPoolItems` gets an `isError` branch for
  exactly that reason.
- **Validation belongs to the field.** `<form noValidate>` (never the native `required` bubble,
  which points at whichever control the browser picks), a `Field`/`FieldError` per input with
  `aria-invalid` and `aria-describedby`, every problem reported in one submit, a `*` on the
  required labels, and the message cleared the moment the value changes. The message goes under
  its field, not in the floating `SaveBar` — that bar carries the server's refusal.
- **Dialogs are forms, confirms, or nothing.** A form dialog passes
  `closeOnOutsideClick={false}` (a click on the backdrop must not throw away a typed draft; the X,
  Cancel and Escape still close it) and never closes silently while it holds something
  unrecoverable — the one-time device token blocks Escape until it is acknowledged. Every
  destructive action goes through `components/ConfirmDialog.tsx`: the title names the target, the
  action carries the verb and uses `variant="destructive"` (a neutral primary next to Save is
  indistinguishable from it), the pending label replaces the verb, and the server's refusal is
  shown in place. Focus returns to whatever opened the dialog (`lib/dialog_focus.ts`); Radix only
  knows the `DialogTrigger`, and most of these dialogs have none.
- **A table stays readable at phone width.** `ui/table.tsx` pins the first column below `md`
  (opaque, with a right border) so scrolling right for a row's actions never hides which row it is,
  and a `Table` with a `label` becomes a focusable, named scroll region. Pass `label` to every
  table — the alternative was six rows reading "…grid · Delete".
- **One formatter, one grid, one field list.** A timestamp goes through `lib/format.ts` (three
  screens used to render the same instant three ways, one of them with seconds and no zone); the
  guide is `components/GuideGrid.tsx` for both the guide page and a channel's own grid, so a
  daylight tint, the legend, the hidden-filler count and the ruler day labels cannot exist on one
  surface and not the other; and `lib/query.ts`'s `FIELDS` lists every field the server accepts
  (`internal/catalogsync/query.go`'s `queryFields`). A field the UI does not know is never
  substituted by `FIELDS[0]`: the row keeps its own name and saves unchanged, because the
  alternative silently rewrote a collection from `media_source_id` to `kind=movie`.
- **A page says how much trouble an action will be before it offers the action.** The block list
  and read carry `usage_items`/`usage_schedules` (the counts the schedule foreign key already
  knows), the delete dialog disables its action while they are above zero, and the backend answers
  `409` naming the schedules rather than a foreign-key `500`. `PageHeader`'s `breadcrumb` is
  optional so a top-level page never prints its own name twice.

## Client app structure (mosaic home, EPG, remappable controls)

- Routing is plain `Navigator.push`/`pushReplacement` with `MaterialPageRoute`
  — no named routes table, no `go_router`. Only a handful of static
  destinations (mosaic, player, settings, controls mapping), no deep-linking
  need, so a router package/named-routes table would buy nothing.
- No shared-state package (`provider`/`riverpod`/etc.) — `MosaicPage` does its
  own independent channel-list fetch and preview (a separate, lightweight
  `VideoPlayerController`, not the player's), and the EPG overlay lives
  inside `_ChannelPlayerPageState` (not a separate route) and reaches the
  player's methods directly (`_switchToChannelIndex`, `_epgOpenNotifier`) —
  there's no cross-page state to share, so a `ChangeNotifier` layer would be
  pure ceremony.
- `shared_preferences` (real singleton-backed store, not mockable in
  `integration_test -d linux` — so a suite run writes the store of the client
  installed on the machine that runs it; run the suites through
  `client/tool/e2e_desktop.sh`, which keeps it in a temp home) persists: last-watched
  channel id (`SettingsService.lastWatchedChannelId`, read once at boot by
  `_InitialRouteResolver` to decide mosaic vs. straight-to-player), a short
  MRU list of recent channel ids (mosaic tiles), and key binding overrides.
- Input goes through `enum InputAction` (`lib/input/input_action.dart`) +
  `KeyBindingsService.resolve(LogicalKeyboardKey)`, never a raw
  `if (event.logicalKey == ...)` check — `defaultKeyBindings` + a per-action
  override in `SettingsService`, remappable from Settings → Remap
  controls. Exception, deliberate: menu/grid focus movement (`MosaicPage`,
  the EPG grid's left/right time-navigation and up/down row navigation, the
  track picker's up/down and left/right) reads
  `LogicalKeyboardKey.arrowUp/Down/Left/Right` raw, bypassing `InputAction` —
  menu navigation is a different concept from the player's repurposed
  up/down-as-channel-switch semantics (`channelNext`/`channelPrevious`, which
  must never drive a menu: Up always moves visually up) and isn't something a
  user would sensibly remap.
  Hardware keys that mean the same thing as a default are aliases inside
  `resolve` (`selectKeyAliases`, `backKeyAliases`: the Android remote Back is
  `LogicalKeyboardKey.goBack`, never Esc), so every screen gets them for free;
  never compare against `defaultKeyBindings[...]` or a key constant in a page.
  `BackKeyGuard` (above the Navigator) consumes any Back a page left unhandled,
  so the platform default (finish the activity) can never skip the exit dialog;
  a new page that reacts to Back still handles it itself. It must **not** eat a
  Back while a dismissible popup route holds focus: the guard sits below
  `WidgetsApp`'s `Shortcuts`, so consuming the key there stops Flutter's own
  `DismissAction` and the dialog never closes (that is how "Clear the offline
  cache?" stayed open on Escape). `popupOwnsBack` is that rule;
  `test/back_key_guard_test.dart` pins both sides of it.
- A touch path calls the method the key path calls, never a second meaning, and
  an overlay a tap can open must be leavable by tap: the track picker picks on
  tap and closes on a tap outside, the dim level dialog has `-`/`+` and
  Cancel/Save, the update banner and changelog close on a tap. Buttons added
  beside a keyboard-driven dialog go inside `ExcludeFocus`, or they take the
  focus and Select activates them instead of doing what the dialog's own
  `Focus.onKeyEvent` does.
- The mosaic's tiles and their order are decided in `buildMosaicTiles`
  (`lib/mosaic_tiles.dart`, pure) and an arrow is `mosaicMove`
  (`lib/mosaic_nav.dart`): `MosaicLayoutMode.ring` is the television's twelve-cell
  frame, `list` is the phone's column with every channel and no cap. Don't put
  either decision back in `MosaicPage`, and don't add a third place that caps the
  tiles. On a phone the featured card is capped at 40 % of the height, every row
  is built eagerly (a row that is not built cannot hold focus) and a move scrolls
  the focused row into view; a tap is Select on that row.
- The mosaic's featured-tile preview plays whatever the channel is airing, from
  the offline cache: a media-server item as a plain url, and an item behind a
  plugin through the backend's play route, exactly as the player does (the url
  already begins at the position asked for, so the preview must not seek it).
  Resolving a plugin url costs the host a process, so the preview waits
  `mosaicPluginPreviewDwell` before asking — a visit that lasts a second (Back,
  then straight into another channel) starts nothing — and an item that cannot
  be resolved leaves the tile's placeholder instead of blocking the screen.
  Two guards belong to that preview and neither is cosmetic: the tile keeps the
  channel's art until the media position has moved past 200 ms (a texture
  composited before its first picture is a black rectangle, not a video), and
  `_repaintOnceThePictureIsThere` paints the page twice after `play()` — measured
  on the desktop client, the tile sat at mean luminance 4.6 (black) and opening
  the exit dialog, which repaints the route below it, made the picture appear at
  75.1, so the nudge does what the dialog did.
- The mosaic frame fills the screen height (`lib/mosaic_layout.dart`) and its
  focus moves spatially (`lib/mosaic_nav.dart`, pure: the opposite arrow returns
  to the origin, empty slots are skipped). Text, icons, paddings and focus rings
  are written as pixels at 1080p and scaled with the app-wide `UiScale`
  (`lib/ui/ui_scale.dart`, `context.ui(px)`, Settings override); a new screen
  uses it instead of fixed sizes (the EPG, track picker and update banner too;
  the EPG's preview slot is measured, not recomputed). A Settings choice
  ("Interface size") **multiplies** the automatic factor (85/100/115/130%) and
  never replaces it — an absolute factor is what made a 150% chosen on a 4K set
  draw a 1080p desktop at 150% of a 1080p layout. The old `ui_scale_override` key
  is deleted at startup. A choice is capped by `maxFitUiScale` so it cannot
  overflow the OSD; keep `uiScaleFitHeight`/`uiScaleFitWidth` in step if the OSD
  grows. The desktop window opens at 85% of its monitor's work area
  (`linux/runner/my_application.cc`), so the scale and the window size come from
  the same display. Never drive the scale through `setState` on the player page. A phone is a different **layout family**
  (`ClientFormFactor`, `lib/ui/form_factor.dart`): one factor per process,
  resolved at boot before the first page builds (bounded platform-channel call,
  falls back to `tv`) and never re-derived from a window resize; a desktop
  window of any size stays `tv`, which is what keeps every existing desktop suite
  and golden meaningful. Pages then pick a **metrics object** per family, never
  `if (isPhone)`. Touch is additive on a phone — it never removes a key path —
  and `context.uiTouch(px, min: m.minTapTarget)` applies Material's 48 dp floor
  after the scale (floor 0 on a television, so no television pixel moves). The
  television flag comes from `UiModeManager` **or** the store's own television
  features, and the size guard is only a fallback (500 dp): the lab's TV emulator
  is 960x540 dp logical and declares a touchscreen, so size or touch alone
  misclassifies it. Plan: `docs/PHONE_UI_PLAN.md`; design:
  `docs/ARCHITECTURE.md` "Client form factors".

- **The first-run screens are a layout family too**
  (`FirstRunMetrics`, `lib/ui/first_run_metrics.dart`): `ServerUrlPage`,
  `PairingPage` and `SetupPage` are the only screens a *not yet paired* install
  reaches, so the eight phone slices never touched them and a real phone found a
  65x35 dp "Continue" sized by its label. On a phone their actions take the
  content width with a 48 dp floor (`FirstRunAction`); on a television the
  metrics are a no-op and the buttons keep the intrinsic width they always had
  (`test/phone_first_run_test.dart` pins both halves). Their bodies are
  `FocusReveal` + `SingleChildScrollView` + `Column` for the same reason the
  Settings pages are.

- The channel OSD's design units live in `OsdMetrics`
  (`lib/ui/osd_metrics.dart`), one const object per layout family; `OsdMetrics.tv`
  must stay the literals the widget always used (the `osd_*.png` goldens prove
  it), and a phone-only change never gates on anything but those fields.
- **A list whose rows take focus builds all of them.** The settings-like pages
  (Settings, Diagnostics, Offline cache, Plugins, Remap controls) are
  `SingleChildScrollView` + `Column`, not a `ListView`: a row the viewport drops
  is a row the focus cannot come back to, and a shrink with a large interface
  size drops exactly the neighbours the next arrow needs (measured:
  `settings_navigation_visual_test`, `focus=...-tile lastRowRect=null`).
  `FocusReveal` (`lib/widgets/focus_reveal.dart`) keeps that row on screen when
  it takes focus and after a resize, and does nothing when the focused context
  has lost its render object. A lazy list is fine when its rows are not focus
  targets.
- A page-level wrapper that only catches Back (`Focus(onKeyEvent:)`,
  `KeyboardListener`) is non-focusable (`canRequestFocus: false,
  skipTraversal: true`), else it takes traversal focus past the last row
  (`docs/ARCHITECTURE.md` "Client logging", focus conventions); give the page an
  `autofocus` row instead.
- **6-button baseline**: every user-facing flow in the client (the web UI
  is the other surface: it is not D-pad driven, see "Web admin UI" below)
  must be fully
  operable with exactly six inputs — Up, Down, Left, Right, Select, Back —
  the common baseline of any D-pad remote (Mi Box, Android TV, Fire TV,
  Roku all ship this same minimal set). No action may *require* a key
  outside that set by default; on-screen icons/hints and toast feedback are
  affordances/confirmation only, never the only way to trigger something.
  Remapping an `InputAction` to an extra key (`KeyBindingsService`) is how a
  user with a richer input device (a keyboard, a remote with extra buttons,
  e.g. an old set-top-box remote with a dedicated subtitle/audio button)
  gets a shortcut — always optional convenience layered on top of the
  6-button path, never a substitute for it.
  - **Accelerator exception**: an action that only shortcuts an outcome
    already fully reachable via the 6-button path doesn't need a
    6-button-only UI of its own. `InputAction.digit0`-`digit9` (typing a
    channel number) is the reference case: no on-screen numeric keypad
    exists, and none is needed, because channel-by-channel switching
    (`channelNext`/`channelPrevious`) or opening the EPG and selecting a
    channel already reaches the exact same outcome with just the 6 buttons
    — digits are a bonus for desktop keyboards, remotes with a keypad on
    the back, or old remotes with number buttons, never a requirement. An
    accelerator exception only holds when (1) a 6-button-only path to the
    *exact same outcome* already exists and isn't itself broken, and (2)
    nothing is lost by never using it — no screen, feature or configuration
    becomes unreachable without it. If either condition doesn't hold, it's
    not an accelerator, it's a 6-button gap — fix the gap, don't document
    an exception around it.
  - **Definition of done** for any new client feature: before calling it
    complete, verify it's operable start-to-finish using only the 6
    buttons, with zero remapping — unless it's a declared accelerator per
    the exception above, in which case verify the *non-accelerator*
    equivalent path is the one actually exercised in testing.
- The dimmer (`lib/dimmer.dart`, `lib/widgets/dimmer_overlay.dart`) is a black
  layer, the last child of the player's `Stack`, driven by `Dimmer.active`/
  `Dimmer.level` notifiers (never `setState`). In OSD focus mode Select on its
  button toggles; while dimmed a level chip beside it opens the level dialog
  with Select. Holding Select is only an accelerator to that dialog. Both the
  level and the toggle are persisted, so a restart brings the picture back as
  the viewer left it (`docs/ARCHITECTURE.md` "Client dimmer").
- The watermark (`lib/widgets/watermark_overlay.dart`) is a pointer-transparent,
  never-focusable layer above the video and below the OSD, driven by
  `_watermarkNotifier` (set by `_syncWatermark` wherever `_currentIndex`
  changes, cleared on the gap slate and on a channel switch), never `setState`.
  The backend resolves it per entry; the client draws `program.watermark` and
  never decides inherit/disable (`docs/ARCHITECTURE.md` "Watermark").
- **A channel change is announced by the banner, not by the OSD**
  (`lib/widgets/channel_banner.dart`, corner and lifetime in Settings): a compact
  card drawn from the offline cache, so it is right before anything is opened.
  The OSD stays what Select opens — and it works while a channel loads, because
  it is described from the guide (`_pendingSubject`), not from a controller. The
  change itself waits `Channel switch delay` (3 s by default) with the previous
  picture still on screen; the load starts when the delay ends. Do not try to open
  the next channel *behind* the old picture: keeping two controllers alive across
  the switch wedged fvp/libmdk's frame pipeline right after a live
  `setAudioTracks` (`track_selector_persistence_test` hangs in its own `pump`),
  paused/unrendered/third-layer alike — see ARCHITECTURE "Channel change". A second press
  inside the window only moves the target: that is the debounce, and it is why
  surfing costs the media server nothing.
- The guide's channel column leads with the logo (fixed 96x48 slot), the number
  small above the name, and the channel on air carries a tint plus a 4 px accent
  edge; opening the guide centres it (`_centerRow`, clamped at the ends). The
  details panel draws the backdrop behind a dark gradient, both logos, and the
  chips (year, rating, codec, `AAC Stereo`, length, score) over the synopsis,
  whose box keeps a fixed height on purpose (the panel must not resize as the
  focus moves).
- The OSD's progress bar draws `PlaybackState.bufferedUntil` as the segment
  behind the playhead: a freeze with a full buffer is a decode problem, one at
  the edge of the buffer is the network. An engine that cannot report a buffer
  keeps the plain bar.
- The OSD never describes a filler: for a hidden-kind entry on air it shows the
  program the guide attributes it to, over that program's displayed span
  (`lib/osd_subject.dart`, same `buildGuideCells` rule as the EPG).
- A channel logo is an uploaded image (`PUT /channels/{id}/logo`, bytes on the
  `channel` row, served at `GET /channel-logos/{image_id}/image` and readable
  with a device token) drawn **in place of the channel name**: `number [logo]`
  in the guide's channel column, the logo instead of the name in the OSD header
  (which drops its leading guide-art badge there), and on the mosaic the logo
  instead of `number — name` — one builder, `channelTitle` in
  `lib/widgets/mosaic_frame.dart`, used by the placeholder of a tile with no art
  and by the phone column's rows (where the number column and the name go, and
  what is on air stays). The tile's art is never replaced: a logo stands in for
  the name, not for a picture; a channel without a logo keeps the text. **The
  featured tile is the exception and draws no logo at all** (`featuredLabel`
  never calls `channelTitle`): it is the one cell with a picture in it, it keeps
  the name on its plate, and the mosaic's preview over that picture is the least
  reliable surface in the client. `ChannelLogo`
  (`lib/widgets/channel_logo.dart`) resolves it through the art cache — the
  syncer prefetches one file per channel with the device token — and a channel
  without one keeps the text name; a logo that cannot be loaded falls back to
  the name, never to an empty space. Reach for `channelLogoUrl(channel)`
  instead of building the URL by hand, and keep the widget findable by a stable
  key (`epg-channel-name-<id>`, `osd-channel-name`). See
  `docs/ARCHITECTURE.md` "Channel logo".
- The player hides the system bars (`SystemBarsController`,
  `lib/services/system_bars.dart`, driven from `initState`/lifecycle/`dispose`
  only) and, because they are hidden, its own surfaces read
  `MediaQuery.viewPaddingOf` — never `paddingOf`, which reports zero there. A
  cutout or gesture handle then cannot eat the OSD clock, the always-on clock or
  the guide's header. Insets are zero on a television and on the desktop, so a
  television golden must not move: check that before blaming a font.
- The player's touch surface is `PlayerGestureLayer`
  (`lib/widgets/player_gestures.dart`): tap = show/hide the OSD, horizontal
  fling = channel, swipe up = guide. It is a `Positioned.fill` child of the
  player's Stack **above the video and below the OSD/spinner/error/guide**, and
  that ordering is load-bearing (a widget test pins it). Each callback calls the
  same page method the key path calls; a new gesture must not invent a second
  meaning for an outcome that already has one.
- The always-on clock (`lib/clock.dart`, `widgets/clock_overlay.dart`) is the
  OSD's time kept on screen with the OSD closed: top-right, above the dimmer
  and the guide. It steps aside while the OSD or the guide is open (they draw
  their own), and its opacity and size are Settings choices
  (`clock_opacity_percent`, `clock_scale`) seeded into `ClockOverlaySettings` at
  boot like `Dimmer.level`. Never drive it with `setState` on the player page.
  See `docs/ARCHITECTURE.md` "Client always-on clock".
- `select`'s default binding is `Enter` (not `I`). The channel OSD
  (`lib/widgets/osd_overlay.dart`) has three states, read off
  `_osdVisibleNotifier`/`_osdArmed`/`_osdFocusNotifier`: merely *displayed*
  (auto-show at channel start/switch — Up/Down still switch channel),
  *armed* (opened by `select` with the OSD hidden) and *focus mode*. From
  armed, the next raw arrow enters focus mode and is applied as the first
  focus move, while a second `select` instead opens the full EPG. In focus
  mode the raw arrows (not remappable) move focus across the CC/audio
  buttons and the "Channels" section (recently watched channels, `Down`
  reaches it), `select` activates the focused one — CC and audio each open
  their own single-panel track picker, a channel card switches to it — and
  `back` hides the OSD. Controls with no behavior yet are dimmed and skipped
  by focus. Focus mode ends whenever the OSD hides. `back` (`Esc` by
  default) closes the EPG if open, hides an armed OSD, and otherwise goes to
  the mosaic. On the mosaic `back` opens the "Exit Playhead TV?"
  dialog (Cancel focused; `AppExitController` tears down, then `AppExit`
  terminates, never a direct `exit()`): the player never exits directly.
  `InputAction.trackSelector` has no default binding anymore (optional
  accelerator; opens the two-panel picker).
- The client reads `GET /epg?group_tail=1` (enriched entries, a tail as one
  item carrying its clips, see `docs/ARCHITECTURE.md`) and never looks up
  catalog items per entry: titles, source ids and art tags come with the entry
  (`EpgEntry` in `playhead_api.dart`; every enriched field is optional and
  `PlayheadApi.resolveCatalog` is the bounded, cached per-id fallback for a
  backend that lacks them). What it KNOWS (`_known`) is fetched in
  `epgFetchWindow` slices as it plays; what it holds ready (`channel`, the
  working set) is the program on air plus `AppConfig.workingSetSize` programs
  (default 5), topped up by `_expandWorkingSet` after every item change. A
  program is one guide item and may be several playable units (`ChannelEntry`):
  a grouped tail is one program, one unit per clip, announced once by the OSD.
  Don't reintroduce a per-entry `getCatalogItem` loop or load the whole window
  into `channel` up front.
- Everything behind the video (letterbox bars, loading screen, crossfade, gap
  slate) is pure black: the player `Scaffold` sets
  `backgroundColor: playerBackgroundColor` statically (not the dark theme's
  grey scaffold color, and never via `setState`).
- The display is kept awake while the player plays a channel
  (`lib/services/screen_awake.dart`: `ScreenAwakeController` policy over the
  `ScreenAwake` interface, `wakelock_plus` underneath; toggled from
  `_startChannel`, `didChangeAppLifecycleState` and `dispose`, never
  `setState`). Released on leaving the player and when the app is hidden; the
  mosaic's decorative previews never hold it. On Linux it calls the
  `org.freedesktop.ScreenSaver` D-Bus service (`dbus` package; needs a session
  bus and a desktop that serves it: GNOME, KDE, Xfce, ...) and falls back to
  `wakelock_plus`'s portal path; without either it is a silent no-op. Don't
  swap it for the portal alone: on GNOME/X11 that call is accepted but creates
  no inhibitor.
- Nothing plays while the app is not visible. On `hidden`/`paused` the player
  tears the channel down through the channel-switch path
  (`_suspendPlayback` -> `_switchToChannelIndex(load: false)`: timers, preload,
  gap hold and both controllers) and the mosaic drops its preview; on `resumed`
  the channel is reloaded at the point the guide has reached. `inactive` (focus
  lost, window still visible) keeps playing. A hidden app draws no frames
  (`framesEnabled` is false), so a teardown must never wait on `endOfFrame`
  without a bound, and a test cannot wait with `tester.pump` while hidden
  (`integration_test/app_background_test.dart`).
- While a channel loads (boot or switch) the player shows a centered spinner
  instead of a status card; errors keep the plain status card. Each
  `VideoPlayback` is tuned with the read-ahead window
  (`playbackBufferMinMs`+`playbackBufferMaxMs` in `main.dart`, mdk's `buffer`
  property in `FvpVideoEngine.tune`): playback
  waits for the min and the demuxer reads ahead up to the max, to ride out
  bursty latency from network-backed libraries. A min above the remaining
  length of the 8s integration-test clips stalls their channel load — keep
  it small.
- The guide's design units live in `GuideMetrics` (`lib/ui/guide_metrics.dart`),
  one const object per family, never module constants in the overlay:
  `GuideMetrics.tv` must stay the numbers the overlay has always used (the
  television goldens prove it). The phone shows 90 minutes in a 72 px channel
  column, because the grid is proportional — at television numbers a half-hour
  cell is 24 dp wide on a 360 dp screen. Touch: a tap on a program focuses it and
  tunes only if it is on air, and a horizontal drag pans the axis (bounded like
  the arrows, unanimated while the finger is down).
- The full-screen EPG (`lib/widgets/epg_overlay.dart`) is a `Stack` overlay
  inside the player's own `build()`, gated by `_epgOpenNotifier` — never a
  separate route. This is what lets the active channel's video thumbnail
  inside the EPG reuse the exact same `VideoPlayerController`s already
  playing (just resized into a corner via `AnimatedPositioned`), instead of
  creating a second video surface — see the GL-texture gotcha below for why
  that distinction is load-bearing, not just tidiness.
  The live preview is a window **inside the details panel**, not a hole in a
  corner: the panel reserves a 16:9 slot at its right
  (`GuideMetrics.detailsPreviewHeight`, zero on a phone), the overlay measures it
  (`EpgOverlay.previewRect`) and the page shrinks the video into the same
  rectangle (`_epgPreviewRect`), so the geometry has one source. Both the guide's
  backdrop and the panel's are clipped with that rectangle cut out
  (`HoleClipper`), and the panel computes its hole from its own constraints so
  painting never feeds back into layout — a hole placed by the body's position
  would move the body, which moves the hole (`docs/ARCHITECTURE.md` "Guide
  display"). Do not put the preview back in a corner.
  The grid inside it is responsive: a fixed 3h visible span
  (`_visibleSpan`) with pixels-per-minute derived from the available width on
  every build, a sticky time header (tick every 30 min), a "now" line
  refreshed by a timer, rows of fixed height in a vertical `ListView` that
  follows the focused row, and horizontal scrolling kept as one animated
  offset in minutes (not `Scrollable`s) so header, rows and now line stay
  aligned. Up/Down from a live program (its displayed span covers now) land on
  the adjacent row's live program (`guideVerticalTarget`) and set the anchor to
  now, so repeated moves track the on-air column; from a non-live program, or
  when that row has no live cell, they pick the program covering the focus's
  time anchor in the new row (Left/Right re-anchor on the new cell); moving right past the loaded window reads more of the offline
  cache (up to its window, `ScheduleCache.window`: the smaller of the
  backend's `window_ms` and the client limit). All of this state lives in
  `EpgOverlayState`, never in `_ChannelPlayerPageState`.
  The grid draws `GuideCell`s (`lib/epg_guide.dart`, mirrored by
  `webui/src/lib/guideDisplay.ts`), not raw entries: only `program` and
  `fallback` entries get a cell, and the time of hidden preroll/midroll/
  postroll/tail entries is attributed to a neighbouring program (see
  `docs/ARCHITECTURE.md`). Navigation, focus, "live" and the details panel
  all work on the cells, so focus never lands on a hidden entry; the OSD
  "Up next" line skips the same kinds. Keep the two implementations and
  their unit tests in sync.

## Client platform ports (domain in plain Dart, edges behind ports)

Design and rationale: `docs/ARCHITECTURE.md` "Client platform ports"; roadmap
issue #188. What to keep in mind when touching `client/`:

- The domain (sync, EPG reads, channel switch, pool/crossfade, playout state) is
  plain Dart. What needs the OS is a port in `lib/platform/ports.dart` (plus
  `ScheduleCache`, `ArtStore`, `LogSink`, `SessionMarker`, `ScreenAwake`,
  `AppWindow`, `AppExit`, `PlaybackCapability`) reached through
  `Platforms.current` (`lib/platform/platform.dart`).
- Native implementations live in `lib/platform/platform_io.dart` and
  `lib/platform/io/` (SQLite store, file art cache, file log sink, config file,
  `/proc` sample, perf trace file, update state, session marker, D-Bus/wakelock,
  method channels). The native video engines (`lib/video/{fvp,exo,mdk,controller}*`)
  and the native update machinery (`lib/update/{app_update,download_io,install_layout,install_target,updater}.dart`)
  plus `lib/log/{log_file,log_location,log_setup}.dart` are the rest of the
  allowlist. `createPlatform()` selects `platform_io.dart` or `platform_web.dart`
  (web roadmap #188: the browser composition compiles, capabilities a browser
  lacks are absent, the schedule and art stores are the IndexedDB implementations
  of #190/#191 and the web video engine is `WebVideoEngine` over `<video>`,
  #192).
- **No domain file (`lib/` minus the allowlist) imports `dart:io`, `dart:ffi`,
  `dart:isolate`, `dart:js_interop`, `package:sqlite3`, `package:fvp`,
  `package:video_player*`, `package:path_provider`, `package:dbus`,
  `package:idb_shim` or `package:web`, nor a platform implementation
  (`platform_io.dart`, `platform/io/...`, `platform/web/...`).**
  `client/test/platform_boundary_test.dart` fails the suite when one does and
  checks the allowlist matches the files that actually import a platform
  package; add a new platform implementation file there.
- Adding an edge: define the small port where it is consumed (`ScreenAwake`,
  `AppWindow`, `AppExit` are the model), implement it under `lib/platform/io/`,
  return `null` / a capability where a platform lacks it instead of empty
  methods, add a fake for tests, and wire it in `IoPlatform` (and the web branch
  when it exists). Do not create a port for `http`, `shared_preferences`,
  `crypto`, Flutter widgets or timers: they are already portable.
- Domain tests do not need disk or FFI: `Platforms.install(fake)` (restore
  `null` in teardown), `MemoryScheduleStore`/`ScheduleModel`
  (`lib/cache/memory_schedule_store.dart`; `test/support/memory_schedule_store.dart`
  only re-exports it) and `test/platform_ports_test.dart` (a full sync with the
  in-memory store and no `dart:io` import in the file).
- Web branch check: `flutter build web --release -t tool/web_platform_check.dart --output <dir>`.
  The real web target lives in `client/web/` (`index.html`, `manifest.json`,
  favicon/icons from `brand_icons.py`); build it with
  `client/tool/package_web.sh <version> [out]`, which passes
  `PLAYHEADTV_CLIENT_VERSION`, `--pwa-strategy=none` and
  `--no-web-resources-cdn`. `flutter build web` adds `web/**` to
  `client/analysis_options.yaml`; revert that file before committing.
- **Web schedule store (#190).** `lib/platform/web/indexeddb_schedule_cache.dart`
  implements `ScheduleCache` over IndexedDB (`idb_shim`): schema version =
  `scheduleCacheSchemaVersion` (a database of another version is recreated
  empty), stores `meta`, `channels`, `entries` (keyPath `[channel_id, id]`,
  index `by_channel_time` on `[channel_id, start_at, end_at]`), `channel_sync`;
  all reads are answered from the in-memory `ScheduleModel`
  (`lib/cache/memory_schedule_store.dart`, shared with `MemoryScheduleStore`,
  which also lives there). `applySnapshotInBackground` runs the pure rules on a
  fork, writes the net row changes and the requirements record in one
  transaction, and only then swaps the live model (a failed write keeps the
  previous copy). `platform_web.dart` asks for persistent storage
  (`navigator.storage.persist()`, best effort) and falls back to
  `MemoryScheduleStore` when IndexedDB cannot be opened.
  The store contract lives in `test/support/schedule_store_contract.dart` and
  runs against SQLite (`test/schedule_store_contract_sqlite_test.dart`),
  IndexedDB on idb_shim's memory factory (`test/web_schedule_store_test.dart`)
  and the browser's real IndexedDB (`flutter test --platform chrome
  test/web_schedule_store_chrome_test.dart`, the CI step). The web store must
  not import `dart:io` or be imported from domain code. Benchmark (48 h, 52
  channels, 59.9k entries): `flutter test --platform chrome
  test/bench/web_schedule_store_bench.dart` (numbers in
  `docs/ARCHITECTURE.md` "Web schedule store").
- **Web platform services (#191).** `platform_web.dart` composes the browser
  ports: the art cache on IndexedDB (`platform/web/indexeddb_art_store.dart`;
  metadata is loaded on open, bytes are read by the image provider when drawn,
  LRU cap, `MemoryArtStore` fallback), a bounded in-memory log ring
  (`lib/log/memory_log_sink.dart`, `Log.ring`, shown by Diagnostics; the
  browser console mirror is on), config from `lib/config/web_config.dart`
  (localStorage `playheadtv_config` JSON plus a URL-query whitelist with type
  coercion), the device name `browser-<8 hex>` kept in localStorage
  `playheadtv_device_id`, and the Screen Wake Lock when `navigator.wakeLock`
  exists. No resizable window, no in-app exit, no updater (`releaseSource` and
  `readState` null), no process counters or log file: those are reported as
  absent, and the UI hides the full-screen row, the mosaic exit dialog and the
  diagnostics file bundle. The real client compiles and boots (the video engine
  is the next bullet). Chrome tests: `test/web_platform_chrome_test.dart` (CI
  browser step); the web service files are in the `platform_boundary_test.dart`
  allowlist.
- **Web target and keyboard (#194).** `client/web/` carries the PWA shell
  (title/meta/theme, manifest, icons generated from the wordmark). There is no
  service worker: the build uses `--pwa-strategy=none`, the script removes the
  unregistered `flutter_service_worker.js`, and a reload always fetches the
  current build. On a browser `resolveFormFactor` passes the web platform as
  mobile so a narrow viewport uses the phone layout and a wide browser viewport
  uses the desktop-web layout (variant E adaptation); native desktop stays tv.
  Keyboard: arrows/Enter/digits are the same actions as a remote; Backspace is
  in `backKeyAliases` and acts as Back outside text fields — `isTextEditingFocused()`
  in `lib/input/input_action.dart` keeps it editing the focused field (page
  `resolve` and `BackKeyGuard` both ignore it there). The browser tab has no
  window/exit/update/file controls: Settings hides the full-screen and video
  engine rows, Diagnostics shows the log ring, the mosaic Back is a no-op and
  no update overlay appears; Plugins remains reachable because it only calls
  the backend with the device token (install stays session-only). Chrome smoke:
  `flutter test --platform chrome test/web_boot_chrome_test.dart` boots
  `main()` to the first screen; VM tests `test/backspace_text_edit_test.dart`,
  `test/web_capabilities_test.dart`, `test/select_key_aliases_test.dart`.
- **Web playback parity (#195).** Browser differences go through
  `PlaybackCapability`/`VideoEngine`, not `isWeb` in `main.dart`:
  `MediaCapabilityProbe` refuses MKV and AC3 before `_createControllerOnce`
  builds a player and logs `Log.info('codec', 'browser cannot play ...')`; the
  main path shows `UnplayableNotice` and resumes at the next programme;
  `WebVideoPlayback.open` maps `MEDIA_ERR_DECODE`/`MEDIA_ERR_SRC_NOT_SUPPORTED`
  to `UnsupportedMediaException`. `WebVideoPlayback.tracks` is
  `MediaTracks.none` so the OSD has no CC/audio controls; `DiagnosticsPage`
  shows `Video engine` and `Player capabilities` rows from `videoEngine`/
  `playbackCapability` (tests in `test/web_parity_chrome_test.dart`), and the
  debug overlay shows `ProcessStats.available == false` ("not available here")
  on the browser while frame timing/stall detection still run.
- **Web video engine (#192).** `lib/video/web_playback.dart` wraps one
  `HTMLVideoElement` (`package:web`, a Flutter platform view registered by
  `buildView`); `lib/video/engines_web.dart` exposes `WebVideoEngine` through
  the conditional import in `video_engine.dart` (`engines_native.dart` on
  native) and keeps the native class names as aliases. A playback can be
  repointed and parked, so `PlaybackPool` reuses the element; `open` waits for
  `loadedmetadata`, maps media errors (codes 3/4) to `UnsupportedMediaException`
  and the rest to `StateError`; state reads live `currentTime`, `duration`,
  `buffered`, `videoWidth/videoHeight`, `ended`, `getVideoPlaybackQuality()`
  (dropped frames; audio underruns unknown); `tracks` is `MediaTracks.none`, so
  the OSD hides the track buttons; unmuted autoplay held by the browser
  (`NotAllowedError`) is retried on the next pointer/key gesture, while a play
  interrupted by the platform view leaving the document (`AbortError`) retries
  by itself once the element is connected; a 500 ms watchdog resumes a paused
  element and reloads the source when `currentTime` stops advancing with media
  ready, so a visible frame is never treated as proof of playback. Browser
  capability answers come from
  `lib/platform/web/media_capability_probe.dart` (`MediaCapabilityProbe`):
  `lib/platform/web/media_capability_format.dart` maps the catalog's ffprobe
  names (`h264`/`aac`/`mp4`, refusing `mkv`, AC3/EAC3/DTS, unknown or missing
  metadata = unknown; WebM VP9/Opus acceptable), then
  `navigator.mediaCapabilities.decodingInfo` is asked and `video.canPlayType`
  is the fallback; the answer is cached per full shape. `PlaybackCapability`
  gained `maxConcurrentDecoders` (native 2; web probe 2 after desktop Chrome was
  measured playing two elements at once, 0 frames dropped). When it is 1 the
  player skips the preload timer and `_resumeAt` parks the old element before
  opening the next (hard cut at the programme boundary); with 2 the pool
  preloads and cross-fades. The mosaic preview asks the same probe before
  creating its decorative player. The route ladder
  (`lib/video/playback_plan.dart`) is local-first: direct, local MKV remux
  (`PlaybackCapability.offer`; web probe offers it when the FFmpeg bridge is
  present and the item is MKV with H.264 video; the worker copies the video and
  converts only audio, falling back to full local transcode if MSE rejects it),
  local FFmpeg transcode, server transcode only if the source allows it, then
  the unplayable notice. The runtime WebCodecs probe
  (`web/webcodecs/playhead_webcodecs_probe.js`,
  `lib/platform/web/webcodecs_probe.dart`) measures decode/encode support at
  boot and the web bundle's static route must include `/webcodecs/*`. Chrome
  tests: `test/web_media_capability_chrome_test.dart`,
  `test/web_webcodecs_probe_chrome_test.dart` and
  `test/web_video_engine_chrome_test.dart` (CI browser step; real MP4 fixture
  in `test/support/web_video_fixture.dart`). The page-side transcoder
  (`client/web/ffmpeg/playhead_transcoder.js`) aborts pending range fetches on
  session dispose, caches the parsed MKV index across sessions (8-entry LRU,
  5 min TTL), and stops its cluster scan at the first audio track present; keep
  that cancellation on every new await. A window with no later keyframe is
  marked `eof`; the Dart pump (`web_playback.dart` `_pumpTranscode`) must stop
  after appending it (and when a window does not advance the timeline) or a
  short clip loops fetching the tail forever. The pure planner runs in CI with
  `node client/test/transcoder_window_test.cjs`; keep `buildMkvWindow` free of
  DOM globals beyond the guarded `window`/`document` shims. VM tests in
  `test/media_capability_format_test.dart`, `test/playback_plan_test.dart` and
  `test/webcodecs_capability_test.dart`; `lib/video/web_playback.dart`,
  `lib/video/engines_web.dart` (via `web_playback.dart`),
  `lib/platform/web/media_capability_probe.dart` and
  `lib/platform/web/webcodecs_probe.dart` are in the platform allowlist
  (`dart:ui_web` added to the banned import regex).

## Client offline cache (offline first, excluding the video flow)

Design and rationale: `docs/ARCHITECTURE.md` "Client offline cache". What to
keep in mind when touching `client/`:

- The player, the EPG grid, the mosaic and channel switching read the local
  schedule store (`ScheduleCache` in `lib/cache/schedule_cache.dart`; SQLite on
  the native clients, `lib/platform/io/sqlite_schedule_cache.dart`) and NEVER
  call the backend for schedule data; only `ScheduleSyncer`
  (`lib/cache/schedule_sync.dart`) does.
- The boot does not put anything of the sort on the way to the picture: the
  offline runtime is opened in `main()` (prewarmed, only for a configured
  install) and the first channel's plugin resolve is started before `runApp`
  (`prefetchFirstChannel`), so both overlap the engine start and the first
  frame instead of following it. Measured table in `docs/ARCHITECTURE.md`
  "Client boot"; don't add a new `await` in front of `runApp` or of
  `_startChannel` without one. `OfflineRuntime.ensure()` is the one shared instance (cache, art
  cache, syncer, `PlayheadApi`); a new reader asks it, it does not build its
  own `PlayheadApi`.
- A failed refresh (backend down, `401`/`403`, any status) must leave the cache
  untouched. Only a schema-version bump (`scheduleCacheSchemaVersion`: bump it
  whenever the tables or the stored entry JSON change shape) or the explicit
  "Clear cache" action empties it. Don't add a wipe on an error path.
- Anything the client reads from the backend at runtime needs a cached copy and
  a graceful fallback when absent (channels: cache; stream rules:
  `StreamPreferencesService`, never caching "unreachable" as an answer).
- The syncer's `GET /epg` starts at the top of the previous hour on purpose, so
  the body and its `ETag` stay the same for the whole hour and an unchanged
  guide is a `304`. A `start` of "now" would make every refresh a download.
- `whenComplete(() => map.remove(key))` deadlocks when `map[key]` is the very
  future being completed (the callback's returned future is awaited): use a
  block body (see `ArtCache.fetch`).
- Reconcile after a refresh (`_reconcileWithCache` in `main.dart`): reload the
  channel when what is on air changed (the "applies it like a grid reset"
  rule), otherwise replace only the programs after the one on air, in place.
  The in-place path leaves `channel[0..current]` untouched (timers and
  controllers hold indexes into it) and is skipped while a preload or gap hold
  is parked.
- The exhausted-cache fallback is the client's own setting
  (`SettingsService.exhaustedBehavior`, default loop). It only applies when the
  backend was just asked and could not be reached (`_backendUnreachable`); a
  reachable backend with nothing scheduled keeps the "nothing more scheduled,
  retrying" behavior.
- In the integration harness: `AppConfig.overrideForTest` resets the shared
  runtime and gives every call its own temporary cache directory (pass
  `cacheDir:` to reuse one across boots, as a cold-start test does);
  `BackendFixture.stopServer()`/`restartServer()` take the backend down and up
  on the same address and data (it runs as a built binary, not `go run`);
  `RequestProxy` records `If-None-Match` and statuses and can answer a forced
  status. The media-server fixture also serves a tiny image for
  `/Items/<id>/Images/...`.
- Key events and OS window focus: when another window takes OS focus from the
  test app (a terminal, a notification), Flutter drops primary focus to the
  root scope and the player page's `KeyboardListener` stops receiving keys
  ("Enter did not show the OSD"), although `HardwareKeyboard` still sees them.
  It is deterministic, not load-related. Suites send keys through
  `pressKey` / `ensurePlayerFocus` (`integration_test/support/key_focus.dart`),
  which re-request the player's node when focus fell to a scope; use them
  instead of `tester.sendKeyEvent`, and call `ensurePlayerFocus` before a raw
  `sendKeyDownEvent`. The app itself re-requests focus on
  `AppLifecycleState.resumed` (`didChangeAppLifecycleState` in
  `_ChannelPlayerPageState`, no `setState`; `focus_lifecycle_test.dart`).
  GUI suites still need a desktop where nothing else takes focus while they
  run, and only one `flutter_tester` at a time.
  Driving the *app itself* on a headless display (a manual pass against a real
  backend, not a test) needs one more thing: a window manager. Xvfb alone leaves
  every window unfocused, so the app draws and plays but no key press reaches it
  — pointer clicks included, and `xdotool key --window` is worse (GTK ignores
  synthetic XSendEvent). Any WM fixes it; where none is installed, a ~50-line
  one that only maps windows and sets `_NET_ACTIVE_WINDOW` is enough. Pinning
  the channel in the config file (`playhead_channel_id`) covers the read-only
  half of such a pass with no input at all; the log at
  `~/.local/state/playheadtv/playheadtv.log` (level debug) carries `channel on
  air <n>ms` and `item <id> resolved by "<plugin>" in <n>ms`, which is the
  measurement, not an impression.
  Without a desktop, run a suite under `xvfb-run -a -s "-screen 0 1920x1080x24"`
  (the default 640x480x8 screen makes the app fail to start) with
  `CUDA_VISIBLE_DEVICES=-1`: on hosts with a proprietary NVIDIA driver, mdk
  probes the `CUDA` decoder first and segfaults on the raster thread under Xvfb,
  which shows up only as "did not complete" / "Test process is no longer
  needed". A second, software-GL cause of the same symptom: libmdk's
  `VideoShader::update` reads freed memory on the raster thread when Mesa's
  shader disk cache is cold, so the second app boot of a process dies at its
  first channel switch. Run with a warm, persistent `MESA_SHADER_CACHE_DIR` (a
  throwaway `$HOME` has none; `run_gui_suites.sh` keeps one in a volume and primes
  it) and never turn the cache off.
  `client/tool/run_gui_suites.sh [-j N] [suite ...]` runs suites headless, one
  container each, with all of that preconfigured and no shared OS focus (so the
  focus-stealing problem above does not apply); see `docs/ARCHITECTURE.md`
  "Headless GUI suites in containers". It does not replace a manual desktop pass.
- Fixtures: a manual block defaults to list_mode `repeat` and loops its items
  to the end of the window, so a fixture block with a short item list fills the
  whole window with repeats (hundreds of entries). Create fixture blocks with
  `list_mode: "once"` (`BackendFixture.createBlockWithItems` does) unless the
  test is about repeating.
- Keep each real-boot budget in mind: `offline_playback_test.dart` (1 boot),
  `offline_coldstart_test.dart` (2), `offline_reconcile_test.dart` (2),
  `offline_exhausted_test.dart` (2), `settings_offline_test.dart` (1).

## Plugin settings in the client

A plugin declares the settings its sources take (`config` in its manifest,
`docs/PLUGINS.md`), and the client's Settings -> Plugins draws the screen from
that declaration (`lib/widgets/plugin_source_settings_dialog.dart`): it knows no
plugin's keys, and a new plugin gets a settings screen without a line of client
code. `Settings -> Plugins` lists one row per plugin source whose plugin declares
anything; a `choice` cycles through the declared values, a `bool` toggles,
`number`/`text` open the keyboard, and each change is written immediately (a
form with a Save step has to define what a half-filled form means, which is worse
on a remote than an immediate write). The write goes to
`PUT /plugin-sources/{id}/settings`, the one route a device token may write, and
the backend checks every key against the plugin's declaration and every value
against its declared type — so the screen cannot store something the plugin
cannot read back. Two rules learned here: keep the focused row focusable while it
saves (a disabled `ListTile` is not focusable, so the focus fell away and the
next Select went nowhere — the whole dialog stopped responding after one change),
and keep one `FocusNode` per row so the focus stays put across the rebuild.

## Logging

Design: `docs/ARCHITECTURE.md` "Client logging".

- Client code logs through `Log` (`lib/log/log.dart`, pure Dart), with a
  component tag; never `print`/`debugPrint`. The backend uses
  `internal/logging` (`logging.Errorf/Warnf/Infof/Debugf`) instead of `log.Printf`.
- Never put a secret (API key, device token, `Authorization` value) in a message,
  even though the logger redacts the known ones. `error` and `warn` carry no media
  titles or file paths; `info` and below may carry opaque ids, channel numbers and
  timings.
- Logging only observes: it must not change behavior, add a `setState`, or block
  the UI/raster threads. A message built at a hot call site is a
  `String Function()` so it is only built when the level is on.

## Releases and updates

Design: `docs/ARCHITECTURE.md` "Releases and updates"; steps: `docs/RELEASING.md`.

- `buildinfo.APIVersion` (backend) and `minSupportedApiVersion`/
  `maxSupportedApiVersion` (`client/lib/update/compat.dart`) are the
  compatibility contract; bump the API version only for a change an older client
  cannot cope with. Never compare release versions for compatibility.
- The updater (`client/lib/update/`, `client/tool/updater.dart`) is pure Dart
  (no Flutter imports: it is compiled with `dart compile exe`) and reads the
  release assets by name (`clientPackageName`/`clientChecksumsName`); the
  packaging script and the release workflow must keep producing exactly those
  names. It must never throw to its caller or block the app from starting.
- The launcher (`client/packaging/linux/playheadtv`) stays minimal: every
  update decision belongs in the Dart updater, and the script only runs it,
  falls back to `previous` and *supervises the app* — it runs the app as a
  child instead of `exec`ing it, so a process killed by a signal (the native
  video engine can die on a teardown/create race) is reported to the user and
  restarted a bounded number of times instead of vanishing silently. The
  AppImage entry point (`packaging/appimage/AppRun`) does the same.
  `client/tool/test_launcher.sh` tests both and `install.sh`.
- **The updater runs in two halves, and only the local one is on the boot
  path**: `preflight` (roll back an update that never confirmed itself — a
  symlink swap) runs before the app; `prepare` (the release check, download,
  verify, swap) is started in the *background* right after the app starts, so
  its measured 0.65-0.9 s round trip (budget 120 s) is not in front of the
  picture. Don't fold them back into one call, and don't move the rollback half
  after the app: it is what protects a start from a version that cannot come
  up. A swap finishing mid-session is simply what the next start runs.
- Pin third-party GitHub Actions by commit SHA (with the version in a comment).
  The backend release workflow moves `latest` along with the version tag and the
  commit sha, so a deployment *can* pull it by name, but what a container runs is
  a decision: pin the release tag (`vX.Y.Z`) in the deployment and change it on
  purpose. A container that follows `latest` changes version without anyone
  choosing to, which is how a fix and a regression arrive together.

## Operational practices

- **Always commit when you finish a slice of work** (a feature, a fix, a
  roadmap slice) — don't leave tested, working changes sitting in the
  working tree waiting to be asked for a commit.
- **Run `flutter analyze` before you call a client change done** — `tool/test.sh`
  does not run it, and the release workflow's gate does. It has been red on
  `main` for 31 one-line `if`s that `curly_braces_in_flow_control_structures`
  rejects, and the first `client-vX.Y.Z` tag after that built nothing. Fix them
  with `dart fix --apply --code=curly_braces_in_flow_control_structures`, not by
  hand.
- **Do not run `dart format` over this repository.** It is formatted with the
  pre-3.7 style (177 files would change), and the current formatter rewraps long
  one-liners onto a second line, which is exactly what trips
  `curly_braces_in_flow_control_structures` — a formatting "cleanup" of two files
  turned the analyzer gate red.
- Before calling anything done: `cd backend && go build ./... && go vet ./...
  && go test ./...`, and if you touched HTTP/storage, actually run the real
  binary (`go run ./cmd/server` or `docker compose up`) and hit the
  endpoints — tests passing isn't the same as the feature working.
- UI changes in `webui/` (React) require a real Playwright pass, not just
  `npm run build`/`tsc --noEmit`. Run it against an isolated backend
  instance (never the long-lived `docker compose` one on port 9394) — its own
  admin bootstrap, login, its own test data.
- Feature/UI changes in `client/` (Flutter) require a real pass of the
  `client/integration_test/` suite (harness in
  `client/integration_test/support/`), not just `flutter analyze`. Run it
  with `client/tool/e2e_desktop.sh integration_test/<file>.dart`, against
  your own isolated backend instance plus a fixture video server (no real
  Jellyfin needed). The wrapper points `XDG_DATA_HOME`/`XDG_CONFIG_HOME` at a
  temp directory because the suites clear the real `shared_preferences` store
  — which is the installed client's own store, on the machine running them.
  `integration_test/flutter_test_config.dart` refuses a direct `flutter test`
  when that store exists, instead of resetting somebody's server address,
  device token and settings (it happened twice: 2026-11-25 and 2026-12-07). Unlike simulating keyboard input via `xdotool` at the OS
  level, these events go straight through Flutter's test binding, so they
  don't depend on the desktop session accepting synthetic input. When adding a widget a
  test needs to find reliably, give it a stable `Key` — dynamic text is a
  brittle finder.
- Never test `client/`/`webui/` against the long-lived `docker compose`
  instance (port 9394), and never write to the named volume
  `playheadtv-data` — always spin up your own isolated instance
  (`PLAYHEADTV_DB_PATH=<temp> PLAYHEADTV_ADDR=:<free port> go run
  ./cmd/server`), populated through the real REST API (admin bootstrap,
  login, fixtures).
- Android behaviour is validated on the lab
  (`client/tool/run_android_suites.sh`), not by installing on a phone or on the
  TV somebody is watching; a physical device is for what the lab cannot see
  (hardware decode, real ARM, thermal), one run at a time. See "Android
  validation".
- Backend default port is **9394**, not 8080 (8080 is commonly taken by
  other local services).
- Docker: `docker compose build && docker compose up -d`, `docker compose
  logs backend`, `docker compose down`. The named volume `playheadtv-data`
  persists the SQLite file across restarts.

## Performance measurement

- `client/integration_test/perf_boot_epg_test.dart` measures boot, opening the
  guide and moving around it (frame timings, CPU, RSS per phase, as JSON). In the
  GUI container (`tool/run_gui_suites.sh perf_boot_epg_test`) it runs in debug
  mode on software GL: only the relative change between two runs means anything.
  On a desktop session `client/tool/run_perf.sh` runs it in profile mode
  (`flutter drive`, which needs `test_driver/`). `WidgetTester.sendKeyEvent` fails
  outside debug builds (it looks the physical key up by `debugName`); the perf
  suite presses keys through `support/perf_keys.dart`.
- A device that cannot run the suite (an Android TV box) is measured with the
  opt-in frame trace, `lib/services/perf_trace.dart`: a build made with
  `--dart-define=PLAYHEADTV_PERF_TRACE=true` appends one JSON line per window
  (`epg_open`, `epg_navigate`) to `perf_trace.jsonl`, and `client/tool/mibox_perf.sh`
  drives the guide over adb and prints them. Without the define it is a no-op.
  That script takes the box's screen for the length of the run: it is the last
  resort, not the loop (see "Android validation").
- `flutter build apk --profile` defaults to versionCode 1; installing over an
  existing install needs `--build-number` equal to or above the installed one, and
  keeps the app's data only while the signing key is the same. Back up
  `shared_prefs` first (it holds the connection settings).

## Android validation

Android behaviour is checked on the lab, never on somebody's phone or on the TV
in use. The lab is a headless emulator with the geometry and memory of the target
device, driven by scripts that end in a file an agent or a human can read.

- The desktop runner and the Android runner keep mirrored exclusion lists:
  `DESKTOP_ONLY` in `run_android_suites.sh` (suites that take the backend down)
  and `ANDROID_ONLY` in `run_gui_suites.sh` (suites whose subject only exists on
  Android — `exo_pair_test` drives a Kotlin/Media3 class behind the
  `playheadtv/paired` channel and dies with `MissingPluginException` on a
  desktop engine). A new suite belongs in one of them the moment it stops being
  platform-neutral; a suite that fails for its own platform reason hides real
  failures in the job's output.
- `client/tool/run_android_suites.sh [suite ...]` — runs the Android integration
  suites on one emulator reused across suites; `-p phone` for the phone profile,
  `--shard I/N` to split the list, `--serial <adb-serial>` for a physical device
  (it takes a lease, so a second run is told the device is busy instead of
  fighting for the screen). Artifacts per suite under
  `client/build/android-runs/<run>/`.
- Which suites a change needs: `--changed` (add `--since <ref>` to include the
  commits) picks them from `client/tool/suite_map.tsv` — globs to suites, one line
  each — and falls back to the words in the path for everything nobody has mapped
  yet, so a golden of the guide or a new `lib/dimmer_*.dart` still lands somewhere
  sensible. A change nothing names runs the boot set and says so; a central file
  (`lib/main.dart`, `pubspec.yaml`, `android/`, anything under
  `integration_test/support/`) reaches the boot set or every suite. `--dry-run`
  prints the selection and the file -> suites table without booting anything, and
  every `--changed` run writes `selection.tsv` beside the results: a run that
  passed three suites has to say how it picked those three. The rule behind the
  map is err wide, and say why — a suite that is not selected is a suite that did
  not run; intend wrongly and the run prints the file it could not place.
- `client/tool/android_lab.sh` — what belongs to this project: the host backend,
  the media the suites play, the evidence a failing attempt leaves behind (`run`
  for a single suite, `verdict` to (re)build a verdict from an attempt directory).
- The device layer is not here. Booting, taming, leasing, pressing, the widget
  tree, the screenshot and the golden diff belong to an external kit that this
  repository does not ship (`ANDROID_LAB_BIN`, or `lab` on PATH). `avd up|down`,
  `profiles`, `device`, `grab` and `lease` remain in this repository because the
  suites script and the habit of the repo already call them; each one passes
  straight through to `lab up|down|profiles|status|evidence|lease` and prints
  what the kit prints.
- CI does not validate Android, and it cannot. `.github/workflows/gui-suites.yml`
  runs the desktop GUI suites on a hosted runner, manual or nightly; the device
  suites need an emulator with `/dev/kvm` plus the host backend and media, which
  is this lab, so they run on a developer machine and the physical device is the
  final gate for what the lab cannot see.
- The `phone` profile pins `wm density 440` before running (in
  `run_android_suites.sh`). The emulator image reports 320 dpi on a 1080 px
  panel, which is **540 dp** of shortest side — the same geometry as a 1080p
  television box at that density, so the app picks the ten-foot layout and the
  phone suites fail saying the home never became a list. A phone of that panel
  reports 440 dpi (393 dp). Measured on the lab: `dumpsys uimode` says `0x11`
  (normal) and there is no `leanback` feature, so the platform flag is right and
  only the fallback size guard was misfiring.
- Profiles: `tv` is Android TV, 1920x1080 @ 320dpi, 2 GB of RAM — a 1080p
  set-top box, so a layout that only survives with a desktop's RAM fails here.
  `phone` is the AVD's own geometry. `lab profiles` prints them; images are
  overridable with `ANDROID_LAB_IMAGE_TV` / `ANDROID_LAB_IMAGE_PHONE`.
- **The lab always runs the project's SDK** (`client/.fvm/flutter_sdk`, or
  `FLUTTER=<cmd>`), never whatever `flutter` is first on `PATH`. One machine can
  have two installs, both share `.dart_tool/hooks_runner`, and the precompiled
  `hook.dill` one built cannot be loaded by the other's Dart: the hook exits
  253, Gradle says "Building native assets failed", and the suite dies at
  "loading <file>" in 20 s, which reads like a broken checkout. `attempt()` now
  deletes that cache and retries once when it sees
  `Can't load Kernel binary: Invalid SDK hash`.
- The emulator needs `/dev/kvm`. Without it the lab stops with the fix instead of
  booting for half an hour in software: `sudo modprobe kvm_amd` and persist it in
  `/etc/modules-load.d/`.
- Three sets say which layout a suite asserts: `DESKTOP_ONLY` (needs the backend
  on the same machine), `TV_ONLY` (`mosaic_nav_scale_test`, `epg_layout_test`,
  `settings_navigation_visual_test`) and `PHONE_ONLY` (`phone_touch_test`,
  `phone_layout_test`). A sweep skips what does not match `-p`; naming a suite
  with the wrong profile is an error on purpose, so a phone run never reports a
  television assertion as a failure. `run_gui_suites.sh` has the matching
  `ANDROID_ONLY`.
- The backend stays on the host. On a device there is no `go` and no checkout, so
  the lab builds `backend/cmd/server` once, starts it on a free port with a
  temporary DB, maps it into the device with `adb reverse` and passes the address
  as `--dart-define=PLAYHEADTV_IT_BACKEND_URL`; `BackendFixture` then skips the
  build/spawn and only waits for `/healthz`. Six suites cannot pass that way —
  the four `offline_*` and `settings_offline_test` take the backend down mid-run
  and throw `UnsupportedError`, and `epg_window_test` starts a second
  `BackendFixture` of its own ("only this test's channel is downloaded") which on
  a device is the same host backend. Run those on the desktop; the runner skips
  them by default and `--all-suites` puts them back.
- Anything a fixture would shell out to is a host job too. The video fixture
  needs `ffmpeg`, which a device does not have: the lab encodes the clips once
  (`tool/gen_it_media.dart`, which calls the same `support/video_media.dart` the
  fixture uses, so the two sides cannot drift), serves the directory over a
  second `adb reverse` tunnel and passes `PLAYHEADTV_IT_MEDIA_BASE_URL`. A suite
  that prefers no media server for what it tests can be run with `--no-media`.
- The suites boot `PlayheadSpikeApp` directly and never run `main()`, so they
  inherit nothing `main()` sets up. On the desktop a plugin's own registrant hid
  that; on Android the video engine was never registered and every playback died
  with "VideoPlayerPlatform.instance have to be of MdkVideoPlayerPlatform" —
  which is why `VideoFixture.start()` calls `videoEngine.register()`. A new
  `main()` setup step that a suite depends on needs the same treatment.
- Verdict contract: every run writes `<suite>/results.json` (suite, target,
  status, duration, signature, artifact paths) and a `report.md` of a few KB with
  the failure lines a reader needs, plus a final `VERDICT:` line on stderr. A
  claim that something works on Android needs a `results.json` from the run —
  "it looked fine" is not evidence.
- The evidence has to survive the app. `flutter test` tears the app down at the
  end, so a post-mortem screenshot shows the launcher: while a suite runs, the lab
  keeps a rolling window of frames (`attempt-N/frames/`, one every 5 s, the last
  12) and keeps them only when the suite failed. `logcat-full.txt` is everything
  since the attempt started (the buffer is cleared first) — the app's own log and
  native crashes are in there even when the process is gone. Frames cost CPU:
  `--no-watch` for a suite that measures timings. The accessibility tree is *not*
  captured during a run: `uiautomator dump` turns the accessibility service on,
  which turns Flutter's semantics tree on, which ends the suite with "A
  SemanticsHandle was active at the end of the test". `--watch-ui` opts in when a
  frame is not enough, and `android_lab.sh grab` takes a tree from a running app.
- Determinism: animations off, stay-awake on, TV geometry forced with `wm size`/
  `wm density`, and a **cold boot** — a saved snapshot resumes the guest clock
  from the snapshot, and a production image refuses `adb root`, so after a warm
  boot the device can be many minutes behind the host and a suite that asks "what
  is on now" reads a window that already passed. A cold boot costs ~24 s once per
  run (the emulator is reused for every suite); `--warm` trades that for the clock.
  Two suites never run at once against the same checkout: Flutter's Android build
  and install share one directory per working tree, so parallelism is one process
  per checkout (`git worktree`) and one port per process.
- State of the suite on the lab (2026-11-04, TV profile): **37 device suites, 37
  pass** — the full census plus `mosaic_nav_scale_test` re-run after its own fix.
  Seven suites cannot run here and the runner skips them by default: the four
  `offline_*` and `settings_offline_test` take the backend down or start a second
  fixture of their own, `epg_window_test` does the same, and
  `settings_navigation_visual_test` resizes the window at will (800x450 at 200%
  interface size), which a device does not have. `--all-suites` puts them back.
  What the lab found on the way — all of it in the suites, plus one product gap:
  a device clock 49 s behind the backend (the fixture now anchors on `serverNow`);
  a 7-second entry that started before the app had painted; focus counted by
  presses instead of walked to; a preview asserted as playing on the frame its
  surface appeared; screenshots and the app's log dying inside the app sandbox; and
  the app having no log file at all on a phone.
- What the lab cannot see: hardware video decode, GPU compositing, real ARM
  ABIs, thermal throttling and a weak box's jank. Those are the cases for a
  physical device, and they are measured, not eyeballed: `perf_trace.jsonl` via
  `tool/mibox_perf.sh`, one run per change at most.

## Gotchas already hit once

- SQLite (`modernc.org/sqlite`, pure Go, no CGO) is single-writer: `sqlite.go`
  keeps the writer pool at `SetMaxOpenConns(1)` and a separate read pool
  (four `query_only` connections) so WAL readers do not queue behind the
  materializer/pullsync write transactions. Don't merge the read pool back into
  the writer connection; that measured multi-second `/stream-preferences/config`
  latency and 10 s client timeouts. The database directory must be on a local
  filesystem: on a FUSE share (`shfs`) SQLite WAL's shared-memory mmap hit SIGBUS in
  `walIndexAppend` and corrupted the DB twice (26/dez/2026); mount the
  container `/data` from a local cache-only path, not the FUSE mount.
- The migration runner does a naive split of statements on `;`. A `--` line
  comment can itself contain a semicolon (e.g. "-- IANA name; resolves ..."
  in `0001_init.sql`), so `splitStatements` strips line comments before
  splitting. A new migration with a comment like that is already handled —
  no need to rephrase the comment.
- `mediaSourceColumns` is duplicated in three packages (`internal/api`,
  `internal/pullsync`, `internal/mcpserver`), each with its own copy of the
  list. Adding a `media_source` column and updating only one of them leaves
  the others scanning NULL into the new field — a plugin source silently
  reported "names no plugin" because `pullsync`'s copy still had the old
  columns (hit when `0028_plugin.sql` landed). Grep for the constant name
  after any `media_source` change.
- A plugin registry/artifact is untrusted input: `internal/pluginhost` verifies
  the archive's SHA-256 before extracting, refuses archive entries that escape
  the target directory, caps extracted size and entry count, and kills a plugin
  process that misses its call timeout. Don't add a path that skips any of
  those because "it's the same host".
- Browser access is CORS + bearer only (`internal/api/cors.go`, wired in
  `cmd/server/main.go` outside `RequireAuth`): origins come from
  `PLAYHEADTV_ALLOWED_ORIGINS` as exact `scheme://host[:port]` values, never a
  wildcard, and a disallowed origin gets no `Access-Control-*` headers. Errors
  from `RequireAuth` must still carry the CORS headers; keep exposed headers in
  sync with what the web client reads (`X-Epg-Revision` is easy to forget). No
  cookie session and no `Access-Control-Allow-Credentials`. `GET /epg/changes`
  has its own ETag/`If-None-Match`; the CORS preflight is answered before auth,
  actual requests still go through `RequireAuth`.
- `internal/storage/scan.go` maps a Go field to its column via automatic
  CamelCase→snake_case. When a domain field's name doesn't spell out to its
  column (e.g. `FillerRule.Scope` vs column `scope_type`), the `SELECT`
  needs an explicit `AS` alias — see `fillerRuleColumns`/`scheduleEntryColumns`
  in `internal/api` for the pattern.
- The client's video engine (`fvp`) has a `dependency_overrides` git pin in
  `pubspec.yaml` waiting on `wang-bin/fvp#390`/`#391` to ship as an official
  release — don't drop it without checking whether that landed.
- On setups whose platform decoder rejects libmdk's surface, the `fvp` engine
  plays sound with a black picture and the log shows `MediaCodec: Codec
  reported err 0xfffffc0e` plus `NdkMediaCodec: sf error code: -1010`/`-38`
  from the device's hardware decoder (`OMX.amlogic.*.decoder.awesome` is one).
  The picture never comes back for later channel switches either, while the
  EPG's corner thumbnail still draws frames — the debug overlay's `VIDEO`
  block keeps reporting a codec, resolution and a read-ahead buffer, and the
  position keeps advancing. Restarting the app or the device does not help.
  `Settings -> Video player -> ExoPlayer` (Android only, applies at the next
  start) does; it is the opt-in engine from `docs/ARCHITECTURE.md` "ExoPlayer
  engine", and the debug overlay then reports `ExoPlayer (Media3)` as the
  player. Reach for that switch before treating the symptom as an app bug.
- The long-lived dev `docker compose` instance always
  seeds `admin@example.com` / `admin` on first boot after a fresh volume —
  `docker-compose.yml` sets `PLAYHEADTV_SEED_ADMIN_EMAIL`/
  `PLAYHEADTV_SEED_ADMIN_PASSWORD`, and `api.SeedAdminUser` (called from
  `cmd/server/main.go`) creates that `app_user` if the tenant has none yet.
  This is intentionally opt-in via env var and never wired into a real
  cloud-sync deployment — don't copy those two vars anywhere outside this
  file. Still never write straight to the running container's SQLite file
  for anything else (e.g. changing programming data by hand) — go through
  the API instead.
- The Linux runner (`client/linux/runner/my_application.cc`) explicitly
  disables Impeller (`fl_dart_project_set_enable_impeller(project, FALSE)`),
  forcing the Skia/GL backend. This isn't an oversight — Impeller's OpenGLES
  path tears/corrupts the `fvp`/libmdk video texture under real playback
  load (reproduced 2026-09-26: a torn frame mid-clip with no channel
  switch involved, and a hard-edged split between two stale frames right
  after a crossfade). Don't remove this to chase an Impeller-only feature
  without re-testing real playback first — the Skia backend is deliberate
  here, not the Flutter default.
- Rebuilding `_ChannelPlayerPageState` (any `setState()` on it) while the two
  crossfade `VideoPlayerController`s exist risks the same class of GL
  texture bug above, reproduced once just by toggling OSD visibility with no
  channel switch involved. The fix, used every time visibility/position of
  something video-adjacent needs to change, is `ValueNotifier<bool>` +
  `ValueListenableBuilder` with the video/overlay widget passed via the
  builder's `child:` parameter (never reconstructed by the builder callback)
  — see `_osdVisibleNotifier`/`_epgOpenNotifier` and the EPG's corner
  thumbnail (`AnimatedPositioned` driven this way, video widgets as a single,
  never-removed Stack child). Don't reach for `setState`/a plain `bool` for
  this class of state, even for something that looks like harmless UI toggle
  state.
- `shared_preferences` in `integration_test -d linux` is the real,
  file-backed store (the test runs the actual app process on the real
  desktop) — `SharedPreferences.setMockInitialValues` has no effect there.
  Any suite whose behavior depends on it (last-watched channel, key
  bindings) needs its own `setUp` that explicitly clears/seeds the real
  store, or it'll leak state between `testWidgets` cases in the same file —
  see the `setUp` in `channel_navigation_test.dart`/`mosaic_test.dart` for
  the pattern.
- Every `VideoPlayback` is `tune`d, and `FvpVideoEngine.tune` sets
  `avsync.audio=0` (`_createController` in `client/lib/main.dart`, and the
  mosaic preview). By default mdk presents
  video frames against the AUDIO clock; when that sync hiccups the picture
  freezes on one frame while audio keeps playing normally (reproduced
  2026-09-28 on every channel/decoder/renderer; Flutter's own FPS stays
  high during it, so it's invisible to `FrameTiming`). Same mechanism as
  upstream `wang-bin/mdk-sdk#179`. The value must be `"0"`, not `"false"`:
  mdk `stoi()`s it and `"false"` aborts the process with
  `std::invalid_argument`. Don't remove this without re-testing long
  playback for random frame freezes.
- Press `D` in the player (`InputAction.debugOverlay`, remappable) for the
  debug overlay (`client/lib/widgets/debug_overlay.dart`): codec/bitrate/
  buffer from `getMediaInfo()`, Flutter FPS/jank via `FrameTiming`, process
  CPU/RSS from `/proc/self`. Note what it can NOT see: a frozen video
  texture with a healthy compositor. Don't use it to rule out that class of
  bug.
- `channel_navigation_test.dart`'s "typing an existing channel number
  switches channel" case once failed intermittently, and the cause is the
  test's wait, not the app: measured across 5 runs, the switch after the
  1.5s digit debounce fires (cache read, controller create, first frame,
  OSD shown) takes ~70-100ms. The old explicit 5s bound left ~3.5s after
  the debounce, which a machine busy with another GUI run (native GL/mdk
  init stalls) can exceed. The wait now uses the suite's 15s default
  condition-based bound; don't shrink it back.
- Several real `PlayheadSpikeApp` boots (`tester.pumpWidget`, each with real
  dual crossfade `VideoPlayerController`s and real GL textures) in ONE
  `flutter test` process — i.e. several `testWidgets` in one
  `integration_test/*.dart` file — can intermittently stall a *later* boot's
  rendering pipeline indefinitely (same GL-texture/mdk-under-load class as
  the gotchas above, not a logic bug: reproduced 2026-09-29 at a different
  boot count each time — the 3rd, 4th and 5th real boot in one process each
  stalled at least once — and confirmed to also happen on a clean,
  unmodified stash of `main` when the machine is already under load from
  repeated test runs, e.g. heavy swap usage). A single isolated test (or a
  single real app session doing the same actions back-to-back, e.g. a live
  `setAudioTracks` call followed by a real channel switch) is NOT at risk —
  this is specific to tearing down and rebuilding the whole Flutter
  engine/app several times in one OS process, which never happens for a real
  user (the app only boots once per process lifetime). Keeping each
  integration test file to 2-3 real app boots has kept it reliable in
  practice (see `track_selector_test.dart`/
  `track_selector_persistence_test.dart`, split for exactly this reason);
  don't chase this as an application bug, and don't grow one file's real-boot
  count without budgeting for it.
- The same GL-texture class above escalated to a real segfault (reproduced
  2026-09-30, switching channels in quick succession): `fvp`/libmdk creates
  GL resources (fbo/tex) on its own raster thread during `initialize()` and
  frees them on a separate dispose thread during `dispose()`, with no
  synchronization between the two, and those threads are process-global —
  shared by every `VideoPlayerController` instance, not one pair per
  controller. This is fvp's problem, so it is `FvpVideoEngine`'s to solve. A fast enough channel switch lets a stale controller's
  `dispose()` (fire-and-forget, since the aborting `_loadGeneration` check
  doesn't block on it) overlap with a different, already-in-flight
  generation's `initialize()` for its own controller, reusing the same GL
  object id mid-teardown. The fix: `client/lib/util/gl_serial.dart`'s
  `serializeGlOp` — `FvpVideoEngine`'s `open()` and `dispose()` (for
  every playback: the player's, the slate, the mosaic preview, whose own
  controller hits the same process-global threads) are routed through one
  shared FIFO chain, so the native GL work never overlaps regardless of which
  unrelated Future chain enqueued it. Callers just `await playback.open()` /
  `disposeController(playback)`; a NEW call site needs nothing extra, but an
  fvp playback created outside `FvpVideoEngine` would bring this back. Centralizing every call behind one queue has its own failure mode,
  though: the pre-existing raster-thread stall documented just above (a
  create()/dispose() that never resolves under machine load) would otherwise
  wedge that single shared queue forever, blocking every *other*, unrelated
  controller's GL calls too — strictly worse than before the queue existed,
  when a stalled controller only ever froze itself. `serializeGlOp` bounds
  this with `_glOpQueueTimeout` (20s): the queue stops waiting on a stuck op
  and lets the next one in line start, while the stuck op's own caller still
  gets its real result/error whenever (if ever) it resolves — the timeout
  only protects the queue, it never cancels or misreports the op itself.
- Channel-switch coalescing (`_channelLoadInFlight`/
  `_pendingChannelSwitchTarget` in `main.dart`'s `_switchToChannelIndex`):
  mashing next/prev used to fire one real `_loadAndPlayChannel` (network +
  controller create) per keypress, each one immediately discarded by the
  next press's `_loadGeneration` bump — wasteful, and the scenario that made
  the GL-serialization race above easy to hit. Deliberately NOT a fixed
  debounce timer (that would add latency to the common single, isolated
  press): a press is loaded for real immediately unless a previous press's
  load is still in flight, in which case it only updates the pending target
  and the visual channel index — the in-flight load's own generation check
  aborts it almost immediately, and the pending target loads right after.
  Adapts to real network/controller-creation latency with no magic number to
  tune; don't replace it with a timer-based debounce without re-confirming
  that trade-off. Loading never blocks navigation: a load in flight longer
  than `AppConfig.channelLoadStallBound` (2s) is stalled, and the deferred
  switch is released then (`_armStallRelease`) instead of waiting for a source
  that may never open; the release bumps `_loadGeneration` for its own load, so
  the stalled load is abandoned at its generation checks and a controller it
  creates late is disposed by `_startChannel`. Each generation also has a
  cancellation token; a newer switch disposes a pending `OpenCancellable`
  playback (the web player) immediately so its pool slot and browser worker do
  not stay busy until the 20 s open timeout. Over the spinner the OSD is a
  channel-name banner (`loading-osd`) and Select, Select opens the EPG; a new
  stall path must keep all three working (`loading_navigation_test.dart`). The
  GL queue valve (`glOpQueueTimeout`, 20s) still bounds how long a switch can
  wait behind a stuck `initialize()`.
- A `-c copy` remux shapes the stream, so the shape the plugin serves is HLS
  with **one playlist per track** — `v0/index.m3u8` and `audio/index.m3u8` under
  one `master.m3u8` that the plugin writes itself — and one ffmpeg process per
  track. Measured reasons, each one a shape that failed before this: the muxer
  cannot cut where it wants (video only on keyframes, audio anywhere), so a
  single two-input process spends segments of 3.0s, 12.28s and 0.13s with audio
  starting seconds after the video, and the audio variant then trails the video's
  by one segment while a stream can sit at one segment with no cushion. A
  repeated `-re` (pacing the remux to playback speed) leaves the player
  permanently at the edge; without it the remux reads ahead. Rules that are
  load-bearing and easy to undo by accident: both inputs are cut at the **same
  keyframe** (a probe finds it; without it the video keeps its earlier keyframe
  while the audio is cut at the requested time, and the first seconds have
  picture and no sound); the remux runs under `exec.Command`, never
  `exec.CommandContext` with the resolve caller's context, which killed every
  stream one segment in; a playlist is only served once it is **complete** (ffmpeg
  rewrites it in place, so a reader can catch it half-written); and the remux
  takes the host's `modes` and answers HLS because a client cannot merge a
  `pair` and media3 refuses a body without a length (`Content-Length` is what its
  MP4 reader seeks back through, so a single streamed MP4 body never opened).
  Symptom when any of this breaks is the one below: a picture that stops seconds
  in, with data already buffered.
- A platform channel with no implementation throws `MissingPluginException`, which
  is **not** a `PlatformException`, so `on PlatformException catch` does not see
  it and it escapes as an uncaught async error. It took the whole desktop GUI
  suite down rather than one test: `AudioPreamp.set` and `LoudnessProbe.measure`
  are the `playheadtv/loudness` end implemented only on Android
  (`AudioPreamp.kt`), the pre-amp is applied at boot, and the framework failed
  each test with "MissingPluginException ... after the test had completed". Both
  now catch it separately and degrade (`control` false, a null measurement),
  which is what the app does on a phone whose platform refuses the effect.
  Expect the same trap from any new channel: `playheadtv/device` and
  `playheadtv/window` already guard it, `playheadtv/paired` never materializes
  off Android. The settings navigation suite keeps its list of expected rows by
  hand (`_settingsRows`), so a new Settings row that is on by default has to be
  added there or the walk reports "is not one of the page rows".
- A frozen picture has three possible witnesses and they are not interchangeable.
  The engine may fail loudly (`VideoPlayerValue.hasError`, logged by
  `ControllerPlayback`), it may say nothing while the position stops (the player
  page's `StallWatcher` in `lib/playback_stall.dart`, which reopens the channel at
  the position the guide has reached, three times at most), or it may sit in a
  state the app cannot see. On a television there is no log file to read
  (`logDirectory` has no Android target), so a build made with
  `--dart-define=PLAYHEADTV_LOG_PEEK=true` draws the in-memory log over the
  picture; that flag is what made every diagnosis in this area possible, and it
  must stay opt-in so a release build never shows it.
- The position an engine reports can itself be wrong, and the clock is the
  fourth witness (`lib/video/playhead_clock.dart`). Measured on a device whose
  audio timestamps come back as `Spurious audio timestamp (system clock
  mismatch)`: the position froze at 7.7s while the picture kept moving and 60-80s
  sat buffered, so every reader believed playback had stopped. `ControllerPlayback.state`
  now adds wall time itself while the engine is playing, takes the engine's answer
  as the anchor whenever it advances, and never runs past the furthest point
  buffered. That cap is what keeps the guard honest: a source that really dies
  stops buffering, the clock stops at the cap, and the guard still fires. Don't
  read the raw engine position anywhere else, and don't drop the cap to keep the
  clock smooth — a dead channel would then look alive forever. Two rules were
  learned the hard way on top of that. `isBuffering` is not a witness on a stream
  that grows (a followed event playlist reports buffering for as long as it is
  followed), so time passes on `isPlaying` alone. And a stopped position **with
  media buffered ahead of it** is left alone: both remedies tried first made it
  worse — a seek restarts the stream where it is, so every nudge replayed the same
  twenty seconds while the picture was fine, and a reopen resolves the same item
  again. The length the engine reports for such a stream is just as unusable, and
  it was the second half of the same freeze: for an HLS playlist that grows as the
  remux appends segments, ExoPlayer answered `duration == position == 20387ms`
  while it held 88s buffered, so every clamp against "the end of the media" pinned
  the position at 20s. `trustedDuration` treats a length shorter than the media
  already buffered as unknown, `PlaybackState.duration` reports that as zero, and
  the OSD then shows the elapsed time alone instead of a total of zero. A stream
  whose reported length is believable is still capped by it. 
- A catalog item with a non-positive duration (reproduced 2026-09-30: a
  Jellyfin library item synced with `RunTimeTicks: 0`, missing/unprobed
  metadata) breaks the entire channel-assembly model if it ever reaches a
  schedule. `_scheduleTransitions` (`client/lib/main.dart`) fires its
  next-item `Timer` relative to the clip's duration — a zero-length one fires
  essentially immediately, so the client crossfades into the next item right
  away, and if that one is ALSO bad (or the rotation loops back to the same
  one), it cascades into a tight loop of real `_createController`/dispose
  cycles (network connect + native GL lifecycle per iteration), fast enough
  to exhaust the process's file descriptors and crash — observed as
  PulseAudio aborting with "cannot create wakeup pipe" after a burst of
  fbo/tex create+cleanup lines with no user interaction in between, and
  reported by the user as "channel 1 takes a while to load and restarts the
  movie every time" (the cascade churns through a few bad entries before
  landing back on the real movie, repeatedly). Fixed in three layers, don't
  remove any of them: (1) `pullsync/jellyfin.go`'s `mapJellyfinItem` now
  rejects `RunTimeTicks <= 0` at sync time, so bad source metadata never
  becomes a catalog item at all; (2) `_loadAndPlayChannel` and
  `_doFetchNextEpgSlice` (`main.dart`) both filter `GET /epg` entries down to
  `endAt.isAfter(startAt)`, so a bad entry can never enter `channel` even if
  one slips past (1) some other way (e.g. a manual API call, a future
  `TrimDurationMs` bug); (3) `_scheduleTransitions` clamps `effective` to
  `minTransitionInterval` (5s) as a last-resort floor, so even a bug nobody
  has thought of yet can't turn a near-zero duration into a runaway loop.
  Keep the floor for malformed/non-positive clip durations, but do not apply
  it to the positive remainder of a real clip (a tune-in or resync near its
  end): clamping that froze a 5 s filler on its ended frame for seconds and
  turned the channel into a final-frame slideshow after each late seek. That
  decision lives in `transitionDelay` (`client/lib/preload_lead.dart`).
  Confirmed via a 20-cycle player↔mosaic stress test (real controllers, fake
  video server) that the normal lifecycle itself doesn't leak file
  descriptors — the leak only shows up when something schedules a genuinely
  broken-duration item.
- A `tail` is attributed to the previous program for 30 minutes at most
  (`buildGuideCells`, `client/lib/epg_guide.dart` and
  `webui/src/lib/guideDisplay.ts` — keep the two in step, with the same unit
  cases); past it the guide shows a gap and the OSD names the channel
  (`osdSubjectFor`, which needs `now`). The EPG overlay and the OSD must feed
  `buildGuideCells` the same context (`guideContextLookback` of cache entries
  before their first instant) or they attribute a tail differently. Tests
  shrink the cap with `AppConfig.overrideForTest(tailAttributionCap:)`; never
  wait real minutes. Details: `docs/ARCHITECTURE.md` "Guide display".
- A split item plays as segments (`epg_entry.item_offset_ms`, `split_group`;
  `docs/ARCHITECTURE.md` "Items played in segments"): `ChannelEntry.itemOffset`
  is where in the file the entry starts, so EVERY seek into an entry (a
  preload, a tune-in in the middle, a resync after running behind) is
  `itemOffset + position within the entry` (`_createController`, `_crossfadeTo`),
  and its transition fires at the entry's own `clipDuration`, never the item's.
  Never seek "to the elapsed time" alone. The guide merges the segments of one
  `split_group` into one program in both `buildGuideCells` implementations;
  keep them and their unit cases in step. Only the later segments of an item
  have an offset above 0, which is how the series cursors skip them.
  **The group identifies the airing, never the pass that wrote it**
  (`splitGroupFor` = `<channel>|<item>|<airing start ms>`, backend
  `internal/materializer/cuts.go`): a pass that rewrites part of a grid
  re-plans the airing and invents new entry ids, so a group derived from them
  gives the segments it writes a new group while the aired ones keep the old,
  and the guide shows the program twice (issue #119: one reset landing inside
  an airing is enough). Don't "fix" this by inheriting the previous row's group
  on write: the row the reset deletes is the one that held it. `healSplitGroups`
  repairs grids written by an older build, one read per channel per pass.
- `ChannelEntry` (`client/lib/main.dart`) carries each item's real,
  materialized `startAt`, and `_crossfadeTo` compares it against wall-clock
  `now` before starting the next item instead of always chaining durations
  back to back — `epgSyncTolerance` (2s) is the slop budget before either
  branch below kicks in. Running behind resyncs by seeking into the item
  instead of starting it from zero (same approach the mid-program tune-in
  boot case already used); an interior schedule gap holds on a looping local
  slate (`_holdForGap`, asset at `client/assets/slate/gap_slate.mp4` —
  attribution in `client/assets/slate/NOTICE.md`) via `_rampCrossfade`, the
  shared opacity/volume stepper factored out of the original crossfade so
  both legs of a hold (outgoing→slate, slate→pending) reuse it. `pending`
  (the real next item, already preloaded independently of the gap by the
  normal fixed `preloadLead` timer) sits outside `_controllerA`/
  `_controllerB` for the whole hold — tracked in `_gapHoldPending` purely so
  a channel switch's teardown (which only disposes whatever is currently IN
  those two slots) can still find and dispose it; forgetting that field when
  touching this code leaks a real controller. Known, accepted trade-off:
  `pending`'s network connection stays open and idle for however long the
  hold lasts — fine for the gap widths seen in practice, revisit (defer its
  creation instead) only if a very long schedule hole turns out to matter.
  Doesn't apply to a gap right at channel tune-in — `_startChannel` still
  starts the first item immediately.
- Updates are authenticated, and the checks have no off switch in a release
  build: the updater verifies the Ed25519 signature of the release's checksums
  file against `client/lib/update/pinned_keys.dart` (an empty list refuses every
  update) before it downloads anything, and anything new the updater fetches must
  be listed in that signed file. The update banner/changelog
  (`lib/widgets/update_overlay.dart`) never takes focus and never rebuilds a page,
  and the release body it shows is untrusted: plain text only, never markup or
  links.
- **Leveling: the lift follows the item, and a remembered value is a
  measurement.** `AudioPreamp` is a `LoudnessEnhancer` on the output mix (session
  0) and the player's volume stops at 1, so a *fixed* pre-amp put a hard ceiling
  on the whole app: nothing quieter than `target - preamp` could ever reach the
  target (measured on one box: 7 of 13 items stuck at 0.0 dB, the quietest at
  -30.4 LUFS against an -18 target — which is why the television volume is raised
  for this app and every other app is then too loud). Now the boost is
  `target - LUFS` of the quietest item alive, capped by `loudness_max_boost_db`
  (15), and each player's volume is the attenuation left over — so during a
  crossfade both sides take one boost and each volume keeps its own item on the
  target. `LoudnessService` therefore stores `LUFS|peak` per item, never a volume
  (a volume means nothing without the boost it was computed against), under the
  prefix `loudness_level_item_`; the old `loudness_gain_*` keys and the config
  key `loudness_preamp_db` are deliberately not read. Measuring every bumper
  stays affordable via `loudnessMeasureWindow` (half of what is left of the item,
  2 s floor) and `PROBE_SPEED` (the sink sees the PCM before the speed applies,
  so `blocks=47` for a 5 s window is what proves it on a device). The probe's
  player runs on its own `HandlerThread`: on the main thread the stop waited for
  the app and the probe decoded 27.8 s of a 5 s window (7.5 s of wall clock) —
  the faster it decodes the further it runs ahead, so the speed only pays with a
  stop that lands immediately. And an empty set of levels (a channel change
  before its first measurement) keeps the boost in force; zeroing it made a
  measured +11.9 dB fall to 0 and jump back to +15 within 2.7 s.
- **A program this device cannot decode is not played, and it is not retried.**
  `GET /epg` carries `video_codec`/`container`/`width`/`height` (optional, per
  entry and per tail clip) and `lib/video/playback_capability.dart` asks the
  device before any player is built (`CodecProbe.kt`, a `MediaCodecList` lookup:
  no codec instance, nothing to clean up). `CodecSupport.unsupported` means no
  player at all; an open that fails with `MediaCodecVideoRenderer error` /
  `Decoder init failed` means the same thing (`isUnsupportedMediaError`) and the
  unit is remembered for the session. Then `_enterUnplayableWait` shows
  `PlayerUnplayableNotice` and reloads the channel when the next program starts.
  Three things built this: don't try, don't retry, don't leave the viewer
  guessing. Measured cost of getting it wrong: one 320x240 MPEG-4 Part 2 AVI
  (`OMX.amlogic.mpeg4.decoder.awesome`, `-12`, and Media3 has no decoder fallback
  through `video_player`) became 49 players in 15 minutes, a full 160 MB Java
  heap and `SIGABRT` on the raster thread. So `retryOpen` takes `shouldRetry`,
  `_runPreload` stops at `preloadMaxAttempts`, and the picture watchdog's reopen
  budget is cleared only by `playbackHealthyBeforeReset` of playback that is
  really advancing - not by a controller that merely opened (that reset is how it
  reopened the same dead item seven times in eight minutes). A transcode is not
  the answer: the client asks the media server for the file as it is.
- **A schedule item has two targets, and every surface has to know both.** An
  item airs a block (`block_id`) or a collection as the rule it is
  (`collection_id` + `playback_order`, what the 24/7 loop shortcut and the MCP
  tool create) — and a collection item has no block at all. Two things missed
  it: `ScheduleItemDialog` only knew blocks, so opening a collection item showed
  an empty "Select a block" with no way to save (and Save would have replaced the
  rule with a block), and `api.scheduleItemColumns` had no `collection_name`, so
  the programming table printed the raw collection uuid. It now carries the name
  through the same correlated subquery `blockColumns` uses (an item with no block
  has nothing to join through) and the dialog switches between the two targets.
  `POST /schedules/{id}/items` answers with the row a `GET` would, so a client
  never has to re-read to label what it just created.

## Known-flaky suites (read before blaming a change)

- A test boot has **no channel-switch delay** unless it opts in: `AppConfig.overrideForTest` resets the default to zero and every suite clears the preferences. Suites written before the delay rely on that; the delay suite writes `channel_switch_delay_seconds` itself.

- `segment_playback_test`'s "tuning in inside the second segment" case fails on
  an idle-but-loaded machine with `(playing: true, position: 4.133)` where about
  17.7s was expected — the tune-in seek into the item's offset was dropped, so the
  file plays from its own zero. Measured 2026-11-27 on the **untouched HEAD**
  (stashed working tree, `-j 1`, no other suite running), so it is not the change
  under test: a seek issued while the source is still opening is lost, and this
  machine now opens sources slowly enough to hit it. Treat it as its own issue
  (the guard would be "seek again once the first position is known"); do not
  dismiss a *different* failure in this suite on its account.

- Both track-selector suites report "Select on the OSD audio button did not open
  the track selector" when the machine is loaded (two of them at `-j 3`, one at
  `-j 1`): the keys never reach the app. They pass when re-run alone, the same
  focus-steal class as the section above. `screen_awake_test` loses its
  `enable` call for the same reason (playback never started, so the wakelock was
  never taken).

- `track_selector_persistence_test` hangs after its live track change: the switch
  that follows it wedges inside `VideoPlayback.open()` and never returns, and the
  isolate is busy enough that even a `Future.timeout` cannot fire (measured
  2026-11-27: `TRACE ctrl open begin` for the target channel, nothing after it;
  `chapterOpenBound` never fired). The same suite failed on the untouched `HEAD`
  code minutes later, in the same step, so it is the engine's raster-thread class
  of AGENTS.md — not the change under test. Re-run on an idle machine before
  treating it as a regression; the app itself bounds the wait now
  (`channelOpenBound`, `lib/preload_lead.dart`) so a user sees a failed unit
  rather than a spinner that never resolves.
