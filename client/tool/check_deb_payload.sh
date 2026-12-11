#!/usr/bin/env bash
# Opens the payload of a client .deb: checks the native SDK that shipped, its
# runpath, and (optionally) runs the bundle on this machine's real GPU.
#
# Why this exists: the release workflow compiles the package, it does not open
# it. The 0.10.2 release shipped a nightly video SDK and died with SIGSEGV
# before the first frame, on every machine, with a green CI run behind it.
#
#   tool/check_deb_payload.sh <file.deb> [--run seconds]
#
# Without --run it only inspects (works in a container, no display needed). With
# --run it starts bundle/client on the current DISPLAY, waits the given seconds
# (default 40) and fails unless the video SDK reports that it created its
# framebuffer.
set -uo pipefail

DEB=${1:?usage: tool/check_deb_payload.sh <file.deb> [--run seconds]}
RUN_FOR=0
if [ "${2:-}" = "--run" ]; then
    RUN_FOR=${3:-40}
fi

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# Default to the pin the packaging script carries, so the check and the build
# cannot disagree: EXPECTED_MDK overrides it for an older package.
# An explicit empty EXPECTED_MDK inspects a package from before the marker
# existed; unset means "use the pin the build carries".
if [ -z "${EXPECTED_MDK+set}" ] && [ -f "$HERE/package_linux.sh" ]; then
    EXPECTED_MDK=$(grep -oE 'download/v[0-9]+\.[0-9]+\.[0-9]+' "$HERE/package_linux.sh" \
        | head -1 | sed 's|download/v||')
fi
EXPECTED_MDK=${EXPECTED_MDK:-}   # e.g. 0.40.0; empty skips the version check
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

dpkg-deb -x "$DEB" "$WORK/root" || { echo "FALHA: cannot extract $DEB"; exit 1; }
BUNDLE="$WORK/root/usr/lib/playheadtv/bundle"
[ -d "$BUNDLE" ] || { echo "FALHA: no bundle in $DEB"; exit 1; }

echo "deb:    $(basename "$DEB") ($(stat -c%s "$DEB") bytes)"
echo "bundle: $(du -sh "$BUNDLE" | cut -f1)"

MDK=$(find "$BUNDLE/lib" -maxdepth 1 -name 'libmdk.so.*' | head -1)
[ -n "$MDK" ] || { echo "FALHA: no libmdk in the bundle"; exit 1; }
echo "mdk:    $(basename "$MDK") ($(stat -c%s "$MDK") bytes)"
if [ -n "$EXPECTED_MDK" ]; then
    # The archive ships `libmdk.so.0` whatever its version, so the version comes
    # from the marker package_linux.sh writes out of the pin it built with.
    PIN="$BUNDLE/mdk-sdk.pin"
    if [ -f "$PIN" ]; then
        echo "pin:    $(tr '\n' ' ' < "$PIN")"
        PIN_VERSION=$(sed -n 's/^version=//p' "$PIN")
        if [ "$PIN_VERSION" != "$EXPECTED_MDK" ]; then
            echo "FALHA: bundle was built with mdk SDK ${PIN_VERSION:-unknown}, expected $EXPECTED_MDK (the pin did not hold)"
            exit 1
        fi
    else
        echo "FALHA: no mdk-sdk.pin in the bundle, so the SDK version cannot be proven"
        exit 1
    fi
fi

if command -v patchelf >/dev/null 2>&1; then
    RPATH=$(patchelf --print-rpath "$MDK")
    echo "runpath: $RPATH"
    case "$RPATH" in
        '$ORIGIN'*) ;;
        *) echo "FALHA: libmdk runpath is '$RPATH'; the loader will not find its siblings"; exit 1 ;;
    esac
else
    echo "runpath: (patchelf not installed, skipped)"
fi

if [ "$RUN_FOR" -gt 0 ]; then
    echo "== opening the bundle for ${RUN_FOR}s on DISPLAY=${DISPLAY:-:0}"
    LOG="$WORK/run.log"
    ( cd "$BUNDLE" && timeout "$((RUN_FOR + 10))" ./client > "$LOG" 2>&1 )
    if grep -q "created fbo" "$LOG"; then
        echo "== opened: $(grep -m1 'fvp plugin version' "$LOG")"
        echo "PASS: the payload starts and takes a video framebuffer"
    else
        echo "FALHA: the bundle never created a framebuffer; log follows"
        tail -20 "$LOG"
        exit 1
    fi
fi
