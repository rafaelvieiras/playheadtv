# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The backend and the client are released separately: a backend tag is `vX.Y.Z`
and a client tag is `client-vX.Y.Z`. Releases before 0.3.15 (backend) and
0.4.0 (client) are recorded on the [releases page][releases] only.

## [Unreleased]

## [0.11.20] - 2027-01-01 (client)

### Fixed
- **Media3 subtitles now appear on Android TV.** The host Media3 players forward text and bitmap (PGS/VobSub) cues to the client, which paints them over the video texture; selecting a subtitle track now shows captions instead of only recording the choice.
- **The TV play/pause button keeps its light primary pill only while it has focus.** Moving focus to another transport or quiet action returns it to the normal dark button instead of leaving it looking active.
- **The TV OSD closes after the configured idle timeout even while paused/off-live or with the quick settings modal open.** The modal closes with the OSD instead of keeping it on screen forever.
- **Opening the OSD controls no longer stalls the picture on the TV box.** The TV OSD no longer paints blurred glow shadows or a 90 px modal blur, and the ticking progress/clock live in their own repaint boundaries, so focus changes and 500 ms ticks repaint only their own layer.
- **Opening the OSD while a channel loads no longer leaves the channel banner drawn over it.** The OSD and the banner are mutually exclusive: opening the OSD hides the banner, and a channel change finishing while the OSD is open updates the OSD without showing the translucent banner card behind/over it.
- **Returning to the channel still playing before the switch delay ends no longer reloads it.** Surfing up/down and landing back on the current channel cancels the pending announcement and keeps the stream on air instead of tearing it down and reopening it.

### Changed
- **The channel switch delay now applies only to UP/DOWN surfing.** Channels picked in the EPG, channel lists, OSD recent-channel cards, typed numbers or watch links tune at once. Select pressed while a change is waiting commits it immediately instead of opening the OSD. The two Settings toggles for those shortcuts were removed; the behavior is always on.
- **Android TV and the native desktop window now draw the approved Variant C redesign.** The television shell uses the ink/ice palette and Geist type with a top bar (brand, Home/Guide/Channels/Settings tabs, channel count, clock) and a bottom hint bar. Home shows a 4x4 channel ring around a picture-only featured tile, with no Settings tile in the ring. Guide becomes a three-column layout with a 380 px details panel, Channels gets a paged 5x3 wall, and Settings groups its entries in three cards. The player OSD is restyled with a compact timeline, focus-expanded transport, quiet actions, a right-side quick settings modal (subtitles, audio, dimmer, OSD timeout and debug overlay), and matching track-picker and debug panels. Desktop web and phone layouts are unchanged.

## [0.11.17] - 2026-12-30 (client)

### Changed
- **OSD updates no longer rebuild the whole overlay twice a second.** The 500 ms tick now updates only the clock, progress and off-live status through a notifier; the timer stops while the OSD is hidden; disabled buttons no longer pay for an opacity layer; and the fade runs on the clock and bottom panel separately instead of creating a full-screen opacity layer. On the Android TV benchmark, `osd_open` raster p95 fell from 334.8 ms to 9.8 ms and its 3 jank frames to 0. The OSD also hides in the same frame when the guide opens, instead of fading behind the guide's scrim (`epg_open` raster p95 252.5 -> 13.6 ms; `epg_navigate` jank 2 -> 0).
- **Mosaic focus and preview updates are isolated per tile.** Focus lives in a notifier that each tile listens to, so an arrow rebuilds the two tiles whose look changes instead of the whole page; the preview readiness and repaint pulses use their own notifiers, and the live ring tiles get a repaint boundary. `mosaic_navigate` build p95 fell from 123.9 ms to 0.5 ms, raster p95 from 587.5 ms to 132.2 ms, wall time from 1313 ms to 923 ms, and jank from 6 to 3.
- **In-app page changes settle without the full-screen Material transition on Android.** The filter is the same; Settings and the tools open directly, cutting `settings_toggle` from 4 jank frames to 0 and `settings_open` wall time from 356 ms to 186 ms.
- **Channel logos are decoded at the size they are drawn** (logical size times device pixel ratio) instead of at their source resolution, bounding image-cache memory on logo-heavy screens.

## [0.11.16] - 2026-12-29 (client)

### Added
- Desktop web playback now has persisted user volume and mute controls in the transport bar, composed on top of the player's loudness gain, crossfades, fades and slate. The per-playback seam is implemented for the web engine and the native engines so a future desktop control can use the same state.
- The desktop web right rail keeps the agenda fixed and scrolls the channel list inside the remaining height; the active channel is centered on load, when the active channel changes, and when the list viewport changes, without recentering on the periodic refresh. Channel logos now appear on the desktop and phone Watch identities, now-playing cards, agenda headings, channel rows, channel strips and the phone Guide/Channels lists, with the existing name/number fallback when a channel has no uploaded logo.

### Changed
- Audio and subtitle menus now reflect the item's real streams from the media server instead of the engine or server transcode's single synthetic track: canonical Jellyfin `MediaStreams` supply labels (title, display title, language, codec, channel layout), stream indexes and defaults; server transcodes send the selected `AudioStreamIndex`/`SubtitleStreamIndex`, burn in the chosen subtitle and reopen at the same timeline position when a track changes; browser local remux maps the chosen audio track; tier-1 choices persist by track identity.
- Native track lists and selection were corrected across engines: Media3 and paired playback select tracks by their original group/track reference, libmdk reads live track info instead of a stale snapshot, and paired fvp/mdk playback lists the external audio track.

### Fixed
- Audio and subtitle pickers no longer show an empty list on web or mislabel or mis-select tracks when transcoding, using local remux, changing programs on a channel, or using Media3 with multiple groups/pairs. Selecting a subtitle on a server transcode now displays the burned-in track.

## [0.11.15] - 2026-12-29 (client)

### Fixed
- **Server-transcoded channels now start at the live position instead of the beginning of the item.** Jellyfin-compatible PlaybackInfo answers can omit the requested `StartTimeTicks` from the returned `TranscodingUrl`; the client now appends it to the final stream URL when absent (and replaces it when present). This fixes tune-in, timeline seeks, Go live and program skips on HEVC/unsupported items routed through server transcode (for example channel 301).

## [0.11.14] - 2026-12-28 (client)

### Fixed
- **Go live no longer tears down the picture on direct and local sources.** When the live edge is still inside the current unit, Back to Live seeks the active player in place and resumes it (if it was paused) instead of reloading the channel; the stream element stays mounted. Server-transcoded streams and live edges that moved to another unit still reload the timeline at the wall clock.

## [0.11.13] - 2026-12-28 (client)

### Changed
- **The desktop web client now uses the variant E visual language**, adapted to a wide browser instead of copying the phone tabs. A persistent left nav rail carries brand, Watch, Guide, Channels and Settings plus a Now Playing card; a top bar carries the section title, current channel/programme, clock and web-only app link. Watch is a large 16:9 video card with the quiet live/quality/channel OSD and hover/tap reveal, the transport bar with Go live under it, a compact action row (Subtitles, Audio, Dimmer, Level), a right context rail with the channel agenda and channel list at 1200 px and wider, and a horizontal channel strip below 1200 px. Channels and grouped Settings use the admin palette and Geist type; Settings subpages get a card frame. The EPG is re-skinned through a guide palette with its performance architecture unchanged.
- Desktop web boots straight into Watch (no mosaic ring; Back on Watch is a no-op). Global playback shortcuts are scoped to the focused video/page; Tab, Enter and focus rings follow normal controls.
- The layout family is decided at boot: native television/desktop keeps the 10-foot layout, native/browser phone keeps variant E, and a browser viewport at 500 dp or wider gets the desktop-web layout with a 1.0 CSS-pixel UI scale (Interface size still multiplies it).

### Untouched
- Phone layouts, native television/desktop layout, goldens, playlist logic, playback routes, timeshift, Picture-in-Picture and the backend are unchanged.

## [0.11.12] - 2026-12-28 (client)

### Added
- Pause and resume, 10-second rewind/fast-forward inside the current program, previous/next program skip across the guide, and Back to Live on desktop, web and native phone.
- Off-live feedback: the desktop OSD shows the paused/behind/ahead status and a Go live action (the transport controls are now enabled and focusable); the phone UI adds a transport bar under the picture and replaces the LIVE pill with PAUSED, BEHIND or AHEAD, with a Go live button while off-live.
- The channel keeps a virtual timeline offset while paused or seeking; manual seeks suppress the wall-clock resync, and a channel switch or Back to Live resets the offset. Server-transcoded sources reload at the requested position; direct/local sources seek in place.
- Closing the browser Picture-in-Picture window now pauses the channel instead of continuing audio in the background; returning to the tab through PiP keeps playback in the page.

### Fixed
- Picture-in-Picture close no longer leaves the channel playing off-screen with no visible picture.

## [0.11.11] - 2026-12-28 (client)

### Changed
- Web playback now prefers the allowed media-server transcode (Jellyfin) over the local FFmpeg WASM re-encode for unsupported formats; direct play and the cheap local MKV remux stay first. Full local transcode remains the fallback when the source or the viewer disables server transcode.
- The variant E phone layout now also runs on native mobile builds: the phone form factor boots into the tabbed TV/Guide/Channels/Settings shell with the compact video card, Geist/ink theme, safe-area geometry and the same touch gestures instead of the old phone mosaic. The television/desktop layouts stay unchanged.
- Added a "Continue watching in the app" call to action on the phone web home tab. It opens the installed Android app straight on the current channel via a `playheadtv://watch` deep link (with an Android `intent://` package target), where playback does not need browser transcoding.

### Fixed
- Android deep links received while the app is running tune the requested channel, and a cold start from the link uses it as the initial channel.
- Phone UI Back on a non-TV tab returns to TV; Back on the TV tab shows the exit confirmation instead of opening the legacy mosaic.

## [0.11.10] - 2026-12-27 (client)

### Changed
- Local FFmpeg WASM transcode now adapts to the rendered video surface: the output height follows the display size and device pixel ratio (a phone portrait card uses 360p, a wide surface up to 720p), with a bitrate cap, 24 fps and CRF. If measured speed falls below 0.9x real time the profile steps down (height, fps, bitrate) and restarts at the current position; rotating or resizing to a different surface height does the same.
- Use the multi-threaded `@ffmpeg/core-mt` 0.13.0 core when the page is cross-origin isolated, falling back to the single-threaded core otherwise. The multi-threaded core runs HEVC decode + H.264 encode around an order of magnitude faster than the single-threaded core on the same machine.

### Fixed
- Removed the 0.11.9 preference for media-server transcode on HEVC/H.265. The route ladder is local-first again: direct, local remux, local transcode, then the allowed server fallback only when no local route exists. No server load is added for HEVC.

## [0.11.9] - 2026-12-27 (client)

### Fixed

- **Web sign-in fields accept Backspace and caret/arrow keys again.** Flutter
  web's capture-phase keyboard handler prevented the default action of keys it
  dispatches to the Flutter focus tree (Backspace, Delete, arrows, Home/End)
  even while focus was inside the real HTML e-mail/password inputs of
  `WebCredentialsForm`, so typing worked but erasing did not. The new
  `web/credentials_keyboard.js`, loaded before Flutter in `web/index.html`,
  stops keydown/keyup propagation for fields inside `#playheadtv-sign-in` while
  leaving Tab and Enter on their existing paths. Node regression:
  `test/credentials_keyboard_test.cjs`.
- **Phone-web pull-to-refresh now refreshes the guide.** The web shell disables
  browser overscroll (`overflow: hidden; overscroll-behavior: none`) and
  Flutter consumes touch gestures, so Chrome's native pull-to-refresh never
  fired; the earlier silence was intentional shell CSS, not a browser glitch.
  `PhoneShellLayer` now wraps the tab content in a `RefreshIndicator`
  (`phone-refresh`) with always-scrollable lists, and `_refreshPhoneData` runs
  `ScheduleSyncer.syncNow` plus `refreshAvailability` without reloading the
  page or interrupting the stream. Covered by `phone_web_shell_test.dart`.
- **HEVC/MKV channels no longer stall in the local FFmpeg WASM re-encode; an
  allowed media-server transcode is preferred.** Channel 4 (`Sai de Baixo`,
  1280x720 HEVC/AAC MKV) was routed to `localTranscode`, which decodes HEVC and
  re-encodes H.264 in single-threaded WASM. On the desktop in a mobile viewport
  the first frame took 13.5 s, only 3-5 s stayed buffered, and playback hit
  `readyState=2` stalls at 22 s and 24 s; a phone is slower still and showed the
  repeated load/freeze/black/frames pattern. `PlaybackOffer.preferServerTranscode`
  is now set for HEVC/H.265 when no direct or remux route exists, and
  `decidePlaybackRoute` picks an allowed server transcode before that local
  re-encode. H.264 MKV local remux stays first, and the local transcode stays as
  last resort when the viewer disables server fallback. On the same item the
  server route reached the first frame 9.3 s after the probe started, stayed at
  `readyState=4` with ~25 s buffered and advanced 320 ms/s (3 dropped frames).
  Tests: `playback_plan_test.dart`, `web_media_capability_chrome_test.dart`.

## [0.11.8] - 2026-12-27 (client)

### Changed

- **The mobile web client uses the Guide-first redesign (variant E).** On a
  browser whose viewport is in the phone form factor, the player page now draws
  the redesign instead of the television overlay: a persistent bottom bar with
  **TV, Guide, Channels and Settings** tabs, a compact 16:9 video card with a
  quiet Live/quality/channel OSD (tap the picture to toggle it), an action row
  (Guide, Channels, CC, Audio, Dimmer), the tuned channel's on-air agenda as
  the main card, and a horizontal channel strip that starts at the tuned
  channel. The Guide tab lists every channel with its current programme,
  progress and next programme, plus a Timeline chip that still opens the full
  guide grid; the Channels tab is the touch-first full list; the Settings tab
  shows the Connection, Player and Device groups on the admin palette and
  Geist type, and the existing settings subpages and dialogs follow the same
  theme. The shell reuses the offline schedule cache through
  `lib/phone/phone_schedule.dart`, keeps the video surface mounted (opacity
  zero, pointers off) while another tab or the guide covers it so browser
  playback and audio continue without detaching the element, and leaves the
  television and native phone layouts untouched (`isPhoneWebUi` gates it to
  the browser in the phone layout). The full-width channel banner is skipped
  on phone-web; a pending switch is announced by the quiet OSD. A fresh
  phone-web boot goes straight to the player.
  Geometry lives in `lib/ui/phone_layout.dart` (safe insets, centred column,
  landscape height cap); the admin palette and font are in
  `lib/ui/phone_theme.dart` and `assets/fonts/GeistVariable.ttf`. Covered by
  `test/phone_web_layout_test.dart`, `test/phone_web_schedule_test.dart` and
  `test/phone_web_shell_test.dart`; `ARCHITECTURE.md` "Phone-web layout
  (variant E)".

