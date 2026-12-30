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

## Second round, emulator, 2026-12-05

Same emulator, same build, after the harness learned to reach Settings and to hold
Select. Warm: the app had already loaded the guide once.

| window | wall | frames | jank | build p95 | raster p95 | total max |
| --- | --- | --- | --- | --- | --- | --- |
| boot | — | — | — | — | — | first frame **666 ms**, channel on air **1229 ms** |
| `osd_open` | 405 ms | 15 | 14 | 1.6 ms | 38 ms | 370 ms |
| `epg_open` | 40 ms | 5 | 4 | 40 ms | 139 ms | 210 ms |
| `epg_navigate` | 3.1 s | 79 | 78 | 6.7 ms | 53 ms | 97 ms |
| `channel_change` | 688 ms | 10 | 8 | 5.0 ms | 66 ms | 140 ms |
| `mosaic_open` | 601 ms | 25 | 24 | 0.6 ms | 39 ms | 191 ms |
| `settings_open` | 866 ms | 3 | 2 | 24 ms | 54 ms | 83 ms |

The number that matters here is `epg_open`: **40 ms warm against 626 ms cold** on
the same emulator, from the first run of that day. Opening the guide was measured
cold the first time (the offline cache still being filled) and warm the second, so
the half second belongs to loading the guide, not to drawing it. That is the same
place item 7 points at, and the reason the fix there is to take the merge out of
the drawing isolate.

`epg_details` is still missing from both rounds: the panel expands only after
500 ms of a held Select, and none of the three injectors available from the host
holds a key on this ATV image. The script names the injector it used, so the gap is
visible in its output instead of looking like a slow screen.

## After the decoded-entry cache, television, 2026-12-05

Measuring the load itself changed the diagnosis. Three phases, three spans, on the
same box:

| phase | before | after |
| --- | --- | --- |
| `epg_read` (SQLite + JSON per entry) | **264 ms** | **33 ms** |
| `epg_cells` (`buildGuideCells`) | 16 ms | 18 ms |
| `epg_first_layout` (widgets to first frame) | 276 ms | 175-244 ms — **within noise, no claim** |
| `epg_open`, the whole window | **560 ms** | **275 ms**, then **229 ms** on a second open |

`epg_read` was a SQLite query **plus a `jsonDecode` per row**, 1373 of them, paid
again on every open. The cache now decodes a channel once and filters the list in
memory, dropping it on every write path.

Repeat runs of one build put the noise on this box at ±20-40 ms for both numbers,
so a 30 ms difference between builds is not a result. Only the `epg_read` change is
larger than the noise, and it is the only one claimed here.

Two things the numbers also say:

- **The first open is already fast (33 ms).** The memo is warm before the guide
  asks — the channel banner and the OSD read the same entries during boot — so the
  saving lands on the first open, not on the second. Not measured separately; it
  is the likely explanation for 33 instead of a slow first read.
- **The layout is now the majority of the window**: 175-219 ms of the 229-275 ms.
  Building the cells costs 18 ms, so the money is in constructing their widgets,
  not in deciding which exist.

## After the cell filter, television, 2026-12-05

The same box, the same round, with `_buildChannelRow` limited to the cells of the
span (a music row went from 90 cells to 72 at open). This table exists because the
change did **not** do what it was supposed to, and a negative result measured is
worth more than a guess repeated.

| window | before | after |
| --- | --- | --- |
| boot, channel on air | 7778 ms | 7659 ms |
| `osd_open` | 19 frames, 5 jank, build 9.3 ms | 23 frames, 4 jank, build 9.8 ms |
| `epg_open` | **1 frame, build 512 ms**, max 574 ms | **3 frames, build 472 ms**, max 532 ms |
| `epg_navigate` (six crossings) | 35-44 frames, 30-44 jank, build 8-13 ms | 27-41 frames, 26-41 jank, build **9-58 ms** |
| `channel_change` | 20 frames, 3 jank, build 18.6 ms | 47 frames, 31 jank, build 21 ms |
| `mosaic_open` | 39 frames, 12 jank, build 10.5 ms | 46 frames, **4 jank**, build 5.1 ms |

What this says:

- **Crossing a row did not get cheaper.** Every frame of the six crossings still
  janks, and two of them got *worse* on the build side (58 ms and 44 ms), which is
  what a full row rebuild looks like — the range the rows were built for can be
  left by a single row crossing, and then the whole row is built again.
- **`epg_open` barely moved**: 512 ms to 472 ms. A 20% cut in cells bought 8% of
  the frame. So the half-second is not the number of cells; something else in the
  load is paying it.
- The two windows that did improve are not the ones under investigation
  (`mosaic_open` and `osd_open`), so they are noise as far as this change goes.

The next measurement has to come from inside the load, not from outside it: count
the cells built, and time `cache.entries`, `buildGuideCells` and the first layout
separately. Guessing at the frame from the outside has now cost two rounds.

## Baseline: the television, 2026-12-05

Xiaomi Mi Box 3 (`MIBOX3`), Android 9, **armeabi-v7a** (the box is 32-bit), profile
build of the same commit, one channel from the production backend. This is the
ruler for the absolute numbers.

