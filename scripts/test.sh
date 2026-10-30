#!/usr/bin/env bash
# Runs all unit tests. No network and no real API key needed.
set -euo pipefail
cd "$(dirname "$0")/.."
swift test "$@"
