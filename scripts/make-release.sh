#!/bin/bash
# macOS's /bin/bash is 3.2, so `set -o pipefail` is not assumed here. Re-exec under a modern bash when
# one is available (Homebrew), and otherwise run without pipefail rather than exiting before any work.
if [ -z "${MEEPLE_BASH_OK:-}" ] && [ -n "${BASH_VERSINFO:-}" ] && [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  for candidate in /opt/homebrew/bin/bash /usr/local/bin/bash; do
    if [ -x "$candidate" ]; then MEEPLE_BASH_OK=1 exec "$candidate" "$0" "$@"; fi
  done
fi
# Prepares a Sparkle release locally. It does NOT upload anything.
#   1. bumps scripts/build-number.txt
#   2. builds the ad-hoc signed app (scripts/build-app.sh)
#   3. zips it to build/release/Meeple-<version>-<build>.zip
#   4. signs the zip with Sparkle's sign_update (EdDSA key from the login Keychain, account "meeple")
#   5. writes build/release/appcast.xml; the enclosure URL is the feed's folder + the zip name
# Uploading the zip and appcast.xml is a separate, manual step.
# The feed URL comes from .feed-url.txt and is never printed.
set -eu
[ "${BASH_VERSINFO[0]}" -ge 4 ] && set -o pipefail
set +x
cd "$(dirname "$0")/.."
FEED_FILE="${MEEPLE_FEED_URL_FILE:-.feed-url.txt}"
VERSION="${MEEPLE_VERSION:-0.1.0}"
SPARKLE_BIN="Vendor/Sparkle/bin"
OUT="build/release"

[[ -f "$FEED_FILE" ]] || { echo "Missing $FEED_FILE (the private update-feed URL). Stopping." >&2; exit 1; }
./scripts/fetch-sparkle.sh >/dev/null
"$SPARKLE_BIN/generate_keys" --account meeple -p >/dev/null 2>&1 \
  || { echo "No Sparkle signing key in the login Keychain (account 'meeple'). Run: $SPARKLE_BIN/generate_keys --account meeple" >&2; exit 1; }
KEYCHAIN_PUB="$("$SPARKLE_BIN/generate_keys" --account meeple -p)"
[[ "$KEYCHAIN_PUB" == "$(tr -d '[:space:]' < scripts/sparkle-public-key.txt)" ]] \
  || { echo "The Keychain key doesn't match scripts/sparkle-public-key.txt. Stopping." >&2; exit 1; }

OLD="$(tr -d '[:space:]' < scripts/build-number.txt)"
BUILD=$((OLD + 1))
echo "$BUILD" > scripts/build-number.txt
echo "Build number $OLD → $BUILD"

MEEPLE_VERSION="$VERSION" ./scripts/build-app.sh

mkdir -p "$OUT"
ZIP_NAME="Meeple-${VERSION}-${BUILD}.zip"
rm -f "$OUT/$ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent build/Meeple.app "$OUT/$ZIP_NAME"

echo "Signing the zip. If macOS asks whether sign_update may use the Sparkle key (account \"meeple\"), enter your login password and choose Always Allow."
SIG_ATTRS="$("$SPARKLE_BIN/sign_update" --account meeple "$OUT/$ZIP_NAME")"   # sparkle:edSignature="…" length="…"
[[ "$SIG_ATTRS" == *'sparkle:edSignature="'* && "$SIG_ATTRS" == *'length="'* ]] \
  || { echo "sign_update gave unexpected output. Stopping." >&2; exit 1; }
ED_SIG="$("$SPARKLE_BIN/sign_update" --account meeple -p "$OUT/$ZIP_NAME")"
"$SPARKLE_BIN/sign_update" --account meeple --verify "$OUT/$ZIP_NAME" "$ED_SIG" >/dev/null

xml_escape() { local s="$1"; s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; s="${s//\"/&quot;}"; printf '%s' "$s"; }
FEED_URL="$(tr -d '[:space:]' < "$FEED_FILE")"
BASE="${FEED_URL%/*}"
ENCLOSURE_URL="$(xml_escape "$BASE/$ZIP_NAME")"
unset FEED_URL BASE
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

umask 077
cat > "$OUT/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Meeple</title>
    <item>
      <title>Version ${VERSION} (${BUILD})</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>${BUILD}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="${ENCLOSURE_URL}" ${SIG_ATTRS} type="application/octet-stream"/>
    </item>
  </channel>
</rss>
XML
unset ENCLOSURE_URL
xmllint --noout "$OUT/appcast.xml"

echo "Ready in $OUT/: $ZIP_NAME and appcast.xml (signature verified)."
echo "Nothing was uploaded. Uploading is a separate step."
