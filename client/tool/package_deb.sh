#!/usr/bin/env bash
# Builds the Debian package of the Linux x86_64 client.
#
#   client/tool/package_linux.sh <version> [output dir]   # builds the bundle
#   client/tool/package_deb.sh   <version> [output dir]   # packages it
#
# Produces, in the output dir (default client/dist):
#   playheadtv-client_<version>-<revision>_amd64.deb
# and appends its SHA-256 to playheadtv-client-<version>-checksums.txt, the file
# the release signs.
#
# The package carries the same bundle as the tar.gz (both are built from
# build/linux/x64/release/bundle, so the binaries are identical) and installs it
# under /usr, which is what makes this copy a system package: the player sees its
# own executable under /usr and reports "update with your package manager"
# instead of trying to replace itself (client/lib/update/install_kind.dart). The
# self-updater is deliberately not shipped here; apt owns the upgrades.
#
# What goes where:
#   /usr/lib/playheadtv/bundle            the Flutter bundle, read-only
#   /usr/lib/playheadtv/playheadtv        the launcher (crash supervisor)
#   /usr/bin/playheadtv                   symlink to the launcher
#   /usr/share/applications/io.github.rafaelvieiras.playheadtv.desktop
#   /usr/share/icons/hicolor/<N>x<N>/apps/playheadtv.png
#   /usr/share/metainfo/io.github.rafaelvieiras.playheadtv.metainfo.xml
#   /usr/share/doc/playheadtv-client/{copyright,changelog.Debian.gz}
#   /usr/share/man/man1/playheadtv.1.gz
#   /usr/share/playheadtv/config.example.json
#
# The icons come from client/tool/brand_icons.py, which derives them from the
# admin's wordmark; this script refuses the placeholders they replaced (the
# default Flutter launcher icon and a plain play triangle) so they cannot ship
# again.
#
# Environment: SKIP_BUILD=1 reuses an existing bundle; REVISION sets the Debian
# revision (default 1); SOURCE_DATE_EPOCH pins the file times, so two runs of the
# same commit produce the same .deb.
set -euo pipefail
# Package files must not inherit an unusual umask: a group-writable .desktop
# entry or icon directory is a lintian error and a surprise on the installed system.
umask 022

VERSION="${1:?usage: package_deb.sh <version> [output dir]}"
VERSION="${VERSION#client-v}"
VERSION="${VERSION#v}"
if ! printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    echo "package_deb.sh: version must be MAJOR.MINOR.PATCH, got '$VERSION'" >&2
    exit 2
fi
# Bump it when the packaging changes and the upstream version does not, or apt
# sees the same version and skips the upgrade.
REVISION="${REVISION:-1}"

CLIENT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
OUT_DIR="$(mkdir -p "${2:-$CLIENT_DIR/dist}" && cd "${2:-$CLIENT_DIR/dist}" && pwd -P)"
cd "$CLIENT_DIR"

# This script never builds Flutter: the bundle comes from package_linux.sh, so
# the .deb and the tar.gz carry the very same binaries.
BUNDLE="$CLIENT_DIR/build/linux/x64/release/bundle"
[ -x "$BUNDLE/client" ] || {
    echo "package_deb.sh: $BUNDLE/client not found: run client/tool/package_linux.sh $VERSION first" >&2
    exit 1
}

for tool in dpkg-deb gzip python3; do
    command -v "$tool" >/dev/null 2>&1 || { echo "package_deb.sh: $tool not found" >&2; exit 1; }
done

# The identity gate. These three files are generated from the wordmark by
# client/tool/brand_icons.py, and the hashes below are the placeholders they
# replaced: the Flutter launcher icon and a plain white play triangle. A stale,
# reverted or hand-made asset fails here instead of shipping a framework default.
# Add a hash whenever another placeholder is found in the wild.
PLACEHOLDER_SHA256="
60dc687c71145d57582942b9051647b86a0b07f76a44de210cb7976685f20995
3c34e1f298d0c9ea3455d46db6b7759c8211a49e9ec6e44b635fc5c87dfb4180
465038be68ea049a7971b2ea2f950803a2a6755c64d4757de4a240890b58cc29
"
export PLACEHOLDER_SHA256
python3 - "$CLIENT_DIR" <<'PY'
import hashlib
import os
import sys
from pathlib import Path

