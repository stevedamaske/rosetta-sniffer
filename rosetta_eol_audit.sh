#!/bin/bash
# ---------------------------------------------------------------------------
# rosetta_eol_audit.sh
# Finds Intel-only (Rosetta-dependent) software on a Mac and checks whether the
# developer has shipped a native Apple silicon build.
#
# Author:  Steve Damaske
# Version: 1.1 (2026-12-07)
#
# Read-only against the system: nothing is installed, removed or changed.
# With --probe it downloads vendor update files to a temp folder, inspects the
# binaries without running them, and deletes them again.
#
# Exit codes (usable as an MDM detection / compliance result):
#   0  no Intel-only items found
#   1  Intel-only items found
#   2  bad arguments
#   3  this Mac is Intel hardware (cannot run macOS 27 or later)
# ---------------------------------------------------------------------------
[ -x "$0" ] || chmod a+x "$0" 2>/dev/null

VERSION="1.1"
OFFLINE=0; PROBE=0; PLUGINS=0; VERBOSE=0; OUTDIR=""; OPEN=auto; BROWSE=0
ORIG_ARGS=("$@")
SELF="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"
HERE="$(cd "$(dirname "$0")" && pwd -P)"
SNIFF="$HERE/rosetta_sniffer.sh"; FIXER="$HERE/fix_intel_homebrew.sh"

usage() {
cat <<'EOF'
Usage: rosetta_eol_audit.sh [options]

  --offline     Inventory only; skip every online lookup
  --probe       Download newer builds found online and check their architecture
                (slower, but tells you for certain whether the update is native)
  --plugins     Also scan audio, QuickLook, Spotlight, PreferencePane and
                screen-saver plug-ins (can be a long list)
  --outdir DIR  Where to write the report (default: ~/Desktop, or
                /Library/Logs/RosettaEOLAudit when run as root)
  --browse      Look through the last results item by item (details, links, fixes)
  --no-open     Don't open the HTML report in the browser when done (it opens
                by default, except when run as root or from a script)
  -v, --verbose Show native items as they are checked
  -h, --help    This help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --offline) OFFLINE=1 ;;
    --probe) PROBE=1 ;;
    --plugins) PLUGINS=1 ;;
    -v|--verbose) VERBOSE=1 ;;
    --outdir) shift; OUTDIR="${1:-}" ;;
    --no-open) OPEN=0 ;;
    --browse) BROWSE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# --------------------------------------------------------------- environment
OS_VER=$(sw_vers -productVersion 2>/dev/null)
OS_MAJOR=${OS_VER%%.*}
HOST=$(scutil --get LocalHostName 2>/dev/null || hostname -s)
STAMP=$(date +%Y%m%d_%H%M%S)
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = "1" ]; then HW="arm64"; else HW="x86_64"; fi
CHIP=$(sysctl -n machdep.cpu.brand_string 2>/dev/null)

ROSETTA="not installed"
if [ -e /Library/Apple/usr/share/rosetta/rosetta ] || [ -e /Library/Apple/usr/libexec/oah/libRosettaRuntime ] || /usr/bin/pgrep -q oahd 2>/dev/null; then
  ROSETTA="installed"
fi

if [ -z "$OUTDIR" ]; then
  if [ "$(id -u)" -eq 0 ]; then OUTDIR="/Library/Logs/RosettaEOLAudit"; else OUTDIR="$HOME/Desktop"; fi
fi
mkdir -p "$OUTDIR" || { echo "Cannot create $OUTDIR" >&2; exit 2; }
CSV="$OUTDIR/Rosetta_EOL_Audit_${HOST}_${STAMP}.csv"
TXT="$OUTDIR/Rosetta_EOL_Audit_${HOST}_${STAMP}.txt"
HTML="$OUTDIR/Rosetta_EOL_Audit_${HOST}_${STAMP}.html"

CACHE_DIR="${HOME:-/tmp}/Library/Caches/rosetta_eol_audit"
[ "$(id -u)" -eq 0 ] && CACHE_DIR="/Library/Caches/rosetta_eol_audit"
mkdir -p "$CACHE_DIR" 2>/dev/null || CACHE_DIR=$(mktemp -d /tmp/rosetta_eol_cache.XXXXXX)

WORK=$(mktemp -d /tmp/rosetta_eol.XXXXXX)
cleanup() {
  for m in "$WORK"/probe.*/mnt; do
    [ -d "$m" ] && hdiutil detach -quiet -force "$m" >/dev/null 2>&1
  done
  rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

JQ=$(command -v jq 2>/dev/null)
if [ "$OFFLINE" -eq 0 ] && [ -z "$JQ" ]; then
  echo "Note: jq not found - App Store and Homebrew lookups will be skipped (macOS 15+ ships /usr/bin/jq)." >&2
fi

case "$HW" in
  x86_64) OS_NOTE="This is an Intel Mac. macOS 27 and later do not install on Intel hardware, so these apps keep running here; the list shows what would need a native build after a move to Apple silicon." ;;
  *)
    if [ "${OS_MAJOR:-0}" -le 26 ]; then
      OS_NOTE="Rosetta still works on macOS 27. Intel-only items stop launching on macOS 28 (expected fall 2027). Upgrading to 27 removes Rosetta; reinstall it with: softwareupdate --install-rosetta --agree-to-license"
    elif [ "$OS_MAJOR" -eq 27 ]; then
      OS_NOTE="macOS 27 is the last release with general Rosetta support. On macOS 28 Intel-only apps will not open (Apple keeps a limited Rosetta only for certain older games)."
    else
      OS_NOTE="General Rosetta support has ended on this macOS version; Intel-only items listed here most likely no longer launch."
    fi ;;
esac

# --------------------------------------------------------------- helpers
# open a file in the user's default web browser (not whatever app owns .html)
open_in_browser() {
  local f="$1" u bid lsp
  u=$(stat -f %Su /dev/console 2>/dev/null); [ -n "$u" ] || u=$(id -un)
  lsp="$(eval echo "~$u")/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist"
  if [ -f "$lsp" ] && command -v jq >/dev/null 2>&1; then
    bid=$(/usr/bin/plutil -convert json -o - "$lsp" 2>/dev/null | \
      jq -r '[.LSHandlers[]? | select(.LSHandlerURLScheme=="https" or .LSHandlerURLScheme=="http") | .LSHandlerRoleAll // empty][0] // empty' 2>/dev/null)
  fi
  if [ -n "$bid" ] && open -b "$bid" "$f" >/dev/null 2>&1; then return 0; fi
  open -b com.apple.Safari "$f" >/dev/null 2>&1 || open "$f" >/dev/null 2>&1
}
say()  { echo "$@"; }
vsay() { [ "$VERBOSE" -eq 1 ] && echo "$@"; }

pl() { /usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null; }

fetch() { # url [timeout]
  /usr/bin/curl -fsSL --max-time "${2:-20}" -A "rosetta_eol_audit/$VERSION" "$1" 2>/dev/null
}

macho_arch() { # file -> arm | intel | legacy32 | none
  local f="$1" info
  [ -f "$f" ] || { echo none; return; }
  info=$(/usr/bin/file -b "$f" 2>/dev/null)
  case "$info" in *Mach-O*) ;; *) echo none; return ;; esac
  case "$info" in
    *arm64*) echo arm ;;
    *x86_64*) echo intel ;;
    *i386*|*ppc*) echo legacy32 ;;
    *) echo none ;;
  esac
}

bundle_plist() {
  if [ -f "$1/Contents/Info.plist" ]; then echo "$1/Contents/Info.plist"
  elif [ -f "$1/Info.plist" ]; then echo "$1/Info.plist"; fi
}

bundle_exe() {
  local b="$1" ip e
  ip=$(bundle_plist "$b"); [ -n "$ip" ] || return 1
  e=$(pl "$ip" CFBundleExecutable); [ -n "$e" ] || return 1
  if [ -f "$b/Contents/MacOS/$e" ]; then echo "$b/Contents/MacOS/$e"
  elif [ -f "$b/$e" ]; then echo "$b/$e"
  else return 1; fi
}

