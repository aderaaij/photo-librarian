# photolib

`photolib` is Photo Librarian's command line. It does what the app's window does —
import cards and film deliveries, back up the archive, browse folders, and look after
iCloud Photos — for a person at a terminal or for an agent working on their behalf.

It doesn't do the work itself. It asks the running app over a private socket, and the
app does it with its own models: the same verified copies, the same backups, the same
refusals, and the same Photos permission. What a command does shows in the app's window
too. If the app isn't running, photolib starts it in the menu bar.

## The rules it keeps

**Originals are never modified, moved, deleted or overwritten.** Nothing in photolib
can change that:

- Imports copy. Every copy is written under a temporary name, read back from disk and
  compared, and only then given its name. A name already taken by a different file is a
  *conflict*: reported, and the existing file is left alone. Nothing is ever deleted
  from a card; `eject` only unmounts it, and formatting happens in the camera.
- Mirrors copy what's missing and never delete. A file at the destination is never
  replaced, except by a mirror set to `replace-with-newer` — meant for a Lightroom
  catalog, never for photos.
- Folders are never created. The import folder, the backup folder and both ends of a
  mirror have to exist already, so an unplugged drive can't turn into a folder on the
  Mac's own disk.
- `ls`, `locations` and `thumbnail` only read. A thumbnail is written to a new file,
  never over an existing one and never inside the archive's folders.
- `plan` and `import --dry-run` change nothing, not even the import showing in the
  window.
- `film set` keeps a roll's details in the app's library. Nothing is written into the
  scans, and no folder is renamed.
- `film straighten` writes a straightened copy beside a scan, `<name>-straight.jpg`:
  the one new file photolib makes in the archive, so the backup picks it up and
  Lightroom finds it. The scan isn't touched, and nothing is ever written over.
- `lightroom` never writes a Lightroom catalog. It keeps the line of files that imports
  placed, and Photo Librarian's plug-in inside Lightroom Classic adds them to the
  catalog Lightroom has open, where they are. `lightroom install` writes only that
  plug-in's own folder, where Lightroom loads plug-ins from.
- `photos edit` changes only a photo's details — caption, keywords, rating, favourite,
  date, location — never the photo. Photos syncs them to every device. It needs ids,
  dates, `--name` or `--limit`: a kind of asset alone would reach the whole library.
- **Removing from iCloud Photos needs the user.** `photos remove` checks both drives,
  then opens the app's confirmation sheet and waits; nothing is removed until they click
  Remove. An agent can't confirm it. The sheet says photolib asked for it, and Remove
  can't be clicked in its first moment on screen. Removed photos go to Recently Deleted
  on every device for 30 days.

## For agents

1. Start with `photolib status --json`: whether the import folder and backup are
   connected, which cards are in, what's running.
2. Read with `--json`. Results are stable JSON objects; field names are documented
   under JSON results below, and new fields may appear.
3. Look before acting: `plan` before `import`, `import --dry-run`, `mirrors check`
   before `mirrors run`, `photos check-removal` before `photos remove`.
4. Long commands wait and print progress on standard error. If a tool call might time
   out, use `--no-wait`, then `photolib jobs show <job> --wait --json`. A job runs in
   the app: stopping photolib doesn't stop it; `photolib jobs cancel <job>` does.
5. Check the exit status: 2 means it finished but something needs a person's eye —
   failed files, conflicts, nothing safe to remove.
6. To see a photo, `photolib thumbnail <file-or-asset-id>` prints the path of a JPEG
   you can read.
7. Never point a test at the user's real archive. A development build listens only
   when launched with `-cliSocketPath <path>`; talk to it with `--socket <path>`. A
   development photolib refuses to talk to anything without `--socket`.

## Conventions

- **Paths** are absolute in results. Relative paths you type are taken from the
  current directory; `~` works.
- **Sizes** are bytes. **Instants** are ISO 8601 (`2026-09-25T13:03:07Z`). A **day**
  is `yyyy-MM-dd`. A shot's `captured` time is the camera's clock with no time zone
  (`2026-09-25 14:03:07`): that's the day it's filed under.
- A **source** is a card's volume name (`FUJI_X`), its path, or any folder. A folder
  that isn't open yet is opened for import, as "Import from Folder…" does.
- A **mirror** is named by its name, its id, or at least 4 characters of its id.
- An **asset** is an iCloud Photos local identifier, as `photos list` prints it.
- A **job** is `j1`, `j2`, … counted from the app's launch.
- `--socket <path>` (or `PHOTOLIB_SOCKET`) talks to the app listening there, instead
  of the installed app at `~/Library/Application Support/PhotoLibrarian/photolib.sock`.
- `--quiet` drops progress. Progress goes to standard error: rewritten in place in a
  terminal, a line now and then otherwise.
- `--no-launch` leaves Photo Librarian closed when it isn't running, and exits 3: for
  what asks all day, as Lightroom's plug-in does.

## Exit status

| Status | Meaning |
|---|---|
| 0 | Done. |
| 1 | Failed: nothing by that name, a drive not connected, refused, or an error. |
| 2 | Done, but needs attention: files that failed to copy, a mirror that failed, was skipped or found conflicts, nothing safe to remove. |
| 3 | Photo Librarian couldn't be reached. |
| 4 | Cancelled: in the window, or with `jobs cancel`. |
| 64 | The command line itself was wrong. |

With `--json`, a failure prints `{"error": {"code": "…", "message": "…"}}` on standard
output. The codes: `invalidRequest`, `invalidArgument`, `notFound`, `unavailable` (a
drive or folder isn't there), `busy` (something already running would clash), `refused`
(a rule says no), `noAccess` (Photos access), `unsupported` (needs a newer macOS),
`cancelled`, `versionMismatch`, `failed`, and `unreachable` (photolib couldn't reach the
app).

## How things are filed

- **Camera**: `{yyyy}/{MM}/{dd}` by the camera's clock (EXIF `DateTimeOriginal`; a
  video's file date). A RAW and its JPEG are one *shot*.
- **Film**: `film/{yyyy}/{roll}`, where the year is the year the roll was **developed**
  — never a frame's date. A roll is one source folder, and its folder is named by its
  details: `2026-08-31 Kodak Gold 200 (8264)` — developed, film, push, the lab's roll
  number — unless `--roll-name` names it. They're guessed from the lab's folder and file
  names; set them with `--developed`, `--camera`, `--stock`, `--push`, `--lab-roll`,
  `--shot-from`, `--shot-to`. A roll developed after today doesn't import. After
  import, `photolib film` keeps a folder's details in the app's library.
- **iCloud Photos**: into the import folder with the camera layout, by the day each was
  taken.
- The backup folder has the same layout as the import folder.

A shot's status in a plan: `new` (not in the import folder), `partial` (some of its
files are), `imported`, `archived` (only on the backup: a year retired off the working
drive), `conflict` (a different file has its name).

## Recipes

Import a card, and find out whether it's safe to format:

```sh
photolib sources
photolib plan FUJI_X --new
photolib import FUJI_X            # exit 2 if any file failed
photolib eject FUJI_X
```

Import a lab's film delivery as one roll, filed by the day it was developed:

```sh
photolib plan ~/Downloads/Roll8264 --profile film
photolib import ~/Downloads/Roll8264 --profile film --developed 2026-09-20 \
    --camera "Olympus 35 RC" --stock G200
```

Give a roll that's already filed its details, and get its Lightroom keywords:

```sh
photolib film show "film/2026/Roll8264 G200 2343"     # what the folder suggests
photolib film set "film/2026/Roll8264 G200 2343" --camera "Olympus 35 RC" --push +1
```

Check the backup, then run it:

```sh
photolib mirrors                  # how each stands
photolib mirrors check --json     # what's missing, what differs
photolib mirrors run              # every enabled mirror, one at a time
```

Find a day's iPhone photos and import what isn't archived yet:

```sh
photolib photos list --day 2025-08-04
photolib photos import --day 2025-08-04 --not-imported
```

Link Lightroom exports sent to the phone to the photos they were made from:

```sh
photolib photos find-exports --not-imported --from 2026-08-01
photolib photos list --archive exports
```

Tag and rate:

```sh
photolib photos edit --day 2025-08-04 --add-keyword Lisbon --json   # before and after
photolib photos edit <id> --rating 4 --favorite
```

Free up iCloud space — the user confirms in the app:

```sh
photolib photos check-removal --archive onBothDrives --to 2024-12-31
photolib photos remove --archive onBothDrives --to 2024-12-31 --no-wait
```

Find photos wherever they are — the SSD, the NAS, an added folder — each once:

```sh
photolib library find --camera X-T4 --year 2024 lisbon
photolib library find --year 2015 --facets --limit 0   # what to narrow by next
photolib library find --keyword japan --flag picked    # with a Lightroom catalog set
photolib library find --subject dog --year 2024        # what's in the photo
photolib library find padaria                          # words, and the text in photos
photolib library find --shows "red bike in the snow"   # by description, best match first
photolib model install                                 # what --shows needs: once, 784 MB
photolib library find --only-in "/Volumes/Photo SSD/pictures" --limit 0   # what has no other copy
photolib library similar "/Volumes/Extreme SSD/pictures/2026/09/25/DSCF1234.RAF"
photolib library scan                                  # look for what's new now
```

