#!/usr/bin/env bash
# Runs the full user-journey benchmark (integration_test/perf_journey_test.dart)
# on the desktop (profile, headless via Xvfb when DISPLAY is unset) or on an
# Android device/emulator, and writes one normalized JSON report.
#
#   tool/bench_journey.sh desktop [--out FILE]
#   tool/bench_journey.sh android --serial SERIAL [--out FILE]
#
# Android runs against a host backend (built from ../backend) and the fixture
# media server, both reversed into the device with `adb reverse`; the app never
# touches a real Jellyfin there. Nothing is installed on a physical device:
# pass an emulator serial or accept Flutter's temporary integration APK.
set -euo pipefail

MODE=${1:-desktop}
[ $# -gt 0 ] && shift || true
OUT=""
SERIAL=""
BACKEND_PORT=${BENCH_BACKEND_PORT:-18200}
MEDIA_PORT=${BENCH_MEDIA_PORT:-18201}
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT=$2; shift 2;;
    --serial) SERIAL=$2; shift 2;;
    *) echo "unknown argument: $1" >&2; exit 2;;
  esac
done

here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
flutter_bin="$here/.fvm/flutter_sdk/bin/flutter"
[ -x "$flutter_bin" ] || flutter_bin=$(command -v flutter)
run_id="${BENCH_RUN_ID:-$(date +%Y%m%d-%H%M%S)}"

if [ "$MODE" = desktop ]; then
  OUT=${OUT:-$here/perf/baseline-desktop-$run_id.json}
  mkdir -p "$(dirname "$OUT")"
  sandbox=$(mktemp -d "${TMPDIR:-/tmp}/playheadtv-bench-desktop-XXXXXX")
  trap 'rm -rf "$sandbox"' EXIT
  export XDG_DATA_HOME="$sandbox/data" XDG_CONFIG_HOME="$sandbox/config" XDG_CACHE_HOME="$sandbox/cache" PLAYHEADTV_E2E_SANDBOX=1
  mkdir -p "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME"
  export PERF_OUT="$OUT"
  log="${OUT%.json}.log"
  export LD_LIBRARY_PATH="$here/build/linux/x64/profile/bundle/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  export LIBGL_ALWAYS_SOFTWARE=1
  if [ -z "${DISPLAY:-}" ] && command -v xvfb-run >/dev/null 2>&1; then
    xvfb-run -a -s "-screen 0 1920x1080x24" "$flutter_bin" drive --profile -d linux \
      --driver=test_driver/integration_test.dart \
      --target=integration_test/perf_journey_test.dart >"$log" 2>&1
  else
    "$flutter_bin" drive --profile -d linux \
      --driver=test_driver/integration_test.dart \
      --target=integration_test/perf_journey_test.dart >"$log" 2>&1
  fi
  [ -s "$OUT" ] || { echo "no report at $OUT; see $log" >&2; tail -30 "$log" >&2; exit 1; }
  echo "desktop benchmark: $OUT (log $log)"
  exit 0
fi

[ "$MODE" = android ] || { echo "unknown mode: $MODE (desktop|android)" >&2; exit 2; }
[ -n "$SERIAL" ] || { echo "android needs --serial SERIAL" >&2; exit 2; }
OUT=${OUT:-$here/perf/baseline-android-$run_id.json}
mkdir -p "$(dirname "$OUT")"
ADB=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android/Sdk}}/platform-tools/adb
[ -x "$ADB" ] || ADB=$(command -v adb)
state=$("$ADB" -s "$SERIAL" get-state 2>/dev/null | tr -d '\r' || true)
[ "$state" = device ] || { echo "device $SERIAL is not ready (state=$state)" >&2; exit 1; }

sandbox=$(mktemp -d "${TMPDIR:-/tmp}/playheadtv-bench-android-XXXXXX")
backend_pid=""
media_pid=""
cleanup() {
  [ -n "$backend_pid" ] && kill "$backend_pid" 2>/dev/null || true
  [ -n "$media_pid" ] && kill "$media_pid" 2>/dev/null || true
  "$ADB" -s "$SERIAL" reverse --remove "tcp:$BACKEND_PORT" >/dev/null 2>&1 || true
  "$ADB" -s "$SERIAL" reverse --remove "tcp:$MEDIA_PORT" >/dev/null 2>&1 || true
  rm -rf "$sandbox"
}
trap cleanup EXIT

