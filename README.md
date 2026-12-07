# rosetta-sniffer

## ⬇️ [Download Rosetta Sniffer for Mac (DMG)](https://github.com/stevedamaske/rosetta-sniffer/releases/latest/download/Rosetta_Sniffer.dmg)

Open the DMG, drag **Rosetta Sniffer** to Applications, and double-click it. First launch only: macOS blocks it because it isn't notarized, so go to **System Settings → Privacy & Security → Open Anyway**. (The same file is also [`Rosetta_Sniffer.dmg`](Rosetta_Sniffer.dmg) in this repo, and on the [Releases](https://github.com/stevedamaske/rosetta-sniffer/releases) page.)

Finds Intel-only (Rosetta 2) apps on an Apple silicon Mac, looks up a native build for each one, downloads it, and confirms it really contains Apple silicon code — before macOS 28, where Intel-only apps stop opening (Apple keeps Rosetta only for certain older games).

Author: Steve Damaske

## Mac app (DMG)

For people who'd rather not use Terminal: **Rosetta Sniffer.dmg** holds a double-click app.

- **Intel Mac:** a notice with both deadlines — Intel Macs stop at macOS 26 Tahoe (macOS 27+ is Apple silicon only), Intel apps run on Apple silicon through macOS 27.x and reach end of life with macOS 28 — and that this Mac can't move forward (no new macOS, in time no new Xcode for future iOS/macOS, no iPhone/iPad apps) and that its Intel apps keep working there. Nothing else runs.
- **Apple silicon, no Intel-only apps:** says so, and offers the deep audit (and *Fix Intel Homebrew* when there's Homebrew in /usr/local).
- **Apple silicon with Intel-only apps:** lists them and offers the options: find fixes and ask app by app, look up only, install all (asks to confirm), just one app, deep audit, open the folder, or *Fix Intel Homebrew* (when there's Homebrew in /usr/local). The run opens in a Terminal window because it asks y/n/later per fix.
- **Terminal windows close themselves** when a run finishes normally: a 15-second countdown, and any key keeps the window open. A run that ends with a problem stays open so you can read it. (Only windows the app opens; your own Terminal sessions are never closed.)

Files go to `~/Documents/Rosetta Sniffer`. The DMG also has *Read Me First.txt* with the same in short. The app isn't notarized, so the first launch needs **System Settings → Privacy & Security → Open Anyway** (steps are in *Read Me First.txt* in the DMG).

Build it on a Mac with `./build_dmg.sh` (→ `dist/Rosetta_Sniffer_<version>.dmg`; `--app-only` for just the .app), or run the **Build DMG** workflow in GitHub Actions — pushing a `v*` tag attaches the DMG to a release. Each run also updates `Rosetta_Sniffer.dmg` on `main`.

## Deep-dive features

**HTML reports** (sniffer and deep audit) open in your default browser and are interactive:

- **Search** (press `/`) across names, developers, paths and notes; **filter chips** by status and, in the audit, by kind (app, CLI, background helper, plug-in). Searches are kept in the address bar, so a bookmarked report reopens filtered.
- **Copy** buttons for paths and fix commands (e.g. `brew install …`).
- **Blue Run buttons** — *Install* (a verified native download), *Check again*, *Find native*, *Reinstall natively* (Intel Homebrew formulae), *Fix Intel Homebrew*, *Scan again*, *Deep audit*. They open the Rosetta Sniffer app, which shows exactly what will run and runs it in Terminal only after you click **Run**.

  How that stays safe: the button links (`rosettasniffer://run/<token>`) carry only a random 128-bit token. The command lives in a file the scan wrote to `~/Library/Application Support/Rosetta Sniffer/actions/` (folder 700, files 600), so a web page can't make up a command. Tokens expire after 14 days; runs as root (MDM) make no buttons. Without the app installed, use **Copy** and paste into Terminal.

**Terminal browse mode**: after a run, answer **b** to go through the results item by item: details, open links, show in Finder, copy, install the native build (sniffer), find a native app or reinstall a formula natively (audit). Later: `./rosetta_sniffer.sh --browse`, `./rosetta_eol_audit.sh --browse [--outdir DIR]`, or **b** in the sniffer's menu.

## Scripts

| Script | What it does |
|---|---|
| `rosetta_sniffer.sh` | Scans the Mac it runs on, looks each Intel-only app up online, downloads and verifies native builds, shows a notification and an HTML report, then asks y/n/later/all for each fix. |
| `rosetta_eol_audit.sh` | Deeper read-only audit: apps, command-line tools, background helpers, plug-ins. Opens an HTML report in your default browser, plus .txt and .csv copies. |
| `fix_intel_homebrew.sh` | Moves an Intel Homebrew install (/usr/local) to native Homebrew (/opt/homebrew): backs up your lists, installs native Homebrew if needed, re-installs each tap, formula and cask (casks adopt the apps you already have), adds it to `~/.zprofile`, then — only after you type `yes` — removes the Intel one with Homebrew's own uninstaller. `--dry-run` shows the plan. The deep audit, the menu and the app all offer it when Intel Homebrew is found. |
| `build_dmg.sh` | Builds the Mac app and DMG (run on a Mac). |
| `catalog.txt` | Optional: extra sources or notes for specific apps, keyed by bundle ID. |

Both scripts make themselves executable on first run (`bash rosetta_sniffer.sh` the first time if the exec bit was stripped).

## rosetta_sniffer.sh

```
./rosetta_sniffer.sh                 # in Terminal: check this Mac, then a menu of options
./rosetta_sniffer.sh --scan          # straight to sniff + download + verify, then y/n/later/all per fix
./rosetta_sniffer.sh --install       # install every fix without asking (old apps moved aside, never deleted)
./rosetta_sniffer.sh --no-download   # look up only
./rosetta_sniffer.sh --only "Name"   # one app
./rosetta_sniffer.sh --quiet         # no notification, no pop-up, no questions (scheduled or MDM runs)
./rosetta_sniffer.sh --list          # just list Intel-only apps (name<TAB>path)
./rosetta_sniffer.sh --browse        # go through the last results app by app
./rosetta_sniffer.sh --apply APP INSTALLER   # install one downloaded fix (what the Install button runs)
```

Run with no options in a Terminal window, it first checks whether it applies: on an Intel Mac it explains that the Mac can't move past macOS 26 and stops (exit 3); on Apple silicon it lists the Intel-only apps and shows a menu (find fixes and ask, look up only, install all, one app, deep audit, open the folder). Run with no options from a schedule or pipe, it behaves like `--scan`.

Files are written next to the script, or to `$ROSETTA_SNIFFER_HOME`, or to `~/Documents/Rosetta Sniffer` when the script's folder is read-only.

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

Reports open in your default web browser (the one set for web links, even if .html files are assigned to an editor). Results go to `reports/` (HTML + text), installers to `installers/`, replaced apps to `_replaced_intel/<timestamp>/`.

Exit codes: `0` no Intel-only apps, `1` Intel-only apps found, `2` bad arguments, `3` Intel Mac (notice shown), `4` quit from the menu.

## rosetta_eol_audit.sh

```
./rosetta_eol_audit.sh               # apps, CLI tools, launch daemons/agents, helpers
./rosetta_eol_audit.sh --plugins     # include audio / QuickLook / Spotlight / PrefPane plug-ins
./rosetta_eol_audit.sh --probe       # download newer builds and check their architecture
./rosetta_eol_audit.sh --offline     # inventory only
./rosetta_eol_audit.sh --no-open     # don't open the HTML report
./rosetta_eol_audit.sh --browse      # go through the last audit item by item
```

Run as root (e.g. from Intune/Jamf) it covers all users and writes to `/Library/Logs/RosettaEOLAudit`. Exit codes: `0` clean, `1` Intel-only items found, `3` Intel hardware.

## Requirements

macOS on Apple silicon; uses only built-in tools (`file`, `plutil`, `codesign`, `xmllint`, `hdiutil`, `ditto`, `curl`, `jq` — `jq` ships with macOS 15 and later). Nothing is executed from downloaded files.

## Notes

- Community-site checks read RosettaCheck and DoesItARM pages directly; if their layout changes, those checks stop matching until updated.
- Installers and reports are generated locally and are git-ignored.
