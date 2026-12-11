#!/usr/bin/env bash
# Builds the Linux x86_64 client release package.
#
#   client/tool/package_linux.sh <version> [output dir]
#
# Produces, in the output dir (default client/dist):
#   playheadtv-client-<version>-linux-x64.tar.gz   the package
#   playheadtv-client-<version>-checksums.txt      SHA-256 (sha256sum format)
#
# The package holds one top directory with the Flutter bundle (plus the
# headless updater), the launcher, install.sh, the desktop entry template and
# an example config. It is the same script CI runs (.github/workflows/
# client-release.yml); docs/RELEASING.md describes the release flow.
#
# The updater inside the package authenticates every update against the public
# keys pinned in lib/update/pinned_keys.dart. This script REFUSES to package a
# build that pins none (such an updater would refuse every update), unless
# ALLOW_UNSIGNED_DEV=1, which builds an updater that installs unsigned releases
# and says so loudly: for trying the updater on a scratch server, never to be
# released. UPDATE_PUBLIC_KEYS="<key>[,<key>]" pins keys at build time instead
# of editing the file (forks).
#
# Environment: FLUTTER overrides the flutter command (default: "fvm flutter"
# when fvm is installed, else "flutter"); DART likewise ("fvm dart" / "dart");
# SKIP_BUILD=1 reuses an existing build/linux/x64/release/bundle (used to test
# the packaging alone).
set -euo pipefail

VERSION="${1:?usage: package_linux.sh <version> [output dir]}"
VERSION="${VERSION#client-v}"
VERSION="${VERSION#v}"
if ! printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    echo "package_linux.sh: version must be MAJOR.MINOR.PATCH, got '$VERSION'" >&2
    exit 2
fi

CLIENT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
OUT_DIR="$(mkdir -p "${2:-$CLIENT_DIR/dist}" && cd "${2:-$CLIENT_DIR/dist}" && pwd -P)"
cd "$CLIENT_DIR"

if [ -z "${FLUTTER:-}" ]; then
    if command -v fvm >/dev/null 2>&1 && [ -f .fvmrc ]; then FLUTTER="fvm flutter"; else FLUTTER="flutter"; fi
fi
if [ -z "${DART:-}" ]; then
    if [ "$FLUTTER" = "fvm flutter" ]; then DART="fvm dart"; else DART="dart"; fi
fi

BUNDLE="$CLIENT_DIR/build/linux/x64/release/bundle"
if [ "${SKIP_BUILD:-0}" != 1 ]; then
    # Pin the native mdk SDK. Its CMake step downloads the *nightly* build
    # (sourceforge mdk-sdk/files/nightly) whenever no checksum is given, so the
    # same commit produced different native code on different days. The nightly
    # of 2026-12-10 (0.40.1) segfaulted inside libmdk before the first frame on
    # Ubuntu 24.04 with an NVIDIA GTX 1050 Ti; 0.40.0 boots and plays there.
    # Keep the version and checksum together: the checksum is what the download
    # is verified against, and it is per archive (this script only builds
    # Linux). Bump both together, and try the new SDK on a real GPU before
    # releasing (docs/ARCHITECTURE.md, Client video engine).
    export FVP_DEPS_URL="${FVP_DEPS_URL:-https://github.com/wang-bin/mdk-sdk/releases/download/v0.40.0}"
    export FVP_DEPS_SHA256="${FVP_DEPS_SHA256:-f461b0ee72e45b818e85a59ee7b693c53442fbce691dadf178d5980fd8d2f179}"
    echo "package_linux.sh: mdk SDK ${FVP_DEPS_URL##*/} (sha256 ${FVP_DEPS_SHA256:0:12})"
    # The archive names the library `libmdk.so.0` whatever its version, so the
    # bundle cannot be told apart by file name. This marker is written from the
    # pin that the build actually used, and tool/check_deb_payload.sh reads it:
    # the pin is only worth something if a release fails when it slides.
    MDK_PIN_VERSION="${FVP_DEPS_URL##*/v}"
    MDK_PIN_VERSION="${MDK_PIN_VERSION%%/}"
    $FLUTTER pub get
    # No PLAYHEADTV_LOG_LEVEL define on purpose: a packaged build logs errors only
    # by default (it carries a release version); a local build logs at debug.
    $FLUTTER build linux --release --dart-define=PLAYHEADTV_CLIENT_VERSION="$VERSION"
    mkdir -p build
    UPDATER_DEFINES=()
    if [ -n "${UPDATE_PUBLIC_KEYS:-}" ]; then UPDATER_DEFINES+=("-DPLAYHEADTV_UPDATE_PUBLIC_KEYS=$UPDATE_PUBLIC_KEYS"); fi
    if [ "${ALLOW_UNSIGNED_DEV:-0}" = 1 ]; then UPDATER_DEFINES+=("-DPLAYHEADTV_ALLOW_UNSIGNED_UPDATES=true"); fi
    $DART compile exe "${UPDATER_DEFINES[@]}" tool/updater.dart -o build/playheadtv-updater