## [0.11.7] - 2026-12-27 (client)

### Added

- **Settings is grouped into sections and subpages.** The flat Settings list
  became three root sections — Connection (Connection, Server, Plugins, Offline
  cache), Player (Playback, Picture & overlays, Sound) and Device (Remap
  controls, System) — with the former rows preserved on their group pages and
  the same `settings-*` keys, values and six-button behavior. Playback holds
  the preload lead, channel switch delay, Select/guide shortcuts, transcode
  choice and Android video engine; Picture & overlays holds interface size,
  guide picture, animations, channel-change fade, banner, dimmer and clock;
  Sound holds leveling; System holds full screen, log level and Diagnostics.
- **Web playback continues in the background and supports Picture-in-Picture.**
  Settings -> Playback on a browser has two new choices, both on by default:
  `Continue in the background` keeps the channel playing when the tab is hidden
  (native platforms still tear down on hidden/paused), and `Picture-in-picture`
  lifts the `<video>` element's `disablePictureInPicture` hint and registers a
  Media Session `enterpictureinpicture` handler so Chrome can enter automatic
  PiP when the viewer switches tabs (Chrome 134+ desktop, subject to Chrome's
  eligibility and permission prompt), while also allowing explicit PiP on
  Chrome Android 105+ and other supporting browsers. The decorative mosaic
  preview and gap slate never become PiP candidates. With the setting off the
  handler does nothing, which also blocks Chrome 142+'s browser-initiated Auto
  PiP. Background playback is gated by a small pure lifecycle policy
  (`lib/services/playback_lifecycle.dart`) and covered by
  `test/playback_lifecycle_test.dart`; the Chrome video suite checks the PiP
  capability and element policy. Settings tests cover the grouped pages and
  the new defaults (`test/settings_sections_test.dart`).

## [0.11.6] - 2026-12-27 (client)

### Fixed

- **Long copied-MKV channels no longer freeze forever on a Media Source gap.**
  A 15-minute production watch of channel 200 (`007 24 Horas`, H.264/EAC3 MKV
  local remux) froze at 02:25:06 UTC and stayed on the same frame for the rest
  of the run: video frames stopped at 1495, `currentTime` stopped at 5330.074,
  `readyState` dropped to 2 while 29.36 s were still buffered ahead, and no more
  range requests were made because the pump had reached its 24 s ahead
  high-water mark. Root cause: FFmpeg's fragmented MP4 output for a copied
  window shifted the video track forward by the H.264 B-frame delay and AAC
  encoder padding extended the audio track past the window (first chunk: video
  start 0.083 s, audio end 6.089 s for a 6.006 s source window). Appending the
  next window with the cue timestamp made the two windows overlap; Chrome's
  MSE overlap processing trimmed the old range back and left a 0.125 s hole
  (observed `6610.479 -> 6610.604`), which the element never crossed. The
  worker now trims each copied window to the exact source cue span with `-t`
  and muxes with `dash+negative_cts_offsets+delay_moov` (pure argument builder in
  `client/web/ffmpeg/transcode_args.js`), so every appended range touches the
  next one; a production replay after the change showed zero range gaps and
  playback advanced normally. The Node planner test also covers the arguments.
- **A stalled `<video>` below HAVE_FUTURE_DATA with data buffered ahead now
  reaches the watchdog.** `_checkPlayback` used to reset its progress timer and
  return whenever `readyState < HAVE_FUTURE_DATA`, treating every such state as
  ordinary buffering. With the pump already waiting on its high-water mark this
  made a gap/decoder stall unrecoverable forever. `webStallBehindBufferedData`
  now distinguishes genuine buffering (nothing buffered ahead) from a stall
  with data past the clock (> 0.25 s ahead), so the existing 2.5 s recovery
  repositions the local playback. Regression covered by
  `web_video_engine_chrome_test.dart` (fails on the old code) and
  `playback_plan_test.dart`.


## [0.11.5] - 2026-12-26 (client)

### Fixed

- **A short H.264/MKV clip no longer fetches its last cluster forever while
  channel loading.** The Matroska window planner now marks the window that has
  no later keyframe (or already reaches the end of the file) as `eof`, and the
  Dart look-ahead pump stops after appending it instead of asking for the same
  tail with a timeline end that kept moving past the source. A 29 s Fox Kids
  bumper left the channel on its spinner and produced thousands of range
  requests and Mixed Content warnings (an injected `fetch` wrapper attributes
  them to its own script); with the EOF flag the pump ends at the tail and the channel advances normally.
  Also stops the pump if a window does not advance the timeline. The pure JS
  planner test runs in CI (`client/test/transcoder_window_test.cjs`).
- **Diagnostics name the selected channel, not the unit index.** `_diagPlayback`
  read `_channels[_currentIndex]` (the schedule-unit index) instead of
  `_channels[_channelIndex]`, so a Fox Kids bumper on channel 103 was reported
  as channel 30 Séries Retro. It now reads the selected channel and guards the
  index.

## [0.11.4] - 2026-12-26 (client)

### Fixed

- **Superseded channel opens are cancelled immediately.** Every load generation
  owns a cancellation token; a newer switch (or stall release) cancels all opens
  started for the old generation. On a playback that implements
  `OpenCancellable` (the web `<video>` playback), the pending controller is
  disposed right away: its pool slot is freed, the in-flight FFmpeg range fetch
  is aborted and the worker terminated, instead of keeping the slot busy until
  the 20 s open timeout. This closes the pool-overflow / retry cascade that the
  0.11.3 production benchmark exposed when rapid zapping hit slow local remux
  channels (overflow 46, 53 open timeouts against 14 and 4 in the 0.11.2
  baseline). The `loading_navigation_test.dart` case accepts either the
  immediate cancellation log or the late-abandon log, since the native engine
  does not opt into `OpenCancellable`.

## [0.11.3] - 2026-12-26 (client)

### Fixed

- **Rapid zapping no longer leaves stale loads competing with the switch that
  replaces them.** Releasing a deferred switch at the channel-load stall bound
  now starts a fresh load generation, so the stalled load is abandoned at its
  next generation check and a controller it creates late is disposed instead of
  overwriting the channel on air (`_armStallRelease` in `main.dart`). The
  integration test covers the deferred release, the late open and the absence
  of pool overflow (`integration_test/loading_navigation_test.dart`).
- **A browser playback disposed during `open()` no longer starts a local
  transcode fallback.** The open now keeps its own epoch and checks
  disposed/parked/epoch after every `await` and before every fallback; a
  cancelled remux can no longer log "retrying as a local transcode", create a
  second FFmpeg session or disturb the newer open (`WebVideoPlayback`,
  `test/web_video_engine_chrome_test.dart`).
- **Abandoned web transcoding work stops, and MKV headers are cached.** Each
  `playhead_transcoder.js` session owns an `AbortController`; dispose aborts
  in-flight range fetches and checks `session.disposed` after every await.
  MKV index parsing is cached across sessions in an 8-entry LRU with a 5-minute
  TTL, and the cluster scan stops at the first audio track present instead of
  walking the whole copied window synchronously on the page thread. This
  removes the 4-7 s head/cues refetch on a channel revisit and the main-thread
  stall measured during rapid channel changes.
- **Optional stream rules no longer add 3 s to every channel load or keep a
  request slot after a timeout.** The request budget is passed into the HTTP
  request (covering the request-slot wait as well as the read), a per-channel
  single-flight shares one request between concurrent loads, and an unreachable
  result is remembered for a short failure window instead of retrying on every
  zap. The channel load waits at most 250 ms for tier-3 rules and continues on
  what it has; a late response still fills the cache for the next load
  (`PlayheadApi`, `StreamPreferencesService`, `_loadAndPlayChannel`).

## [0.10.2] - 2026-12-26

### Fixed

- **SQLite reads no longer wait behind long write transactions.** The storage
  layer now keeps one dedicated writer connection (writes stay serialized) and
  a separate four-connection read pool (`query_only`, `busy_timeout`), so WAL
  readers proceed while the materializer or pullsync holds a multi-row
  transaction. Before the split, `GET /stream-preferences/config` measured
  median 416 ms / p95 2.37 s / a 12 s timeout on a live instance while those
  workers ran; the new test holds an open write transaction and requires an
  outer read to finish within 2 s.

## [0.11.2] - 2026-12-26 (client)

### Added

- **Web local route ladder and MKV remux (codec support phase 0/1).**
  `decidePlaybackRoute` (`lib/video/playback_plan.dart`) picks direct play,
  then local remux, then local FFmpeg WASM, then the media server (only when
  allowed), then the unplayable notice; a local route is never skipped because
  the server happens to allow transcoding. `PlaybackCapability.offer` exposes
  the routes per item shape, and the web probe offers `localRemux` for MKV
  whose video is H.264 while the FFmpeg bridge is present. The FFmpeg worker
  can now copy H.264 (`-c:v copy -tag:v avc1`) from the synthetic Matroska
  window while converting only audio to stereo AAC; if MSE rejects a copied
  stream the playback retries the item with the full local transcode. On a
  small H.264/AC3 MKV fixture a 3 s copied window took 143-386 ms against 540 ms
  for the full re-encode. Matroska Cues are filtered to the video track before
  selecting windows: a Cues element normally carries a point per track, and an
  audio cue can point at a cluster whose video keyframe is seconds later, which
  left holes in the copied timeline (measured on a 1920x1080 MKV: video cues
  kept the buffered range contiguous and playback advancing past 35 s). If a
  copied window fails during setup or playback, the player restarts as a full
  local transcode at the current position. The runtime WebCodecs probe
  (`web/webcodecs/playhead_webcodecs_probe.js`, `WebCodecsProbe`) reports
  decode/encode support at boot (a measured Chromium answers video
  H.264/VP9/AV1 decode and software Main-profile H.264/VP9/AV1 encode, but no
  HEVC or AC3/EAC3 decode and no AAC encode); the client reports
  `local_remux`, `webcodecs_video_decode` and `webcodecs_audio_decode` with
  `PUT /client-capabilities`. WebCodecs route playback remains phase 2.
- **Web codec support: local FFmpeg WASM transcoding fallback.** The web
  client now ships a pinned `@ffmpeg/core` 0.13.0 (`tool/fetch_web_ffmpeg.sh`,
  `web/ffmpeg/`) and falls back to transcoding items the browser cannot play
  (HEVC/MKV, AC3/EAC3, AVI, ...) instead of refusing them. Under cross-origin
  isolation a SharedArrayBuffer bridge lets the page fetch HTTP range requests
  in the main thread and serve them to the FFmpeg worker, so HTTP media works
  from an HTTPS page; Matroska windows are built from the original Info/Tracks
  plus only the requested clusters (the active audio track is selected and
  downmixed to stereo AAC). Fragmented MP4 windows are appended to a
  MediaSource and the 500 ms playback watchdog still verifies progress. The
  first fallback path was validated in production on HEVC/MKV and AVI items
  with `currentTime` advancing and buffered ahead; the Caddy static route
  needs `/ffmpeg/*` and `Cross-Origin-Opener-Policy: same-origin` /
  `Cross-Origin-Embedder-Policy: credentialless`.
- **Media-server transcode fallback policy (admin).** Migration `0042` adds
  `media_source.transcode_fallback` and `transcode_user_choice`. The admin
  media-source editor exposes both (the second only when the first is on, and
  the API refuses user choice without fallback); an update that omits them
  keeps the stored policy. Existing sources default to off.
- **Client capabilities reported to the server and media server, abstractly.**
  `ClientCapabilities` (`lib/video/client_capabilities.dart`) describes
  video/audio codecs, containers, direct-play profile and local transcode;
  devices report it with `PUT /client-capabilities` (stored on the device row),
  and `GET /epg` annotates entries with `source_type`, the transcode policy
  and `client_supports` computed for the reporting device. `PlaybackResolver`
  (`lib/media_source/playback_resolver.dart`) is the source-adapter seam:
  `JellyfinPlaybackResolver` asks `POST /Items/{id}/PlaybackInfo` with a
  DeviceProfile built from those capabilities when fallback is allowed and the
  item is unsupported, and resolves the returned transcoding URL; future
  sources add a resolver instead of branching the player. Admin
  `MediaSourceDialog` gains the two switches, and Settings shows the per-device
  "Transcode unsupported formats" row only when a loaded source allows it.
  Backend tests: `internal/api/client_capabilities_test.go`.

- **Client: one-screen connect with account sign-in or pairing code.**
  `PairingPage` now offers **Sign in** (default on web, desktop and phone) and
  **Pairing code** (PIN/QR, default on television) on the same screen. Sign in
  posts the e-mail/password with the device identity to the new public
  `POST /pair/credentials`, which verifies the `app_user` like `/pin/approve`,
  mints a device-scoped token (never an admin session) and returns the Jellyfin
  URL/key in one step; while no Jellyfin source is configured it answers 422 and
  the form asks for the URL/key inline. The pairing-code tab requests `/pair`
  only when selected. Adds the `web` device platform to the client and tests for
  both modes, including the Jellyfin bootstrap and phone layout.
- **Client web: guide title pass and per-channel schedule store.** The web
  guide shows all title rows in one frame instead of two rows per frame (26
  notification frames on a 52-channel guide), and the guide's details backdrop
  requests `maxWidth=640` instead of 1920. The IndexedDB schedule store now
  stores one record per channel instead of one row per entry: the 48 h / 52
  channel benchmark moved from 7,614 ms to 1,247 ms on cold fill, 390 ms to 56
  ms on incremental apply and 1,853 ms to 689 ms on reopen. On the live web
  trace `epg_open` script time fell from 1,565 ms to 767 ms and
  `epg_navigate` from 1,665 ms to 766 ms, with jank frames 23 -> 11 and 35 ->
  11. Also adds `client/perf/budgets.json`, `client/tool/check_perf_budget.py`,
  and console trace capture plus redacted reports in `bench_web_journey.py`.
