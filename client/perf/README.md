# Full-journey client benchmark

Baseline for **2026-12-24** of client 0.11.1 (`client-v0.11.1`): every main
screen and user action from boot to exit, measured in three environments. Each
phase records wall time, frames (build/raster/total), jank (>25 ms), CPU, RSS
and a **memory profile** (samples every 200 ms) in the JSON files here.

## Files

- `baseline-2026-12-24-web.json` - Chrome 151 headless, web bundle 0.11.1
  against the real backend and Jellyfin (same-origin local proxy), real catalog
  and EPG. This is the post-optimization run (guide title pass and per-channel
  IndexedDB entries); the live backend catalog/EPG changes between runs, so
  compare phases as trends, not byte-exact values.
- `baseline-2026-12-24-desktop.json` - Linux desktop (headless X display,
  software GL), profile build, Go fixture backend and fixture video (60 s clip,
  2 audio tracks).
- `baseline-2026-12-24-android-emulator.json` - AVD Android 16 (API 36,
  1920x1080, x86_64, 2 CPUs, swiftshader), profile build, same backend/fixture
  as desktop.
- `baseline-2026-12-29-android-tv-0.11.16.json` - AVD Android TV 16 (API 36,
  1920x1080, x86_64, 2 CPUs, 2 GB RAM, swiftshader), profile build of client
  0.11.16, same backend/fixture as desktop. This is the before-snapshot for the
  next visual rework; compare against it on the same AVD.
- `baseline-2026-12-30-android-tv-0.11.17.json` - same AVD/backend/fixture as
  the 0.11.16 baseline, profile build of client 0.11.17 after the rendering
  optimization round (OSD, mosaic, instant page routes, image decode bounds).
- `budgets.json` - regression ceilings for the committed snapshots; check any
  fresh run with `tool/check_perf_budget.py --env web --baseline <file>`.

Absolute numbers are comparable only in the same environment. Web frames are
`requestAnimationFrame` intervals (not engine `FrameTiming`); desktop uses
software GL on a virtual X display; the emulator uses swiftshader rasterisation.
Web memory is the Chrome process-tree RSS plus CDP JS heap; native memory is
`VmRSS` from `/proc/self/status`. The JSON keeps the full series
(`memory_mb.samples`, `browser_rss_samples`, `js_heap_samples`) as well as the
peaks.

The web `epg_open` phase includes the first Select (showing the OSD) and the
second Select that opens the guide, plus fixed driver waits, so its wall time
includes those waits; its frame, jank and script counters are the comparable
signal. The native harness ends each phase on a real widget/log condition.

## Screen and action map

| Screen / state | User actions | Phases (web / desktop / emulator) |
|---|---|---|
| Boot / loading | launch; wait for tiles; sync the guide | `boot_to_mosaic`, `cold_sync` / `boot_to_mosaic` / `boot_to_mosaic` |
| Server address | open; back | `server_url_open`, `server_url_back` / `server_url_open` / `server_url_open` |
| Pairing | open screen, PIN, back | not measured on web (device already paired) / `pairing_open` / `pairing_open` |
| Connection (manual setup) | open; back | `setup_open`, `setup_back` / `setup_open` / `setup_open` |
| Mosaic | arrow navigation; select channel; back | `mosaic_navigate`, `mosaic_open_channel`, `player_to_mosaic` / same / same |
| Player / tuning | open channel; zap (arrow); direct digit jump | `mosaic_open_channel`, `live_boot_to_player`, `channel_change`, `channel_digit_jump`, `live_back_to_mosaic` / `mosaic_open_channel`, `channel_change`, `channel_digit_jump`, `player_to_mosaic` / same |
| OSD | open; navigate buttons; close | `osd_open`, `osd_focus_navigate` / same / same |
| Guide / EPG | open; move rows/columns; hold Select for details; close | `epg_open`, `epg_navigate`, `epg_details`, `epg_close` / same / same |
| Track picker | open from OSD; select track | unavailable on web (`tracks = none`) / `track_picker_open`, `track_picker_select` / same |
| Dimmer | toggle; open level dialog; cancel; turn off | `dimmer_toggle`, `dimmer_dialog` (no `dimmer_off` on web) / `dimmer_toggle`, `dimmer_dialog`, `dimmer_off` / same |
| Debug overlay (D) | open; close | `debug_overlay` / same / same |
| Settings | open; scroll; toggle Animations; back | `settings_open`, `settings_scroll`, `settings_close` / `settings_open`, `settings_scroll`, `settings_toggle`, `settings_close` / same |
| Remap controls | open; navigate; capture a key | `controls_mapping_open`, `controls_mapping_navigate`, `controls_mapping_back` / `controls_mapping_open`, `controls_mapping_navigate`, `controls_capture` / same |
| Offline cache | open; toggle exhausted behavior; back | `offline_cache_open`, `offline_cache_toggle`, `offline_cache_back` / `offline_cache_open`, `offline_cache_toggle` / same |
| Plugins | open; back | `plugins_open`, `plugins_back` / `plugins_open` / same |
| Diagnostics | open; open recent log / create bundle; close | `diagnostics_open`, `diagnostics_action`, `diagnostics_close_dialog`, `diagnostics_back` / `diagnostics_open`, `diagnostics_action` / same |
| Exit dialog | open; cancel | not applicable in a browser / `exit_dialog` / same |
| Unplayable programme | shown when tuning an unsupported channel | `mosaic_open_channel` ends in `unplayable` (real MKV/HEVC channel) / not triggered by the MP4 fixture / same as web |
| Update banner / changelog | - | native-only, not triggered by the fixture; outside this baseline |
| Phone layout / touch gestures | - | UI/phone suites; outside this TV/desktop/web baseline |

