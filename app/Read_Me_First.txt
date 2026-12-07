Rosetta Sniffer
===============

Finds apps that only run on Intel Macs (through Rosetta) and helps you
replace them with native Apple silicon versions before they stop working.

  - Intel Macs: macOS 26 Tahoe is the last macOS they can run.
  - Intel apps on Apple silicon: work through macOS 27.x. macOS 28 is their
    end of life (Apple keeps Rosetta only for some older games).


Getting started
---------------
1. Drag "Rosetta Sniffer" to Applications (or run it right from here).
2. Double-click it.

   - On an Intel Mac it explains why this Mac can't move forward, and stops.
   - On an Apple silicon Mac it lists any Intel-only apps and offers:
       find fixes and ask app by app, look up only, install all,
       just one app, deep audit (tools, helpers, plug-ins),
       open the Rosetta Sniffer folder,
       and Fix Intel Homebrew if you have Homebrew in /usr/local.

The work happens in a Terminal window, because it asks y / n / later for
each fix. When it finishes normally, the window closes by itself after a
15-second countdown - press any key to keep it open. If something went wrong,
the window stays open so you can read it.


The reports
-----------
Each run opens a report in your web browser. In it you can:

  - search (press /) and filter by status or kind
  - copy paths and fix commands
  - use the blue buttons (Install, Check again, Find native, Reinstall
    natively, Fix Intel Homebrew, Scan again, Deep audit)

A blue button opens Rosetta Sniffer, which shows exactly what will run and
asks you first; nothing runs until you click Run. The first time, your
browser asks whether to open Rosetta Sniffer - allow it. Buttons work for
14 days; after that, run a new scan.

In Terminal you can also go through the results one by one: answer "b"
when it offers, or choose "Browse the last results" from the menu.


Where files go
--------------
Documents > Rosetta Sniffer: reports, downloaded installers, and the old
apps it replaced (in _replaced_intel). Nothing is ever deleted - remove the
old copies yourself once the new apps work.


First time you open it
----------------------
This app isn't from the App Store or notarized by Apple, so macOS blocks it
the first time:

  1. Double-click Rosetta Sniffer and click Done (or OK) in the warning.
  2. Open System Settings > Privacy & Security, scroll down, and click
     "Open Anyway" next to Rosetta Sniffer. Confirm with your password.
  3. Open it again.


Source, command-line version and full documentation:
https://github.com/stevedamaske/rosetta-sniffer
