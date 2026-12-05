# rosetta-sniffer

Finds Intel-only (Rosetta 2) apps on an Apple silicon Mac, looks up a native build for each one, downloads it, and confirms it really contains Apple silicon code — before macOS 28, where Intel-only apps stop opening (Apple keeps Rosetta only for certain older games).

Author: Steve Damaske

## Scripts

| Script | What it does |
|---|---|
| `rosetta_sniffer.sh` | Scans the Mac it runs on, looks each Intel-only app up online, downloads and verifies native builds, then shows a notification and opens an HTML report. |
| `rosetta_eol_audit.sh` | Deeper read-only audit: apps, command-line tools, background helpers, plug-ins. Writes a .txt and .csv report. |
| `catalog.txt` | Optional: extra sources or notes for specific apps, keyed by bundle ID. |

Both scripts make themselves executable on first run (`bash rosetta_sniffer.sh` the first time if the exec bit was stripped).

## rosetta_sniffer.sh

```
./rosetta_sniffer.sh                 # sniff + download + verify, then heads-up
./rosetta_sniffer.sh --install       # also swap the native apps in (old ones moved aside, never deleted)
./rosetta_sniffer.sh --no-download   # look up only
./rosetta_sniffer.sh --only "Name"   # one app
./rosetta_sniffer.sh --quiet         # no notification / no auto-open (scheduled or MDM runs)
```

Sources checked per app: Mac App Store, the app's own Sparkle update feed, Homebrew's cask catalogue, GitHub releases, RosettaCheck and DoesItARM (community reports). Every download is unpacked and its main executable checked for `arm64`; Intel-only downloads are set aside in `_not_native/`.

Results go to `reports/` (HTML + text), installers to `installers/`, replaced apps to `_replaced_intel/<timestamp>/`.

Exit codes: `0` no Intel-only apps, `1` Intel-only apps found, `2` bad arguments, `3` Intel Mac.

## rosetta_eol_audit.sh

```
./rosetta_eol_audit.sh               # apps, CLI tools, launch daemons/agents, helpers
./rosetta_eol_audit.sh --plugins     # include audio / QuickLook / Spotlight / PrefPane plug-ins
./rosetta_eol_audit.sh --probe       # download newer builds and check their architecture
./rosetta_eol_audit.sh --offline     # inventory only
```

Run as root (e.g. from Intune/Jamf) it covers all users and writes to `/Library/Logs/RosettaEOLAudit`. Exit codes: `0` clean, `1` Intel-only items found, `3` Intel hardware.

## Requirements

macOS on Apple silicon; uses only built-in tools (`file`, `plutil`, `codesign`, `xmllint`, `hdiutil`, `ditto`, `curl`, `jq` — `jq` ships with macOS 15 and later). Nothing is executed from downloaded files.

## Notes

- Community-site checks read RosettaCheck and DoesItARM pages directly; if their layout changes, those checks stop matching until updated.
- Installers and reports are generated locally and are git-ignored.