| window | wall | frames | jank | build p95 | raster p95 | total max |
| --- | --- | --- | --- | --- | --- | --- |
| boot | — | — | — | — | — | first frame **2075 ms**, channel on air **7778 ms** |
| `osd_open` | 402 ms | 19 | 5 | 9.3 ms | 51 ms | 133 ms |
| `epg_open` | 626 ms | **1** | 1 | **512.5 ms** | 60 ms | **574 ms** |
| `epg_navigate`, first row crossing | 1.5 s | 41 | 41 | 9.1 ms | 46 ms | 130 ms |
| `epg_navigate`, second | 1.5 s | 41 | 41 | 11.1 ms | 41 ms | 104 ms |
| `epg_navigate`, third | 1.5 s | 38 | 38 | 13.1 ms | 49 ms | 109 ms |
| `epg_navigate`, fourth | 1.5 s | 37 | 30 | 12.0 ms | 64 ms | 142 ms |
| `channel_change` | 401 ms | 20 | 3 | 18.6 ms | 23 ms | 96 ms |
| `mosaic_open` | 602 ms | 39 | 12 | 10.5 ms | 25 ms | 53 ms |

What these numbers say, and this is why the boxes were worth measuring:

- **Opening the guide is one 512 ms frame.** Not slow frames: a single frame that
  builds for half a second, which is the "travada" the viewer reports. The build
  side is the app; the GPU is not the problem (60 ms of raster).
- **Navigating the guide janks in every frame**, and each row crossing costs one
  frame of 100-140 ms. `_buildChannelRow` rebuilds every cell of the row on every
  focus change, and a music channel's row holds hundreds of them.
- **A channel change costs a frame of ~96 ms**, on a build p95 of 18.6 ms: over
  budget, but not the whole story of the second the picture takes to come back.
- **`channel_on_air` is 7.8 s** on this box (0.97 s on the emulator's desktop-class
  CPU). Boot is the largest single number here and the least instrumented.
- The raster column is real GPU here, so it can be trusted — and it says the
  compositor is not the bottleneck: the app's own frames are.

The emulator's numbers stay useful for one thing: a fast, scriptable ruler for
regressions in CI, where the absolute values mean nothing but the deltas do.

## After painting the guide rows, television, 2026-12-06

The guide used to build a widget tree per program: a positioned box, a gesture
detector, a focus selector, a decorated container and a stack holding the progress
bar and the title. It draws its rows now — one painted layer per row, still
translated by the scroll, with titles kept in a paragraph cache. Three rounds of the
same build, back to back, because a box is noisy by 20-40 ms between runs:

| window | before (widget per cell) | after (painted rows) |
| --- | --- | --- |
| `epg_first_layout` | 244 · 218 · 206 ms | **133 · 141 · 129 ms** |
| `epg_open` | 298 · 273 · 256 ms | **182 · 192 · 182 ms** |
| `epg_read` | 33 ms | 29-31 ms |
| `epg_cells` | 18 ms | 17-19 ms |
| `epg_navigate` | 42-52 frames, jank 42-52 | 42-50 frames, jank 42-50 |
| `epg_navigate` build p95 | 9-58 ms | 8-22 ms |
| `epg_navigate` raster p95 | 40-54 ms | 39-58 ms |

`epg_first_layout` lost about 40% and landed on 129-133 ms, which is the floor the
plain-colour experiment had already measured: drawing a cell's contents now costs
what drawing nothing cost. `epg_open` lost about 30%.

What did not move is the scroll. `build` is cheap there (8-22 ms) and `raster` is
not (39-58 ms), so the next thing to fix in `epg_navigate` is rasterisation, not the
widget tree — the opposite of what the cell filter and this rewrite could reach.

Two things to keep from this round:

- **A cell can be a few pixels wide.** A three-minute program on a music channel got
  a title width below zero, and a negative `maxWidth` is not a narrow paragraph: the
  whole title was laid out at its natural width and painted across the neighbouring
  cells, two lines deep. On the box that looked like cells climbing over each other
  and cost a 397 ms frame. Nothing under 8 px gets a title now, and
  `test/epg_music_cells_golden_test.dart` holds a picture of that row.
- **A measurement script that presses keys must prove where the keys go.** One round
  loop reported three identical results to the millisecond: the box had gone offline,
  every keystroke went to the launcher, and the loop reprinted the trace of an
  earlier build. `tool/perf_baseline.sh` now checks the focused window before every
  keystroke and names the step that found the app missing; `tool/perf_rounds.sh`
  refuses a trace that is not newer than the round and has no `epg_open` in it.

## Reproducing on a television

```bash
client/tool/perf_baseline.sh --serial <tv>
```

Two things to know about a box:

- **The ABI may be 32-bit.** `adb shell getprop ro.product.cpu.abilist` decides it:
  build with `--target-platform android-arm` for an `armeabi-v7a` box, `android-arm64`
  otherwise. A 64-bit build installs and then dies on the missing `arm64-v8a` libs.
- **The connection definitions.** The profile build carries them through
  `--dart-define-from-file` (they outrank whatever the device stored), so the box
  does not have to be re-paired after the install.

## Cold start on the box, 2026-12-06

Measured on the television (Mi Box 3, Android 9), profile build, three cold starts per
configuration, reading `[boot] phases` and `[boot] isolate gaps` from the app's own log.
`PerfTrace` windows answer "how long did a screen take"; `BootTrace` answers "where did the
startup go", and the isolate heartbeat answers the question neither of them can: whether the
isolate that draws was free while a step was in flight.

