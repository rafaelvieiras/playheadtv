# Full-journey client benchmark

Baseline for **2026-12-24** of client 0.11.1 (`client-v0.11.1`): every main
screen and user action from boot to exit, measured in three environments. Each
phase records wall time, frames (build/raster/total), jank (>25 ms), CPU, RSS
and a **memory profile** (samples every 200 ms) in the JSON files here.

## Files

- `baseline-2026-12-24-web.json` - Chrome 151 headless, web bundle 0.11.1
  against the real backend and Jellyfin (same-origin local proxy), real catalog
  and EPG.
- `baseline-2026-12-24-desktop.json` - Linux desktop (headless X display,
  software GL), profile build, Go fixture backend and fixture video (60 s clip,
  2 audio tracks).
- `baseline-2026-12-24-android-emulator.json` - AVD Android 16 (API 36,
  1920x1080, x86_64, 2 CPUs, swiftshader), profile build, same backend/fixture
  as desktop.

Absolute numbers are comparable only in the same environment. Web frames are
`requestAnimationFrame` intervals (not engine `FrameTiming`); desktop uses
software GL on a virtual X display; the emulator uses swiftshader rasterisation.
Web memory is the Chrome process-tree RSS plus CDP JS heap; native memory is
`VmRSS` from `/proc/self/status`. The JSON keeps the full series
(`memory_mb.samples`, `browser_rss_samples`, `js_heap_samples`) as well as the
peaks.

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