# Host backend: one temp SQLite and the real server binary.
( cd ../backend && go build -o "$sandbox/server" ./cmd/server ) >>"$sandbox/build.log" 2>&1
PLAYHEADTV_DB_PATH="$sandbox/bench.db" PLAYHEADTV_ADDR=":$BACKEND_PORT" "$sandbox/server" >"$sandbox/backend.log" 2>&1 &
backend_pid=$!
for i in $(seq 1 150); do
  curl -fs "http://127.0.0.1:$BACKEND_PORT/healthz" >/dev/null 2>&1 && break
  kill -0 "$backend_pid" 2>/dev/null || { cat "$sandbox/backend.log" >&2; exit 1; }
  sleep 0.2
done
curl -fs "http://127.0.0.1:$BACKEND_PORT/healthz" >/dev/null

# Fixture media generated on the host and served over the reverse tunnel.
dart_bin="$here/.fvm/flutter_sdk/bin/dart"
[ -x "$dart_bin" ] || dart_bin=$(command -v dart)
"$dart_bin" run tool/gen_it_media.dart "$sandbox/media" >"$sandbox/gen-media.log" 2>&1 || {
  cat "$sandbox/gen-media.log" >&2; exit 1; }
( cd "$sandbox/media" && python3 -m http.server "$MEDIA_PORT" --bind 127.0.0.1 ) >"$sandbox/media.log" 2>&1 &
media_pid=$!
for i in $(seq 1 50); do
  curl -fs "http://127.0.0.1:$MEDIA_PORT/clip-60s-2tr.mp4" -o /dev/null && break
  sleep 0.2
done

"$ADB" -s "$SERIAL" reverse "tcp:$BACKEND_PORT" "tcp:$BACKEND_PORT" >/dev/null
"$ADB" -s "$SERIAL" reverse "tcp:$MEDIA_PORT" "tcp:$MEDIA_PORT" >/dev/null
"$ADB" -s "$SERIAL" logcat -c || true

log="${OUT%.json}.log"
set +e
timeout --signal=TERM "${BENCH_TIMEOUT:-900}" "$flutter_bin" drive --profile -d "$SERIAL" \
  --driver=test_driver/integration_test.dart \
  --target=integration_test/perf_journey_test.dart \
  --dart-define="PLAYHEADTV_IT_BACKEND_URL=http://127.0.0.1:$BACKEND_PORT" \
  --dart-define="PLAYHEADTV_IT_MEDIA_BASE_URL=http://127.0.0.1:$MEDIA_PORT/" >"$log" 2>&1
rc=$?
set -e

"$ADB" -s "$SERIAL" logcat -d -v raw >"$sandbox/logcat.txt" 2>/dev/null || true
python3 - "$sandbox/logcat.txt" "$OUT" "$log" "$rc" <<'PY'
import json, re, sys
logcat, out, log, rc = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
chunks = []
single = None
begin = False
for raw in open(logcat, errors='replace'):
    line = raw.rstrip('\n')
    # logcat -v raw prints the message after "flutter : " or bare.
    for marker in ('I/flutter: ', 'flutter : ', 'flutter: '):
        if marker in line:
            line = line.split(marker, 1)[1]
            break
    if 'PERF_JSON_CHUNKS_BEGIN' in line:
        chunks = []; begin = True
    elif 'PERF_JSON_CHUNKS_END' in line and begin:
        begin = False
    elif begin and 'PERF_JSON_CHUNK ' in line:
        chunks.append(line.split('PERF_JSON_CHUNK ', 1)[1])
    elif 'PERF_JSON {' in line:
        single = line.split('PERF_JSON ', 1)[1]
text = ''.join(chunks) if chunks else (single or '')
if not text:
    sys.stderr.write(f"no PERF_JSON in logcat / flutter drive (rc={rc}); see {log}\n")
    sys.exit(1)
try:
    data = json.loads(text)
except Exception as exc:
    sys.stderr.write(f"could not parse PERF_JSON: {exc}; prefix={text[:200]!r}\n")
    sys.exit(1)
open(out, 'w').write(json.dumps(data, indent=2) + '\n')
print(f"android benchmark: {out} ({len(data.get('phases', {}))} phases, drive rc={rc})")
sys.exit(0 if rc == 0 else 1)
PY