Have Lightroom Classic add what's imported, without Synchronize Folder:

```sh
photolib settings set add-imports-to-lightroom true
photolib lightroom install        # then restart Lightroom Classic
photolib lightroom                # what waits, and what Lightroom wouldn't take
```

Look at a photo:

```sh
photolib thumbnail "/Volumes/Extreme SSD/pictures/2026/09/25/DSCF1234.RAF" --size 1600
```

Test against a development build, never the real archive:

```sh
open -n "build/DerivedData/Build/Products/Debug/Photo Librarian.app" --args \
  -cliSocketPath /tmp/pl/photolib.sock -primaryRootPath /tmp/pl/ssd \
  -backupRootPath /tmp/pl/nas -libraryPath /tmp/pl/Library.sqlite -debugOpenFolder /tmp/pl/empty
photolib --socket /tmp/pl/photolib.sock status
```

A development build only changes settings, locations and mirrors it was launched with
(`-primaryRootPath …`, `-locationPaths …`, `-mirrorsFile …`): the installed app shares
its saved settings. It never writes to Photos without `-debugAllowPhotoEdits YES`, and
mirrors only compare without `-mirrorsFile`; `status` says so.

## Commands

Every command also takes `--json`, `--quiet`, `--socket <path>` and `--no-launch` (see Conventions).

### `photolib status`

```
OVERVIEW: What's going on: drives, cards, imports, backups, iCloud Photos, jobs.

Start here. Shows whether the import folder and its backup are connected, how many backups are
owed, which cards and folders are open, what the mirrors are doing, and any jobs running. In JSON,
`app` says whether this is a development build, and whether it really writes to Photos
(`writesToPhotos`) and really copies mirrors (`mirrorsCopy`).

USAGE: photolib status [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib open`

```
OVERVIEW: Show a place in the app's window: library, photos, backup, history, settings, a folder, a
file or a photo; or the panel to find a photo in: finder.

`photolib open finder` opens the panel under the menu bar icon, ready to type in, as the
shortcut in Settings › General does (`photolib settings get finder-shortcut`). It looks where
it last did, All Photos or iCloud Photos, unless --in says which. It never asks for access
to the Photos library: without it, the panel says where that's given.
`photolib open library` shows All Photos. `photolib open photos` also asks for access to
the Photos library, the first time.
A folder's path shows it: a card or folder open for import, or a folder in a location.
A file's path shows the folder it's in, with the file picked out — the original of an
iCloud Photos export, say, from `photos show`. An asset id, as `photos list` prints
it, selects that photo in iCloud Photos.

USAGE: photolib open [<place>] [--in <library|photos>] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <place>                 finder, library, photos, backup, history, settings, a folder's or file's
                          path, or an asset id.

OPTIONS:
  --in <library|photos>   With finder: where the panel looks, library or photos.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib sources`

```
OVERVIEW: Cards Photo Librarian sees, and folders open for import.

A card is any local volume with a DCIM folder. For a card, `safety` says whether it's safe to
format in the camera: everything on it on both drives.

USAGE: photolib sources [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib plan`

```
OVERVIEW: What's on a card or in a folder, where each shot would go, and what's imported already.

SOURCE is a card's name (FUJI_X), its path, or any folder — a lab's film delivery, say — which this
opens for import, the way "Import from Folder…" does.

Each shot's status: new (not in the import folder), partial (some of its files are), imported,
archived (not in the import folder but on the backup: a year retired off the working drive),
conflict (a different file has its name there; it's never imported over).

Camera imports go to {yyyy}/{MM}/{dd} by the camera's clock. Film goes to film/{yyyy}/{roll}, the
year it was developed: --profile film, and the roll options set a roll's details first. A roll's
folder is named by them — 2026-08-31 Kodak Gold 200 (8264): developed, film, push, lab roll —
unless --roll-name names it. Both roots use the same layout.

USAGE: photolib plan [<options>] <source>

ARGUMENTS:
  <source>                A card's name or path, or a folder.

OPTIONS:
  --profile <profile>     File as camera (by day taken) or film (by roll). The app suggests one.
  --new                   Only what an import would pick: shots not imported yet.
  --day <yyyy-MM-dd>      Only shots taken on this day. Repeatable.
  --roll <roll>           Only this film roll, by name or folder. Repeatable.
  --file <name>           Only this shot (DSCF1234, both files of a pair) or file (DSCF1234.RAF).
                          Repeatable.
  --status <status>       Only shots with this status: new, partial, imported, archived, conflict.
                          Repeatable.
  --roll-name <name>      Name the roll's folder (one roll: pick it with --roll). Without it, its
                          details name it. Empty goes back to that.
  --developed <yyyy-MM-dd>
                          The day the roll was developed: it decides the year folder.
  --camera <name>         The camera it was shot with. Empty clears it.
  --stock <name>          The film stock, e.g. "Kodak Gold 200"; a lab's code (G200) works. Empty
                          clears it.
  --push <stops>          Stops it was pushed or pulled in development: +1, -1. 0 or empty clears
                          it.
  --lab-roll <number>     The lab's roll number, on the negatives' sleeve. Empty clears it.
  --shot-from <yyyy-MM-dd>
                          The first day it was shot. Empty clears it.
  --shot-to <yyyy-MM-dd>  The last day it was shot. Empty clears it.
  --limit <limit>         Shots to list at most; 0 lists all. The folder summary always counts
                          every shot. (default: 200)
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib import`

```
OVERVIEW: Copy a card's or folder's shots into the import folder, verified, and back them up.

Picks what isn't imported yet, as the app does when a card is read; --all takes everything (what's
there already is verified, not copied again). The pick options narrow it. Every copy is written
under a temporary name, read back, and only then named; a name already taken by a different file is
a conflict, and left alone. The backup copy goes to the backup folder in the same layout, or waits
for its drive.

--dry-run lists what would be copied and copies nothing. For a card, the result says whether it's
now safe to format in the camera. Exit status 2 if any file failed.

    photolib import FUJI_X
    photolib import FUJI_X --day 2026-09-25 --dry-run
    photolib import ~/Downloads/Roll8264 --profile film --developed 2026-09-20 --stock G200
--camera "Olympus 35 RC"

USAGE: photolib import [<options>] <source>

ARGUMENTS:
  <source>                A card's name or path, or a folder.

OPTIONS:
  --profile <profile>     File as camera (by day taken) or film (by roll). The app suggests one.
  --all                   Everything, not only what isn't imported yet.
  --day <yyyy-MM-dd>      Only shots taken on this day. Repeatable.
  --roll <roll>           Only this film roll, by name or folder. Repeatable.
  --file <name>           Only this shot (DSCF1234, both files of a pair) or file (DSCF1234.RAF).
                          Repeatable.
  --status <status>       Only shots with this status: new, partial, imported, archived, conflict.
                          Repeatable.
  --roll-name <name>      Name the roll's folder (one roll: pick it with --roll). Without it, its
                          details name it. Empty goes back to that.
  --developed <yyyy-MM-dd>
                          The day the roll was developed: it decides the year folder.
  --camera <name>         The camera it was shot with. Empty clears it.
  --stock <name>          The film stock, e.g. "Kodak Gold 200"; a lab's code (G200) works. Empty
                          clears it.
  --push <stops>          Stops it was pushed or pulled in development: +1, -1. 0 or empty clears
                          it.
  --lab-roll <number>     The lab's roll number, on the negatives' sleeve. Empty clears it.
  --shot-from <yyyy-MM-dd>
                          The first day it was shot. Empty clears it.
  --shot-to <yyyy-MM-dd>  The last day it was shot. Empty clears it.
  --dry-run               Work out what would be copied, and copy nothing.
  --no-wait               Return the job at once instead of following it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib eject`

```
OVERVIEW: Eject a card. Nothing on it is deleted: formatting happens in the camera.

Says whether it was safe to format: everything on it on both drives.

USAGE: photolib eject <card> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <card>                  The card's name or path.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib close`

```
OVERVIEW: Close a folder opened for import. The folder itself is untouched.

USAGE: photolib close <folder> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <folder>                The folder's name or path.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib film`