| step | before | after |
|---|---|---|
| first frame | 1851-2052 ms | **740-1099 ms** |
| cached guide decoded to answer "can this device play it" | ~70k entries, 1447-1464 ms frozen | 7 ms |
| `warm_start` after the runtime opened | ~3000 ms | 68-425 ms |
| channel on air | 6503-8345 ms | 4184-4748 ms |

Three lessons, in the order they were learned:

1. **A mark says when a phase ended, never that the isolate was free.** Two marks 1.4 s
   apart looked like the step between them was slow; it was another task of the same
   isolate holding the queue. Only the heartbeat told them apart.
2. **Ask the small question.** Deciding whether a channel can play needs the next six
   hours, not the whole cached window.
3. **Record the answer where the data is already decoded.** The cache has every entry
   decoded while it writes a snapshot, so the per-channel requirements cost nothing to
   produce there and a handful of rows to read at startup.

What is left is the video engine and the network: opening a stream costs 2.6 s on this
device, of which ~0.6 s is Dart, and the decoder capability check a further 0.3 s.

## Moving the guide along the time axis, 2026-12-06

`epg_navigate` was 38-60 ms of raster p95 per frame on the box, with every one of the
~45 frames of a 1.5 s window missing the budget. The ladder, each step measured on the
device with the same six key presses:

| what was drawn | layers | raster p95 |
|---|---|---|
| the grid as it is (titles, borders, progress, dim) | one per row | 38-60 ms |
| plain fills only | one per row | 30-51 ms |
| plain fills only | one | 26-43 ms |

So the contents are about 8 ms, the layers about 5 ms, and **the other 30 ms are the grid
being replayed at all** — few hundred draw ops of a display list, every frame. Three
things follow from that, and only the last one is worth shipping:

1. **Rebuilding every row per key press was a real defect** even though it was not the
   cost: a key press that changes one row's focus handed a fresh cell list to all of
   them, and a row repaints when its list changes. The lists are kept per row now, and a
   test counts the rebuilds (it fails with the old code: two rows rebuilt per press in a
   two-channel fixture).
2. **Capturing the grid and gliding the picture does not work on this device.** The
   capture is `RenderRepaintBoundary.toImage`, and it cost 150-250 ms per capture: the
   pan got *worse* — frames per window fell from 43-50 to 26-37 and the worst frame went
   from ~145 ms to 230-300 ms. A texture is only worth it when producing it is cheaper
   than the frames it saves, and here it is not.
3. **The honest lever is not animating.** Painting the grid once, in its final place,
   costs one 40 ms frame instead of fifteen. It is a setting (Settings > Animations,
   master and per animation) because it is a preference, not a fix: the glide is what
   makes the guide feel slow on this box, and a viewer can have the picture at once.

The jump was measured too, with every animation off (`--dart-define=PLAYHEADTV_NO_ANIMATIONS`):
`epg_navigate` kept the same 41-48 frames per window and the same 36-73 ms of raster p95. That
result is worth as much as the others: **the window is not filled by the pan.** A press costs one
frame of 40-70 ms and the rest of the frames belong to something else that is running while the
guide is open — the channel keeps playing behind it, and every video frame recomposites the screen.
Until that is separated with a probe that pauses the video, no further work on the row painting can
be justified by these numbers.

### Where that leaves the guide's frames

A test counts row paints (`test/epg_idle_repaint_test.dart`): **120 idle frames repaint the
rows zero times**. The guide paints only when its own state changes, which is the Dart side,
and Dart is the same on a desktop and on the box.

So the 40-70 ms a frame the box spends while the guide is open is not the guide being painted.
It is the screen being composited — the channel keeps playing behind the guide and every video
frame recomposites — which is a property of that device's GPU path, not of the row widgets.
Two consequences worth keeping:

- **Do not measure milliseconds on the desktop and carry them over.** Structure (what rebuilds,
  what repaints, what is redundant) transfers; a frame cost does not, and a GPU-bound problem
  that disappears on a desktop GPU is untouched on a television box.
- The next question about the guide's frame rate has to be asked with the video stopped, and
  the answer will be about compositing, not about cells.

### The clamp a row painter must not lose

The widget version of a cell clamped its start once and used that for both the position
and the width. The row painter clamped it only inside the position expression, so a
program that began before the window opened was drawn from the left edge with its whole
duration — a two-hour film covered three cells, its title spilled over its neighbour and
the rest of the row was painted underneath. Every channel whose first program had already
started showed it, which reads as "the guide is broken".

Two things catch it now, and both are cheap:

- `test/epg_cells_do_not_overlap_test.dart` asserts the invariant over a film channel and a
  short-program channel: no cell may reach into the next one. It fails on the old code with
  the numbers in the message (the second film starts at 436 while the first ends at 1246).
- The guide's golden was 1.5% away from the one painted before the row painter existed with
  the clamp back, against 6.7% without it. **A golden is a parity check against the previous
  renderer, not only against the previous commit**: when a rewrite lands, the distance to
  the pre-rewrite golden is the number worth watching.

### Pausing the video under the guide changes nothing (desktop)

