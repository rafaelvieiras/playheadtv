#!/usr/bin/env bash
# Runs the baseline several times on one device and refuses to print numbers it
# cannot vouch for.
#
# Written after a round loop reported the same three results to the millisecond:
# the device had gone offline, every run failed at the first adb call, and the
# script happily re-printed the trace left over from a previous build. A failed
# run must not look like a measurement.
#
#   tool/perf_rounds.sh --serial 192.168.25.20:5555 --rounds 3 [--label painted]
#
# Each round: fresh trace on the device, `tool/perf_baseline.sh`, then the device
# trace is pulled to /tmp/perf-trace-<label>-<n>.jsonl. A round is only recorded
# when the device was reachable, the baseline exited zero, the pulled trace is
# newer than the round started, and it contains an `epg_open` window.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

SERIAL=""
ROUNDS=3
LABEL="run"
while [ $# -gt 0 ]; do
  case "$1" in
    --serial) SERIAL="$2"; shift 2 ;;
    --rounds) ROUNDS="$2"; shift 2 ;;
    --label)  LABEL="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
done
if [ -z "$SERIAL" ]; then
  echo "--serial is required" >&2
  exit 64
fi

fail() { echo "FALHA: $*" >&2; exit 1; }

state=$(adb -s "$SERIAL" get-state 2>/dev/null | tr -d '\r')
if [ "$state" != "device" ]; then
  # Reconnecting is worth one try: a box that slept drops the transport but keeps
  # the port open, and `adb connect` brings it back without touching anything.
  adb connect "$SERIAL" >/dev/null 2>&1
  sleep 2
  state=$(adb -s "$SERIAL" get-state 2>/dev/null | tr -d '\r')
fi
[ "$state" = "device" ] || fail "device $SERIAL is '$state', not 'device'. Is the box awake and on the network?"

out="/tmp/perf-rounds-$LABEL.txt"
: > "$out"
for i in $(seq 1 "$ROUNDS"); do
  started=$(date +%s)
  log="/tmp/perf-round-$LABEL-$i.log"
  trace="/tmp/perf-trace-$LABEL-$i.jsonl"
  rm -f "$trace"

  device_trace="/tmp/perf_trace.jsonl"
  # A box that has just been asleep sometimes starts the activity and never runs
  # it: no trace, no crash, nothing in the app log. That is a launch, not a
  # measurement, so it gets one retry — and only for a missing trace.
  for attempt in 1 2; do
    rm -f "$device_trace"
    bash tool/perf_baseline.sh --serial "$SERIAL" --keep > "$log" 2>&1
    code=$?
    [ -s "$device_trace" ] && break
    if [ "$attempt" = 2 ]; then
      fail "round $i: the run left no trace twice (baseline exit $code, see $log). Was the build made with PLAYHEADTV_PERF_TRACE=true, and did the app actually start?"
    fi
    echo "round $i: no trace, the app did not start — retrying once" >&2
    sleep 10
  done
  [ "$code" -eq 0 ] || fail "round $i: perf_baseline.sh exited $code, see $log"
  [ -s "$device_trace" ] || fail "round $i: no trace at $device_trace. Was the build made with PLAYHEADTV_PERF_TRACE=true, and did the run reach the guide?"
  [ "$(stat -c %Y "$device_trace")" -ge "$started" ] || fail "round $i: the trace is older than the round, so it belongs to an earlier run"
  cp "$device_trace" "$trace"
  grep -q '^epg_open' "$log" || fail "round $i: no epg_open in $log, the guide never opened"

  {
    echo "=== $LABEL round $i ==="
    grep -E '^(epg_open|epg_navigate|osd_open|channel_change|mosaic_open|settings_open)' "$log"
    python3 - "$trace" <<'PY'
import json, sys
spans, notes = {}, {}
for line in open(sys.argv[1]):
    line = line.strip()
    if not line:
        continue
    try:
        e = json.loads(line)
    except json.JSONDecodeError:
        sys.exit('unreadable trace line: ' + line[:120])
    if e.get('kind') == 'span':
        spans.setdefault(e['name'], []).append(e['ms'])
    elif e.get('kind') == 'note':
        notes[e['name']] = e.get('data')
for name in ('epg_read', 'epg_cells', 'epg_first_layout'):
    if name in spans:
        ms = spans[name]
        print(f'{name:18s} span {round(ms[0]):5d} ms  count={len(ms)}')
for name, data in notes.items():
    print(f'{name:18s} {data}')
PY
  } >> "$out"
done
cat "$out"
