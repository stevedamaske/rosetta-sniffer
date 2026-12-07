#!/bin/bash
# ---------------------------------------------------------------------------
# rosetta_sniffer.sh
# Local Rosetta sniffer. On whatever Mac it runs on, it:
#   1. finds every Intel-only app (the ones that stop opening on macOS 28)
#   2. looks each one up online: App Store, the app's own update feed
#      (Sparkle or Electron), Homebrew, GitHub releases, the vendor's own
#      website, RosettaCheck and DoesItARM
#   3. downloads any newer build it finds and keeps it only if it really
#      contains Apple silicon code
#   4. gives you the heads-up: a macOS notification plus an HTML report
#      with what to update, what to replace, and the links
#   5. asks, app by app, whether to install each fix now: y / n / later
#      (n = don't ask again for that version; later = ask next run)
#
# Author:  Steve Damaske
# Version: 1.2 (2026-12-07)
#
# Read-only for your apps unless you pass --install, which moves each old
# Intel app to _replaced_intel/<timestamp>/ (never deleted) and puts the
# native one in its place. catalog.txt (optional) adds known fixes by bundle ID.
#
# First it checks whether any of this applies to the Mac:
#   - Intel Mac: explains that it can't move to macOS 27 or later, and stops
#   - Apple silicon with no Intel-only apps: says so, and offers the deep audit
#   - Apple silicon with Intel-only apps: lists them and offers the options
#     (the menu appears when run with no options in a Terminal window)
#
# Files go next to the script, or to $ROSETTA_SNIFFER_HOME if that is set,
# or to ~/Documents/Rosetta Sniffer if the script's folder is read-only
# (for example when run from the DMG).
#
# Exit codes: 0 no Intel-only apps, 1 Intel-only apps found, 2 bad arguments,
#             3 Intel Mac (nothing to do), 4 cancelled from the menu
# ---------------------------------------------------------------------------
[ -x "$0" ] || chmod a+x "$0" 2>/dev/null

VERSION="1.2"
ROOT="$(cd "$(dirname "$0")" && pwd -P)"
DOWNLOAD=1; INSTALL=0; REFRESH=0; QUIET=0; ONLY=""; MENU=auto; LIST=0; BROWSE=0; APPLY_APP=""; APPLY_FILE=""
[ $# -eq 0 ] || MENU=0

usage() {
cat <<'EOF'
Usage: rosetta_sniffer.sh [options]

  (no options)    In a Terminal window: check this Mac, then show a menu of options.
                  Otherwise (scheduled, piped): same as --scan
  --scan          Find Intel-only apps, look up fixes, download + verify native builds,
                  show a notification and the report, then ask y/n/later per fix
  --menu          Always show the menu
  --no-download   Look up only; don't download anything
  --install       Install every verified fix without asking (old apps are moved aside, not deleted)
  --refresh       Re-download installers that are already here
  --only NAME     Only check apps whose name contains NAME
  --list          Just list the Intel-only apps (name <tab> path) and exit
  --browse        Look through the last results app by app (details, links, install)
  --apply APP INSTALLER
                  Install one downloaded fix in place of APP (used by the report's
                  Install button; the old app is moved aside, not deleted)
  --quiet         No notification, no report pop-up, no questions (for scheduled or MDM runs)
  -h, --help      This help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --scan) ;;
    --menu) MENU=1 ;;
    --no-download) DOWNLOAD=0 ;;
    --install) INSTALL=1 ;;
    --refresh) REFRESH=1 ;;
    --quiet) QUIET=1 ;;
    --list) LIST=1; QUIET=1 ;;
    --browse) BROWSE=1 ;;
    --apply) APPLY_APP="${2:-}"; APPLY_FILE="${3:-}"; [ $# -ge 3 ] && shift 2 ;;
    --only) shift; ONLY="${1:-}" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done
[ "$INSTALL" -eq 1 ] && DOWNLOAD=1
if [ "$MENU" = auto ]; then
  if [ -t 0 ] && [ -t 1 ] && [ -r /dev/tty ]; then MENU=1; else MENU=0; fi
fi

HOST=$(scutil --get LocalHostName 2>/dev/null || hostname -s)
OS_VER=$(sw_vers -productVersion 2>/dev/null); OS_MAJOR=${OS_VER%%.*}

# ---------------------------------------------------------------- 0. does this apply here?
mac_model() {
  local m; m=$(/usr/sbin/system_profiler SPHardwareDataType 2>/dev/null | sed -n 's/^ *Model Name: //p' | head -1)
  printf '%s' "${m:-$(sysctl -n hw.model 2>/dev/null)}"
}
intel_notice() {
  local cpu; cpu=$(sysctl -n machdep.cpu.brand_string 2>/dev/null | sed -E 's/\(R\)|\(TM\)//g; s/ +/ /g')
  cat <<EOF

  ==========================================================================
   This Mac has an Intel processor - there is nothing to move forward here
  ==========================================================================
   $(mac_model)  |  ${cpu:-Intel}  |  macOS ${OS_VER:-?}

   Two Intel deadlines, and this Mac is on the first one:
   - Intel Macs:  macOS 26 Tahoe is the last macOS they can run. macOS 27
                  and later install only on Apple silicon.
   - Intel apps:  run on Apple silicon (via Rosetta) through macOS 27.x.
                  macOS 28 is their end of life - only some older games
                  keep Rosetta after that.

   What that means:
   - No new macOS versions, and in time no new Xcode either - so no building
     or testing for future iOS / iPadOS / macOS releases on this Mac.
   - iPhone and iPad apps don't run on Intel Macs.
   - Your Intel apps keep working here: Rosetta only matters on Apple
     silicon, so this Mac has no Intel-only apps to replace.

   To move forward, the next Mac has to be Apple silicon (M-series or
   MacBook Neo). Run this tool on that Mac after migrating to see which of
   your apps still need native versions.
  ==========================================================================

EOF
}
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" != "1" ]; then
  if [ "$LIST" -eq 1 ]; then echo "INTEL_MAC"; else intel_notice >&2; fi
  exit 3
fi

# where files go: next to the script if writable, else ~/Documents/Rosetta Sniffer
DATA="${ROSETTA_SNIFFER_HOME:-}"
if [ -z "$DATA" ]; then
  if [ -w "$ROOT" ]; then DATA="$ROOT"; else DATA="$HOME/Documents/Rosetta Sniffer"; fi
fi
mkdir -p "$DATA" 2>/dev/null || { echo "Can't write to $DATA" >&2; exit 2; }
DATA="$(cd "$DATA" && pwd -P)"