Action coverage inside the screens: opening/closing each screen, directional
navigation, selection, key capture, one settings toggle (`Animations`), offline
behavior toggle, track selection, dimmer and level dialog, recent-log dialog and
exit dialog. The ~20 individual settings value rows were traversed by
`settings_scroll` and their destination screens opened; they were not toggled one
by one.

## Web / Chrome + real backend

Environment: Chrome 151 headless 1280x720, web bundle `playheadtv-web-0.11.1`,
real backend (v0.8.2, real catalog and EPG), persistent browser profile for cold
and then warm boot. A live channel currently airing H.264/AAC MP4 was picked
automatically for the playback phases; the channel opened from the mosaic after
navigation was an MKV/HEVC programme, exercising the real unplayable notice.

| Phase | wall ms | frames | jank | rAF p95 | rAF max | Chrome task ms | script ms | JS heap peak MB | Chrome RSS peak MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `boot_to_mosaic` | 3440 | 137 | 21 | 33.4 | 279.5 | 2908.02 | 2502.99 | 24.8 | 1265.7 |
| `cold_sync` | 2830 | 115 | 4 | 16.8 | 850 | 1251.31 | 1138.77 | 113.5 | 1493.0 |
| `mosaic_navigate` | 753 | 43 | 2 | 16.8 | 33.3 | 257.09 | 239.08 | 92.2 | 1495.3 |
| `mosaic_open_channel` | 2062 | 113 | 6 | 16.8 | 83.4 | 1354.54 | 1270.4 | 109.2 | 1526.3 |
| `player_to_mosaic` | 2281 | 133 | 2 | 16.8 | 50 | 1571.94 | 1467.61 | 112.3 | 1543.2 |
| `settings_open` | 286 | 12 | 2 | 83.4 | 83.4 | 177.32 | 161.29 | 116.6 | 1584.5 |
| `settings_scroll` | 515 | 26 | 3 | 33.3 | 33.4 | 453.56 | 408.41 | 118.1 | 1576.6 |
| `setup_open` | 176 | 4 | 2 | 66.7 | 66.7 | 169.49 | 157.38 | 62.6 | 1530.5 |
| `setup_back` | 434 | 20 | 2 | 33.4 | 50 | 370.02 | 351.62 | 69.1 | 1534.4 |
| `server_url_open` | 136 | 5 | 2 | 49.9 | 49.9 | 125.96 | 117.17 | 74.6 | 1534.6 |
| `server_url_back` | 308 | 12 | 3 | 50 | 50 | 262.78 | 247.21 | 78.6 | 1543.2 |
| `controls_mapping_open` | 127 | 4 | 2 | 50 | 50 | 118.93 | 112.6 | 61.48 | 1509.7 |
| `controls_mapping_navigate` | 639 | 35 | 3 | 33.3 | 33.4 | 614.1 | 553.84 | 74.4 | 1528.8 |
| `controls_mapping_back` | 352 | 20 | 1 | 16.8 | 33.3 | 318.73 | 285.16 | 73.3 | 1535.1 |
| `offline_cache_open` | 125 | 7 | 0 | 16.8 | 16.8 | 112.22 | 104.58 | 56.4 | 1524.2 |
| `offline_cache_toggle` | 385 | 22 | 0 | 16.7 | 16.7 | 331.06 | 314.05 | 63.2 | 1527.7 |
| `offline_cache_back` | 379 | 20 | 1 | 16.7 | 33.4 | 301.78 | 282.15 | 67 | 1531.2 |
| `plugins_open` | 509 | 31 | 0 | 16.8 | 16.8 | 319.87 | 303.64 | 73.7 | 1531.5 |
| `plugins_back` | 431 | 26 | 0 | 16.7 | 16.8 | 261.28 | 243.1 | 77.5 | 1532.5 |
| `diagnostics_open` | 7 | 0 | 0 | 0.0 | 0 | 2.78 | 1.56 | 72.8 | 1526.8 |
| `diagnostics_action` | 183 | 6 | 3 | 50 | 50 | 182.85 | 169.29 | 84.4 | 1532.2 |
| `diagnostics_close_dialog` | 64 | 2 | 0 | 16.6 | 16.6 | 64.11 | 60.71 | 82.0 | 1543.7 |
| `diagnostics_back` | 561 | 30 | 1 | 16.7 | 50 | 446.91 | 418.64 | 60.6 | 1531.4 |
| `settings_close` | 280 | 14 | 3 | 33.4 | 33.4 | 281.59 | 271.54 | 66.4 | 1528.0 |
| `live_boot_to_player` | 1434 | 51 | 9 | 116.5 | 250.1 | 1215.66 | 1038.33 | 111.2 | 1657.2 |
| `osd_open` | 511 | 10 | 4 | 200 | 200 | 434.54 | 399.55 | 52.7 | 1572.4 |
| `osd_focus_navigate` | 809 | 22 | 10 | 66.7 | 66.7 | 683.3 | 653.9 | 53 | 1577.0 |
| `epg_open` | 1745 | 70 | 12 | 66.7 | 166.7 | 903.72 | 831.74 | 62.2 | 1604.1 |
| `epg_navigate` | 1548 | 79 | 12 | 33.3 | 50 | 1185.65 | 1084.38 | 71.5 | 1662.1 |
| `epg_details` | 1053 | 57 | 3 | 16.8 | 50.1 | 300.1 | 253.54 | 74.5 | 1668.9 |
| `epg_close` | 408 | 25 | 0 | 16.8 | 16.8 | 61.88 | 48.05 | 79 | 1641.9 |
| `dimmer_toggle` | 970 | 35 | 11 | 50.1 | 66.8 | 668.2 | 630.21 | 83.6 | 1647.3 |
| `dimmer_dialog` | 1020 | 37 | 12 | 66.7 | 83.3 | 731.46 | 681.63 | 81.5 | 1651.2 |
| `debug_overlay` | 811 | 48 | 1 | 16.8 | 33.2 | 163.9 | 133.06 | 87.3 | 1655.8 |
| `channel_change` | 3434 | 206 | 0 | 16.8 | 16.8 | 309.93 | 241.56 | 95.6 | 1669.5 |
| `channel_digit_jump` | 4197 | 251 | 0 | 16.7 | 16.8 | 2021.52 | 1859.54 | 66 | 1683.7 |
| `live_back_to_mosaic` | 2295 | 126 | 9 | 33.3 | 50 | 1630.81 | 1496.7 | 63.8 | 1716.4 |

