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
- `VerifiedCopier` writes under a hidden temporary name (`.<name>.<tag>.photolibrarian-partial`,
  the tag unique to each copy), flushes, reads the copy back from disk, and only then
  renames it into place. It renames with `renamex_np(RENAME_EXCL)`, which checks and
  renames in one step and refuses to replace (`moveItem` only where a volume doesn't
  support it: it checks first, and two copies finishing at once could replace each other).
  An interrupted import therefore never leaves a truncated photo that looks complete.
- A destination that already has the name is accepted only when it's byte-identical;
  otherwise the file is a conflict and the existing one is left alone.
  `VerifiedCopierTests` pins this, pins that the source is untouched, and pins that a
  failed write leaves nothing behind. Deleting one of those tests to make something pass
  is the failure mode they exist to prevent.
- A destination root must already exist. Creating it would mean writing onto the boot
  disk when the drive it lives on is unplugged. `Destination.isAvailable` is the check;
  `ImporterTests.refusesWhenThePrimaryIsUnplugged` pins it.
- And its drive must still be there for every file, not only when an import starts. A
  copy makes the folders it needs, so into a share that dropped out halfway — mounted in
  the home folder, where anything can make folders — it would make them again where the
  share was, on the boot disk, read the copy back there and count it as backed up. So
  `VerifiedCopier` asks before every copy, and before anything arrives (`Incoming`),
  whether the destination's drive is still mounted (`checkDrive(of:)`,
  `CopyError.destinationUnavailable`). A file in a folder left where a drive was isn't the
  drive's copy either. What didn't get there stays owed. `DriveLossTests` pins it.
- The only files the app ever deletes are its own leftovers, by exact name pattern, and only
  once nothing has written to them for an hour (`VerifiedCopier.removeStalePartials`): an
  import's backup and a mirror can be copying into one folder at the same time. And its
  own thumbnail cache (`ThumbnailCache.evict`): only names it writes, in the folders it
  writes them to, never following a link, in a folder it has marked as its own. And its own
  Lightroom plug-in, when the user installs it over an earlier copy (`LightroomPlugIn.install`):
  only a folder that is the plug-in, by its identifier, where Lightroom loads plug-ins from.
  And its own partial download of the model (`PhotoModelInstaller`): only a file it's getting,
  by its exact path in the `.photolibrarian-download` folder it made for it, when that file
  turned out wrong.
- **The one exception: removing a photo from iCloud Photos once it's archived.** Only on
  the user's action, only after `PhotosRemoval.check` has just found the photo or video
  itself (of a RAW pair, the RAW) and every copy made of the asset verified on both drives,
  there at its size, and the size Photos has for it — checked when the sheet opens and
  again when the user confirms it. A part left out on purpose (a Live Photo's movie, the
  HEIC a RAW pair's app rendered) is lost only if the user ticks "Also remove" for it
  (`Verdict.leftOut`). It goes to Recently Deleted, on every device, for 30 days.
  `photolib photos remove` opens the same sheet and waits for the user; it can't confirm it.
  `PhotosRemovalTests` pins what counts as safe.
- **What leaves the app is a copy, never the original.** A drag and Copy hand over a copy the app
  makes (`Handout`): an original's path is never on a pasteboard. With it, the Finder moves the
  file when it's dropped on the same volume, and an editor saves over it. A drag offers copying
  only, whatever keys are held, and a drop into the archive is refused. `HandoutTests` pins it.
- **And one narrow exception to "never overwritten": a mirror set to "replace with newer"**
  (`Mirror.Changed.replaceWithNewer`) may replace *its own destination copy* of a file with
  a newer version from the source — written aside, verified, then renamed over it
  (`VerifiedCopier.replace`). It exists for a Lightroom catalog, which changes with every
  edit. Photos never change after import, so photo mirrors use `.keep`, which never
  replaces anything. Nothing is ever deleted either way.

## Storage assumptions

The app is built for a working drive plus a backup that mirrors it — say an SSD, and a
NAS kept in step by a one-way sync that never deletes:

- **The backup uses the same relative layout as the import folder.** The app's backup
  copy and the sync's copy then land on the same path and never double up. Copies keep
  the source's modification and creation dates for the same reason: rsync-style syncs
  compare size and mtime.
- **A backup that waited is owed to the backup folder, not to a path.** The history keeps
  the path each copy was planned for, and a share can be mounted somewhere else by the time
  its drive is back (an automounter took one out of `/Volumes`, and its backups waited for
  a root that never came). While the root an import recorded is there, its copies go where
  they were planned. When it isn't, `Importer.resumePendingBackups(into:)` puts them at the
  same place under the backup folder as it's set now, checked against the hash from the card
  like any backup — so a copy a mirror already made there is verified, not copied again —
  and the history is told where they went. `ImporterTests` pins both, and that a different
  file under the name is left alone and the backup stays owed.
- **And only while its file is still where the import put it.** The copy is made from the
  import folder, so a backup waits for that drive too. A file deleted or moved since leaves
  nothing to copy: its backup would fail at every launch, for good, with the menu bar's
  warning up (751 culled shots once did). `Importer.isGone` says so only when the
  path is under the import folder, the file system answers that nothing has that name, and
  the folder's drive is there before and after the look (an unplugged drive's files read as
  missing too). Such a file is owed no longer (`ImportedFile.primaryMissingAt`,
  `LibraryStore.markGoneFromPrimary`). Nothing says it was backed up: Import History shows
  "gone before backup" for the import, never "Backed up".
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
  (`FilmRoll`; `source` is the folder the lab delivered, e.g. `Roll8264 G200 2343`).
  **`{yyyy}` for film is the year the roll was developed** (`FilmDetails.developed`), never
  a frame's date. A scan has no capture time: the date inside it is when it was scanned,
  or whatever was typed in later. A roll can also be shot across New Year, so no shot
  year is ever safe to file by. The development date is the one date every roll has
  exactly one of, so a roll never splits.
  `FilmTests.aRollShotAcrossNewYearStaysInOneFolder` pins this.