`PLAYHEADTV_PROBE_PAUSE_VIDEO` pauses the stream when the guide opens and resumes it on close.
The point was to ask whether the frames behind the guide are expensive because the video is being
composited underneath. They are not:

| video | frames per 10 presses | avg | p95 | max |
|---|---|---|---|---|
| paused | 86 and 66 (two runs, same build) | 6.2 / 7.2 ms | 9.0 / 16.6 ms | 17.5 / 19.3 ms |
| playing | 95 | 7.1 ms | 10.2 ms | 20.7 ms |

Two runs of the same build already spread 66 to 86 frames, so the difference against 95 is inside the
noise, and the per-frame cost does not move at all. On the desktop the window is the **length of the
animation** — about nine frames per key at 6-7 ms each — and not the composition.

The probe stays because it answers this question in one run instead of one argument. It is also the
cheapest way to prove a measurement is honest: the screenshots taken 1.5 s apart while the guide is
open differ by 0 pixels with the probe and by 15 thousand without it.

### The clock tick used to repaint the whole guide

The guide's clock ticks every ten seconds and moves the progress inside the cell of the program
on air. It was handed to every row painter as `repaint:`, so each tick repainted all visible
rows — measured as **8 paints across 12 idle seconds with 8 rows on screen**, and a whole guide
costs a television box 30-40 ms of raster.

The progress is `GuideProgressPainter` now: a layer of its own, inside a `RepaintBoundary` (a
repaint walks up to the nearest one, and the row's boundary wraps both painters). Ticks repaint
that layer and nothing else — **0 row paints across the same 12 seconds**. The wash over a
program that already aired is the other thing the clock moves, and it moves only when the clock
crosses a start or an end, which bumps a generation the row painter compares.

On the box, with the stream paused so only our frames exist (`epg_tick` window, six ticks each):

| build | frames per tick | raster avg | raster max |
|---|---|---|---|
| rows listening to the clock | 3-4 | 25.0-27.6 ms | 25.6-31.7 ms |
| progress layer only | 2 | 25.1-28.9 ms | 25.4-30.1 ms |

The change removes **a frame per tick, not milliseconds**. A frame on this box costs 25-31 ms
whether it paints eight rows or one thin bar, which says the cost is recompositing the scene —
the video surface plus the guide's nine layers — and not the drawing. That is the number to
remember for every future guide change: **on the box the lever is frames, not paint**.

Two lessons came out of it:

- The idle test that already existed pumped two seconds against a frozen clock, and a
  `ValueNotifier` does not notify an equal value: it could never have seen a tick. **A test
  about time has to let time pass.**
- Measuring first was what separated this from the previous dead ends: the rows were not being
  painted during the animation (0 paints in 120 frames), but they *were* being painted on every
  tick, and nothing in `epg_navigate` would ever show it.

## What a window's frame count means, 2026-12-06

Three numbers had been read as "the cost of a key press" for weeks and meant something else:

- `epg_navigate` is a **burst** window: it stays open until 1.5 s pass with no further
  event, plus a 0.4 s tail. A window that counts frames over 1.9 s of app life counts the
  app's own 1 s timer as well, so "4-7 frames per press" was mostly idle frames.
- A horizontal press in the guide **does not repaint the rows**. The glide translates a
  layer that is already painted; the rows are painted again only when the scroll leaves the
  range they were built for, and then all eight of them are painted inside a *single*
  frame (`test/epg_idle_repaint_test.dart`, mutation proven: putting the glide controller
  on the row painter makes a press paint the rows on 9 frames).
- So the frames per press that are actually ours: **at most one**.

And the floor underneath it, measured on the box with the raster of every frame in the line
(`PLAYHEADTV_TRACE_FRAMES`): idle frames 25-28 ms, a tick 25-27 ms, a press 25-35 ms, the
opening frame 32-59 ms. A frame costs ~25 ms whether it paints eight rows, one thin bar or
nothing that changed. On this box the cost is presenting a frame, not drawing one, so the
only lever left in the guide is *fewer events*, and there are none to remove: one press, one
frame.

### Reading the trace on the box

`PLAYHEADTV_TRACE_CONSOLE` mirrors every finished window to the platform console, which is the
only way to read a trace on the box: the app's support directory is private, `run-as` needs a
debuggable build (which measures the wrong thing), and `dart:developer` does not reach logcat in
a profile build. `adb logcat -d | grep '"window"'` is the whole read side.

Two things cost a measurement cycle here and are worth knowing: `adb` drops the box silently
between builds, so every step reconnects and fails loudly instead of measuring whatever is on
screen; and with the stream playing, every frame is janky (15-20 frames per 250 ms at 33 ms of
raster each), so the tick is invisible until the stream is paused.

## Opening the guide: where the half second went, 2026-12-07

The number carried for weeks was "`epg_open` build 472-512 ms". Splitting it on the box with
the phases the trace already had (`epg_read`, `epg_cells`, `epg_first_layout`,
`epg_frame_parts`) gave a different picture:

| Phase | Box |
|---|---|
| `epg_read` — cache rows for 50 channels | 29-30 ms (1456 entries) |
| `epg_cells` — cells from those rows | 20 ms (733 cells), **paid twice** |
| `epg_first_layout` — state change to the drawn frame | 111-126 ms |
| of which `rows_ms` | 2 ms |
| of which `cells_ms` | 19-20 ms |
| of which `header_ms` | 0 ms |
| of which `panel_ms` | 0 ms |
| `epg_open` wall | 165-178 ms |

Two things fell out of it. The opening built every channel's cells twice: once to find the
column of the program on air, and again inside `setState` to fill the rows. The list the first
pass produced was identical, so the second pass was 20 ms of work thrown away at the moment the
guide had to be fast. It is built once now (`_buildCells`).

The other thing is where the half second actually is: **not in the cells**. Every phase the
guide times itself — rows, cells, header, and the details panel that builds the title, the
synopsis, the chips and the progress bar — adds up to 21-22 ms of a 111-126 ms frame. Those
stopwatches wrap the functions that *produce* widgets, and producing a widget is cheap; the
frame pays for the elements that then build from them (a dozen images and every piece of text
on screen), which happens after those functions return.

Three suspects were measured and cleared: the video shrinking into the guide's panel (`previewRect`
removed: 133 ms, no better than 126), the panel's own build function (`panel_ms`: 0), and the art
cache's disk answers — a build of the dozen images on screen called `cached()` for each of them,
which was a sha256 of the URL, an `existsSync` and a `lastModifiedSync` per image per frame;
memoizing those answers changed the frame from 111 to 114 ms, so the disk traffic was never the
cost and the memo was reverted rather than kept as an unmeasured improvement.

