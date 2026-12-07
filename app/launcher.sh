#!/bin/bash
# ---------------------------------------------------------------------------
# Rosetta Sniffer.app - launcher (Contents/MacOS/Rosetta Sniffer)
# Checks whether the tool is relevant on this Mac and shows the options in
# native dialogs. The actual run happens in a Terminal window, because the
# sniffer asks y / n / later for each fix.
#
#   Intel Mac            -> notice: Intel Macs stop at macOS 26, Intel apps at 27.x; stop
#   Apple silicon, clean -> "nothing to do" + optional deep audit
#   Apple silicon, apps  -> list them, offer the options
#
# Files go to ~/Documents/Rosetta Sniffer (reports, installers, replaced apps).
# Author: Steve Damaske
# ---------------------------------------------------------------------------
RES="$(cd "$(dirname "$0")/../Resources" && pwd -P)"
DATA="$HOME/Documents/Rosetta Sniffer"
ENGINE="$DATA/.engine"
TITLE="Rosetta Sniffer"

as() { /usr/bin/osascript - "$@" 2>/dev/null; }   # AppleScript from stdin, args as argv

alert() { # title message buttons(comma list) default [warning] -> button pressed
  as "$@" <<'AS'
on run argv
  set AppleScript's text item delimiters to ","
  set b to text items of item 3 of argv
  if (count of argv) > 4 then
    set r to display alert (item 1 of argv) message (item 2 of argv) buttons b default button (item 4 of argv) as warning
  else
    set r to display alert (item 1 of argv) message (item 2 of argv) buttons b default button (item 4 of argv)
  end if
  return button returned of r
end run
AS
}

pick() { # title prompt ok-button item... -> chosen item, or empty if cancelled
  as "$@" <<'AS'
on run argv
  set its_items to items 4 thru -1 of argv
  set r to choose from list its_items with title (item 1 of argv) with prompt (item 2 of argv) default items {item 1 of its_items} OK button name (item 3 of argv) cancel button name "Cancel"
  if r is false then return ""
  return item 1 of r
end run
AS
}

model() {
  local m; m=$(/usr/sbin/system_profiler SPHardwareDataType 2>/dev/null | sed -n 's/^ *Model Name: //p' | head -1)
  printf '%s' "${m:-This Mac}"
}

# --------------------------------------------------------------- Intel Mac
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" != "1" ]; then
  OSV=$(sw_vers -productVersion 2>/dev/null)
  alert "This Mac has an Intel processor" \
"$(model) · macOS $OSV

Intel Macs: macOS 26 Tahoe is the last macOS they can run — macOS 27 and later install only on Apple silicon.
Intel apps: run on Apple silicon through macOS 27.x; macOS 28 is their end of life.

So this Mac can't move forward:

• No new macOS versions, and in time no new Xcode — so no building or testing for future iOS, iPadOS or macOS releases here.
• iPhone and iPad apps don't run on Intel Macs.

Your Intel apps keep working on this Mac — Rosetta only matters on Apple silicon, so there is nothing to replace here.

Run Rosetta Sniffer on your next Mac (Apple silicon) after migrating, to see which apps still need native versions." \
    "OK" "OK" warning >/dev/null
  exit 0
fi

# --------------------------------------------------------------- Apple silicon
# Work from a copy in ~/Documents, so Terminal never runs from the DMG or a
# translocated (quarantined) location that can disappear.
mkdir -p "$ENGINE" || { alert "$TITLE" "Can't create $DATA." "OK" "OK" warning >/dev/null; exit 1; }
for f in rosetta_sniffer.sh rosetta_eol_audit.sh fix_intel_homebrew.sh catalog.txt; do
  [ -f "$RES/$f" ] && /bin/cp -f "$RES/$f" "$ENGINE/$f"