- **A roll's details name its folder** (`FilmDetails.folderName`, the user's choice
  2026-10-11): developed, film, push, the lab's roll number — `2026-08-31 Kodak Gold 200
  (8264)`, `2026-08-19 Kodak Gold 200 +1 (6696)`. Date first, so folders sort by it and
  `FolderDate` heads them by it; the lab's number is on the negatives' sleeve, and keeps two
  rolls of one film developed together apart. Without a number, a clash gets ` 2`
  (`FilmRoll.numbered`); a name typed in (`customName`) is the user's.
- **The details are guessed from the delivery** (`FilmDetails.guess`): film, push and lab
  number from the folder's name (`FilmStock` knows labs' codes, `G200`, `S400`); the
  development day from a date-first folder name, then the lab's file names
  (`31_08_2026_0001.jpg`, the day scanned), then the frames' dates. A day after today is
  never guessed, and **a roll developed after today doesn't import** (a scanner's clock a
  year out once filed a roll under a year that hadn't come). The camera comes from the
  frames' headers, never a film scanner (`ImportProfile.isScanner`): a lab's scans name it.
- **What's known about a roll is `rollDetails` in `LibraryStore`** (`RollDetailsRecord`:
  camera, stock, push, lab roll, developed, shot from/to), the user's work like everything
  there. `filmRoll` stays what an import was given. A record's folder is relative to its
  root (`film/2026/Roll8264 G200 2343`) and matched by the end of any folder's path
  (`FilmFolders`), so the SSD's and the NAS's copies share it and nothing stats a drive. Its
  frames' names find it again after a rename (`FilmFolders.moved`, followed after each full
  scan from the index's file names, whether or not All Photos has been opened): names, not
  fingerprints, because Lightroom writes keywords into scans.
  **Nothing is written into the scans, and the app never renames a folder** (the one rule):
  the name a roll's details give it is shown, to rename by on both drives, with Lightroom.
  `photolib film` and Locations' headings (`FolderRollAccessory`) set them after import.
- **A crooked scan is straightened into a new file beside it** (`ScanStraightener`,
  `photolib film straighten`, the user's ask 2026-11-05): a lab scans the whole frame with
  its black rebate, whose edges are straight, so the picture inside is found
  (`detectBorder`: white scanner margin, black rebate, picture, from each edge in), turned
  about its centre, enlarged by just enough that no corner is empty (`zoom(for:)`), and put
  back inside the untouched border. `<name>-straight.jpg` carries the scan's headers and is
  the **one new file the app makes in the archive**, so a mirror backs it up and Lightroom
  sees it next to the scan; it's written through `VerifiedCopier.Incoming`, so never over a
  file (an identical rerun counts as taken too). Two ideas of "black" (under 12, under 28)
  are tried a side, and the combination whose picture has the frame's aspect (1.494 on the
  user's camera; `--aspect` for another) wins; a dusk road as black as the rebate, or sun
  flare over it, leaves a side to be worked out from the aspect and reported as inferred.
  Angles are the user's: the automatic estimate tried in Python was right only on frames
  with a strong straight line, so it isn't ported. In the window, "Straighten…" in a scan's
  tile menu in Locations opens `StraightenView` over the grid (never a panel): the scan with
  the picture turned live by a slider, the arrow keys or a typed angle, clipped to the border
  the straightener found, under a grid to judge a horizon by; Save writes the same file the
  command line does and reloads the folder. The preview is SwiftUI's rotation, zoom and clip
  on the viewer-size picture (`ViewerImages`), in the image's own space, placed after.
  `-debugStraighten <scan>` opens it (with `-locationPaths` covering the scan), `-debugStraightenAngle`
  turns it (the arguments domain takes `-1` for a flag: use a positive angle), and
  `-debugStraightenSave YES` presses Save once the border's found. `StraightenTests` pins the border on a
  synthetic scan (margins that differ a side, a black bottom, a flared rebate), that the
  border's pixels are untouched, the turn's direction (positive is counter-clockwise), and
  that a name taken is refused.
- A roll's Lightroom keywords (`FilmDetails.keywords`) follow the user's catalog:
  `Film > Kodak > Gold 200`, `Film > Camera > Olympus 35 RC`, `Film > Exposure > EI 400`,
  `Film > Development > Push +1`. The app only copies them, to paste into Lightroom's
  Keywording panel, where `>` makes the hierarchy; it never writes the catalog.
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
  ever hidden or created. What the app does change is a photo's details — caption,
  keywords, rating, favourite, date and location (caption, keywords and rating need
  macOS 27). Photos keeps those in its own database and syncs them to every device. The one
  removal it makes is the exception above (`PhotosEditor.remove`).
- Every change goes through `PhotosEditor.apply`, only on the user's action — in the
  inspector (⌘I), or `photolib photos edit` — and `PhotosEditor.perform` is the only
  `performChanges`. Each change from the inspector registers undo with every asset's old
  value (`photolib` returns the old values instead); undo is registered when the change is
  made, not when Photos confirms it, or undo and redo don't pair up. Several dates change
  by the same offset, keeping their spacing, like Photos' "Adjust Date and Time".
- **A development build never writes to Photos** unless launched with
  `-debugAllowPhotoEdits YES`: PhotoKit only reaches the real library, so there's no
  scratch one. Without it, `write` logs "dry run: would set …" and `remove` "dry run:
  would remove …", and the inspector shows the result as if it had been saved. Don't pass
  the flag yourself — the user makes the first real edit, and the first real removal.
- **PhotoKit's blocking reads go through `PhotoKitReads`**, never straight from an `async`
  or `@concurrent` function: `fetchAssets`, `PHAssetResource.assetResources`, a fetch
  result's counts. They wait on the system's Photos service, and when it restarted mid-call
  (2026-10-01) the grid's tile reads held every one of Swift's shared threads: the window
  still drew, but photolib, the mirrors and every other async task stopped until the app
  was restarted. `PhotoKitReads` runs them on a queue of their own, four at a time, so a
  stuck Photos service stalls only what's waiting for Photos. The callback APIs
  (`requestImage`, `requestData`, `performChanges`) don't block and don't need it.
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
- Selection is by `localIdentifier` (`PhotosLibraryModel.picks`, with a part for a Live
  Photo's movie), so it outlasts a reload. A change Photos reports — made here or on
  another device — redraws the tiles and reads the selection's details again.

### Importing from iCloud Photos

- The selection imports into the **import folder, with the camera layout**
  (`ImportSettings.photosPrimary`), and is backed up like any import. An iPhone photo
  taken on 4 August 2025 lands in `2025/08/04`, next to that day's camera photos.
  Originals only (`PhotosResources.originals`): the photo, a video, and — with "Copy Live
  Photo movies too", off by default — a Live Photo's movie, next to its still with the same
  name. An edit made in Photos isn't an original and doesn't come along.
- **A RAW pair** (Halide's DNG + HEIC, ProRAW + HEIF: Photos' `.photo` and
  `.alternatePhoto`, one of them RAW by extension) is the RAW to edit and the picture the
  app rendered. "Copy only the RAW of a RAW pair" (`copyRawOnly`, on by default) copies the
  DNG; Lightroom pairs RAW with JPEG, not HEIC, so a HEIC would be a second photo there.
  A pick has a part (`PhotosPick.Part`: `main` — a pair's RAW — `rendered`, `liveMovie`).
  Unstacked, a pair is two tiles and a Live Photo with its movie is two; which assets are
  RAW pairs is read in the background a day at a time (`PhotosResources.rawPairs`), since
  it takes each asset's resource list.
- Imported without a backup (none was set up), a file is backed up by importing it again
  once there is one: the copy is found already there, verified, and backed up.
- **The day comes from the file, not PhotoKit**: EXIF `DateTimeOriginal` for a still, the
  QuickTime `creationdate` an iPhone writes in local time for a movie
  (`MetadataReader.readMovie`), and only then PhotoKit's instant on this Mac's clock. So a
  download can't know its folder until it's complete: it waits at the root as a
  `VerifiedCopier.Incoming`, is read back and verified, and is then renamed into its day
  (`moveItem`, never replacing). Anything joining files already imported — a Live Photo's
  movie picked later — goes where they went. A file under a temporary name needs its type
  passed to ImageIO and AVFoundation; AVFoundation won't open it otherwise.
- `PhotosImporter` lives in Core and gets bytes through `PhotosResourceReader`; the app's
  `PhotosLibraryReader` streams them from `PHAssetResourceManager.requestData`, downloading
  from iCloud when that's where they are. Four assets download at once. It refuses to start
  when the import drive is unplugged or the known sizes won't fit. A download is kept only
  when it isn't empty and is the size Photos gives (`dataSize`): PhotoKit can finish
  without an error and without every byte.
- **What's imported is a ledger in `LibraryStore`**: `photosAsset` (local and cloud
  identifier, every original it has, `removedAt`) and `photosResource` (which original, and the `importedFile`
  holding it, so the hash, both paths and the backup state come with it). The grid's
  badges, "Not Imported" filter and counts come from it (`PhotosImportModel.archive`). It's
  an index: removal checks the drives themselves.
- PhotoKit doesn't evaluate a bitwise `mediaSubtypes` test reliably in a predicate, and
  throws on predicates it doesn't support at all. "Not Imported" is a plain
  `NOT (localIdentifier IN …)`, with which assets are Live Photos worked out in memory.

### Lightroom exports in iCloud Photos

- A Lightroom export AirDropped to the phone is in iCloud Photos like any photo, usually
  named after its RAW (`DSCF7242.jpg`). Imported as a photo it would land in its source's
  day folder: on the SSD it clashes with the camera's `DSCF7242.JPG`, on the
  case-sensitive NAS it's a second spelling, and Lightroom's Synchronize Folder takes a
  `.jpg` beside a RAF for that RAW's JPEG.
- **Lightroom writes the source into every export** with metadata set to "All Metadata":
  `crs:RawFileName` (and `xmpMM:PreservedFileName`), `xmpMM:OriginalDocumentID`, and the
  EXIF capture time. Photos keeps an imported file as it was, so it survives AirDrop.
  `ExportSource` reads it with ImageIO; the headers are in the first few tens of KB.
  "All Except Camera Raw Info" drops the name, and then an export is just a photo. An
  export edited again in Lightroom mobile and saved to the camera roll (`IMG_2298.JPG`)
  carries two XMP packets, Lightroom's and then iOS's, and ImageIO reads only the last:
  when it names no source, `ExportSource` parses each packet in the JPEG's headers itself.
- `ExportMatcher.locate` looks where the source would be — its capture day's folder under the
  import folder and the backup, then the import history by name — never a walk. A copy
  counts when nothing in it disagrees: the same `OriginalDocumentID` when both files carry
  one, else the same capture time to the second. A name in the right day's folder that
  ImageIO can't read counts; a name alone elsewhere doesn't. A file the export's own size
  is the export itself. An export of a panorama or HDR merge names its first frame
  (`DSCF1956.RAF`) but carries the merge's capture time and id: when the frame disagrees,
  the merges beside it (`DSCF1956-Pano.dng`) are tried, and one that agrees is the source.
- **An export whose source is found is never imported**: `PhotosImporter` links it instead
  (`PhotosExportRecord` in `LibraryStore` — table `photosEdit`, from before they were
  called exports — and `ImportReport.exports`), and it's left out of "Not Imported" and
  `importable`. One whose source isn't found imports like any photo: it may be the only
  copy anyone has. Nothing is written to the export or to Photos.
- Found without importing by "Find Lightroom Exports" in the grid's menu, `photolib photos
  find-exports`, and the inspector's quiet check of the one photo it shows
  (`PhotosExportsModel`, `PhotosExportFinder`). Each reads at most the first megabyte of a
  single still that isn't a RAW, in memory. An original only in iCloud downloads, except
  for the inspector's look: selecting a photo mustn't download it. What names no source
  is remembered for the session; an export whose source wasn't found is read again.
- An export's badge names its original (`🔗 DSCF7242.RAF`, not "Export": a word on a
  badge reads as a button, and "Edited" is Photos' own word for an edit made in Photos).
  Clicking it, "Show Original" in the tile's menu, the inspector, and `photolib open
  <file>` all open the original's folder in Locations with its tile ringed and scrolled to
  (`AppModel.showOriginal`, `reveal(file:)`, `LocationModel.highlight`): the first copy
  that's there, the import folder's before the backup's, checked off the main actor. The
  tile is found by name within the open folder, because a listing gives files under the
  path its folder resolves to (`/private/tmp` for `/tmp`).
- **Exports know their family** (`ExportFamily`). Each records its own `xmpMM:DocumentID`
  and its `xmpMM:DerivedFrom` (table columns from `v6`): an export edited again in
  Lightroom mobile names the export it was made from, so IMG_2298's tile carries a second
  badge, `↳ DSCF7242.jpg`, that selects it (`PhotosLibraryModel.reveal`). In Locations an
  original's tile stacks its exports' thumbnails in a corner (`ExportStack`), a click lists
  them, and each opens in iCloud Photos (`AppModel.showInPhotos`), clearing a filter that
  would hide it. Thumbnails only once Photos access is granted: Locations never asks.
  The index keys originals by path without touching the disk. `photolib ls` gives each
  file's `exports`, and `photolib open <asset id>` selects one.
- A search the user asks for reads known exports again (originals move; older records lack
  their ids); the inspector's quiet look skips them. `find-exports --not-imported` can't
  reach known exports, which aren't "not imported": drop the flag to refresh them.
- Film scans aren't filed by day. `RollFolders` lists where the film template files them —
  `film/` and the levels `{yyyy}/{roll}` make below it, which also covers the older flat
  `film/<roll>` — once per import or search, never a walk of the archive. A scan is found
  by its name whatever the case, or by Lightroom's renamed `<name>-4.jpg`, which is what a
  save from Lightroom on the phone names (the lab's `31_08_2026_0065.JPG`). Scans carry no
  capture time, so only a matching Adobe id makes one the source.

## Mirrors (the archive's backup)

A mirror keeps a folder copied into another, one way, never deleting (`Mirror`,
`MirrorRunner`, `BackupModel`, the sidebar's Backup item, Settings › Backup). They replace
the rsync job `~/scripts/backup/sync-photo-archive.sh` and the photo half of
`check-backup-health.sh`.

- A mirror is a source, a destination (both have to exist; nothing creates them), `include`
  patterns for the source's top-level entries (`20*` for year folders), `exclude` name
  patterns at any depth, `changed` (`.keep` or `.replaceWithNewer`, see the one rule; the
  editor warns when a folder without a catalog, `Mirror.hasLightroomCatalog`, is set to replace), and
  apps it waits for (`pausedWhileRunning`: Lightroom Classic, `com.adobe.LightroomClassicCC7`,
  for its catalog — copying a live SQLite database gives a torn copy that looks fine), and
  files that say the source is in use (`waitWhilePresent`: a non-empty `.lrcat.lock` or
  `-wal` means Lightroom has the catalog open, or didn't close it cleanly; it can open a
  catalog before it says it has launched). The catalog preset also excludes the `-wal`,
  `-shm` and `.lock` files: a backup never deletes, so a log copied once would sit beside
  every newer catalog and be replayed into whichever one is restored. Hidden files and
  symlinks inside are always left out; a linked source root is followed.
- **Only a settled file is copied**: one that's still the size and date the compare saw,
  and hasn't been written to for a minute (`MirrorRunner.settleTime`); the rest wait for a
  follow-up run. And `VerifiedCopier.copy` refuses a source whose size or date changed
  while it was read. A half-written export would otherwise verify against the half it
  read, and under `.keep` never be fixed.
- A root under `/Volumes` must be on a drive of its own (`URL.isAvailableFolder`): a
  folder left at a drive's mount point is on the boot disk. Imports check the same. So must
  one under a place a drive has been mounted at elsewhere, as AutoMounter does in the home
  folder: `DriveMounts` remembers those, and `VolumeMonitor` keeps them between launches.
- **Compare, then copy.** `MirrorRunner.plan` walks the source and lists each destination
  folder once — never a walk of the destination — and compares like rsync: same name, size
  and date (within 2 s) is in sync. Under `.keep` a different size is a conflict, reported
  and left alone. A name the destination has only in another case is asked for as spelled
  (`MirrorRunner.compareWithOtherSpelling`), as the copier would: a NAS keeps `DSCF6307.jpg` and
  `.JPG` as two files where the Mac sees one. Nothing there, and it's missing; the same
  content, and it's in sync; anything else is a conflict that names the other spelling
  (`MirrorDifference.otherSpelling`), whatever `changed` says. The plan is also the health check: what's only on one drive. A full
  compare of the SSD's archive takes well under a minute over SMB, so there's no
  incremental state to keep.
- Mirrors run one at a time: on the schedule (`backupSchedule`), when a drive they use
  connects, after an import, or when asked; never while something's importing, and the
  first scheduled one waits a couple of minutes after launch. A mirror that's switched off
  runs only when the user asks for that one. Every compare and run is a `MirrorRun` in
  `LibraryStore`; folders it couldn't read make a run `failed`, not `ok`. A mirror without a
  successful run in 48 hours is stale. Notifications — a failure, going stale — come once
  per episode (permission is asked from the Backup view, never at launch).
- Mirrors are one JSON user default (`mirrors`). A test run passes its own as a file,
  `-mirrorsFile /tmp/pl/mirrors.json` (development builds only): the command line reads
  values as property lists and quietly drops a JSON array.
  **A development build only copies, and only runs mirrors on its own, when launched with
  `-mirrorsFile` (or `-mirrors`)**; otherwise it compares and logs "dry run", so a dev instance never backs up
  the real archive alongside the user's own. `-debugRunMirrors YES` runs every mirror a few
  seconds after launch, `-debugCheckMirrors YES` compares them (test instances only). A
  test run's edits to its mirrors are written back to its file, never to the shared
  defaults, and a development build keeps its notification bookkeeping in memory: the
  installed app reads those defaults at the next login.
- Copies of the same file into the same folder at once — an import's backup and a mirror —
  can't clash: every temporary file has its own tag.

## Locations

The sidebar's Locations are folders to explore: the import folder, its backup, and any
added with "Add Location…" (the `locationPaths` default; a test run passes its own, e.g.
`-locationPaths '("/tmp/pl/a", "/tmp/pl/b")'`). "Remove Location" only takes a folder off
the list.

- **Read-only.** Locations lists and shows; it never creates, renames, moves or deletes.
  A folder under `film`, or one the library has roll details for, has them in its heading
  (`FolderRollAccessory`): kept in `LibraryStore`, never on disk.
- **A photo's picked and looked at as in All Photos** (`PhotoViewing`, which both models
  are): a click picks one (`LocationModel.selected`), the arrow keys move from it through
  the sections as they're laid out, and Space, Return or a double click shows it in the
  window (`PhotoViewer`), stepping through every photo the grid shows — with subfolders
  shown, every folder's. Nothing here is indexed, so the caption under it and what 100% is
  come from the file's own headers, read off the main actor as each is shown, one at a
  time (`LocationModel.headers`); a film scanner's date and name are left out. The grid has
  the keys only once a picture's been picked: until then the arrow keys may be going through
  the sidebar's folders. Opening another folder drops what's picked and closes the viewer,
  and so does a filter, or unstacking, that takes it out of the grid. Quick Look is still in
  a tile's menu.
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
  folder, the way Picasa showed a drive. Off, it's one folder: its folders as tiles, then
  its photos.
- Sections and folder tiles run **newest first** (`FolderOrder.newestFirst`: folders named
  with a digit first, `2026` before `2025`, then `film`; each folder before the ones in it).
  The walk goes in that order, so this month fills in first. The sidebar's tree stays in
  name order. A dated folder is headed by its date (`FolderDate`: `2026/09/25`, `2026/09`,
  `2026`, Lightroom's `2026-09-25`), with its path under it. Anything else is headed by its
  name. Pictures have no captions; the name shows on hover.
- A section's pictures are whole, in **justified rows** (`JustifiedRows`): every picture
  keeps its shape and each row fills the width, as on Flickr. A row at a time goes into the
  lazy stack, so only the rows on screen are made. Shapes are learned from the
  thumbnails as they're shown, taken together every 80 ms; until then a picture counts as
  3:2. Each section lays itself out (`SectionPictures`, `SectionLayout`), so a shape learned
  in one folder lays out that folder again, never the thousands of others in a walk. Reading every file's size up front would slow a walk over SMB
  to a crawl. The View menu's Square Thumbnails (`squareThumbnails`) shows a grid of
  cropped squares instead. Locations has its own size (`locationTileSize`): the rows'
  height, or the squares' smallest width.
- Pictures fade in and rise into place as they're scrolled into view (`scrollTransition`;
  only the fade with Reduce Motion), a row at a time: SwiftUI works the effect out for
  every one on screen every frame. A thumbnail that had to be read fades in. One already
  in memory is there in the tile's first frame (`ThumbnailLoader.cached`), so rows that
  reflow don't flicker.
  Subfolders come from `FolderWalk`, which lists one folder each time it's asked for the
  next, so the grid fills as it goes and stopping — leaving the view, opening another
  folder — stops the walk. Over SMB a whole archive takes minutes. A finished walk is kept
  while the app runs and answers for every folder beneath it too; Reload (⌘R) forgets
  them. What the grid shows is worked out once per change (`LocationModel.visible`), not
  on every redraw, and a walk's new folders are added to it rather than all of it made
  again. A section's id and heading are worked out once per folder: standardizing a path
  can ask the file system.
- A location whose root isn't there is offline: dimmed, not an error, and it doesn't
  expand. `AppModel` checks off the main actor whenever it checks the destinations, and an
  offline location reads itself again when its drive comes back. Nothing watches folders;
  Reload re-reads. "Offline" is `isAvailableFolder`: a folder left at an unplugged drive's
  mount point is offline, not an empty location.
- **Thumbnails are kept on disk** (`ThumbnailCache`, in
  `~/Library/Caches/com.ardennl.PhotoLibrarian/Thumbnails`), so a NAS folder opened a second
  time reads no originals. The key is the path, size and date the listing gave
  (`ThumbnailKey`), so a hit never touches the original and a changed file is a new key.
  Files only, no database: a file that isn't a picture is an empty `.none` marker (tried
  again after 30 days), and when a thumbnail was last used is its modification date. Kept
  under 4 GB (`thumbnailCacheLimitGB`), least recently used out first. Bump
  `ThumbnailCache.version` when thumbnails would come out differently. Reading the cache
  never waits behind a share; making one waits its turn on the original's drive (two at a
  time from a network share, four otherwise). Card grids keep thumbnails in memory only.
  **A development build uses a disk cache only with `-thumbnailCachePath <dir>`**, so a
  test instance neither writes into the user's cache nor shows pictures from it.

## All Photos (the library)

Every photo and video in every location — the import folder, its backup, added locations —
once, however many drives hold a copy (`LibraryIndex`, `LibraryScanner`, `LibraryCatalog`,
`LibraryModel`, the sidebar's All Photos). The NAS holds years the SSD doesn't; they're in
the same timeline.

- **A photo is its content; the drives are where its copies are.** Copies are files with the
  same `ContentHash.quick` fingerprint: the SSD's `2024/05/03/DSCF1234.RAF` and the NAS's are
  one item that's in both, and a NAS-only year is items with one copy. That's "probably the
  same", like the fingerprint: it groups and finds, and never drives an action.
- **The index is a cache** (`Index.sqlite`, beside `Library.sqlite`, apart from the import
  history): deleting it costs a scan. `file` is a row per copy (path, size, date,
  fingerprint), `content` a row per fingerprint (capture time; camera, lens, exposure, size
  as shown, GPS), `folder` each folder's date when it was read and its subfolders, `root`
  when each location was last gone through.
- **Scans read as little as they can.** A folder whose own modification date is the one it
  was read with isn't listed again — anything added, removed or renamed in it moves the
  date — so going through the NAS again is a question per folder. A file that's as recorded
  isn't read. A new file with the same name, size and date (2 s) as one already read is taken
  as its copy without reading it (`LibraryIndex.fingerprint(ofCopy:)`, rsync's rule): the
  NAS's copies of the SSD cost nothing, and only what's on the NAS alone is read over SMB.
  The SSD's 18k files take about 90 s the first time. Folder dates come from `stat`, since a
  URL keeps the resource values it was asked for. A folder where a file couldn't be read is
  recorded without a date, so it's read again next time.
- **Unplugged isn't gone.** A location whose drive isn't there is skipped and keeps what was
  found; its items show dimmed, from the thumbnail cache. Rows go only when a folder that was
  read no longer has them, or a location is removed (`LibraryIndex.prune`).
- Dated as an import files them: a still by EXIF, a video by its file date unless it carries
  a QuickTime date with an offset (a phone's), anything else by its file date. **A date later
  than the file it's in isn't believed** (`LibraryCatalog.capture(of:)`, `CaptureTime.isLater`):
  nothing's taken after its file was written, so a date more than two days after every copy's
  own is some clock's mistake, and the item is dated by its oldest copy's file date, like a file
  with no date in it. A lab's scanner a year ahead dated two rolls to October 2027, and they
  came first in everything that's newest first (seen 2026-12-31). Two days, since clocks are up
  to 26 hours apart and a file's date is read on this Mac's. The index keeps what the file
  says, which is what Lightroom is matched by; only the catalog decides what's believed, and
  an import still files by the date in the file. On a real archive of 33,000 files it changed
  those scans and nothing else. **A frame of a
  roll with details is the roll's**: dated the day it was first shot, else developed, with
  the roll's camera, and the Film facet (`LibraryFacet.film`) narrows by stock. An item is a
  shot: a RAW and its JPEG are one when they share a folder and base name in any copy, unless
  pairs are unstacked. Paths stay in the location's spelling (`/tmp/…`, not the
  `/private/tmp/…` a listing can give).
- **Narrowing is in memory** (`LibraryCatalog.apply`, off the main actor): tens of thousands
  of items in tens of milliseconds. Facets are year, camera, lens, file type and location,
  shown as columns like Lightroom's Library Filter. Values in one facet are alternatives;
  facets narrow each other; a facet's counts are over what the *other* facets and the words
  let through, so choosing a camera doesn't hide the other cameras. Words must all be in an
  item's names, its folders below the location, its camera or its lens.
- **Where the copies are is a facet too** (`LibraryFacet.copies`, `.duplicates`). Copies:
  what's only in one location — in the import folder, what isn't in its backup; in the backup,
  the years retired off the working drive — and how many locations hold the rest. Duplicates:
  what a location holds more than once, as a folder renamed on the working drive does under a
  sync that never deletes. By what's in the files, so a copy under another name or in another
  folder counts, which a mirror's compare, by path, can't know. And by file, not by shot
  (`LibraryItem.onlyIn`): a RAW on both drives beside a JPEG on one is only on that one.
  It's the fingerprint's "probably": it finds what to look at, and never says a file's safe
  to remove. Copies is offered with two locations or more, Duplicates once there are any.
  `photolib library find --only-in <location>` and `--duplicated-in` refuse a path that isn't
  a location: finding nothing there would read as everything being backed up.
- Scans run on their own two minutes after launch and every six hours, when a location's
  drive comes back, after an import and after a mirror copies, and when asked (⌘R; "Read
  Every Folder Again" ignores folder dates). One at a time, and not while something imports
  or a mirror copies. **A development build keeps its index in memory unless launched with
  `-indexPath <file>`**, and only then scans on its own.
- **It's what the window opens on**, unless a card or folder is open for import: then that,
  since that's what the window's for (`AppModel.fallbackSelection`). Closing the last card
  comes back to it, and with no location yet the window shows the setup. The sidebar runs
  Import, Library, Locations.
- **A photo is looked at in the window, never a panel or a sheet** (`PhotoViewer`, over the
  grid; the user doesn't want pop-up windows). A click picks one (`LibraryModel.selected`)
  and the arrow keys move it — up and down to the picture above or below in rows of
  different widths (`GridMove`). Space, Return or a double click shows it; Escape, Space or
  G goes back to the grid, at the photo it's on. It opens out of its tile and closes back
  into it (the picked tile says where it is, `selectedFrame`). ← → and a sideways swipe
  step, Z or a click zooms to 100% where it's clicked, a pinch anywhere to 400%: AppKit's
  scroll view zooms (`PhotoScrollView`). A filmstrip shows the photos either side. Quick
  Look is still in a tile's menu. The viewer knows a grid only as a `PhotoViewing` — what's
  picked, the grid's order, a caption — so Locations shows its photos with it too.
- **The picture comes in stages** (`ViewerImages`, in memory only): the grid's thumbnail at
  once, then one the size of the space it has — a RAW's own embedded preview, never the RAW
  (an X-T4's is 4416 px, read in ~0.2 s) — read ahead for the photo after, the one before
  and the next again, so stepping doesn't wait. Only zoomed in is every pixel read
  (`Thumbnailer.fullSize`): an X-T4 RAF decodes in 1–1.5 s, and only the last is kept. A
  pair shows its JPEG; an item whose drive isn't connected, its cached thumbnail.
- Not yet: iCloud Photos assets that aren't imported, smart collections, and a map.

### What's in the photos

Vision looks at each photo on this Mac (`PhotoAnalyzer`): its subjects (the Subject facet, and
words for the search), the text in it (words), a feature print (Find Similar), and whether
it's a screenshot or a receipt (`isUtility`, a value of the Subject facet).

- **It reads the 640 px thumbnails in the disk cache, never an original** (`AnalysisPass`). A
  photo none of whose copies has one waits until `ThumbnailPass` has made it, or a grid has
  shown it. It reads with `ThumbnailCache.peek`, which doesn't mark a
  thumbnail as used: eviction goes by what people looked at.
- **Once per content**, whatever its copies. A RAW whose thumbnail is cached stands for the
  JPEG beside it, which stacked grids never make one for. Videos are left out.
- Results are in `Index.sqlite`, a cache: `analysis` (read with the catalog) and
  `featurePrint` (1.5 KB a photo, read only to compare). Each is kept as it's made, so a
  stopped pass goes on where it was. **Bump `PhotoAnalyzer.version` when a result would come
  out differently**: every photo is looked at again, and what's known stays until then. The
  request revisions are named, since prints of two revisions can't be compared.
- It runs after each scan (`PhotoAnalysisModel`), at background priority, one photo at a time,
  resting as long as it worked, and waits while something imports, copies or scans, and while
  the Mac's hot or in Low Power Mode. Ten failures in a row end a pass. Settings › General
  turns it off. **A development build only looks at anything with `-thumbnailCachePath`.**
- **The missing thumbnails are made in the background** (`ThumbnailPass`), five hundred at a
  time with both passes after each lot, so photos can be found as it goes. On by default,
  since without it only what's been scrolled past can be found; Settings › General or
  `make-thumbnails` turns it off. `photolib library analyse` makes none and goes before it.
  - It reads originals, and only what a preview takes. The nearest copy first: a disk before a
    share, the RAW of a pair (the one a stacked grid shows). Disks' photos come before shares',
    newest first. What isn't a RAW and is over 100 MB waits to be shown: decoding one takes
    several times its size in memory.
  - **Only for photos still to be looked at.** So an evicted thumbnail, an emptied Caches or a
    share mounted at another path (the path's in the key) reads nothing again, and there's no
    list of its own to keep: what's left is worked out from the index and the cache each time.
  - It fills the cache to 80% of its limit at most, so it never causes an eviction, and what
    it makes is dated 1970 (`writeUnseen`), so it's the first to go until somebody looks at it.
  - It waits for more than the other two (`PassConditions`): also on battery, while a mirror
    only compares, and while someone's using the app (it's in front and there was input in the
    last minute).
  - A root that isn't there is waited for, never mounted. A file that's no picture gets the
    cache's 30-day marker. One that can't be read gets it only once another on its drive can
    be; five in a row are the drive's fault, which is then left for that run.
- About 50 ms a photo on drawn test pictures (`PL_MEASURE_VISION=40 swift test --filter
  measureVision`), so with the rests the best part of an hour for 31,000. The very first
  photo took 42 s, once, on a busy Mac: Vision readying its models, it seems.
- **Find Similar** (the viewer's toolbar, a tile's menu, `photolib library similar`) shows the
  hundred nearest, nearest first (`LibraryFilter.similar`), with no cut-off: there's always a
  nearest, however unlike it is.
- Words are found anywhere in a word, as in names: `car` finds `carnival`.

### Finding a photo by describing it

"Red bike in the snow", through a CLIP-style model: an image encoder and a text encoder that
put photos and words in one space (`PhotoEncoder`).

- **The model is SigLIP 2** (`SigLIP2Encoder`): Google's `siglip2-base-patch16-256`, Apache 2.0, in
  [Fluid Inference's Core ML version](https://huggingface.co/FluidInference/siglip2-base-patch16-256-coreml),
  also Apache 2.0, at revision `524a5a7d666f23002853831915cf1cc13734f73f`.
- **It isn't part of the app, and it's downloaded only on the user's click or command, never by
  itself. Never commit weights.** Its folder (784 MB) goes in
  `~/Library/Application Support/PhotoLibrarian/Models/siglip2-base-patch16-256`:
  the two `fp16` `.mlpackage`s and `tokenizer.json`, checked by size (`PhotoModelFolder`).
  Without it all else works. Core ML's compiled form, about as large again, is made at first
  use and kept in `~/Library/Caches/com.ardennl.PhotoLibrarian/Models`.
- **Getting it** (`PhotoModelInstaller` in Core, `PhotoModelSetup` in the app): a button in Settings ›
  General, the same one in the bar under All Photos' search field, where the wish comes up, and
  `photolib model install`. The bar can be put away with its ×, and Settings goes on offering it
  (`hidePhotoModelOffer`). The finder panel has the same offer. The window says how large it is and that it's from Hugging Face before
  anything's fetched. A request says nothing about the user: `URLSession` would send their
  languages and the app's version, so those headers are set to something plain.
  - The files come from the pinned revision into a folder beside the model's,
    `siglip2-base-patch16-256.photolibrarian-download`. Each is read back and checked by size and by
    the SHA-256 in the code (Hugging Face's own), and only when all are right does one rename make
    it the model. So half a download is never taken for one.
  - What a stopped download left is gone on from (HTTP `Range`), after a relaunch too. A lost
    connection is asked again a few times by itself. An answer of the wrong length, such as a
    network's sign-in page, is refused before anything that's there is given up for it.
  - It wants room for what's still to come and for Core ML's form as well.
  - A folder that's in its place without being a whole model is someone's, so it's moved aside
    (`…-incomplete`), never deleted. Nothing removes a model: that's for the user, in Finder.
  - `model install --from <folder>` is the same with a folder for a server: copied, checked and put in
    place the same way.
  - A job never takes over a download the window started: it's refused as `busy`.
- **It's used the moment it's there** (`LibraryModel.usePhotoModel`): no restart, and a pass over the
  photos starts. One put there by hand is found at launch, when Settings shows its row, and by
  `photolib model` and `library find --shows`. Nothing watches the folder.
- **A development build has a model only with `-photoModelPath <dir>`**, downloads one only to there,
  and compiles it into the temporary folder.
- **Photos go in as it was trained**: squeezed to 256 × 256, not cropped, shrunk the way Pillow's
  `BILINEAR` does, sRGB, from -1 to 1. That's the model's `config.json`; the model does none of
  it itself. Text is lower case, up to 64 tokens. Changing any of this needs a new `PhotoModel.id`.
- `GemmaTokenizer` is our own, about 150 lines: `swift-transformers` would bring a package and its
  dependencies for one tokenizer and one line of text. It gives the ids Hugging Face's own tests
  expect. The vocabulary is compared as bytes: Swift's strings take some of its tokens for one.
- On the processor and the Neural Engine, about 15 ms a photo on an M5 Pro, and as much again for
  the rest: a quarter of an hour for 31,000 by that sum. A short real pass, starting included,
  came to twice as long. Each half is let go of after two minutes.
  `PL_PHOTO_MODEL=<folder> PL_MEASURE_PHOTO_MODEL=300 swift test --filter measurePhotoModel`.
- **The cut-off, 0.08, is from a small set of real thumbnails, judged by eye**, many of them
  alike. English, Dutch and Portuguese all found what was there. Things that weren't there stayed
  under 0.09. With many more photos there'll be more near misses; look again then.
- Apple's MobileCLIP wasn't taken (December 2026): its repository licenses the models for
  research only (`LICENSE_MODELS`), and the Core ML version's own page still names an older,
  freer licence whose link is dead. Read a model's own licence, not its code's.
- **A second `AnalysisPass`, after Vision's**, with the same thumbnails, rests, waits and
  resuming. The two know apart what they have left. `photoVector` holds a vector per content
  (`UnitVector`: `Int16`, 1 to 1.5 KB) **and the id of the model that made it**: only vectors of
  one id are compared, and another model's are made again. Change `PhotoModel.id` when the model
  or how photos are fed to it changes.
- `PhotoSearch` compares the words with every vector, in memory, with Accelerate: 2 to 3 ms for
  31,000 made-up vectors of 512 or 768 elements, read in 0.08 s at the first search; 45 to 66 MB
  in the index (`PL_MEASURE_SEARCH=31000 swift test --filter measureSearch`, a release build).
- **A score, not a yes or no.** Everything above the model's own cut-off (`PhotoModel.cutOff`) is
  shown, best match first, in one section with a bar that says it isn't by date
  (`LibraryFilter.described`). The facets still narrow it.
- **The search field stays a word search**: a bar under it offers to look for photos that look
  like the words (⌘Return). Never done while typing, since it's another order. Without the model
  the bar offers that instead.
- `ColourEncoder` stands in for a model in tests and debug builds: it knows colours by name.

### Lightroom Classic, if there is one

The app needs no Lightroom. With a catalog set (`lightroomCatalogPath`: Settings › General ›
Lightroom Classic, or `photolib settings set lightroom-catalog …`; empty is none), All Photos
narrows by what's in it too — keywords, collections, flag, stars, colour label — and finds
captions (`LightroomCatalog`, `LightroomPhoto`, `LibraryModel.syncLightroom`).

- **Only ever a copy, taken while Lightroom has let go of the catalog**: Lightroom isn't
  running, and the lock file and write-ahead log are empty (`Mirror.lightroomInUse`, the
  catalog mirror's own test). The copy is checked against the catalog's size and date before
  it's read, and removed after. It's opened read-write — SQLite opens a WAL database only
  where it may make the `-shm` beside it — which is why it's never the catalog itself.
  Nothing is ever written to the catalog or to a photo.
- Read again only when the catalog's size or date changed since (`lightroomCatalog` in the
  index): after each scan, the moment Lightroom quits, when the setting changes, and when All
  Photos is first shown. The real catalog — 44k photos, 580 MB — reads in about a second. **A
  development build reads one only when launched with `-lightroomCatalogPath <file>`.**
- What's kept (`lightroomPhoto`, by Lightroom's path): each master photo's flag, stars and
  label; its keywords with every keyword above them (`lisbon` brings `portugal`); its
  regular collections (smart ones are rules in Lightroom's own code: not read); its caption.
  A virtual copy brings its keywords and collections to its master.
- **Matching** (`LightroomMatch`): each of an item's files by any copy's path, exactly and
  then ignoring case, else by base name and capture time — Lightroom has phone photos in
  `~/Pictures`, the library their NAS copies. What's found for a RAW and its JPEG is put
  together (`LightroomPhoto.merged`): with "Treat JPEG files next to raw files as separate
  photos", as in the user's catalog, the flag and stars are often on the JPEG.
- An item Lightroom doesn't have has no value in its facets, so choosing one leaves it out:
  Unflagged means in Lightroom, unflagged. Without a catalog the facets aren't offered, and a
  choice left in one is dropped.
- The filter bar's columns are chosen from each column's header, as in Lightroom's Library
  Filter (`libraryFilterColumns`); with a catalog the default is Date, Keyword, Camera, Lens,
  Flag.

### Handing imports to Lightroom Classic

With "Add imports to Lightroom Classic" on (`addImportsToLightroom`, off unless switched on:
Settings › General, `photolib settings set add-imports-to-lightroom`), what an import newly
places gets into Lightroom's catalog without Synchronize Folder (`LightroomHandoff`,
`LightroomPlugIn`, `LightroomHandoffModel`, `photolib lightroom`,
`LightroomPlugin/PhotoLibrarian.lrplugin`).

- **The app still never writes a catalog. Lightroom does**, through a plug-in the app carries:
  Lua, in `LightroomPlugin/PhotoLibrarian.lrplugin`, a folder in the app's Resources as it is.
  It calls the SDK's `catalog:addPhoto` for each file where it is, which is what "Add" does in
  Lightroom's own import. It never moves, copies, renames or removes, and a plug-in can't take
  a photo out of a catalog at all.
- **Only what an import placed, never whatever is in a folder.** `Importer.addToLightroom`
  (and `PhotosImporter`'s) sets `ImportedFile.lightroomQueuedAt` on a file the import copied.
  One found already there isn't new, and isn't put in line. That's what this has over
  Synchronize Folder and over a plug-in that watches folders: a leftover in a day's folder
  never comes along. `photolib lightroom queue <import>` puts an earlier import in line.
- **A file stays in line until the plug-in says it's in the catalog** (`lightroomAddedAt`).
  So Lightroom being closed, or quitting halfway, loses nothing: the file is offered again,
  and one that's in the catalog by then is found there (`catalog:findPhotoByPath`) and
  counted, never added twice. What Lightroom won't take is kept with its reason
  (`lightroomError`) and isn't offered again until `photolib lightroom retry` or Settings'
  Offer Again: it would fail every ten seconds otherwise. The plug-in says which files, and
  why, in a dialog (`Handoff.tell`), once, and Settings names the newest: a bezel is gone in
  three seconds, and the first refusal in Lightroom went unseen.
- `LightroomHandoff.offer` gives only files that are where their import put them. One deleted
  or moved since goes out of line (`markGoneFromPrimary`, by `Importer.isGone`); one whose
  drive is away waits (`held`). A RAW comes before the JPEG beside it.
- **The plug-in asks, the app answers.** Every ten seconds while Lightroom is open it runs
  `photolib --quiet --no-launch lightroom pending --plain` — a line a file: its id, the import
  that placed it and its path, with tabs between, since Lua has no JSON — adds what it's given, and says so with `lightroom added <ids>` or
  `lightroom refused --reason`. `--no-launch` is why Lightroom being open never starts Photo
  Librarian. The app doesn't log `lightroom.pending`.
- **Which catalog takes them is the user's say, a catalog at a time**, kept in the plug-in's
  own preferences by the catalog's path. The first time something waits it asks, once;
  Library › Plug-in Extras changes the answer. A catalog nobody said yes for is never added to.
- **What came in last is in a collection, Photo Librarian › Latest Import** (`collect` in
  `Handoff.lua`; the user's ask, 2026-12-28): `addPhoto` makes no import record, so Lightroom's
  own Previous Import stays as it was and nothing said where the photos went. It's emptied, not
  added to for ever: a photo of an import it doesn't hold empties it first when Photo
  Librarian's line has run empty since the last photo went in, and joins what's there when it
  hasn't. So an import that trickles in while it's copied is one lot, and so are several that
  waited together with Lightroom closed. Which imports it holds, and whether the line has run
  empty, are in the plug-in's preferences by the catalog's path. Photos only ever leave the
  collection, never the catalog. It's found by name, so one renamed or removed is made again;
  the set and the collection are each made in a write of their own and then looked for, since
  what a write makes can't be read until the write has ended. A photo the catalog had already
  goes in too. A collection that can't be made or written is logged and holds nothing up.
- **Installing is the user's action** (Settings' button, `photolib lightroom install`). The
  plug-in goes to `~/Library/Application Support/Adobe/Lightroom/Modules`, where Lightroom
  loads plug-ins from on its own, at launch, with a `Config.lua` naming this app's `photolib`.
  It writes only its own folder, and replaces only a folder that is this plug-in
  (`LightroomPlugIn.isOurs`, by `LrToolkitIdentifier`). **A development build installs only
  into a folder it's given** (`--to`), its test socket in `Config.lua`, for Plug-in Manager's
  Add: its plug-in asks the test instance, never the installed app.
- **An install shows nothing in Lightroom, so the app and the plug-in say how far it is.**
  Lightroom reads plug-ins only when it starts, and lists one it finds in its plug-in folder
  switched off until it's enabled once in File › Plug-in Manager (16.1, 2026-12-28: the user
  installed, saw nothing, installed again, reopened Lightroom and had to enable it by hand.
  Adobe's forum has the same from a test in 8.4.1, and one reply that says otherwise).
  `LightroomConnection` works out where things stand — not installed, Lightroom closed, needs
  a restart, not asking, connected — and its `note` says what's left to do: under the Plug-in
  row in Settings, live while Settings is open, after `photolib lightroom install`, and in
  `photolib lightroom`. Each install is stamped in `Config.lua` (`installed`, seconds since
  1970), and the plug-in says its stamp when it asks (`pending --plug-in`), so a Lightroom
  still running the copy from before an update is told from one running this copy. Whether
  the plug-in was ever switched on is whether it has ever asked (`lightroomPlugInHasAsked`,
  the installed app's default): that a plug-in has run in a Lightroom doesn't say so, a copy
  in the plug-in folder was listed switched off in one that had run another copy that
  afternoon. In Lightroom, the first time a newly installed copy starts, it says that it's
  running and whether it reached Photo Librarian (`greet` in `Handoff.lua`: a dialog the
  first time, a bezel after an update), from the loop that goes on only, since Enable starts
  two. `LightroomConnectionTests` pins the states and what's said.
- `Info.lua`'s `VERSION` is what `LightroomPlugIn.version` reads. Raise it when the plug-in
  changes, or Settings won't offer the update.
- Lightroom's own "Treat JPEG files next to raw files as separate photos" decides whether a
  JPEG beside a RAW is a photo of its own. The app reads it
  (`AgImport_treatJPEGSidecarsAsSeparatePhotos`, in Lightroom's defaults) only to warn. It
  matters for Synchronize Folder too: with it off, one took every JPEG photo of a month out
  of a catalog that had them as photos, and made them their RAFs' sidecars.
- **Lightroom's Lua is 5.1 and has no undeclared globals**: every name in the plug-in is a
  local. `LightroomPlugin/mock.lua` stands in for Lightroom, with mocked `Lr*` modules and a
  real `photolib`, to run the plug-in against a test instance (see Verifying). What it can't
  tell is how Lightroom itself behaves: try a change on a throwaway catalog.
- What it leans on in the SDK, from Adobe's API reference: `addPhoto` only inside
  `withWriteAccessDo`, which throws when the catalog is busy unless given a `timeout`, and
  with one returns `"aborted"`; `findPhotoByPath` only inside an `LrTasks` task;
  `LrTasks.execute` returns the shell's exit status and holds up only its own task; a
  plug-in's scripts share nothing but its preferences for certain, which is why the loop
  that goes on is named there (`prefs.loop`), and a reloaded plug-in's old loop ends.
- **Seen in Lightroom Classic 16.1 (2026-12-28)**, with seven files waiting. Plug-in Manager's
  Add starts it at once: the log has "Asking", "Stopped asking", "Asking" within 40 ms (init,
  then enable), and one loop goes on, a question every ten seconds. `addPhoto` took 1.25 s a
  file, so a card of 400 is eight minutes of adding. With "Treat JPEG files next to raw files
  as separate photos" on, a JPEG added after its RAF is a photo of its own. A file that isn't a
  photo is refused with `canReadFile: <AgErrorID>dng_error_bad_format</AgErrorID>`
  (`Handoff.plain` puts that in words). A file outside the catalog's folders gets a root
  folder of its own, named for the folder it's in. **`addPhoto` makes no import record**: the
  photos aren't in Lightroom's "Previous Import", which is what the Latest Import collection is
  for. The refusal's clause in the bezel went unseen, which is what the dialog is for.
- **Lightroom starts the plug-in only once its window has come to the front** (16.1, macOS,
  2026-12-28), whatever `LrForceInitPlugin` says. Reopened with the plug-in still added, it
  listed it among its installed plug-ins (`lrc_console.log`, in Lightroom's settings folder)
  and, behind other apps for over two hours, never ran `Start.lua`: nothing in the log, and a
  test instance listening heard nothing. The log's first line came three seconds after it
  was first clicked on, which is how long `start` waits before its first question.
  Adobe's guide has `LrForceInitPlugin` run the init script at startup "as long as the plug-in
  contributes at least a menu item", which this one does; another plug-in's notes (15.6, macOS)
  say what was seen here. So a Lightroom someone's working in has started it, and one opened
  hidden, or never turned to since, hasn't: what's imported waits until it is. Either menu item
  starts it too. `photolib lightroom` says when the plug-in last asked, and what to look at
  when it isn't asking.
  **Not yet seen:** the collection, the refusal's dialog and the greeting in Lightroom itself
  (the mock only), and what `addPhoto` does with a JPEG beside a RAW when Lightroom is set to treat it
  as a sidecar.

## Dragging and copying photos out

A photo's dragged from All Photos, Locations, the viewer and the panel under the menu bar icon — there from
iCloud Photos too — into any other app, and ⌘C or a tile's Copy puts one on the pasteboard. One at a time. Always a copy (the one rule).

- `Handout`, in Core, is what's handed over and how: which file, the copy, the refusals.
  `PhotoHandout` (`AppModel.handout`) is the drag and the pasteboard. A view that shows photos
  needs `.dragsOut(thumbnail:_:)` and, for its own Copy, `handout.copy { try model.handout(id) }`.
- **Which file**: a pair's JPEG, a RAW on its own, and unstacked the tile's own. Of an item's copies
  the nearest that's there, a disk before a share, and the next when that one can't be read. A pair
  whose JPEG is only on a drive that's away gives its RAW. With every drive away it isn't
  dragged, and Copy says why.
- **From iCloud Photos, what Photos shows** (`PhotosAssetFiles.shown`, in Core, tested): the edited version
  when there is one (`.fullSizePhoto`, `.fullSizeVideo`), else the original's own bytes. Of a RAW pair the
  picture, of a Live Photo the still. It has the asset's own name, with another extension only when the
  edit made another kind of file: `IMG_0012.PNG` cropped is `IMG_0012.jpeg`. An edited video lists its poster as
  a full-size photo: that's not it. An edit with no file of it is refused, never the original in its place,
  which may be what was cropped away. Except slow motion: Photos keeps that as an edit and makes no file.
- **Its bytes come through `PhotosFileReader`**, which the app's `PhotosHandoutReader` answers with PhotoKit, and
  download when they're only in iCloud. They wait under a hidden name like an import's (`VerifiedCopier.Incoming`),
  checked against the size Photos gives; one that fails or is stopped leaves nothing. A drag starts the
  download, the drop takes that one and never starts a second, and dropped nowhere it stops.
- What takes over 0.4 s shows how far it is, with a button to stop it (`PhotoDownloads`). Photos reports
  progress for a file that's on this Mac too, so that says nothing about iCloud.
- Which file, and so its name, has to be known the moment a drag starts, and listing an asset's files asks PhotoKit.
  Each tile reads it once its picture's there. A drag that's quicker is asked again as the pointer moves
  on (`HandoutError.stillReading`).
- **A drag offers a promise and a file URL, on one item.** The promise is for apps that
  take one: they say where, and the app writes the copy there with `VerifiedCopier`, under the next free name
  (`DSCF1234 2.JPG`) when it's taken. The URL is for those that don't, a browser's upload field
  among them (Chromium asks for no promises): a verified copy in the temporary folder, in a folder of its
  own (`PhotoLibrarian-copies`), which macOS empties. The app never does: it only takes away the empty folder
  of a copy that didn't come.
- **The URL is given when the drag starts, before the file's there.** `NSFilePromiseProvider` never
  asks a subclass for a type it calls `.promised`, and an empty answer sticks for the rest of the
  drag (both tried between two processes, 2026-12-30). The copy starts with the drag and is renamed
  into place, so what's at the path is whole or isn't there. Off a slow share a drop can come first:
  the app says when it's ready, to drag it again, and that copy's used then. Over 500 MB only
  the promise is offered (`PhotoHandout.largestForURL`).
- **A drop into the archive is refused** (`ArchiveRoots`: the import folder, its backup, mirrors' ends,
  locations, open sources; `photolib thumbnail` goes by the same). Only a promise says where it
  was dropped. An app that takes the URL makes its own copy, and the app can't know where.
- SwiftUI's drag modifiers can't keep a drag to copying. So a `DragGesture` on the tile says that
  one began, and AppKit does the dragging from the window's own view: no view for each tile, and
  what's over a tile, a pinned heading or the viewer, is still over it. The drag swallows the
  button coming up, so the window's told it did, far away (`PhotoDrag.letGo`), or the tile's gestures
  would wait for it. A drag can start in a window that isn't in front (`allowsWindowActivationEvents`),
  and so a click there picks a photo as it brings the window forward.
- **Edit › Copy is answered by the app's delegate**, which AppKit asks last: ⌘C in the search field is the
  field's. SwiftUI's `onCommand` wasn't found from the grid in the app's window. The pasteboard gets
  a file URL of a temporary copy, and a JPEG's, HEIC's or PNG's own bytes up to 30 MB, once the
  copy's made.

## The panel under the menu bar icon

A click on the icon opens a small panel: a search field over the newest photos, to drag one straight
into another app without opening a window (the user's ask, 2026-12-30). `FinderModel` is what's typed
and picked, `FinderPanel` AppKit's panel and its keys, `FinderView` what's in it.

- **It takes the keyboard without the app coming to the front** (`.nonactivatingPanel`): no Dock icon,
  and `WindowPresenter` doesn't know of it. It opens only when asked: the icon, the shortcut, the
  command line. Never at launch, at login or for a card.
- **It stays up through a drag and after the drop**, for the next photo. Escape, ⌘W, the shortcut, the icon
  and a press of the mouse outside it put it away, and so does whatever opens a window from it. A drag
  ends with the button coming up, and only a press counts. Losing the keyboard doesn't put it away:
  the app a photo's dropped on may take it.
- A press outside is heard by `NSEvent`'s monitors, which for the mouse need no permission. One on the icon
  is left to the icon, or it would close the panel and open it again. On another display's menu bar
  the icon isn't known for one, so a click just after a press outside doesn't open it.
- **It has its own search and its own pick; the catalog is All Photos'.** `LibraryFinderSource` reads it the first
  time the panel's opened (`LibraryModel.finderOpened`), never at launch, and lists it for itself.
  Not narrowed, its list is the catalog's own array. All Photos isn't laid out in days for it:
  `shown` does that when the window's looked at.
- A grid draws the list it was given (`FinderList`, a value): a tile that asked the source for its nth photo
  crashed as soon as a search found fewer.
- Each opening starts from the newest photos, with an empty field.
- **Space is a letter in the field and opens the picked photo in the grid** (`FinderKeys`, in Core, tested).
  Down goes from the field to the grid, up from the top row goes back, and typing in the grid goes
  on with the search. Return with nothing picked picks the first photo. Every ⌘ key is answered by the
  panel: the app's menus aren't filled in until it's been in front, and once they are, ⌘Q meant for the app
  underneath would quit this one.
- A photo's looked at in the window, never in the panel: `LibraryModel.reveal` opens the viewer on it,
  and drops what All Photos is narrowed to only when that leaves the photo out.
- Why a photo couldn't be handed over is said in the panel while it's up, and by the window otherwise.
- **It looks in one place at a time**, All Photos or iCloud Photos: the switch in the search field's row, ⌘1 and
  ⌘2, or `photolib open finder --in photos`. The words stay for the other, and it opens where it last
  looked (`finderSource`). A place conforms to `FinderSource`: how it lists, narrows, hands over and shows
  one. It adds its case to `FinderPhoto` with a tile in `FinderTile`, and goes in `FinderModel.sources`.
- With 3,008 drawn pictures, started afresh (2026-12-31, a development build): the panel's up in 40 ms and
  has its first twelve pictures in 180 to 210 ms, 160 to 180 of them reading and listing the catalog.
  After that it's up in 5 to 7 ms, its pictures in memory. The catalog took 13 MB and the panel with
  its pictures 18 more. `-debugFinderReport` measures it again.
- **Not yet seen:** a real click on the icon, real typing over another app, and a real drag out of it. In a test
  instance the panel had the keyboard and there was no Dock icon, but AppKit called the app active
  (`NSApp.isActive`): whether the app underneath stays in front, its menus in the menu bar, is to be looked at.

### iCloud Photos in the panel

`PhotosFinderSource`: what's on the phone, and the exports sent to it, are mostly not on the drives.

- **It never asks for access**, and registers for changes only once there is any, since that asks too. Without
  it the panel says so, and opens iCloud Photos in the window, which is where it's asked.
- Its own list, whatever the window's view is narrowed to, and its own search. It changes nothing in Photos.
- **The panel draws from values** (`PhotosEntry`), read for the whole library at once. A tile gets its `PHAsset`
  through `PhotoKitReads`, so a stuck Photos service can't stop the panel.
- **A search asks PhotoKit nothing** (`PhotosSearch`, in Core, tested). A word is found in an asset's name, its caption
  and keywords, or an export's original's name; or it's a date: `2025`, `august` (the user's language and
  English), `2025-08`, `2025-08-04`. Quick choices narrow it further: favourites, not imported, exports, videos.
- macOS 27 gives names, captions and keywords with the assets (`prefetchAssetExtendedMetadata`), but takes 3 s for
  14,000 where the assets take 0.2 s. So they're read after the list is up, once, and then only for what
  changed. Until then, and always before macOS 27, there are dates and the names the app's own records have.
- What's in the pictures isn't looked at: assets that aren't imported aren't analysed. A line under the choices
  says what the words are looked for in, since in All Photos they find more.
- It follows Photos while it's up. Put away, it only notes that something changed, and reads again when
  it's next opened: iCloud touches details all day.
- An asset is looked at in the window's iCloud Photos view, selected (`AppModel.showInPhotos`).
- With 14,394 assets (2026-12-31, a development build): listed 250 ms after the panel's up, its first twelve
  pictures 30 ms later. Thirty-three kinds of asset — edited or not, pairs, Live Photos, videos, slow motion, a GIF —
  each arrived at the size Photos has for it.
- **Not yet seen:** a real drag of one into another app, among them one that takes the address while it's
  still downloading; a change made on a phone turning up; and the panel before macOS 27.

## The command line (`photolib`)

Everything the window does can be done from `photolib`, for the user at a terminal and for
agents working for them (`docs/CLI.md`, the generated manual; `photolib reference` prints it).

- **The app does the work; `photolib` only asks.** It sends one JSON request over a Unix
  socket (`CommandListener`, `~/Library/Application Support/PhotoLibrarian/photolib.sock`,
  mode 0600, peers checked to be this user) and the app carries it out with its own models
  (`CommandServer`, in `PhotoLibrarian/Commands/`). So the Photos permission stays the app's
  — a separate binary would make the *terminal* ask for Photos — mirrors still run one at a
  time, imports still hold backups back, and a development build still dry-runs Photos.
  No second code path: a command calls what a button calls.
- **The request and result types are the CLI's public JSON** (`CommandTypes.swift`). Add
  fields freely; renaming one breaks the user's scripts. Bump `CommandProtocol.version`
  for a change an older client can't read.
- Long work is a **job** (`CommandJob`): it waits for the model the way the window does —
  `ImportModel.importFiles`, `BackupModel.runAndWait` (a token per queued mirror job, resolved
  when it ends or is dropped from the queue), `PhotosImportModel.importAndWait`,
  `PhotosRemovalModel.reviewAndWait` — and streams progress. A client that goes away doesn't
  cancel it; `jobs cancel` calls the model's own cancel.
- **Removal from iCloud Photos still waits for the user.** `photos remove` checks both
  drives, then opens the window's removal sheet (`reviewAndWait`) and waits: nothing is
  removed until they click Remove. Never add a way around the sheet.
- What a command writes is what the window would: `thumbnail` writes a new JPEG only
  (`.withoutOverwriting`), and never inside the archive — import and backup roots, mirror
  ends, locations, open sources (`ArchiveRoots`). `film straighten` is the one
  command that writes a new file *in* the archive, beside the scan, on purpose (see Film);
  it never replaces one. `eject` refuses a card that
  isn't a volume of its own (a `-debugInsertCard` folder would take its whole drive with
  it). `plan` and `import --dry-run` plan on copies (`ImportModel.preview`) and leave the
  window's import alone; only a real import files the source the asked way (`prepare`).
- `photos edit` needs particular assets (`PhotosQuery.picksAssets`: ids, dates, a name or a
  count), not a kind of asset across the library. A job waits on, and cancels, only work it
  started itself (`PhotosImportModel.start` returns its task), never the window's.
- The listener only ever removes a socket, and on stop only its own (`lstat`: device and
  inode); a file at the path that isn't a socket is left alone.
- The installed app listens at the default path. **A development build listens only when
  launched with `-cliSocketPath <path>`**, and only changes settings, locations and mirrors
  it was given on its command line (`ImportSettings.isGivenOnCommandLine`): saved, anything
  else would land in the installed app's defaults. `ImportSettings` itself no longer saves
  a value given on the command line, for the same reason.
- `photolib` ships inside the app (`Contents/Helpers/photolib`, the `photolib` target in
  `project.yml`, built from the `PhotolibCLI` library in the package). It talks to the app
  it ships in, and starts it in the menu bar (`-launchedByPhotolib YES`) when it isn't
  running. A debug `photolib` never starts one, and refuses to talk to anything without
  `--socket` or `PHOTOLIB_SOCKET`, so a development run can't reach the real archive by
  default. `~/.local/bin/photolib` links to the installed copy.

## Layout rules

- `PhotoLibrarianCore/` must not import SwiftUI or AppKit. It holds everything that
  touches files, and it has to stay testable with `swift test` — no app, no drives.
- `PhotoLibrarian/` is the SwiftUI app: `Models/` (`AppModel`, `ImportModel`,
  `ImportSettings`, `VolumeMonitor`, `ThumbnailLoader`, `WindowPresenter`, `LoginItem`, `Updates`,
  `HotKey`, `FinderShortcutModel`, `FinderModel`, `LibraryFinderSource`, `PhotosFinderSource`, `PhotoDownloads`, `LocationModel`, `LibraryModel`, `PhotoHandout`, and `PhotosLibraryModel`/`PhotosImageLoader`/`PhotosEditor`/
  `PhotosImportModel`/`PhotosResources`/`PhotosEdits` for PhotoKit, which needs the app's
  permission and so can't live in Core), `Views/`, and `Commands/` (`CommandServer`, what
  `photolib` asks).
  Heavy work runs in Core's `@concurrent` functions, never on the main actor. Anything
  that stats a destination runs off the main actor too, because an asleep NAS can take
  seconds to answer.
- The app lives in the menu bar (`MenuBarItem`) and keeps watching for cards, and
  running backups that waited for their drive, with its window closed. At launch,
  `AppDelegate` keeps a login launch (`LoginItem.isLoginLaunch`) in the menu bar and opens
  the window for anything else. `WindowPresenter` gives the app a Dock icon only while a
  window is open. SwiftUI opens windows only from a view, so `WindowOpener`, the one view
  that's always there, carries out the presenter's requests. The main window never
  restores itself (`.restorationBehavior(.disabled)`); otherwise it would come back at login.
- **The menu bar icon is AppKit's status item, not SwiftUI's `MenuBarExtra`**, which code can't open and which has
  one answer for every click. A click toggles the panel; a right click or a Control-click shows the
  menu, and so does the panel's button. The menu is still SwiftUI's `MenuBarMenu` (`NSHostingMenu`), and
  `WindowOpener` shows nothing and sits in the icon's button: `openWindow` and `openSettings`
  work from there. What in the menu needs looking at is in the panel too (`FinderAttention`).
- macOS won't let a background app take the keyboard, and a card being inserted isn't the
  user turning to the app. So the window opens on top of other apps
  (`orderFrontRegardless`) without taking focus. Opening a photo from the panel is turning to
  it: `WindowPresenter.showMainWithKeyboard` asks for the keyboard too.
- **One shortcut works in every app** (`FinderShortcutModel`, `HotKey`; Control-Option-Command-P,
  on by default): it opens the panel under the menu bar icon, and a second press puts it away.
  **`AppModel.showFinder(toggling:)` is the one method that says so**, for the shortcut and
  `photolib open finder`, which only ever shows it.
  - Carbon's `RegisterEventHotKey`, which needs no permission: macOS tells the app about that
    combination and no other key. An event tap or a global `NSEvent` monitor hears everything
    typed, and has to be allowed to.
  - It's registered exclusively. An ordinary registration succeeds whoever else has the
    combination (tried on 27.3). By Apple's header every app with it then gets the press, or
    only the one holding it exclusively, and nobody's told. An exclusive one is refused when
    another app's is exclusive too, and Settings says so. macOS lets its own (Spotlight,
    screenshots) be registered as well, and others found the press may never come, so those
    are looked up first (`CopySymbolicHotKeys`) and refused.
  - A combination needs Command or Control (`KeyShortcut`): with Option alone it's a letter
    somebody types. ⌘C, ⌘W and their like are refused too, since every app would lose them.
  - The setting is text (`ctrl+opt+cmd+p`, `off`), and a key in it is a place on the keyboard,
    named as on a US one. Settings shows the character it types on the user's own layout.
  - A new one that's refused leaves the old one in use. One that's taken at launch is asked
    for again for half a minute (a copy of the app that's quitting may hold it), and whenever
    Settings opens.
  - **A development build registers nothing unless launched with `-finderShortcut`**, and never
    Control-Option-Command-P, whatever it's given: the installed app has that.
- `LibraryStore` (GRDB, `~/Library/Application Support/PhotoLibrarian/Library.sqlite`) is
  the app's own record of imports and owed backups. It's an index, never the truth:
  deleting it loses history, not photos. An import the app was stopped in the middle of is
  closed at the next launch (`closeUnfinishedImports`), ended when its last file was placed;
  what it still owes the backup stays owed.
- The Xcode project is generated: edit `project.yml`, then run `xcodegen generate`.
  `PhotoLibrarian.xcodeproj`, `PhotoLibrarian/Info.plist` and
  `PhotoLibrarian/PhotoLibrarian.entitlements` are not committed.
- `LightroomPlugin/PhotoLibrarian.lrplugin` is Lightroom Classic's plug-in: Lua, not
  compiled, a folder resource of the app (`project.yml`). `LightroomPlugin/mock.lua` beside it
  isn't part of the app.
- `Site/` is the app's public page and the addresses a released copy depends on (see
  Updates). Not part of the app: static files, no build step, no JavaScript. It's dressed
  like its siblings, ardenlab.dev and loopback.ardenlab.dev: Space Grotesk for display
  (`fonts/`, with its licence), a mono face for labels and links, the name and its links
  across the top, hairlines between things. The colours are the icon's own, and the text is
  the Mac's face, as the app's is. The hero's picture is the icon as `ictool` renders it
  (`--width 320 --height 320 --scale 2`, each appearance), made WebP with `cwebp`.
- The app's icon is a slide in its mount: ivory, and graphite when icons are dark
  (`PhotoLibrarian/AppIcon.icon`, an Icon Composer document; a macOS icon set can't hold a
  dark variant, `actool` drops it without a word). `swift Tools/AppIcon.swift
  PhotoLibrarian/AppIcon.icon` draws it: the mount is the document's fill, the window and
  what's printed on the mount are flat pictures over it, a set for each appearance, and
  macOS makes the clear and tinted styles from those. Change the drawing and run it again,
  never the PNGs. `icon.json` has no published format: the keys in it are ones `ictool`
  was seen to honour, and the script's header says how to render each style with it. macOS
  keeps a built app's icon by its path, so judge a change from a fresh copy of the build.
- No App Sandbox. This is a personal tool that reads cards and writes to arbitrary drives.
  macOS asks once for removable-volume and network-volume access, and for Photos when
  that view is first opened (the usage strings are in `project.yml`).

## Verifying

```sh
cd PhotoLibrarianCore && swift test
PL_SAMPLE_CARD=<folder with real camera files> swift test   # also runs RealSampleTests
PL_PHOTO_MODEL=<the model's folder> swift test              # also runs RealPhotoModelTests
xcodegen generate
xcodebuild -project PhotoLibrarian.xcodeproj -scheme PhotoLibrarian \
  -derivedDataPath build/DerivedData -destination 'platform=macOS' \
  -packageAuthorizationProvider netrc build   # or it asks the keychain: see Releasing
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