ver_clean() { printf '%s' "$1" | sed -E 's/[ (].*$//; s/,.*$//'; }

ver_gt() { # true if $1 > $2
  local a b
  a=$(ver_clean "$1"); b=$(ver_clean "$2")
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ] && \
    [ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -1)" = "$a" ]
}

csvq() { printf '"%s"' "$(printf '%s' "$1" | sed 's/"/""/g')"; }

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

slugify() { lower "$1" | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'; }

# ---------------------------------------------------------------- report UI + actions
# Run buttons in the HTML report use rosettasniffer://run/<token> links. The token
# names a file in ACTDIR that this script wrote; the Rosetta Sniffer app reads it,
# shows exactly what will run, and runs it in Terminal only if you click Run.
# The command itself is never in the link, so a web page can't make one up.
ACTDIR="$HOME/Library/Application Support/Rosetta Sniffer/actions"
ACTIONS=1; [ "$(id -u)" -eq 0 ] && ACTIONS=0
new_action() { # label description command... -> token (empty if actions are off)
  [ "$ACTIONS" -eq 1 ] || return 0
  local tok f lbl="$1" desc="$2"; shift 2
  mkdir -p "$ACTDIR" 2>/dev/null && chmod 700 "$ACTDIR" 2>/dev/null || return 0
  tok=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  f="$ACTDIR/$tok.action"
  ( umask 077; { printf '%s\n' "$lbl"; printf '%s\n' "$desc"; printf '%q ' "$@"; echo; } > "$f" ) || return 0
  printf '%s' "$tok"
}
prune_actions() { [ -d "$ACTDIR" ] && find "$ACTDIR" -name '*.action' -mtime +14 -exec rm -f {} + 2>/dev/null; }
run_button() { # label token tooltip -> html
  [ -n "$2" ] || return 0
  printf '<a class="run" href="rosettasniffer://run/%s" title="%s">%s</a>' "$2" "$(html "$3")" "$(html "$1")"
}
copy_button() { # text [label]
  [ -n "$1" ] || return 0
  printf '<button class="cp" type="button" data-copy="%s" title="%s">%s</button>' "$(html "$1")" "$(html "$1")" "$(html "${2:-Copy}")"
}
chip() { # filter-group value label count
  printf '<button class="chip" type="button" data-g="%s" data-v="%s">%s <span>%s</span></button>' "$1" "$(html "$2")" "$(html "$3")" "$4"
}

ui_assets() { # CSS + JS for search, filters, copy (shared by both reports)
cat <<'UIEOF'
<style>
.bar{position:sticky;top:0;z-index:5;background:rgba(255,255,255,.94);backdrop-filter:blur(8px);-webkit-backdrop-filter:blur(8px);padding:10px 0 8px;margin:0 0 6px;border-bottom:1px solid #e5e5ea}
.bar .row1{display:flex;gap:10px;align-items:center;flex-wrap:wrap;justify-content:center}
#q{flex:1 1 320px;max-width:560px;font:inherit;padding:8px 12px;border:1px solid #c7c7cc;border-radius:9px;background:#fff;color:inherit}
#cnt{color:#6e6e73;font-size:.9em;min-width:120px;text-align:center}
.chips{display:flex;gap:6px;flex-wrap:wrap;justify-content:center;margin-top:8px}
.chip{font:inherit;font-size:.85em;border:1px solid #c7c7cc;background:transparent;color:inherit;border-radius:999px;padding:3px 11px;cursor:pointer}
.chip span{color:#6e6e73}.chip.on{background:#0071e3;border-color:#0071e3;color:#fff}.chip.on span{color:#dbe9ff}
.gl{font-size:.75em;color:#6e6e73;text-transform:uppercase;letter-spacing:.05em;align-self:center;margin-right:2px}
.acts{display:flex;gap:8px;flex-wrap:wrap;justify-content:center;margin:0 0 18px}
a.run,button.cp,.acts a{display:inline-block;font:inherit;font-size:.88em;text-decoration:none;border-radius:8px;padding:4px 10px;margin:0 4px 4px 0;cursor:pointer}
a.run,.acts a.run{background:#0071e3;color:#fff!important;border:1px solid #0071e3}
a.run:hover{background:#0077ed}
button.cp{background:transparent;border:1px solid #c7c7cc;color:inherit}
button.cp.done{border-color:#1a7f37;color:#1a7f37}
td.l a.run{display:inline-block;white-space:nowrap}
.hint{color:#6e6e73;font-size:.82em;text-align:center;margin:-10px 0 18px}
tr.hide,section.hide{display:none}
mark{background:#ffe58a;color:inherit;border-radius:2px}
@media (prefers-color-scheme:dark){.bar{background:rgba(28,28,30,.94);border-color:#3a3a3c}#q{background:#2c2c2e;border-color:#48484a}.chip{border-color:#48484a}.chip span,#cnt,.gl,.hint{color:#a1a1a6}button.cp{border-color:#48484a}mark{background:#6b5a12}}
</style>
<script>
document.addEventListener('DOMContentLoaded',function(){
  var q=document.getElementById('q'), rows=[].slice.call(document.querySelectorAll('tr.it')),
      secs=[].slice.call(document.querySelectorAll('section.sec')), cnt=document.getElementById('cnt'),
      chips=[].slice.call(document.querySelectorAll('.chip'));
  function on(g){return chips.filter(function(c){return c.dataset.g===g&&c.classList.contains('on')}).map(function(c){return c.dataset.v})}
  function apply(){
    var t=(q&&q.value||'').toLowerCase().trim(), st=on('status'), kd=on('kind'), shown=0;
    rows.forEach(function(r){
      var ok=(!t||r.textContent.toLowerCase().indexOf(t)>=0)&&(!st.length||st.indexOf(r.dataset.status)>=0)&&(!kd.length||kd.indexOf(r.dataset.kind)>=0);
      r.classList.toggle('hide',!ok); if(ok)shown++;
    });
    secs.forEach(function(s){s.classList.toggle('hide',!s.querySelector('tr.it:not(.hide)'))});
    if(cnt)cnt.textContent=(shown===rows.length?'All ':'Showing '+shown+' of ')+rows.length+' item'+(rows.length===1?'':'s');
    try{history.replaceState(null,'',t?'#q='+encodeURIComponent(t):location.pathname)}catch(e){}
  }
  if(q){q.addEventListener('input',apply);
    var m=location.hash.match(/^#q=(.*)$/); if(m){try{q.value=decodeURIComponent(m[1])}catch(e){}}
    document.addEventListener('keydown',function(e){if(e.key==='/'&&document.activeElement!==q){e.preventDefault();q.focus()}else if(e.key==='Escape'&&document.activeElement===q){q.value='';apply()}});}
  chips.forEach(function(c){c.addEventListener('click',function(){c.classList.toggle('on');apply()})});
  function copy(text,btn){
    function done(){var o=btn.textContent;btn.textContent='Copied';btn.classList.add('done');setTimeout(function(){btn.textContent=o;btn.classList.remove('done')},1400)}
    if(navigator.clipboard&&window.isSecureContext){navigator.clipboard.writeText(text).then(done,fallback)}else{fallback()}
    function fallback(){var a=document.createElement('textarea');a.value=text;a.style.position='fixed';a.style.opacity='0';document.body.appendChild(a);a.select();try{document.execCommand('copy');done()}catch(e){prompt('Copy this:',text)}document.body.removeChild(a)}
  }
  document.querySelectorAll('button.cp').forEach(function(b){b.addEventListener('click',function(){copy(b.dataset.copy,b)})});
  apply();
});
</script>
UIEOF
}

# ---------------------------------------------------------------- Terminal browse helpers
menu_read() { printf '%s' "$1" > /dev/tty; read -r REPLY < /dev/tty || REPLY=q; REPLY=$(printf '%s' "$REPLY" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'); }
wrap() { printf '%s\n' "$1" | fold -s -w "${2:-92}" | sed "s/^/${3:-             }/"; }
pick_link() { # space-separated links -> opens one (asks which if several)
  local n=0 l
  for l in $1; do n=$((n+1)); done
  [ "$n" -eq 0 ] && { echo "    No links for this one."; return; }
  if [ "$n" -eq 1 ]; then open "$1" >/dev/null 2>&1; echo "    Opened $1"; return; fi
  n=0; for l in $1; do n=$((n+1)); echo "     $n) $l"; done
  menu_read "    Which link? "
  n=0; for l in $1; do n=$((n+1)); [ "$REPLY" = "$n" ] && { open "$l" >/dev/null 2>&1; echo "    Opened $l"; return; }; done
  echo "    Skipped."
}
copy_text() { printf '%s' "$1" | pbcopy 2>/dev/null && echo "    Copied: $1"; }

html() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
US=$(printf '\037')
STATUSES="NATIVE_AVAILABLE NATIVE_REPORTED UPDATE_AVAILABLE LATEST_STILL_INTEL NO_SOURCE_FOUND ALREADY_BROKEN"
audit_title() {
  case "$1" in
    NATIVE_AVAILABLE)   echo "Native build available - update" ;;
    NATIVE_REPORTED)    echo "Reported native by DoesItARM - update" ;;
    UPDATE_AVAILABLE)   echo "Newer version exists, architecture not checked" ;;
    LATEST_STILL_INTEL) echo "Newest release is still Intel-only - replace or contact the developer" ;;
    NO_SOURCE_FOUND)    echo "No update channel found - check manually" ;;
    ALREADY_BROKEN)     echo "32-bit only - already doesn't run" ;;
  esac
}
audit_short() {
  case "$1" in
    NATIVE_AVAILABLE) echo "native available" ;; NATIVE_REPORTED) echo "native reported" ;;
    UPDATE_AVAILABLE) echo "update (unchecked)" ;; LATEST_STILL_INTEL) echo "still Intel-only" ;;
    NO_SOURCE_FOUND) echo "no source found" ;; ALREADY_BROKEN) echo "32-bit, broken" ;;
  esac
}
fix_cmd() { printf '%s' "$1" | grep -oE '(/opt/homebrew/bin/)?brew install( --cask)? [A-Za-z0-9@._+/-]+' | head -1; }
brew_formula() { # action text -> formula, only for "Reinstall with /opt/homebrew/bin/brew install X"
  printf '%s' "$1" | grep -oE '/opt/homebrew/bin/brew install [A-Za-z0-9@._+/-]+' | head -1 | awk '{print $3}'
}

audit_item_view() { # line index total -> 0 back, 1 quit
  local st kind name ver path dev action link notes cmd formula
  IFS="$US" read -r st kind name ver path dev action link notes <<EOF
$1
EOF
  cmd=$(fix_cmd "$action"); formula=$(brew_formula "$action")
  while :; do
    echo ""
    echo "  ----------------------------------------------------------------------"
    echo "  [$2/$3] $name${ver:+ $ver}   ($kind)"
    echo "  ----------------------------------------------------------------------"
    echo "  Status:     $(audit_title "$st")"
    echo "  Location:   $path$([ -e "$path" ] || echo '   (no longer there)')"
    [ -n "$dev" ] && echo "  Developer:  $dev"
    [ -n "$action" ] && { echo "  What to do:"; wrap "$action" 84 "              "; }
    [ -n "$notes" ] && { echo "  Notes:"; wrap "$notes" 84 "              "; }
    [ -n "$link" ] && echo "  Link:       $link"
    echo ""
    [ "$kind" = app ] && [ -f "$SNIFF" ] && echo "   n) Find and install a native version (Rosetta Sniffer - asks before installing)"
    [ -n "$formula" ] && [ -x /opt/homebrew/bin/brew ] && echo "   r) Reinstall it with native Homebrew now (brew install $formula)"
    [ -n "$link" ] && echo "   o) Open the link"
    echo "   f) Show in Finder          c) Copy $([ -n "$cmd" ] && echo "the command" || echo "the path")"
    echo "   Enter) Back to the list    q) Quit"
    menu_read "  Choose: "
    case "$(lower "$REPLY")" in
      n) [ "$kind" = app ] && [ -f "$SNIFF" ] && /bin/bash "$SNIFF" --scan --only "$name" ;;
      r) if [ -n "$formula" ] && [ -x /opt/homebrew/bin/brew ]; then
           menu_read "    Run /opt/homebrew/bin/brew install $formula now? [y/N] "
           case "$(lower "$REPLY")" in y|yes) /usr/bin/arch -arm64 /opt/homebrew/bin/brew install "$formula" ;; *) echo "    Skipped." ;; esac
         fi ;;
      o) [ -n "$link" ] && open "$link" >/dev/null 2>&1 && echo "    Opened $link" ;;
      f) if [ -e "$path" ]; then open -R "$path"; else open "$(dirname "$path")" 2>/dev/null; fi ;;
      c) copy_text "${cmd:-$path}" ;;
      ""|b|back) return 0 ;;
      q|quit) return 1 ;;
      *) echo "    Type one of the letters above." ;;
    esac
  done
}
audit_browse() { # .dat file
  local f="$1" total i st kind name ver
  total=$(grep -c . "$f" 2>/dev/null)
  [ "${total:-0}" -gt 0 ] || { echo "  Nothing to browse - no Intel-only items in these results."; return 0; }
  while :; do
    echo ""; echo "  Results: $total Intel-only item$([ "$total" -eq 1 ] || echo s)"
    i=0
    while IFS="$US" read -r st kind name ver _; do
      i=$((i+1)); printf '  %3d) %-34.34s %-11.11s %-12.12s %s\n' "$i" "$name" "$kind" "$ver" "$(audit_short "$st")"
    done < "$f"
    menu_read "
  Number to open (Enter or q to finish): "
    case "$REPLY" in ""|q|Q) return 0 ;; esac
    case "$REPLY" in *[!0-9]*) echo "  Type a number from the list."; continue ;; esac
    if [ "$REPLY" -lt 1 ] || [ "$REPLY" -gt "$total" ]; then echo "  Pick 1-$total."; continue; fi
    audit_item_view "$(sed -n "${REPLY}p" "$f")" "$REPLY" "$total" || return 0
  done
}
if [ "$BROWSE" -eq 1 ]; then
  last=$(ls -t "$OUTDIR"/Rosetta_EOL_Audit_*.dat 2>/dev/null | head -1)
  [ -n "$last" ] || { echo "No saved audit results in $OUTDIR - run the audit first (use the same --outdir)." >&2; exit 2; }
  [ -t 0 ] && [ -r /dev/tty ] || { echo "--browse needs a Terminal window." >&2; exit 2; }
  echo "Results from $(basename "${last%.dat}")"
  audit_browse "$last"; exit 0