That leaves the frame itself: 111-126 ms spent building the elements of a screen's worth of
widgets (a dozen images, every label and the synopsis) plus tearing down the OSD that Select
came from. It is one composite frame, not a phase the guide owns — which is also why the wall
clock for the whole opening sits at 165-178 ms and no longer at the 0.5 s that used to be quoted.

## Why the box feels slower with use: CPU, not memory (2026-12-07)

The report was "Mr Bean for a long time, then the guide, a channel change, Home, reopening the app,
the mosaic, another channel, the mosaic again — each round trip slower than the last". An eight
minute soak with the trace on (six Home round trips, six mosaic round trips), plus the video
surface's own frame history (`dumpsys SurfaceFlinger --latency`) as a witness outside the app:

- **Memory does not leak per cycle.** Total PSS returned to the playing level after every channel
  (72-96 MB), and Views, Activities and app contexts stayed at 6/1/4 for the whole session. What
  stays is retention with a cap, not a leak: `ScheduleCache._decoded` (the guide of each channel
  read), Flutter's `imageCache` (100 MB / 1000 images, never shrinks on its own) and
  `GuideRowPainter._titles` (600). The mosaic is the heaviest by design (101 → 131 MB on the second
  visit) because every tile's art lands in `imageCache`.
- **The client's own path does not degrade.** `tune_prepare` 5-22 ms, `tune_open` 750-1200 ms,
  `tune_boost` 0-44 ms, `tune_play` 12-70 ms, flat across six cycles; `mosaic_open` 601-635 ms.
- **The box is CPU-bound.** In a release build, one channel held the app at **132-148% CPU** with the
  hardware decoder at 14%, the guide at **200-350%**, the mosaic at 148-200% — on four cores. There
  is no headroom left for anything else, which is what "slower every time" feels like: the cost of
  one more widget lands straight on the latency the viewer sees.
- **First picture after reopening the app: ~5.2 s** by the compositor's clock, of which ~1.0 s is
  the client (prepare, open, play) and the rest is ExoPlayer opening the stream. Through the mosaic
  it is ~1.3 s.

Two levers came out of it. The first is that a texture-backed video costs Flutter a copy and a
rasterization of every 1080p frame: composing it as a platform view instead
(`--dart-define=PLAYHEADTV_VIDEO_PLATFORM_VIEW=true`, `VideoViewType.platformView`) measured
100-123% CPU on the same channel, and the OSD, the clock and the guide all draw correctly above the
surface. It is not the default because Flutter cannot apply opacity to a platform view, and the
channel crossfade is an `Opacity` ramp over two videos: switching the box to surfaces means cutting
instead of fading on television, which is a product decision and not a build flag. The second is the
5 s startup, where the app pays a full open because Home disposes the player.

Two things were tried and measured against that, and only one of them earned its place:

- **The platform surface does not work under the current video layout.** The CPU number is real
  (100-123% against 132-148%), but the picture is laid out with a `FittedBox` that keeps the
  programme's aspect ratio, and a platform view inside it lands as a strip a few pixels tall at the
  top of the screen — a black screen with a sliver of colour, seen on the box twice, with and
  without the cut. It stays behind `PLAYHEADTV_VIDEO_PLATFORM_VIEW` (which no released build sets)
  until the video is laid out without scaling a platform view.
- **Keeping the player through a Home round trip did not pay.** A 30 s grace window with the player
  muted was implemented and measured: coming back inside the window still showed the app's blurred
  "opening" backdrop rather than a live picture, and the plain reopen it was meant to avoid is
  ~1 s — `tune_open` measured 750-1200 ms on every channel change of the soak. The 5.2 s figure is
  the first picture of a *cold start*, which no window can save because the process is gone. The
  window was reverted and only the part with a real effect stayed: what was open (the guide, the
  OSD, the banner) is closed when the app is hidden, so coming back lands on the channel.