Without `-mirrorsFile` and `-locationPaths` a test instance reads the saved mirrors and
locations, which name the real drives. It copies and compares nothing by itself, but it lists
them, and may look whether their drives are there. Give every test both, empty when it needs
none: `-mirrorsFile <a file holding []>` and `-locationPaths '()'`.

Test `photolib` against a test instance only: add `-cliSocketPath /tmp/pl/photolib.sock` to
its launch and pass `--socket /tmp/pl/photolib.sock` (or `PHOTOLIB_SOCKET`). Without them,
`photolib` talks to the user's own instance and the real archive. Settings, locations and
mirrors a test should change go on the launch line too (`-locationPaths …`,
`-mirrorsFile …`). After changing a command, regenerate the manual:
`PhotoLibrarianCore/.build/debug/photolib reference > docs/CLI.md`.

The Lightroom plug-in runs without Lightroom against a test instance launched with
`-addImportsToLightroom YES`. It needs a Lua 5.1, which macOS doesn't have: lua.org's
`lua-5.1.5` builds with one `cc` line over its `src/*.c`, less `luac.c` and `print.c`.

```sh
photolib --socket /tmp/pl/photolib.sock lightroom install --to /tmp/pl/plugins
lua LightroomPlugin/mock.lua /tmp/pl/plugins/PhotoLibrarian.lrplugin run=loop answers=ok sleeps=15
photolib --socket /tmp/pl/photolib.sock lightroom        # what the app makes of it
```

