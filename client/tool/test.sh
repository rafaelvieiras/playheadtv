#!/usr/bin/env bash
# Runs the client's test suite with a concurrency this machine can afford.
#
# `flutter test` starts one isolate per core by default and each isolate carries
# a Flutter engine. On a many-core box the suite then peaks at tens of gigabytes,
# pushes everything else into swap and takes the whole desktop with it — the run
# does not finish sooner, because the golden tests are bound by drawing, not by
# how many workers are alive.
#
# Default 4. Override with PLAYHEADTV_TEST_CONCURRENCY. Every argument is passed
# to `flutter test`, so `tool/test.sh --plain-name guide` still works.
set -euo pipefail
cd "$(dirname "$0")/.."
exec flutter test --concurrency="${PLAYHEADTV_TEST_CONCURRENCY:-4}" "$@"
