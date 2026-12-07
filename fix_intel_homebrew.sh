#!/bin/bash
# ---------------------------------------------------------------------------
# fix_intel_homebrew.sh
# Moves an Intel Homebrew install (/usr/local) to native Apple silicon
# Homebrew (/opt/homebrew), then - only if you confirm - removes the Intel one.
#
#   1. reads what Intel Homebrew has: taps, formulae you installed, casks
#   2. saves a backup of those lists (and a Brewfile) to
#      ~/Documents/Rosetta Sniffer/intel_homebrew_backup_<timestamp>/
#   3. installs native Homebrew if it isn't there (official installer)
#   4. installs each tap, formula and cask with native Homebrew
#      (casks use --adopt, so apps already in /Applications are taken over,
#      not downloaded twice)
#   5. adds native Homebrew to your shell (~/.zprofile), if missing
#   6. removes Intel Homebrew with Homebrew's own uninstaller - asks first,
#      and warns if anything failed to move
#
# Every step asks before it changes anything. --dry-run shows the plan only.
#
# Author:  Steve Damaske
# Version: 1.0 (2026-12-07)
#
# Exit codes: 0 done (or nothing to do), 1 some items didn't move,
#             2 bad arguments / cancelled, 3 not an Apple silicon Mac
# ---------------------------------------------------------------------------
[ -x "$0" ] || chmod a+x "$0" 2>/dev/null

VERSION="1.0"
DRY=0; YES=0
for a in "$@"; do
  case "$a" in
    -n|--dry-run) DRY=1 ;;
    -y|--yes) YES=1 ;;
    -h|--help)
      echo "Usage: fix_intel_homebrew.sh [--dry-run] [--yes]"
      echo "  --dry-run  show what would be moved; change nothing"
      echo "  --yes      don't ask before each step (removal of Intel Homebrew still asks)"
      exit 0 ;;
    *) echo "Unknown option: $a" >&2; exit 2 ;;
  esac
done

INTEL_PREFIX=/usr/local
INTEL_REPO=/usr/local/Homebrew
INTEL_BREW=/usr/local/bin/brew; [ -x "$INTEL_BREW" ] || INTEL_BREW=/usr/local/Homebrew/bin/brew
ARM_BREW=/opt/homebrew/bin/brew
STAMP=$(date +%Y%m%d_%H%M%S)
BACKUP="${ROSETTA_SNIFFER_HOME:-$HOME/Documents/Rosetta Sniffer}/intel_homebrew_backup_$STAMP"
INSTALL_URL="https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"
UNINSTALL_URL="https://raw.githubusercontent.com/Homebrew/install/HEAD/uninstall.sh"

say()  { echo "$@"; }
hdr()  { echo ""; echo "== $*"; }
ask()  { # question -> 0 yes
  [ "$YES" -eq 1 ] && return 0
  local r; printf '%s [y/N] ' "$1" > /dev/tty; read -r r < /dev/tty || return 1
  case "$r" in y|Y|yes|YES|Yes) return 0 ;; *) return 1 ;; esac
}
confirm_yes() { # question -> 0 only if the user types yes
  local r; printf '%s\n  Type "yes" to continue (anything else cancels): ' "$1" > /dev/tty
  read -r r < /dev/tty || return 1; [ "$r" = yes ]
}
arm()   { /usr/bin/arch -arm64 "$@"; }
intel() { /usr/bin/arch -x86_64 "$@"; }

# --------------------------------------------------------------- checks
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" != "1" ]; then
  echo "This is an Intel Mac - Homebrew in /usr/local is the right one here. Nothing to fix." >&2
  exit 3
fi
if [ ! -d "$INTEL_REPO" ]; then
  say "No Intel Homebrew in $INTEL_PREFIX - nothing to fix."
  exit 0
fi
if [ "$(id -u)" -eq 0 ]; then
  echo "Run this as yourself, not with sudo - Homebrew refuses to run as root." >&2
  exit 2
fi

ROSETTA=0; intel /usr/bin/true >/dev/null 2>&1 && ROSETTA=1

say "Intel Homebrew fixer v$VERSION"
say "Moves Intel Homebrew ($INTEL_PREFIX) to native Homebrew (/opt/homebrew)."