```
OVERVIEW: Film rolls after they're filed: the camera, film and development kept for a folder of
scans.

A scan can't say what it was shot on: its headers name the scanner and the day it was scanned. So a
roll's details are kept in the app's library, for its folder — typed in at import, or here after.
All Photos then dates a frame by its roll (the first day shot, or else the day developed), gives it
the roll's camera, and narrows by film.

A folder is its path, or where it is under the import folder: film/2026/Roll8264 G200 2343. The
import folder's copy and the backup's share those details. Nothing is written into the scans, and
no folder is renamed: `show` gives the name its details would give it, to rename it by — on both
drives, with Lightroom, which finds photos by path. A renamed folder keeps its details: the library
finds its frames again.

`show` and `set` also give Lightroom keywords for the roll, in the hierarchy Film > Kodak > Gold
200, Film > Camera > …, Film > Exposure > EI 400, Film > Development > Push +1, to paste into
Lightroom's Keywording panel.

USAGE: photolib film <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  list (default)          Every roll the library has details for.
  show                    A folder's roll: what's kept for it, or what its name and frames suggest.
  set                     Keep details for a folder's roll. What isn't given stays as it was, or as
                          guessed.
  forget                  Forget a folder's roll details. Nothing on disk changes.
  straighten              Straighten the picture inside a scan's border, into a new file beside it.

  See 'photolib help film <subcommand>' for detailed help.
```

### `photolib film list`

```
OVERVIEW: Every roll the library has details for.

USAGE: photolib film list [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib film show`

```
OVERVIEW: A folder's roll: what's kept for it, or what its name and frames suggest.

Without details kept, it's a guess from the folder's name (a lab's Roll8264 +1 G200 2343: lab roll,
push, film), the lab's file names (31_08_2026_0001.jpg: the day scanned) and the frames' headers.
Nothing is kept until `film set`.

    photolib film show "film/2026/Roll8264 G200 2343"

USAGE: photolib film show <folder> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <folder>                The folder: a path, or where it is under the import folder.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib film set`

```
OVERVIEW: Keep details for a folder's roll. What isn't given stays as it was, or as guessed.

    photolib film set "film/2026/Roll8264 G200 2343" --camera "Olympus 35 RC" \
        --stock G200 --developed 2026-08-31
    photolib film set ~/Pictures/film/Roll01 --push +1

USAGE: photolib film set <folder> [--developed <yyyy-MM-dd>] [--camera <name>] [--stock <name>] [--push <stops>] [--lab-roll <number>] [--shot-from <yyyy-MM-dd>] [--shot-to <yyyy-MM-dd>] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <folder>                The folder: a path, or where it is under the import folder.

OPTIONS:
  --developed <yyyy-MM-dd>
                          The day the roll was developed: it decides the year folder.
  --camera <name>         The camera it was shot with. Empty clears it.
  --stock <name>          The film stock, e.g. "Kodak Gold 200"; a lab's code (G200) works. Empty
                          clears it.
  --push <stops>          Stops it was pushed or pulled in development: +1, -1. 0 or empty clears
                          it.
  --lab-roll <number>     The lab's roll number, on the negatives' sleeve. Empty clears it.
  --shot-from <yyyy-MM-dd>
                          The first day it was shot. Empty clears it.
  --shot-to <yyyy-MM-dd>  The last day it was shot. Empty clears it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib film forget`

```
OVERVIEW: Forget a folder's roll details. Nothing on disk changes.

USAGE: photolib film forget <folder> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <folder>                The folder: a path, or where it is under the import folder.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib film straighten`

```
OVERVIEW: Straighten the picture inside a scan's border, into a new file beside it.

A lab scans the whole frame, black rebate and all. The rebate's edges are straight; a crooked
horizon is inside them. This turns the picture inside the border by the angle given, enlarges it by
just enough that no corner is left empty, and puts it back inside the untouched border. The scan
itself is never touched: the result is a new JPEG beside it, `<name>-straight.jpg`, with the scan's
headers — the one new file photolib makes in the archive, so the backup picks it up and Lightroom
finds it next to the scan. It never writes over a file: to try another angle, give --output, or
move the first result away.

Positive degrees turn the picture counter-clockwise (the right side goes up), negative clockwise.
Half a degree is visible; three is a lot. Find the angle by eye against a grid, or measure a
horizon, and check the result with `thumbnail`.

The border is found from the pixels. Where a picture is as black as the rebate (a dusk road), or
sun flare covers the rebate, a side is worked out from the frame's aspect ratio instead and
reported as inferred; an uncertain border is a warning (exit status 2). --detect only reports the
border, and --margins fixes sides by hand.

    photolib film straighten 19_10_2026_0145.jpg --angle 1.8
    photolib film straighten 19_10_2026_0148.jpg --angle -1 --output ~/Desktop/0148-flat.jpg
    photolib film straighten *.jpg --detect
    photolib film straighten 19_10_2026_0161.jpg --angle -0.5 --margins 160,auto,auto,auto

USAGE: photolib film straighten <file> ... [--angle <degrees>] [--output <path>] [--aspect <aspect>] [--margins <L,T,R,B>] [--detect] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <file>                  The scans.

OPTIONS:
  -a, --angle <degrees>   Degrees to turn the picture: positive is counter-clockwise, negative
                          clockwise.
  -o, --output <path>     Where to write it, for one scan. Must not exist yet.
  --aspect <aspect>       The frame's long side over its short side, for a camera whose gate isn't
                          1.494.
  --margins <L,T,R,B>     Margins by hand, in pixels from each edge: left,top,right,bottom. `auto`
                          keeps a side as found.
  --detect                Only find the picture inside the border; write nothing.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib history`

```
OVERVIEW: Past imports: when, from where, how much, and backups still owed.

The history is the app's own index of what it copied, with each file's SHA-256 as read from the
source and where both copies are. It's an index, not the truth: the drives are.

USAGE: photolib history <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  list (default)          Imports, newest first.
  show                    One import: its folders, film rolls and files.

  See 'photolib help history <subcommand>' for detailed help.
```

### `photolib history list`

```
OVERVIEW: Imports, newest first.

USAGE: photolib history list [--limit <limit>] [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --limit <limit>         How many; 0 lists all. (default: 20)
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib history show`

```
OVERVIEW: One import: its folders, film rolls and files.

USAGE: photolib history show <session> [--limit <limit>] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <session>               The import's id, or the start of it.

OPTIONS:
  --limit <limit>         Files to list at most; 0 lists all. (default: 200)
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib backups`

```
OVERVIEW: Import backups that are waiting for the backup drive.

When the backup drive isn't connected during an import, its copies wait, and run as soon as the
drive is back. `mirrors` is the archive's own backup.

USAGE: photolib backups <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  pending (default)       Files whose backup copy is still owed.
  resume                  Make the owed backup copies now. The app does it on its own when the
                          drive connects.

  See 'photolib help backups <subcommand>' for detailed help.
```

### `photolib backups pending`

```
OVERVIEW: Files whose backup copy is still owed.

USAGE: photolib backups pending [--limit <limit>] [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --limit <limit>         Files to list at most; 0 lists all. (default: 100)
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib backups resume`

```
OVERVIEW: Make the owed backup copies now. The app does it on its own when the drive connects.

USAGE: photolib backups resume [--no-wait] [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --no-wait               Return the job at once instead of following it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors`

```
OVERVIEW: The archive's backup: folders kept copied into others, one way, never deleting.

A mirror copies what's missing at the destination and verifies every copy. It never deletes, and
never replaces a file at the destination — unless it's set to replace-with-newer, which is for a
Lightroom catalog, never for photos. Mirrors run one at a time, on the schedule, when a drive
connects, after an import, or when asked; never while something's importing. A mirror with no
successful run in 48 hours is stale.

A MIRROR is named by its name, its id, or the start of its id (4 characters at least).

USAGE: photolib mirrors <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  list (default)          Every mirror: where from and to, and how it stands.
  show                    One mirror: its settings, its latest run, and its latest compare since
                          the app started.
  run                     Compare and copy: one mirror (even one switched off), or every enabled
                          one.
  check                   Compare only, copying nothing: what's missing at the destination, and
                          what differs.
  cancel                  Stop a mirror, or the whole backup, after the file in flight. What's
                          copied stays.
  history                 Past runs and compares, newest first.
  add                     Add a mirror, from a preset or from scratch, or the one the app suggests.
  edit                    Change a mirror. Only what's given changes.
  enable                  Switch a mirror on: it runs on the schedule again.
  disable                 Switch a mirror off: it runs only when asked.
  remove                  Take a mirror off the list. Nothing on either drive changes.

  See 'photolib help mirrors <subcommand>' for detailed help.
```

### `photolib mirrors list`

```
OVERVIEW: Every mirror: where from and to, and how it stands.

USAGE: photolib mirrors list [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors show`

```
OVERVIEW: One mirror: its settings, its latest run, and its latest compare since the app started.

USAGE: photolib mirrors show <mirror> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <mirror>                The mirror.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors run`

```
OVERVIEW: Compare and copy: one mirror (even one switched off), or every enabled one.

Waits its turn behind a running mirror or an import. A mirror that waits for an app (Lightroom
Classic for its catalog) is skipped while it's open. Exit status 2 if a run failed, was skipped, or
found conflicts.

USAGE: photolib mirrors run [<mirror>] [--no-wait] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <mirror>                The mirror; every enabled one if left out.

OPTIONS:
  --no-wait               Return the job at once instead of following it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors check`