The mock's own header lists what it takes: a dialog's answers, a file Lightroom refuses, one
the catalog has already, a catalog that's busy, Reload Plug-in, Plug-in Manager's Enable, and `state=<file>` to keep the
catalog, its collections and the plug-in's preferences from one run to the next (an import, then
the import after). For Lightroom itself, add that
folder in File › Plug-in Manager **with a throwaway catalog open**, and say yes for that catalog
only: a plug-in's scripts run in whichever catalog is open.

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
- `-debugImportSelection YES`, with `-debugSelectNewest <n>`, imports the selection from
  iCloud Photos once the library's read — only in a test instance, so pair it with
  `-debugOpenFolder <empty dir>` and scratch `-primaryRootPath`, `-backupRootPath` and
  `-libraryPath`. `-debugRemoveSelection YES` then checks the selection for removal and
  confirms it as a dry run; `-debugRemoveSelection review` only opens the sheet (a snapshot
  writes it as `NN-sheet.png`). `-debugImportFilter notImported` opens on what isn't
  imported yet. Reading from Photos only reads, but the copies in scratch are the user's
  photos: delete them when done.
- `-lightroomCatalogPath <file>` gives a test instance a Lightroom catalog; give it a copy
  whose `AgLibraryRootFolder.absolutePath`s are rewritten to the scratch roots, never the
  real one.
