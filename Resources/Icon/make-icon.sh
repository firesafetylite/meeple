#!/usr/bin/env bash
# Regenerates the app icon from the mascot (MascotFace in MeepleUI), so the icon and the in-app
# mascot are drawn by the same code. Writes:
#   AppIcon-1024.png                  flat master (dark macOS tile, lavender face)
#   MeepleGlass.icon/Assets/head.png  Icon Composer layer: the lavender head (glass)
#   MeepleGlass.icon/Assets/face.png  Icon Composer layer: the navy face (not glass)
# scripts/build-app.sh compiles MeepleGlass.icon with actool into Assets.car + MeepleGlass.icns.
set -euo pipefail
cd "$(dirname "$0")/../.."
swift test --filter MeepleUITests.MeepleUITests/testRenderAppIcon >/dev/null
OUT=/tmp/meeple-faces/icon
cp "$OUT/AppIcon-1024.png" Resources/Icon/AppIcon-1024.png
cp "$OUT/head.png" Resources/Icon/MeepleGlass.icon/Assets/head.png
cp "$OUT/face.png" Resources/Icon/MeepleGlass.icon/Assets/face.png
echo "Icon updated from MascotFace"