fi
[ -x "$BUNDLE/client" ] || { echo "package_linux.sh: $BUNDLE/client not found" >&2; exit 1; }

# The archive names its library `libmdk.so.0` whatever its version, so a bundle
# cannot be told apart by file name. This marker is written from the pin the
# build used and read by tool/check_deb_payload.sh: a pin that slides in silence
# is the bug it exists to prevent.
if [ -n "${MDK_PIN_VERSION:-}" ]; then
    printf 'version=%s\nsha256=%s\nurl=%s\n' \
        "$MDK_PIN_VERSION" "$FVP_DEPS_SHA256" "$FVP_DEPS_URL" > "$BUNDLE/mdk-sdk.pin"
fi

# The native video engine (mdk 0.40) links against libc++, and the SDK ships the
# library with a broken RUNPATH ("$:$/lib:$/../lib:..."), so the loader cannot
# find libc++.so.1 next to it: RUNPATH is not transitive, and the app dies at
# startup with "error while loading shared libraries". Point each native library
# at its own directory; the bundle carries libc++.so.1 in lib/.
if ! command -v patchelf >/dev/null 2>&1; then
    echo "package_linux.sh: patchelf is required to fix the native libraries' RUNPATH" >&2
    exit 1
fi
for lib in "$BUNDLE"/lib/libmdk*.so* "$BUNDLE"/lib/libffmpeg.so*; do
    [ -f "$lib" ] || continue
    patchelf --set-rpath '$ORIGIN' "$lib"
done
[ -x build/playheadtv-updater ] || { echo "package_linux.sh: build/playheadtv-updater not found" >&2; exit 1; }
# Ask the compiled updater itself what it pins (exit 0 only when it pins a key).
if ! build/playheadtv-updater keys; then
    if [ "${ALLOW_UNSIGNED_DEV:-0}" = 1 ]; then
        echo "package_linux.sh: WARNING: no update key is pinned: this package installs UNSIGNED updates (ALLOW_UNSIGNED_DEV=1). Do not release it." >&2
    else
        echo "package_linux.sh: no update signing key is pinned in lib/update/pinned_keys.dart: refusing to package an updater that cannot authenticate any release (see docs/RELEASING.md \"Signing key\")" >&2
        exit 1
    fi
fi

NAME="playheadtv-client-$VERSION-linux-x64"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
TOP="$STAGE/$NAME"
mkdir -p "$TOP"
cp -a "$BUNDLE" "$TOP/bundle"
cp build/playheadtv-updater "$TOP/bundle/playheadtv-updater"
cp packaging/linux/playheadtv packaging/linux/install.sh packaging/linux/playheadtv.desktop.in \
    packaging/linux/config.example.json "$TOP/"
chmod 755 "$TOP/playheadtv" "$TOP/install.sh" "$TOP/bundle/client" "$TOP/bundle/playheadtv-updater"
printf '%s\n' "$VERSION" >"$TOP/VERSION"

ARCHIVE="$OUT_DIR/$NAME.tar.gz"
CHECKSUMS="$OUT_DIR/playheadtv-client-$VERSION-checksums.txt"
# Stable ordering and ownership; gzip -n drops the timestamp. The file mtimes
# are pinned to SOURCE_DATE_EPOCH when set (CI sets it to the commit time).
TAR_OPTS=(--sort=name --owner=0 --group=0 --numeric-owner)
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then TAR_OPTS+=("--mtime=@$SOURCE_DATE_EPOCH"); fi
tar "${TAR_OPTS[@]}" -cf - -C "$STAGE" "$NAME" | gzip -n -9 >"$ARCHIVE"

(cd "$OUT_DIR" && sha256sum "$NAME.tar.gz" >"$CHECKSUMS")
echo "wrote $ARCHIVE"
echo "wrote $CHECKSUMS"
cat "$CHECKSUMS"