STAMP=$(date +%Y%m%d_%H%M%S)
INST="$DATA/installers"; NOTNATIVE="$DATA/_not_native"; REPL="$DATA/_replaced_intel/$STAMP"
REPORTS="$DATA/reports"
HTML="$REPORTS/Rosetta_Sniffer_${HOST}_${STAMP}.html"
TXT="$REPORTS/Rosetta_Sniffer_${HOST}_${STAMP}.txt"
CATALOG="$DATA/catalog.txt"; [ -f "$CATALOG" ] || CATALOG="$ROOT/catalog.txt"
CACHE="${HOME:-/tmp}/Library/Caches/rosetta_sniffer"; mkdir -p "$CACHE" 2>/dev/null || CACHE=$(mktemp -d)
WORK=$(mktemp -d /tmp/rosetta_sniffer.XXXXXX)
cleanup() {
  for m in "$WORK"/*/mnt; do [ -d "$m" ] && hdiutil detach -quiet -force "$m" >/dev/null 2>&1; done
  rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

UA="Mozilla/5.0 (Macintosh; Apple silicon) rosetta_sniffer/$VERSION"
JQ=$(command -v jq 2>/dev/null)
[ -z "$JQ" ] && echo "Note: jq not found - App Store, Homebrew and GitHub lookups will be skipped." >&2
US=$(printf '\037'); TAB=$(printf '\t')

# ---------------------------------------------------------------- helpers
# open a file in the user's default web browser (not whatever app owns .html)
open_in_browser() {
  local f="$1" u bid lsp
  u=$(stat -f %Su /dev/console 2>/dev/null); [ -n "$u" ] || u=$(id -un)
  lsp="$(eval echo "~$u")/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist"
  if [ -f "$lsp" ] && command -v jq >/dev/null 2>&1; then
    bid=$(plutil -convert json -o - "$lsp" 2>/dev/null | \
      jq -r '[.LSHandlers[]? | select(.LSHandlerURLScheme=="https" or .LSHandlerURLScheme=="http") | .LSHandlerRoleAll // empty][0] // empty' 2>/dev/null)
  fi
  if [ -n "$bid" ] && open -b "$bid" "$f" >/dev/null 2>&1; then return 0; fi
  open -b com.apple.Safari "$f" >/dev/null 2>&1 || open "$f" >/dev/null 2>&1
}
say()   { [ "$LIST" -eq 1 ] || echo "$@"; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
trim()  { printf '%s' "$1" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'; }
pl()    { /usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null; }
fetch() { /usr/bin/curl -fsSL --max-time "${2:-20}" -A "$UA" "$1" 2>/dev/null; }
slugify() { lower "$1" | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'; }
html()  { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'; }
strip_tags() { sed -E 's/<script[^>]*>.*<\/script>//g; s/<[^>]*>/ /g; s/&nbsp;/ /g; s/[[:space:]]+/ /g'; }

ver_clean() { printf '%s' "$1" | sed -E 's/^[vV]//; s/[ (].*$//; s/,.*$//'; }
ver_gt() { # $1 > $2
  local a b; a=$(ver_clean "$1"); b=$(ver_clean "$2")
  [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ] && \
    [ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -1)" = "$a" ]
}
ver_eq() { [ -n "$1" ] && [ "$(ver_clean "$1")" = "$(ver_clean "$2")" ]; }

macho_arch() {
  local info; info=$(/usr/bin/file -b "$1" 2>/dev/null)
  case "$info" in *Mach-O*) ;; *) echo none; return ;; esac
  case "$info" in *arm64*) echo arm ;; *x86_64*) echo intel ;; *) echo none ;; esac
}
bundle_exe() {
  local e; e=$(pl "$1/Contents/Info.plist" CFBundleExecutable)
  [ -n "$e" ] && [ -f "$1/Contents/MacOS/$e" ] && echo "$1/Contents/MacOS/$e"
}
app_name() {
  local ip="$1/Contents/Info.plist" n
  n=$(pl "$ip" CFBundleDisplayName); [ -n "$n" ] || n=$(pl "$ip" CFBundleName); [ -n "$n" ] || n=$(basename "$1" .app)
  printf '%s' "$n"
}
find_apps() { find "$1" -maxdepth 4 -name '*.app' -type d -prune 2>/dev/null; }

unpack() { # installer dir -> folder to scan
  local f="$1" d="$2" t ext
  mkdir -p "$d/x"; t=$(/usr/bin/file -b "$f" 2>/dev/null); ext=$(lower "$f")
  case "$t" in
    *"Zip archive"*) ditto -x -k "$f" "$d/x" 2>/dev/null ;;
    *"xar archive"*) pkgutil --expand-full "$f" "$d/x/pkg" >/dev/null 2>&1 ;;
    *bzip2*|*gzip*|*"XZ compressed"*|*"POSIX tar"*) case "$ext" in *.dmg) ;; *) tar -xf "$f" -C "$d/x" 2>/dev/null ;; esac ;;
  esac
  if [ -z "$(ls -A "$d/x" 2>/dev/null)" ] && hdiutil imageinfo "$f" >/dev/null 2>&1; then
    mkdir -p "$d/mnt"
    if yes 2>/dev/null | hdiutil attach -nobrowse -readonly -noautoopen -noverify -mountpoint "$d/mnt" "$f" >/dev/null 2>&1; then
      echo "$d/mnt"; return
    fi
  fi
  echo "$d/x"
}
release() { [ -d "$1/mnt" ] && hdiutil detach -quiet -force "$1/mnt" >/dev/null 2>&1; rm -rf "$1"; }

inspect_arch() { # installer -> arm | intel | unknown
  local d scan a found="" app exe bin
  d="$WORK/i.$RANDOM"; scan=$(unpack "$1" "$d")
  while IFS= read -r app; do
    exe=$(bundle_exe "$app") || continue
    a=$(macho_arch "$exe")
    if [ "$a" = arm ] || [ "$a" = intel ]; then found="$a"; break; fi
  done < <(find_apps "$scan")
  if [ -z "$found" ]; then
    while IFS= read -r bin; do
      a=$(macho_arch "$bin")
      if [ "$a" = arm ]; then found=arm; break; fi
      [ "$a" = intel ] && found=intel
    done < <(find "$scan" -type f -perm -u+x 2>/dev/null | head -400)
  fi
  release "$d"; echo "${found:-unknown}"
}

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

section_title() {
  case "$1" in
    NATIVE_DOWNLOADED)   echo "Native installer downloaded and verified" ;;
    UPDATE_IN_APP_STORE) echo "Newer version in the App Store" ;;
    NATIVE_REPORTED)     echo "Native version reported - get it from the developer" ;;
    ACTION)              echo "Known situation - see note" ;;
    NO_NATIVE_FOUND)     echo "No native version found - plan a replacement" ;;
    UNKNOWN)             echo "Nothing found online - check with the developer" ;;
  esac
}
short_status() {
  case "$1" in
    NATIVE_DOWNLOADED) echo "native ready" ;; UPDATE_IN_APP_STORE) echo "App Store update" ;;
    NATIVE_REPORTED) echo "native reported" ;; ACTION) echo "see note" ;;
    NO_NATIVE_FOUND) echo "no fix yet" ;; *) echo "unknown" ;;
  esac
}

# ---------------------------------------------------------------- online sources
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
mas_lookup() { # bundle id -> version \t seller \t store url \t seller url  (user's store, then US)
  [ -n "$JQ" ] || return 1
  local cc r
  for cc in "$STORE_CC" us; do
    r=$(fetch "https://itunes.apple.com/lookup?bundleId=$1&entity=macSoftware&country=$cc" 15 | \
      "$JQ" -r '.results[0] // empty | [(.version // ""), (.sellerName // ""), (.trackViewUrl // ""), (.sellerUrl // "")] | @tsv' 2>/dev/null)
    if [ -n "$r" ]; then
      [ "$cc" != "$STORE_CC" ] && r="$r$(printf '\t')US store only"
      printf '%s\n' "$r"; return 0
    fi
    [ "$STORE_CC" = us ] && break
  done
  return 1
}

sparkle_latest() { # feed -> version \t url
  local xml="$WORK/feed.xml" n i it v u
  fetch "$1" 25 > "$xml" && [ -s "$xml" ] || return 1
  n=$(xmllint --xpath 'count(//*[local-name()="item"])' "$xml" 2>/dev/null); n=${n%%.*}
  [ -n "$n" ] && [ "$n" -gt 0 ] 2>/dev/null || return 1
  [ "$n" -gt 60 ] && n=60
  i=1
  while [ "$i" -le "$n" ]; do
    it="(//*[local-name()=\"item\"])[$i]"
    v=$(xmllint --xpath "string($it/*[local-name()=\"enclosure\"]/@*[local-name()=\"shortVersionString\"])" "$xml" 2>/dev/null)
    [ -n "$v" ] || v=$(xmllint --xpath "string($it/*[local-name()=\"shortVersionString\"])" "$xml" 2>/dev/null)
    [ -n "$v" ] || v=$(xmllint --xpath "string($it/*[local-name()=\"enclosure\"]/@*[local-name()=\"version\"])" "$xml" 2>/dev/null)
    u=$(xmllint --xpath "string($it/*[local-name()=\"enclosure\"]/@url)" "$xml" 2>/dev/null)
    [ -n "$v" ] && [ -n "$u" ] && printf '%s\t%s\n' "$(ver_clean "$v")" "$u"
    i=$((i+1))
  done | sort -t "$TAB" -k1,1V | tail -1
}

BREW_READY=0
brew_index() { # downloads Homebrew's cask catalogue once a day and indexes it by app name
  [ -n "$JQ" ] || return
  local c="$CACHE/cask.json" age=999999
  [ -s "$c" ] && age=$(( $(date +%s) - $(stat -f %m "$c") ))
  if [ "$age" -gt 86400 ]; then
    say "  refreshing Homebrew catalogue..."
    fetch "https://formulae.brew.sh/api/cask.json" 180 > "$c.tmp" && [ -s "$c.tmp" ] && mv "$c.tmp" "$c"
    rm -f "$c.tmp"
  fi
  [ -s "$c" ] || return
  "$JQ" -r '.[] | .token as $t | (.artifacts // [])[] | select(type=="object" and has("app")) | .app as $a
    | (if (($a|length) > 1 and ($a[1]|type)=="object" and ($a[1].target != null)) then ($a[1].target|tostring) else ($a[0]|tostring) end)
    | split("/") | last | ascii_downcase | "\(.)\t\($t)"' "$c" > "$WORK/cask_index.tsv" 2>/dev/null
  "$JQ" -r '.[] | .url as $u | ((.variations // {}) | to_entries | map(select(.key | test("linux") | not))) as $v
    | (reduce $v[] as $x ({}; .[$x.key] = ($x.value.url // $u))) as $m
    | ([$v[].key | sub("^arm64_"; "")] | unique) as $names
    | ([$names[] | select(($m["arm64_" + .] // $u) != ($m[.] // $u))] | length) as $split
    | (([$v[] | select(.key | startswith("arm64_")) | .value.url // empty] | first) // $u) as $arm
    | [.token, ((.version // "") | split(",")[0]), (.homepage // ""), ($arm // ""),
       ((.depends_on.arch // []) | map(.type) | unique | join(",")), (if $split > 0 then "split" else "single" end)] | @tsv' \
    "$c" > "$WORK/cask_details.tsv" 2>/dev/null
  [ -s "$WORK/cask_index.tsv" ] && BREW_READY=1
}
brew_lookup() { # app file name -> token \t version \t homepage \t arm url \t arch \t split
  [ "$BREW_READY" -eq 1 ] || return 1
  local tok; tok=$(awk -F'\t' -v n="$(lower "$1")" '$1==n {print $2; exit}' "$WORK/cask_index.tsv")
  [ -n "$tok" ] && awk -F'\t' -v t="$tok" '$1==t {print; exit}' "$WORK/cask_details.tsv"
}

github_repo() { # any text -> owner/repo of the first github.com link
  printf '%s' "$1" | grep -oE 'github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' | head -1 | \
    sed -E 's#github\.com/##; s#\.git$##'
}
github_latest() { # owner/repo -> version \t url of the best macOS asset (arm64 > universal > mac)
  [ -n "$JQ" ] || return 1
  local json list best
  json=$(curl -fsSL -m 25 -A "$UA" -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$1/releases/latest" 2>/dev/null) || return 1
  list=$(printf '%s' "$json" | "$JQ" -r '.tag_name as $v | .assets[] | "\($v)\t\(.browser_download_url)"' 2>/dev/null)
  list=$(printf '%s\n' "$list" | grep -iE '\.(dmg|zip|pkg|tar\.gz|tar\.bz2|tgz)$' | grep -viE 'blockmap|windows|win32|win64|[-_.]win[-_.]|linux|\.exe|\.msi')
  # prefer .zip, then .dmg, then .pkg (a pkg needs an admin password to install)
  list=$(printf '%s\n' "$list" | awk '{p=3} /\.zip$/{p=0} /\.dmg$/{p=1} /\.pkg$/{p=2} {print p "\t" $0}' | sort -s -n -k1,1 | cut -f2-)
  best=$(printf '%s\n' "$list" | grep -iE 'arm64|aarch64|apple.?silicon|m1' | head -1)
  [ -n "$best" ] || best=$(printf '%s\n' "$list" | grep -iE 'universal' | head -1)
  [ -n "$best" ] || best=$(printf '%s\n' "$list" | grep -iE 'mac|darwin|osx|\.dmg$' | grep -viE 'x64|x86_64|intel|amd64' | head -1)
  [ -n "$best" ] && printf '%s\n' "$best"
}

yaml_get() { # key file -> first value (simple YAML)
  grep -E "^[[:space:]]*$1:" "$2" 2>/dev/null | head -1 | \
    sed -E "s/^[^:]*:[[:space:]]*//; s/^[\"']//; s/[\"'][[:space:]]*\$//; s/[[:space:]]+\$//"
}

electron_latest() { # app -> version \t url   (electron-updater: Contents/Resources/app-update.yml)
  local y="$1/Contents/Resources/app-update.yml" prov ch base b p r lm v files best
  [ -f "$y" ] || return 1
  prov=$(yaml_get provider "$y"); ch=$(yaml_get channel "$y"); [ -n "$ch" ] || ch=latest
  case "$prov" in
    github)  github_latest "$(yaml_get owner "$y")/$(yaml_get repo "$y")"; return ;;
    generic) base=$(yaml_get url "$y") ;;
    s3)      b=$(yaml_get bucket "$y"); p=$(yaml_get path "$y"); r=$(yaml_get region "$y")
             base="https://$b.s3${r:+.$r}.amazonaws.com${p:+/${p#/}}" ;;
    spaces)  p=$(yaml_get path "$y")
             base="https://$(yaml_get name "$y").$(yaml_get region "$y").digitaloceanspaces.com${p:+/${p#/}}" ;;
    *) return 1 ;;
  esac
  [ -n "$base" ] || return 1
  base="${base%/}"; lm="$WORK/latest-mac.yml"
  fetch "$base/$ch-mac.yml" 20 > "$lm" && [ -s "$lm" ] || return 1
  v=$(yaml_get version "$lm")
  files=$(grep -E '^[[:space:]]*(-[[:space:]]*)?(url|path):' "$lm" | \
    sed -E "s/^[^:]*:[[:space:]]*//; s/^[\"']//; s/[\"'][[:space:]]*\$//" | grep -iE '\.(zip|dmg|pkg)$' | awk '!s[$0]++')
  best=$(printf '%s\n' "$files" | grep -iE 'arm64|aarch64' | head -1)
  [ -n "$best" ] || best=$(printf '%s\n' "$files" | grep -i universal | head -1)
  [ -n "$best" ] || best=$(printf '%s\n' "$files" | grep -viE 'x64|x86_64|intel' | head -1)
  [ -n "$best" ] || return 1
  case "$best" in http*://*) ;; *) best="$base/$(printf '%s' "$best" | sed 's/ /%20/g')" ;; esac
  printf '%s\t%s\n' "$v" "$best"
}

