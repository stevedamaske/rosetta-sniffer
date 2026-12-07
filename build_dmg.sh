#!/bin/bash
# ---------------------------------------------------------------------------
# build_dmg.sh - builds "Rosetta Sniffer.app" and dist/Rosetta_Sniffer_<version>.dmg
# Run on a Mac (needs hdiutil). Usage: ./build_dmg.sh [--app-only]
# Author: Steve Damaske
# ---------------------------------------------------------------------------
[ -x "$0" ] || chmod a+x "$0" 2>/dev/null
set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd -P)"
VER=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$SRC/rosetta_sniffer.sh")
DIST="$SRC/dist"; NAME="Rosetta Sniffer"
STAGE=$(mktemp -d /tmp/rosetta_sniffer_dmg.XXXXXX); trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"

echo "Building $NAME $VER"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$DIST"
sed "s/__VERSION__/$VER/g" "$SRC/app/Info.plist" > "$APP/Contents/Info.plist"
/usr/bin/plutil -lint "$APP/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$SRC/app/launcher.sh" "$APP/Contents/MacOS/$NAME"
cp "$SRC/app/AppIcon.icns" "$SRC/rosetta_sniffer.sh" "$SRC/rosetta_eol_audit.sh" "$SRC/fix_intel_homebrew.sh" "$SRC/catalog.txt" "$APP/Contents/Resources/"
chmod 755 "$APP/Contents/MacOS/$NAME" "$APP/Contents/Resources/"*.sh
xattr -cr "$APP"
# ad-hoc signature keeps the bundle sealed; it is not a Developer ID / notarization
/usr/bin/codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "  (ad-hoc signing skipped)"

if [ "${1:-}" = "--app-only" ]; then
  rm -rf "$DIST/$NAME.app"; ditto "$APP" "$DIST/$NAME.app"
  echo "App: $DIST/$NAME.app"; exit 0
fi

cp "$SRC/app/Read_Me_First.txt" "$STAGE/Read Me First.txt"
ln -s /Applications "$STAGE/Applications"
DMG="$DIST/Rosetta_Sniffer_$VER.dmg"
hdiutil create -quiet -ov -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ \
  -format UDZO -imagekey zlib-level=9 "$DMG"
hdiutil verify -quiet "$DMG"
echo "DMG: $DMG ($(du -h "$DMG" | cut -f1))"