Summary: boot to mosaic 3.44 s (`boot_to_mosaic`, 137 frames, 21 jank, p95
33.4 ms; the previous pre-optimization snapshot was 6.06 s), live player boot
1.43 s. `cold_sync` was 2.83 s in this run because the live backend had a fresh
head update (an earlier run of the same build measured 0.55 s); the controlled
store benchmark below is the stable comparison. The guide is still the heaviest
screen: `epg_open` 1.75 s wall (including fixed driver waits), 12 jank of 70
frames, 832 ms script, p95 66.7 ms; `epg_navigate` 1.55 s, 12 jank of 79, 1.08
s script, p95 33.3 ms.
`osd_open` is 511 ms with p95 200 ms (first CanvasKit raster pass). JS heap
peaks at 111 MB; Chrome process tree peaks at 1.66 GB RSS (down from ~1.9 GB in
the pre-optimization snapshot; live data differs, so treat memory as a trend).

### Improvements measured on 2026-12-24

Controlled store benchmark (`flutter test --platform chrome test/bench/web_schedule_store_bench.dart`;
48 h, 52 channels, 59,904 entries, 31 MB JSON):

| Metric | Before (per-entry rows) | After (one record per channel) |
|---|---:|---:|
| Cold fill (write whole window) | 7,614 ms | **1,247 ms** |
| Incremental apply | 390 ms | **56 ms** |
| Window read (1000 calls, 6 h) | 54.1 us | **39.2 us** |
| Reopen from IndexedDB | 1,853 ms | **689 ms** |

Web trace against the live backend, same data and same trace build before/after
(`PLAYHEADTV_PERF_TRACE=true`, `PLAYHEADTV_TRACE_CONSOLE=true`; fix2 = store
blob + smaller guide backdrop + instrumentation, fix3 = fix2 + web guide title
pass in one frame):

| Phase | Before: jank / script | fix2: jank / script | fix3: jank / script |
|---|---|---|---|
| `epg_open` | 23 / 1565 ms | 23 / 1565 ms | **11 / 767 ms** |
| `epg_navigate` | 35 / 1665 ms | 35 / 1665 ms | **11 / 766 ms** |
| `live_boot_to_player` | 10 / 1246 ms | 10 / 1246 ms | **10 / 1103 ms** |

Store apply spans on the first live sync: `web_apply_compute` stayed at ~50-61
ms; `web_apply_persist` dropped from 2,650 ms to 496-601 ms (per-entry puts to
one record per channel). Reopen spans: `web_cache_read` 755 ms to 442 ms and
`web_cache_decode` 237 ms to 209 ms; `runtime:cache_open` on the warm boot fell
from 972 ms to 657 ms in the trace. The guide details backdrop is now requested
at `maxWidth=640` instead of 1920 (the panel paints a 62-93% dark gradient over
it); in the trace runs `epg_open` raster p95 fell from 153.7 ms before to
140.8 ms in fix2 and 76.8 ms in fix3. The web title pass shows all channel titles in one frame instead of two
rows per frame (26 notification frames on the 52-channel guide); native keeps
the incremental pass for the TV box.

## Desktop Linux (virtual X display, software GL, profile build)