vendor_links() { # homepage -> candidate lines for Apple silicon / universal downloads linked on the site
  local home="${1%/}" origin pg l
  case "$home" in ""|*github.com*|*apps.apple.com*) return 1 ;; esac
  origin=$(printf '%s' "$home" | sed -E 's#^(https?://[^/]+).*#\1#')
  for pg in "$home" "$home/download" "$home/downloads" "$origin/download"; do fetch "$pg" 15; echo; done > "$WORK/vendor.html"
  [ -s "$WORK/vendor.html" ] || return 1
  grep -oE "[Hh][Rr][Ee][Ff]=[\"'][^\"']+[\"']" "$WORK/vendor.html" | \
    sed -E "s/^[Hh][Rr][Ee][Ff]=[\"']//; s/[\"']\$//; s/&amp;/\&/g" | \
    grep -iE '\.(dmg|zip|pkg)(\?|#|$)' | \
    grep -iE 'arm64|aarch64|apple[-_ ]?silicon|universal|[-_.]arm[-_.]|[-_.]m1[-_.]' | \
    awk '!s[$0]++' | head -3 | while IFS= read -r l; do
      case "$l" in
        http*://*) ;;
        //*) l="https:$l" ;;
        /*)  l="$origin$l" ;;
        *)   l="$home/$l" ;;
      esac
      printf 'vendor site\t\t%s\tforce\n' "$l"
    done
}

rosettacheck() { # bundle id -> status \t version   (community sightings)
  local t s v
  t=$(fetch "https://rosettacheck.com/apps/$1" 15 | strip_tags) || return 1
  case "$t" in
    *"Native Version Spotted"*) s="native" ;;
    *"Intel Only"*) s="intel" ;;
    *) return 1 ;;
  esac
  v=$(printf '%s' "$t" | grep -oE '(Apple Silicon|Universal) version (latest )?seen at v[0-9][0-9A-Za-z._-]*' | head -1 | sed -E 's/.* v//')
  printf '%s\t%s\n' "$s" "$v"
}
doesitarm() { # name -> status \t version
  local t s v
  t=$(fetch "https://doesitarm.com/app/$(slugify "$1")" 15 | strip_tags) || return 1
  case "$t" in
    *"Native Apple Silicon Support"*) s="native" ;;
    *"Reported not working"*) s="broken" ;;
    *"works via Rosetta"*|*"not yet been reported"*) s="intel" ;;
    *) return 1 ;;
  esac
  v=$(printf '%s' "$t" | grep -oE 'Native Apple Silicon Support (reported )?as of v[0-9][0-9A-Za-z._-]*' | head -1 | sed -E 's/.* v//')
  printf '%s\t%s\n' "$s" "$v"
}

catalog_line() { # optional known fixes, by bundle id (ID ending in * = prefix)
  [ -f "$CATALOG" ] || return 1
  awk -F'|' -v b="$1" 'function t(s){gsub(/^[ \t]+|[ \t]+$/,"",s);return s}
    /^[ \t]*#/ || NF < 3 {next}
    {c=t($1); if (c==b) {print; exit}
     if (substr(c,length(c))=="*" && index(b,substr(c,1,length(c)-1))==1) {print; exit}}' "$CATALOG"
}

# ---------------------------------------------------------------- download + install
download_verify() { # name version url source -> sets DL_FILE, DL_ARCH
  local safe fname dest
  DL_FILE=""; DL_ARCH=""
  safe=$(printf '%s' "$1" | sed -E 's/[^A-Za-z0-9._-]+/_/g; s/_+$//')
  fname=$(basename "${3%%\?*}"); case "$fname" in *.*) ;; *) fname="${safe}_$(ver_clean "$2").download" ;; esac
  mkdir -p "$INST/$safe"; dest="$INST/$safe/$fname"
  if [ ! -s "$dest" ] || [ "$REFRESH" -eq 1 ]; then
    say "    downloading $fname ($4)"
    curl -fL --retry 2 -m 1800 -A "$UA" -o "$dest.part" "$3" 2>/dev/null || { rm -f "$dest.part"; say "    download failed"; return 1; }
    mv "$dest.part" "$dest"
  fi
  DL_ARCH=$(inspect_arch "$dest")
  if [ "$DL_ARCH" = intel ]; then
    mkdir -p "$NOTNATIVE"; mv -f "$dest" "$NOTNATIVE/"; rmdir "$INST/$safe" 2>/dev/null
    say "    $4 build is still Intel-only - set aside"
    return 1
  fi
  DL_FILE="$dest"
}

install_file() { # installer, old app path
  local f="$1" old="$2" d scan app n=0 first="" dir
  case "$(lower "$f")" in
    *.pkg) mkdir -p "$REPL"; mv "$old" "$REPL/" 2>/dev/null || sudo mv "$old" "$REPL/"
           sudo installer -pkg "$f" -target / >/dev/null && return 0; return 1 ;;
  esac
  d="$WORK/x.$RANDOM"; scan=$(unpack "$f" "$d")
  while IFS= read -r app; do n=$((n+1)); [ "$n" -eq 1 ] && first="$app"; done < <(find_apps "$scan")
  if [ "$n" -ne 1 ] || case "$(basename "$first")" in *[Ii]nstall*) true ;; *) false ;; esac; then
    release "$d"; open "$f"; INSTALL_NOTE="opened the installer for you to finish"; return 0
  fi
  dir=$(dirname "$old"); mkdir -p "$REPL"
  mv "$old" "$REPL/" 2>/dev/null || sudo mv "$old" "$REPL/"
  ditto "$first" "$dir/$(basename "$first")" 2>/dev/null || sudo ditto "$first" "$dir/$(basename "$first")"
  release "$d"; INSTALL_NOTE="installed to $dir/$(basename "$first")"
}


# ---------------------------------------------------------------- browse results in Terminal
item_view() { # result-line index total -> 0 back, 1 quit
  local st name ver app dev detail file links bid store l
  IFS="$US" read -r st name ver app dev detail file links bid <<EOF
$1
EOF
  store=$(printf '%s\n' $links | grep -m1 'apps.apple.com')
  while :; do
    say ""
    say "  ----------------------------------------------------------------------"
    say "  [$2/$3] $name${ver:+ $ver}"
    say "  ----------------------------------------------------------------------"
    say "  Status:     $(section_title "$st")"
    say "  Location:   $app$([ -e "$app" ] || echo '   (no longer there)')"
    [ -n "$dev" ] && say "  Developer:  $dev"
    [ -n "$bid" ] && say "  Bundle ID:  $bid"
    [ -n "$detail" ] && { say "  Details:"; wrap "$detail" 84 "              "; }
    [ -n "$file" ] && say "  Installer:  $file$([ -f "$file" ] || echo '   (missing)')"
    if [ -n "$links" ]; then say "  Links:"; for l in $links; do say "              $l"; done; fi
    say ""
    [ -n "$file" ] && [ -f "$file" ] && [ -e "$app" ] && say "   i) Install the native version now (old copy is moved aside, not deleted)"
    [ -n "$store" ] && say "   s) Open it in the App Store"
    [ -n "$links" ] && say "   o) Open a link"
    say "   r) Look it up again now"
    say "   f) Show in Finder          c) Copy the app's path"
    [ -n "$file" ] && [ -f "$file" ] && say "   d) Show the downloaded installer"
    say "   Enter) Back to the list    q) Quit"
    menu_read "  Choose: "
    case "$(lower "$REPLY")" in
      i) if [ -n "$file" ] && [ -f "$file" ] && [ -e "$app" ]; then
           menu_read "    Install the native $name now? [y/N] "
           case "$(lower "$REPLY")" in
             y|yes) INSTALL_NOTE=""
                    if install_file "$file" "$app"; then say "    $name: ${INSTALL_NOTE:-installed}"; else say "    Install failed - the installer is still at $file"; fi ;;
             *) say "    Not installed." ;;
           esac
         else say "    No downloaded installer for this one."; fi ;;
      s) [ -n "$store" ] && open "$store" >/dev/null 2>&1 ;;
      o) pick_link "$links" ;;
      r) ( ROSETTA_SNIFFER_HOME="$DATA" /bin/bash "$ROOT/rosetta_sniffer.sh" --scan --quiet --only "$name" ) ; say "    Done - the new report is in $REPORTS" ;;
      f) if [ -e "$app" ]; then open -R "$app"; else open "$(dirname "$app")"; fi ;;
      c) copy_text "$app" ;;
      d) [ -n "$file" ] && open -R "$file" ;;
      ""|b|back) return 0 ;;
      q|quit) return 1 ;;
      *) say "    Type one of the letters above." ;;
    esac
  done
}
browse_results() { # results file
  local f="$1" total i st name ver
  total=$(grep -c . "$f" 2>/dev/null)
  [ "${total:-0}" -gt 0 ] || { say "  Nothing to browse - no Intel-only apps in these results."; return 0; }
  while :; do
    say ""; say "  Results: $total Intel-only app$([ "$total" -eq 1 ] || echo s)"
    i=0
    while IFS="$US" read -r st name ver _; do
      i=$((i+1)); printf '  %3d) %-36.36s %-14.14s %s\n' "$i" "$name" "$ver" "$(short_status "$st")"
    done < "$f"
    menu_read "
  Number to open (Enter or q to finish): "
    case "$REPLY" in ""|q|Q) return 0 ;; esac
    case "$REPLY" in *[!0-9]*) say "  Type a number from the list."; continue ;; esac
    if [ "$REPLY" -lt 1 ] || [ "$REPLY" -gt "$total" ]; then say "  Pick 1-$total."; continue; fi
    item_view "$(sed -n "${REPLY}p" "$f")" "$REPLY" "$total" || return 0
  done
}
latest_results() { ls -t "$REPORTS"/Rosetta_Sniffer_*.dat 2>/dev/null | head -1; }

if [ "$BROWSE" -eq 1 ]; then
  last=$(latest_results)
  [ -n "$last" ] || { echo "No saved results yet in $REPORTS - run a scan first." >&2; exit 2; }
  [ -t 0 ] && [ -r /dev/tty ] || { echo "--browse needs a Terminal window." >&2; exit 2; }
  say "Results from $(basename "${last%.dat}")"
  browse_results "$last"; exit 0
fi

if [ -n "$APPLY_APP$APPLY_FILE" ]; then
  [ -e "$APPLY_APP" ] || { echo "Not found: $APPLY_APP" >&2; exit 2; }
  [ -f "$APPLY_FILE" ] || { echo "Installer not found: $APPLY_FILE (run the scan again)" >&2; exit 2; }
  say "Installing $(basename "$APPLY_FILE") in place of $APPLY_APP"
  a=$(inspect_arch "$APPLY_FILE")
  [ "$a" = intel ] && { echo "That installer is Intel-only - not installing." >&2; exit 1; }
  INSTALL_NOTE=""
  if install_file "$APPLY_FILE" "$APPLY_APP"; then
    say "Done: ${INSTALL_NOTE:-installed}."
    [ -d "$REPL" ] && say "The old Intel app is in $REPL - delete it once the new one works."
    exit 0
  fi
  echo "Install failed - the installer is still at $APPLY_FILE" >&2; exit 1
fi

# ---------------------------------------------------------------- 1. find Intel-only apps
say "Rosetta sniffer v$VERSION - $HOST - macOS $OS_VER"
say "Scanning for Intel-only apps..."
ROOTS="/Applications"
if [ "$(id -u)" -eq 0 ]; then
  for h in /Users/*; do [ -d "$h/Applications" ] && ROOTS="$ROOTS|$h/Applications"; done
else
  [ -d "$HOME/Applications" ] && ROOTS="$ROOTS|$HOME/Applications"
fi
printf '%s\n' "$ROOTS" | tr '|' '\n' | while IFS= read -r r; do find_apps "$r"; done | sort | \
while IFS= read -r app; do
  exe=$(bundle_exe "$app") || continue
  [ "$(macho_arch "$exe")" = intel ] || continue
  bid=$(pl "$app/Contents/Info.plist" CFBundleIdentifier)
  case "$bid" in com.apple.*) continue ;; esac
  printf '%s\n' "$app"
done > "$WORK/intel.txt"
COUNT=$(grep -c . "$WORK/intel.txt")
say "  $COUNT Intel-only apps."

# ---------------------------------------------------------------- --list / menu
if [ "$LIST" -eq 1 ]; then
  while IFS= read -r app; do printf '%s\t%s\n' "$(app_name "$app")" "$app"; done < "$WORK/intel.txt"
  [ "$COUNT" -gt 0 ] && exit 1
  exit 0
fi

rosetta_state() { if /usr/bin/arch -x86_64 /usr/bin/true >/dev/null 2>&1; then echo installed; else echo "not installed"; fi; }
HAS_INTEL_BREW=0; [ -d /usr/local/Homebrew ] && HAS_INTEL_BREW=1
run_fixer() {
  if [ -f "$ROOT/fix_intel_homebrew.sh" ]; then
    say ""; cleanup; trap - EXIT INT TERM
    exec /bin/bash "$ROOT/fix_intel_homebrew.sh"
  fi
  say "  fix_intel_homebrew.sh isn't next to this script."
}
run_audit() {
  if [ -f "$ROOT/rosetta_eol_audit.sh" ]; then
    say ""; cleanup; trap - EXIT INT TERM
    mkdir -p "$REPORTS"
    exec /bin/bash "$ROOT/rosetta_eol_audit.sh" --plugins --outdir "$REPORTS"
  fi
  say "  rosetta_eol_audit.sh isn't next to this script."
}
show_menu() {
  local chip rs i=0 nm
  chip=$(sysctl -n machdep.cpu.brand_string 2>/dev/null); rs=$(rosetta_state)
  say ""
  say "  $(mac_model)  |  ${chip:-Apple silicon}  |  macOS $OS_VER  |  Rosetta 2: $rs"
  if [ "${OS_MAJOR:-0}" -le 27 ]; then
    say "  Intel-only apps keep working through macOS 27 and stop opening on macOS 28 (fall 2027)."
  else
    say "  Full Rosetta support has ended on this macOS version - Intel-only apps most likely no longer open."
  fi
  say ""
  if [ "$COUNT" -eq 0 ]; then
    say "  Good news: no Intel-only apps in Applications. Nothing here stops opening on macOS 28."
    say ""
    say "   1) Deep audit - command-line tools, background helpers, plug-ins"
    [ "$HAS_INTEL_BREW" -eq 1 ] && say "   2) Fix Intel Homebrew - move /usr/local Homebrew to native /opt/homebrew"
    [ -n "$(latest_results)" ] && say "   b) Browse the last results"
    say "   q) Quit"
    return
  fi
  say "  $COUNT Intel-only app$([ "$COUNT" -eq 1 ] || echo s) found:"
  while IFS= read -r app; do
    i=$((i+1)); [ "$i" -le 15 ] || continue
    nm=$(app_name "$app"); say "     - $nm"
  done < "$WORK/intel.txt"
  [ "$COUNT" -gt 15 ] && say "     ...and $((COUNT-15)) more"
  [ "$rs" = installed ] || say "  (Rosetta 2 isn't installed, so these won't open right now.)"
  say ""
  say "   1) Find fixes, download + verify native builds, then ask app by app  (recommended)"
  say "   2) Look up fixes only - no downloads"
  say "   3) Find fixes and install them all without asking"
  say "   4) Just one app..."
  say "   5) Deep audit - command-line tools, background helpers, plug-ins"
  say "   6) Open the files folder (reports, installers)"
  [ "$HAS_INTEL_BREW" -eq 1 ] && say "   7) Fix Intel Homebrew - move /usr/local Homebrew to native /opt/homebrew"
  [ -n "$(latest_results)" ] && say "   b) Browse the last results"
  say "   q) Quit"
}
if [ "$MENU" -eq 1 ]; then
  show_menu
  while :; do
    menu_read "
  Choose: "
    REPLY=$(lower "$REPLY")
    if [ "$COUNT" -eq 0 ]; then
      case "$REPLY" in
        1) run_audit ;;
        2) [ "$HAS_INTEL_BREW" -eq 1 ] && run_fixer; say "  Type 1 or q." ;;
        b) l=$(latest_results); [ -n "$l" ] && { browse_results "$l"; exit 0; }; say "  No saved results yet." ;;
        q|quit|"") exit 0 ;;
        *) say "  Type 1 or q." ;;
      esac
      continue
    fi
    case "$REPLY" in
      1) break ;;
      2) DOWNLOAD=0; break ;;
      3) menu_read "  Install every fix found without asking? Old apps are moved aside, not deleted. Type \"yes\": "
         if [ "$REPLY" = yes ]; then INSTALL=1; DOWNLOAD=1; break; fi
         say "  cancelled." ;;
      4) menu_read "  Part of the app's name: "
         if [ -n "$REPLY" ] && \
            while IFS= read -r app; do app_name "$app"; echo; done < "$WORK/intel.txt" | grep -qiF -- "$REPLY"; then
           ONLY="$REPLY"; break
         fi
         say "  None of the Intel-only apps above match \"$REPLY\"." ;;
      5) run_audit ;;
      6) open "$DATA" >/dev/null 2>&1; say "  Opened $DATA" ;;
      7) [ "$HAS_INTEL_BREW" -eq 1 ] && run_fixer; say "  Type a number from the list, or q." ;;
      b) l=$(latest_results); [ -n "$l" ] && { browse_results "$l"; exit 0; }; say "  No saved results yet." ;;
      q|quit) say "  Nothing changed."; exit 4 ;;
      *) say "  Type a number from the list, or q." ;;
    esac
  done
  say ""
fi
[ "$COUNT" -gt 0 ] && [ -n "$JQ" ] && brew_index

# ---------------------------------------------------------------- 2-3. look up, download, verify
: > "$WORK/results"
while IFS= read -r app; do
  ip="$app/Contents/Info.plist"
  name=$(app_name "$app")
  if [ -n "$ONLY" ]; then case "$(lower "$name")" in *"$(lower "$ONLY")"*) ;; *) continue ;; esac; fi
  bid=$(pl "$ip" CFBundleIdentifier)
  ver=$(pl "$ip" CFBundleShortVersionString); [ -n "$ver" ] || ver=$(pl "$ip" CFBundleVersion)
  feed=$(pl "$ip" SUFeedURL)
  dev=$(/usr/bin/codesign -dv --verbose=2 "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1 | sed -E 's/^[^:]*: //')
  [ -n "$dev" ] || dev=$(pl "$ip" NSHumanReadableCopyright)
  say "== $name $ver"

  verdict=""; detail=""; file=""; links=""; mseller=""; bhome=""; cands="$WORK/cands"; : > "$cands"
  addlink() { links="${links:+$links }$1"; }

  # optional catalog entry
  cl=$(catalog_line "$bid")
  if [ -n "$cl" ]; then
    IFS='|' read -r _ _ csrc _ cnote <<EOF
$cl
EOF
    csrc=$(trim "$csrc"); cnote=$(trim "$cnote")
    printf '%s\n' "$csrc" | sed 's/[[:space:]]*>[[:space:]]*/\