- **Client: full-journey performance baseline and harness.** Added
  `integration_test/perf_journey_test.dart`, `tool/bench_journey.sh` (desktop
  profile and Android emulator/device) and `tool/bench_web_journey.py` (Chrome
  against a real backend through a same-origin proxy), plus the per-phase memory
  profile (RSS, Chrome process-tree RSS and CDP JS heap) and the 2026-12-24
  baselines under `client/perf/`. Covers boot, mosaic, playback, OSD, guide
  navigation/details, track picker, dimmer, debug overlay, channel changes,
  settings pages, remap capture, offline cache, plugins, diagnostics, pairing
  and exit. Refresh of `perf_probe.dart` adds `/proc` RSS/CPU fallback on Android
  and logcat-safe chunked JSON.
- **Client: web playback parity (#195).** The browser decision is the
  capability seam, not a browser check: H.264/AAC MP4 is probed through
  `MediaCapabilities` and plays; MKV/AC3/EAC3/DTS are unsupported and make no
  player or stream request, showing `UnplayableNotice` and resuming at the
  next programme; an `open` failure with `MEDIA_ERR_DECODE`/`MEDIA_ERR_SRC_NOT_SUPPORTED`
  throws `UnsupportedMediaException` (same #109 path, checked in Chrome);
  unknown metadata still plays. A channel continues into its next programme on
  one `<video>` element (`pool.created=1`; 20 repoints `created=1/reused=20`),
  with two elements for the 800 ms crossfade or a hard cut when the probe says
  one. The OSD hides CC/audio controls (`MediaTracks.none`,
  `supportsPairedAudio` false). Diagnostics now has Video engine and Player
  capabilities rows (`players at once`, paired audio, opens at position) and
  the debug overlay reports engine capabilities while saying process CPU/RSS
  are not available in a browser instead of drawing zeroes. Chrome tests:
  `test/web_parity_chrome_test.dart` and the expanded
  `test/web_video_engine_chrome_test.dart`.
- **Client: Flutter web target, PWA shell, keyboard input and CI (#194).**
  `client/web/` now carries the real Flutter web shell: `index.html` (Playhead
  TV title/meta/theme, viewport-fit, no overscroll), `manifest.json` (standalone,
  colours, 192/512 and maskable icons) and favicon/icons generated from the
  wordmark by `tool/brand_icons.py` (CI identity gate covers them).
  `tool/package_web.sh <version>` builds the bundle with
  `--dart-define=PLAYHEADTV_CLIENT_VERSION`, `--pwa-strategy=none` and
  `--no-web-resources-cdn`, removes the unregistered service worker file,
  verifies the version define and writes `playheadtv-web-<version>.tar.gz`
  plus checksums. CI runs a Chrome boot smoke (`test/web_boot_chrome_test.dart`,
  real `main()` to the Server address first screen) and the web build.
  Keyboard: Backspace joins Escape as Back outside text fields
  (`isTextEditingFocused` keeps it editing the focused field), arrows/Enter/
  digits match the remote. Browser form factor resolves once from the viewport
  using the phone shortest-side rule; native-only rows stay hidden (Settings
  full-screen/video player, Diagnostics file bundle) and the browser has no
  update overlay or exit dialog. `client/README.md` documents the web build,
  deploy and keys; validated in Chromium 151 and Firefox 162 pairing against a
  same-origin backend and listing channels with the bearer token.
- **Backend: browser access with CORS and bearer auth (#193).**
  `PLAYHEADTV_ALLOWED_ORIGINS` is a comma-separated exact-origin allowlist
  (`scheme://host[:port]`, normalized, no wildcard; invalid entries warn and
  are ignored). `internal/api/cors.go` wraps `RequireAuth` from the outside:
  allowed preflights answer `204` with `GET, POST, PUT, DELETE, OPTIONS` and
  `Authorization, Content-Type, If-None-Match, Range`; allowed actual responses
  carry `Access-Control-Allow-Origin`, `Vary: Origin` and expose `ETag`,
  `Content-Range`, `Retry-After` and `X-Epg-Revision`; `401`/`403` responses
  carry the CORS headers too, and disallowed origins get none. The browser
  keeps using `Authorization: Bearer <device token>` stored in browser storage,
  with no cookie session, and pairing uses the existing public endpoints.
  `GET /epg/changes` now sends `Cache-Control: no-cache`, `ETag` and
  `Vary: Authorization`, answering `If-None-Match` with `304` like `/epg`.
  Tests in `internal/api/cors_test.go`; documented in `ARCHITECTURE.md`,
  `deploy/README.md` and the root `README.md`.
- **Client: the web schedule store on IndexedDB (#190).** The browser build of
  `ScheduleCache` (`lib/platform/web/indexeddb_schedule_cache.dart`, over
  `idb_shim`) keeps channels, entries (keyed `[channel_id, id]`, indexed by
  `[channel_id, start_at, end_at]`), sync state and meta in IndexedDB and serves
  the synchronous guide reads from a `ScheduleModel` in memory. An apply runs
  on a fork and writes the net rows and requirements in one transaction before
  the fork becomes the live copy, so a failed write keeps the previous copy; a
  database of another schema version is recreated empty. The platform asks the
  browser for persistent storage and falls back to the in-memory store when
  IndexedDB cannot be opened. One contract suite runs against SQLite, against
  IndexedDB over the in-memory factory and against Chrome's real IndexedDB
  (CI); a 48 h, 52-channel benchmark is recorded in `docs/ARCHITECTURE.md`
  (59,904 entries, cold fill 7.6 s, incremental 0.39 s, 6 h window read 54 µs,
  reopen 1.85 s).
- **Client: web platform services (#191).** The browser composition now serves
  the log (a bounded in-memory ring exposed to Diagnostics plus a console
  mirror), config (localStorage `playheadtv_config` plus a typed URL-query
  whitelist), device identity/pairing (a browser id kept in localStorage; the
  pairing token lives in `shared_preferences`/localStorage), the Screen Wake
  Lock when available, and an IndexedDB art cache with an in-memory fallback.
  Absent capabilities are hidden: no full-screen row, no mosaic exit dialog,
  no updater, no file bundle (Diagnostics shows the ring instead). The real
  client compiles with `flutter build web` and boots through pairing to the
  channel list; validated in Chromium and Firefox against a local mock backend
  and covered by the new Chrome and VM capability tests.
- **Client: the web video engine and its capability probe (#192).**
  `WebVideoEngine`/`WebVideoPlayback` (`lib/video/web_playback.dart`) play a
  source through one `HTMLVideoElement` per playback (drawn as a Flutter
  platform view), with open-at-metadata, play/pause/seek/volume/loop,
  live position/duration/buffered/size/ended/dropped-frame state, media errors
  mapped to `UnsupportedMediaException`/`StateError`, and element reuse through
  `PlaybackPool` (`repoint`/`park`; 20 repoints measured with `created=1,
  reused=20`, no leaked elements). `MediaCapabilityProbe` maps the catalog's
  video/audio/container metadata to browser MIME/codec strings, asks
  `navigator.mediaCapabilities.decodingInfo` with `video.canPlayType` as
  fallback (H.264/AAC MP4 supported, MKV and AC3 unsupported, missing metadata
  unknown), and caches the answers; the mosaic preview asks the same probe
  before building its player. `PlaybackCapability.maxConcurrentDecoders` is 2
  for the browser after two simultaneous elements were measured in desktop
  Chrome (hard cut when the probe says 1); the pool preloads and cross-fades
  with two, and an unsupported item shows the unplayable notice without
  creating a player and resumes at the next programme. `EpgClip` carries the
  container/audio metadata through cache JSON and tail copies. Measured in
  desktop Chrome 151: preview open 26–32 ms, channel open 60–89 ms (on air
  169–248 ms), 0–2 dropped frames of 38–65, two elements 0 dropped;
  validated in a real web build against a local mock backend (MP4 playback,
  MKV skipped to next programme, 2-element crossfade). Chrome tests:
  `web_media_capability_chrome_test.dart`, `web_video_engine_chrome_test.dart`.

### Changed

- **Client: the platform edges moved behind ports, so the domain is plain
  Dart.** Sync, EPG reads, channel switching, the playback pool and the playout
  state no longer import `dart:io`, SQLite, `fvp`, `video_player`,
  `path_provider` or `dbus` directly; they read `ScheduleCache`, `ArtStore`,
  `LogSink`, `SessionMarker` and the OS services through
  `lib/platform/ports.dart` and the composition root `Platforms.current`
  (`lib/platform/platform_io.dart` on the native clients,
  `lib/platform/platform_web.dart` for a browser). Native behaviour is
  unchanged; the new `platform_boundary_test.dart` fails the suite when a domain
  file imports a native package again, and `platform_ports_test.dart` runs a
  full sync against an in-memory store with no disk or FFI. First phase of the
  web client roadmap (#188, #189).

### Fixed

- **Web playback: a channel no longer stays frozen on its first frame after an
  element detach or a silent pause.** When Flutter detached the pooled
  `<video>` during a channel switch, Chrome rejected the pending `play()` with
  `AbortError` ("the media was removed from the document"); the old catch
  treated it as an autoplay block and waited for a gesture, leaving the channel
  paused until the next key/click or channel change. `WebVideoPlayback` now
  retries an interrupted play once the element is connected, and only
  `NotAllowedError` waits for a gesture. A 500 ms watchdog verifies that
  `currentTime` is actually advancing while playback is wanted, resumes a
  paused element even when its `pause` event never arrived, and reloads the
  source at the current position if the clock is stuck with media ready.
  Chrome tests: `test/web_video_engine_chrome_test.dart` ("playback recovers
  when the element is detached while play() is pending", "playback resumes
  when paused while detached and reattached").
- **Web playback: the first programme after tuning no longer freezes.** The
  player called `play()` before Flutter mounted the platform view; when the
  `<video>` entered the document the browser paused it on its own, leaving the
  channel frozen on its first frame until the next programme (channel changes
  and tab returns repeated it). `WebVideoPlayback` now listens for that
  browser-initiated pause and resumes when playback is still wanted and the
  element is connected; the app's own pause/park paths clear the wanted flag
  first, so they are untouched. Chrome test:
  `test/web_video_engine_chrome_test.dart` ("a browser pause while playback is
  wanted is resumed").
- **Tuning into a short clip near its end no longer freezes on the final
  frame.** `transitionDelay` (`lib/preload_lead.dart`) now keeps the positive
  remaining time of a real clip (a channel switch or resync joining a 5 s
  filler near its end) instead of clamping it to the 5 s malformed-item floor,
  which left the picture ended until the timer fired and repeated the freeze
  after each late seek. The floor still protects non-positive/malformed
  durations. Tests: `test/preload_lead_test.dart` ("transitionDelay ...").
- **Stream selection rules load on paired clients without 401s.** The web
  client's stream-preferences refresh now reads `GET
  /stream-preferences/config` (global) and `GET /stream-preferences/meta` with
  its device token and never calls the session-only
  `/stream-preferences/me`; paired devices can read the channel/global rules
  (backend 0.9.1), so tiers 3-4 actually apply and startup no longer logs
  repeated 401s. Tests: `test/stream_preferences_service_test.dart`,
  `backend/internal/api/auth_test.go`.
- **Web connect screen: a real HTML sign-in form for password managers and
  screen readers.** Flutter web only exposes one transparent input while a
  field is focused, so Bitwarden/Chrome could not find the e-mail/password pair.
  The web credentials view now renders a labelled `<form>` with
  `<input type="email" name="email" autocomplete="username">` and
  `<input type="password" name="password" autocomplete="current-password">`
  (plus a submit control), syncs both directions with the Flutter controllers,
  reads the DOM again before submitting (for managers that fill without an
  input event), and keeps Tab order e-mail -> password -> Connect. The connect
  page enables Flutter web semantics while visible, the two mode buttons carry
  selected state and are activated by Enter/Space, the PIN/QR/error/loading
  states carry semantic labels and announcements, and native credential fields
  use an `AutofillGroup` plus `finishAutofillContext(shouldSave: true)`.
  Chrome test: `test/web_credentials_form_chrome_test.dart`; DOM verified in
  the deployed bundle.

### Fixed

- **Rapid web channel changes no longer retain discarded `<video>` elements.**
  `WebVideoPlayback.buildView` registered a unique platform-view factory per
  playback, and the closure captured the playback's `<video>`. Flutter Web's
  `PlatformViewManager` keeps its factory map for the lifetime of the page and
  has no unregister, so every player built beyond the two pool slots (rapid
  zapping overflow) left one detached video element in the DOM: a production
  run of 88 human-paced switches (mean 0.76 s) after GC kept 21 of 22 created
  videos, growing CDP DOM nodes from 234 to 976 while the JS heap itself stayed
  near 43 MB. The page now registers one shared factory and passes the element
  id through `HtmlElementView.creationParams`; `dispose` removes the id from the
  element map. The Chrome test creates and disposes 12 playbacks and asserts one
  registration and an empty map afterwards.
- **A playback pool overflow keeps the `localRemux` route.** The overflow branch
  of `PlaybackPool.acquire` omitted `localRemux`, so a rapid channel change that
  overflowed the two slots on an MKV H.264 item fell back to the slower full
  local transcode. `playback_pool_test.dart` covers the flags on overflow.

## [0.10.1] - 2026-12-26

### Added

- **Backend: client capabilities carry local-remux and WebCodecs probe
  fields.** `PUT /client-capabilities` accepts, normalizes and stores
  `local_remux`, `webcodecs_video_decode` and `webcodecs_audio_decode` on the
  device row (the existing JSON column, no migration); older clients that omit
  them keep the same response shape. Tests:
  `internal/api/client_capabilities_test.go`.

## [0.10.0] - 2026-12-25

### Added

- **Backend: media-source transcode fallback policy and client capability
  reporting.** Migration `0042_transcode_capabilities.sql` adds
  `media_source.transcode_fallback`, `media_source.transcode_user_choice` and
  `device.capabilities_json`/`capabilities_updated_at`. `GET/PUT
  /media-sources` carry the policy (user choice requires fallback; omitted
  fields preserve the saved values); `PUT /client-capabilities` lets a device
  token report its codec/container profile, item overrides and local-transcode
  support; `GET /epg` enriches entries and tail clips with `source_type`, the
  source policy and `client_supports` computed from that device profile.
  Admin media-source editor exposes the switches; MCP media-source tools expose
  them too. Tests: `internal/api/client_capabilities_test.go`.

## [0.9.1] - 2026-12-24

### Added

- **Backend: paired devices can read the shared stream-selection rules.**
  `GET /stream-preferences/config` and `GET /stream-preferences/meta` now
  accept a device token (the playback client applies the channel/global
  cascade); `/meta` for a device reports the revision of the shared
  `stream_preference_rule` rows, since a device has no personal preference
  row. `PUT` on both and the personal `GET`/`PUT /stream-preferences/me` stay
  session-only. No database migration. Tests:
  `internal/api/auth_test.go` (device reads config/meta, PUT and `/me` keep
  401).

## [0.9.0] - 2026-12-24

### Added

- **Backend: credential sign-in for the connect screen.** New public
  `POST /pair/credentials` verifies an `app_user` e-mail/password with the same
  bcrypt, constant-time and per-address rate-limit rules as `/pin/approve`,
  then mints a device-scoped token (never an admin session) and returns the
  Jellyfin URL/key in one response; when no Jellyfin source exists yet it
  answers 422 with the same URL/key requirement as the PIN flow. Adds the `web`
  device platform to the backend and admin Devices page, with backend tests for
  happy path, indistinguishable credential failures, Jellyfin bootstrap, input
  validation, body limit and rate limit; no database migration.

## [0.11.1] - 2026-12-15 (client)

### Fixed

- **The guide stopped where the first download ended, and every channel went
  blank past that hour.** The backend reports its materialisation horizon
  (`horizon_ms`), which sits past the window the client keeps by the frozen head
  the backend materialises on top of it (now + window + the kept head). The
  syncer recorded that horizon as the client's own end and asked the next tail
  up to it — while the apply stores nothing starting past the window: the rows
  came back and were dropped on the way in, and the frontier had already moved
  past the cap, so the gap was never asked for again. A box installed on the 13th
  showed a full guide until `install + 48 h` and empty cells ever after, on every
  channel (measured: `GET /epg/changes` horizon 4h20m beyond the stored window;
  the newest stored row 4h16m behind the recorded frontier).
  The tail and the bookkeeping are now capped at `cache.horizonEnd`. A copy
  written by the broken build is repaired on its first refresh: an end recorded
  past the window is lowered to the last row the channel really holds and the
  missing band is fetched in one tail (the head is not trusted for that refresh,
  since its token was recorded by the same build).

## [0.11.0] - 2026-12-13 (client)

### Changed

- **The player keeps two players alive for the whole session** (`PlaybackPool`,
  `lib/video/playback_pool.dart`). A channel change is now a role swap: the idle
  player is pointed at the new source — the same `mdk.Player` on the desktop, a new
  media item on the same host Media3 player (and its surface and texture) on
  Android — instead of a native player being built and the previous one destroyed.
  Measured on the desktop, **20 channel changes built zero players and released
  zero**, with every open between 60 and 135 ms in `prepare` and no kernel trap.
  That create/destroy churn is the path that killed libmdk's read thread with
  SIGSEGV on 2026-12-10 and 2026-12-11 (`PacketCache::seek` while opening,
  `FrameReaderImpl::seekTo` while seeking).
- The capability lives on the playback, not on the engine:
  `RepointablePlayback` (`repoint` + `park`) is implemented by the two engines
  that own their native player. The `video_player`-based engines cannot be
  pointed elsewhere, so the pool creates and disposes around them exactly as
  before — nothing above it has to know which engine is in force.
- A reused libmdk player keeps the texture it made for its first source, and
  **mdk cannot change the size of a texture it made** (fvp's own comment). So a
  source whose frame size has another *shape* — a 4:3 series after a 16:9 film, a
  1.85 film after a 4:3 cartoon, which is most of a real library — gets a player of
  its own, decided in `repoint` from the dimensions the schedule already carries,
  before the open instead of after it. Without this the picture came out squashed,
  and the near-square cases (a 16x16 placeholder texture, or a stale size) came out
  almost 1:1. Measured on a live library: `reusing the 1920x1080 texture for the
  same frame size` for the matching zaps, `a 720x530 source does not fit the
  1920x1080 texture` for the others, every tune-in in 108–193 ms.
- Two calls measured to hang and never used again: `updateTexture` on a player
  that already has a texture (the open never returned and the caller abandoned the
  unit after 20 s) and `player.state = stopped` before `setMedia` (it waits for
  the read thread to let go, which on a stream still being read is the whole
  timeout). `setMedia` + `prepare(position)` is the whole hand-over.
- Releases after a failure (an open that threw, a decoder that refused the file)
  discard the slot instead of parking it, so the next item gets a fresh player.
- Instrumentation: `pool: created player N …`, `pool: parked a player`,
  `pool: reused a player`, and a `pool:` warning plus an `overflow` counter if
  both slots are ever busy at once (the state machine's own bug, not a reason to
  build a third player).

## [0.10.24] - 2026-12-13 (client)

### Changed

- Android now defaults to the host's own Media3 player instead of libmdk. On a
  television box libmdk never reached AMediaCodec: it decoded 1080p in software,
  **two frames per second** with three of the four cores at 100%, while Media3
  played the same stream at 24 frames per second on the hardware decoder with the
  app at 56% of one core. The host player is also the only engine that reports
  dropped frames and audio underruns, so the next stutter arrives as a number.
  `fvp` and `exo` stay selectable through `video_engine`.

## [0.10.23] - 2026-12-13 (client)

### Fixed

- The OSD rebuilt itself twice a second for the whole session, at zero opacity
  (its timer keeps the progress bar live and the OSD is always mounted, hidden by
  an `AnimatedOpacity`). On a TV box that landed on the picture about once a
  second as a frame of 115 ms: the viewer sees the image stutter, the freeze
  report sees nothing, because the isolate never stopped. It now ticks only while
  it is on screen, and its build is traced (`osd.build`) so the frame it costs
  can be named.

## [0.10.22] - 2026-12-13 (client)

### Added

- A line for the slowest frame of every sample when it passes 50 ms, with the
  spans that were running: the freeze report only sees a picture that stopped for
  more than 700 ms, so a picture that drops a frame every second — what a viewer
  calls low fps — left no trace at all. The sampler also records its own cost,
  because it is one of the suspects named in that line.

## [0.10.21] - 2026-12-13 (client)

### Added

- `PLAYHEADTV_VIDEO_ENGINE` as a build define, next to the environment variable
  and the config key it already had: a phone or a box has no writable config
  file, so forcing another engine on it for a comparison meant a debug session.

## [0.10.20] - 2026-12-13 (client)

### Added

- A support knob for the libmdk sync workaround: `video_avsync_audio` in the
  config file, `PLAYHEADTV_AVSYNC_AUDIO` in the environment, or the same name as
  a build define. Off is still the default and still what ships; the knob exists
  because the workaround for mdk-sdk#179 (presentation stuck on the audio clock)
  costs an uneven cadence — 25 fps content on a 60 Hz panel arrives as twelve
  frames three vsyncs apart and then a 117 ms catch-up — and the two settings can
  only be compared on the device that shows it.

## [0.10.19] - 2026-12-13 (client)

### Fixed

- The guide parsed every channel whole to draw a window of four hours. A sync
  drops the cache's parsed rows, so the first guide open after one paid the
  parsing of all 52 channels' 48 hour guides: **7.6 seconds** with the picture
  stopped, for the few cells on screen. The overlay now reads the span it draws
  (the window plus the context on both sides); the OSD and the mosaic, which ask
  for a slice too, stopped forcing a whole channel as well.

## [0.10.18] - 2026-12-13 (client)

### Fixed

- The poster prefetch read the whole guide back from the cache after every
  apply. An apply empties the cache's decoded rows, so walking every channel to
  rebuild them froze a box for **6 to 7 seconds per sync** — with the apply
  itself taking 0.9 s and the body 236 KB, which is why the freeze did not follow
  the size of the work. The prefetch now uses the entries the sync already has in
  hand. The write-ahead-log checkpoint inside the isolate measured 0 ms, so it was
  never the suspect.

### Added

- The three writes that happen on the UI isolate right after an apply have spans
  of their own (`cache.publish`, `cache.channel_sync`, `cache.mark_synced`), and
  the prefetch is traced as `art.prefetch`. The freeze line names the piece that
  ate the window instead of pointing at the apply that had already finished.

## [0.10.16] - 2026-12-13 (client)

### Added

- The sync's own report now names the two pieces of the write that were invisible:
  `checkpoint=` (copying the write-ahead log back into the database, measured
  inside the background isolate) and `after the apply: checkpoint=, first read=`
  (what this isolate waits on its first read once the write is done). The box
  freezes for 6.6 s right after a 922 ms apply, twice in a row, on a 236 KB
  body — a cost that does not follow the size of the work, so it has to be
  measured instead of reasoned about.

## [0.10.15] - 2026-12-12 (client)

### Fixed

- The first refresh after the upgrade downloaded the whole guide again. The
  per-channel tokens live in `channel_sync`, a table 0.10.14 introduced, so a
  client that upgraded had every row stored and no token recorded — which read as
  "nothing is here" and bought 23 MB and an 11.5 s write on a box. The ends of
  each channel's copy are now read from the rows themselves, so that first
  refresh asks only for the mutable head and a short tail. The tail also never
  starts before the head ends, which removes an overlap the two requests had.

## [0.8.2] - 2026-12-12

### Fixed

- `GET /epg/changes` answered in 10 seconds on a 138-thousand-row guide: the
  range scan had no index that starts with the tenant (SQLite reached the rows
  through the series index and read the whole table), and the horizon was a plain
  `MAX(end_at)` over every row. Two indexes bring the same call to 0.13 s —
  5.21 s → 0.12 s for the range, 5.06 s → 0.007 s for the horizon, measured on a
  copy of the production database. A call that answers 2.8 KB had no business
  costing more than the download it replaces.

## [0.8.1] - 2026-12-12

### Added

- `GET /epg/changes` returns one token per channel over a fixed range, a hash of
  what each row is (id, times, item, kind) so a swapped program with identical
  times still moves it, plus `horizon_ms` — how far the materialized guide
  reaches. It is what lets a client refresh the guide incrementally instead of
  downloading all of it.
- `GET /epg` accepts `channels=a,b,c` and `end`, so a client fetches the channels
  that moved over a range whose far end does not slide with the clock.

## [0.10.14] - 2026-12-12 (client)

### Changed

- A refresh is incremental. It asks for the part of the guide an author can still
  rewrite (a small per-channel token, so an untouched channel costs no body), and
  appends whatever came after the client's own tail. It used to download and
  re-apply the whole 48h window — ~30k entries, 26 seconds of work on a TV box —
  even when one channel had moved, and the payload was anchored to "now", so its
  far end slid with the clock and no validator could ever match it.
  `GET /epg/changes` is the new per-channel summary, `GET /epg` gained `channels`
  and `end`, and the local apply has three modes (`replaceWindow`,
  `replaceRange`, `append`) so an incremental fetch never drops what is stored.
- The line that reports a stall now carries the playback as it stands at the end
  of it (`playing`, `buffering`, `ahead_ms`, `pos_ms`) and the apply reports how
  much of its wait was the island's own work. A buffer that is still full means
  the decoder had data and stopped being drained; a buffer that collapsed means
  the data never arrived. The two look identical on screen and have opposite
  fixes.
- A refresh no longer holds the UI isolate at all. Applying a snapshot is
  synchronous SQLite plus a `jsonEncode` per entry, and on a TV box it ran for 16
  to 22 seconds per sync — the picture stopped for exactly that long while the
  sound kept playing. Slicing it per channel, batching the rows and committing
  once only moved the time around (4.7 s, 5.2 s, 6.7 s, measured);
  the apply now runs on a second connection inside a background isolate, with the
  database in WAL so reading and writing never wait for each other.
- A freeze line now names the work that blocked it (`during=cache.apply`,
  `last=guide.paint+900ms`) instead of only reporting the duration.

## [0.10.6] - 2026-12-11 (client)

### Fixed (client)

- The desktop client no longer dies inside `libmdk.so.0` on a tune-in. The
  crash was `FrameReaderImpl::seekTo -> scheduleForAll` walking a corrupted
  `std::set<int>` on the SDK's read thread, always right after an open: the
  client opened at zero and seeked to the programme's position. On desktop the
  default engine now opens *at* the position (`prepare(position:)`), so that seek
  never happens. Measured on the machine that crashed: 3 of 3 runs died on the
  old path, 18 minutes across two runs on the new one, with a programme change
  and channel zaps in between.
- A freeze line now reports the wall clock alongside the monotonic gap, so a
  long stall says whether the isolate was blocked or the box was suspended
  through it.

### Added (client)

- A libmdk engine that uses the client's own player and texture
  (`video_engine: mdk`, the desktop default): it opens a source at a position
  with `prepare(position:)`, and its native player outlives one source, which the
  two-player pool will build on. Android stays on the plugin engine, where this
  crash has never been seen.

## [0.10.5] - 2026-12-11 (client)

### Fixed (client)

- The diagnostics no longer freeze the picture. The session marker was renewed
  with a synchronous write every ten seconds, in the external store the Android
  build keeps its logs in, where one write measured about 900 ms on a television
  box: the isolate stopped, the video frame stopped with it, and the sound — which
  the native player keeps — went on. The renewal is asynchronous now, a slow one
  logs itself, and a long stall line carries the frame window it cut short.

## [0.10.4] - 2026-12-10 (client)

The 0.10.3 package fixed the crash on startup, and left two visible defects of
the picture: the frame was painted into a corner strip instead of the whole
screen, and every few seconds a stale frame came back. Both were the video
engine's renderer drawing into its framebuffer with Flutter's scissor test
still enabled: Flutter asks for a partial repaint, and only that rectangle got
the new frame — the rest of the texture kept whatever was there. Upstream fixed
it by disabling the scissor around the draw (fvp 0.39.x).

### Fixed

- **The picture is whole again, and stops showing stale frames.** `fvp` moves to
  0.39.1, which disables the scissor test around its draw. That also removes the
  `dependency_overrides` block: 0.39.1 ships the official fix for the lifecycle
  race the override pointed at a branch for (`Bad state: Cannot add event after
  closing`, wang-bin/fvp#390).
- **The Linux bundle starts with the 0.40 video SDK.** That SDK links against
  libc++ and ships it with a broken `RUNPATH` (`$:$/lib:$/../lib:…`), so the
  loader could not find `libc++.so.1` next to it and the app died at startup with
  "error while loading shared libraries". `client/tool/package_linux.sh` now
  points each native library at its own directory with `patchelf`.

## [0.10.3] - 2026-12-10 (client)

The Linux package 0.10.2 could not open on machines where the app had to create
the video texture: the packaged native mdk SDK was a nightly build (0.40.1) that
crashed inside `libmdk.so.0`. This release pins the SDK the packages are built
against.

### Fixed

- **Linux packages no longer ship a nightly video SDK.** `client/tool/package_linux.sh`
  pins `FVP_DEPS_URL`/`FVP_DEPS_SHA256` to mdk-sdk 0.38.0, so the same commit
  produces the same native library. The 0.10.2 package carried 0.40.1 and
  segfaulted before the first frame (`created fbo` never logged); with 0.38.0 the
  same bundle boots and plays.

## [0.10.2] - 2026-12-10 (client)

### Added

- The decoder priority is replaceable without a build. A desktop segfaulted
  inside the CUDA decoder of the video engine (`cuCtxPushCurrent` errors, then a
  crash in `libmdk.so` with `libnvcuvid.so` mapped), and the only way out was a
  new release. `video_decoders` in the config file, or `PLAYHEADTV_VIDEO_DECODERS`,
  now takes a list or a comma-separated string; the order in force is logged at
  boot and shown as the engine's decoder policy. Empty leaves the platform
  default alone.

## [0.10.1] - 2026-12-10 (client)

### Added

- The host's own Media3 player (`video_engine: media3`, Android only, opt-in).
  The `video_player` plugin cannot take a second source, cannot be told a
  read-ahead window, does not list subtitle tracks and reports none of the
  counters that say whether the picture is keeping up. This player does all four:
  dropped video frames and audio underruns reach the diagnostics sample, the
  app's buffer tuning becomes Media3's load control, subtitle tracks are listed
  for stream rules and the track picker, and a single source, a `pair` and an app
  asset go through one session. The plugin's engine stays the default until a
  device has approved this one.

- Diagnostics that answer what a television cannot tell you. A sample a second
  records the engine's state, the media clock against the wall clock, the frame
  counters of the last second and what is playing; a 250 ms watchdog notices the
  gap the UI isolate could not keep; three windows of standing drift above
  200 ms are reported as the audio/video offset a viewer hears; and a session
  marker left behind says the previous run died while the viewer was watching
  it, with the moment and the program. Every error line now carries the last
  twelve behaviour events, so a failure arrives with the path that led to it.
  The cost does not grow with the length of a session: one timer a second, one
  250 ms timer and integer counters in the frame-timing callback.

- On Android the log finally leaves the device: it goes to
  `/sdcard/Android/data/<package>/files/logs/`, where the adb shell reads it
  without root, instead of the private support directory a release build can
  never hand over. Retention is 20 MB with six rotated files; the platform
  console mirror carries warnings and errors and a ten-second heartbeat, and
  turns on with a `console-on` file in that directory or with the peek build, so
  an ordinary run pays no console I/O.

### Changed

- A packaged build logs `warn` and above by default instead of `error` only: the
  warnings are what a report from an unattended device is made of. Local builds
  still log `debug`, and so does any build carrying the device's pairing token —
  the owner's own devices record everything without being a different kind of
  build. An explicit `log_level` or `PLAYHEADTV_LOG_LEVEL` still wins.

- Every backend request is one line with the path, the query keys (never the
  values), the status and the time it took.

### Fixed (client, web UI)

- The "No programming" label no longer breaks inside a word. A twelve-minute
  block leaves about 35 logical pixels of text on a television, and the layout
  broke "programming" wherever the room ran out — the cell read "No progr" over
  "amming", and it was not reported as truncated because the two lines did fit.
  The label is now measured first and, when the cell is narrower than it, broken
  at its own space: "No" over "progra…".
- The details panel of a cell with nothing scheduled no longer shows the codec,
  year, rating and score chips. Those describe the five-second ident the cell
  happens to hold, not the airtime; only the block's length is real.
- A unit that only one engine can play no longer hides why. The viewer keeps
  the plain sentence, but the engine's own error was being dropped, so the log
  said the same thing as the screen and a device-specific failure left no
  evidence. It now goes to the log at debug level, next to the unit id.

## [0.10.0] - 2026-12-10 (client)

### Changed

- Filler is no longer a cell of its own in the guide: a fallback (the channel's
  filler for airtime it has nothing scheduled for) is hidden like preroll,
  midroll, postroll and tail, and the program next to it takes the time. Back to
  back fallback clips are one run, and a program takes a run only when the whole
  run fits in 10 minutes: filler short enough is the space between two
  programmes. A longer run cannot be attributed to anything — it is the channel
  with nothing on — so it is one cell reading "No programming" across the whole
  run instead of a cell per ident, and the OSD names the channel over it with no
  program details and no progress. Before this, a channel whose grid left 90
  minutes unfilled showed a thousand cells of a ten second ident, each with the
  ident's title, so the guide read as if the ident had been programmed.

## [0.8.0] - 2026-12-10

### Changed

- The guide draws filler the way the client does: a fallback is hidden and its
  time goes to the program next to it, and a run of fallback too long to belong
  to a program (over 10 minutes) is one dashed "No programming" cell instead of
  a cell per ident.
- The web UI gets the client's rule for the part of a tail past its attribution
  cap: it is a cell of its own instead of a hole, so the row no longer loses
  airtime the channel really aired (the client has done this since 0.9.8).

## [0.9.9] - 2026-12-10 (client)

### Fixed

- The focus frame follows the window, not the range the row was built for. The
  frame is the cell cut to the visible window, and that cut was computed when the
  row was built: scrolling moves the window over rows that still hold the range
  they were built for, so the cut stayed behind and the right side of the frame
  landed inside the program — on a long cell, a quarter of the way into it, and
  the end of the row looked like it never closed. The cut is read at paint time
  now, so the frame closes on the edge of the screen and follows the scroll
  without rebuilding the row.

## [0.9.8] - 2026-12-09 (client)

### Fixed

- The guide draws every minute of its span. A row is laid out over a range wider
  than the window it is seen through (a tenth of a span on each side, so the scroll
  cannot outrun what exists), but that range was being squeezed to the window's
  width instead: the last eighteen minutes of every row of a three-hour window fell
  outside the surface that draws it and were never painted. A program ending there
  was cut, and the focus border placed on that same rect lost its right stroke, so
  the row looked like it ran off the screen and never closed. One more arrow brought
  it back because the scroll moved the cell into the part that was drawn.
- The scroll reaches the program under the focus even when it ends past the loaded
  window. The rows carry an hour of lookahead (so a program crossing the window end
  is drawn whole), but the scroll was limited by the window itself, and such a
  program could not be brought fully into view.
- The focus frame is drawn inside the cell. Its stroke was centred on the cell's
  rect, so half of it lay outside; a frame on the last cell of the span lost a side
  to the clip and read as open.

## [0.9.7] - 2026-12-09 (client)

### Changed

- A channel change cuts straight to the new picture. The fade has been the default
  since there was a channel to change to, and on the box it reads as a stutter: the
  incoming picture is already decoding, so 800 ms of both pictures on screen shows
  neither of them well. `Settings → Fade between channels` puts it back, off by
  default.

### Fixed

- Moving the focus along the guide's time axis left the cell border behind after
  the first press: the row only rebuilt when the focus changed rows, so the header
  and the details panel followed the focus while the border stayed where it
  started. The first press worked by accident — it also brought the row's titles
  in, and that rebuild carried the new focus with it.
- A stretch of filler that nothing carried showed as a hole in the guide, so the
  program before it looked cut: channel 200 aired a 165-minute "007: Operação
  Skyfall" followed by 38 minutes of tail filler, and the guide drew the film
  ending on the hour with nothing after it until the next film. The part of a
  tail past the absorption cap is now a cell of its own, so a row reads as the
  program and then what followed it. The OSD still names the channel over a
  filler, and "next" still skips it.
- A program that starts in the last minutes of the window was not read at all:
  the guide asked the cache up to the window's end, and that range is
  half-open, so an entry starting exactly there never became a cell.
- Running one integration suite on a machine with the client installed reset that
  client: the suites clear the real `shared_preferences` store, which is the same
  file the installed app reads, so the server address, device token, Jellyfin key,
  scale and fullscreen were gone after it. The store is now kept in a temp home
  (`client/tool/e2e_desktop.sh`), and a direct `flutter test` refuses to run when
  the real store is there.
- The border is now a layer of its own, so a press repaints one rounded rectangle
  instead of a whole row of text (and, on a press that also moves the window the
  cells were built for, instead of a whole row twice). The goldens moved by 0.3%
  of their pixels, all of them inside the focused cell.

## [0.9.6] - 2026-12-08 (client)

### Changed

- The guide no longer keeps the live picture in the scene while it is open.
  Drawn, the picture made the whole grid rasterize again for every frame the
  stream produced — one core of the box to show a corner nobody looks at, and
  about 16 frames a second of the guide's own refresh as a result. The stream
  is untouched (same audio, no rebuffer) and the picture is back on the first
  frame after the guide closes. `Settings → Live picture in the guide` puts it
  back in the corner for whoever wants it, now off by default: 115% to 69% of a
  core on the box, with the remainder being the decoder and the audio.

### Fixed

- The art cache no longer walks its folder with a `stat()` per file on every
  download that goes over the size cap. On a folder that sits at the cap — which
  is the steady state — that was one full core of the UI isolate for as long as
  the app ran, with nothing on screen. The folder is read once, into an index
  kept in memory (client: 136% to 32% of a core on an idle screen, 147% to 69%
  with a channel playing).

### Added

- Settings → **Cut instead of fade** (client, off by default): a channel change
  replaces the picture in one frame instead of crossfading into it. Worth choosing
  on a slow box, where the 800 ms of frames the fade spends is what the viewer
  waits through. It applies to the next change.
- A hidden app closes what was open (guide, OSD, banner) before it suspends, so
  coming back from Home lands on the channel instead of in the menu that was open
  when it was left.

## [0.9.5] - 2026-12-07 (client)

### Added

- Settings has an animation switch, and under it one for the guide: with animations
  off the time axis jumps to the new position in a single frame, which also removes
  the fifteen frames a glide costs.
- Two escapes from the channel-change delay, both on by default and both
  switchable in Settings: Select, pressed while a change is announced, tunes the
  channel the banner names at once; and a channel picked in the guide skips the
  delay altogether. The delay exists to make surfing free, not to make a
  decision wait.

### Changed

- Opening the guide builds each channel's cells once instead of twice. The opening
  pass found the column of the program on air, threw its cells away and built them
  again to fill the rows — 733 cells of work, about 20 ms on a television box, spent
  on a list that was about to be replaced by an identical one.
- The guide jumps to the new position on a television instead of gliding there. A
  frame on the box costs about 25 ms whether it paints eight rows or a thin bar, so a
  150 ms glide spends four or five frames to look no smoother than the jump — the
  switch is still in Settings, and a desktop keeps the glide, where a frame costs
  6-10 ms.
- The plugins a channel needs are now recorded when the guide is written, instead of
  being derived from it at every startup. The entries are already decoded while the
  cache stores them, so the answer is a free by-product there; startup now reads a
  handful of rows, and filtering a channel list no longer reads the guide at all.
  A channel the record knows nothing about is still read from the cache, one channel
  at a time.
- The startup no longer reads the whole cached guide to decide which channels this
  device can play. That question is about what a channel airs now, and it was being
  asked of every entry of every channel — about seventy thousand JSON blobs, decoded
  on the isolate that draws, which froze the app for 1.4 s and delayed the first
  frame to 1.9 s. The scan is bounded to the next six hours, which is both cheaper
  and the safer of the two mistakes: a channel that plays now stays visible even if
  it needs a plugin the day after tomorrow.
- The guide draws its programs instead of building a widget for each one. A cell
  was a positioned box, a gesture detector, a focus selector, a decorated
  container and a stack holding progress and title; a screen of them cost about
  180 ms of the opening frame on a television box, and this box pays for elements,
  not for their number (trimming three widgets off a cell changed nothing, while
  drawing a plain colour where the contents were saved 80-110 ms). Each row is one
  painted layer now, still translated by the scroll, with its titles kept in a
  paragraph cache.
- Guide cells carry one listener per row instead of one per cell while the titles
  fill in, and a cell whose title is not shown builds no text at all.
- The guide's details panel gives the synopsis two lines instead of three, on a
  television as well as on a phone. A row of programs is worth more than the
  third line of a plot, and the rest is one press of Details away.
- The bar between a program's start and end time in that panel is twice as wide.
  At the old width it read as punctuation between two times and hid how much of
  the program is left.

### Fixed
- The app goes quiet the moment it leaves the screen. Home was handled, but the
  teardown it triggers runs through the GL queue and the network, which on a
  television box takes long enough for the programme to stay audible for seconds
  after the launcher covered it. The player and the mosaic's preview now set the
  volume to zero in the same event that hid the app, and tear down behind it.
- Back is answered in Dart on every Android version. The pages already handled it
  as a key, but Android also sends it as a navigation pop, and that one fell
  through to the platform, which finishes the activity: Back in the mosaic showed
  "Exit Playhead TV?" for a frame and then left the app, and Back in the player
  left the app instead of returning to the mosaic. The player and the mosaic now
  answer the pop themselves, and the manifest opts out of the platform's
  OnBackInvokedCallback so a new Android version cannot finish the activity
  without asking Dart first.
- The mosaic's featured tile is leveled like every other channel. It plays the
  audio of the item on air, and it used to do so at the default volume while the
  player applied Loudness to everything else, so leaving a channel for the mosaic
  changed the level. It reads the item's level from the cache when the player
  already measured it (no decode), otherwise measures once, and enters at the
  conservative gain in between. The probe is Android-only, so the fix is too.

## [0.9.4] - 2026-12-04 (client)

### Fixed

- The guide no longer repaints every visible row on each clock tick. The progress of
  the program on air is a layer of its own now, so a tick that moves it paints one thin
  bar instead of the whole grid: eight row paints became zero, and the box spends one
  frame per tick instead of three or four.
- Nothing in the guide repaints per frame anymore while you navigate: the glide moves a
  layer that is already painted, and a horizontal press is one frame of work at most, a
  test now says so. Measured on the box, a frame costs ~25 ms whatever it contains, so
  frames — not paint — are what a key press costs, and there is one.
- A program that had already started when the guide opened no longer draws over the
  programs after it. Only the part inside the window belongs on the grid; the whole
  duration was being laid down from the left edge, so a two-hour film covered three
  cells and the row read as one box with a title spilling out of it.
- The bar showing how far the program on air has got now follows the clock. It was
  painting the value captured when the cell was built, so it could sit minutes
  behind; the goldens recorded it at a fifth of the program instead of the actual
  three fifths.
- The cache decodes a channel's programs once instead of on every read. Entries
  are stored as JSON, so every guide read was a SQLite query plus a parse per
  entry — 1373 of them on opening the guide, which cost 264 ms on a television box
  against 26 ms of the same work on a desktop. The decoded list is dropped
  whenever the channel's rows change, so nothing is served from it that the
  database no longer holds.
- The guide builds only the cells its span can show. A row's window is four and a
  half hours when the guide opens and grows by three hours per extension, while
  the grid shows three: on a music channel with three-minute items that is dozens
  of cells per row the viewer can never reach without scrolling, and all of them
  were rebuilt on every focus change, which is what stalled the guide when the
  focus crossed a row.
- A packaged install no longer seeds `~/.config/playheadtv/config.json` with the
  example's placeholder hosts. The config file outranks the values the app stored
  when the user configured it, so a machine already pointed at its own media
  server and backend came up asking `playheadtv.example.com` and drew a DNS
  failure instead of the player. The file is still created on first run — empty —
  so an install with nothing configured lands on the server-address screen, which
  is what it was always supposed to do.
- The window title is "Playhead TV", not the runner's "client".
- The Linux icon is transparent. The ink plate stays on the Android launcher
  icons and on the TV banner, where it is needed; baking it into the desktop icon
  painted a black square in the dock and in the app grid.

## [0.9.3] - 2026-12-04 (client)

### Added

- A Debian package, `playheadtv-client`, built by the client release and
  installable with `apt install ./playheadtv-client_*.deb` or from the apt
  repository at <https://apt.rafaelvieiras.com>. It installs the player under
  `/usr`, carries a desktop entry, AppStream metadata (both with `pt_BR`
  translations), a manual page and the hicolor icons, and it never updates
  itself: `apt` owns the upgrades, and the update banner says so. The package
  declares the floor it really has — Debian 13 and Ubuntu 24.04 — because the
  bundled video engine needs a C++ runtime from GCC 13.

### Changed

- The app carries the identity the admin UI already had. The launcher icons
  (Android mdpi to xxxhdpi), the Android TV banner and the Linux icon are
  generated from the same wordmark by `client/tool/brand_icons.py`, instead of
  the framework's default Flutter icon and a plain play triangle. CI checks that
  the committed icons still match the wordmark, and the packaging refuses the
  placeholders.

## [0.7.5] - 2026-12-04

### Fixed

- A base schedule's programme that would run past a pinned occurrence no longer
  reaches the guide as a piece of itself: it does not air, and the span goes to
  the base's filler and then to the channel fallback (#162). This was the last
  path that could put a fragment on the guide.
- `TestCoverageAgreesWithTheGrid` no longer depends on the hour it runs at: it
  compared the current cycle's episode count with the amount per visit, which is
  only true when the window ends mid-cycle. It now compares with the grid's own
  highest cycle, which is what the assertion was always about.

## [0.7.4] - 2026-12-03

### Added

- `block.auto_fit` (migration `0040`, off by default) lets a block give breaks up
  beyond what fitting the current programme requires — the pending midroll and
  the postroll sign-off, never the preroll — when that is what fits one more
  whole programme in its slot. The block then ends on the programme and
  `breaks-shed` says so (#162).
- `filler-share`: the channel warnings now measure what each block's slot was
  made of — programme, filler, the slot itself, how many programmes aired — and
  report the blocks whose airtime is more than 40% filler, with the numbers and
  what to change (#162).

### Changed

- A programme now airs whole or does not air at all. `tail_policy: cut` is
  retired: it aired the first minutes of the programme that did not fit, and the
  guide could not say it was a fragment. A row that still stores it reads as
  `filler` and reports `tail-policy-retired` naming the block; writing it through
  the API or the MCP tool is a 400 with the reason. `tail_cut_limit_ms` is dead
  and `segmenter.trimAtCuts` is gone with it. A duration budget no longer trims
  the episode it cannot hold: the episode does not air, the tail covers the
  budget, and `budget-fit` names it (#162).

### Fixed

- A pinned block no longer drops the item it could fit with fewer breaks: an item
  that does not fit with its in-episode midrolls, but does fit without them, now
  airs whole and gives the midrolls up (`breaks-shed`), instead of leaving the
  slot to the bumpers (#162).

## [0.7.3] - 2026-12-03

### Added

- A break template can say which programme at the boundary its series filter
  reads: the one that ended ("estamos de volta com X") or the one about to air
  ("a seguir, X"), so an up-next bumper can be scoped to the series it names
  (`break_template.subject_on`, migration `0039`, issue #165). A side that is
  unknown at the boundary — the postroll that closes a block, the postroll a
  fill leaves owed — does not match a named template, and that boundary keeps
  the unfiltered one.

## [0.7.2] - 2026-12-03

### Fixed

- An in-episode midroll now carries the series of the programme being split, so
  a subject-filtered template applies inside a split episode too (#167).

## [0.7.1] - 2026-12-03

### Fixed

- A break template's series filter no longer misses series items: the
  materialiser read `block_item.spec` and left the `Series` view nil, so a
  filtered template could not match the kind of item that uses one (#166).

## [0.7.0] - 2026-12-03

### Added

- A break template can be limited to the series it names
  (`break_template.subject_series`, migration `0038`, issue #163). A bumper that
  names a show — "Estamos de volta com Pokemon" — used to air at every break of
  the channel or block it was attached to, so it landed in the middle of
  unrelated shows; now it airs around the show it names. Each entry matches a
  series title or its external id, trimmed and case-insensitive, and an item with
  no series is matched on its own title (a film). A template that names series
  beats one that does not within the same scope, and position decides among
  templates of the same specificity; the preroll is matched against the program
  about to air, the postroll and the midroll against the one that ended, and the
  in-episode midroll against the program being split. An empty list keeps the
  behaviour of every template written before this release. REST
  (`POST/PUT /break-templates`), MCP (`create_break_template`) and the web editor
  all take it; the editor offers the tenant's series as suggestions and the list
  page shows the filter per template.

## [0.6.23] - 2026-12-02

### Fixed

- A block whose visit ends by its own amount (a series item with a `count`
  amount, one occurrence per slot) left the rest of the slot to the tail
  filler even with `tail_policy=cut`: the policy was only consulted when the
  visit failed to air its episode. The leftover now goes to the policy before
  the midroll that separated the finished visit from a next episode that could
  not fit anyway, so a 21-minute episode in a 30-minute slot airs the next one
  cut at the boundary instead of six minutes of bumpers (#158).
- The cut still stops at the boundary: the next timed item keeps its own start.

## [0.6.22] - 2026-12-02

### Fixed

- A cover asked for at a width came back as the source's JPEG once the poster was
  in the process's memory cache: that cache answered before the proxy ran, so only
  the first width of a poster was ever rendered and every later one shipped 47 KB.

## [0.6.21] - 2026-12-02

### Added

- The library grid asks for the size it draws: covers are rendered as WebP at
  `?w=` and kept on disk by `internal/imgproxy` (semaphore around the decode,
  pixel ceiling on the source, LRU budget from `PLAYHEADTV_IMAGE_CACHE_MB`). A
  267x400 poster at 240 px goes from 47 KB to 24 KB.
- Cover URLs are signed for their own path (`internal/api/imagesig.go`), so the
  grid is a plain `<img srcset sizes loading="lazy">` instead of one JavaScript
  fetch and one blob per tile.
- The wordmark is rendered at build time: `scripts/brand-images.mjs` emits the
  five widths the UI uses plus the app icons, and `<BrandMark>` is a srcset.

### Changed

- The admin UI is dark-only, in the ink palette of the brand's sign-off screen,
  with the wordmark in the sidebar and on the sign-in screen.

## [0.6.20] - 2026-12-02

### Fixed

- Library covers were requested with `<img src>` against a route that answers only
  an authenticated caller, so every tile was a 401 and a broken image. The bytes
  now go through `useAuthedImageUrl`, the helper the channel logos already used,
  with a still tile while they load. `test/authedImages.test.ts` fails on the
  shape — a response URL put straight into `src` — since no test of a pure module
  can see that wiring.

## [0.6.19] - 2026-12-02

### Fixed

- The episode list of a library card is a probe on the series index instead of a
  scan of every episode: it matched the card's key with an expression
  (`COALESCE(NULLIF(series_external_id, ''), 'title:' || …)`) that no index can
  serve, which cost 324 ms on a production-sized catalogue. Only a series its
  source keys by title still folds the column.

## [0.6.18] - 2026-12-02

### Added

- The library screen (issue #153): one grid of covers instead of the catalogue and
  series screens. A card is a series with its episodes grouped, a film, or a clip;
  episodes are what a series card opens. `GET /library` (filters `q`, `kind`,
  `genre`, `airing`, `sort`, `media_source_id`, `X-Total-Count`),
  `GET /library/{kind}/{group_key}/items`, and `GET /library/{kind}/{group_key}/cover`
  plus `GET /catalog-items/{id}/cover`, which proxy the media source's art with the
  API key kept server-side. MCP: `search_library`, `get_library_card_items`.
- Migration `0037` adds `library_card`, published by the materialization after the
  coverage digests: the cards are a read, not a query.

### Changed

- `/catalog` and `/series` redirect to `/library`. The evidence pages of issue #142
  (per-item airings, series coverage) are unchanged.

### Fixed

- Filtering the library never blanks the grid while a page loads, and the search
  box is debounced: before this, every keystroke was a request and the list
  flickered through answers nobody asked for.

## [0.6.17] - 2026-12-02

### Changed

- A tail episode that fits the leftover but not with its breaks is aired
  **whole** instead of going to the filler (issue #147). The policy used to
  refuse it ("it fits whole: not this policy's business") and the refusal was
  wrong in the case the callers actually ask about: they ask after the block
  failed to air the programme, and a 29-minute episode in a 30-minute slot fails
  on its preroll, its midrolls and its postroll — not on its length. The airing
  now runs from wherever the failed visit stopped to the boundary, cut by the
  minutes the breaks took, and the postroll closes the slot. On the Fox Kids
  channel this was measured on, five blocks of one show each went from 5–30
  minutes of bumpers per slot to none.

## [0.6.16] - 2026-12-01

### Changed

- A cut tail airs the programme of the block that costs the least, not the one
  the rotation happened to stop on (issue #147). The leftover is a length and the
  block is a set of programmes: a 44-minute episode facing an eight-minute
  leftover loses 37 minutes of itself to the cut, while the next item of the
  same block loses three. `cutLoopTail` now plans every walked item and airs the
  one with the smallest `cutShort`, ties going to the earlier item in rotation
  order. Planning does not advance a series walk, so the series that does not
  air keeps its episode; the loop resumes on the item it stopped on. On the
  channel this was written from the last eight minutes before the evening strand
  went from five promos to an episode of `Ren e Stimpy` cut at the boundary, and
  the block's filler tail went from 7.4 minutes to zero.
- A timed occurrence's leftover still cuts only its own item: the schedule fixes
  which programme is next there, so there is no rotation to look further along.
- The `PH_DEBUG_TAIL` tracing that 0.6.15 picked up from a working tree is gone:
  it never should have been committed.

## [0.6.15] - 2026-12-01

### Fixed

- `GET /series/{media_source_id}/{external_id}/coverage`: an occurrence with no
  date of its own — a collection walk, whose rotation size the criteria decide —
  no longer degrades the series-level `shown_by_source`. The series date was
  printed with the label `undetermined` whenever any occurrence could not measure
  a rotation, even when another one measured it.

## [0.6.14] - 2026-12-01

### Added

- `GET /catalog-items/{id}/airings` (issue #142, phase 2): every airing of an item
  in the materialised window, with the channel, the block and block item, the
  schedule item and the rotation position the materializer wrote, plus the digest
  summary (airings, next airing, channels). Filters: `channel_id`, `kind`,
  `start`/`end`, `limit`/`offset`; `X-Total-Count` over the filtered set.
- `GET /series/{media_source_id}/{external_id}/coverage` (issue #142, phase 2):
  how much of a series the guide shows, and when the rotation will have shown all
  of it. Per occurrence (channel + block item) it reports the amount per visit,
  the rotation size after the spec's slice, the cycle in progress and how many
  episodes it has shown; `shown_by` is the exact cycle boundary when a later cycle
  is already materialised (`grid`) and an extrapolation from the cycle's pace
  otherwise (`estimated`). Pass `-` as the external id and `?title=` when the
  source keys series by title; `matched_by` says which one resolved it.
- MCP `get_catalog_item_airings` and `get_series_coverage`, mirroring both.
- Web UI: the catalogue item dialog lists its airings, and each series row opens
  its coverage page.

## [0.6.13] - 2026-12-01

### Changed

- `GET /catalog-items` counts the filtered set in its own statement instead of
  carrying a `COUNT(*) OVER ()` on the page. The window function forced the page to
  read and sort every matching row before returning the first fifty: 687 ms against
  7 ms on the production catalogue, and it defeated the title index the page order
  used. `X-Total-Count` is unchanged.

## [0.6.12] - 2026-12-01

### Changed

- The catalogue coverage the listings report is now a digest a materialization
  publishes (migration `0036`: `catalog_coverage`, `series_coverage`), not an
  aggregate computed inside each request. Measured on the production box, the
  aggregate cost 0.5–1.8 s per page — the catalogue listing without any filter
  included — because it read the whole window every time; the publication is one
  ordered pass at the end of a run (20,000 entries in 60 ms), and every read is a
  primary-key probe. `airing=never` stays a `LEFT JOIN … IS NULL` against
  `catalog_coverage`, so an item that airs and an item that never airs are told
  apart without a second scan.

## [0.6.11] - 2026-12-01

### Fixed

- A unit that does not fit before the boundary of its slot gives up its breaks
  instead of being dropped whole (issue #147). It used to be all or nothing: a
  24-minute episode plus its breaks needed 29.3 minutes and the slot had 26.8,
  so the episode never aired and the tail filler covered twenty-six minutes of
  the night with idents. `breakLoop.unit` now sheds the breaks inside the
  episode last one first (the shared `splitWithin`, which the budget already
  used), then the unit's postroll, and drops the programme only when it does not
  fit even with no breaks at all. The programme is never shortened by this path:
  cutting at the boundary stays `block.tail_policy`'s job.
- `block.tail_policy` was never read (issue #147): the loader declared its
  columns as `TailPoli`/`CutLimit` with `db:"…"` tags, and `storage.scan` maps a
  row by the snake case of the struct field name and ignores struct tags, so both
  fields scanned nothing and every block fell back to `filler`. The policy was
  stored, returned by `GET /blocks/{id}` and inert in the materializer from 0.6.8
  (when it shipped) until now. The fields are named for their columns and a
  loader test reads a `cut` policy back from the database.
- `tail_policy: "cut"` reaches a **continuous** item (issue #145): the policy was
  only consulted for a timed occurrence's leftovers, so the block shape that
  needed it most — a continuous block of series — kept the filler behaviour. The
  rotation cursor the loop stopped on is what the cut airs.
- A series airing the policy cuts ends on the **boundary** of the slot, not on
  the last planned cut: ending on a break left up to a segment plus a break of
  the slot uncovered, which the filler then covered — twelve minutes of it on the
  channel this was written from. It gives its breaks up first and cuts the
  programme only when a break-free airing would still run past the boundary,
  which is what the same policy already did to a catalog item.

### Added

- `breaks-shed` warning on `GET /channels/{id}/epg-warnings`: a block whose last
  programme of a slot airs with fewer breaks than authored is reported with the
  worst visit's midroll count, how much filler it was and how many slots of the
  window it happened in. The guide shows a programme with one break and cannot
  show that three were authored, which is the kind of silent decision the
  warnings exist for.

## [0.6.10] - 2026-12-01

### Added

- The catalogue and the series have a screen each (`/catalog`, `/series`), and a
  listing that says what airs (phase 1 of #142). `GET /catalog-items` gains
  `airing=any|airs|never`, `genre`, `series_external_id` and
  `sort=title|duration|added|airings`, and each row carries `airings` and
  `next_airing_at`; `GET /series` takes the same filters and adds
  `episodes_airing`, `airings`, `next_airing_at` and `channels`. Both answer
  `X-Total-Count`, so a page can say "1–50 of 15,554". The airing summary is one
  aggregate of the materialised window joined to the catalogue (migration `0035`
  indexes `epg_entry` by item), which is what keeps "never airs" under a second
  on a production-size catalogue. MCP `search_catalog` and `search_series` carry
  the same filters.

## [0.6.9] - 2026-12-01

### Added

- `block.tail_policy: "cut"` now reaches a **series item** (issue #145): when
  the block cannot place another whole episode before the boundary, the next
  episode of the rotation airs cut at the boundary instead of handing the
  leftover to filler. The airing ends on the last cut the item's plan produces
  that still fits — never mid-scene — the breaks before it air, and the episode
  counts as aired, so the following visit of the series starts from the next
  one. Refused, and the block keeps the filler behaviour, when the episode has
  no planned cut before the boundary or the cut would take more than
  `tail_cut_limit_ms` off its end. The cut and #141's `trim` share one
  implementation (`segmenter.trimAtCuts`).

## [0.6.8] - 2026-12-01

### Added

- `block.tail_policy` (issue #108), what covers the end of a slot where no whole
  programme fits: `filler` (the default, unchanged behaviour), `cut` (the next
  programme of the block airs cut at the boundary, up to `tail_cut_limit_ms` —
  default 15 minutes — off its end, which the block editor exposes) or `skip`
  (nothing covers it and `unfilled-slot` reports the hole). A cut that would
  leave less than two minutes of programme is refused and the block keeps
  filling the slot: turning `cut` on never turns a slot into a title card.
  Series items and items with cut-rule segments are not cut.
- `tail_policy` and `tail_cut_limit_ms` on `POST`/`PUT /blocks` and on the
  `create_block`/`update_block` MCP tools; omitting them keeps the stored
  policy, as `list_mode` does.

### Fixed

- The `preview_channel_grid_reset` MCP tool renders its warnings with the same
  code as the run and `GET /channels/{id}/epg-warnings`, so the list an author
  sees before saving carries `unfilled-slot` and `tail-filler` too instead of
  only `budget-fit`. (`GET /channels/{id}/epg-preview` returns the grid, not the
  warnings; it is unchanged.)

## [0.6.7] - 2026-12-01

### Added

- `tail-filler` warning (issue #108): a block whose slot ends with five minutes
  or more covered by its tail filler is reported on
  `GET /channels/{id}/epg-warnings`, with the longest run and how many filler
  items it took. It is the mirror of `unfilled-slot` and comes from the same
  expansion, so a block cannot be reported as full and empty at the same time.
  Nothing is capped or changed in the grid: the point is that the twenty minutes
  of bumpers at midnight stop being invisible.

## [0.6.6] - 2026-12-01

### Changed

- The materialization pass publishes the channel's warnings
  (`publishWarnings`), using the expansion it was already running: the budget
  findings and the empty stretches come from the pass that writes the grid, not
  from a second simulation of it. `GET /channels/{id}/epg-warnings` is then a map
  hit keyed on the `epg_revision` the pass bumped; only a channel the pass did
  not reach falls back to a load plus the week-long residual scan.

## [0.6.5] - 2026-12-01

### Fixed

- `GET /channels/{id}/epg-warnings` no longer takes minutes: the series load
  asked for `ORDER BY id`, which the planner satisfied from
  `idx_catalog_item_tenant_id` by reading every row of the tenant (15.5k rows,
  ~440 ms per series item on a network filesystem, 16 items per channel) instead
  of the few dozen rows of the series. The ordering moved into Go, the query
  stayed on the partial index, and the endpoint went from 7.3 s to 74 ms on the
  same production database (issue #135). The unfilled-slot scan's horizon is now
  `residualScanWindow` — named, and the caller's to choose — instead of a literal
  `7*24h` inside the scan, and `Warnings` memoizes its answer per channel until
  the configuration changes (dropped by `Trigger`, keyed on the tenant's
  `epg_revision`), so the call the admin UI makes after every authoring edit
  costs one row read instead of a full load.

## [0.6.4] - 2026-12-01

### Added

- `GET /channels/{id}/epg-warnings` reports `budget-fit` when a duration
  amount's budget cannot hold the programme it was given: the visit gave up
  midrolls, ended short of the authored programme, or — for a unit, which cannot
  be cut — slipped past its boundary. The message names what the budget took
  (how many breaks, how many seconds) and what to change, so an operator no
  longer has to read the server log to learn that a 30-minute slot is really a
  25-minute show plus five minutes of ads. One warning per block item, worst
  case, and the channel preview carries it too (issue #132).

## [0.6.3] - 2026-12-01

### Fixed

- A budgeted visit no longer overruns when the episode's own midrolls are what
  push it past the budget. The episode keeps airing whole and the breaks it
  cannot pay for are dropped (last one first), and only the visit's first airing
  is cut short at the budget when even a break-free episode does not fit — the
  case measured in production, where a 25-minute episode plus three midrolls is
  30 minutes and did not fit the 28 a 30-minute budget leaves after its exit
  break, so every visit slid 1-3 minutes further off the half hour. A later
  episode of the same visit is still dropped rather than aired as a sliver
  (issue #122), and each squeeze is logged once per block item per pass.

## [0.6.2] - 2026-12-01

### Added

- A pull sweep says what it asked the remote for and what came back, in one log
  line: `pullsync: media source ... : incremental sweep asked for everything
  saved since 2026-12-01T01:09:00Z and listed 0 item(s) in 2s`. When an
  incremental sweep comes back with the whole library it says so (`the remote
  ignored the filter`), because a remote that does not honour
  `MinDateLastSaved` costs exactly what the old full sweep cost and otherwise
  looks like success.

### Fixed

- A weekly `start_time_local` can no longer air at the wrong wall clock because
  of the runtime. The backend now embeds the zone database (`time/tzdata`), so an
  image or host without `/usr/share/zoneinfo` — which made
  `time.LoadLocation` fail and every grid fall back to UTC, three hours early for
  an `America/Sao_Paulo` channel — cannot shift anything. A channel whose
  timezone is empty or not a real zone is warned about once per channel and zone
  instead of being applied silently, and Go's `time.LoadLocation("")` returning
  UTC without an error no longer hides it. The zone resolution moved to one place
  (`internal/materializer/location.go`): the EPG walk and the break-template
  windows had separate copies, one with a warning and one without.
- A `{"mode":"duration","minutes":N}` visit holds its budget. The break that
  separates a visit from the next item of the block was aired *after* the
  boundary, so every visit overran by the break's length (2-3 minutes) and a
  30-minute strand slid item by item across a whole evening. The break is now
  reserved inside the visit, the block's tail closes up to where it starts, and
  the next item lands exactly on the boundary — eight 30-minute items in a
  4-hour strand start on :00 and :30 for every day of the week, with the break
  airing inside the visit that owns it. A budget too short to hold the break and
  anything else stops the block there, as a break that never fits before the
  boundary already did.

## [0.6.1] - 2026-11-30

One migration applies on start (`media_source` gains the three sync-health
columns): back up the data volume first (see `deploy/README.md`).

### Added

- A pull sweep reports how it went, and does less work (migration `0033`). The
  reason a periodic sync failed is now stored on the media source
  (`last_sync_error`, cleared by the next success) and shown in the web UI's
  "Last synced" column, instead of existing only in the container log;
  `last_sync_started_at` records the attempt, so a sweep that hangs is
  distinguishable from one that never ran. `GET /media-sources` carries all
  three timestamps. A sweep is also **incremental** now: after the first
  success it asks Jellyfin only for what was saved since the last one
  (`MinDateLastSaved`, reaching back 5 minutes for clock skew), so an unchanged
  library costs one empty page instead of a full re-list. Because an incremental
  sweep cannot know what left the library, every 6 hours (and on the first
  sweep) it lists everything and removes the difference; `POST
  /media-sources/{id}/pull-sync?full=1` and the `full` argument of
  `pull_sync_media_source` force that on demand, and the web UI has a "Full
  sync" button for it. `SyncResult.mode` says which sweep ran.

### Fixed

- A pull sync of a large Jellyfin library no longer fails for good as the
  library grows. The sweep had a single fixed 5-minute budget for the whole
  listing, so a ~15,000 item catalog — which needs ~300s — failed as soon as it
  grew slightly or the remote disks were busy, and the error was the same
  "context deadline exceeded" a slow page produced. The budget now grows with
  the catalog (5 minutes minimum, 15s per page once the remote count is known),
  `PLAYHEADTV_PULLSYNC_TIMEOUT` fixes it by hand instead, a failing page is
  retried (3 attempts, doubling delay, no retry for a rejected key) and names
  itself in the error, and an expired budget reports which phase ran out and how
  far the sweep got (`70/77 pages, 14,000/15,400 items`).
- A pull sync applies its catalog in one transaction. It used to commit each of
  the ~15,000 upserts separately on a single connection, which was the largest
  cost of a sweep and meant a failure halfway left a catalog that was neither the
  old one nor the new one; now it lands whole or not at all.

## [0.6.0] - 2026-11-30

Two migrations apply on start (a schedule item's `duration_minutes`, a break
template's daypart window): back up the data volume first (see
`deploy/README.md`).

### Added

- `amount` gains a fourth mode, `{"mode":"duration","minutes":N}` (1 to 1440),
  for series and criteria block items: the visit gets a **hard end of its own**
  and the block's tail closes what the episodes left, so the next item starts
  exactly on that boundary. One block with six 30-minute items is a fixed grid
  with one schedule item, instead of six blocks plus one item per slot; the
  strand keeps its identity, so its own break templates keep matching. The
  occurrence boundary still wins when it comes first. An episode starts only if
  it ends inside the budget — the first episode of a visit is the exception: it
  airs whole (content is never cut), a warning names the item and the channel,
  and the grid slips once while the next item realigns to its own budget. Midroll
  and cuts keep their places inside the visit. Web UI: "Minutes per visit" in
  both amount controls, and the block's airtime estimate now uses the budget.
  REST and MCP take `minutes`. No migration: the amount lives in the spec JSON
  the table already holds.

- A break template can be limited to a daypart: `window_start_local` and
  `window_end_local` (`"HH:MM"` in the channel's timezone, both or neither,
  migration `0032`). The start is inclusive, the end exclusive, and a start later
  than the end wraps over midnight, so 21:00-01:00 is one template. A night
  strand authored as one block per show used to need the same three templates
  cloned onto every block (18 rows to keep in sync for six blocks) or lose its
  identity to the channel's template; now one windowed channel template covers
  all of them. The window is resolved at the instant each break airs, not once
  per occurrence, so a block crossing the boundary uses each template on its own
  side. Web UI: a daypart field in the template editor and a Daypart column in
  the list; REST and MCP take the two fields. Templates with no window keep
  today's behaviour exactly.

- A schedule item can end by itself: `duration_minutes` (1..1440, nullable,
  migration `0031`) is how long an occurrence claims the channel, instead of it
  always lasting until the next occurrence. A daypart used to need a second
  item planted at its boundary pointing somewhere else, which owned content it
  should not and made two touching windows impossible to express; now one item
  from 21:00 with `duration_minutes = 30` is a 21:00-21:30 window and the
  continuous item takes the channel back at 21:30. The end goes through the
  same overrun policy as a next occurrence (trailing items that do not fit are
  dropped, postroll is reserved, the tail fills to it), and a length longer than
  the gap to the next occurrence is clamped by it. Web UI: "Window length
  (minutes)" in the schedule item editor, and the item's summary shows the
  window. Available in `create_schedule_item` and `update_schedule_item`.
  Missing/NULL keeps the previous behaviour exactly.

## [0.5.5] - 2026-11-28

### Fixed

- A split item keeps one `split_group` per airing, whatever pass writes it. The
  group was the writing pass's entry id, and a pass that rewrote only part of a
  grid (a `reset-epg` landing inside an airing, a head that stopped between two
  segments) gave the segments it wrote a new group while the aired ones kept the
  old, so the guide drew one program as two cells, back to back. It is now
  derived from the airing itself (`<channel>|<item>|<airing start ms>`), and a
  grid written by an older build is repaired in place by the next pass.

### Added

- `healSplitGroups`: the materializer rewrites the groups of an older grid in
  place (one read per channel per pass, no write when they already agree).

## [0.5.6] - 2026-11-28

### Fixed

- `healSplitGroups` also merges the fragments of an airing whose first segments
  are already gone. Such a run cannot name its airing, so it keeps the group of
  its first surviving segment and the rest of that airing joins it — on a live
  grid that was the one airing `0.5.5` left split in two.

## [0.9.2] - 2026-11-28 (client)

### Fixed

- The mosaic's featured tile no longer shows a black rectangle where the
  preview should be: the page paints itself twice after playback starts (the
  same thing that opening a dialog did, by accident), and the tile keeps the
  channel's art until the media position has actually moved.

- Entering a channel on a segment of a split item describes the item whole. The
  guide reads back far enough to find the segments before the one on air
  (`splitGuideLookback`, from the cache), so a 24 minute episode cut across a
  long film is not announced as the 4 minutes left in its last segment.

### Changed

- A channel with an uploaded logo names itself with the logo on the mosaic too:
  the placeholder of a tile with no art and the rows of the phone's column,
  where the number and the name give way to it. A channel without a logo keeps
  `number — name`. The tile's art is never replaced, and what is on air stays
  under the phone row.
- The featured tile is the one cell that keeps its channel name in text: it is
  where the mosaic's picture plays, and a logo there costs more than it says.


## [0.9.1] - 2026-11-27 (client)

### Changed

- The guide's details panel keeps the live preview inside it, as a window in its
  own backdrop, instead of shrinking the picture into a corner above the panel.
  The black band that used to sit across the top of the screen is gone and the
  grid gets that height back.
- The channel's logo (or its name) leads the details panel, and the program's
  cover is no longer drawn above the title. The slot keeps its height whether or
  not the channel has a logo, so moving the focus cannot resize the panel.
- The panel's backdrop is the item's own fanart, else its series' fanart, and
  never its poster.
- The panel's full-width progress bar is replaced by a small bar between the two
  times it describes.
- Programs on every row but the focused one are 20% dimmer, and a program that
  already aired is another 10% dimmer: the focused channel and the live column
  read first.
- "Interface size" multiplies the automatic scale (85/100/115/130%) instead of
  replacing it, and the desktop window opens at 85% of its monitor's work area
  instead of a fixed 1280x720.

### Fixed

- An interface size chosen on a large display no longer draws a smaller one at
  that factor: the old absolute value is dropped at startup.

## [0.9.0] - 2026-11-27 (client)

### Added

- A channel change is announced by a compact banner in a corner (channel logo,
  number, program, synopsis and its span) instead of the full-width OSD, and the
  change itself waits a configurable delay (3 s by default) with the previous
  channel still playing, so rapid surf costs the media server nothing and only
  the channel the viewer stops on is opened. Settings gained `Channel switch
  delay`, `Channel banner time` and `Channel banner corner`.
- Holding Select opens the guide directly; a short press still opens the OSD.
- The guide's channel column leads with the logo, with the number small above
  the name and the channel on air highlighted, and opening the guide centres the
  channel on air instead of leaving the list at the top.
- The guide's details panel shows the item's backdrop, the series and channel
  logos, the year, the age rating, both codecs, the length, the community score
  and the synopsis (all of it served by `/epg`, no per-entry request).
- The OSD's progress bar shows how much of the program is buffered ahead of the
  playhead.

### Fixed

- The OSD is usable while a channel loads: it describes the program from the
  guide, so Select over the spinner opens the real OSD instead of a bare
  "number · name" line.
- A change armed by the delay no longer re-arms itself when it starts loading,
  which left the banner on the right channel and the picture on the previous one.
  The OSD also follows the announcement instead of showing the channel left
  behind.
- Closing the track picker closes the OSD it was opened from and gives the arrow
  keys back to the player.
- Holding Select no longer opens the guide after it was already opened and closed:
  the pending hold timer is cancelled the moment the guide or a picker takes over.
- A video engine that never finishes opening is abandoned after 20 s
  (`channelOpenBound`) and the load moves on, instead of leaving the channel on a
  spinner for ever.

## [0.5.4] - 2026-11-27 (backend)

### Added

- `GET /epg` carries what a guide needs to describe a program without a second
  request: `overview`, `content_rating`, `community_rating`, `production_year`,
  `genres`, `audio_codec`, `audio_channels` and `bitrate`, next to the video
  shape it already sent. The audio columns are new (migration `0030`) and are
  filled by the pull sync from the media file's first audio stream; a row synced
  before this release keeps nulls until its source is synced again. Additive:
  `APIVersion` does not move and a client that ignores the fields keeps working.

## [0.5.3] - 2026-11-25 (backend)

### Added

- `GET /epg` carries `video_codec`, `container`, `width` and `height` for every
  entry and every tail clip. All four are optional: an older backend sends none,
  and "no answer" means "try to play it". They come from the catalog row the
  materializer already references, so no query was added, and the change is
  additive: `APIVersion` does not move and a client that ignores the fields keeps
  working.

## [0.8.3] - 2026-11-25 (client)

### Fixed

- A program this device cannot decode is no longer played, and no longer
  retried. The client asks the device before a player is built
  (`CodecProbe.kt`, a `MediaCodecList` lookup, so no decoder instance is
  created), and a decoder that refuses on open counts as the same answer. The
  channel then says so - what cannot play, why, and when it is back - and waits
  for the next program instead of playing anything, because retrying was what
  turned one 320x240 MPEG-4 AVI into 49 players in fifteen minutes, a full Java
  heap and a process aborted by the runtime. The preload stops after a bounded
  number of attempts, and the picture watchdog's reopen budget is cleared only
  by playback that is really advancing, not by a controller that merely opened
  (client).
- Leveling lifts quiet material instead of only cutting loud material. The lift
  was a fixed pre-amp and a player volume stops at 1, so nothing quieter than
  `target - pre-amp` could ever reach the target: measured over 13 consecutive
  transitions, 7 reported 0.0 dB of gain and the quietest item played 11.6 dB
  under the target, which is why the app needed a higher television volume than
  everything else. The lift now follows the quietest item on air (capped at +15
  dB), each player keeps the attenuation that is left over, and the device
  remembers the measurement (`LUFS|peak`) rather than a volume. The default
  target moves to -14 LUFS, where the streaming services sit. Measuring a short
  item got cheaper too: the window is half of what is left of the item, and the
  probe decodes at 4x real time (client).

## [0.8.2] - 2026-11-24 (client)

### Fixed

- Leveling no longer throws on a platform that has no pre-amp and no
  measurement. The platform end of the loudness feature (the `LoudnessEnhancer`
  on the output mix, and the probe) exists only on Android, and every other
  platform answers the `playheadtv/loudness` channel with a
  `MissingPluginException`, which no `on PlatformException` arm catches. The
  pre-amp is applied at boot and the probe runs for every item, so a desktop
  build raised an uncaught async error on its first frame and then once per
  item. Nothing audible changed - the gain stays unavailable where there is no
  pre-amp - and the log line it wrote claimed the platform had *refused* the
  pre-amp, which sends anyone reading it to the wrong problem. That warning now
  fires only when a platform answers while holding no control over the output
  mix; a desktop is silent.

## [0.8.1] - 2026-11-23 (client)

### Fixed

- The dimmer now survives a restart. The level was saved and the on/off toggle
  was not, on the theory that a dimmed picture at boot reads as a fault, so
  every update - and any other restart - brought the picture back at full
  brightness and the viewer had to find the button again. Both are saved now
  (`dim_level_percent`, `dim_active`): the app opens as the viewer left it, and
  an installation nobody dimmed still starts undimmed.

## [0.8.0] - 2026-11-22 (client)

### Added

- An on-screen log toggle in the OSD, next to the captions, audio and dimmer
  buttons. A build that carries the log (`--dart-define=PLAYHEADTV_LOG_PEEK=true`)
  draws its last lines over the picture; until now the only way to turn them off
  was to rebuild without the define. The new button hides and shows the lines at
  runtime and the choice is remembered, so the app can be used normally while it
  keeps logging — hiding the overlay never stops the log.
- The channel logo feature reaches the guide and the admin UI: the guide's
  channel column draws `number [logo] name` with a fixed 92x44 logo slot (a
  square mark and a wide one take the same room, so the names line up), and the
  channel's Deco tab uploads, replaces and removes the logo. `docs/ARCHITECTURE.md`
  "Channel logo".

## [0.7.3] - 2026-11-22 (client)

### Fixed

- A transition no longer puts a dead player on air. A preloaded controller
  waits off screen for the preload lead - or for a whole schedule gap - and an
  idle connection can be closed under it meanwhile; the engine reports that only
  when the item is asked to play, which is the transition itself. The client
  promoted it anyway, logged the item on air and dropped the outgoing
  controller, leaving the channel black with nothing left to ask: the preload
  retry loop only covers the preparation phase, and the stall watch needs a
  controller whose position is frozen. The incoming item is now started before
  the fade begins and promoted only once it is reading its source
  (`lib/playback_promotion.dart`); a failure reopens the same unit and tries
  again, and after that resumes it with a hard cut. The fade never starts on an
  item that has not shown a picture, the item on screen keeps the screen while
  this happens, and no unit is ever skipped.

## [0.7.2] - 2026-11-22 (client)

### Fixed

- A channel that claims to be playing while it has no live picture is now
  reopened instead of showing black until somebody restarts the app. Seen after
  a transition whose incoming controller was built and took a video surface but
  never played, while the outgoing one had already been disposed: no position
  existed to observe, so the picture-stall watch could not see it, and the
  preload of the next unit kept retrying with nothing on screen. The new watch
  covers the missing-controller case (`PictureLostWatcher`,
  `lib/playback_stall.dart`); it reopens the same channel and never skips a
  unit, because a skipped unit is invisible to the viewer and the guide would
  disagree with what is on screen. Two reopenings, then an error on screen.

## [0.7.1] - 2026-11-21 (client)

### Fixed

- A channel change no longer inherits the level of the item that was on air. A
  quiet item (volume near 1.0) handing over to a loud one played the loud one at
  the quiet one's volume for the seconds the measurement and the fade took, which
  on the music channels was heard as "it was much louder for a moment". The new
  channel now starts from its own prior; with no prior either, it starts at the
  level of the loudest material the library holds, so the correction can only go
  up (a short swell instead of a burst).
- A correction that raises the volume now ramps in 2 s instead of 4 s: it starts
  from an estimate, and an estimate should not be heard for long.

## [0.7.0] - 2026-11-21 (client)

Leveling that makes the library louder instead of quieter. The 0.6.0 leveling
could only attenuate (`Player.setVolume` stops at 1), so the whole library came
down to its quietest content and the result was reported as too quiet.

### Added

- A global pre-amp: `LoudnessEnhancer` on the output mix (session 0), which is
  the only gain above unity available without patching the video player plugin.
  Measured on API 28 and API 36: it applies the requested gain exactly and has a
  limiter, so peaks pushed past full scale compress instead of clipping. When the
  platform refuses it, leveling degrades to attenuation only and the channels
  still play.
- Settings rows for leveling on/off, the target (-16, -18, -20, -22 LUFS) and the
  pre-amp (0, +6, +9, +12, +15 dB). The pre-amp applies immediately; the target
  clears the remembered gains, since they were computed against the old pair.
- `loudness_preamp_db` in the config file.

### Changed

- The default target moved from -24 to -18 LUFS. Over a measured sample of 47
  items that lifts the library 4.1 dB on average, makes 36 of 47 items louder,
  and takes the final spread from 28 dB to 1.3 dB.
- The gain is now `min(10^((target - LUFS - preamp)/20), 10^((-1 - peak - preamp)/20))`:
  the pre-amp counts toward both the average level and the peak ceiling.

### Fixed

- A different audio track no longer reuses the previous track's gain. One film in
  the library carries a 2.0 dub at -6.2 LUFS next to a 5.1 track at -26.9 LUFS,
  so the wrong pair of these is a 20 dB error.
- An item whose two windows disagree by more than 6 dB is left unleveled instead
  of remembered with a guess: two windows of one item differ by 2.6 dB typically,
  but a malformed file measured 14 dB apart at two offsets.


## [0.5.0] - 2026-11-10 (client)

The phone release: the same app, with a second layout family that a phone and a
television each pick at boot.

### Added

- Phone home: a column of every channel instead of the television's twelve-cell
  ring, with the featured preview capped at 40% of the height.
- Touch as a layer over the keys: tap shows or hides the OSD, a horizontal fling
  switches channel, a swipe up opens the guide, and the guide's axis pans under
  a finger.
- A guide sized for a phone (90 minutes in a 72 px channel column) next to the
  television's three hours, and finger-sized controls everywhere a tap can land.
- Immersive system bars in the player, with every surface reading
  `viewPadding` so a cutout or a gesture handle cannot eat the clock.

### Changed

- The first-run screens (server address, pairing, setup) had no phone layout at
  all: their actions now take the content width with a 48 dp floor, instead of
  being sized by their own label.

### Fixed

- A focus that a window resize dropped is brought back on screen
  (`FocusReveal`), so an arrow key cannot leave the focus somewhere invisible.

## [0.4.0] - 2026-11-09 (client)

- The app boots like a web app's preload: the offline runtime opens before the
  first frame, the first channel's plugin resolve starts before `runApp`, and
  the update check moved to the background after the app is up.
- The updater is two halves, and only the rollback half is on the boot path.
- The launcher supervises the app and restarts a process killed by a signal,
  with a message, instead of it vanishing.

## [0.3.15] - 2026-11-03 (backend)

- Plugin host: install, verify, run, JSON-RPC, with a play route that answers
  `no-store` and never pipes video.
- Declared plugin settings: a plugin names its own keys, and the host refuses a
  key it did not declare or a value of the wrong type.
- Channel logos, served from the `channel` row and readable with a device token.

[releases]: https://github.com/rafaelvieiras/playheadtv/releases