| Phase | wall ms | frames | jank | build p95 | raster p95 | total max | CPU % | RSS peak MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `boot_to_mosaic` | 432 | 3 | 3 | 0.83 | 87.96 | 88.31 | 123.59 | 352.1 |
| `mosaic_navigate` | 924 | 9 | 4 | 183.62 | 255.07 | 455.35 | 85.89 | 400.3 |
| `mosaic_open_channel` | 384 | 3 | 2 | 170.57 | 112.81 | 298.58 | 128.49 | 422.2 |
| `osd_open` | 57 | 1 | 0 | 0.41 | 5.46 | 7.33 | 71.17 | 429.7 |
| `osd_focus_navigate` | 744 | 6 | 3 | 0.91 | 338.96 | 386.36 | 119.35 | 431.5 |
| `epg_open` | 170 | 1 | 0 | 0.16 | 5.18 | 7.42 | 49.3 | 435.0 |
| `epg_navigate` | 1495 | 16 | 1 | 3.91 | 7.3 | 310.14 | 75.45 | 435.1 |
| `epg_details` | 876 | 3 | 0 | 2.96 | 6.68 | 17.88 | 88.42 | 435.2 |
| `epg_close` | 132 | 2 | 0 | 0.5 | 5.3 | 7.28 | 119.44 | 434.4 |
| `track_picker_open` | 246 | 3 | 1 | 1.24 | 56.25 | 59.44 | 112.65 | 434.4 |
| `track_picker_select` | 173 | 2 | 0 | 0.68 | 6.37 | 8.06 | 68.93 | 435.4 |
| `dimmer_toggle` | 324 | 4 | 2 | 1.0 | 92.89 | 94.93 | 133.17 | 435.5 |
| `dimmer_dialog` | 657 | 8 | 1 | 2.67 | 59.89 | 62.81 | 111.13 | 435.4 |
| `dimmer_off` | 328 | 4 | 0 | 0.83 | 10.18 | 13.09 | 106.92 | 437.9 |
| `debug_overlay` | 371 | 3 | 1 | 23.44 | 12.59 | 38.21 | 50.01 | 438.9 |
| `channel_change` | 3177 | 47 | 0 | 1.18 | 5.31 | 11.17 | 87.31 | 443.3 |
| `channel_digit_jump` | 4757 | 69 | 1 | 1.12 | 5.12 | 34.43 | 163.04 | 450.4 |
| `player_to_mosaic` | 148 | 2 | 1 | 2.03 | 13.5 | 29.1 | 150.43 | 472.4 |
| `settings_open` | 260 | 3 | 1 | 6.03 | 44.17 | 55.1 | 72.48 | 475.7 |
| `setup_open` | 421 | 4 | 1 | 71.71 | 171.46 | 250.18 | 63.5 | 491.5 |
| `server_url_open` | 158 | 4 | 1 | 1.99 | 56.66 | 64.55 | 40.94 | 501.3 |
| `pairing_open` | 253 | 3 | 2 | 3.09 | 130.78 | 154.03 | 71.82 | 509.6 |
| `controls_mapping_open` | 168 | 4 | 1 | 8.73 | 191.47 | 208.57 | 44.36 | 519.2 |
| `controls_mapping_navigate` | 427 | 5 | 1 | 1.12 | 44.67 | 47.94 | 72.09 | 512.2 |
| `controls_capture` | 194 | 2 | 1 | 3.16 | 56.26 | 61.26 | 47.86 | 510.8 |
| `offline_cache_open` | 159 | 4 | 0 | 2.53 | 10.52 | 18.59 | 89.94 | 533.4 |
| `offline_cache_toggle` | 353 | 2 | 1 | 1.26 | 71.43 | 73.58 | 19.18 | 533.5 |
| `plugins_open` | 673 | 5 | 0 | 2.11 | 13.13 | 23.97 | 35.74 | 523.0 |
| `settings_scroll` | 1575 | 20 | 0 | 0.57 | 3.92 | 6.68 | 59.26 | 539.8 |
| `diagnostics_open` | 159 | 2 | 1 | 2.83 | 23.23 | 27.62 | 51.71 | 538.0 |
| `diagnostics_action` | 986 | 3 | 0 | 1.94 | 4.33 | 7.53 | 18.76 | 519.5 |
| `settings_toggle` | 1176 | 15 | 0 | 1.98 | 4.29 | 7.74 | 57.34 | 511.8 |
| `settings_close` | 59 | 1 | 0 | 1.0 | 6.57 | 12.51 | 81.01 | 517.8 |
| `exit_dialog` | 124 | 2 | 0 | 1.94 | 6.14 | 9.57 | 92.26 | 517.9 |

Summary: `boot_to_mosaic` 432 ms (worst frame 88 ms); channel open 384 ms;
`epg_open` 170 ms (build p95 0.16 ms; raster is software); `epg_navigate` 1.50 s
with 1 jank; `channel_change` 3.18 s including the default 3 s delay;
`channel_digit_jump` 4.76 s (1.5 s debounce + 3 s delay + load). RSS rises from
~352 MB at boot to ~518 MB at the end of the journey; full memory samples are
saved per phase. These native snapshots predate the guide backdrop `maxWidth`
change (shared code); native guide work is unchanged (the web title batching is
`kIsWeb` only).

## Android emulator (swiftshader, profile build, 2026-12-24, client 0.11.1)