```
OVERVIEW: Compare only, copying nothing: what's missing at the destination, and what differs.

The health check: what's only on one drive.

USAGE: photolib mirrors check [<mirror>] [--no-wait] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <mirror>                The mirror; every enabled one if left out.

OPTIONS:
  --no-wait               Return the job at once instead of following it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors cancel`

```
OVERVIEW: Stop a mirror, or the whole backup, after the file in flight. What's copied stays.

USAGE: photolib mirrors cancel [<mirror>] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <mirror>                The mirror; everything running or waiting if left out.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors history`

```
OVERVIEW: Past runs and compares, newest first.

USAGE: photolib mirrors history [<mirror>] [--limit <limit>] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <mirror>                The mirror; every one if left out.

OPTIONS:
  --limit <limit>         How many; 0 lists all. (default: 20)
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors add`

```
OVERVIEW: Add a mirror, from a preset or from scratch, or the one the app suggests.

Both folders have to exist; nothing creates them. Presets:
  photos              Every photo, never replaced.
  year-folders        Only the source's 20* folders, like ~/Pictures/2026.
  lightroom-catalog   A Lightroom catalog folder: replaced with newer, previews
                      left out, paused while Lightroom Classic runs.

    photolib mirrors add --suggested
    photolib mirrors add --preset lightroom-catalog --source "/Volumes/Extreme SSD/Lightroom" \
        --destination /Volumes/photography/lightroom_catalogue

USAGE: photolib mirrors add <options>

OPTIONS:
  --suggested             Add the mirror the app suggests: the import folder into its backup.
  --preset <preset>       photos, year-folders or lightroom-catalog.
  --name <name>           Its name.
  --source <path>         The folder copied from.
  --destination <path>    The folder copied into.
  --include <pattern>     Copy only the source's own entries matching this, like 20*. Repeatable;
                          replaces the list.
  --clear-include         Copy all of the source's entries.
  --exclude <pattern>     Leave out names matching this at any depth. Repeatable; replaces the list.
  --add-exclude <pattern> Add a pattern to leave out. Repeatable.
  --remove-exclude <pattern>
                          Stop leaving out a pattern. Repeatable.
  --changed <rule>        keep (never replace; photos) or replace-with-newer (a Lightroom catalog).
  --pause-while-running <bundle-id>
                          Don't run while this app runs, by bundle id. Repeatable; replaces the
                          list.
  --clear-pause-while-running
                          Don't wait for any app.
  --wait-while-present <pattern>
                          Wait while a non-empty file like this is in the source folder.
                          Repeatable; replaces the list.
  --clear-wait-while-present
                          Don't wait for any file.
  --disabled              Add it switched off: it runs only when asked.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors edit`

```
OVERVIEW: Change a mirror. Only what's given changes.

USAGE: photolib mirrors edit [<options>] <mirror>

ARGUMENTS:
  <mirror>                The mirror.

OPTIONS:
  --name <name>           Its name.
  --source <path>         The folder copied from.
  --destination <path>    The folder copied into.
  --include <pattern>     Copy only the source's own entries matching this, like 20*. Repeatable;
                          replaces the list.
  --clear-include         Copy all of the source's entries.
  --exclude <pattern>     Leave out names matching this at any depth. Repeatable; replaces the list.
  --add-exclude <pattern> Add a pattern to leave out. Repeatable.
  --remove-exclude <pattern>
                          Stop leaving out a pattern. Repeatable.
  --changed <rule>        keep (never replace; photos) or replace-with-newer (a Lightroom catalog).
  --pause-while-running <bundle-id>
                          Don't run while this app runs, by bundle id. Repeatable; replaces the
                          list.
  --clear-pause-while-running
                          Don't wait for any app.
  --wait-while-present <pattern>
                          Wait while a non-empty file like this is in the source folder.
                          Repeatable; replaces the list.
  --clear-wait-while-present
                          Don't wait for any file.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors enable`

```
OVERVIEW: Switch a mirror on: it runs on the schedule again.

USAGE: photolib mirrors enable <mirror> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <mirror>                The mirror.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors disable`

```
OVERVIEW: Switch a mirror off: it runs only when asked.

USAGE: photolib mirrors disable <mirror> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <mirror>                The mirror.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib mirrors remove`

```
OVERVIEW: Take a mirror off the list. Nothing on either drive changes.

USAGE: photolib mirrors remove <mirror> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <mirror>                The mirror.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib lightroom`

```
OVERVIEW: Hand imports to Lightroom Classic: what's waiting for its plug-in, and the plug-in
itself.

Photo Librarian never writes a Lightroom catalog. With add-imports-to-lightroom on, the new files
of each import are put in line, and Photo Librarian's plug-in in Lightroom Classic adds them to the
catalog where they are, as Synchronize Folder would, while Lightroom is open. Only what an import
placed is added, never whatever else is in a folder. While Lightroom is closed they wait.

`install` puts the plug-in where Lightroom loads plug-ins from. Lightroom reads plug-ins when it
starts, and lists a new one switched off: quit and reopen it, then choose File › Plug-in Manager ›
Photo Librarian › Enable, once. `photolib lightroom` says how far that is. The plug-in asks which
catalog takes the imports the first time some wait; Library › Plug-in Extras changes the answer.
`pending`, `added` and `refused` are what the plug-in itself calls.

    photolib settings set add-imports-to-lightroom true
    photolib lightroom install
    photolib lightroom                   # how it stands
    photolib lightroom queue latest      # hand over the last import too

USAGE: photolib lightroom <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  status (default)        How many files wait for Lightroom, what it wouldn't take, and whether its
                          plug-in is installed and asking.
  install                 Put Photo Librarian's plug-in where Lightroom Classic loads plug-ins from.
  queue                   Hand over an earlier import too: one made before add-imports-to-lightroom
                          was on.
  retry                   Offer Lightroom again what it wouldn't take.
  pending                 What Lightroom is to be given now. Its plug-in asks this every few
                          seconds.
  added                   The plug-in's word that files are in the catalog: added, or found already
                          there.
  refused                 The plug-in's word that Lightroom wouldn't take files, and why.

  See 'photolib help lightroom <subcommand>' for detailed help.
```

### `photolib lightroom status`

```
OVERVIEW: How many files wait for Lightroom, what it wouldn't take, and whether its plug-in is
installed and asking.

USAGE: photolib lightroom status [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib lightroom install`

```
OVERVIEW: Put Photo Librarian's plug-in where Lightroom Classic loads plug-ins from.

~/Library/Application Support/Adobe/Lightroom/Modules. It writes only its own folder there,
PhotoLibrarian.lrplugin, and replaces only an earlier copy of itself. Lightroom reads plug-ins when
it starts, so quit and reopen it after, and it lists a new one switched off: File › Plug-in Manager
› Photo Librarian › Enable, the first time. The plug-in then says in Lightroom that it's running. A
development build installs only into a folder given with --to, for Lightroom's Plug-in Manager to
add from there.

USAGE: photolib lightroom install [--to <folder>] [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --to <folder>           Put it in this folder instead.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib lightroom queue`

```
OVERVIEW: Hand over an earlier import too: one made before add-imports-to-lightroom was on.

Its files that Lightroom wasn't told about are put in line. One already in the catalog is found
there, not added twice.

USAGE: photolib lightroom queue <import> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <import>                The import's id or the start of it, as `photolib history` lists them, or
                          latest.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib lightroom retry`

```
OVERVIEW: Offer Lightroom again what it wouldn't take.

USAGE: photolib lightroom retry [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib lightroom pending`

```
OVERVIEW: What Lightroom is to be given now. Its plug-in asks this every few seconds.

Only files that are where their import put them: one deleted or moved since is taken out of line,
and one whose drive isn't connected waits for it. --plain prints what the plug-in reads: a first
line "#waiting", a tab, and how many wait in all, then a line a file: its id, the import that
placed it and its path, with tabs between.

USAGE: photolib lightroom pending [--limit <limit>] [--plain] [--catalog <path>] [--plug-in <install>] [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --limit <limit>         Files to hand over at most; 0 for all. (default: 25)
  --plain                 A line a file: id, import, path, with tabs between.
  --catalog <path>        The catalog asking, for `lightroom status` to show.
  --plug-in <install>     Which install the asking plug-in is, as its Config.lua has it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib lightroom added`

```
OVERVIEW: The plug-in's word that files are in the catalog: added, or found already there.

USAGE: photolib lightroom added <ids> ... [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <ids>                   The files' ids, as `lightroom pending` gives them.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib lightroom refused`

```
OVERVIEW: The plug-in's word that Lightroom wouldn't take files, and why.

They're kept with the reason and not offered again until `lightroom retry`.

USAGE: photolib lightroom refused <ids> ... [--reason <reason>] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <ids>                   The files' ids, as `lightroom pending` gives them.

OPTIONS:
  --reason <reason>       Why, in Lightroom's words. (default: Lightroom gave no reason.)
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib library`