done
chmod a+x "$ENGINE"/*.sh 2>/dev/null
xattr -dr com.apple.quarantine "$ENGINE" 2>/dev/null

run_in_terminal() { # script args... -> opens a Terminal window running it
  local cmd="$DATA/.run.command" q="" a
  for a in "$@"; do q="$q $(printf '%q' "$a")"; done
  {
    echo '#!/bin/bash'
    echo "export ROSETTA_SNIFFER_HOME=$(printf '%q' "$DATA")"
    echo "cd $(printf '%q' "$DATA") || exit 1"
    echo 'clear'
    echo "/bin/bash$q"
    echo 'echo; echo "Finished - you can close this window."'
    echo 'exit 0'
  } > "$cmd"
  chmod 700 "$cmd"
  /usr/bin/open -a Terminal "$cmd"
}

LIST=$(ROSETTA_SNIFFER_HOME="$DATA" /bin/bash "$ENGINE/rosetta_sniffer.sh" --list 2>/dev/null)
NAMES=$(printf '%s\n' "$LIST" | cut -f1 | grep .)
COUNT=$(printf '%s\n' "$NAMES" | grep -c .)

HAS_INTEL_BREW=0; [ -d /usr/local/Homebrew ] && HAS_INTEL_BREW=1
BREW_NOTE=""
[ "$HAS_INTEL_BREW" -eq 1 ] && BREW_NOTE="

There's also an Intel Homebrew install in /usr/local. Fix Intel Homebrew moves your taps, formulae and casks to native Homebrew, then (only if you confirm) removes the Intel one."

if [ "$COUNT" -eq 0 ]; then
  BTNS="Done,Run Deep Audit"; [ "$HAS_INTEL_BREW" -eq 1 ] && BTNS="Done,Fix Intel Homebrew,Run Deep Audit"
  b=$(alert "No Intel-only apps on this Mac" \
"Nothing in your Applications folders will stop opening when Rosetta goes away in macOS 28.

The deep audit also checks command-line tools, background helpers and plug-ins (audio, QuickLook and others).$BREW_NOTE" \
    "$BTNS" "Done")
  case "$b" in
    "Run Deep Audit") run_in_terminal "$ENGINE/rosetta_eol_audit.sh" --plugins --outdir "$DATA/reports" ;;
    "Fix Intel Homebrew") run_in_terminal "$ENGINE/fix_intel_homebrew.sh" ;;
  esac
  exit 0
fi

SHOWN=$(printf '%s\n' "$NAMES" | head -8 | paste -sd, - | sed 's/,/, /g')
[ "$COUNT" -gt 8 ] && SHOWN="$SHOWN and $((COUNT-8)) more"
ROS="Rosetta 2 is installed."
/usr/bin/arch -x86_64 /usr/bin/true >/dev/null 2>&1 || ROS="Rosetta 2 isn't installed, so these don't open right now."

O1="Find fixes, then ask me app by app (recommended)"
O2="Look up fixes only - no downloads"
O3="Find fixes and install them all"
O4="Just one app..."
O5="Deep audit - tools, helpers, plug-ins"
O6="Open the Rosetta Sniffer folder"
O7="Fix Intel Homebrew (/usr/local to /opt/homebrew)"

OPTS=("$O1" "$O2" "$O3" "$O4" "$O5" "$O6"); [ "$HAS_INTEL_BREW" -eq 1 ] && OPTS+=("$O7")
c=$(pick "$TITLE" "$COUNT Intel-only app$([ "$COUNT" -eq 1 ] || echo s) on this Mac: $SHOWN.
These stop opening on macOS 28. $ROS$BREW_NOTE

What would you like to do?" "Continue" "${OPTS[@]}")

S="$ENGINE/rosetta_sniffer.sh"
case "$c" in
  "$O1") run_in_terminal "$S" --scan ;;
  "$O2") run_in_terminal "$S" --scan --no-download ;;
  "$O3")
    b=$(alert "Install every fix without asking?" \
"Each native version found is downloaded, checked for Apple silicon code, and put in place. The old Intel apps are moved to the Rosetta Sniffer folder, never deleted." \
      "Cancel,Install All" "Cancel" warning)
    [ "$b" = "Install All" ] && run_in_terminal "$S" --scan --install ;;
  "$O4")
    set -f; IFS=$'\n'; one=$(pick "$TITLE" "Which app?" "Check It" $NAMES); unset IFS; set +f
    [ -n "$one" ] && run_in_terminal "$S" --scan --only "$one" ;;
  "$O5") run_in_terminal "$ENGINE/rosetta_eol_audit.sh" --plugins --outdir "$DATA/reports" ;;
  "$O6") /usr/bin/open "$DATA" ;;
  "$O7") run_in_terminal "$ENGINE/fix_intel_homebrew.sh" ;;
esac
exit 0