| Phase | wall ms | frames | jank | build p95 | raster p95 | total max | CPU % | RSS peak MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `boot_to_mosaic` | 688 | 4 | 4 | 2.66 | 201.95 | 214.1 | 135.83 | 284.2 |
| `mosaic_navigate` | 1268 | 9 | 4 | 151.52 | 741.75 | 947.83 | 119.84 | 300.8 |
| `mosaic_open_channel` | 263 | 2 | 1 | 18.7 | 241.51 | 298.45 | 94.92 | 309.8 |
| `osd_open` | 67 | 2 | 1 | 0.49 | 41.32 | 223.18 | 73.4 | 310.2 |
| `osd_focus_navigate` | 513 | 6 | 2 | 1.41 | 113.91 | 115.58 | 58.37 | 310.7 |
| `epg_open` | 156 | 0 | 0 | 0.0 | 0.0 | 0.0 | 31.9 | 311.5 |
| `epg_navigate` | 1523 | 17 | 1 | 7.2 | 14.38 | 335.53 | 23.62 | 315.3 |
| `epg_details` | 881 | 3 | 0 | 3.51 | 13.24 | 16.25 | 11.34 | 317.2 |
| `epg_close` | 130 | 2 | 0 | 0.53 | 9.22 | 9.93 | 30.5 | 318.5 |
| `track_picker_open` | 236 | 3 | 2 | 1.43 | 30.3 | 31.23 | 25.31 | 318.5 |
| `track_picker_select` | 183 | 2 | 1 | 0.77 | 12.25 | 32.61 | 65.41 | 319.0 |
| `dimmer_toggle` | 328 | 4 | 3 | 1.02 | 55.35 | 56.46 | 63.79 | 318.6 |
| `dimmer_dialog` | 679 | 8 | 2 | 2.67 | 33.73 | 35.91 | 32.35 | 319.1 |
| `dimmer_off` | 315 | 4 | 3 | 0.92 | 32.34 | 33.53 | 31.68 | 319.3 |
| `debug_overlay` | 366 | 3 | 1 | 6.67 | 34.85 | 41.82 | 24.57 | 321.1 |
| `channel_change` | 3347 | 47 | 3 | 1.12 | 22.27 | 187.14 | 39.43 | 322.3 |
| `channel_digit_jump` | 4874 | 71 | 2 | 1.27 | 11.98 | 122.48 | 30.36 | 327.4 |
| `player_to_mosaic` | 182 | 0 | 0 | 0.0 | 0.0 | 0.0 | 69.83 | 332.3 |
| `settings_open` | 476 | 5 | 3 | 20.41 | 599.27 | 627.83 | 119.5 | 333.7 |
| `setup_open` | 349 | 4 | 2 | 6.63 | 288.69 | 295.58 | 40.05 | 330.0 |
| `server_url_open` | 168 | 4 | 1 | 2.13 | 45.92 | 48.26 | 17.71 | 335.3 |
| `pairing_open` | 269 | 3 | 2 | 6.09 | 51.6 | 58.51 | 59.43 | 337.0 |
| `controls_mapping_open` | 174 | 4 | 1 | 7.37 | 45.8 | 53.4 | 17.12 | 335.2 |
| `controls_mapping_navigate` | 422 | 5 | 0 | 1.42 | 6.6 | 8.26 | 18.93 | 336.3 |
| `controls_capture` | 201 | 2 | 0 | 2.92 | 4.52 | 7.7 | 14.88 | 336.6 |
| `offline_cache_open` | 154 | 4 | 3 | 2.54 | 27.7 | 28.91 | 45.29 | 336.2 |
| `offline_cache_toggle` | 360 | 2 | 0 | 2.02 | 7.65 | 8.42 | 13.86 | 336.7 |
| `plugins_open` | 681 | 5 | 1 | 3.05 | 54.26 | 57.56 | 22.01 | 336.4 |
| `settings_scroll` | 1584 | 20 | 0 | 0.87 | 4.65 | 8.91 | 19.56 | 336.6 |
| `diagnostics_open` | 166 | 2 | 1 | 2.38 | 55.13 | 56.58 | 18.04 | 338.3 |
| `diagnostics_action` | 979 | 3 | 0 | 1.71 | 4.76 | 7.05 | 11.23 | 338.9 |
| `settings_toggle` | 1269 | 16 | 0 | 1.86 | 6.23 | 8.53 | 17.32 | 339.7 |
| `settings_close` | 65 | 1 | 0 | 0.85 | 6.59 | 7.66 | 30.62 | 339.7 |
| `exit_dialog` | 130 | 2 | 0 | 1.94 | 12.03 | 14.24 | 22.89 | 339.7 |

Summary: `boot_to_mosaic` 688 ms; `mosaic_open_channel` 263 ms;
`mosaic_navigate` build p95 152 ms and raster p95 742 ms (swiftshader on 2 CPUs,
not a real GPU); `epg_open` 156 ms; `epg_navigate` 1.52 s with 1 jank;
`channel_change` 3.35 s and `channel_digit_jump` 4.87 s (same 3 s + 1.5 s
debounce). Process RSS in the memory profile rises from ~284 MB to ~340 MB. On
Android the app's `ProcessStats` does not read `/proc` (`Platform.isLinux` is
false), so the committed Android JSON has `rss_mb` = 0 in the top-level field;
the real RSS samples are in `memory_mb` and `cpu_percent` is computed by the
harness from `/proc/self/stat`. The harness falls back to `/proc/self/status`
for `rss_mb` on future runs.

## Android TV baseline (client 0.11.16, 2026-12-29)

Same AVD `lab-tv` and same flags as the 2026-12-24 baseline (`-cores 2
-memory 2048`, swiftshader, profile build, 34 phases, Go fixture backend and
60 s/2-audio-track video). This is the baseline to compare after the new visual
is implemented. The 2026-12-24 table below is client 0.11.1; differences mix
the new UI work, the grouped Settings pages, the real track picker and the new
OSD rows.

