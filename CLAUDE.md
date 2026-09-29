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

## The Photos library (iCloud Photos)

PhotoKit reads the system Photos library on the Mac. With iCloud Photos on, that's the
whole iCloud library, so there's no separate iCloud connection to make. With "Optimize Mac
Storage", most originals exist only in iCloud. Photos still keeps a small version of every
asset locally, so the grid never needs an original.

- **The originals are never touched** (the one rule): no content edits, and nothing is
  ever deleted, hidden or created. What the app does change is a photo's details —
  caption, keywords, rating, favourite, date and location (caption, keywords and rating
  need macOS 27). Photos keeps those in its own database and syncs them to every device.
- Every change goes through `PhotosEditor.apply`, only on the user's action in the
  inspector (⌘I), and `PhotosEditor.write` is the only `performChanges`. Each change
  registers undo with every asset's old value; undo is registered when the change is
  made, not when Photos confirms it, or undo and redo don't pair up. Several dates change
  by the same offset, keeping their spacing, like Photos' "Adjust Date and Time".
- **A development build never writes to Photos** unless launched with
  `-debugAllowPhotoEdits YES`: PhotoKit only reaches the real library, so there's no
  scratch one. Without it, `write` logs "dry run: would set …" and the inspector shows
  the result as if it had been saved. Don't pass the flag yourself — the user makes the
  first real edit.
- Access needs `.readWrite`; there's no read-only level.
- Access is asked for the first time the "iCloud Photos" view is shown
  (`PhotosLibraryModel.start`), never at launch. A login launch mustn't put a permission
  prompt on screen. Hardened runtime needs the
  `com.apple.security.personal-information.photos-library` entitlement as well as the
  usage string (both in `project.yml`).
