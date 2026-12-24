# Photo Librarian

A Mac app for managing and finding photos without handing that job to Lightroom.

**Now:** put a camera card in and pick what to import. Photos are filed by the day they
were taken (`2026/09/25`), every copy is read back and checked before it counts, and a
second copy goes to the backup drive — or waits for it, if it isn't connected. When
everything on the card is on both drives, the app says it's safe to format. It lives in
the menu bar and can open at login, so a card is picked up even with the window closed.

**Next:** one place to find every photo — on the SSD, the NAS and the phone — also by
describing it ("red bike in the snow"), and where every export of it went.

## Command line

Everything the window does can be done with `photolib`, which ships inside the app and asks
the running app to do it — the same verified copies, backups and refusals:

```sh
photolib status
photolib import FUJI_X --dry-run
photolib mirrors check
photolib photos list --not-imported --day 2025-08-04
```

`--json` prints results for scripts and agents. `photolib reference` prints the manual,
also in [`docs/CLI.md`](docs/CLI.md). To put it on your PATH:

```sh
ln -s "/Applications/Photo Librarian.app/Contents/Helpers/photolib" ~/.local/bin/photolib
```

## Build

Requires Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open PhotoLibrarian.xcodeproj
```

The core logic is a Swift package with its own tests:

```sh
cd PhotoLibrarianCore && swift test
```

See `CLAUDE.md` for how it works and the rules it keeps.