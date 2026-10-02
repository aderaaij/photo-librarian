import ArgumentParser
import Foundation
import PhotoLibrarianCore

/// Which assets of the Photos library: shared by every `photos` command.
struct PhotosQueryOptions: ParsableArguments {
    @Argument(help: ArgumentHelp("Asset ids, as `photos list` prints them.", valueName: "id"))
    var ids: [String] = []

    @Option(help: ArgumentHelp("Taken on or after this day.", valueName: "yyyy-MM-dd")) var from: String?
    @Option(help: ArgumentHelp("Taken on or before this day.", valueName: "yyyy-MM-dd")) var to: String?
    @Option(help: ArgumentHelp("Taken on this day: --from and --to at once.", valueName: "yyyy-MM-dd")) var day: String?
    @Option(help: ArgumentHelp("photo or video.", valueName: "media")) var media: String?

    @Option(help: ArgumentHelp(
        "What the archive holds: notImported, imported, onBothDrives, waitingForBackup, withoutBackup or exports.",
        valueName: "state"
    ))
    var archive: String?

    @Flag(help: "Same as --archive notImported.") var notImported = false
    @Flag(help: "Only favourites.") var favorites = false
    @Option(help: ArgumentHelp(
        "The name it was taken with: IMG_1234, IMG_1234.HEIC, IMG_12*. Reads every candidate's files: narrow it with dates.",
        valueName: "pattern"
    ))
    var name: String?
    @Flag(help: "Oldest first; newest first otherwise.") var oldestFirst = false
    @Option(help: "At most this many.") var limit: Int?
    @Option(help: "Skip this many first.") var offset: Int?

    func query() throws -> PhotosQuery {
        if day != nil, from != nil || to != nil { throw ValidationError("--day is --from and --to at once: use one or the other.") }
        if notImported, archive != nil { throw ValidationError("--not-imported is --archive notImported: use one.") }
        return PhotosQuery(
            ids: ids, from: day ?? from, to: day ?? to, media: media, archive: notImported ? "notImported" : archive,
            favorites: favorites, name: name, oldestFirst: oldestFirst, limit: limit, offset: offset
        )
    }
}

