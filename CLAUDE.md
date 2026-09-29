# Photo Librarian — working notes

A native macOS app for managing and finding photos without going through Lightroom or
Finder. It imports from camera cards and film deliveries into a dated folder structure,
with a verified backup copy. Next it will be one place to find every photo, on every
drive and on the phone. Lightroom Classic stays the editor. It's one integration, not the
owner of the files.

**Machine-specific facts — the real drives, paths, NAS and sync — live in
`CLAUDE.local.md`, which is not committed.** Read it before changing anything that writes
to the archive, and keep personal details there, never in this file or in code.

## The one rule

**Originals are never modified, moved, deleted or overwritten.**

- Imports copy; they never move. Nothing is ever deleted from a card: formatting happens
  in the camera, and the app only says when that is safe (`CardSafety`).
- `VerifiedCopier` writes under a hidden temporary name (`.<name>.photolibrarian-partial`),
  flushes, reads the copy back from disk, and only then renames it into place. It renames
  with `moveItem`, which refuses to replace. An interrupted import therefore never leaves a
  truncated photo that looks complete.
- A destination that already has the name is accepted only when it's byte-identical;
  otherwise the file is a conflict and the existing one is left alone.
  `VerifiedCopierTests` pins this, pins that the source is untouched, and pins that a
  failed write leaves nothing behind. Deleting one of those tests to make something pass
  is the failure mode they exist to prevent.
- A destination root must already exist. Creating it would mean writing onto the boot
  disk when the drive it lives on is unplugged. `Destination.isAvailable` is the check;
  `ImporterTests.refusesWhenThePrimaryIsUnplugged` pins it.
- The only files the app ever deletes are its own leftovers, by exact name pattern
  (`VerifiedCopier.removeStalePartials`).

## Storage assumptions

The app is built for a working drive plus a backup that mirrors it — say an SSD, and a
NAS kept in step by a one-way sync that never deletes:

- **The backup uses the same relative layout as the import folder.** The app's backup
  copy and the sync's copy then land on the same path and never double up. Copies keep
  the source's modification and creation dates for the same reason: rsync-style syncs
  compare size and mtime.
- **A shot that's only on the backup is `archived`, not new** — years get retired off the
  working drive, and a card still holding them shouldn't import them again.
- **Under a sync that never deletes, a rename on the working drive becomes a duplicate on
  the backup.** Anything that ever moves files has to move them on both sides.
- **Network shares can be case-sensitive; macOS volumes usually aren't.** `ImportPlanner`
  folds case only on case-insensitive destinations (`Destination.isCaseSensitive`).
- Walks skip `._*` (exFAT AppleDouble), hidden files, `@eaDir` (Synology thumbnails) and
  `#recycle`.
- Lightroom references files by absolute path. Moving folders it knows about breaks the
  catalog unless Lightroom does the move.

## Capture dates

Photos are filed by EXIF `DateTimeOriginal`, read as **wall-clock digits with no time
zone** (`CaptureTime`), because that is the day the camera showed. Videos use the file's
modification date — the camera's clock again. QuickTime creation dates are nominally UTC,
and cameras that write local time into them would push late-evening clips into the next
day's folder.

A RAW+JPEG pair is one item (`CardItem`) unless the user unstacks pairs; picks are kept
per file either way. A pair's thumbnail comes from the RAW's embedded preview (~20 ms on an
X-T4 RAF). The X-T4 JPEG's own EXIF thumbnail is only 160 px, so a JPEG has to be decoded
whole (~100 ms). Quick Look opens the JPEG, which looks like what the camera showed.

## Import profiles: camera and film

What's being imported decides how it's filed (`ImportProfile`, `Filing`):

- **Camera**: `{yyyy}/{MM}/{dd}` by capture date, grid grouped by day.
- **Film**: `film/{yyyy}/{roll}`, grid grouped by roll. A roll is one source folder
  (`FilmRoll`, named after the folder the lab delivered, e.g. `Roll8264 G200 2343`).
  **`{yyyy}` for film is the year the roll was developed** (`FilmRoll.developed`), never a
  frame's date. A scan has no capture time: the date inside it is when it was scanned,
  or whatever was typed in later. A roll can also be shot across New Year, so no shot
  year is ever safe to file by. The development date is the one date every roll has
  exactly one of, so a roll never splits.
  `FilmTests.aRollShotAcrossNewYearStaysInOneFolder` pins this.
- When a roll was shot (`shotFrom`/`shotTo`), the camera and the stock are details kept in
  `filmRoll` in the library, for finding things later. They're never written into the
  scans (the one rule).
- There's one template per profile, used for **both** roots, so the backup mirrors the
  import folder. An empty template field means the default.
- `ImportProfile.suggested` picks the start: cards and anything with a RAW are camera; a
  folder with "roll" in a folder name, or files from a film scanner, is film. It's one
  click to change. Only the start is guessed, never the filing.

## Layout rules

- `PhotoLibrarianCore/` must not import SwiftUI or AppKit. It holds everything that
  touches files, and it has to stay testable with `swift test` — no app, no drives.
- `PhotoLibrarian/` is the SwiftUI app: `Models/` (`AppModel`, `ImportModel`,
  `ImportSettings`, `VolumeMonitor`, `ThumbnailLoader`, `WindowPresenter`, `LoginItem`)
  and `Views/`. Heavy work runs in Core's `@concurrent` functions, never on the main actor.
  Anything that stats a destination runs off the main actor too, because an asleep NAS
  can take seconds to answer.