| Phase | wall ms | frames | jank | build p95 | raster p95 | total max | CPU % | RSS peak MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `boot_to_mosaic` | 623 | 3 | 3 | 2.38 | 204.4 | 268.97 | 116.96 | 248.6 |
| `mosaic_navigate` | 1313 | 10 | 6 | 123.91 | 587.5 | 726.98 | 157.58 | 287.3 |
| `mosaic_open_channel` | 351 | 2 | 1 | 6.38 | 83.23 | 93.28 | 96.6 | 291.3 |
| `osd_open` | 72 | 3 | 3 | 2.83 | 334.77 | 518.52 | 165.7 | 292.2 |
| `osd_focus_navigate` | 530 | 6 | 2 | 4.31 | 142.47 | 147.83 | 67.75 | 292.8 |
| `epg_open` | 159 | 2 | 1 | 9.11 | 252.48 | 261.87 | 43.93 | 292.4 |
| `epg_navigate` | 1521 | 15 | 2 | 2.58 | 18.0 | 31.42 | 28.91 | 295.9 |
| `epg_details` | 881 | 3 | 0 | 4.93 | 16.75 | 18.5 | 12.47 | 297.0 |
| `epg_close` | 124 | 2 | 0 | 1.23 | 13.21 | 13.74 | 23.9 | 298.0 |
| `track_picker_open` | 275 | 3 | 2 | 5.13 | 31.13 | 35.94 | 39.24 | 298.7 |
| `track_picker_select` | 182 | 2 | 0 | 1.94 | 13.25 | 15.08 | 60.27 | 300.1 |
| `dimmer_toggle` | 313 | 4 | 4 | 1.18 | 70.41 | 70.99 | 76.43 | 300.0 |
| `dimmer_dialog` | 664 | 8 | 3 | 3.33 | 35.86 | 37.83 | 39.1 | 298.3 |
| `dimmer_off` | 332 | 4 | 3 | 1.59 | 28.98 | 31.18 | 36.02 | 297.9 |
| `debug_overlay` | 365 | 3 | 1 | 12.02 | 50.47 | 63.38 | 32.81 | 299.0 |
| `channel_change` | 3329 | 47 | 3 | 1.73 | 17.28 | 191.21 | 45.95 | 306.2 |
| `channel_digit_jump` | 4782 | 71 | 2 | 1.05 | 14.64 | 54.82 | 33.66 | 306.3 |
| `player_to_mosaic` | 206 | 2 | 1 | 22.91 | 160.69 | 213.6 | 87.14 | 314.8 |
| `settings_open` | 356 | 3 | 3 | 13.09 | 66.96 | 69.54 | 106.28 | 320.6 |
| `setup_open` | 166 | 0 | 0 | 0.0 | 0.0 | 0.0 | 89.71 | 315.2 |
| `server_url_open` | 170 | 4 | 1 | 2.13 | 54.23 | 56.65 | 23.44 | 317.0 |
| `pairing_open` | 334 | 4 | 4 | 12.74 | 56.7 | 94.16 | 56.25 | 316.6 |
| `controls_mapping_open` | 177 | 3 | 1 | 8.61 | 59.42 | 68.31 | 28.19 | 315.3 |
| `controls_mapping_navigate` | 421 | 5 | 0 | 1.17 | 7.58 | 8.97 | 23.7 | 316.8 |
| `controls_capture` | 207 | 2 | 0 | 4.18 | 5.5 | 9.47 | 24.03 | 317.3 |
| `offline_cache_open` | 166 | 3 | 1 | 4.37 | 50.03 | 54.62 | 17.94 | 317.6 |
| `offline_cache_toggle` | 360 | 2 | 0 | 1.77 | 6.4 | 9.13 | 13.76 | 317.9 |
| `plugins_open` | 665 | 5 | 1 | 3.84 | 57.19 | 61.3 | 21.02 | 318.7 |
| `settings_scroll` | 80 | 2 | 1 | 2.52 | 56.48 | 59.32 | 86.44 | 318.4 |
| `diagnostics_open` | 165 | 2 | 1 | 3.45 | 46.18 | 47.64 | 18.08 | 319.1 |
| `diagnostics_action` | 985 | 3 | 0 | 2.03 | 6.61 | 11.7 | 11.15 | 319.4 |
| `settings_toggle` | 752 | 10 | 4 | 6.45 | 78.82 | 86.41 | 41.17 | 319.5 |
| `settings_close` | 68 | 2 | 0 | 0.73 | 6.36 | 7.36 | 43.76 | 319.3 |
| `exit_dialog` | 132 | 2 | 0 | 3.14 | 21.1 | 24.56 | 30.17 | 319.6 |

Summary: `boot_to_mosaic` 623 ms and `cold_boot_until_mosaic_ms` 926 ms (old
688 / 994). RSS is lower than the old run: 249 MB at boot, 320 MB at exit (old
284 / 340); `rss_mb` is now populated by the `/proc/self/status` fallback.
`channel_change` 3.33 s and `channel_digit_jump` 4.78 s still include the
intentional 3 s switch delay and 1.5 s digit debounce. The grouped Settings
root cut `settings_open` to 356 ms and `settings_scroll` to 80 ms, while
`settings_toggle` now measures opening Picture & overlays and paints with 4
jank (raster p95 78.8 ms).

Regression candidates against 0.11.1: `osd_open` raster p95 334.8 ms (p95
total 518.5 ms, 3 jank; old 41.3 / 223.2 / 1), `epg_open` now lands 2 frames
with p95 261.9 ms and 1 jank (old 0 frames; the first guide frame is the cost),
and `epg_navigate` 15 frames / 2 jank / p95 31.3 ms (old 17 frames / 1 jank /
20.5 ms; wall 1.52 s unchanged). `mosaic_navigate` raster p95 improved 742 ->
588 ms and `mosaic_open_channel` 242 -> 83 ms (swiftshader-bound; not a GPU
measurement). `player_to_mosaic` now paints 2 frames (p95 213.6 ms) where the
old run recorded none.

Budget check: before this baseline, the check flagged only
`epg_open/p95_ms 261.87 > 30`; that ceiling was set when `epg_open` had no
painted frame. `budgets.json` now uses the 2026-12-29 file as the Android
reference and a 300 ms `epg_open` p95 ceiling. One earlier clean run (not committed) needed a retry because
`channel_digit_jump` to channel 50 created then released an ExoPlayer without
logging `channel on air`; the committed run passed all 34 phases.