- Only the user library is fetched: not shared albums (other people's photos) and not
  hidden assets.
- PhotoKit gives an instant (`creationDate`), not the wall clock the photo was taken by.
  The grid's days are therefore this Mac's days. Filing an original by its day has to
  read its `DateTimeOriginal`, the way a card import does.
- Asking for a large image or a video with network access downloads it from iCloud into
  Photos' own storage. That's Photos caching, not a change to the library.
- Videos play in AppKit's `AVPlayerView` (`PlayerView`), never SwiftUI's `VideoPlayer`.
  `VideoPlayer` doesn't link AVKit itself, so the linker drops AVKit and the first video
  crashes the app. The inspector's `Map` is safe only because `MKLocalSearch` links
  MapKit; check `otool -L` if that ever goes.
- Selection is by `localIdentifier` (`PhotosLibraryModel.selection`), so it outlasts a
  reload. A change Photos reports — made here or on another device — redraws the tiles
  and reads the selection's details again.

## Locations

The sidebar's Locations are folders to explore: the import folder, its backup, and any
added with "Add Location…" (the `locationPaths` default; a test run passes its own, e.g.
`-locationPaths '("/tmp/pl/a", "/tmp/pl/b")'`). "Remove Location" only takes a folder off
the list.

- **Read-only.** The viewer lists and shows; it never creates, renames, moves or deletes.
- Each location is a folder tree in the sidebar, like Lightroom's Folders panel
  (`FolderNode`). A folder's own folders are listed the first time it's expanded — one
  listing, never a walk — and until then it shows a disclosure triangle. The sidebar's
  selection is the open folder (`SidebarItem.location(id, folder:)`); moving around in the
  view (folder tiles, the path bar, "Open Folder") moves it and expands the tree to show it.
- A listing (`FolderContents`) skips what the card scanner skips, through the same
  `CardScanner.isIgnoredFolder`/`mediaFile`. Packages (a Photos library, Lightroom's
  `.lrdata` previews) aren't folders to it.
- **Show Photos in Subfolders** (the `showPhotosInSubfolders` default, on unless set; in the
  toolbar and the View menu) shows every photo beneath the open folder, a section per
  folder in tree order. Off, it's one folder: its folders as tiles, then its photos.
  Subfolders come from `FolderWalk`, which lists one folder each time it's asked for the
  next, so the grid fills as it goes and stopping — leaving the view, opening another
  folder — stops the walk. Over SMB a whole archive takes minutes. A finished walk is kept
  while the app runs and answers for every folder beneath it too; Reload (⌘R) forgets
  them. What the grid shows is worked out once per change (`LocationModel.visible`), not
  on every redraw.
- A location whose root isn't there is offline: dimmed, not an error, and it doesn't
  expand. `AppModel` checks off the main actor whenever it checks the destinations, and an
  offline location reads itself again when its drive comes back. Nothing watches folders;
  Reload re-reads.

## Layout rules

- `PhotoLibrarianCore/` must not import SwiftUI or AppKit. It holds everything that
  touches files, and it has to stay testable with `swift test` — no app, no drives.
- `PhotoLibrarian/` is the SwiftUI app: `Models/` (`AppModel`, `ImportModel`,
  `ImportSettings`, `VolumeMonitor`, `ThumbnailLoader`, `WindowPresenter`, `LoginItem`,
  `LocationModel`, and `PhotosLibraryModel`/`PhotosImageLoader`/`PhotosEditor` for
  PhotoKit, which needs the app's permission and so can't live in Core) and `Views/`.
  Heavy work runs in Core's `@concurrent` functions, never on the main actor. Anything
  that stats a destination runs off the main actor too, because an asleep NAS can take
  seconds to answer.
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
  `PhotoLibrarian.xcodeproj`, `PhotoLibrarian/Info.plist` and
  `PhotoLibrarian/PhotoLibrarian.entitlements` are not committed.
- No App Sandbox. This is a personal tool that reads cards and writes to arbitrary drives.
  macOS asks once for removable-volume and network-volume access, and for Photos when
  that view is first opened (the usage strings are in `project.yml`).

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
- `-debugShowPhotos YES` opens on the iCloud Photos view. Pair it with `-debugOpenFolder
  <empty dir>` so the instance sees no cards. The first run of a new build may ask for
  Photos access, and only the user can answer that prompt. `-debugPreviewVideo YES` also
  opens the newest video in the preview. `-debugSelectNewest <n>` selects the newest n
  assets and shows the inspector; with it, `-debugEditScript <file>` runs edits and
  undo/redo against them, one a second (commands in `DebugPhotoEdits`). Both are dry runs
  without `-debugAllowPhotoEdits YES`. `/usr/bin/log stream --level debug` shows each dry
  run's values and whether undo landed on the window's undo manager. A script's edits
  share one undo group; clicks in the inspector get one each.
- `-debugShowLocation <folder>` opens the location that folder is in, at that folder, with
  the tree expanded down to it. `-debugSlowWalk <seconds>` waits that long after each folder
  of a walk, the way a network share does, to watch the grid fill.
- The sidebar tree's rows are `AXRow`s holding an `AXHeading` (the name) and an
  `AXDisclosureTriangle`: select a row by setting `AXSelected`, expand it by pressing the
  triangle.
- `-debugCloseWindowAfter <s>` and `-debugOpenSettingsAfter <s>` close the window and open
  Settings, the way the close button and the menu do.
- `-debugSnapshotDir <dir>` writes PNGs of the app's own window on a timer, plus
  `NN-sheet.png` while a sheet is open. They don't capture the sidebar's material; where
  the terminal may record the screen, `screencapture -o -l<window id>` does.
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
2. **Find everything.** Started: Locations browses the import folder, its backup and any
   added folder, one folder at a time. Next: a library index over every archive drive and
   `~/Pictures`: one photo, many copies. Drives are tracked by volume, so an unplugged one
   is offline, not missing. Identity comes from content fingerprints (size → head/tail →
   full hash), not paths. Walking a share over SMB is orders of magnitude slower than on the server
   itself, so large scans should run there when they can.
3. **Phone.** PhotoKit on the Mac sees iCloud Photos. Started: the "iCloud Photos" view
   browses the whole library by day, and its inspector edits caption, keywords, rating,
   favourite, date and location. Next: pull originals into
   `~/Pictures/{yyyy}/{MM}/{dd}`, where a sync can back them up.
4. **Exports.** Where every derivative went.
5. **Lightroom Classic plugin.** `catalog:addPhoto` for new imports, and an export
   post-process action for lineage. Until then: Library › Folders › right-click the month ›
   Synchronize Folder.
