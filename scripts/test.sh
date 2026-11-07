#!/bin/bash
# macOS's /bin/bash is 3.2, so `set -o pipefail` is not assumed here. Re-exec under a modern bash when
# one is available (Homebrew), and otherwise run without pipefail rather than exiting before any work.
if [ -z "${MEEPLE_BASH_OK:-}" ] && [ -n "${BASH_VERSINFO:-}" ] && [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  for candidate in /opt/homebrew/bin/bash /usr/local/bin/bash; do
    if [ -x "$candidate" ]; then MEEPLE_BASH_OK=1 exec "$candidate" "$0" "$@"; fi
  done
fi
# Runs all unit tests. No network and no real API key needed.
set -eu
[ "${BASH_VERSINFO[0]}" -ge 4 ] && set -o pipefail
cd "$(dirname "$0")/.."
swift test "$@"
