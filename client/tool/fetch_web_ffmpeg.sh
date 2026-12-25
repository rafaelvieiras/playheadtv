#!/usr/bin/env bash
# Fetches the pinned FFmpeg WASM core (@ffmpeg/core 0.13.0 ESM build) used by
# the web client's local codec fallback. The two core files stay out of git;
# package_web.sh calls this before the Flutter web build, which copies web/
# into build/web/ffmpeg/. Safe to call repeatedly: existing files with the
# pinned hashes are kept.
set -euo pipefail

TARGET_DIR="${1:-$(cd "$(dirname "$0")/.." && pwd -P)/web/ffmpeg}"
CORE_VERSION="0.13.0"
TARBALL_URL="https://registry.npmjs.org/@ffmpeg/core/-/core-${CORE_VERSION}.tgz"
TARBALL_SHA256="bd323200d47bfee231ccee538481890088c5b45a1826103069133cc3be4ae0d7"
JS_SHA256="3768cf6956aed622263e073851e8fbda70fc18edf6b4daa66d04ae55ed262b5f"
WASM_SHA256="835a6df221f059011db44c2d3a77bdfc3028518e505e9deb05c380ccc6fd5996"

check() {
    printf '%s  %s\n' "$2" "$1" | sha256sum -c --status -
}

mkdir -p "$TARGET_DIR"
if [ -f "$TARGET_DIR/ffmpeg-core.js" ] && [ -f "$TARGET_DIR/ffmpeg-core.wasm" ] &&
   check "$TARGET_DIR/ffmpeg-core.js" "$JS_SHA256" &&
   check "$TARGET_DIR/ffmpeg-core.wasm" "$WASM_SHA256"; then
    exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 --retry-delay 2 -o "$tmp/core.tgz" "$TARBALL_URL"
if ! check "$tmp/core.tgz" "$TARBALL_SHA256"; then
    echo "fetch_web_ffmpeg.sh: @ffmpeg/core tarball checksum mismatch" >&2
    exit 1
fi
tar -xzf "$tmp/core.tgz" -C "$tmp"
cp "$tmp/package/dist/esm/ffmpeg-core.js" "$TARGET_DIR/ffmpeg-core.js"
cp "$tmp/package/dist/esm/ffmpeg-core.wasm" "$TARGET_DIR/ffmpeg-core.wasm"
check "$TARGET_DIR/ffmpeg-core.js" "$JS_SHA256"
check "$TARGET_DIR/ffmpeg-core.wasm" "$WASM_SHA256"
echo "wrote $TARGET_DIR/ffmpeg-core.js and ffmpeg-core.wasm (@ffmpeg/core $CORE_VERSION)"
