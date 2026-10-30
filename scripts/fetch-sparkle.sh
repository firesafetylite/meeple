#!/bin/bash
# Downloads Sparkle's official SPM bundle (framework + generate_keys/sign_update)
# into Vendor/Sparkle (gitignored) and verifies the published SHA-256.
# Why not a normal SPM dependency: on this Mac `swift package resolve` hung
# indefinitely on Sparkle's binary-artifact download, while curl took seconds.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="2.10.1"
SHA256="4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
DEST="Vendor/Sparkle"
if [ -f "$DEST/.version" ] && [ "$(cat "$DEST/.version")" = "$VERSION" ]; then
  echo "Sparkle $VERSION already in $DEST"; exit 0
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl -fsSL --max-time 300 -o "$TMP/sparkle.zip" \
  "https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-for-Swift-Package-Manager.zip"
GOT="$(shasum -a 256 "$TMP/sparkle.zip" | awk '{print $1}')"
if [ "$GOT" != "$SHA256" ]; then echo "Checksum mismatch for Sparkle zip" >&2; exit 1; fi
rm -rf "$DEST.partial"; mkdir -p "$DEST.partial"
ditto -x -k "$TMP/sparkle.zip" "$DEST.partial"
rm -rf "$DEST"; mv "$DEST.partial" "$DEST"
echo "$VERSION" > "$DEST/.version"
echo "Sparkle $VERSION ready in $DEST"
