Rosetta Sniffer
===============

1. Drag "Rosetta Sniffer" to Applications (or run it right from here).
2. Double-click it.

   - On an Intel Mac it tells you why there is nothing to move forward.
   - On an Apple silicon Mac it lists any Intel-only apps (the ones that stop
     opening on macOS 28) and offers the options. The run itself happens in a
     Terminal window, because it asks y / n / later for each fix.

Files it creates (reports, downloaded installers, old apps it replaced) go to
Documents > Rosetta Sniffer. Nothing is ever deleted.

First time you open it
----------------------
This app isn't from the App Store or notarized by Apple, so macOS blocks it
the first time:

  1. Double-click Rosetta Sniffer and click Done (or OK) in the warning.
  2. Open System Settings > Privacy & Security, scroll down, and click
     "Open Anyway" next to Rosetta Sniffer. Confirm with your password.
  3. Open it again.

Source and command-line version: https://github.com/stevedamaske/rosetta-sniffer