```
OVERVIEW: Every photo in every location, each once however many drives hold a copy: find and
filter.

All Photos in the app. The import folder, its backup and every added location are gone through and
indexed: a photo on the SSD and the NAS is one item that's in both, and years that are only on the
NAS are there too. Copies are known by what's in them (size and both ends of the file), not by name
or folder. It only ever reads.

The app keeps it up to date on its own: a couple of minutes after launch and every six hours, when
a drive comes back, after an import and after a mirror copies. A folder whose date hasn't changed
isn't read again, so going through the NAS again is quick; the first time, every file there that
isn't a copy of one on the SSD is read.

With a Lightroom Classic catalog set (`photolib settings set lightroom-catalog …`), its keywords,
flags, ratings, colour labels and collections narrow it too, and its captions are found. It's read
from a copy, only while Lightroom is closed.

What's in the photos is worked out on this Mac, in the background after each scan: subjects to
narrow by, the text in them for the words to find, and which look alike. It reads the app's
thumbnails, never the photos, so a photo waits until it's been shown in the app once.

    photolib library find --camera X-T4 --year 2024 lisbon
    photolib library find --keyword japan --flag picked
    photolib library find --type DNG --limit 0 --json
    photolib library find --subject dog --subject cat --year 2024
    photolib library find --only-in "/Volumes/Photo SSD/pictures" --limit 0
    photolib library similar "/Volumes/Extreme SSD/pictures/2026/09/25/DSCF1234.RAF"
    photolib library find --facets --limit 0

USAGE: photolib library <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  status (default)        How much is in the library, its locations, and the last scan.
  find                    Photos and videos, newest first, narrowed the way the filter bar narrows
                          them.
  similar                 The photos that look most like one, nearest first.
  scan                    Look for photos added to the locations, or gone from them, now.
  analyse, analyze        Look at what's in photos that haven't been looked at yet, now.

  See 'photolib help library <subcommand>' for detailed help.
```

### `photolib library status`

```
OVERVIEW: How much is in the library, its locations, and the last scan.

USAGE: photolib library status [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib library find`

```
OVERVIEW: Photos and videos, newest first, narrowed the way the filter bar narrows them.

Values given for one option are alternatives (--camera X-T4 --camera X100S); different options
narrow each other; every word has to be in a photo's names, folders, camera or lens, its subjects
or the text in it (and Lightroom's keywords, collections and caption). --shows finds photos by what
the picture looks like, in your own words, and is the one option that changes the order: the best
match first, whatever its date. Other options narrow what it finds. It needs a model that doesn't
come with the app: `photolib model install`. --facets counts each option's values over what the
others let through: what to narrow by next. An empty value (--camera "") is a photo whose headers
name none. --only-in finds what has one home: for the import folder, what isn't in its backup, and
for the backup, what's no longer on the working drive. --duplicated-in finds what a location holds
twice, under any name. Both go by what's in the files, as the library does, which says a copy is
probably the same: look before removing anything. The Lightroom options need a catalog set, and
leave out photos Lightroom doesn't have.

USAGE: photolib library find [<options>] [<words> ...]

ARGUMENTS:
  <words>                 Words to find in names, folders, cameras, lenses, subjects and the text
                          in photos.

OPTIONS:
  --year <yyyy>           Taken that year: 2024.
  --camera <camera>       As its headers name it: X-T4, iPhone 14 Pro.
  --lens <lens>           As its headers name it: XF33mmF1.4 R LM WR.
  --type <type>           RAF, JPEG, HEIF, TIFF, DNG, MOV …
  --location <location>   A location's path: a copy in it.
  --only-in <location>    A location's path: a file of it is there and in no other location.
  --duplicated-in <location>
                          A location's path: a file of it is there more than once.
  --film <film>           A film stock, for frames of rolls with details kept: "Kodak Gold 200",
                          G200.
  --subject <subject>     What's in it: dog, "blue sky"; utility for screenshots and receipts.
                          --facets lists them.
  --shows <description>   What the photo shows, in words: "red bike in the snow". Best match first.
  --keyword <keyword>     Lightroom: a keyword, or one above it (portugal finds lisbon).
  --collection <collection>
                          Lightroom: a collection (not a smart one).
  --flag <flag>           Lightroom: picked, rejected or unflagged.
  --rating <stars>        Lightroom: stars, 1 to 5; 0 for none.
  --label <label>         Lightroom: Red, Yellow, Green, Blue, Purple; "" for none.
  --facets                Count each option's values too.
  --limit <limit>         Items to list at most; 0 lists all. (default: 100)
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib library similar`

```
OVERVIEW: The photos that look most like one, nearest first.

Compared by how they look, not by name or date. There's always a nearest, however unlike it is: the
distance says how near, 0 being the same picture. A photo that hasn't been looked at yet is looked
at now, if it has a thumbnail.

USAGE: photolib library similar <photo> [--limit <limit>] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <photo>                 A copy's path, or an id from library find --json.

OPTIONS:
  --limit <limit>         Photos to list at most. (default: 20)
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib library scan`

```
OVERVIEW: Look for photos added to the locations, or gone from them, now.

Folders whose date hasn't changed aren't read again; --everything reads every folder anyway. Files
that are as they were are never read again. A location whose drive isn't connected is skipped, and
keeps what was found there.

USAGE: photolib library scan [--everything] [--no-wait] [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --everything            Read every folder, whatever its date says.
  --no-wait               Return the job at once instead of following it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib library analyse`

```
OVERVIEW: Look at what's in photos that haven't been looked at yet, now.

The app does this on its own after each scan, unless the analyse-photos setting is off. One photo
at a time, resting between them, and waiting while something imports or copies or the Mac is hot or
in Low Power Mode. Stopping it keeps what's been done. Only photos with a thumbnail on this Mac can
be looked at. With the make-thumbnails setting on, the app makes the missing ones by itself, in the
background; `photolib library` says how far that is.

USAGE: photolib library analyse [--everything] [--no-wait] [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --everything            Have Vision look at every photo again, also those that have been.
  --no-wait               Return the job at once instead of following it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib model`

```
OVERVIEW: The model that finds photos by a description: whether it's there, and getting it.

`photolib library find --shows "red bike in the snow"` needs a model that doesn't come with the
app: Google's SigLIP 2, in Fluid Inference's Core ML version, both under the Apache 2.0 licence.
It's 784 MB from Hugging Face, and only downloaded when asked for, here or in the window. It runs
on this Mac: no photo is sent anywhere.

    photolib model                                  # is it there?
    photolib model install                          # download it
    photolib model install --from ~/Downloads/siglip2

USAGE: photolib model <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  status (default)        Whether it's ready, missing, incomplete or on its way, where it goes, and
                          where it comes from.
  install                 Download the model from Hugging Face, or copy it from a folder, and start
                          using it.

  See 'photolib help model <subcommand>' for detailed help.
```

### `photolib model status`

```
OVERVIEW: Whether it's ready, missing, incomplete or on its way, where it goes, and where it comes
from.

USAGE: photolib model status [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib model install`

```
OVERVIEW: Download the model from Hugging Face, or copy it from a folder, and start using it.

Each file is checked against the size and SHA-256 the app knows it by, and the model is put in
place only once all of it is right. Stopped halfway, it goes on from there the next time. It needs
room for about twice the model's size, since Core ML makes a form of its own. Once it's there the
app starts looking at the photos with it, without being restarted; `photolib library` says how far
that is. With the model there already, it does nothing.

--from takes a folder with the files laid out as on the model's page (`photolib model` gives its
address). That folder is only read.

USAGE: photolib model install [--from <folder>] [--no-wait] [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --from <folder>         Copy it from this folder instead of downloading it.
  --no-wait               Return the job at once instead of following it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib locations`

```
OVERVIEW: Folders to browse: the import folder, its backup, and folders added.

Read-only: browsing never creates, renames, moves or deletes anything. `photolib ls` reads them.

USAGE: photolib locations <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  list (default)          Every location, and whether its drive is there.
  add                     Add a folder to Locations.
  remove                  Take a folder off Locations. The folder itself is untouched.

  See 'photolib help locations <subcommand>' for detailed help.
```

### `photolib locations list`

```
OVERVIEW: Every location, and whether its drive is there.

USAGE: photolib locations list [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib locations add`

```
OVERVIEW: Add a folder to Locations.

USAGE: photolib locations add <path> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <path>                  The folder.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib locations remove`

```
OVERVIEW: Take a folder off Locations. The folder itself is untouched.

USAGE: photolib locations remove <path> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <path>                  The folder.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib ls`

```
OVERVIEW: The photos and videos in a folder, a RAW and its JPEG as one shot.

Skips what the app skips: hidden files, exFAT's ._ files, @eaDir, #recycle. Sidecars and other
files are counted, not listed. --recursive reads every folder beneath it too: over a network share
that's a few hundred files a second.

USAGE: photolib ls <path> [--recursive] [--limit <limit>] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <path>                  The folder.

OPTIONS:
  -r, --recursive         Every folder beneath it too.
  --limit <limit>         Shots to list at most; 0 lists all. (default: 500)
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib thumbnail`

