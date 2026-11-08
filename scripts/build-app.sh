#!/bin/bash
# macOS's /bin/bash is 3.2, so `set -o pipefail` is not assumed here. Re-exec under a modern bash when
# one is available (Homebrew), and otherwise run without pipefail rather than exiting before any work.
if [ -z "${MEEPLE_BASH_OK:-}" ] && [ -n "${BASH_VERSINFO:-}" ] && [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  for candidate in /opt/homebrew/bin/bash /usr/local/bin/bash; do
    if [ -x "$candidate" ]; then MEEPLE_BASH_OK=1 exec "$candidate" "$0" "$@"; fi
  done
fi
# Builds Meeple.app into ./build (release by default). Ad-hoc signed; no Apple Developer account needed.
#
# Sparkle settings baked into Info.plist:
#   SUFeedURL      read from .feed-url.txt (gitignored, private). Never printed. Skipped if the file is missing,
#                  in which case the app builds fine but never checks for updates.
#   SUPublicEDKey  scripts/sparkle-public-key.txt (public half; the private key stays in the login Keychain)
#   CFBundleVersion scripts/build-number.txt (bumped by scripts/make-release.sh)
set -eu
[ "${BASH_VERSINFO[0]}" -ge 4 ] && set -o pipefail
set +x   # never trace: the feed URL must not reach the terminal or logs
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
VERSION="${MEEPLE_VERSION:-0.1.0}"
BUILD_NUMBER="$(tr -d '[:space:]' < scripts/build-number.txt)"
PUBLIC_KEY="$(tr -d '[:space:]' < scripts/sparkle-public-key.txt)"
FEED_FILE="${MEEPLE_FEED_URL_FILE:-.feed-url.txt}"

./scripts/fetch-sparkle.sh >/dev/null
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Meeple"
APP="build/Meeple.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Meeple"
# SwiftPM stamps the binary with the old deployment target as its SDK version, which makes macOS use the
# old window look. Record the real SDK so the app gets the current window style (it still runs on macOS 14).
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
vtool -set-build-version macos 14.0 "$SDK_VERSION" -replace -output "$APP/Contents/MacOS/Meeple" "$APP/Contents/MacOS/Meeple"

# App icon: liquid glass icon made in Icon Composer format, compiled by actool
# into Assets.car (glass look) plus an .icns fallback.
ICON_SRC="$PWD/Resources/Icon/MeepleGlass.icon"
if [ -d "$ICON_SRC" ]; then
  ICON_OUT="$(mktemp -d)"
  xcrun actool "$ICON_SRC" --compile "$ICON_OUT" --platform macosx --minimum-deployment-target 26.0 \
    --app-icon MeepleGlass --output-partial-info-plist "$ICON_OUT/partial.plist" >/dev/null
  cp "$ICON_OUT/Assets.car" "$ICON_OUT/MeepleGlass.icns" "$APP/Contents/Resources/"
  # actool's .icns fallback (used before macOS 26) stops at 256px; build a full one (16 to 1024) from the
  # flat master that Resources/Icon/make-icon.sh renders from the mascot.
  MASTER="$PWD/Resources/Icon/AppIcon-1024.png"
  if [ -f "$MASTER" ]; then
    SET="$ICON_OUT/MeepleGlass.iconset"; mkdir -p "$SET"
    for s in 16 32 128 256 512; do
      sips -z $s $s "$MASTER" --out "$SET/icon_${s}x${s}.png" >/dev/null
      sips -z $((s * 2)) $((s * 2)) "$MASTER" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns -o "$APP/Contents/Resources/MeepleGlass.icns" "$SET"
  fi
fi
ditto Vendor/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$APP/Contents/Frameworks/Sparkle.framework"
if ! otool -l "$APP/Contents/MacOS/Meeple" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Meeple"
fi

FEED_XML=""
if [[ -f "$FEED_FILE" ]]; then
  FEED_URL="$(tr -d '[:space:]' < "$FEED_FILE")"
  FEED_URL="${FEED_URL//&/&amp;}"; FEED_URL="${FEED_URL//</&lt;}"; FEED_URL="${FEED_URL//>/&gt;}"
  FEED_XML="  <key>SUFeedURL</key><string>${FEED_URL}</string>"
  unset FEED_URL
  FEED_NOTE="update feed: set (from $FEED_FILE)"
else
  FEED_NOTE="update feed: none ($FEED_FILE missing); Check for Updates stays off"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Meeple</string>
  <key>CFBundleDisplayName</key><string>Meeple</string>
  <key>CFBundleIdentifier</key><string>app.meeple.Meeple</string>
  <key>CFBundleExecutable</key><string>Meeple</string>
  <key>CFBundleIconFile</key><string>MeepleGlass</string>
  <key>CFBundleIconName</key><string>MeepleGlass</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
${FEED_XML}
  <key>SUPublicEDKey</key><string>${PUBLIC_KEY}</string>
</dict>
</plist>
PLIST
unset FEED_XML

# Sign inside-out: Sparkle's helpers and framework first, then the app.
#
# A real signing identity, not ad-hoc. With `--sign -` macOS has nothing stable to hang a TCC grant on
# except the binary's CDHash, so every rebuild silently invalidated Meeple's Screen Recording permission
# (the toggle stayed on but capture returned "user declined"). A certificate gives the app a stable
# identity, so grants survive rebuilding.
#
# MEEPLE_SIGN_ID overrides it. Falls back to ad-hoc with a warning rather than failing the build, so the
# script still works on a machine with no certificate.
SIGN_ID="${MEEPLE_SIGN_ID:-Apple Development: isaiah.martins13@icloud.com (8S28Q4MSJW)}"
if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "$SIGN_ID"; then
  echo "warning: signing identity \"$SIGN_ID\" not found; signing ad-hoc."
  echo "         Screen Recording and other TCC grants will break on every rebuild."
  SIGN_ID="-"
fi
codesign --force --options runtime --deep --sign "$SIGN_ID" "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --options runtime --sign "$SIGN_ID" --identifier app.meeple.Meeple "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP (version $VERSION, build $BUILD_NUMBER; $FEED_NOTE)"