client = Path(sys.argv[1])
known = {h for h in os.environ.get("PLACEHOLDER_SHA256", "").split() if h}
problems = []
for rel in [
    "android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png",
    "android/app/src/main/res/drawable/tv_banner.png",
    "packaging/linux/playheadtv.png",
]:
    path = client / rel
    if not path.exists():
        problems.append(f"{rel}: missing (run client/tool/brand_icons.py)")
        continue
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if digest in known:
        problems.append(f"{rel}: this is the placeholder art ({digest[:12]}), not the wordmark")
if problems:
    print("package_deb.sh: the package would ship placeholder art:", file=sys.stderr)
    for problem in problems:
        print(f"  {problem}", file=sys.stderr)
    sys.exit(1)
PY

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ROOT="$STAGE/root"
DEBIAN="$ROOT/DEBIAN"
mkdir -p "$DEBIAN" \
    "$ROOT/usr/lib/playheadtv" \
    "$ROOT/usr/bin" \
    "$ROOT/usr/share/applications" \
    "$ROOT/usr/share/metainfo" \
    "$ROOT/usr/share/doc/playheadtv-client" \
    "$ROOT/usr/share/man/man1" \
    "$ROOT/usr/share/playheadtv" \
    "$ROOT/usr/share/icons/hicolor"

# The bundle, read-only: the app only reads it. The self-updater is not shipped
# (see the header), and neither is the version-swapping layout install.sh uses.
cp -a "$BUNDLE" "$ROOT/usr/lib/playheadtv/bundle"
rm -f "$ROOT/usr/lib/playheadtv/bundle/playheadtv-updater"

# The bundle's own binaries arrive with their symbols and with the build host's
# paths baked into RUNPATH. Strip what is ours to strip (never libapp.so, which
# is the Dart snapshot, nor the engine), and drop the leaked paths when patchelf
# is around: a RUNPATH pointing at a maintainer's home is noise, and $ORIGIN,
# which comes first, is what resolves the libraries at run time.
for obj in client lib/libdartjni.so lib/libfvp.so lib/libmdk.so.0 lib/libmdk-braw.so \
    lib/libmdk-r3d.so lib/libsqlite3.so; do
    [ -f "$ROOT/usr/lib/playheadtv/bundle/$obj" ] || continue
    strip --strip-unneeded "$ROOT/usr/lib/playheadtv/bundle/$obj" 2>/dev/null || true
done
if command -v patchelf >/dev/null 2>&1; then
    for obj in lib/libfvp.so lib/libdartjni.so; do
        [ -f "$ROOT/usr/lib/playheadtv/bundle/$obj" ] || continue
        patchelf --remove-rpath "$ROOT/usr/lib/playheadtv/bundle/$obj" 2>/dev/null || true
    done
else
    echo "package_deb.sh: patchelf not found; the bundle keeps its build-host RUNPATH" >&2
fi
cp packaging/deb/playheadtv "$ROOT/usr/lib/playheadtv/playheadtv"
chmod 755 "$ROOT/usr/lib/playheadtv/playheadtv"
ln -s ../lib/playheadtv/playheadtv "$ROOT/usr/bin/playheadtv"

cp packaging/deb/io.github.rafaelvieiras.playheadtv.desktop "$ROOT/usr/share/applications/"
cp packaging/linux/config.example.json "$ROOT/usr/share/playheadtv/config.example.json"
cp packaging/deb/copyright "$ROOT/usr/share/doc/playheadtv-client/copyright"

# The icon per size the hicolor theme looks for, all generated from the wordmark.
for size in 48 64 128 256 512; do
    src="packaging/linux/icons/playheadtv-$size.png"
    [ -f "$src" ] || { echo "package_deb.sh: $src not found (run client/tool/brand_icons.py)" >&2; exit 1; }
    install -Dm644 "$src" "$ROOT/usr/share/icons/hicolor/${size}x${size}/apps/playheadtv.png"