```
OVERVIEW: Write a JPEG of a photo or video — a file, or an iCloud Photos asset — to look at.

For an agent that wants to see a picture: prints the JPEG's path. A RAW's embedded preview is used
when it's big enough, so it's quick. It never writes over a file, and never into the archive — the
import and backup folders, mirrors, locations, open cards and folders. Without --output, it's a new
file in the temporary folder.

    photolib thumbnail /Volumes/Extreme\ SSD/pictures/2026/09/25/DSCF1234.RAF
    photolib thumbnail 7C9D…/L0/001 --size 1600

USAGE: photolib thumbnail <file-or-id> [--size <size>] [--output <path>] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <file-or-id>            A photo or video's path, or an iCloud Photos asset id.

OPTIONS:
  --size <size>           The long side, in pixels. (default: 1024)
  -o, --output <path>     Where to write it. Must not exist yet.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib photos`

```
OVERVIEW: iCloud Photos: find photos, change their details, import originals, remove what's
archived.

The Photos library on this Mac; with iCloud Photos on, that's the whole iCloud library. Hidden
photos and shared albums are left out, as in the app.

An asset is named by its local identifier (7C9D…/L0/001), which `photos list` prints. Every command
takes the same filters — ids, --from/--to/--day, --media, --archive, --favorites, --name — and acts
on what they match. `edit` needs ids, dates, --name or --limit: a kind of asset alone (--media,
--favorites) would reach the whole library on every device. `import`, `find-exports`,
`check-removal` and `remove` can go by --archive alone, but not by nothing.

An export of a photo the archive has — a Lightroom export AirDropped to the phone — isn't imported:
it's linked to the photo it was made from, and its archive status is `export`. Importing finds them
as it goes; `find-exports` looks without importing.

The originals are never touched. `photos edit` changes only details — caption, keywords, rating,
favourite, date, location — which Photos syncs to every device. `photos remove` opens the app's
confirmation sheet; nothing is removed until you click Remove there.

Photo Librarian needs access to Photos: `photolib open photos` asks, once.

USAGE: photolib photos <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  status                  Access, how many photos and videos, how many are in the archive, and the
                          import running.
  list                    Assets matching the filters, newest first: id, name, date, and what the
                          archive holds.
  show                    Assets' details: caption, keywords, rating, date, place, originals, and
                          where the archive's copies are.
  edit                    Change details — caption, keywords, rating, favourite, date, location.
                          Never the photo itself.
  import                  Copy originals into the import folder, filed by the day each was taken,
                          and back them up.
  find-exports            Find which photos are exports of archived photos — Lightroom exports —
                          and link them. Copies nothing.
  check-removal           Which assets are safe to remove from iCloud Photos, and why the rest
                          aren't. Removes nothing.
  remove                  Remove archived photos from iCloud Photos — after you confirm in the
                          app's window.

  See 'photolib help photos <subcommand>' for detailed help.
```

### `photolib photos status`

```
OVERVIEW: Access, how many photos and videos, how many are in the archive, and the import running.

USAGE: photolib photos status [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib photos list`

```
OVERVIEW: Assets matching the filters, newest first: id, name, date, and what the archive holds.

Lists 100 unless --limit says otherwise; `total` counts every match. Each asset's archive status:
notImported, partial (the photo but not its Live Photo movie, say), imported (no backup),
waitingForBackup, onBothDrives, or export (an export of a photo the archive has, which it names).

    photolib photos list --day 2025-08-04
    photolib photos list --not-imported --oldest-first --limit 20 --json

USAGE: photolib photos list [<options>] [<id> ...]

ARGUMENTS:
  <id>                    Asset ids, as `photos list` prints them.

OPTIONS:
  --from <yyyy-MM-dd>     Taken on or after this day.
  --to <yyyy-MM-dd>       Taken on or before this day.
  --day <yyyy-MM-dd>      Taken on this day: --from and --to at once.
  --media <media>         photo or video.
  --archive <state>       What the archive holds: notImported, imported, onBothDrives,
                          waitingForBackup, withoutBackup or exports.
  --not-imported          Same as --archive notImported.
  --favorites             Only favourites.
  --name <pattern>        The name it was taken with: IMG_1234, IMG_1234.HEIC, IMG_12*. Reads every
                          candidate's files: narrow it with dates.
  --oldest-first          Oldest first; newest first otherwise.
  --limit <limit>         At most this many.
  --offset <offset>       Skip this many first.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib photos show`

```
OVERVIEW: Assets' details: caption, keywords, rating, date, place, originals, and where the
archive's copies are.

Without ids, the first 20 that match.

USAGE: photolib photos show [<options>] [<id> ...]

ARGUMENTS:
  <id>                    Asset ids, as `photos list` prints them.

OPTIONS:
  --from <yyyy-MM-dd>     Taken on or after this day.
  --to <yyyy-MM-dd>       Taken on or before this day.
  --day <yyyy-MM-dd>      Taken on this day: --from and --to at once.
  --media <media>         photo or video.
  --archive <state>       What the archive holds: notImported, imported, onBothDrives,
                          waitingForBackup, withoutBackup or exports.
  --not-imported          Same as --archive notImported.
  --favorites             Only favourites.
  --name <pattern>        The name it was taken with: IMG_1234, IMG_1234.HEIC, IMG_12*. Reads every
                          candidate's files: narrow it with dates.
  --oldest-first          Oldest first; newest first otherwise.
  --limit <limit>         At most this many.
  --offset <offset>       Skip this many first.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib photos edit`

```
OVERVIEW: Change details — caption, keywords, rating, favourite, date, location. Never the photo
itself.

Photos keeps details in its own database and syncs them to every device. The result has every
asset's details before and after: to put a change back, set the old values. Caption, keywords and
rating need macOS 27. An exact --date is for one asset; --shift moves several by the same amount,
keeping their spacing, like Photos' Adjust Date and Time.

    photolib photos edit 7C9D…/L0/001 --rating 4 --add-keyword Lisbon
    photolib photos edit --day 2025-08-04 --shift -1h
    photolib photos edit --day 2025-08-04 --location 38.7223,-9.1393

USAGE: photolib photos edit [<options>] [<id> ...]

ARGUMENTS:
  <id>                    Asset ids, as `photos list` prints them.

OPTIONS:
  --from <yyyy-MM-dd>     Taken on or after this day.
  --to <yyyy-MM-dd>       Taken on or before this day.
  --day <yyyy-MM-dd>      Taken on this day: --from and --to at once.
  --media <media>         photo or video.
  --archive <state>       What the archive holds: notImported, imported, onBothDrives,
                          waitingForBackup, withoutBackup or exports.
  --not-imported          Same as --archive notImported.
  --favorites             Only favourites.
  --name <pattern>        The name it was taken with: IMG_1234, IMG_1234.HEIC, IMG_12*. Reads every
                          candidate's files: narrow it with dates.
  --oldest-first          Oldest first; newest first otherwise.
  --limit <limit>         At most this many.
  --offset <offset>       Skip this many first.
  --caption <caption>     The caption; "" clears it.
  --add-keyword <keyword> Add a keyword. Repeatable.
  --remove-keyword <keyword>
                          Remove a keyword. Repeatable.
  --rating <rating>       0 (none) to 5.
  --favorite/--no-favorite
                          Favourite, or not.
  --date <date>           An exact date and time: 2025-08-04 21:14, or ISO 8601. One asset only.
  --shift <duration>      Move dates by this much: +1h, -30m, +2d3h, -3600.
  --location <lat,lon>    Set the place.
  --clear-location        Remove the place.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib photos import`

```
OVERVIEW: Copy originals into the import folder, filed by the day each was taken, and back them up.

Originals only: the photo or video, and — with copy-live-photo-movies on — a Live Photo's movie. Of
a RAW pair, only the RAW with copy-raw-only on. Downloads from iCloud what's only there. What's
imported already is skipped; what's imported without a backup is backed up once there's a backup
folder. An export of a photo the archive has — a Lightroom export — is linked to it instead of
copied.

    photolib photos import --not-imported --from 2025-08-01 --to 2025-08-31
    photolib photos import 7C9D…/L0/001 8A1B…/L0/001

USAGE: photolib photos import [<options>] [<id> ...]

ARGUMENTS:
  <id>                    Asset ids, as `photos list` prints them.

OPTIONS:
  --from <yyyy-MM-dd>     Taken on or after this day.
  --to <yyyy-MM-dd>       Taken on or before this day.
  --day <yyyy-MM-dd>      Taken on this day: --from and --to at once.
  --media <media>         photo or video.
  --archive <state>       What the archive holds: notImported, imported, onBothDrives,
                          waitingForBackup, withoutBackup or exports.
  --not-imported          Same as --archive notImported.
  --favorites             Only favourites.
  --name <pattern>        The name it was taken with: IMG_1234, IMG_1234.HEIC, IMG_12*. Reads every
                          candidate's files: narrow it with dates.
  --oldest-first          Oldest first; newest first otherwise.
  --limit <limit>         At most this many.
  --offset <offset>       Skip this many first.
  --no-wait               Return the job at once instead of following it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib photos find-exports`