/g' | while IFS= read -r s; do
      s=$(trim "$s"); k="${s%%:*}"; a="${s#*:}"
      case "$k" in
        github)  r="${a%%:*}"; github_latest "$r" | sed "s/^/catalog-github$TAB/" ;;
        cask)    [ -n "$JQ" ] && fetch "https://formulae.brew.sh/api/cask/$a.json" 20 | "$JQ" -r '.url as $u | "\((.version // "")|split(",")[0])\t\((((.variations // {})|to_entries|map(select(.key|startswith("arm64_")))|.[0].value.url) // $u))"' 2>/dev/null | sed "s/^/catalog-homebrew$TAB/" ;;
        sparkle) sparkle_latest "$a" | sed "s/^/catalog-feed$TAB/" ;;
        mas)     printf 'link\thttps://apps.apple.com/%s/app/id%s\n' "$STORE_CC" "$a" ;;
        page)    printf 'link\t%s\n' "$a" ;;
        manual)  printf 'note\t%s\n' "$a" ;;
      esac
    done > "$WORK/catalog.out"
    while IFS="$TAB" read -r k a b; do
      case "$k" in
        link) addlink "$a" ;;
        note) detail="${detail:+$detail. }$a" ;;
        *) printf '%s\t%s\t%s\tforce\n' "$k" "$a" "$b" >> "$cands" ;;
      esac
    done < "$WORK/catalog.out"
    [ -n "$cnote" ] && detail="${detail:+$detail. }$cnote"
  fi

  # App Store
  m=$(mas_lookup "$bid")
  if [ -n "$m" ]; then
    mver=$(printf '%s' "$m" | cut -f1); murl=$(printf '%s' "$m" | cut -f3); mseller=$(printf '%s' "$m" | cut -f4)
    [ -n "$(printf '%s' "$m" | cut -f5)" ] && detail="${detail:+$detail. }Not sold in your App Store region ($(printf '%s' "$STORE_CC" | tr '[:lower:]' '[:upper:]')) - US store shown"
    addlink "$murl"
    if ver_gt "$mver" "$ver"; then
      verdict="UPDATE_IN_APP_STORE"; detail="${detail:+$detail. }App Store has $mver (you have $ver)"
    elif [ -d "$app/Contents/_MASReceipt" ]; then
      detail="${detail:+$detail. }App Store version $mver is what you have, and it's Intel-only"
    fi
  fi

  # the app's own update feed
  if [ -n "$feed" ]; then
    s=$(sparkle_latest "$feed")
    [ -n "$s" ] && printf 'update feed\t%s\n' "$s" >> "$cands"
  fi
  # Electron apps' own update feed (often lists separate arm64 builds)
  e=$(electron_latest "$app")
  [ -n "$e" ] && printf 'Electron update feed\t%s\tforce\n' "$e" >> "$cands"

  # Homebrew + GitHub
  b=$(brew_lookup "$(basename "$app")")
  ghsrc="$feed $(pl "$ip" NSHumanReadableCopyright)"
  if [ -n "$b" ]; then
    btok=$(printf '%s' "$b" | cut -f1); bver=$(printf '%s' "$b" | cut -f2); bhome=$(printf '%s' "$b" | cut -f3)
    burl=$(printf '%s' "$b" | cut -f4); barch=$(printf '%s' "$b" | cut -f5); bsplit=$(printf '%s' "$b" | cut -f6)
    addlink "$bhome"; ghsrc="$ghsrc $bhome $burl"
    if [ "$barch" = intel ]; then
      detail="${detail:+$detail. }Homebrew lists $btok as Intel-only"
    elif [ "$bsplit" = split ]; then
      printf 'Homebrew (%s)\t%s\t%s\tforce\n' "$btok" "$bver" "$burl" >> "$cands"
    else
      printf 'Homebrew (%s)\t%s\t%s\n' "$btok" "$bver" "$burl" >> "$cands"
    fi
  fi
  repo=$(github_repo "$ghsrc")
  if [ -n "$repo" ]; then
    g=$(github_latest "$repo")
    [ -n "$g" ] && printf 'GitHub (%s)\t%s\tforce\n' "$repo" "$g" >> "$cands"
  fi

  # the vendor's own website, when no feed/Homebrew/GitHub source turned up
  if [ ! -s "$cands" ]; then
    for h in "$bhome" "$mseller"; do
      [ -n "$h" ] || continue
      vendor_links "$h" >> "$cands" && [ -s "$cands" ] && break
    done
  fi

  # community reports
  rc=$(rosettacheck "$bid"); dia=$(doesitarm "$name")
  rcs=$(printf '%s' "$rc" | cut -f1); rcv=$(printf '%s' "$rc" | cut -f2)
  dis=$(printf '%s' "$dia" | cut -f1); div=$(printf '%s' "$dia" | cut -f2)
  [ -n "$rc" ] && addlink "https://rosettacheck.com/apps/$bid"
  [ -n "$dia" ] && addlink "https://doesitarm.com/app/$(slugify "$name")"

  # try downloads: newer versions, or arch-specific builds ("force")
  if [ "$DOWNLOAD" -eq 1 ]; then
    while IFS="$TAB" read -r src cver curl_ force; do
      [ -n "$curl_" ] || continue
      if [ "$force" != force ] && ! ver_gt "$cver" "$ver" && [ -n "$cver" ]; then
        detail="${detail:+$detail. }Newest from $src is $cver - same Intel build you have"
        continue
      fi
      if download_verify "$name" "$cver" "$curl_" "$src"; then
        file="$DL_FILE"; verdict="NATIVE_DOWNLOADED"
        detail="${detail:+$detail. }$src $cver verified $DL_ARCH$([ "$DL_ARCH" = unknown ] && echo ' (could not confirm - check)')"
        break
      fi
    done < "$cands"
  elif [ -s "$cands" ]; then
    detail="${detail:+$detail. }Downloads available (run without --no-download): $(cut -f1,2 "$cands" | tr '\t\n' ' ;')"
  fi

  if [ -z "$verdict" ]; then
    if [ "$rcs" = native ] || [ "$dis" = native ]; then
      verdict="NATIVE_REPORTED"
      detail="${detail:+$detail. }Community reports a native version${rcv:+ (v$rcv)}${div:+ (as of v$div)} - get it from the developer"
    elif [ -n "$cl" ] && grep -q '^note' "$WORK/catalog.out"; then
      verdict="ACTION"
    elif [ "$rcs" = intel ] || [ "$dis" = intel ] || [ "$dis" = broken ] || [ -n "$detail" ]; then
      verdict="NO_NATIVE_FOUND"
    else
      verdict="UNKNOWN"; detail="${detail:+$detail. }No information found online"
    fi
  fi

  INSTALL_NOTE=""
  if [ "$INSTALL" -eq 1 ] && [ -n "$file" ]; then
    install_file "$file" "$app" && detail="$detail. ${INSTALL_NOTE:-installed}"
  fi
  say "    -> $verdict"
  printf '%s\n' "$verdict$US$name$US$ver$US$app$US$dev$US$detail$US$file$US$links$US$bid" >> "$WORK/results"
