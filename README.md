# Photo Librarian

A Mac app for managing and finding photos without handing that job to Lightroom.

**Now:** put a camera card in and pick what to import. Photos are filed by the day they
were taken (`2026/09/25`), every copy is read back and checked before it counts, and a
second copy goes to the backup drive — or waits for it, if it isn't connected. When
everything on the card is on both drives, the app says it's safe to format. It lives in
the menu bar and can open at login, so a card is picked up even with the window closed.

**Next:** one place to find every photo — on the SSD, the NAS and the phone — and where
every export of it went.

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