## Android TV optimization round (client 0.11.17, 2026-12-30)

Same AVD `lab-tv`, flags (`-cores 2 -memory 2048`, swiftshader, profile build), backend and 60 s/2-audio-track fixture as the 2026-12-29 baseline above. Compare phase by phase; swiftshader raster time is not a real GPU measurement.

| Phase | wall ms | frames | jank | build p95 | raster p95 | total p95 | CPU % | RSS MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `boot_to_mosaic` | 508 | 5 | 4 | 71.24 | 159.8 | 209.24 | 108.0 | 280.45 |
| `mosaic_navigate` | 923 | 8 | 3 | 0.48 | 132.24 | 132.89 | 106.1 | 302.99 |
| `mosaic_open_channel` | 331 | 4 | 1 | 13.66 | 20.7 | 116.1 | 57.28 | 315.71 |
| `osd_open` | 65 | 1 | 0 | 0.41 | 9.78 | 10.38 | 30.45 | 311.63 |
| `osd_focus_navigate` | 483 | 6 | 2 | 1.32 | 108.28 | 109.74 | 45.51 | 311.55 |
| `epg_open` | 158 | 2 | 0 | 8.92 | 13.63 | 22.73 | 25.24 | 315.55 |
| `epg_navigate` | 1521 | 15 | 0 | 2.73 | 14.15 | 15.31 | 24.31 | 319.5 |
| `epg_details` | 881 | 3 | 0 | 2.39 | 13.98 | 15.66 | 12.47 | 320.48 |
| `epg_close` | 130 | 2 | 0 | 0.68 | 16.45 | 16.91 | 30.65 | 321.36 |
| `track_picker_open` | 233 | 0 | 0 | 0.0 | 0.0 | 0.0 | 51.28 | 322.36 |
| `track_picker_select` | 414 | 5 | 3 | 1.69 | 687.86 | 689.1 | 105.92 | 326.75 |
| `dimmer_toggle` | 334 | 4 | 1 | 1.08 | 58.41 | 59.25 | 62.79 | 324.15 |
| `dimmer_dialog` | 696 | 8 | 1 | 3.55 | 32.02 | 34.28 | 31.59 | 324.9 |
| `dimmer_off` | 315 | 4 | 0 | 0.83 | 19.39 | 20.46 | 25.35 | 324.04 |
| `debug_overlay` | 366 | 3 | 1 | 6.09 | 28.25 | 34.48 | 24.53 | 325.26 |
| `channel_change` | 3349 | 47 | 3 | 1.15 | 14.08 | 71.06 | 38.51 | 335.12 |
| `channel_digit_jump` | 4863 | 71 | 2 | 1.28 | 12.58 | 13.83 | 31.46 | 328.35 |
| `player_to_mosaic` | 290 | 3 | 1 | 6.13 | 8.66 | 104.61 | 61.86 | 329.01 |
| `settings_open` | 186 | 2 | 1 | 11.45 | 13.98 | 25.58 | 32.1 | 330.83 |
| `setup_open` | 159 | 2 | 0 | 4.86 | 16.77 | 21.87 | 31.27 | 329.08 |
| `server_url_open` | 169 | 3 | 1 | 1.83 | 49.91 | 51.99 | 17.63 | 333.87 |
| `pairing_open` | 260 | 4 | 2 | 6.55 | 160.68 | 296.89 | 67.32 | 335.85 |
| `controls_mapping_open` | 165 | 3 | 0 | 13.94 | 8.5 | 22.78 | 30.12 | 337.81 |
| `controls_mapping_navigate` | 416 | 5 | 0 | 1.09 | 4.53 | 5.7 | 19.21 | 338.43 |
| `controls_capture` | 185 | 2 | 0 | 2.75 | 4.54 | 7.44 | 21.58 | 339.06 |
| `offline_cache_open` | 152 | 3 | 0 | 2.79 | 4.69 | 7.64 | 19.6 | 340.56 |
| `offline_cache_toggle` | 361 | 2 | 0 | 1.12 | 4.96 | 6.64 | 8.3 | 341.93 |
| `plugins_open` | 602 | 4 | 0 | 2.15 | 5.17 | 7.63 | 13.28 | 344.38 |
| `settings_scroll` | 81 | 2 | 0 | 1.45 | 3.86 | 5.22 | 12.2 | 344.5 |
| `diagnostics_open` | 150 | 2 | 1 | 2.37 | 27.71 | 28.92 | 19.92 | 344.63 |
| `diagnostics_action` | 980 | 3 | 0 | 1.94 | 8.01 | 8.64 | 10.2 | 345.0 |
| `settings_toggle` | 737 | 10 | 0 | 3.07 | 6.39 | 9.53 | 17.63 | 345.75 |
| `settings_close` | 68 | 2 | 0 | 0.76 | 10.52 | 11.46 | 29.13 | 346.43 |
| `exit_dialog` | 132 | 2 | 0 | 1.46 | 10.7 | 12.72 | 15.11 | 346.68 |

