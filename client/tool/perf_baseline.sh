#!/usr/bin/env bash
# Measures the client's named perf windows on a device or emulator and prints the
# results as a table.
#
#   tool/perf_baseline.sh [--serial $ANDROID_SERIAL] [--keep]
#
# The app must be built with the trace on, and installed:
#
#   flutter build apk --profile --dart-define=PLAYHEADTV_PERF_TRACE=true \
#       --dart-define-from-file=<connection defines>
#   adb install -r build/app/outputs/flutter-apk/app-profile.apk
#
# What it does, in order, driving the app with the same keys a remote sends:
# boot (from launching it) -> OSD -> EPG -> EPG navigation -> details -> back ->
# channel change -> mosaic -> settings. Each stretch is one window in
# `perf_trace.jsonl` (lib/services/perf_trace.dart), and the table summarizes the
# frames of that window.
#
# Read `build p95` before `raster p95`: on an emulator the raster number comes from
# swiftshader and says nothing about a real GPU. Compare baselines of the same
# machine and build type, never across them.
set -euo pipefail

PACKAGE=io.github.rafaelvieiras.playheadtv.client
ACTIVITY=$PACKAGE/.MainActivity
SERIAL_ARG=()
KEEP=0
while [ $# -gt 0 ]; do
    case "$1" in
        --serial) SERIAL_ARG=(-s "$2"); shift 2 ;;
        --keep) KEEP=1; shift ;;
        *) echo "usage: $0 [--serial SERIAL] [--keep]" >&2; exit 2 ;;
    esac
done

adb() { command adb "${SERIAL_ARG[@]}" "$@"; }

STEP=""

# Every keystroke checks the focus first, and names the step it was in.
key() { require_app "$STEP"; adb shell input keyevent "$1"; }

step() { STEP="$*"; printf '%s\n' "* $*"; }

# Every step below is a keystroke, and a keystroke lands wherever the focus is.
# When the app cannot reach its backend it never opens the guide, and this script
# used to keep pressing buttons on the launcher while reporting a table: three
# rounds of the same launcher measured nothing, twice, before anyone noticed. So a
# step refuses to run unless the app is the window with the focus, and says which
# step found it missing.
require_app() {
  focus=$(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | tr -d '\r')
  case "$focus" in
    *"$PACKAGE"*) return 0 ;;
  esac
  printf 'FALHA no passo "%s": o app não está em foco, e as teclas seguintes iriam para outro aplicativo.\n  foco atual: %s\n' "$1" "${focus:-<vazio>}" >&2
  exit 3
}

step "clear the old trace"
adb shell run-as "$PACKAGE" rm -f files/perf_trace.jsonl 2>/dev/null || true
adb shell am force-stop "$PACKAGE"

step "boot"
adb shell am start -n "$ACTIVITY" >/dev/null 2>&1
sleep 18 # the channel has to be on air; the boot window reports the real number

step "OSD (Select)"
key KEYCODE_ENTER; sleep 1.2

step "EPG (Select again)"
key KEYCODE_ENTER; sleep 3

step "EPG navigation (six rows down)"
for _ in 1 2 3 4 5 6; do key KEYCODE_DPAD_DOWN; sleep 0.25; done
sleep 2

step "details (hold Select for a second)"
# `input keyevent --longpress` does not hold the key: it sends a down and an up
# ~50 ms apart, and the overlay expands the panel only after 500 ms of hold. A
# held key needs an injector that leaves the down open, and the three ways to get
# one, best first:
#   1. the emulator's own console, which injects at the device level and needs no
#      permission inside the guest;
#   2. sendevent, which needs root or at least write access to /dev/input;
#   3. the long-press flag, which at least exercises the code path.
hold_enter() {
  local kb
  if adb emu event send EV_KEY:KEY_ENTER:1 >/dev/null 2>&1; then
    sleep 1
    adb emu event send EV_KEY:KEY_ENTER:0 >/dev/null 2>&1
    return 0
  fi
  kb=$(adb shell getevent -pl 2>/dev/null | awk '/^add device/ { dev=$4 } /KEY_ENTER/ { print dev; exit }' | tr -d '\r')
  if [ -n "$kb" ] && adb shell "sendevent $kb 1 28 1; sendevent $kb 0 0 0" 2>/dev/null; then
    sleep 1
    adb shell "sendevent $kb 1 28 0; sendevent $kb 0 0 0" 2>/dev/null
    return 0
  fi
  adb shell input keyevent --longpress KEYCODE_ENTER
}
hold_enter
sleep 2

step "closing the guide (and waiting for the OSD to go)"
key KEYCODE_BACK; sleep 7

step "channel change (channel up)"
key KEYCODE_DPAD_UP; sleep 8

step "mosaic (Back)"
key KEYCODE_BACK; sleep 4

step "settings (left, Select in the mosaic)"
# The featured tile is the middle of the ring, and Settings is the tile to its
# left; an Up first lands on a channel above it and the Select tunes that instead.
key KEYCODE_DPAD_LEFT; sleep 0.8
key KEYCODE_ENTER; sleep 4

trace=$(adb exec-out run-as "$PACKAGE" sh -c 'cat files/perf_trace.jsonl' 2>/dev/null || true)
if [ -z "$trace" ]; then
    echo "no perf_trace.jsonl in the app: was the build made with PLAYHEADTV_PERF_TRACE=true?" >&2
    exit 1
fi
printf '%s\n' "$trace" >/tmp/perf_trace.jsonl
echo

python3 - /tmp/perf_trace.jsonl <<'PY'
import json
import sys

windows = []
with open(sys.argv[1]) as handle:
    for line in handle:
        line = line.strip()
        if line:
            windows.append(json.loads(line))

for window in windows:
    if window.get("window") == "boot":
        marks = window.get("marks_ms", {})
        print(f"boot: first frame {marks.get('first_frame', '?')} ms, "
              f"channel on air {marks.get('channel_on_air', '?')} ms")
        continue
    if "frames" not in window:
        continue
    build, raster, total = window["build_ms"], window["raster_ms"], window["frame_total_ms"]
    print(f"{window['window']:<16} wall {window.get('wall_ms', 0):>5} ms  "
          f"frames {window['frames']:>3}  jank {window['jank_frames']:>3}  "
          f"build p95 {build['p95']:>7}  raster p95 {raster['p95']:>7}  "
          f"total max {total['max']:>7}")
PY

if [ "$KEEP" -eq 0 ]; then
    adb shell run-as "$PACKAGE" rm -f files/perf_trace.jsonl 2>/dev/null || true
fi
echo
echo "raw: /tmp/perf_trace.jsonl"