The cut itself is a setting (`Settings → Cut instead of fade`), **off by default**, and it was
verified on the box: 400 ms after a channel key the new programme already fills the screen, with no
blend between the two pictures.

### Where the missing core is: the art cache scans itself on every download (2026-12-08)

The per-thread numbers below came from `/proc/<pid>/task/*/stat` deltas, which is the only method that
held up here: `dumpsys cpuinfo` and `top -n 1` both report an *average since the process started*, so
they were still showing a process that had already died (`+0%` for the live one) and inflated the
steady state to 132-350%. `/proc/stat` calibrates them: 4 cores over 13.6 s is 5202 jiffies, so
`USER_HZ` is 100 and the deltas are trustworthy.

| screen | app total | main (`Dart` UI) | `DartWorker` ×2 | decode | `1.raster` |
|---|---|---|---|---|---|
| channel | 147% | 100% | 23 + 22% | ~25% | 2% |
| guide open | 197% | 101% | 27 + 13% | ~30% | 10% |
| mosaic | 197% | 97% | 25 + 16% | ~25% | 18% |
| Settings, no video | 136% | 94% | 22 + 20% | 0 | 0 |

The full core on the UI thread survives with no video, no guide and a static list on screen, so it is
not composition and not the decoder. The Dart CPU profile of a profile build (VM service
`getCpuSamples`) names it: `FileArtCache.evict` is 36% of the isolate, from `stat()` on every file of the
cache directory, plus `DateTime` formatting.

The mechanism is a boundary condition. `cache/art` holds ~1650 files whose sizes sum to just under the
96 MB cap (`du` says 105 MB because it rounds each file up to a block). Every download raises
`_approxBytes` past the cap, so `evict()` lists the directory and stats every file, then finds
`total <= maxBytes` and deletes nothing — and the next download does it again. Art prefetch keeps
asking for images, so the app stats ~1650 files per image, forever, on the UI isolate.

The fix keeps the index (name, bytes, last use) in memory, built once from the folder in its own
isolate and updated on write and delete, so neither a lookup nor an eviction walks the directory. A
lookup no longer stats or touches the file either: the last use is memory, and the file's modification
time is written at most every five minutes per image, only so a restart knows what was in use.

Measured on the box, same method, same states:

| screen | app total before | after | main thread before | after |
|---|---|---|---|---|
| channel | 147% | **69%** | 100% | **16%** |
| guide open | 197% | 168% | 101% | 16% |
| mosaic | 197% | 153% | 97% | 57% |
| Settings, no video | 136% | **32%** | 94% | under 3% |

The art folder went from growing without end (1652 to 1664 files in 40 s, 103 MB and climbing) to flat
(1660 to 1665 files, unchanged over 90 s). With the UI isolate released, the next cost is named: with
the guide open the **raster** thread is at 109%, i.e. the guide's painting is worth a whole core, which
is the next thing to look at.

### The guide costs a core, and the guide is not what costs it (2026-12-08)

With the art cache fixed, the biggest single cost on the box was the guide with nothing
moving: `1.raster` at 75-109%, with the UI thread at 10%. Four probes on the same idle guide
told the story (per thread, 12 s window, release build):

| probe | app total | `1.raster` |
|---|---|---|
| as shipped | 115% | 75% |
| the stream paused while the guide is open | 18% | 8% |
| the picture taken out of the scene, stream still running | 62% | 7% |
| the grid as one layer instead of one per row | 131% | 80% |
| rows painted as plain fills, no text or borders | 137% | 66% |

So it is neither the grid's layer structure nor its contents: it is the **live picture**. A
texture that is drawn makes the whole guide rasterize again for every frame the stream
produces. The guide draws nothing and repaints nothing, and the box still spends a core
re-rasterizing the same grid, at the pace the picture sets — about 16 frames a second,
which is also why the guide felt heavy.

The cure is to leave the picture out of the scene for as long as the guide is up. The
stream is untouched — same controller, same audio, no rebuffer — and the picture is back on
the first frame after the guide closes (checked on the box: the return shows live video, not
a black frame). That is now the default: `Settings → Live picture in the guide` is off, and
the panel shows the program's own art instead of a moving corner. Turning it on restores the
old behaviour and pays for it. Guide idle on the box: **115% to 69%**, and the 69% left is
the decoder and the audio, i.e. work the viewer asked for.

Two instrument notes. `dumpsys SurfaceFlinger --latency` reports no frames for the Flutter
layer on this box, even with a video playing, so it cannot be used to count frames; the
probe matrix above is what separates "repaints too much" from "each frame costs too much".
And `PLAYHEADTV_PROBE_PAUSE_VIDEO` / the two grid probes are compile-time flags: the shipped
behaviour has no flag, because it is a decision, not a measurement.

### The cell border stopped costing a row (2026-12-08)

The guide's border around the focused cell used to be painted by the row painter,
which meant the cells it painted carried a `focused` flag, which meant the cached
cell list changed on every horizontal press. The header and the details panel
followed the focus; the border did not, because the row only rebuilt when the focus
changed rows — so the guide looked stuck. Repairing that by rebuilding the row per
press is what the shape of the code asked for and is the wrong answer: a press then
repainted a row of text (twice, on a press that also moved the window the cells were
built for). The border is a layer of its own now, `GuideFocusBorderPainter`, and a
press paints one rounded rectangle. `test/epg_idle_repaint_test.dart` holds the
line: a press that leaves the window alone paints no cell.

