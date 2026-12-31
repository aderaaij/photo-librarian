import ArgumentParser
import Foundation

/// `photolib reference`: the whole manual, as Markdown. `docs/CLI.md` is its output, so the
/// commands' own help is the one place each is described.
enum Manual {
    static func markdown() -> String {
        var out = [guide]
        out.append("## Commands\n")
        out.append("Every command also takes `--json`, `--quiet`, `--socket <path>` and `--no-launch` (see Conventions).\n")
        for (path, command) in commands(Photolib.self, path: ["photolib"]) where path.count > 1 {
            let help = Photolib.helpMessage(for: command, includeHidden: false, columns: 100)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            out.append("### `\(path.joined(separator: " "))`\n\n```\n\(help)\n```\n")
        }
        out.append(results)
        return out.joined(separator: "\n")
    }

    /// Every command beneath `command`, depth first, with its full name.
    static func commands(_ command: ParsableCommand.Type, path: [String]) -> [([String], ParsableCommand.Type)] {
        var found = [(path, command)]
        for sub in command.configuration.subcommands {
            found += commands(sub, path: path + [sub._commandName])
        }
        return found
    }

    static let guide = """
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
        photolib import ~/Downloads/Roll8264 --profile film --developed 2026-09-20 \\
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
        open -n "build/DerivedData/Build/Products/Debug/Photo Librarian.app" --args \\
          -cliSocketPath /tmp/pl/photolib.sock -primaryRootPath /tmp/pl/ssd \\
          -backupRootPath /tmp/pl/nas -libraryPath /tmp/pl/Library.sqlite -debugOpenFolder /tmp/pl/empty
        photolib --socket /tmp/pl/photolib.sock status
        ```

        A development build only changes settings, locations and mirrors it was launched with
        (`-primaryRootPath …`, `-locationPaths …`, `-mirrorsFile …`): the installed app shares
        its saved settings. It never writes to Photos without `-debugAllowPhotoEdits YES`, and
        mirrors only compare without `-mirrorsFile`; `status` says so.

        """

    static let results = """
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
        """
}