fi

# --------------------------------------------------------------- online sources
BREW_READY=0
brew_index() {
  [ "$OFFLINE" -eq 1 ] || [ -z "$JQ" ] && return
  local cache="$CACHE_DIR/cask.json" age=999999
  [ -s "$cache" ] && age=$(( $(date +%s) - $(stat -f %m "$cache") ))
  if [ "$age" -gt 86400 ]; then
    say "  Refreshing Homebrew cask catalogue..."
    if fetch "https://formulae.brew.sh/api/cask.json" 180 > "$cache.tmp" && [ -s "$cache.tmp" ]; then
      mv "$cache.tmp" "$cache"
    else
      rm -f "$cache.tmp"
    fi
  fi
  [ -s "$cache" ] || return
  # app file name -> token
  "$JQ" -r '
    .[] | .token as $t | (.artifacts // [])[]
    | select(type=="object" and has("app")) | .app as $a
    | (if (($a|length) > 1 and ($a[1]|type)=="object" and ($a[1].target != null))
         then ($a[1].target|tostring) else ($a[0]|tostring) end)
    | split("/") | last | ascii_downcase | "\(.)\t\($t)"' "$cache" > "$WORK/cask_index.tsv" 2>/dev/null
  # token -> details (split = separate arm64 and Intel downloads for the same macOS)
  "$JQ" -r '
    .[] | .url as $u | ((.variations // {}) | to_entries | map(select(.key | test("linux") | not))) as $v
    | (reduce $v[] as $x ({}; .[$x.key] = ($x.value.url // $u))) as $m
    | ([$v[].key | sub("^arm64_"; "")] | unique) as $names
    | ([$names[] | select(($m["arm64_" + .] // $u) != ($m[.] // $u))] | length) as $splitbuilds
    | (([$v[] | select(.key | startswith("arm64_")) | .value.url // empty] | first) // $u) as $armurl
    | [ .token, (.version // ""), (.homepage // ""), ($armurl // ""),
        ((.depends_on.arch // []) | map(.type) | unique | join(",")),
        (if $splitbuilds > 0 then "split" else "single" end),
        ((.deprecated // false)|tostring), (.deprecation_reason // "" | tostring),
        ((.disabled // false)|tostring) ] | @tsv' "$cache" > "$WORK/cask_details.tsv" 2>/dev/null
  [ -s "$WORK/cask_index.tsv" ] && BREW_READY=1
}

brew_lookup() { # app file name -> details tsv line
  [ "$BREW_READY" -eq 1 ] || return 1
  local n tok
  n=$(lower "$1")
  tok=$(awk -F'\t' -v n="$n" '$1==n {print $2; exit}' "$WORK/cask_index.tsv")
  [ -n "$tok" ] || return 1
  awk -F'\t' -v t="$tok" '$1==t {print; exit}' "$WORK/cask_details.tsv"
}

# App Store country from the Mac's Region setting (the logged-in user's, even when run as root).
# Limited to US, CA and MX; any other region uses the US store.
store_region() {
  local u loc cc
  u=$(stat -f %Su /dev/console 2>/dev/null)
  if [ "$(id -u)" -eq 0 ] && [ -n "$u" ] && [ "$u" != root ]; then
    loc=$(sudo -u "$u" defaults read -g AppleLocale 2>/dev/null)
  else
    loc=$(defaults read -g AppleLocale 2>/dev/null)
  fi
  cc=$(printf '%s' "$loc" | sed -E 's/@.*//' | grep -oE '_[A-Za-z]{2}$' | tr -d '_' | tr '[:upper:]' '[:lower:]')
  case "$cc" in
    us|ca|mx) echo "$cc" ;;   # supported stores: US, Canada, Mexico
    *) echo us ;;
  esac
}
STORE_CC=$(store_region)
mas_lookup() { # bundle id -> version \t seller \t sellerUrl \t storeUrl  (user's store, then US)
  [ "$OFFLINE" -eq 1 ] || [ -z "$JQ" ] && return 1
  local cc r
  for cc in "$STORE_CC" us; do
    r=$(fetch "https://itunes.apple.com/lookup?bundleId=$1&entity=macSoftware&country=$cc" 15 | \
      "$JQ" -r '.results[0] // empty | [(.version // ""), (.sellerName // ""), (.sellerUrl // ""), (.trackViewUrl // "")] | @tsv' 2>/dev/null)
    [ -n "$r" ] && { printf '%s\n' "$r"; return 0; }
    [ "$STORE_CC" = us ] && break
  done
  return 1
}

sparkle_lookup() { # feed url -> version \t download url \t hardwareRequirements \t notes
  [ "$OFFLINE" -eq 1 ] && return 1
  local xml="$WORK/feed.xml" n i it v u hw notes
  fetch "$1" 20 > "$xml" || return 1
  [ -s "$xml" ] || return 1
  n=$(xmllint --xpath 'count(//*[local-name()="item"])' "$xml" 2>/dev/null)
  n=${n%%.*}; [ -n "$n" ] && [ "$n" -gt 0 ] 2>/dev/null || return 1
  [ "$n" -gt 60 ] && n=60
  i=1
  while [ "$i" -le "$n" ]; do
    it="(//*[local-name()=\"item\"])[$i]"
    v=$(xmllint --xpath "string($it/*[local-name()=\"enclosure\"]/@*[local-name()=\"shortVersionString\"])" "$xml" 2>/dev/null)
    [ -n "$v" ] || v=$(xmllint --xpath "string($it/*[local-name()=\"shortVersionString\"])" "$xml" 2>/dev/null)
    [ -n "$v" ] || v=$(xmllint --xpath "string($it/*[local-name()=\"enclosure\"]/@*[local-name()=\"version\"])" "$xml" 2>/dev/null)
    [ -n "$v" ] || v=$(xmllint --xpath "string($it/*[local-name()=\"version\"])" "$xml" 2>/dev/null)
    u=$(xmllint --xpath "string($it/*[local-name()=\"enclosure\"]/@url)" "$xml" 2>/dev/null)
    hw=$(xmllint --xpath "string($it/*[local-name()=\"hardwareRequirements\"])" "$xml" 2>/dev/null)
    notes=$(xmllint --xpath "string($it/*[local-name()=\"releaseNotesLink\"])" "$xml" 2>/dev/null)
    [ -n "$notes" ] || notes=$(xmllint --xpath "string($it/*[local-name()=\"link\"])" "$xml" 2>/dev/null)
    [ -n "$v" ] && printf '%s\t%s\t%s\t%s\n' "$(ver_clean "$v")" "$u" "$hw" "$(printf '%s' "$notes" | tr -d '\n\t ')"
    i=$((i+1))
  done | sort -t "$(printf '\t')" -k1,1V | tail -1
}

DIA_OK=""
doesitarm_lookup() { # bundle id -> status \t alternatives   (API is preview; used only if it answers)
  [ "$OFFLINE" -eq 1 ] || [ -z "$JQ" ] && return 1
  if [ -z "$DIA_OK" ]; then
    if /usr/bin/curl -s -o /dev/null --max-time 6 "https://api.doesitarm.com/v1/verdicts/slug:adobe-photoshop" -w '%{http_code}' 2>/dev/null | grep -q '^200$'; then DIA_OK=1; else DIA_OK=0; fi
  fi
  [ "$DIA_OK" = "1" ] || return 1
  fetch "https://api.doesitarm.com/v1/verdicts/bundle:$1" 8 | \
    "$JQ" -r 'select(.status != null and .status != "unknown") | [.status, ((.alternatives // []) | map(.altSlug) | join(" "))] | @tsv' 2>/dev/null
}

probe_download() { # url -> arm | intel | unknown
  local url="$1" d f t ext scan exe a found=""
  d="$WORK/probe.$RANDOM"; mkdir -p "$d/x"; f="$d/dl"; scan="$d/x"
  /usr/bin/curl -fsSL --max-time 900 --max-filesize 4000000000 -A "rosetta_eol_audit/$VERSION" -o "$f" "$url" 2>/dev/null || { rm -rf "$d"; echo unknown; return; }
  t=$(/usr/bin/file -b "$f" 2>/dev/null)
  ext=$(lower "${url%%\?*}")
  case "$t" in
    *"Zip archive"*) ditto -x -k "$f" "$d/x" 2>/dev/null ;;
    *"xar archive"*) pkgutil --expand-full "$f" "$d/x/pkg" >/dev/null 2>&1 ;;
    *"Mach-O"*) cp "$f" "$d/x/bin" ;;
    *gzip*|*bzip2*|*"XZ compressed"*|*"POSIX tar"*)
      case "$ext" in
        *.dmg) ;;
        *) tar -xf "$f" -C "$d/x" 2>/dev/null ;;
      esac ;;
  esac
  if [ -z "$(ls -A "$d/x" 2>/dev/null)" ] && hdiutil imageinfo "$f" >/dev/null 2>&1; then
    mkdir -p "$d/mnt"
    if yes 2>/dev/null | hdiutil attach -nobrowse -readonly -noautoopen -noverify -mountpoint "$d/mnt" "$f" >/dev/null 2>&1; then
      scan="$d/mnt"
    fi
  fi
  # Prefer the main executable of the first app bundle found
  while IFS= read -r app; do
    exe=$(bundle_exe "$app") || continue
    a=$(macho_arch "$exe")
    if [ "$a" = "arm" ] || [ "$a" = "intel" ]; then found="$a"; break; fi
  done < <(find "$scan" -maxdepth 6 -name '*.app' -type d 2>/dev/null)
  # Otherwise look at any Mach-O in the payload
  if [ -z "$found" ]; then
    while IFS= read -r bin; do
      a=$(macho_arch "$bin")
      if [ "$a" = "arm" ]; then found="arm"; break; fi
      [ "$a" = "intel" ] && found="intel"
    done < <(find "$scan" -type f -perm -u+x 2>/dev/null | head -400)
  fi
  [ -d "$d/mnt" ] && hdiutil detach -quiet -force "$d/mnt" >/dev/null 2>&1
  rm -rf "$d"
  echo "${found:-unknown}"
}

# --------------------------------------------------------------- inventory
say "Rosetta EOL audit v$VERSION - $HOST"
say "macOS $OS_VER | $HW${CHIP:+ ($CHIP)} | Rosetta $ROSETTA"
say "$OS_NOTE"
say ""
say "Building inventory..."

CAND="$WORK/cand.tsv"; : > "$CAND"

# user home folders (all users when run as root)
HOMES=""
if [ "$(id -u)" -eq 0 ]; then
  for u in /Users/*; do
    case "$(basename "$u")" in Shared|Guest|.localized) continue ;; esac
    [ -d "$u" ] && HOMES="$HOMES$u"$'\n'
  done
else
  HOMES="$HOME"$'\n'
fi

# 1) application bundles
{
  find /Applications \( -path '/Applications/Xcode*.app/Contents/Developer' \) -prune -o -name '*.app' -type d -print 2>/dev/null
  find /Library \( -path /Library/Developer -o -path /Library/Caches -o -path /Library/Updates \
       -o -path /Library/Apple -o -path '/Library/Application Support/com.apple.*' \) -prune \
       -o -name '*.app' -type d -print 2>/dev/null
  printf '%s' "$HOMES" | while IFS= read -r h; do
    [ -n "$h" ] && [ -d "$h/Applications" ] && find "$h/Applications" -name '*.app' -type d -print 2>/dev/null
  done
} | sort -u | while IFS= read -r p; do printf 'app\t%s\t\n' "$p"; done >> "$CAND"

# 2) background items: launchd jobs and privileged helpers
{
  for d in /Library/LaunchDaemons /Library/LaunchAgents; do echo "$d"; done
  printf '%s' "$HOMES" | while IFS= read -r h; do [ -n "$h" ] && echo "$h/Library/LaunchAgents"; done
} | while IFS= read -r d; do
  [ -d "$d" ] || continue
  for p in "$d"/*.plist; do
    [ -f "$p" ] || continue
    prog=$(pl "$p" Program); [ -n "$prog" ] || prog=$(pl "$p" ProgramArguments.0)
    case "$prog" in ""|/System/*|/usr/bin/*|/bin/*|/usr/sbin/*|/sbin/*|/usr/libexec/*) continue ;; esac
    [ -f "$prog" ] && printf 'background\t%s\t%s\n' "$prog" "$p" >> "$CAND"
  done
done
for f in /Library/PrivilegeHelperTools/*; do
  [ -f "$f" ] && printf 'background\t%s\t%s\n' "$f" "PrivilegeHelperTools" >> "$CAND"
done

# 3) command-line tools on PATH (+ both Homebrew prefixes)
{
  printf '%s\n' "$PATH" | tr ':' '\n'
  echo /usr/local/bin; echo /usr/local/sbin; echo /opt/homebrew/bin; echo /opt/homebrew/sbin
} | sort -u | while IFS= read -r d; do
  case "$d" in ""|/usr/bin|/bin|/usr/sbin|/sbin|/System/*|/Library/Apple/*|/usr/libexec*) continue ;; esac
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    [ -f "$f" ] || continue            # also skips dangling symlinks
    printf 'cli\t%s\t%s\n' "$f" "$d" >> "$CAND"
  done
done

# 4) plug-ins (optional)
if [ "$PLUGINS" -eq 1 ]; then
  {
    echo /Library
    printf '%s' "$HOMES" | while IFS= read -r h; do [ -n "$h" ] && echo "$h/Library"; done
  } | while IFS= read -r L; do
    for sub in "Audio/Plug-Ins" "QuickLook" "Spotlight" "PreferencePanes" "Screen Savers" "Internet Plug-Ins" "Audio/MIDI Drivers"; do
      [ -d "$L/$sub" ] || continue
      find "$L/$sub" -maxdepth 3 -type d \( -name '*.component' -o -name '*.vst' -o -name '*.vst3' \
        -o -name '*.aaxplugin' -o -name '*.clap' -o -name '*.qlgenerator' -o -name '*.mdimporter' \
        -o -name '*.prefPane' -o -name '*.saver' -o -name '*.plugin' -o -name '*.driver' -o -name '*.bundle' \) \
        -print 2>/dev/null | while IFS= read -r p; do printf 'plugin\t%s\t%s\n' "$p" "$sub" >> "$CAND"; done
    done
  done
fi

TOTAL=$(wc -l < "$CAND" | tr -d ' ')
say "  $TOTAL items to check."

# --------------------------------------------------------------- classify
INTEL="$WORK/intel.tsv"; : > "$INTEL"
SEEN="$WORK/seen.txt"; : > "$SEEN"
INTEL_BUNDLES="$WORK/intel_bundles.txt"; : > "$INTEL_BUNDLES"

while IFS="$(printf '\t')" read -r kind path src; do
  case "$kind" in
    app|plugin)
      # skip helpers nested inside a bundle already flagged as Intel-only
      case "$path" in
        *.app/*|*.component/*|*.vst3/*|*.bundle/*)
          parent=$(printf '%s' "$path" | sed -E 's#^(.*\.(app|component|vst3|bundle))/.*$#\1#')
          grep -Fxq "$parent" "$INTEL_BUNDLES" && continue ;;
      esac
      exe=$(bundle_exe "$path") || continue
      ;;
    *) exe="$path" ;;
  esac
  real=$(/bin/realpath "$exe" 2>/dev/null || echo "$exe")
  grep -Fxq "$real" "$SEEN" && continue
  echo "$real" >> "$SEEN"
  a=$(macho_arch "$real")
  case "$a" in
    intel|legacy32)
      printf '%s\t%s\t%s\t%s\t%s\n' "$kind" "$path" "$real" "$a" "$src" >> "$INTEL"
      case "$kind" in app|plugin) echo "$path" >> "$INTEL_BUNDLES" ;; esac
      ;;
    arm) vsay "  native  $path" ;;
  esac
done < "$CAND"

# Intel Homebrew prefix on Apple silicon is a finding of its own
INTEL_BREW=0
[ "$HW" = "arm64" ] && [ -d /usr/local/Homebrew ] && INTEL_BREW=1

COUNT=$(wc -l < "$INTEL" | tr -d ' ')
say "  $COUNT Intel-only items found."
say ""

# --------------------------------------------------------------- look for fixes
if [ "$COUNT" -gt 0 ] && [ "$OFFLINE" -eq 0 ]; then
  say "Looking for native builds from the developers..."
  brew_index
fi

printf '%s\n' 'Kind,Name,Installed Version,Arch,Path,Bundle ID,Developer,Team ID,Fix Status,Latest Version,Fix Source,Recommended Action,Link,Notes' > "$CSV"
REPORT="$WORK/report.dat"; : > "$REPORT"
US=$(printf '\037')

while IFS="$(printf '\t')" read -r kind path exe arch src; do
  name=""; bid=""; ver=""; feed=""; mas=0; cat=""
  if [ "$kind" = "app" ] || [ "$kind" = "plugin" ]; then
    ip=$(bundle_plist "$path")
    name=$(pl "$ip" CFBundleDisplayName); [ -n "$name" ] || name=$(pl "$ip" CFBundleName)
    bid=$(pl "$ip" CFBundleIdentifier)
    ver=$(pl "$ip" CFBundleShortVersionString); [ -n "$ver" ] || ver=$(pl "$ip" CFBundleVersion)
    feed=$(pl "$ip" SUFeedURL)
    cat=$(pl "$ip" LSApplicationCategoryType)
    [ -d "$path/Contents/_MASReceipt" ] && mas=1
  fi
  [ -n "$name" ] || name=$(basename "$path")

  sig=$(/usr/bin/codesign -dv --verbose=2 "$path" 2>&1)
  dev=$(printf '%s\n' "$sig" | sed -n 's/^Authority=//p' | head -1 | sed -E 's/^(Developer ID Application|Apple Mac OS Application Signing|Apple Development|3rd Party Mac Developer Application): //')
  team=$(printf '%s\n' "$sig" | sed -n 's/^TeamIdentifier=//p' | head -1)
  [ "$team" = "not set" ] && team=""
  [ -n "$dev" ] || dev="(unsigned)"

  status=""; latest=""; fsrc=""; action=""; link=""; notes=""; dl=""

  if [ "$arch" = "legacy32" ]; then
    status="ALREADY_BROKEN"
    action="32-bit only; has not run since macOS 10.15. Delete or replace."
  fi

  # Intel Homebrew formula binaries
  if [ -z "$status" ] && [ "$kind" = "cli" ]; then
    case "$exe" in
      /usr/local/Cellar/*|/usr/local/Homebrew/*|/usr/local/opt/*)
        formula=$(printf '%s' "$exe" | sed -E 's#^/usr/local/(Cellar|opt)/([^/]+)/.*#\2#')
        status="NATIVE_AVAILABLE"; fsrc="Homebrew (arm64)"
        action="Installed by Intel Homebrew in /usr/local. Reinstall with /opt/homebrew/bin/brew install $formula, then remove the /usr/local copy."
        link="https://formulae.brew.sh/formula/$formula" ;;
    esac
  fi

  # DoesItARM (only if their API is live and answers)
  if [ -z "$status" ] && [ -n "$bid" ]; then
    d=$(doesitarm_lookup "$bid")
    if [ -n "$d" ]; then
      dstat=$(printf '%s' "$d" | cut -f1); dalt=$(printf '%s' "$d" | cut -f2)
      notes="DoesItARM: $dstat${dalt:+; alternatives: $dalt}"
      [ "$dstat" = "native" ] && { status="NATIVE_REPORTED"; fsrc="DoesItARM"; }
    fi
  fi

  # Mac App Store
  if [ "$mas" -eq 1 ] && [ -n "$bid" ]; then
    m=$(mas_lookup "$bid")
    if [ -n "$m" ]; then
      mver=$(printf '%s' "$m" | cut -f1); mseller=$(printf '%s' "$m" | cut -f2)
      murl=$(printf '%s' "$m" | cut -f4); msellerurl=$(printf '%s' "$m" | cut -f3)
      [ -n "$mseller" ] && dev="$mseller"
      latest="$mver"; fsrc="Mac App Store"; link="$murl"
      [ -n "$msellerurl" ] && notes="${notes:+$notes; }Developer site: $msellerurl"
      if [ -z "$status" ]; then
        if ver_gt "$mver" "$ver"; then
          status="UPDATE_AVAILABLE"; action="Update from the App Store (installed $ver, store has $mver), then re-run this audit."
        else
          status="LATEST_STILL_INTEL"; action="The App Store version you have is the newest and it is Intel-only. Contact the developer or find a replacement."
        fi
      fi
    else
      notes="${notes:+$notes; }Not found in the App Store ($(printf '%s' "$STORE_CC" | tr '[:lower:]' '[:upper:]') or US) - may be delisted"
    fi
  fi

  # Sparkle update feed
  if [ -n "$feed" ] && [ "$fsrc" != "Mac App Store" ]; then
    s=$(sparkle_lookup "$feed")
    if [ -n "$s" ]; then
      sver=$(printf '%s' "$s" | cut -f1); surl=$(printf '%s' "$s" | cut -f2)
      shw=$(printf '%s' "$s" | cut -f3); snotes=$(printf '%s' "$s" | cut -f4)
      latest="$sver"; fsrc="Developer update feed"; dl="$surl"; link="${snotes:-$feed}"
      case "$(lower "$shw")" in *arm64*) [ -z "$status" ] && status="NATIVE_AVAILABLE" ;; esac
      if [ -z "$status" ]; then
        if ver_gt "$sver" "$ver"; then
          status="UPDATE_AVAILABLE"; action="Developer has a newer version ($sver vs $ver installed). Update through the app or the vendor's site."
        else
          status="LATEST_STILL_INTEL"; action="You have the developer's newest release and it is Intel-only. Contact the developer or find a replacement."
        fi
      fi
    else
      notes="${notes:+$notes; }Update feed did not respond ($feed)"
    fi
  fi

  # Homebrew cask catalogue
  if [ "$kind" = "app" ]; then
    b=$(brew_lookup "$(basename "$path")")
    if [ -n "$b" ]; then
      btok=$(printf '%s' "$b" | cut -f1); bver=$(printf '%s' "$b" | cut -f2 | sed 's/,.*//')
      bhome=$(printf '%s' "$b" | cut -f3); burl=$(printf '%s' "$b" | cut -f4)
      barch=$(printf '%s' "$b" | cut -f5); bsplit=$(printf '%s' "$b" | cut -f6)
      bdep=$(printf '%s' "$b" | cut -f7); breason=$(printf '%s' "$b" | cut -f8); bdis=$(printf '%s' "$b" | cut -f9)
      notes="${notes:+$notes; }Homebrew cask: $btok${bhome:+ ($bhome)}"
      [ "$bdep" = "true" ] && notes="$notes; cask deprecated${breason:+: $breason}"
      [ "$bdis" = "true" ] && notes="$notes; cask disabled"
      [ -z "$link" ] && link="$bhome"
      [ -z "$latest" ] && latest="$bver"
      [ -z "$dl" ] && dl="$burl"
      if [ -z "$status" ] || [ "$status" = "UPDATE_AVAILABLE" ]; then
        if [ "$barch" = "intel" ]; then
          status="LATEST_STILL_INTEL"; fsrc="${fsrc:-Homebrew}"
          action="Homebrew marks this app Intel-only. Look for a replacement."
        elif [ "$bsplit" = "split" ]; then
          status="NATIVE_AVAILABLE"; fsrc="${fsrc:+$fsrc + }Homebrew (separate arm64 build)"
          action="Developer ships a separate Apple silicon build. Download the Apple silicon version${bhome:+ from $bhome} or: brew install --cask $btok"
        elif [ -z "$status" ]; then
          if ver_gt "$bver" "$ver"; then
            status="UPDATE_AVAILABLE"; fsrc="Homebrew"
            action="Newer version $bver exists (installed $ver). Update${bhome:+ from $bhome} or: brew install --cask $btok"
          else
            status="LATEST_STILL_INTEL"; fsrc="Homebrew"
            action="Your version matches the newest one Homebrew knows of, and it is Intel-only. Contact the developer or find a replacement."
          fi
        fi
      fi
    fi
  fi

  # Optional: download the newer build and check it
  if [ "$PROBE" -eq 1 ] && [ "$status" = "UPDATE_AVAILABLE" ] && [ -n "$dl" ]; then
    say "  Probing $name $latest ..."
    pr=$(probe_download "$dl")
    case "$pr" in
      arm)   status="NATIVE_AVAILABLE"; action="Confirmed: version $latest contains Apple silicon code. Update to it." ;;
      intel) status="LATEST_STILL_INTEL"; action="Checked version $latest: still Intel-only. Contact the developer or find a replacement." ;;
      *)     notes="${notes:+$notes; }probe could not read the download" ;;
    esac
  fi

  if [ -z "$status" ]; then
    status="NO_SOURCE_FOUND"
    action="No update channel found. Check the developer's site${dev:+ ($dev)} or search DoesItARM for a native build or alternative."
    [ -z "$link" ] && link="https://doesitarm.com/app/$(slugify "$name")"
  fi

  case "$kind" in
    background) notes="${notes:+$notes; }Launched by: $src" ;;
  esac
  case "$cat" in
    *games*) notes="${notes:+$notes; }Game - may fall under Apple's macOS 28 Rosetta exception for older games" ;;
  esac

  archlabel="x86_64"; [ "$arch" = "legacy32" ] && archlabel="32-bit"
  {
    csvq "$kind"; printf ','; csvq "$name"; printf ','; csvq "$ver"; printf ','; csvq "$archlabel"; printf ','
    csvq "$path"; printf ','; csvq "$bid"; printf ','; csvq "$dev"; printf ','; csvq "$team"; printf ','
    csvq "$status"; printf ','; csvq "$latest"; printf ','; csvq "$fsrc"; printf ','; csvq "$action"; printf ','
    csvq "$link"; printf ','; csvq "$notes"; printf '\n'
  } >> "$CSV"
  printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' "$status" "$kind" "$name" "$ver" "$path" "$dev" "$action" "$link" "$notes" >> "$REPORT"
  vsay "  $status  $name"
done < "$INTEL"

# --------------------------------------------------------------- report
{
  echo "Rosetta EOL Audit - $HOST - $(date '+%Y-%m-%d %H:%M')"
  echo "macOS $OS_VER | $HW${CHIP:+ ($CHIP)} | Rosetta $ROSETTA"
  echo "$OS_NOTE"
  echo ""
  echo "Intel-only items: $COUNT  (inventory checked: $TOTAL)"
  [ "$OFFLINE" -eq 1 ] && echo "Online lookups were skipped (--offline)."
  [ "$INTEL_BREW" -eq 1 ] && echo "WARNING: An Intel Homebrew install exists in /usr/local. Fix: run fix_intel_homebrew.sh (moves everything to /opt/homebrew, then removes it)."
  for st in NATIVE_AVAILABLE NATIVE_REPORTED UPDATE_AVAILABLE LATEST_STILL_INTEL NO_SOURCE_FOUND ALREADY_BROKEN; do
    n=$(awk -F"$US" -v s="$st" '$1==s' "$REPORT" | wc -l | tr -d ' ')
    [ "$n" -gt 0 ] || continue
    echo ""
    case "$st" in
      NATIVE_AVAILABLE)   echo "== Native build available - update ($n)" ;;
      NATIVE_REPORTED)    echo "== Reported native by DoesItARM - update ($n)" ;;
      UPDATE_AVAILABLE)   echo "== Newer version exists, architecture not checked - update and re-run, or use --probe ($n)" ;;
      LATEST_STILL_INTEL) echo "== Newest release is still Intel-only - replace or contact developer ($n)" ;;
      NO_SOURCE_FOUND)    echo "== No update channel found - check manually ($n)" ;;
      ALREADY_BROKEN)     echo "== 32-bit only, already non-functional ($n)" ;;
    esac
    awk -F"$US" -v s="$st" '$1==s' "$REPORT" | sort -t "$US" -k2,2 -k3,3 | \
    while IFS="$US" read -r _ kind name ver path dev action link notes; do
      echo "- $name${ver:+ $ver}  [$kind]  $dev"
      echo "    $path"
      [ -n "$action" ] && echo "    -> $action"
      [ -n "$link" ] && echo "    $link"
      [ -n "$notes" ] && echo "    ($notes)"
    done
  done
} > "$TXT"

# --------------------------------------------------------------- HTML report
prune_actions
n_st() { awk -F"$US" -v s="$1" '$1==s' "$REPORT" | wc -l | tr -d ' '; }
N_FIX=$(( $(n_st NATIVE_AVAILABLE) + $(n_st NATIVE_REPORTED) + $(n_st UPDATE_AVAILABLE) ))
N_BAD=$(( $(n_st LATEST_STILL_INTEL) + $(n_st NO_SOURCE_FOUND) + $(n_st ALREADY_BROKEN) ))
{
  cat <<HTMLHEAD
<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Rosetta deep audit - $(html "$HOST")</title>
<style>
body{font:clamp(13px,0.45vw + 8px,16px)/1.45 -apple-system,system-ui,sans-serif;margin:32px auto;width:94vw;max-width:1500px;color:#1d1d1f}
h1{font-size:22px;margin:0 0 4px;text-align:center} .sub{color:#6e6e73;margin:0 0 18px;text-align:center}
.tiles{display:flex;gap:10px;flex-wrap:wrap;justify-content:center;margin:0 0 24px}
.tile{border:1px solid #d2d2d7;border-radius:10px;padding:10px 14px;flex:1 1 140px;max-width:220px;text-align:center}
.tile b{display:block;font-size:1.6em}
h2{font-size:16px;margin:30px 0 8px;padding-bottom:6px;border-bottom:1px solid #e5e5ea;text-align:center}
table{width:100%;border-collapse:collapse;table-layout:fixed}
th,td{text-align:center;vertical-align:top;padding:8px 10px;overflow-wrap:anywhere}
th:first-child,td:first-child{text-align:left}
th{font-size:.85em;font-weight:600;color:#6e6e73;border-bottom:1px solid #d2d2d7}
td{border-bottom:1px solid #f2f2f7}
.n{font-weight:600} .p{color:#6e6e73;font-size:.85em;margin-top:2px} .v{color:#6e6e73} .k{font-size:.8em;color:#6e6e73;text-transform:uppercase;letter-spacing:.04em}
.note{color:#6e6e73;font-size:.88em;margin-top:4px}
td.l a{display:block;font-size:.93em;margin:0 0 3px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.warnbox{border:1px solid #f0c36d;background:#fff8e6;border-radius:10px;padding:10px 14px;margin:0 auto 20px;max-width:900px;text-align:center}
@media (max-width:760px){
  table,tbody,tr,td{display:block;width:100%} colgroup,tr:first-child{display:none}
  tr{border-bottom:1px solid #e5e5ea;padding:6px 0} td{border:0;padding:4px 6px;text-align:center}
  td:first-child{text-align:center}
  td[data-label]:not(:first-child)::before{content:attr(data-label);display:block;font-size:.8em;color:#6e6e73}
}
.ok{color:#1a7f37} .warn{color:#b25000} .bad{color:#c00}
@media (prefers-color-scheme:dark){body{background:#1c1c1e;color:#f2f2f7}a{color:#6cb8ff}a:visited{color:#c7c7cc}a:hover{color:#9ad0ff}.tile{border-color:#3a3a3c}h2{border-color:#3a3a3c}th{border-color:#3a3a3c;color:#a1a1a6}td,tr{border-color:#2c2c2e}.p,.v,.k,.note,td[data-label]::before{color:#a1a1a6}.warnbox{background:#3a2e12;border-color:#7a5c1c}}
</style>
HTMLHEAD
  ui_assets
  cat <<HTMLHEAD
</head><body>
<h1>Rosetta deep audit - $(html "$HOST")</h1>
<p class="sub">$(date '+%Y-%m-%d %H:%M') &middot; macOS $(html "$OS_VER") &middot; $(html "${CHIP:-$HW}") &middot; Rosetta $(html "$ROSETTA")<br>$(html "$OS_NOTE")</p>
<div class="tiles">
<div class="tile"><b>$TOTAL</b>items checked</div>
<div class="tile"><b>$COUNT</b>Intel-only</div>
<div class="tile"><b class="ok">$N_FIX</b>fix or update found</div>
<div class="tile"><b class="bad">$N_BAD</b>no native fix yet</div>
</div>
HTMLHEAD
  [ "$INTEL_BREW" -eq 1 ] && echo '<p class="warnbox">An Intel Homebrew install exists in /usr/local. Fix it automatically with the <b>Fix Intel Homebrew</b> button below, by answering <b>y</b> when the audit offers it in Terminal, or by running <code>fix_intel_homebrew.sh</code>. It moves your taps, formulae and casks to native Homebrew in /opt/homebrew, then (only if you confirm) removes the Intel one.</p>'
  [ "$OFFLINE" -eq 1 ] && echo '<p class="sub">Online lookups were skipped (--offline).</p>'
  SNIFF_ENV=(); [ -n "${ROSETTA_SNIFFER_HOME:-}" ] && SNIFF_ENV=(env ROSETTA_SNIFFER_HOME="$ROSETTA_SNIFFER_HOME")
  echo '<div class="acts">'
  run_button "Run the audit again" "$(new_action "Run the deep audit again" "Checks apps, command-line tools, background helpers and plug-ins again and opens a new report." /bin/bash "$SELF" ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"})" "Same options as this run"
  [ -f "$SNIFF" ] && run_button "Find native apps" "$(new_action "Run Rosetta Sniffer" "Looks up every Intel-only app, downloads and checks native builds, then asks app by app before installing." ${SNIFF_ENV[@]+"${SNIFF_ENV[@]}"} /bin/bash "$SNIFF" --scan)" "Rosetta Sniffer: download, verify and install native builds"
  [ "$INTEL_BREW" -eq 1 ] && [ -f "$FIXER" ] && run_button "Fix Intel Homebrew" "$(new_action "Fix Intel Homebrew" "Moves your Intel Homebrew (/usr/local) to native Homebrew (/opt/homebrew). Every step asks first; removing the Intel one needs you to type yes." /bin/bash "$FIXER")" "Move /usr/local Homebrew to /opt/homebrew"
  copy_button "/bin/bash $(printf '%q' "$SELF") --browse$([ -n "${OUTDIR:-}" ] && printf ' --outdir %q' "$OUTDIR")" "Copy: browse in Terminal"
  echo '</div>'
  [ "$ACTIONS" -eq 1 ] && echo '<p class="hint">Blue buttons open the Rosetta Sniffer app, which shows exactly what will run and asks first. No app? Use Copy and paste into Terminal.</p>'
  if [ "$COUNT" -gt 0 ]; then
    echo '<div class="bar"><div class="row1"><input id="q" type="search" placeholder="Search names, developers, paths, notes...  ( / )" autocomplete="off"><span id="cnt"></span></div><div class="chips"><span class="gl">Status</span>'
    for st in $STATUSES; do n=$(n_st "$st"); [ "$n" -gt 0 ] && chip status "$st" "$(audit_short "$st")" "$n"; done
    echo '</div><div class="chips"><span class="gl">Kind</span>'
    awk -F"$US" '{print $2}' "$REPORT" | sort | uniq -c | while read -r n k; do chip kind "$k" "$k" "$n"; done
    echo '</div></div>'
  fi
  for st in $STATUSES; do
    n=$(n_st "$st"); [ "$n" -gt 0 ] || continue
    t=$(audit_title "$st")
    echo "<section class=\"sec\" data-status=\"$st\"><h2>$(html "$t") ($n)</h2>"
    echo '<table><colgroup><col style="width:26%"><col style="width:9%"><col style="width:15%"><col style="width:35%"><col style="width:15%"></colgroup>'
    echo '<tr><th>Item</th><th>Version</th><th>Developer</th><th>What to do</th><th>Links</th></tr>'
    awk -F"$US" -v s="$st" '$1==s' "$REPORT" | sort -t "$US" -k2,2 -k3,3 | \
    while IFS="$US" read -r _ kind name ver path dev action link notes; do
      printf '<tr class="it" data-status="%s" data-kind="%s"><td data-label="Item"><div class="k">%s</div><div class="n">%s</div><div class="p">%s</div></td>' "$st" "$(html "$kind")" "$(html "$kind")" "$(html "$name")" "$(html "$path")"
      printf '<td class="v" data-label="Version">%s</td><td data-label="Developer">%s</td>' "$(html "$ver")" "$(html "$dev")"
      printf '<td data-label="What to do">%s' "$(html "$action")"
      [ -n "$notes" ] && printf '<div class="note">%s</div>' "$(html "$notes")"
      printf '</td><td class="l" data-label="Links">'
      formula=$(brew_formula "$action"); cmd=$(fix_cmd "$action")
      if [ -n "$formula" ] && [ -x /opt/homebrew/bin/brew ]; then
        run_button "Reinstall natively" "$(new_action "Reinstall $formula with native Homebrew" "Runs: /opt/homebrew/bin/brew install $formula (the Intel copy in /usr/local stays until you remove Intel Homebrew)." /usr/bin/arch -arm64 /opt/homebrew/bin/brew install "$formula")" "brew install $formula in /opt/homebrew"
      elif [ "$kind" = app ] && [ -f "$SNIFF" ] && [ "$st" != ALREADY_BROKEN ]; then
        run_button "Find native" "$(new_action "Find a native $name" "Rosetta Sniffer looks $name up, downloads a native build if there is one, checks it, and asks before installing." ${SNIFF_ENV[@]+"${SNIFF_ENV[@]}"} /bin/bash "$SNIFF" --scan --only "$name")" "Look up, download and verify a native build"
      fi
      [ -n "$cmd" ] && copy_button "$cmd" "Copy command"
      copy_button "$path" "Copy path"
      printf '<a href="file://%s">Show folder</a>' "$(html "$(dirname "$path")")"
      [ -n "$link" ] && printf '<a href="%s" title="%s">%s</a>' "$(html "$link")" "$(html "$link")" "$(html "$(printf '%s' "$link" | sed -E 's#https?://([^/]+).*#\1#')")"
      echo '</td></tr>'
    done
    echo '</table></section>'
  done
  [ "$COUNT" -eq 0 ] && echo '<p class="ok" style="text-align:center;font-size:1.2em">No Intel-only apps, tools, helpers or plug-ins found. Nothing here stops working on macOS 28.</p>'
  echo "<p class=\"sub\" style=\"margin-top:28px\">Rosetta deep audit v$VERSION &middot; spreadsheet copy: $(html "$(basename "$CSV")")</p>"
  echo '</body></html>'
} > "$HTML"
DAT="${HTML%.html}.dat"
for st in $STATUSES; do awk -F"$US" -v s="$st" '$1==s' "$REPORT" | sort -t "$US" -k2,2 -k3,3; done > "$DAT" 2>/dev/null

cat "$TXT"
echo ""
echo "Report: $HTML"
echo "Text:   $TXT"
echo "CSV:    $CSV"

if [ "$OPEN" = auto ]; then
  if [ "$(id -u)" -ne 0 ] && [ -t 1 ]; then OPEN=1; else OPEN=0; fi
fi
if [ "$OPEN" -eq 1 ]; then
  osascript -e "display notification \"$COUNT Intel-only items found.\" with title \"Rosetta deep audit\" subtitle \"$HOST\"" >/dev/null 2>&1
  open_in_browser "$HTML"
fi

# deep dive: browse item by item
if [ "$COUNT" -gt 0 ] && [ "$(id -u)" -ne 0 ] && [ -t 0 ] && [ -r /dev/tty ]; then
  menu_read "
Browse the results item by item? (b = browse, Enter = done) "
  case "$(lower "$REPLY")" in b|browse|y|yes) audit_browse "$DAT" ;; esac
fi

# offer to fix an Intel Homebrew install right away
if [ "$INTEL_BREW" -eq 1 ] && [ "$(id -u)" -ne 0 ] && [ -t 0 ] && [ -r /dev/tty ] && [ -f "$FIXER" ]; then
  echo ""
  printf 'An Intel Homebrew install is in /usr/local. Move it to native Homebrew now? (each step asks first) [y/N] ' > /dev/tty
  read -r r < /dev/tty || r=""
  case "$r" in
    y|Y|yes|YES) cleanup; trap - EXIT INT TERM; exec /bin/bash "$FIXER" ;;
    *) echo "OK - run fix_intel_homebrew.sh any time." ;;
  esac
fi

[ "$HW" = "x86_64" ] && exit 3
[ "$COUNT" -gt 0 ] && exit 1
exit 0