# --------------------------------------------------------------- 1. what's there
hdr "1. Reading Intel Homebrew"
TAPS=""; FORMULAE=""; CASKS=""
if [ "$ROSETTA" -eq 1 ] && [ -x "$INTEL_BREW" ]; then
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1
  TAPS=$(intel "$INTEL_BREW" tap 2>/dev/null)
  FORMULAE=$(intel "$INTEL_BREW" leaves --installed-on-request 2>/dev/null)
  [ -n "$FORMULAE" ] || FORMULAE=$(intel "$INTEL_BREW" leaves 2>/dev/null)
  CASKS=$(intel "$INTEL_BREW" list --cask -1 2>/dev/null)
  SOURCE="Intel brew"
else
  # no Rosetta: read the folders directly (all formulae, not just the ones you asked for)
  TAPS=$(find "$INTEL_REPO/Library/Taps" -mindepth 2 -maxdepth 2 -type d 2>/dev/null | \
         sed -E 's#.*/Taps/([^/]+)/homebrew-([^/]+)$#\1/\2#' | grep -v '/Taps/')
  FORMULAE=$(ls -1 "$INTEL_PREFIX/Cellar" 2>/dev/null)
  CASKS=$(ls -1 "$INTEL_PREFIX/Caskroom" 2>/dev/null)
  SOURCE="folders (Rosetta isn't installed, so Intel brew can't run)"
fi
# the built-in taps don't need tapping on native Homebrew
TAPS=$(printf '%s\n' "$TAPS" | grep -vE '^homebrew/(core|cask)$' | grep . )
nT=$(printf '%s\n' "$TAPS" | grep -c .); nF=$(printf '%s\n' "$FORMULAE" | grep -c .); nC=$(printf '%s\n' "$CASKS" | grep -c .)
say "  Read from: $SOURCE"
say "  Taps: $nT   Formulae: $nF   Casks: $nC"
[ "$nT" -gt 0 ] && say "  taps:     $(printf '%s\n' "$TAPS" | paste -sd' ' -)"
[ "$nF" -gt 0 ] && say "  formulae: $(printf '%s\n' "$FORMULAE" | paste -sd' ' -)"
[ "$nC" -gt 0 ] && say "  casks:    $(printf '%s\n' "$CASKS" | paste -sd' ' -)"

if [ "$DRY" -eq 1 ]; then
  hdr "Dry run - nothing changed"
  [ -x "$ARM_BREW" ] && say "  Native Homebrew: installed" || say "  Native Homebrew: would be installed first"
  say "  Would back up these lists to: $BACKUP"
  say "  Would install the above with $ARM_BREW, then offer to remove Intel Homebrew."
  exit 0
fi

ask "Move these to native Homebrew?" || { say "Cancelled - nothing changed."; exit 2; }

# --------------------------------------------------------------- 2. backup
hdr "2. Backup"
mkdir -p "$BACKUP" || { echo "Can't create $BACKUP" >&2; exit 2; }
printf '%s\n' "$TAPS" > "$BACKUP/taps.txt"
printf '%s\n' "$FORMULAE" > "$BACKUP/formulae.txt"
printf '%s\n' "$CASKS" > "$BACKUP/casks.txt"
if [ "$ROSETTA" -eq 1 ] && [ -x "$INTEL_BREW" ]; then
  intel "$INTEL_BREW" bundle dump --force --file="$BACKUP/Brewfile" >/dev/null 2>&1 && say "  Brewfile saved"
fi
say "  Lists saved to $BACKUP"

# --------------------------------------------------------------- 3. native Homebrew
hdr "3. Native Homebrew"
if [ -x "$ARM_BREW" ]; then
  say "  Already installed: $(arm "$ARM_BREW" --version 2>/dev/null | head -1)"
else
  say "  Not installed yet. This runs Homebrew's official installer ($INSTALL_URL)."
  say "  It asks for your password and may install the Xcode Command Line Tools."
  ask "Install native Homebrew now?" || { say "Stopped - Intel Homebrew is untouched. Backup is in $BACKUP"; exit 2; }
  inst=$(mktemp /tmp/brew_install.XXXXXX)
  /usr/bin/curl -fsSL "$INSTALL_URL" -o "$inst" || { echo "Couldn't download the Homebrew installer." >&2; rm -f "$inst"; exit 1; }
  arm /bin/bash "$inst"; rc=$?; rm -f "$inst"
  if [ "$rc" -ne 0 ] || [ ! -x "$ARM_BREW" ]; then
    echo "Homebrew's installer didn't finish - Intel Homebrew is untouched." >&2; exit 1
  fi