done < "$WORK/intel.txt"

# ---------------------------------------------------------------- 4. heads-up
mkdir -p "$REPORTS"
n_of() { grep -c "^$1$US" "$WORK/results"; }
N_DL=$(n_of NATIVE_DOWNLOADED); N_STORE=$(n_of UPDATE_IN_APP_STORE); N_REP=$(n_of NATIVE_REPORTED)
N_NONE=$(( $(n_of NO_NATIVE_FOUND) + $(n_of ACTION) + $(n_of UNKNOWN) ))

if [ "${OS_MAJOR:-0}" -le 27 ]; then
  DEADLINE="These apps keep working through macOS 27 and stop opening on macOS 28 (expected fall 2027)."
else
  DEADLINE="General Rosetta support has ended on this macOS version - these apps most likely no longer open."
fi


{
  echo "Rosetta sniffer - $HOST - $(date '+%Y-%m-%d %H:%M') - macOS $OS_VER - App Store region $(printf '%s' "$STORE_CC" | tr '[:lower:]' '[:upper:]')"
  echo "$DEADLINE"
  echo "Intel-only apps: $COUNT  |  native downloaded: $N_DL  |  App Store update: $N_STORE  |  native reported: $N_REP  |  no fix found: $N_NONE"
  for st in NATIVE_DOWNLOADED UPDATE_IN_APP_STORE NATIVE_REPORTED ACTION NO_NATIVE_FOUND UNKNOWN; do
    grep -q "^$st$US" "$WORK/results" || continue
    echo ""; echo "== $(section_title "$st")"
    grep "^$st$US" "$WORK/results" | while IFS="$US" read -r _ name ver app dev detail file links _; do
      echo "- $name $ver${dev:+  ($dev)}"; echo "    $app"
      [ -n "$detail" ] && echo "    $detail"
      [ -n "$file" ] && echo "    installer: ${file#$DATA/}"
      for l in $links; do echo "    $l"; done
    done
  done
} > "$TXT"

