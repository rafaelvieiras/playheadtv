# Client performance

Numbers, not impressions. The client has a built-in frame tracer for the stretches
that hurt when they are slow: opening the guide, surfing it, the OSD, a channel
change, the mosaic, the settings screen, and the app's own start.

The tracer is `client/lib/services/perf_trace.dart`. It is **off unless the build
turns it on**, and every call is a no-op when it is off:

```bash
flutter build apk --profile \
    --dart-define=PLAYHEADTV_PERF_TRACE=true \
    --dart-define-from-file=<your connection defines>
```

A window is a named stretch of time. While one is open the tracer keeps every
frame the engine reports; when it closes it summarizes them into one JSON line in
`perf_trace.jsonl` in the app's support directory:

```bash
adb shell run-as io.github.rafaelvieiras.playheadtv.client cat files/perf_trace.jsonl
```

## Running the baseline

`client/tool/perf_baseline.sh` drives the app with the same keys a remote sends and
prints the table:

```bash
client/tool/perf_baseline.sh                    # the only device attached
client/tool/perf_baseline.sh --serial emulator-5554
```

It covers: boot, OSD, opening the guide, six rows of guide navigation, the details
panel, a channel change, the mosaic and the settings screen. Each one is one window;
`boot` is reported as two marks (`first_frame`, `channel_on_air`) instead of frames.

## How to read it

- **`build p95`** is the Flutter side: layout and paint of that window. Comparable
  across machines, and the number a UI change moves.
- **`raster p95`** is the GPU. On an emulator it is swiftshader (software) and says
  nothing about a real device; on a television box it is the number that decides
  whether a screen feels smooth.
- **`jank`** counts frames over 1.5× the 60 Hz budget (the DevTools criterion).
- **`total max`** is the worst frame of the window: the hitch a viewer notices.

Compare baselines of the **same machine and the same build type**. A number from
the emulator and a number from the television are two different rulers.

## Baseline: Android TV emulator, 2026-12-04

`lab-tv` AVD, Android 16 (API 36), 1920×1080, swiftshader, profile build of
`client-v0.9.4` + the windows below, one channel from the production backend.

| window | wall | frames | jank | build p95 | raster p95 | total max |
| --- | --- | --- | --- | --- | --- | --- |
| boot | — | — | — | — | — | first frame **676 ms**, channel on air **968 ms** |
| `osd_open` | 400 ms | 9 | 8 | 3.6 ms | 451 ms | 480 ms |
| `epg_open` | 37 ms | 8 | 8 | 37.7 ms | 138 ms | 177 ms |
| `epg_navigate` (6 rows) | 3.0 s | 85 | 85 | 8.1 ms | 45 ms | 92 ms |
| `mosaic_open` | 600 ms | 24 | 22 | 0.6 ms | 36 ms | 153 ms |

Warnings about this table, so nobody quotes it as a device measurement:

- **swiftshader**: the raster column is software rendering. `osd_open` at 451 ms is
  the emulator's GPU, not the app's.
- **`build p95` is where the app lives**: 37.7 ms for `epg_open` is over the 16.7 ms
  budget, and 85 jank frames out of 85 in `epg_navigate` is the guide's row work.
- The backend and the network are real; the channel is a real 1080p stream.

## What the baseline already points at

- `epg_open` and `epg_navigate` are the two windows that are over budget **on the
  build side**, which is the part a code change can fix. The guide's rows are where
  a music channel (many short programs per row) freezes for about a second when the
  focus crosses rows on a television.
- The app's own start is ~1 s to a channel on air on this machine; the freeze the
  viewer reports a few seconds later is **not** in boot — it is the guide refresh
  that arrives at ~4 s (`[sync] guide refreshed` in the log), whose merge into the
  offline cache runs on the main isolate.

## On a real television

Same script, same build:

```bash
client/tool/perf_baseline.sh --serial <tv>
```

The television is the ruler for the absolute numbers (raster especially). Run it
when the box is free, and keep the output next to the table above.