- The app lives in the menu bar (`MenuBarExtra`) and keeps watching for cards, and
  running backups that waited for their drive, with its window closed. At launch,
  `AppDelegate` keeps a login launch (`LoginItem.isLoginLaunch`) in the menu bar and opens
  the window for anything else. `WindowPresenter` gives the app a Dock icon only while a
  window is open. SwiftUI opens windows only from a view, so `MenuBarIcon`, the one view
  that's always there, carries out the presenter's requests. The main window never
  restores itself (`.restorationBehavior(.disabled)`); otherwise it would come back at login.
- macOS won't let a background app take the keyboard, and a card being inserted isn't the
  user turning to the app. So the window opens on top of other apps
  (`orderFrontRegardless`) without taking focus.
- `LibraryStore` (GRDB, `~/Library/Application Support/PhotoLibrarian/Library.sqlite`) is
  the app's own record of imports and owed backups. It's an index, never the truth:
  deleting it loses history, not photos.
- The Xcode project is generated: edit `project.yml`, then run `xcodegen generate`.
  `PhotoLibrarian.xcodeproj` and `PhotoLibrarian/Info.plist` are not committed.
- No App Sandbox. This is a personal tool that reads cards and writes to arbitrary drives.
  macOS asks once for removable-volume and network-volume access (the usage strings are in
  `project.yml`).

## Verifying

```sh
cd PhotoLibrarianCore && swift test
PL_SAMPLE_CARD=<folder with real camera files> swift test   # also runs RealSampleTests
xcodegen generate
xcodebuild -project PhotoLibrarian.xcodeproj -scheme PhotoLibrarian \
  -derivedDataPath build/DerivedData -destination 'platform=macOS' build
```

**Never point a development run at the real archive.** Every setting is a user default,
so a single launch can be redirected from the command line without touching the saved
ones:

```sh
open -n "build/DerivedData/Build/Products/Debug/Photo Librarian.app" --args \
  -primaryRootPath /tmp/pl/ssd -backupRootPath /tmp/pl/nas -backupEnabled YES \
  -libraryPath /tmp/pl/Library.sqlite -debugInsertCard /tmp/pl/card/FUJI_TEST
```

`-libraryPath` keeps test imports out of the real history. A fake card is a folder with a
`DCIM` folder in it. `-debugInsertCard` makes it turn up as if it had just been inserted.

**The user's own instance is always running**, because it opens at login. A mounted fake
card turns up in that instance too, so test inserting with `-debugInsertCard`. Mount a
disk image only to test volume detection itself, and warn the user first:

```sh
hdiutil create -size 1g -fs ExFAT -volname FUJI_TEST /tmp/pl/card.dmg
hdiutil attach /tmp/pl/card.dmg && cp -R <sample>/DCIM /Volumes/FUJI_TEST/
```

Debug builds also take these flags (`DebugSupport.swift`):

- `-debugOpenFolder <dir>` opens a folder source without the file dialog, such as a fake
  lab delivery. **The instance then sees no cards at all.**
- `-debugOnlyCard <volume name>`: the instance sees only that mounted fake card.
- `-debugInsertCard <dir>`: the folder turns up as a card inserted
  `-debugInsertCardAfter` seconds (default 3) after launch. The instance sees no other card.
- `-debugAutoImport YES` imports as soon as a source is read, **and only in an instance
  started with one of the three flags above.**
- `-debugLaunchedAtLogin YES` starts the way a login launch does: menu bar only.
- `-debugCloseWindowAfter <s>` and `-debugOpenSettingsAfter <s>` close the window and open
  Settings, the way the close button and the menu do.
- `-debugSnapshotDir <dir>` writes PNGs of the app's own window on a timer.
  `-debugSnapshotScrollToEnd YES` scrolls the window to the bottom first.
  `-debugSnapshotMenuBar YES` also writes the menu bar icon (`NN-icon.png`) and a text
  file (`NN.txt`) for each round: whether there's a Dock icon, which windows are open, and
  the menu's items.

Every copy of the app shares one saved window state. A test instance can therefore open
with a window another copy saved; `-ApplePersistenceIgnoreState YES` rules that out. A
development build never changes the login item (`LoginItem.canChange`), which belongs to
the installed app.

**A test instance must never see a real card.** Once, a real card was inserted mid-test,
and an auto-importing test instance copied it into scratch. It only read the card, but
`DebugIsolation` exists so that can't happen again. The user's own instance is running
too: kill a test instance by its arguments (`pkill -f "libraryPath <scratch>"`), never by
name. Delete scratch copies of real photos when done.

```sh
# zsh has a `log` builtin, hence the full path
/usr/bin/log stream --predicate 'subsystem == "com.ardennl.PhotoLibrarian"' --level debug
```

## Roadmap

1. **Import from cards and film deliveries.** Done: preview/pick, camera by day and film
   by roll, stacked or unstacked pairs, verified copy, backup that waits for its drive,
   "safe to format", history. It lives in the menu bar and can open at login, so it's
   watching for cards with its window closed.
2. **Find everything.** A library index over every archive drive and `~/Pictures`: one
   photo, many copies. Drives are tracked by volume, so an unplugged one is offline, not
   missing. Identity comes from content fingerprints (size → head/tail → full hash), not
   paths. Walking a share over SMB is orders of magnitude slower than on the server
   itself, so large scans should run there when they can.
3. **Phone.** PhotoKit on the Mac sees iCloud Photos. Pull originals into
   `~/Pictures/{yyyy}/{MM}/{dd}`, where a sync can back them up.
4. **Exports.** Where every derivative went.
5. **Lightroom Classic plugin.** `catalog:addPhoto` for new imports, and an export
   post-process action for lineage. Until then: Library › Folders › right-click the month ›
   Synchronize Folder.