prune_actions
SNIFF="$ROOT/rosetta_sniffer.sh"; AUDIT="$ROOT/rosetta_eol_audit.sh"; FIXER="$ROOT/fix_intel_homebrew.sh"
{
  cat <<EOF
<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Rosetta sniffer - $(html "$HOST")</title>
<style>
body{font:clamp(13px,0.45vw + 8px,16px)/1.45 -apple-system,system-ui,sans-serif;margin:32px auto;width:94vw;max-width:1500px;color:#1d1d1f}
h1{font-size:22px;margin:0 0 4px;text-align:center} .sub{color:#6e6e73;margin:0 0 18px;text-align:center}
.tiles{display:flex;gap:10px;flex-wrap:wrap;justify-content:center;margin:0 0 18px}
.tile{border:1px solid #d2d2d7;border-radius:10px;padding:10px 14px;flex:1 1 140px;max-width:220px;text-align:center}
.tile b{display:block;font-size:1.6em}
h2{font-size:16px;margin:30px 0 8px;padding-bottom:6px;border-bottom:1px solid #e5e5ea;text-align:center}
table{width:100%;border-collapse:collapse;table-layout:fixed}
th,td{text-align:center;vertical-align:top;padding:8px 10px;overflow-wrap:anywhere}
th:first-child,td:first-child{text-align:left}
th{font-size:.85em;font-weight:600;color:#6e6e73;border-bottom:1px solid #d2d2d7}
td{border-bottom:1px solid #f2f2f7}
.n{font-weight:600} .p{color:#6e6e73;font-size:.85em;margin-top:2px} .v{color:#6e6e73}
td.l a{display:block;font-size:.93em;margin:0 0 3px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
@media (max-width:760px){
  table,tbody,tr,td{display:block;width:100%} colgroup,tr:first-child{display:none}
  tr{border-bottom:1px solid #e5e5ea;padding:6px 0} td{border:0;padding:4px 6px;text-align:center}
  td:first-child{text-align:center}
  td[data-label]:not(:first-child)::before{content:attr(data-label);display:block;font-size:.8em;color:#6e6e73}
}
.ok{color:#1a7f37} .warn{color:#b25000} .bad{color:#c00}
@media (prefers-color-scheme:dark){body{background:#1c1c1e;color:#f2f2f7}a{color:#6cb8ff}a:visited{color:#c7c7cc}a:hover{color:#9ad0ff}.tile{border-color:#3a3a3c}h2{border-color:#3a3a3c}th{border-color:#3a3a3c;color:#a1a1a6}td,tr{border-color:#2c2c2e}.p,.v,td[data-label]::before{color:#a1a1a6}}
</style>
EOF
  ui_assets
  cat <<EOF
</head><body>
<h1>Rosetta sniffer - $(html "$HOST")</h1>
<p class="sub">$(date '+%Y-%m-%d %H:%M') &middot; macOS $(html "$OS_VER") &middot; App Store region $(printf '%s' "$STORE_CC" | tr '[:lower:]' '[:upper:]') &middot; $(html "$DEADLINE")</p>
<div class="tiles">
<div class="tile"><b>$COUNT</b>Intel-only apps</div>
<div class="tile"><b class="ok">$N_DL</b>native installers ready</div>
<div class="tile"><b class="ok">$N_STORE</b>App Store updates</div>
<div class="tile"><b class="warn">$N_REP</b>native reported</div>
<div class="tile"><b class="bad">$N_NONE</b>no fix found</div>
</div>
EOF
  # actions for the whole Mac
  echo '<div class="acts">'
  run_button "Scan again" "$(new_action "Run Rosetta Sniffer again" "Scans this Mac again, looks up fixes, downloads and checks native builds, then asks app by app." env ROSETTA_SNIFFER_HOME="$DATA" /bin/bash "$SNIFF" --scan)" "Scan this Mac again"
  [ -f "$AUDIT" ] && run_button "Deep audit" "$(new_action "Run the deep audit" "Checks command-line tools, background helpers and plug-ins for Intel-only code, and opens a report like this one." /bin/bash "$AUDIT" --plugins --outdir "$REPORTS")" "Command-line tools, helpers and plug-ins"
  [ -d /usr/local/Homebrew ] && [ -f "$FIXER" ] && run_button "Fix Intel Homebrew" "$(new_action "Fix Intel Homebrew" "Moves your Intel Homebrew (/usr/local) to native Homebrew (/opt/homebrew). Every step asks first; removing the Intel one needs you to type yes." /bin/bash "$FIXER")" "Move /usr/local Homebrew to /opt/homebrew"
  copy_button "/bin/bash $(printf '%q' "$SNIFF") --browse" "Copy: browse in Terminal"
  echo '</div>'
  [ "$ACTIONS" -eq 1 ] && echo '<p class="hint">Blue buttons open the Rosetta Sniffer app, which shows exactly what will run and asks first. No app? Use Copy and paste into Terminal.</p>'
  if [ "$COUNT" -gt 0 ]; then
    echo '<div class="bar"><div class="row1"><input id="q" type="search" placeholder="Search apps, developers, paths, details...  ( / )" autocomplete="off"><span id="cnt"></span></div><div class="chips"><span class="gl">Status</span>'
    for st in NATIVE_DOWNLOADED UPDATE_IN_APP_STORE NATIVE_REPORTED ACTION NO_NATIVE_FOUND UNKNOWN; do
      n=$(n_of "$st"); [ "$n" -gt 0 ] && chip status "$st" "$(short_status "$st")" "$n"
    done
    echo '</div></div>'
  fi
  for st in NATIVE_DOWNLOADED UPDATE_IN_APP_STORE NATIVE_REPORTED ACTION NO_NATIVE_FOUND UNKNOWN; do
    grep -q "^$st$US" "$WORK/results" || continue
    echo "<section class=\"sec\" data-status=\"$st\"><h2>$(section_title "$st")</h2>"
    echo '<table><colgroup><col style="width:25%"><col style="width:10%"><col style="width:17%"><col style="width:31%"><col style="width:17%"></colgroup>'
    echo '<tr><th>App</th><th>Version</th><th>Developer</th><th>Details</th><th>Links</th></tr>'
    grep "^$st$US" "$WORK/results" | while IFS="$US" read -r _ name ver app dev detail file links _; do
      printf '<tr class="it" data-status="%s" data-kind="app"><td data-label="App"><div class="n">%s</div><div class="p">%s</div></td>' "$st" "$(html "$name")" "$(html "$app")"
      printf '<td class="v" data-label="Version">%s</td><td data-label="Developer">%s</td><td data-label="Details">%s</td><td class="l" data-label="Links">' "$(html "$ver")" "$(html "$dev")" "$(html "$detail")"
      if [ -n "$file" ] && [ -e "$app" ]; then
        run_button "Install" "$(new_action "Install native $name" "Installs the downloaded native build of $name ($(basename "$file")). The current Intel copy is moved to _replaced_intel, not deleted." env ROSETTA_SNIFFER_HOME="$DATA" /bin/bash "$SNIFF" --apply "$app" "$file")" "Install the native build (old copy moved aside)"
      elif [ "$st" != UPDATE_IN_APP_STORE ]; then
        run_button "Check again" "$(new_action "Check $name again" "Looks $name up again online and downloads a native build if one has appeared." env ROSETTA_SNIFFER_HOME="$DATA" /bin/bash "$SNIFF" --scan --only "$name")" "Look this app up again"
      fi
      copy_button "$app" "Copy path"
      [ -n "$file" ] && printf '<a href="file://%s">Open installer</a><a href="file://%s">Show folder</a>' "$(html "$file")" "$(html "$(dirname "$file")")"
      for l in $links; do printf '<a href="%s" title="%s">%s</a>' "$(html "$l")" "$(html "$l")" "$(html "$(printf '%s' "$l" | sed -E 's#https?://([^/]+).*#\1#')")"; done
      echo '</td></tr>'
    done
    echo '</table></section>'
  done
  [ "$COUNT" -eq 0 ] && echo "<p class=\"ok\" style=\"text-align:center\">No Intel-only apps found. Nothing to do.</p>"
  echo "<p class=\"sub\" style=\"margin-top:28px\">Installers: $(html "$INST") &middot; For command-line tools, helpers and plug-ins use Deep audit.</p>"
  echo "</body></html>"
} > "$HTML"
cp "$WORK/results" "${HTML%.html}.dat" 2>/dev/null

cat "$TXT"
say ""; say "Report: $HTML"

if [ "$QUIET" -eq 0 ]; then
  if [ "$COUNT" -eq 0 ]; then
    msg="No Intel-only apps found."
  else
    msg="$COUNT Intel-only apps: $N_DL native installers ready, $N_STORE App Store updates, $N_NONE with no fix yet."
  fi
  osascript -e "display notification \"$msg\" with title \"Rosetta sniffer\" subtitle \"$HOST\" sound name \"Glass\"" >/dev/null 2>&1
  open_in_browser "$HTML"
fi

# ---------------------------------------------------------------- 5. ask: y / n / later
DECIDE="$DATA/decisions.txt"   # bundle id|version|no  = don't ask again for that version
ask() { # question -> 0 yes, 1 no, 2 later, 3 all (confirmed)
  local a c
  while :; do
    printf '%s [y/n/later/all] ' "$1" > /dev/tty
    read -r a < /dev/tty || return 2
    case "$(lower "$(trim "$a")")" in
      y|yes) return 0 ;;
      n|no) return 1 ;;
      l|later|"") return 2 ;;
      a|all)
        printf '    Are you sure? This installs/opens this and EVERY remaining fix without asking.\n    Type "yes" to confirm (anything else cancels): ' > /dev/tty
        read -r c < /dev/tty || c=""
        [ "$(trim "$c")" = "yes" ] && return 3
        printf '    cancelled.\n' > /dev/tty ;;
    esac
  done
}
if [ "$INSTALL" -eq 0 ] && [ "$QUIET" -eq 0 ] && [ -t 0 ] && [ -r /dev/tty ] && \
   grep -qE "^(NATIVE_DOWNLOADED|UPDATE_IN_APP_STORE)$US" "$WORK/results"; then
  say ""; say "Fixes available - install now? (n = don't ask again for this version, later = ask next run, all = do every remaining fix)"
  ALL=0
  grep -E "^(NATIVE_DOWNLOADED|UPDATE_IN_APP_STORE)$US" "$WORK/results" | \
  while IFS="$US" read -r st name ver app dev detail file links bid; do
    key="$bid|$ver"
    if grep -Fxq "$key|no" "$DECIDE" 2>/dev/null; then say "  $name: skipped (you said no to this version before)"; continue; fi
    case "$st" in
      NATIVE_DOWNLOADED)
        if [ "$ALL" -eq 1 ]; then r=0; say "  $name: installing (all)"
        else ask "  Install the native $name now? (old copy is moved aside, not deleted)"; r=$?; fi
        [ "$r" -eq 3 ] && { ALL=1; r=0; }
        case "$r" in
          0) INSTALL_NOTE=""
             if install_file "$file" "$app"; then
               say "    $name: ${INSTALL_NOTE:-installed}"; echo "Installed $name: ${INSTALL_NOTE:-installed}" >> "$TXT"
             else
               say "    $name: install failed - installer is at ${file#$DATA/}"
             fi ;;
          1) echo "$key|no" >> "$DECIDE"; say "    ok, won't ask again for $name $ver" ;;
          *) say "    ok, I'll ask next run" ;;
        esac ;;
      UPDATE_IN_APP_STORE)
        store=$(printf '%s\n' $links | grep -m1 'apps.apple.com')
        if [ "$ALL" -eq 1 ]; then r=0; say "  $name: opening App Store (all)"
        else ask "  Open $name in the App Store to update it?"; r=$?; fi
        [ "$r" -eq 3 ] && { ALL=1; r=0; }
        case "$r" in
          0) open "${store:-macappstore://}" ;;
          1) echo "$key|no" >> "$DECIDE"; say "    ok, won't ask again for $name $ver" ;;
          *) say "    ok, I'll ask next run" ;;
        esac ;;
    esac
  done
  [ -d "$REPL" ] && say "Old Intel apps are in ${REPL#$DATA/}/ - delete them once the new ones work."
fi

if [ "$QUIET" -eq 0 ] && [ "$COUNT" -gt 0 ] && [ -t 0 ] && [ -r /dev/tty ]; then
  menu_read "
Browse the results app by app? (b = browse, Enter = done) "
  case "$(lower "$REPLY")" in b|browse|y|yes) browse_results "${HTML%.html}.dat" ;; esac
fi

[ "$COUNT" -gt 0 ] && exit 1
exit 0