The instrument that lied is worth recording: closing the `channel_change` window from an
`addPostFrameCallback` measures the *next* frame, not the picture, and on a still screen that is
seconds away — it reported 8388 ms of "tune-in" over 1.1 s of real work. The window `_startChannel`
already closes 400 ms after the picture is up is the honest one.

### Web schedule store (IndexedDB), 2026-12-23

The web client's schedule store (#190) on Chrome IndexedDB, a 48 h window over
52 channels with 150 s entries (59,904 entries, 30.98 MB of entry JSON):
cold fill 7,614 ms (one transaction, one-time per install); incremental refresh
of one channel's mutable head 390 ms; guide read of a 6 h channel window 54 µs
per call (synchronous, from the in-memory model; 144 entries returned); reopen
1,853 ms (all entries loaded from IndexedDB). Reproduce with
`flutter test --platform chrome test/bench/web_schedule_store_bench.dart`.

### Web video engine (`<video>`), 2026-12-23

Desktop Chrome 151 headless against a local mock backend serving a 160x120
H.264/AAC MP4 (12 s), real web build driven through the mosaic into the player:
preview `loadedmetadata` 26–32 ms; first channel item open (set `src` to
metadata) 60–89 ms, item opened 62–91 ms, channel on air 169–248 ms from load
start; dropped frames 0–2 of 38–65 over 1.7–2.3 s of headless software
playback. Two muted elements playing at once in the same browser: both advanced
1.06 s in 1.1 s, 0 dropped of 22/21 frames — the probe's
`maxConcurrentDecoders` is 2 after that measurement; with the probe at 1 the
app took the hard-cut path (1 element, same DOM node across the boundary). An
MKV item answered unsupported: 0 `<video>` elements and 0 stream requests;
the channel resumed 8 s later on the next MP4 (61 ms open). Reproduce the
engine half with `flutter test --platform chrome
test/web_video_engine_chrome_test.dart` and the probe with
`test/web_media_capability_chrome_test.dart`.

## Full-journey baseline and memory profile, 2026-12-24

`client/perf/README.md` maps every screen and user action measured from boot to
exit in three environments (web Chrome against the real backend, Linux desktop
on a virtual display with software GL, and the `lab-tv` Android 16 emulator with
swiftshader). The raw results are `client/perf/baseline-2026-12-24-web.json`,
`...-desktop.json` and `...-android-emulator.json`. Every phase also stores a
memory profile: RSS samples every 200 ms on the native harnesses and Chrome
process-tree RSS plus CDP JS-heap samples on the web.

Reproduce with `client/tool/bench_journey.sh desktop|android`, or
`client/tool/bench_web_journey.py` (the web runner needs a built web bundle and
the desktop client's stored backend connection; the proxy injects the device
token server-side). The Dart harness is `integration_test/perf_journey_test.dart`;
it extends the existing `PerfProbe` with `/proc` memory samples and CPU fallback
on Android and chunks the JSON report for logcat.

Main numbers (same environment only):

- **Web/Chrome:** boot to mosaic 6.06 s (worst frame 1433 ms); `cold_sync` 533 ms
  on this warm-backend run (cold first runs reached 8 s and ~33 s); live player
  boot 1.84 s; `epg_open` 1.78 s / 25 jank frames of 56 / p95 66.6 ms;
  `epg_navigate` 1.74 s / 26 jank of 78 / 1.31 s script; `osd_open` p95 183 ms;
  JS heap 44-148 MB; Chrome tree RSS peak ~1.93 GB.
- **Desktop profile:** boot 432 ms; channel open 384 ms; `epg_open` 170 ms;
  `epg_navigate` 1.50 s with 1 jank; channel change 3.18 s including the default
  3 s delay; RSS peak ~518 MB (from ~352 MB at boot).
- **Android emulator, profile:** boot 688 ms; channel open 263 ms; raster p95 is
  swiftshader-bound (742 ms on mosaic navigation); `epg_open` 156 ms;
  `epg_navigate` 1.52 s with 1 jank; RSS peak ~340 MB (from ~284 MB).

The web guide phases are the clearest next target (script time, not frame
building, dominates `epg_navigate`), followed by the cold-boot sync/store path.

## Web guide and schedule store, 2026-12-24

Follow-up to the full-journey baseline, driven by the web traces on a fresh
profile. The web schedule store now writes one IndexedDB record per channel
(the whole channel guide encoded once) instead of one row per entry. With the
same 48 h, 52-channel, 59,904-entry data set, `test/bench/web_schedule_store_bench.dart`
moved from 7,614 ms to 1,247 ms on cold fill, 390 ms to 56 ms on an incremental
apply, 54.1 us to 39.2 us per window read and 1,853 ms to 689 ms on reopen. On
the real first sync `web_apply_persist` fell from 2,650 ms (30k per-entry puts)
to 496-601 ms (52 channel records); `web_cache_read` fell from 755 ms to 442 ms
on the warm boot. The SQLite schema version is not bumped (the web store owns
its own `webScheduleCacheSchemaVersion`).