struct Photos: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "iCloud Photos: find photos, change their details, import originals, remove what's archived.",
        discussion: """
            The Photos library on this Mac; with iCloud Photos on, that's the whole iCloud \
            library. Hidden photos and shared albums are left out, as in the app.

            An asset is named by its local identifier (7C9D…/L0/001), which `photos list` \
            prints. Every command takes the same filters — ids, --from/--to/--day, --media, \
            --archive, --favorites, --name — and acts on what they match. `edit` needs ids, \
            dates, --name or --limit: a kind of asset alone (--media, --favorites) would reach \
            the whole library on every device. `import`, `find-exports`, `check-removal` and \
            `remove` can go by --archive alone, but not by nothing.

            An export of a photo the archive has — a Lightroom export AirDropped to the phone — \
            isn't imported: it's linked to the photo it was made from, and its archive status \
            is `export`. Importing finds them as it goes; `find-exports` looks without importing.

            The originals are never touched. `photos edit` changes only details — caption, \
            keywords, rating, favourite, date, location — which Photos syncs to every device. \
            `photos remove` opens the app's confirmation sheet; nothing is removed until you \
            click Remove there.

            Photo Librarian needs access to Photos: `photolib open photos` asks, once.
            """,
        subcommands: [
            PhotosStatus.self, List.self, Show.self, Edit.self, PhotosImport.self, FindExports.self, CheckRemoval.self,
            Remove.self,
        ]
    )

    struct PhotosStatus: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract: "Access, how many photos and videos, how many are in the archive, and the import running."
        )

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("photos.status", NoParams(), as: PhotosStatusResult.self, text: Text.photosStatus)
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Assets matching the filters, newest first: id, name, date, and what the archive holds.",
            discussion: """
                Lists 100 unless --limit says otherwise; `total` counts every match. Each asset's \
                archive status: notImported, partial (the photo but not its Live Photo movie, \
                say), imported (no backup), waitingForBackup, onBothDrives, or export (an export of \
                a photo the archive has, which it names).

                    photolib photos list --day 2025-08-04
                    photolib photos list --not-imported --oldest-first --limit 20 --json
                """
        )

        @OptionGroup var query: PhotosQueryOptions
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("photos.list", try query.query(), as: PhotosListResult.self, text: Text.photosList)
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Assets' details: caption, keywords, rating, date, place, originals, and where the archive's copies are.",
            discussion: "Without ids, the first 20 that match."
        )

        @OptionGroup var query: PhotosQueryOptions
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("photos.show", try query.query(), as: [PhotosAssetDetail].self, text: Text.photosDetails)
        }
    }

    struct Edit: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change details — caption, keywords, rating, favourite, date, location. Never the photo itself.",
            discussion: """
                Photos keeps details in its own database and syncs them to every device. The \
                result has every asset's details before and after: to put a change back, set \
                the old values. Caption, keywords and rating need macOS 27. An exact --date is \
                for one asset; --shift moves several by the same amount, keeping their spacing, \
                like Photos' Adjust Date and Time.

                    photolib photos edit 7C9D…/L0/001 --rating 4 --add-keyword Lisbon
                    photolib photos edit --day 2025-08-04 --shift -1h
                    photolib photos edit --day 2025-08-04 --location 38.7223,-9.1393
                """
        )

        @OptionGroup var query: PhotosQueryOptions

        @Option(help: "The caption; \"\" clears it.") var caption: String?
        @Option(help: ArgumentHelp("Add a keyword. Repeatable.", valueName: "keyword")) var addKeyword: [String] = []
        @Option(help: ArgumentHelp("Remove a keyword. Repeatable.", valueName: "keyword")) var removeKeyword: [String] = []
        @Option(help: "0 (none) to 5.") var rating: Int?
        @Flag(inversion: .prefixedNo, help: "Favourite, or not.") var favorite: Bool?
        @Option(help: ArgumentHelp("An exact date and time: 2025-08-04 21:14, or ISO 8601. One asset only.", valueName: "date"))
        var date: String?
        @Option(parsing: .unconditional, help: ArgumentHelp("Move dates by this much: +1h, -30m, +2d3h, -3600.", valueName: "duration"))
        var shift: String?
        @Option(parsing: .unconditional, help: ArgumentHelp("Set the place.", valueName: "lat,lon")) var location: String?
        @Flag(help: "Remove the place.") var clearLocation = false

        @OptionGroup var options: GlobalOptions

        func run() throws {
            let params = PhotosEditParams(
                query: try query.query(), caption: caption, addKeywords: addKeyword, removeKeywords: removeKeyword,
                rating: rating, favorite: favorite, date: try date.map(Parse.date), shift: try shift.map(Parse.duration),
                location: try location.map(Parse.coordinate), clearLocation: clearLocation
            )
            try options.run("photos.edit", params, as: PhotosEditResult.self, status: { $0.error == nil ? Exit.ok : Exit.failed },
                            text: Text.photosEdit)
        }
    }

    struct PhotosImport: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "import",
            abstract: "Copy originals into the import folder, filed by the day each was taken, and back them up.",
            discussion: """
                Originals only: the photo or video, and — with copy-live-photo-movies on — a Live \
                Photo's movie. Of a RAW pair, only the RAW with copy-raw-only on. Downloads from \
                iCloud what's only there. What's imported already is skipped; what's imported \
                without a backup is backed up once there's a backup folder. An export of a photo \
                the archive has — a Lightroom export — is linked to it instead of copied.

                    photolib photos import --not-imported --from 2025-08-01 --to 2025-08-31
                    photolib photos import 7C9D…/L0/001 8A1B…/L0/001
                """
        )

        @OptionGroup var query: PhotosQueryOptions
        @Flag(help: "Return the job at once instead of following it.") var noWait = false
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.runJob("photos.import", try query.query(), as: PhotosImportSummary.self, noWait: noWait, status: { result in
                guard let report = result.report else { return Exit.ok }
                if report.cancelled { return Exit.cancelled }
                return report.failures.isEmpty ? Exit.ok : Exit.attention
            }, text: Text.photosImport)
        }
    }

    struct FindExports: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "find-exports",
            abstract: "Find which photos are exports of archived photos — Lightroom exports — and link them. Copies nothing.",
            discussion: """
                Lightroom writes the file an export was made from into the export (with \
                metadata set to All Metadata), and AirDrop and iCloud keep it. This reads the \
                start of each single photo that isn't imported, and looks for the file it names \
                in the folder of its day under the import folder and the backup, and in the \
                import history. Found, the photo's archive status becomes `export`: it's left out \
                of --not-imported, and never imported. Reading downloads from iCloud what's only \
                there; at most the first megabyte is kept, in memory.

                `unmatched` lists exports whose source the archive doesn't have: they import \
                like any photo.

                    photolib photos find-exports --not-imported --from 2026-08-01
                    photolib photos list --archive exports
                """
        )

        @OptionGroup var query: PhotosQueryOptions
        @Flag(help: "Return the job at once instead of following it.") var noWait = false
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.runJob("photos.findExports", try query.query(), as: PhotosFindExportsResult.self, noWait: noWait, status: { result in
                if result.cancelled { return Exit.cancelled }
                return result.failures.isEmpty ? Exit.ok : Exit.attention
            }, text: Text.photosFindExports)
        }
    }

    struct CheckRemoval: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "check-removal",
            abstract: "Which assets are safe to remove from iCloud Photos, and why the rest aren't. Removes nothing.",
            discussion: """
                Looks at both drives now. Safe means every copy made of it is verified on both \
                drives, there at its size, and the size Photos has for it. leftOut means safe but \
                for a part left out on purpose — a Live Photo's movie, a RAW pair's HEIC — which \
                removing it would lose.

                    photolib photos check-removal --archive onBothDrives --to 2025-12-31
                """
        )

        @OptionGroup var query: PhotosQueryOptions
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("photos.checkRemoval", try query.query(), as: RemovalReviewInfo.self, text: Text.removalReview)
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove archived photos from iCloud Photos — after you confirm in the app's window.",
            discussion: """
                Checks both drives, then opens Photo Librarian's removal sheet and waits. Nothing \
                is removed unless you click Remove there; the drives are checked once more when \
                you do. Removed photos go to Recently Deleted on every device for 30 days.

                Exit status 0 when removed, 4 when cancelled in the window, 2 when nothing \
                matched is safe to remove. An agent can't confirm it: it says what it asked for, \
                and you decide.
                """
        )

        @OptionGroup var query: PhotosQueryOptions
        @Flag(help: "Return the job at once instead of waiting for you to decide.") var noWait = false
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.runJob("photos.remove", try query.query(), as: RemovalResult.self, noWait: noWait, status: { result in
                switch result.outcome {
                case "nothingSafe": Exit.attention
                case "cancelled": Exit.cancelled
                case "failed": Exit.failed
                default: Exit.ok
                }
            }, text: Text.removal)
        }
    }
}
