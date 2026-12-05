# rosetta-sniffer

Finds Intel-only (Rosetta 2) apps on an Apple silicon Mac, looks up a native build for each one, downloads it, and confirms it really contains Apple silicon code — before macOS 28, where Intel-only apps stop opening (Apple keeps Rosetta only for certain older games).

Author: Steve Damaske

## Scripts

| Script | What it does |
|---|---|
| `rosetta_sniffer.sh` | Scans the Mac it runs on, looks each Intel-only app up online, downloads and verifies native builds, shows a notification and an HTML report, then asks y/n/later/all for each fix. |
| `rosetta_eol_audit.sh` | Deeper read-only audit: apps, command-line tools, background helpers, plug-ins. Writes a .txt and .csv report. |
| `catalog.txt` | Optional: extra sources or notes for specific apps, keyed by bundle ID. |

Both scripts make themselves executable on first run (`bash rosetta_sniffer.sh` the first time if the exec bit was stripped).

## rosetta_sniffer.sh

```
./rosetta_sniffer.sh                 # sniff + download + verify, heads-up, then y/n/later/all per fix
./rosetta_sniffer.sh --install       # install every fix without asking (old apps moved aside, never deleted)
./rosetta_sniffer.sh --no-download   # look up only
./rosetta_sniffer.sh --only "Name"   # one app
./rosetta_sniffer.sh --quiet         # no notification, no pop-up, no questions (scheduled or MDM runs)
```

After the report, each available fix gets a prompt:

- **y** installs it now (native download) or opens the App Store (App Store update). The old app is moved to `_replaced_intel/<timestamp>/`.
- **n** skips it and won't ask again for that version (stored in `decisions.txt`; a newer version asks again).
- **later** (or Enter) skips it for now and asks on the next run.
- **all** does this fix and every remaining one without asking. It first asks *Are you sure?* — only typing exactly `yes` confirms; anything else cancels and goes back to the question. Fixes you previously answered **n** to stay skipped.

Sources checked per app:

- Mac App Store (by bundle ID). Uses the US, Canada or Mexico store to match the Mac's Region setting; any other region uses the US store, and an app not sold in CA/MX falls back to the US store
- The app's own update feed: Sparkle (`SUFeedURL`) or Electron (`Contents/Resources/app-update.yml` → `latest-mac.yml`, which often lists a separate arm64 build)
- Homebrew's cask catalogue (vendor download links, per-architecture builds)
- GitHub releases (when the app's homepage is on GitHub)
- The vendor's own website: if nothing above turns up, its homepage and download pages are searched for arm64 / universal / Apple silicon links
- RosettaCheck and DoesItARM (community reports, used for the verdict and links) Every download is unpacked and its main executable checked for `arm64`; Intel-only downloads are set aside in `_not_native/`.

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