The guide's web title pass now lands in one frame instead of two rows per frame
(26 notification frames on a 52-channel guide); native keeps the incremental
pass for the TV box. In the same live trace `epg_open` went from 23 jank / 1,565
ms script to 11 / 767 ms, and `epg_navigate` from 35 / 1,665 ms to 11 / 766 ms
(Chrome headless, software raster). The details backdrop is requested at
`maxWidth=640` instead of 1920; the panel paints a 62-93% dark gradient over
it. `epg_open` raster p95 fell from 153.7 ms (before) to 140.8 ms (fix2) and
76.8 ms (fix3) in the trace runs.

`client/perf/budgets.json` records regression ceilings for the committed
baselines and `client/tool/check_perf_budget.py` checks a fresh report against
them. The full after-snapshot is `client/perf/baseline-2026-12-24-web.json`;
`client/perf/README.md` keeps the before/after tables and the live-backend
variance caveat.

## Android TV baseline before the visual rework, 2026-12-29

Client 0.11.16 was measured on the same `lab-tv` AVD as the 2026-12-24
full-journey baseline (Android 16/API 36, x86_64, 2 CPUs, 2 GB RAM, swiftshader,
profile build, 34 phases). The committed report is
`client/perf/baseline-2026-12-29-android-tv-0.11.16.json`; the table and the
phase-by-phase comparison are in `client/perf/README.md`. This is the
before-snapshot for the new visual.

- `boot_to_mosaic` 623 ms; cold boot to mosaic 926 ms (0.11.1: 688 / 994).
- `mosaic_navigate` raster p95 588 ms (old 742), 6 jank of 10 frames (old 4/9);
  `mosaic_open_channel` 351 ms, raster p95 83 ms (old 263 / 242).
- `osd_open` raster p95 334.8 ms and total p95 518.5 ms with 3 jank (old 41.3 /
  223.2 / 1): the main regression candidate. `epg_open` now paints 2 frames
  with p95 261.9 ms (old 0 frames); `epg_navigate` 1.52 s, 15 frames, 2 jank,
  p95 31.3 ms (old 1.52 s, 17 frames, 1 jank, 20.5 ms).
- `settings_open` 356 ms and `settings_scroll` 80 ms with the grouped settings
  pages (old 476 ms / 1584 ms). `settings_toggle`, now opening Picture &
  overlays and toggling Animations, landed at 752 ms / 10 frames / 4 jank /
  p95 86.4 ms (old 1269 ms / 16 / 0 / 8.2).
- `channel_change` 3.33 s and `channel_digit_jump` 4.78 s (both include the
  default 3 s switch delay; digit jump adds 1.5 s debounce).
- RSS peak 249 MB at boot to 320 MB at exit (old 284 to 340 MB). The `/proc`
  fallback now fills `rss_mb` on Android.
- `tool/check_perf_budget.py --env android-emulator --baseline
  client/perf/baseline-2026-12-29-android-tv-0.11.16.json` passes after the
  budget keeps the new baseline as reference and sets the `epg_open` p95 ceiling
  to 300 ms (the old 30 ms ceiling assumed `epg_open` had no painted frame).
  Do not compare absolute frame times with a real TV or GPU: swiftshader on two
  CPUs dominates raster.

One earlier run of this build failed `channel_digit_jump` after opening and
releasing an ExoPlayer for channel 50 without an on-air log inside 40 s; a retry
passed. Keep that flake on the watch list.

## Android TV rendering optimization (client 0.11.17, 2026-12-30)

Same AVD, flags and fixture as the 2026-12-29 baseline. The committed report is
`client/perf/baseline-2026-12-30-android-tv-0.11.17.json`; the full table is in
`client/perf/README.md`.

- OSD: clock/progress/status update through a notifier, the ticker stops when
  hidden, disabled buttons skip the opacity layer, and the fade runs on the
  clock and bottom panel separately. `osd_open` raster p95 334.8 -> 9.8 ms,
  jank 3 -> 0; `osd_focus_navigate` raster p95 142.5 -> 108.3 ms.
- Guide: the OSD hides in the same frame when the guide opens instead of
  fading behind the scrim. `epg_open` raster p95 252.5 -> 13.6 ms, jank 1 -> 0;
  `epg_navigate` jank 2 -> 0, total p95 31.3 -> 15.3 ms.
- Mosaic: per-tile focus notifier, preview notifier and live ring repaint
  boundaries. `mosaic_navigate` build p95 123.9 -> 0.5 ms, raster p95 587.5 ->
  132.2 ms, wall 1313 -> 923 ms, jank 6 -> 3.
- Page routes: Android in-app routes settle with no transition animation;
  `settings_open` 356 -> 186 ms (jank 3 -> 1), `settings_toggle` jank 4 -> 0,
  raster p95 78.8 -> 6.4 ms, `pairing_open` jank 4 -> 2.
- Images: logos decode at the drawn size (logical size x device pixel ratio);
  the fixture has no uploaded logos/art, so the pixel result is pinned by the
  goldens and `test/art_image_decode_test.dart`.
- RSS: 280 MB at boot, 347 MB at exit (0.11.16: 249 / 320 MB on this AVD); the
  committed baseline is now the Android reference in `client/perf/budgets.json`.