fi
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1
arm "$ARM_BREW" update --quiet >/dev/null 2>&1

# --------------------------------------------------------------- 4. move everything
hdr "4. Installing with native Homebrew"
FAILED=""; OKN=0
fail() { FAILED="${FAILED}$1
"; }
while IFS= read -r t; do
  [ -n "$t" ] || continue
  if arm "$ARM_BREW" tap "$t" >/dev/null 2>&1; then say "  tap      $t  ok"; else say "  tap      $t  FAILED"; fail "tap $t"; fi
done <<EOF
$TAPS
EOF
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if arm "$ARM_BREW" list --formula "$f" >/dev/null 2>&1; then say "  formula  $f  already native"; OKN=$((OKN+1)); continue; fi
  lg="install_${f//\//_}.log"
  if arm "$ARM_BREW" install --formula "$f" >"$BACKUP/$lg" 2>&1; then
    say "  formula  $f  ok"; OKN=$((OKN+1)); rm -f "$BACKUP/$lg"
  else
    say "  formula  $f  FAILED (see $lg)"; fail "formula $f"
  fi
done <<EOF
$FORMULAE
EOF
while IFS= read -r c; do
  [ -n "$c" ] || continue
  if arm "$ARM_BREW" list --cask "$c" >/dev/null 2>&1; then say "  cask     $c  already native"; OKN=$((OKN+1)); continue; fi
  lg="install_${c//\//_}.log"
  if arm "$ARM_BREW" install --cask --adopt "$c" >"$BACKUP/$lg" 2>&1; then
    say "  cask     $c  ok"; OKN=$((OKN+1)); rm -f "$BACKUP/$lg"
  else
    say "  cask     $c  FAILED (see $lg) - the app itself stays where it is"; fail "cask $c"
  fi
done <<EOF
$CASKS
EOF
NFAIL=$(printf '%s' "$FAILED" | grep -c .)
say "  Moved: $OKN   Failed: $NFAIL"

# --------------------------------------------------------------- 5. shell PATH
hdr "5. Shell setup"
ZP="$HOME/.zprofile"
if grep -qs '/opt/homebrew/bin/brew shellenv' "$ZP"; then
  say "  ~/.zprofile already loads native Homebrew."
elif ask "Add native Homebrew to ~/.zprofile (so 'brew' means /opt/homebrew)?"; then
  [ -f "$ZP" ] && cp -p "$ZP" "$BACKUP/zprofile.before"
  printf '\n# Homebrew (Apple silicon) - added by Rosetta Sniffer\neval "$(/opt/homebrew/bin/brew shellenv)"\n' >> "$ZP"
  say "  Added. Open a new Terminal window for it to take effect."
fi

# --------------------------------------------------------------- 6. remove Intel Homebrew
hdr "6. Remove Intel Homebrew"
if [ "$NFAIL" -gt 0 ]; then
  say "  These did NOT move to native Homebrew:"
  printf '%s' "$FAILED" | sed 's/^/    - /'
  say "  Removing Intel Homebrew removes the Intel copies of these too (casks' apps stay)."
fi
say "  This runs Homebrew's own uninstaller for $INTEL_PREFIX ($UNINSTALL_URL)."
say "  It removes Intel Homebrew and the formulae it installed; it leaves normal apps in"
say "  /Applications alone. Your lists are backed up in $BACKUP."
if confirm_yes "  Remove Intel Homebrew from $INTEL_PREFIX now?"; then
  un=$(mktemp /tmp/brew_uninstall.XXXXXX)
  if /usr/bin/curl -fsSL "$UNINSTALL_URL" -o "$un"; then
    /bin/bash "$un" --path="$INTEL_PREFIX" --force; rc=$?
    rm -f "$un"
    if [ "$rc" -eq 0 ] && [ ! -d "$INTEL_REPO" ]; then
      say "  Intel Homebrew removed."
    else
      say "  The uninstaller didn't finish cleanly - see its messages above."
    fi
  else
    rm -f "$un"; say "  Couldn't download the uninstaller - Intel Homebrew left in place."
  fi
else
  say "  Left in place. Run this again any time to remove it."
fi

hdr "Done"
say "  Backup: $BACKUP"
say "  Re-run the deep audit to confirm /usr/local is clean."
[ "$NFAIL" -gt 0 ] && exit 1
exit 0
