#!/usr/bin/env bash
# Builds the web client bundle and packages it as a static directory archive.
#
#   client/tool/package_web.sh <version> [output dir]
#
# Produces, in the output dir (default client/dist):
#   playheadtv-web-<version>.tar.gz        the static bundle (one top directory)
#   playheadtv-web-<version>-checksums.txt SHA-256 (sha256sum format)
#
# The bundle also remains in client/build/web, ready to serve. It carries the
# same PLAYHEADTV_CLIENT_VERSION define as the Linux/Android packages.
#
# There is no service worker on purpose: --pwa-strategy=none and
# --no-web-resources-cdn make the bundle self-contained and let a reload always
# pick up the current build (documented in client/README.md "Web build").
# Serve the extracted directory behind the backend's reverse proxy on the same
# origin, or on another origin listed in PLAYHEADTV_ALLOWED_ORIGINS.
#
# Environment: FLUTTER overrides the flutter command (default "flutter");
# SKIP_BUILD=1 reuses an existing build/web bundle. PLAYHEADTV_OFFICIAL_URL
# (optional, e.g. https://tv.example.com) is baked as the quick-connect server
# address: a fresh browser then opens the pairing PIN screen directly instead
# of the Server address form. Leave it unset for a generic bundle.
set -euo pipefail

VERSION="${1:?usage: package_web.sh <version> [output dir]}"
VERSION="${VERSION#client-v}"
VERSION="${VERSION#v}"
if ! printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    echo "package_web.sh: version must be MAJOR.MINOR.PATCH, got '$VERSION'" >&2
    exit 2
fi

CLIENT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
OUT_DIR="$(mkdir -p "${2:-$CLIENT_DIR/dist}" && cd "${2:-$CLIENT_DIR/dist}" && pwd -P)"
cd "$CLIENT_DIR"

if [ -z "${FLUTTER:-}" ]; then
    if command -v fvm >/dev/null 2>&1 && [ -f .fvmrc ]; then FLUTTER="fvm flutter"; else FLUTTER="flutter"; fi
fi

if [ -n "${PLAYHEADTV_OFFICIAL_URL:-}" ]; then
    case "$PLAYHEADTV_OFFICIAL_URL" in
        http://*|https://*) ;;
        *)
            echo "package_web.sh: PLAYHEADTV_OFFICIAL_URL must start with http:// or https://" >&2
            exit 2
            ;;
    esac
fi

BUNDLE="$CLIENT_DIR/build/web"
# The local FFmpeg WASM fallback ships its pinned core beside the worker in
# web/ffmpeg; fetch it before the build copies web/ into build/web.
"$CLIENT_DIR/tool/fetch_web_ffmpeg.sh" "$CLIENT_DIR/web/ffmpeg"
if [ "${SKIP_BUILD:-0}" != 1 ]; then
    # --pwa-strategy=none is still accepted (hidden/deprecated) and keeps the
    # old-build cache out of the bundle; --no-web-resources-cdn bundles
    # CanvasKit locally instead of fetching it from Google's CDN.
    $FLUTTER pub get
    BUILD_ARGS=(
        build web --release
        --pwa-strategy=none
        --no-web-resources-cdn
        --dart-define=PLAYHEADTV_CLIENT_VERSION="$VERSION"
    )
    if [ -n "${PLAYHEADTV_OFFICIAL_URL:-}" ]; then
        BUILD_ARGS+=(--dart-define=PLAYHEADTV_OFFICIAL_URL="$PLAYHEADTV_OFFICIAL_URL")
    fi
    $FLUTTER "${BUILD_ARGS[@]}"
fi
# --pwa-strategy=none still emits this file, but the bootstrap does not register
# it; drop it so the static bundle cannot ship a service worker at all.
rm -f "$BUNDLE/flutter_service_worker.js" "$BUNDLE/flutter_service_worker.js.map"
[ -f "$BUNDLE/index.html" ] || { echo "package_web.sh: $BUNDLE/index.html not found" >&2; exit 1; }
[ -f "$BUNDLE/main.dart.js" ] || { echo "package_web.sh: $BUNDLE/main.dart.js not found" >&2; exit 1; }
[ -f "$BUNDLE/webcodecs/playhead_webcodecs_probe.js" ] || { echo "package_web.sh: WebCodecs probe script not found in the web bundle" >&2; exit 1; }
if [ -e "$BUNDLE/flutter_service_worker.js" ]; then
    echo "package_web.sh: the bundle carries flutter_service_worker.js; the build must use --pwa-strategy=none" >&2
    exit 1
fi
if [ -e "$BUNDLE/flutter_bootstrap.js" ] && grep -q '_flutter.loader.load({' "$BUNDLE/flutter_bootstrap.js"; then
    echo "package_web.sh: flutter_bootstrap.js still registers a service worker" >&2
    exit 1
fi
# The version define is the same contract as the native packages; a build that
# dropped it would report 0.0.0-dev and refuse updates/changelogs.
if ! grep -aqF "$VERSION" "$BUNDLE/main.dart.js"; then
    echo "package_web.sh: version $VERSION is not compiled into main.dart.js" >&2
    exit 1
fi
if [ -n "${PLAYHEADTV_OFFICIAL_URL:-}" ] && ! grep -aqF "$PLAYHEADTV_OFFICIAL_URL" "$BUNDLE/main.dart.js"; then
    echo "package_web.sh: PLAYHEADTV_OFFICIAL_URL is not compiled into main.dart.js" >&2
    exit 1
fi

NAME="playheadtv-web-$VERSION"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
TOP="$STAGE/$NAME"
mkdir -p "$TOP"
cp -a "$BUNDLE/." "$TOP/"
ARCHIVE="$OUT_DIR/$NAME.tar.gz"
CHECKSUMS="$OUT_DIR/playheadtv-web-$VERSION-checksums.txt"
TAR_OPTS=(--sort=name --owner=0 --group=0 --numeric-owner)
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    TAR_OPTS+=("--mtime=@$SOURCE_DATE_EPOCH")
fi
tar "${TAR_OPTS[@]}" -cf - -C "$STAGE" "$NAME" | gzip -n -9 >"$ARCHIVE"
(cd "$OUT_DIR" && sha256sum "$NAME.tar.gz" > "$CHECKSUMS")
echo "wrote $ARCHIVE"
echo "wrote $CHECKSUMS"
cat "$CHECKSUMS"