```
OVERVIEW: Find which photos are exports of archived photos — Lightroom exports — and link them.
Copies nothing.

Lightroom writes the file an export was made from into the export (with metadata set to All
Metadata), and AirDrop and iCloud keep it. This reads the start of each single photo that isn't
imported, and looks for the file it names in the folder of its day under the import folder and the
backup, and in the import history. Found, the photo's archive status becomes `export`: it's left
out of --not-imported, and never imported. Reading downloads from iCloud what's only there; at most
the first megabyte is kept, in memory.

`unmatched` lists exports whose source the archive doesn't have: they import like any photo.

    photolib photos find-exports --not-imported --from 2026-08-01
    photolib photos list --archive exports

USAGE: photolib photos find-exports [<options>] [<id> ...]

ARGUMENTS:
  <id>                    Asset ids, as `photos list` prints them.

OPTIONS:
  --from <yyyy-MM-dd>     Taken on or after this day.
  --to <yyyy-MM-dd>       Taken on or before this day.
  --day <yyyy-MM-dd>      Taken on this day: --from and --to at once.
  --media <media>         photo or video.
  --archive <state>       What the archive holds: notImported, imported, onBothDrives,
                          waitingForBackup, withoutBackup or exports.
  --not-imported          Same as --archive notImported.
  --favorites             Only favourites.
  --name <pattern>        The name it was taken with: IMG_1234, IMG_1234.HEIC, IMG_12*. Reads every
                          candidate's files: narrow it with dates.
  --oldest-first          Oldest first; newest first otherwise.
  --limit <limit>         At most this many.
  --offset <offset>       Skip this many first.
  --no-wait               Return the job at once instead of following it.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib photos check-removal`

```
OVERVIEW: Which assets are safe to remove from iCloud Photos, and why the rest aren't. Removes
nothing.

Looks at both drives now. Safe means every copy made of it is verified on both drives, there at its
size, and the size Photos has for it. leftOut means safe but for a part left out on purpose — a
Live Photo's movie, a RAW pair's HEIC — which removing it would lose.

    photolib photos check-removal --archive onBothDrives --to 2025-12-31

USAGE: photolib photos check-removal [<options>] [<id> ...]

ARGUMENTS:
  <id>                    Asset ids, as `photos list` prints them.

OPTIONS:
  --from <yyyy-MM-dd>     Taken on or after this day.
  --to <yyyy-MM-dd>       Taken on or before this day.
  --day <yyyy-MM-dd>      Taken on this day: --from and --to at once.
  --media <media>         photo or video.
  --archive <state>       What the archive holds: notImported, imported, onBothDrives,
                          waitingForBackup, withoutBackup or exports.
  --not-imported          Same as --archive notImported.
  --favorites             Only favourites.
  --name <pattern>        The name it was taken with: IMG_1234, IMG_1234.HEIC, IMG_12*. Reads every
                          candidate's files: narrow it with dates.
  --oldest-first          Oldest first; newest first otherwise.
  --limit <limit>         At most this many.
  --offset <offset>       Skip this many first.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib photos remove`

```
OVERVIEW: Remove archived photos from iCloud Photos — after you confirm in the app's window.

Checks both drives, then opens Photo Librarian's removal sheet and waits. Nothing is removed unless
you click Remove there; the drives are checked once more when you do. Removed photos go to Recently
Deleted on every device for 30 days.

Exit status 0 when removed, 4 when cancelled in the window, 2 when nothing matched is safe to
remove. An agent can't confirm it: it says what it asked for, and you decide.

USAGE: photolib photos remove [<options>] [<id> ...]

ARGUMENTS:
  <id>                    Asset ids, as `photos list` prints them.

OPTIONS:
  --from <yyyy-MM-dd>     Taken on or after this day.
  --to <yyyy-MM-dd>       Taken on or before this day.
  --day <yyyy-MM-dd>      Taken on this day: --from and --to at once.
  --media <media>         photo or video.
  --archive <state>       What the archive holds: notImported, imported, onBothDrives,
                          waitingForBackup, withoutBackup or exports.
  --not-imported          Same as --archive notImported.
  --favorites             Only favourites.
  --name <pattern>        The name it was taken with: IMG_1234, IMG_1234.HEIC, IMG_12*. Reads every
                          candidate's files: narrow it with dates.
  --oldest-first          Oldest first; newest first otherwise.
  --limit <limit>         At most this many.
  --offset <offset>       Skip this many first.
  --no-wait               Return the job at once instead of waiting for you to decide.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib settings`

```
OVERVIEW: Where imports go, the backup, templates, schedules and switches.

Settings:
  import-folder                 Where imports go. Has to exist: nothing creates it.
  backup-enabled                Copy each import to the backup folder too.
  backup-folder                 Where each import's second copy goes, same layout.
  camera-template               Empty means {yyyy}/{MM}/{dd}.
  film-template                 Empty means film/{yyyy}/{roll}.
  open-on-card-insert           Open the window when a card goes in.
  stack-pairs                   A RAW and its JPEG as one tile.
  show-photos-in-subfolders     Locations show photos in every folder beneath.
  copy-live-photo-movies        iCloud Photos imports copy a Live Photo's movie.
  copy-raw-only                 iCloud Photos imports copy only a RAW pair's RAW.
  backup-schedule               hourly, every6Hours, daily or manual.
  back-up-when-drive-connects   Run the mirrors when their drive connects.
  back-up-after-import          Run the mirrors after an import.
  notify-backup-problems        Notify when a backup fails or goes stale.
  open-at-login                 Start in the menu bar at login.
  lightroom-catalog             A Lightroom Classic catalog for All Photos. "" for none.
  add-imports-to-lightroom      Put each import's new files in line for Lightroom's plug-in.
  finder-shortcut               Brings up the place to find a photo, from any app. Or off.
  locations, library-path       Read-only here.

Template tokens: {yyyy} year · {yy} short year · {MM} month · {dd} day · {camera} camera model ·
{roll} film roll.

USAGE: photolib settings <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  list (default)          Every setting, its value and what it does.
  get                     One setting's value.
  set                     Change a setting, as Settings in the app does.

  See 'photolib help settings <subcommand>' for detailed help.
```

### `photolib settings list`

```
OVERVIEW: Every setting, its value and what it does.

USAGE: photolib settings list [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib settings get`

```
OVERVIEW: One setting's value.

USAGE: photolib settings get <key> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <key>                   The setting.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib settings set`

```
OVERVIEW: Change a setting, as Settings in the app does.

Switches take true or false. A folder has to be there now. An empty value ("") unsets a folder, or
puts a template back to its default.

USAGE: photolib settings set <key> <value> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <key>                   The setting.
  <value>                 Its new value.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib jobs`

```
OVERVIEW: Long-running work started from photolib: list, follow, cancel.

An import, a mirror run, an iCloud Photos import or a removal is a job. It runs in the app, so it
carries on if photolib is stopped or times out. Jobs are numbered j1, j2, … from the app's launch,
and kept until it quits.

USAGE: photolib jobs <subcommand>

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.

SUBCOMMANDS:
  list (default)          Jobs since the app started, newest last.
  show                    A job's state, progress and result.
  cancel                  Stop a job after the file in flight. What's already copied stays,
                          verified.

  See 'photolib help jobs <subcommand>' for detailed help.
```

### `photolib jobs list`

```
OVERVIEW: Jobs since the app started, newest last.

USAGE: photolib jobs list [--json] [--quiet] [--socket <path>] [--no-launch]

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib jobs show`

```
OVERVIEW: A job's state, progress and result.

With --wait, follows it to the end first. A finished job's `result` is what the command that
started it would have printed with --json.

USAGE: photolib jobs show <job> [--wait] [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <job>                   The job: j3, or 3.

OPTIONS:
  --wait                  Wait for it to end, showing progress.
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib jobs cancel`

```
OVERVIEW: Stop a job after the file in flight. What's already copied stays, verified.

USAGE: photolib jobs cancel <job> [--json] [--quiet] [--socket <path>] [--no-launch]

ARGUMENTS:
  <job>                   The job: j3, or 3.

OPTIONS:
  --json                  Print the result as JSON on standard output, and errors as {"error":
                          {"code", "message"}}.
  -q, --quiet             No progress on standard error.
  --socket <path>         Talk to the app listening here, instead of the installed one. Also
                          PHOTOLIB_SOCKET.
  --no-launch             Leave Photo Librarian closed if it isn't running, and exit 3. For what
                          asks all day, like the Lightroom plug-in.
  --version               Show the version.
  -h, --help              Show help information.
```

### `photolib reference`

```
OVERVIEW: Print the full manual as Markdown: concepts, every command, JSON, exit codes, examples.

docs/CLI.md in the repository is this output.

USAGE: photolib reference

OPTIONS:
  --version               Show the version.
  -h, --help              Show help information.
```

## JSON results

What each command prints with `--json`. Only the main fields are listed; every type
is in `PhotoLibrarianCore/Sources/PhotoLibrarianCore/CommandTypes.swift`, with a
comment on each field.

