#!/bin/bash
# ---------------------------------------------------------------------------
# Rosetta Sniffer.app - launcher (Contents/Resources/launcher.sh)
# The app is a small AppleScript applet that calls this script:
#   - on launch: check whether the tool applies to this Mac, show the options in
#     native dialogs, then run the chosen task in a Terminal window (the sniffer
#     asks y / n / later for each fix)
#   - on a rosettasniffer://run/<token> link (the report's blue buttons): look up
#     the action the scan saved under that token, show exactly what will run, and
#     run it in Terminal only if you click Run
#
#   Intel Mac            -> notice: Intel Macs stop at macOS 26, Intel apps at 27.x; stop
#   Apple silicon, clean -> "nothing to do" + optional deep audit
#   Apple silicon, apps  -> list them, offer the options
#
# Files go to ~/Documents/Rosetta Sniffer (reports, installers, replaced apps).
# Author: Steve Damaske
# ---------------------------------------------------------------------------
RES="$(cd "$(dirname "$0")" && pwd -P)"
[ -f "$RES/rosetta_sniffer.sh" ] || RES="$(cd "$(dirname "$0")/../Resources" 2>/dev/null && pwd -P)"
ACTDIR="$HOME/Library/Application Support/Rosetta Sniffer/actions"
TEST="${ROSETTA_SNIFFER_TEST:-0}"   # 1 = print instead of showing dialogs / opening Terminal (CI)
DATA="$HOME/Documents/Rosetta Sniffer"
ENGINE="$DATA/.engine"
TITLE="Rosetta Sniffer"

as() { /usr/bin/osascript - "$@" 2>/dev/null; }   # AppleScript from stdin, args as argv

alert() { # title message buttons(comma list) default [warning] -> button pressed
  if [ "$TEST" = 1 ]; then printf 'ALERT: %s\n%s\n' "$1" "$2" >&2; printf '%s' "${TEST_BUTTON:-$4}"; return; fi
  as "$@" <<'AS'
on run argv
  activate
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
  activate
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

# Terminal windows the app opens close themselves when the run ends normally:
# a 15-second countdown (any key keeps the window), then the window closes.
# A run that ends with an error stays open so you can read it.
terminal_epilogue() { # exit codes that count as "normal"
  cat <<EOF
rc=\$?
echo
case " $1 " in
  *" \$rc "*)
    printf 'Finished. This window closes in 15 seconds - press any key to keep it open. '
    if read -r -s -n 1 -t 15 _k; then echo; echo "Keeping this window open."; exit \$rc; fi
    echo
    T=\$(tty)
    # closer: waits a moment for this shell to exit, then closes the window on this tty.
    # It runs in its own session (setsid via perl) and ignores hangups, so it isn't
    # killed when the shell exits and Terminal doesn't see it as a running process.
    CLOSE=(/usr/bin/osascript -e 'on run argv' -e 'delay 1' -e 'tell application "Terminal"' -e 'repeat with w in windows' \\
      -e 'try' -e 'if tty of selected tab of w is item 1 of argv then close w saving no' -e 'end try' \\
      -e 'end repeat' -e 'end tell' -e 'end run' "\$T")
    trap '' HUP   # inherited by the closer, so the shell exiting can't kill it before it detaches
    if [ -x /usr/bin/perl ]; then
      nohup /usr/bin/perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' -- "\${CLOSE[@]}" </dev/null >/dev/null 2>&1 &
    else
      nohup "\${CLOSE[@]}" </dev/null >/dev/null 2>&1 &
    fi
    sleep 0.3
    exit 0 ;;
  *) echo "Finished with a problem (exit code \$rc) - this window stays open so you can read it." ;;
esac
exit \$rc
EOF
}
write_command() { # command-line normal-exit-codes -> opens it in a new Terminal window
  local cmd
  if [ "$TEST" = 1 ]; then printf 'WOULD RUN: %s\n' "$1"; return; fi
  # tidy up launch files older than a day (each one also deletes itself when it starts)
  find "$DATA" -maxdepth 1 -name '.run_*.command' -mtime +1 -delete 2>/dev/null
  cmd="$DATA/.run_$(date +%s)_$$.command"
  {
    echo '#!/bin/bash'
    echo '/bin/rm -f -- "$0"'
    echo "cd $(printf '%q' "$DATA") || exit 1"
    echo 'clear'
    printf '%s\n' "$1"
    terminal_epilogue "$2"
  } > "$cmd"
  chmod 700 "$cmd"
  /usr/bin/open -a Terminal "$cmd"
}
ok_codes() { # sniffer/audit: exit 1 = "Intel items found", 4 = "quit from the menu" - both normal
  case "$1" in *rosetta_sniffer.sh*|*rosetta_eol_audit.sh*) echo "0 1 4" ;; *) echo "0" ;; esac
}
run_in_terminal() { # script args... -> opens a Terminal window running it
  local q="" a
  for a in "$@"; do q="$q $(printf '%q' "$a")"; done
  write_command "env ROSETTA_SNIFFER_HOME=$(printf '%q' "$DATA") /bin/bash$q" "$(ok_codes "$1")"
}
run_line_in_terminal() { # already-quoted command line -> opens a Terminal window running it
  write_command "$1" "$(ok_codes "$1")"
}

# --------------------------------------------------------------- report buttons
# rosettasniffer://run/<32 hex> - the token names an action file written by the
# scan (mode 600, in a 700 folder). Links can't carry commands, only tokens.
if [ "${1:-}" = "--url" ]; then
  u="${2:-}"; tok="${u#rosettasniffer://run/}"; tok="${tok%%[/?#]*}"
  case "$tok" in
    *[!0-9a-f]*|"") alert "$TITLE" "That link isn't a Rosetta Sniffer action." "OK" "OK" warning >/dev/null; exit 1 ;;
  esac
  if [ "${#tok}" -ne 32 ]; then alert "$TITLE" "That link isn't a Rosetta Sniffer action." "OK" "OK" warning >/dev/null; exit 1; fi
  f="$ACTDIR/$tok.action"
  if [ ! -f "$f" ] || [ ! -O "$f" ] || [ -L "$f" ]; then
    alert "This button has expired" "Buttons work for 14 days after the report was made. Run Rosetta Sniffer again for a fresh report." "OK" "OK" >/dev/null
    exit 1
  fi
  label=$(sed -n 1p "$f"); desc=$(sed -n 2p "$f"); line=$(sed -n 3p "$f")
  [ -n "$line" ] || exit 1
  b=$(alert "$label" "$desc

This opens Terminal and runs:
$line" "Cancel,Run" "Run")
  [ "$b" = "Run" ] && run_line_in_terminal "$line"
  exit 0
fi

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
