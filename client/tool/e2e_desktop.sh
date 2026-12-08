#!/bin/bash
# Runs the desktop integration suites with a store of their own.
#
# The suites use the real `shared_preferences` plugin (it cannot be mocked under
# `integration_test -d linux`) and most start with `prefs.clear()`, so without this
# they reset the client installed on the machine: server address, device token,
# Jellyfin key, scale, fullscreen. Pointing the data and config directories at a
# temporary home keeps the machine's own files out of it. Copying the store aside
# and putting it back from inside the suite does not work -- the app writes again
# after the hook returns -- which is why the isolation is here.
#
#   tool/e2e_desktop.sh integration_test/epg_overlay_test.dart
#   tool/e2e_desktop.sh integration_test/epg_overlay_test.dart --name "the guide opens"
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"

if [ "$#" -eq 0 ]; then
  echo "usage: tool/e2e_desktop.sh <integration_test file> [flutter test args...]" >&2
  exit 2
fi

sandbox="$(mktemp -d "${TMPDIR:-/tmp}/playheadtv-e2e-XXXXXX")"
trap 'rm -rf "$sandbox"' EXIT

export XDG_DATA_HOME="$sandbox/data"
export XDG_CONFIG_HOME="$sandbox/config"
export XDG_CACHE_HOME="$sandbox/cache"
# Tells integration_test/flutter_test_config.dart that the store is a throwaway one.
export PLAYHEADTV_E2E_SANDBOX=1
mkdir -p "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME"

echo "e2e: store isolated in $sandbox"
exec fvm flutter test "$@" -d linux