| Phase | wall ms | frames | jank | rAF p95 | rAF max | Chrome task ms | script ms | JS heap peak MB | RSS peak MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `boot_to_mosaic` | 6057 | 144 | 13 | 66.6 | 1433.4 | 5315.68 | 4973.54 | 118.7 | 1534.1 |
| `cold_sync` | 533 | 23 | 1 | 16.7 | 83.4 | 225.19 | 195.42 | 127.1 | 1528.8 |
| `mosaic_navigate` | 813 | 45 | 2 | 16.8 | 50 | 326.2 | 287.38 | 132.8 | 1555.8 |
| `mosaic_open_channel` | 601 | 25 | 4 | 66.7 | 83.4 | 401.88 | 367.68 | 148.2 | 1596.8 |
| `player_to_mosaic` | 671 | 35 | 4 | 33.3 | 50 | 480.91 | 429.35 | 164.9 | 1615.8 |
| `settings_open` | 286 | 12 | 3 | 66.6 | 66.6 | 171.19 | 152.38 | 140.4 | 1651.9 |
| `settings_scroll` | 499 | 24 | 3 | 33.3 | 33.4 | 431.88 | 402.56 | 146.6 | 1657.3 |
| `setup_open` | 187 | 4 | 2 | 83.3 | 83.3 | 182.14 | 166.06 | 149.7 | 1661.2 |
| `setup_back` | 475 | 20 | 2 | 33.3 | 50 | 390.67 | 355.44 | 167.4 | 1664.4 |
| `server_url_open` | 147 | 5 | 2 | 66.6 | 66.6 | 144.26 | 134.46 | 135.6 | 1656.1 |
| `server_url_back` | 320 | 13 | 4 | 33.4 | 50 | 273.44 | 257.27 | 143.2 | 1663.6 |
| `controls_mapping_open` | 151 | 4 | 2 | 66.7 | 66.7 | 146.22 | 136.76 | 137.41 | 1664.6 |
| `controls_mapping_navigate` | 641 | 34 | 3 | 33.4 | 33.4 | 615.52 | 551.01 | 163.7 | 1689.4 |
| `controls_mapping_back` | 349 | 20 | 1 | 16.8 | 33.4 | 304.87 | 278.12 | 158.7 | 1689.2 |
| `offline_cache_open` | 127 | 7 | 0 | 16.7 | 16.7 | 113.65 | 104.09 | 143.76 | 1683.4 |
| `offline_cache_toggle` | 385 | 22 | 1 | 16.7 | 33.3 | 347.12 | 318.6 | 163.6 | 1687.8 |
| `offline_cache_back` | 352 | 20 | 1 | 16.8 | 50.1 | 295.37 | 270.34 | 144.4 | 1690.9 |
| `plugins_open` | 510 | 30 | 1 | 16.8 | 33.3 | 349.91 | 318.98 | 155.6 | 1698.2 |
| `plugins_back` | 352 | 21 | 0 | 16.7 | 16.8 | 299.85 | 270.15 | 163.4 | 1700.2 |
| `diagnostics_open` | 11 | 0 | 0 | 0.0 | 0 | 5.52 | 3.54 | 137.4 | 1702.0 |
| `diagnostics_action` | 192 | 6 | 4 | 50 | 50 | 190.41 | 172.53 | 172.4 | 1705.6 |
| `diagnostics_close_dialog` | 66 | 2 | 0 | 16.7 | 16.7 | 65.67 | 60.99 | 146.7 | 1716.7 |
| `diagnostics_back` | 643 | 36 | 0 | 16.7 | 16.8 | 533.31 | 486.56 | 175.4 | 1708.4 |
| `settings_close` | 292 | 14 | 4 | 33.3 | 33.3 | 299.82 | 284.19 | 155.7 | 1705.7 |
| `live_boot_to_player` | 1841 | 60 | 14 | 116.7 | 233.3 | 1696.44 | 1421.41 | 180.1 | 1920.8 |
| `osd_open` | 514 | 11 | 5 | 183.4 | 183.4 | 454.9 | 425.6 | 50.4 | 1833.7 |
| `osd_focus_navigate` | 776 | 24 | 9 | 66.6 | 66.7 | 596.83 | 560.4 | 56.5 | 1837.1 |
| `epg_open` | 1779 | 56 | 25 | 66.6 | 150.1 | 1433.41 | 1391.47 | 83.9 | 1869.5 |
| `epg_navigate` | 1742 | 78 | 26 | 33.4 | 50 | 1415.43 | 1313.58 | 90.3 | 1934.8 |
| `epg_details` | 1010 | 60 | 1 | 16.8 | 33.3 | 96.06 | 86.79 | 60.3 | 1859.5 |
| `epg_close` | 406 | 24 | 0 | 16.8 | 16.8 | 30.23 | 25.91 | 61 | 1824.4 |
| `dimmer_toggle` | 956 | 35 | 10 | 50.1 | 66.7 | 567.27 | 548.44 | 65.9 | 1825.7 |
| `dimmer_dialog` | 1035 | 38 | 13 | 66.6 | 83.3 | 700.68 | 672.93 | 73.7 | 1831.7 |
| `debug_overlay` | 811 | 48 | 1 | 16.8 | 33.3 | 96.93 | 88.16 | 76.7 | 1828.4 |
| `channel_change` | 3434 | 205 | 1 | 16.8 | 33.3 | 152.45 | 127.48 | 81 | 1823.6 |
| `channel_digit_jump` | 2084 | 123 | 2 | 16.7 | 33.4 | 370.38 | 234.5 | 82 | 1822.3 |
| `live_back_to_mosaic` | 831 | 26 | 12 | 50 | 216.7 | 749.74 | 688.93 | 57.3 | 1721.5 |

Summary: boot to mosaic 6.06 s (`boot_to_mosaic`, worst frame 1433 ms); `cold_sync`
533 ms in this run (earlier cold runs against the same backend reached 8 s and
~33 s for the first guide refresh/store). `live_boot_to_player` reached the
chosen channel on air in 1.84 s. The heaviest phases in the browser are the
guide: `epg_open` 1.78 s / 56 frames / 25 jank / p95 66.6 ms and `epg_navigate`
1.74 s / 78 frames / 26 jank / script 1.31 s; `osd_open` 514 ms with p95
183.4 ms; dimmer phases 50-83 ms p95. JS heap ends between ~44 and 148 MB; the
Chrome process tree peaks at ~1.93 GB RSS over the lifecycle (player + cache +
artwork).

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
saved per phase.

## Android emulator (swiftshader, profile build)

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
harness from `/proc/self/stat`. The harness now also falls back to
`/proc/self/status` for `rss_mb` on future runs.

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
```

The complete memory profile (200 ms samples) is in the three JSON files; the
native phase details are also in the `*.log` file written beside `--out` by
`bench_journey.sh`.