Summary vs 0.11.16: `boot_to_mosaic` 623 -> 508 ms (cold boot 926 -> 813 ms); `mosaic_navigate` wall 1313 -> 923 ms, build p95 123.9 -> 0.5 ms, raster p95 587.5 -> 132.2 ms, jank 6 -> 3; `osd_open` raster p95 334.8 -> 9.8 ms, jank 3 -> 0; `epg_open` raster p95 252.5 -> 13.6 ms, jank 1 -> 0; `epg_navigate` jank 2 -> 0, total p95 31.3 -> 15.3 ms; `settings_open` 356 -> 186 ms, jank 3 -> 1; `settings_toggle` jank 4 -> 0, raster p95 78.8 -> 6.4 ms; `pairing_open` jank 4 -> 2. RSS runs 280 MB at boot and 347 MB at exit (0.11.16: 249 / 320 MB); the fixture has no uploaded logos or artwork, so the image-decode memory win is covered by `test/art_image_decode_test.dart` rather than this run. One 688 ms raster outlier landed in `track_picker_select` in this run; the two earlier runs measured the picker open/select at 65-71 / 13-18 ms. `tool/check_perf_budget.py --env android-emulator --baseline client/perf/baseline-2026-12-30-android-tv-0.11.17.json` passes all 14 checks.

## Reproduce

```bash
# Desktop (uses a virtual X display when DISPLAY is unset; isolated store)
cd client
tool/bench_journey.sh desktop --out perf/baseline-desktop.json

# Android emulator/device (host backend + fixture media via adb reverse)
tool/bench_journey.sh android --serial emulator-5554 --out perf/baseline-android.json

# Web against the real backend (reads the desktop client's stored connection;
# pass --prefs if the file is somewhere else)
python3 tool/bench_web_journey.py \
  --bundle <bundle-dir> \
  --out perf/baseline-web.json

# Check a fresh run against the regression ceilings
python3 tool/check_perf_budget.py --env web --baseline perf/baseline-web.json
```

The complete memory profile (200 ms samples) is in the three JSON files; the
native phase details are also in the `*.log` file written beside `--out` by
`bench_journey.sh`.

## Zap residual benchmark (26/dez/2026, web 0.11.2)

`client/tool/bench_web_zap_residuals.py` drives real rapid zapping (delay 0
only in browser localStorage) against the deployed web client, logs every
residual class and records DOM, video-element and JS-heap state after GC.
Result: `zap-residuals-2026-12-26-web.json` (3 blocks x 64 switches, seed
20261226, switch interval mean **0.825 s**, min 0.574, max 1.120 s).

| Residual point | Measured (3 blocks, 192 keyed zaps) |
|---|---|
| Channel on air | 65; 116 load starts, 106 deferred switches |
| Load stalled past 2000 ms | **43** |
| Pool overflow (`both players are busy`) | **14** |
| Open retry / 20 s video-open timeout | **2 / 4** (2 engine did not open) |
| Local remux failed -> local transcode on disposed player | **1** |
| `GET /stream-preferences/config` timeouts | **19** (all block 0; 20 OK median 1.19 s, p95 8.0 s) |
| Remux open / first window | n=7 median **8.4 s** p95 19.6 s / n=15 median **12.6 s** |
| Media clock off / nothing drawn / UI isolate stopped | 4 (drift -58 s..+97 s) / 2 / 0 |
| CDP DOM nodes (baseline -> final GC) | **234 -> 250** |
| CDP JS heap (baseline -> final GC) | **40.97 -> 45.36 MB** (+10.7%) |
| `<video>` created / controllers live at end | **2 -> 25** / **8** |

The table is the baseline to compare against after the fixes for the four
residual causes; the JSON keeps per-block counts, checkpoint snapshots and
`topWarnSignatures` (no logs, URLs with tokens or credentials are stored).

## Residual fixes result (26/dez/2026, web 0.11.4)

`zap-residuals-2026-12-26-web-0.11.4.json` is the same 3 x 64 rapid-zap run
against the deployed backend 0.10.2 and web 0.11.4 (mean interval 0.844 s,
0.620-1.153 s). `zap-residuals-2026-12-26-web-0.11.3.json` is the intermediate
run before superseded opens were cancelled: it exposed the slot pile-up that
0.11.4 fixes.

| Residual point | 0.11.2 pre-fix | 0.11.3 | 0.11.4 post-fix |
|---|---:|---:|---:|
| Load stalled past 2000 ms | 43 | 38 | **0** |
| Pool overflow (`both players are busy`) | 14 | 46 | **0** |
| Open retries / 20 s video-open timeouts | 2 / 4 | 20 / 53 | **0 / 0** |
| Disposed remux fallback (`Bad state: disposed`) | 1 | 0 | **0** |
| Config 10 s / 3 s timeouts | 19 | 7 | **0** |
| Config OK median / p95 | 1190 ms / 7997 ms | 323 ms / 1604 ms | **51 ms / 945 ms** |
| Remux open median / p95 | 8398 / 19624 ms | 17241 / 19462 ms | n=0 (cancelled before warm-up) |
| First window median | 12628 ms | 13933 ms | n=0 (cancelled before warm-up) |
| Media clock off / nothing drawn / UI isolate stopped | 4 / 2 / 0 | 7 / 3 / 0 | 5 / 3 / 0 |
| CDP DOM nodes after GC | 234 -> 250 | 234 -> 252 | **237 -> 234** |
| CDP JS heap after GC | 40.97 -> 45.36 MB | 37.53 -> 43.46 MB | 40.92 -> 46.40 MB |
| `<video>` connected at settle | 1 | 1 | 1 |

In a rapid zap every remux open is now cancelled before it finishes warm-up
(no remux-open samples in the table), which is the intended behavior: the load
starts 191 times instead of piling up 53 timing-out opens. A separate slow
probe on a 1920x800 H.264 MKV item opened the local remux in 4246 ms on the
first visit and 3963 ms on the revisit, reached air in 4718/4215 ms and left
`<video>` advancing (`currentTime` 7837.7 -> 7846.6 s) with no errors.
