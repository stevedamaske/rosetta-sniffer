Finds Intel-only (Rosetta 2) apps on an Apple silicon Mac, looks up a native build for each one, downloads it, and confirms it really contains Apple silicon code — before macOS 28, where Intel-only apps stop opening (Apple keeps Rosetta only for certain older games).

**Download `Rosetta_Sniffer.dmg` below**, open it, and drag Rosetta Sniffer to Applications.

- **Intel Mac:** explains the two deadlines (Intel Macs stop at macOS 26 Tahoe; Intel apps run on Apple silicon through macOS 27.x and reach end of life in macOS 28) and that this Mac can't move forward.
- **Apple silicon:** lists your Intel-only apps and offers the options: find fixes and ask app by app, look up only, install all, one app, deep audit, and Fix Intel Homebrew when there's Homebrew in /usr/local.
- **Reports** open in your browser with search, filters, copy buttons and Run buttons (each asks before anything runs). Terminal windows close themselves after a 15-second countdown.

First launch only: the app isn't notarized, so macOS blocks it. Go to System Settings → Privacy & Security → Open Anyway.