done

# AppStream metadata, carrying this release. appstreamcli wants an ISO date, and
# SOURCE_DATE_EPOCH is the commit time in CI.
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    RELEASE_DATE="$(date -u -d "@$SOURCE_DATE_EPOCH" +%Y-%m-%d)"
    CHANGELOG_DATE="$(date -u -d "@$SOURCE_DATE_EPOCH" -R)"
else
    RELEASE_DATE="$(date -u +%Y-%m-%d)"
    CHANGELOG_DATE="$(date -u -R)"
fi
sed -e "s|@VERSION@|$VERSION|g" -e "s|@DATE@|$RELEASE_DATE|g" \
    packaging/deb/io.github.rafaelvieiras.playheadtv.metainfo.xml.in \
    >"$ROOT/usr/share/metainfo/io.github.rafaelvieiras.playheadtv.metainfo.xml"

gzip -9n -c packaging/deb/playheadtv.1 >"$ROOT/usr/share/man/man1/playheadtv.1.gz"
chmod 644 "$ROOT/usr/share/man/man1/playheadtv.1.gz"

# The changelog the system shows: one entry, this release.
{
    printf 'playheadtv-client (%s) stable; urgency=medium\n\n' "$VERSION-$REVISION"
    printf '  * Playhead TV client %s, packaged for Debian and Ubuntu.\n' "$VERSION"
    printf '    Installs under /usr and updates with the package manager.\n\n'
    printf ' -- Rafael Vieiras <rafaelvieiras@pm.me>  %s\n' "$CHANGELOG_DATE"
} >"$STAGE/changelog"
gzip -9n -c "$STAGE/changelog" >"$ROOT/usr/share/doc/playheadtv-client/changelog.Debian.gz"
chmod 644 "$ROOT/usr/share/doc/playheadtv-client/changelog.Debian.gz"

# dpkg and the desktop expect plain 0755/0644; cp -a keeps whatever the build
# tree had, and a group-writable directory is a lintian error.
find "$ROOT" -type d -exec chmod 755 {} +
find "$ROOT" -type f -perm -u+x -exec chmod 755 {} +
find "$ROOT" -type f ! -perm -u+x -exec chmod 644 {} +

# Installed-Size is in KiB, as dpkg reports it.
INSTALLED_SIZE="$(du -sk --exclude=DEBIAN "$ROOT" | cut -f1)"
# dpkg-deb rejects comment lines in the binary control file, so the comments the
# template carries for humans are stripped here.
sed -e "s|@VERSION@|$VERSION-$REVISION|g" -e "s|@INSTALLED_SIZE@|$INSTALLED_SIZE|g" \
    packaging/deb/control.in | grep -v '^#' >"$DEBIAN/control"
chmod 644 "$DEBIAN/control"

# md5sums is what `dpkg -V` uses to notice a modified file.
(cd "$ROOT" && find usr -type f -print0 | sort -z | xargs -0 md5sum) >"$DEBIAN/md5sums"
chmod 644 "$DEBIAN/md5sums"

# Same inputs, same bytes: pin every time to SOURCE_DATE_EPOCH before dpkg-deb
# packs the archive.
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    find "$STAGE" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
fi

NAME="playheadtv-client_${VERSION}-${REVISION}_amd64.deb"
dpkg-deb --build --root-owner-group -Zxz "$ROOT" "$OUT_DIR/$NAME" >/dev/null
echo "wrote $OUT_DIR/$NAME"

# The release's signed checksums file lists every artifact, so this one has to be
# in it. Same idempotent append the AppImage script does.
CHECKSUMS="$OUT_DIR/playheadtv-client-$VERSION-checksums.txt"
touch "$CHECKSUMS"
grep -v "  $NAME\$" "$CHECKSUMS" >"$CHECKSUMS.tmp" || true
(cd "$OUT_DIR" && sha256sum "$NAME") >>"$CHECKSUMS.tmp"
mv "$CHECKSUMS.tmp" "$CHECKSUMS"
cat "$CHECKSUMS"
