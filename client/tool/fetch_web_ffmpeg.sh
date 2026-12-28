#!/usr/bin/env bash
# Fetches the pinned FFmpeg WASM cores used by the web client's local codec
# fallback: @ffmpeg/core 0.13.0 (single-threaded) and @ffmpeg/core-mt 0.13.0
# (multi-threaded, used when the page is cross-origin isolated). The core-mt
# JavaScript is patched from the upstream 64 preallocated pthread workers to
# 32 so a session does not load 64 module workers before its first frame; the
# worker also caps FFmpeg's thread count at 4. The core files stay out of git;
# package_web.sh calls this before the Flutter web build,
# which copies web/ into build/web/ffmpeg/. Safe to call repeatedly: existing
# files with the pinned hashes are kept.
set -euo pipefail

TARGET_DIR="${1:-$(cd "$(dirname "$0")/.." && pwd -P)/web/ffmpeg}"
CORE_VERSION="0.13.0"
ST_TARBALL_URL="https://registry.npmjs.org/@ffmpeg/core/-/core-${CORE_VERSION}.tgz"
ST_TARBALL_SHA256="bd323200d47bfee231ccee538481890088c5b45a1826103069133cc3be4ae0d7"
ST_JS_SHA256="3768cf6956aed622263e073851e8fbda70fc18edf6b4daa66d04ae55ed262b5f"
ST_WASM_SHA256="835a6df221f059011db44c2d3a77bdfc3028518e505e9deb05c380ccc6fd5996"
MT_TARBALL_URL="https://registry.npmjs.org/@ffmpeg/core-mt/-/core-mt-${CORE_VERSION}.tgz"
MT_TARBALL_SHA256="9f7cc3c005a6ae5d176e40ac8c5f18b94a45e5bc9c0e11f7e2bc97a4463224df"
MT_JS_SHA256="0df4d85106beea88c44394396e7185c86f01ef3a2c4757e4f30c4b61d4a5aff3"
MT_WASM_SHA256="5e9cae09729465533753dda40d0868c205d547d811c54b5d6a3dee7f566ed8d1"

check() {
    printf '%s  %s\n' "$2" "$1" | sha256sum -c --status -
}

fetch_core() {
    local label="$1" url="$2" tarball_sha="$3" target="$4"
    local js_sha="$5" wasm_sha="$6"
    if [ -f "$target/ffmpeg-core.js" ] && [ -f "$target/ffmpeg-core.wasm" ] &&
       check "$target/ffmpeg-core.js" "$js_sha" &&
       check "$target/ffmpeg-core.wasm" "$wasm_sha"; then
        return 0
    fi
    local tmp
    tmp="$(mktemp -d)"
    curl -fsSL --retry 3 --retry-delay 2 -o "$tmp/core.tgz" "$url"
    if ! check "$tmp/core.tgz" "$tarball_sha"; then
        rm -rf "$tmp"
        echo "fetch_web_ffmpeg.sh: @ffmpeg/$label tarball checksum mismatch" >&2
        exit 1
    fi
    tar -xzf "$tmp/core.tgz" -C "$tmp"
    mkdir -p "$target"
    cp "$tmp/package/dist/esm/ffmpeg-core.js" "$target/ffmpeg-core.js"
    cp "$tmp/package/dist/esm/ffmpeg-core.wasm" "$target/ffmpeg-core.wasm"
    if [ "$label" = "core-mt" ]; then
        sed -i 's/var pthreadPoolSize=64;/var pthreadPoolSize=32;/' \
            "$target/ffmpeg-core.js"
    fi
    rm -rf "$tmp"
    check "$target/ffmpeg-core.js" "$js_sha"
    check "$target/ffmpeg-core.wasm" "$wasm_sha"
    echo "wrote $target/ffmpeg-core.js and ffmpeg-core.wasm (@ffmpeg/$label $CORE_VERSION)"
}

fetch_core "core" "$ST_TARBALL_URL" "$ST_TARBALL_SHA256" "$TARGET_DIR" \
    "$ST_JS_SHA256" "$ST_WASM_SHA256"
fetch_core "core-mt" "$MT_TARBALL_URL" "$MT_TARBALL_SHA256" "$TARGET_DIR/mt" \
    "$MT_JS_SHA256" "$MT_WASM_SHA256"