- `status` → `{app, importFolder, backupFolder, pendingBackups, importing, backingUp,
  sources: [Source], backup, photos, jobs}`. `app.writesToPhotos` and `app.mirrorsCopy`
  are false in a development build that only pretends. A root is `{path, drive, online,
  enabled}`.
- **Source** (`sources`, inside `plan`) → `{id (its path), name, kind: card|folder,
  phase: scanning|ready|importing|finished|failed, profile: camera|film, items, files,
  bytes, notImported, conflicts, rolls?, safety?, progress?}`. `safety` is `{state:
  safeToFormat|waitingForBackup|notImported|noBackup, files, message}`.
- `plan` → `{source, importFolder, backupFolder, folders: [{folder, items, bytes,
  statuses}], items: [{id, name, status, captured, capturedFrom, day, folder, roll?,
  camera?, bytes, files: [{name, kind, size, path, primaryPath, primaryExisting,
  backupPath?, backupExisting?}]}], matched, truncated}`. `primaryExisting` is
  `absent`, `sameSize` or `different`.
- `import` → `{source, dryRun, items, files, bytes, folders, planned? (dry run),
  report?, safety?}`. A **report** is `{session, copied, alreadyThere, backedUp,
  alreadyBackedUp, backupPending, goneBeforeBackup, bytesCopied, failures: [{file, id,
  message}], cancelled, folders, exports}`. `goneBeforeBackup` counts backups that
  waited for a drive and are owed no longer: the file had been deleted or moved out of
  the import folder by then.
- `history` → `[{id, startedAt, finishedAt, source, origin, profile, importFolder,
  backupFolder, files, bytes, pendingBackups, goneBeforeBackup, rolls}]`; `history
  show` adds `folders`, `rolls` and `files: [{name, size, sha256, captured, camera,
  primaryPath, primaryVerifiedAt, backupPath, backupVerifiedAt, primaryMissingAt?}]`.
- **Roll** (inside a source) → `{id (its source folder), name, suggestedName, source,
  developed, developedInFuture?, camera?, stock?, push?, labRoll?, exposureIndex?,
  shotFrom?, shotTo?, keywords, frames, folder?}`.
- `film`, `film show`, `film set` → `{folder (under its root), paths, saved, developed,
  camera?, stock?, push?, labRoll?, exposureIndex?, shotFrom?, shotTo?, frames,
  keywords, suggestedName, updatedAt?}`; `film` gives a list. `saved: false` is a guess.
- `backups pending` → `{count, backupFolderOnline, files, truncated}`; `backups resume`
  → a report.
- `lightroom` → `{enabled, waiting, added, refused, lastAddedAt?, refusedFiles: [File],
  plugIn: {path, installed?, bundled?, upToDate}, lightroomRunning, lastAskedAt?, catalog?,
  jpegsAreSeparatePhotos?}`; exit 2 when Lightroom has refused something. `lightroom
  pending` → `{enabled, waiting, held, files: [File]}`, where a **File** is `{id, path,
  queuedAt?, addedAt?, error?}` and `held` counts files whose drive isn't connected.
  `lightroom install` → the `plugIn`.
- **Mirror** (`mirrors`, `mirrors show`) → `{id, name, source, destination, include,
  exclude, changed: keep|replaceWithNewer, pausedWhileRunning, waitWhilePresent,
  enabled, sourceOnline, destinationOnline, state: idle|queued|checking|copying,
  blockedReason, stale, lastSuccess, latestRun, lastCompare}`. `lastCompare` is
  `{checkedAt, sourceFiles, inSync, missing, changed, conflicts, bytesToCopy,
  unreadable, missingSample, conflictSample, otherSpellings?}`. `otherSpellings` gives, for a conflict
  with a different file whose name differs only in case, how that one is spelled.
- `mirrors run|check` → `{runs: [Run], dryRun, compares: {mirrorId: lastCompare}}`. A
  **Run** (also `mirrors history`) is `{mirrorId, mirrorName, startedAt, finishedAt,
  outcome: ok|checked|failed|skipped|cancelled|running, note, sourceFiles, inSync,
  missing, changed, conflicts, copied, replaced, bytesCopied, failures}`.
- `library` → `{files, contents, folders, locations: [{path, name, online, scannedAt}],
  scanning, progress?, lastScannedAt, lastScan, lightroom?: {catalog, state:
  waiting|reading|read|failed|off, message, readAt, photos, matched}, analysis?}`.
  **Analysis** (also what `library analyse` gives) is `{photos, analysed, ready, waiting,
  running, progress?, lastPass?: {analysed, failed, waiting, cancelled, gaveUp},
  search?: {model, analysed, ready, waiting, lastPass?}, thumbnails?: {enabled, running,
  paused?: busy|hot|lowPower|onBattery|inUse, missing, offline, unreadable, large,
  lastPass?: {made, unreadable, isFull, cancelled}}}`; `search` is how many can be found with
  `--shows`, absent when there's no model for it. In both,
  `waiting` photos have no thumbnail on this Mac yet; `thumbnails` says how many of those
  the app can make in the background, and how many wait for a drive (`offline`), can't be
  read, or are too large to make before they're shown.
- `library find` → `{total, matching, items: [Item], facets?: {year|camera|lens|type|
  location|copies|duplicates|film|subject: [{value, title, count}]}, scannedAt}`. An **Item** is `{id, name, taken,
  takenFrom: exif|movie|fileDate|assigned, camera, lens, focalLength, fNumber,
  exposureTime, iso, width, height, latitude, longitude, locations, files: [{type,
  paths}], lightroom?: {path, flag: picked|rejected|null, rating, label, keywords,
  collections, caption}, film?, seen?: {subjects, text?, utility}, match?}`: one photo, with every copy of each of its files, the
  import folder's first. `film` is its roll (as `film show` gives it), when the library
  has details for its folder: then `taken` is the roll's day (`assigned`) and `camera`
  the roll's. Facets with a catalog also have `keyword`, `collection`, `flag`, `rating`
  and `label`.
  A value of `copies` is the path of the one location that holds a file of the photo
  (`--only-in`), or how many locations hold all of it; one of `duplicates` is the path of a
  location that holds a file of it more than once (`--duplicated-in`).
  With `--shows`, items are best match first and each has `match`, how well it fits: compare it
  only within one result.
- `library similar` → `{item, similar: [{distance, item}]}`, nearest first; 0 is the same
  picture.
- `library scan` → `{locations, offline, folders, foldersRead, filesAdded, filesRead,
  filesRecognised, filesRemoved, unreadable, unreadableCount, cancelled}`.
- `model` → `{state: ready|missing|incomplete|downloading|copying, name, folder, source,
  bytes, partialBytes, wrongFiles?, inUse, progress?, error?}`; `model install` →
  `{alreadyThere, setAside?, model}`.
- `locations` → `[{path, name, role: importFolder|backup|added, online}]`.
- `ls` → `{path, online, subfolders, items: [{name, folder, files: [{name, path, kind:
  raw|image|video, size, modified, exports?}]}], otherFiles, foldersRead, unreadable,
  truncated}`. `exports` are the iCloud Photos assets exported from that file.
- `thumbnail` → `{path, width, height}`.
- `settings` → `[{key, value, type, choices?, description, writable}]`.
- `photos list` → `{total, assets: [Asset]}`. An **Asset** is `{id, filename, created,
  media: photo|video, subtypes, favorite, width, height, duration?, archive: {status:
  notImported|partial|imported|waitingForBackup|onBothDrives|export, kinds, backedUp,
  removedAt?, export?}}`. An **export** is `{source, captured, software, paths, foundAt,
  filename, derivedFrom?, editedAgainAs}`: the file a Lightroom export was made from,
  where the archive has it, and — for one edited again in Lightroom mobile — the export
  it was made from.
- `photos show` → `[{asset, details: {id, caption, keywords, rating, favorite, date,
  location?: {latitude, longitude}, editable}, originals: [{kind, filename, size,
  isRaw}], edited, archived: [{kind, file}]}]`.
- `photos edit` → `{dryRun, changed, notEditable, before: [details], after: [details]}`.
- `photos import` → `{matched, importable, report?}`.
- `photos find-exports` → `{matched, checked, found: [{id, filename, export}], unmatched:
  [{id, filename, source, captured}], failures, cancelled}`.
- `photos check-removal` → `{safe: [{id, name}], leftOut: [{id, name, parts}],
  skipped: [{id, name, reason, verdict}], edited}`.
- `photos remove` → `{outcome: removed|dryRun|nothingSafe, removed, review, message}`;
  cancelled in the window is exit 4 with error code `cancelled`.
- **Job** (`jobs`, `--no-wait`) → `{id, kind, title, state:
  running|finished|failed|cancelled, startedAt, finishedAt, progress?, result?,
  error?}`. A finished job's `result` is what its command prints with `--json`.
- Progress is `{stage, done, total, bytesDone?, byteCount?, current?, message?}`.