- `-debugShowLibrary YES` opens on All Photos; `-debugLibraryFilter 'camera=X-T4,X100S;year=2026;text=dscf'`
  narrows it as if the values had been clicked (`LibraryFacet` names, `text` for the
  search field, `shows` for a description). Give it `-indexPath <scratch file>` to keep the index between launches.
- `-photoModelPath <dir>` gives a development build the model that finds photos by a description, or
  the place to download it to (`photolib model install`, or `--from` a copy that's here already);
  `-debugColourEncoder YES` does without one, and knows only the names of colours. Give either
  `-thumbnailCachePath` and `-indexPath` too, and a scratch index only.
- `-debugViewer 'select 3; key space; key right; click 0.5 0.5; key escape'` drives All
  Photos' viewer once it has photos, a command a second (`-debugViewerEvery <s>`): `open`
  and `select <n>` (the grid's nth item), `next`, `previous`, `zoom`, `grid`, `wait`, and —
  through the window, the way a keyboard or mouse would — `key <left|right|up|down|space|
  return|escape|z|g|command-return|command-c>` (the last chooses Edit › Copy) and `click <x> <y>` (fractions
  of the window, from the top left; `2` after them double-clicks). The
  `library` log category says at debug level how long each photo took and whether it had
  been read ahead. Window snapshots don't capture a playing video; `screencapture -l` does.
  With `-debugShowLocation <folder>` it drives that folder's viewer instead, and `select`
  gives the grid the keys as a click would.
- `-debugDragOut "<n> <folder>"` puts on a pasteboard of the instance's own what dragging the grid's nth
  item (from 0) would, writes what's there to `-debugDragOutReport <file>`, with whether its path
  is in the archive, and has the promise kept in that folder the way a drop would: give it one in
  the archive to see the refusal. `-debugViewer`'s `drag <x> <y>` drags a tile, or the viewer's
  photo, through the window as far as where the drag would begin, and reports which photo; with
  `key command-c`, the report says what was copied. Only in a test instance (`DebugIsolation`),
  which copies to its own pasteboard, never the Mac's. **No script starts a real drag**: it would
  follow the pointer of whoever's using the Mac, and drop where that is. So a drop into another
  app is only ever tried by hand.
- `-debugStraighten <scan>` opens the scan's folder in Locations with the scan in the
  straightening view; `-debugStraightenAngle <degrees>` (positive only: the arguments domain
  reads `-1` as a flag) turns it, `-debugStraightenSave YES` saves once the border's found.
- `-debugShowLocation <folder>` opens the location that folder is in, at that folder, with
  the tree expanded down to it. `-debugSlowWalk <seconds>` waits that long after each folder
  of a walk, the way a network share does, to watch the grid fill. Add
  `-thumbnailCachePath <scratch dir>` to test the disk cache; the `thumbnails` log category
  says, at debug level, which tiles came from it.
- The sidebar tree's rows are `AXRow`s holding an `AXHeading` (the name) and an
  `AXDisclosureTriangle`: select a row by setting `AXSelected`, expand it by pressing the
  triangle.
- `-debugCloseWindowAfter <s>` and `-debugOpenSettingsAfter <s>` close the window and open
  Settings, the way the close button and the menu do.
- `-finderShortcut "ctrl+opt+cmd+f19"` gives a test instance a shortcut of its own: pick one nobody
  uses. `-debugPressFinderShortcut <seconds>` calls what the shortcut calls, that long after
  launch. The `shortcut` log category says whether it was registered, each press, and whether
  the panel got the keyboard. That's no real press.
- `-debugFinder <seconds>` opens the panel that long after launch, in a test instance only.
  `-debugFinderSearch <words>` types into it, a letter at a time, and `-debugFinderScript 'type red; key down;
  drag 0.2 0.2; key escape'` drives it, a command a second (`-debugFinderEvery <s>`): `type`, `select <n>`, and
  `-debugViewer`'s `key` (with `tab`, `delete`, `command-a`, `command-w` and `command-q` too), `click` and `drag`; `icon`,
  `shortcut`, `open` and `outside` for what opens it and puts it away; `problem <n>` for a drop into the
  import folder; `source <library|photos>`, `choose <favorites|notImported|exports|videos>`, `copy <n>`, and `cancel` for
  what's downloading. `-finderSource photos` opens it on iCloud Photos, and `-debugPhotosAccess <neverAsked|refused>`
  as if the app weren't allowed in. **What it copies from there are the user's photos**: delete them, in the
  drop folder and in the temporary folder's `PhotoLibrarian-copies`. `-debugFinderReport <file>` gets how long it took and where things stand after each. With it,
  `-debugDragOut` takes the panel's nth photo, and snapshots include the panel (`NN-finder.png`, on a plain
  background in place of its material). A locked screen gives no window the keyboard, and the report says so.
- `-debugShowUpdates YES` shows what a released copy has about updates, in the menus and at
  the end of Settings › General, with nothing behind it: a development build never looks.
  `-debugWaitingUpdate 9.9.9` with it has that version waiting, as after a daily check.
- `-debugSnapshotDir <dir>` writes PNGs of the app's own window on a timer, plus
  `NN-sheet.png` while a sheet is open. They don't capture the sidebar's material; where
  the terminal may record the screen, `screencapture -o -l<window id>` does.
  `-debugSnapshotScrollToEnd YES` scrolls the window to the bottom first, and
  `-debugSnapshotScrollTo <0…1>` part of the way: Settings, with `-debugCloseWindowAfter` since the
  largest window is the one that's written.
  `-debugSnapshotMenuBar YES` also writes the menu bar icon (`NN-icon.png`) and a text
  file (`NN.txt`) for each round: whether there's a Dock icon, which windows are open, and
  the menu's items, read by opening it, or that the panel's up.
- Measuring smoothness: `-debugAutoScroll <points a second>` scrolls the window's grid down
  and up (`-debugAutoScrollAfter`, `-debugAutoScrollFor`, `-debugAutoScrollRounds`) and
  reports late frames and how busy the main thread was (`-debugAutoScrollReport <file>`).
  `-debugToggleClicks <n>` ⌘-clicks the newest iCloud photo in and out of the selection,
  with the inspector shown and hidden, and reports the main thread's time a click
  (`-debugToggleClicksReport <file>`; pair it with `-debugSelectNewest <count>`). Profile
  an optimized build (`SWIFT_OPTIMIZATION_LEVEL=-O`, its own `-derivedDataPath`), and
  compare main-thread time rather than frame times: a covered window gets no display link,
  and a busy Mac makes frame times noisy. Run the same measurement on a build of the
  commit before, since the numbers mean little alone.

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

## Releasing

`Tools/release.sh` builds the copy other people can open: a Release archive, exported signed
with a Developer ID certificate, checked, notarised by Apple, stapled and zipped
(`build/Release/PhotoLibrarian-<version>.zip`; its header says what has to be set up once).
`Tools/publish.sh` gives it out (see Updates). The daily copy in `/Applications` is still a
development-signed Release build.

- **It only builds, and never opens what it built.** A Release build is the real app: a
  second copy running beside the installed one would work on the real archive. It does run
  the signed `photolib --version`, which asks nothing of any app, because a signature can
  verify and still be refused at launch. It builds in `build/Release` and
  `build/ReleaseDerivedData`, never the folders a development run uses.
- **Xcode's export does the signing** (`xcodebuild -exportArchive`, `developer-id`): the app
  again, and everything in it, `photolib` and Sparkle with the helpers inside it, with the
  hardened runtime and a timestamp, and without `get-task-allow`, which Xcode adds for
  debugging. Signing as the archive is built reached only what Xcode builds itself, and
  would have left Sparkle's helpers as they came. The script still checks every binary
  before anything is sent: that's what the notary service reads.
- **Builds from a script fetch packages with `-packageAuthorizationProvider netrc`.** Sparkle
  comes as a download, and for that `xcodebuild` asks the keychain for a GitHub password: a
  prompt on the user's screen, behind which a build waited ten minutes, twice. The packages
  are public, and there's no `.netrc`.
- **The version is `MARKETING_VERSION` in `project.yml`.** XcodeGen writes `1.0` and `1` into
  the Info.plist unless told, which the app called itself until 2026-12-29. A release's build
  number is the number of commits it's built from, so it only ever goes up; a build from
  Xcode is build 1.
- `PhotoLibrarian/Credits.rtf` is the About panel's credits: the licences of the packages the
  app is built with, word for word (`textutil -convert rtf` made it from a text file of
  them). A package added brings its licence there.
- The first whole runs (2026-12-29) took under two minutes each, the notary service's answer
  included, and Gatekeeper then called the app "Notarized Developer ID". So it did the first
  build with Sparkle inside (0.1.0, 2026-12-30, under three minutes), and the app unzipped
  from what the script made. **Not yet seen:** the zip opened on a Mac other than the one
  that built it.
- **The notary profile is read from the keychain, which a locked screen closes.** The script
  then stops before it builds, saying the notary service didn't take the profile, as it does
  when there is none. Run it with the Mac unlocked; signing works either way.

### Updates

- **Only a copy `release.sh` made looks for updates** (`Updates`, Sparkle 2). The script
  gives the build its feed (the Info.plist's `SUFeedURL`) and the key updates are checked
  with (`SUPublicEDKey`), both from `Tools/release-settings.sh`; a build that names no feed
  shows nothing about updates and starts nothing. A development build never looks, whatever
  its Info.plist says. Neither does the Release build installed from a checkout: it's
  build 1, and every release would look newer.
- **It's the one thing the app asks the network on its own**: the feed, once a day, and
  nothing about the user or the Mac goes with it. (The inspector's place search asks Apple
  when the user searches, Photos fetches from iCloud, and the model comes from Hugging Face when the
  user asks for it.) On unless switched off in Settings › General
  (`SUEnableAutomaticChecks`): left unset, Sparkle asks at the second launch, which for this
  app is often a login with no window open.
- **From the menu bar alone, the menu offers the update** ("Update to 0.2.0…"): Sparkle's
  window would open behind everything, and nobody asked
  (`standardUserDriverShouldHandleShowingScheduledUpdate`). With a window open Sparkle shows
  it as in any app, and the Dock icon stays while it does (`WindowPresenter.updateOpened`).
- Sparkle's version is exact in `project.yml`, and raised there on purpose. An Xcode build
  adds its pin to `PhotoLibrarianCore/Package.resolved` and `swift test` takes it out again:
  it's committed without, as the package has it.
- **The app's address is `photolib.ardenlab.dev`, and it's only a front** (`Site/`: a
  Cloudflare Worker of static files, the page and `_redirects`). `/appcast.xml` and
  `/download` lead to the newest GitHub release of this repository, which holds the zip and
  the feed. Every released copy asks the address it was built with for as long as it's on
  anyone's Mac, so one that's been given out is never taken away; where it leads can change.
  **Copies up to 0.2.1 ask `photolab.ardenlab.dev`**, the name the first releases went out
  under (put right 2027-01-01): the Worker answers at both with the same files, and the
  older name stays. Sparkle follows the redirects: its downloader is a plain
  `NSURLSession` (`Downloader/SPUDownloader.m`, read at 2.11.1). The site is deployed again
  only when the page changes: `cd Site && npx wrangler@4 deploy`.
- **`Tools/publish.sh` gives a release out, and checks the zip itself first**: its version,
  its feed and key, Apple's ticket, and that it's a build of the commit main is at.
  `release.sh` writes that commit beside the zip (`.commit`), read before it builds, since a
  build changes the checkout (`Package.resolved`). Then the feed so far comes from the newest
  release, Sparkle's `generate_appcast` adds the entry, and the release is made as a draft
  with the zip and the feed, then made public. `--dry-run` stops before anything is
  published.
- The zip is `PhotoLibrarian.zip` in every release: `/download` needs one name, and the
  feed tells entries apart by build number and keeps each one's address (tried with two
  builds). What's new is `docs/releases/<version>.md`, written for people: it's embedded in
  the feed as Markdown, which Sparkle shows in the update's window, and it's the release's
  page. An entry is only signed when the app's `SUPublicEDKey` is the keychain's key;
  `generate_appcast` otherwise warns and writes it unsigned, which `publish.sh` refuses.
- **The key updates are signed with outlives every release.** Its public half is in
  `Tools/release-settings.sh`; the private half is in the login keychain of the Mac that
  makes releases (`generate_keys`, in the package's `artifacts/sparkle/Sparkle/bin`, made it;
  `-x <file>` writes a copy to keep somewhere safe, `-f <file>` reads one back), and never
  in the repository.
- **A copy installs what's signed with that key, or what carries the Developer ID signature
  it has itself** (Sparkle's `SUUpdateValidator.m`, read at 2.11.1: either one passes, and an
  update that brings a new key has to be signed with it). So a lost key is replaced by a
  release that brings a new one, and a changed certificate by a release signed with the old
  key: never both in one release. Whoever has the key and the address can give every copy an
  update, so the key is nowhere in plain text. Neither `SUVerifyUpdateBeforeExtraction` nor a
  signed feed is on; either would narrow this.
- **Not yet seen:** any of it running: a check, the menu's offer, an update installing. That
  takes two released builds, and a Release build is the real app: not something to try
  beside the installed one.

## Roadmap

1. **Import from cards and film deliveries.** Done: preview/pick, camera by day and film
   by roll, stacked or unstacked pairs, verified copy, backup that waits for its drive,
   "safe to format", history. It lives in the menu bar and can open at login, so it's
   watching for cards with its window closed.
2. **Find everything.** Started: Locations browses the import folder, its backup and any
   added folder, one folder at a time. All Photos indexes every location — one photo, many
   copies, by content fingerprint — and narrows it by date, camera, lens, file type and
   location — and, with a Lightroom catalog, its keywords, collections, flags, stars and
   labels, and shows a photo large in the window (`PhotoViewer`), as Locations does. Next:
   the same viewer for the import grid and iCloud Photos (whose preview is still a sheet, and
   the import grid's Quick Look), with an info panel (⌘I) and full screen; `~/Pictures` and other drives
   as locations; smart collections; a full hash where two fingerprints need telling apart.
   Then what's in a photo, worked out on this Mac rather than by a server like Immich:
   Vision's subjects, text in photos and Find Similar, read from the cached thumbnails, are
   there, and so are words ("red bike in the snow"), with SigLIP 2 once the user has
   downloaded it. Thumbnails of photos no grid has shown are made in the background. Next: faces, with a face-embedding model. People's names are the user's work, so they go in
   `LibraryStore`, never the index. Walking a share over SMB is orders of magnitude slower than on the
   server itself, so large scans should run there when they can.
3. **Phone.** PhotoKit on the Mac sees iCloud Photos. Done: the "iCloud Photos" view
   browses the whole library by day; its inspector edits caption, keywords, rating,
   favourite, date and location; it imports originals into the import folder by the day
   each was taken, keeps a ledger of what's where, and removes from iCloud what both drives
   hold. Next: import new phone photos on their own from the menu bar (`PHPhotoLibrary`'s
   persistent change tokens say what's new), and re-link the ledger by cloud identifier if
   the Photos library is ever rebuilt.
4. **Exports.** Where every derivative went. Started: a Lightroom export in iCloud Photos is
   linked to the photo it was made from, and never imported as a photo of its own. Next:
   `photolib photos add`, called from a Lightroom export action, putting an export
   straight into iCloud Photos with its lineage recorded as it's made — which needs a new
   exception to "nothing is ever created" in Photos, and so the user's say.
5. **Lightroom Classic plug-in.** Started: with "Add imports to Lightroom Classic" on, the
   plug-in adds what's imported to the catalog Lightroom has open (`catalog:addPhoto`). Next:
   an export post-process action for lineage; a film scan straightened into a new file handed
   over too. Without it: Library › Folders › right-click the month › Synchronize Folder, with
   Lightroom's "Treat JPEG files next to raw files as separate photos" as the catalog has them.
