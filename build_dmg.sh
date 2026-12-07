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
mkdir -p "$DIST"
# The app is an AppleScript applet so it can receive rosettasniffer:// links
# (the report's Run buttons); all the work happens in Resources/launcher.sh.
cat > "$STAGE/main.applescript" <<'AS'
on run
	set l to POSIX path of (path to resource "launcher.sh")
	do shell script "/bin/bash " & quoted form of l & " >/dev/null 2>&1 &"
end run

on open location theURL
	set l to POSIX path of (path to resource "launcher.sh")
	do shell script "/bin/bash " & quoted form of l & " --url " & quoted form of theURL & " >/dev/null 2>&1 &"
end open location
AS
/usr/bin/osacompile -o "$APP" "$STAGE/main.applescript"
rm -f "$STAGE/main.applescript"
R="$APP/Contents/Resources"
cp "$SRC/app/launcher.sh" "$R/launcher.sh"
cp "$SRC/app/AppIcon.icns" "$SRC/rosetta_sniffer.sh" "$SRC/rosetta_eol_audit.sh" "$SRC/fix_intel_homebrew.sh" "$SRC/catalog.txt" "$R/"
rm -f "$R/applet.icns"
chmod 755 "$R/"*.sh

PB=/usr/libexec/PlistBuddy; PL="$APP/Contents/Info.plist"
pset() { $PB -c "Set :$1 $2" "$PL" 2>/dev/null || $PB -c "Add :$1 string $2" "$PL"; }
pset CFBundleName "$NAME"
pset CFBundleDisplayName "$NAME"
pset CFBundleIdentifier com.stevedamaske.rosetta-sniffer
pset CFBundleShortVersionString "$VER"
pset CFBundleVersion "$VER"
pset CFBundleIconFile AppIcon
pset LSMinimumSystemVersion 11.0
pset LSApplicationCategoryType public.app-category.utilities
pset NSHumanReadableCopyright "Steve Damaske - https://github.com/stevedamaske/rosetta-sniffer"
$PB -c "Delete :CFBundleURLTypes" "$PL" 2>/dev/null || true
$PB -c "Add :CFBundleURLTypes array" \
    -c "Add :CFBundleURLTypes:0 dict" \
    -c "Add :CFBundleURLTypes:0:CFBundleURLName string com.stevedamaske.rosetta-sniffer" \
    -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes array" \
    -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string rosettasniffer" "$PL"
/usr/bin/plutil -lint "$PL" >/dev/null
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
