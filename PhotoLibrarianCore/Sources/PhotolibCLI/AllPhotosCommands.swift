import ArgumentParser
import Foundation
import PhotoLibrarianCore

struct Library: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "library",
        abstract: "Every photo in every location, each once however many drives hold a copy: find and filter.",
        discussion: """
            All Photos in the app. The import folder, its backup and every added location are \
            gone through and indexed: a photo on the SSD and the NAS is one item that's in both, \
            and years that are only on the NAS are there too. Copies are known by what's in \
            them (size and both ends of the file), not by name or folder. It only ever reads.

            The app keeps it up to date on its own: a couple of minutes after launch and every \
            six hours, when a drive comes back, after an import and after a mirror copies. A \
            folder whose date hasn't changed isn't read again, so going through the NAS again \
            is quick; the first time, every file there that isn't a copy of one on the SSD is read.

            With a Lightroom Classic catalog set (`photolib settings set lightroom-catalog …`), \
            its keywords, flags, ratings, colour labels and collections narrow it too, and its \
            captions are found. It's read from a copy, only while Lightroom is closed.

            What's in the photos is worked out on this Mac, in the background after each scan: \
            subjects to narrow by, the text in them for the words to find, and which look \
            alike. It reads the app's thumbnails, never the photos, so a photo waits until \
            it's been shown in the app once.

                photolib library find --camera X-T4 --year 2024 lisbon
                photolib library find --keyword japan --flag picked
                photolib library find --type DNG --limit 0 --json
                photolib library find --subject dog --subject cat --year 2024
                photolib library find --only-in "/Volumes/Photo SSD/pictures" --limit 0
                photolib library similar "/Volumes/Extreme SSD/pictures/2026/09/25/DSCF1234.RAF"
                photolib library find --facets --limit 0
            """,
        subcommands: [Status.self, Find.self, Similar.self, Scan.self, Analyse.self],
        defaultSubcommand: Status.self
    )

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "How much is in the library, its locations, and the last scan."
        )

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("library.status", NoParams(), as: LibraryStatusResult.self, text: Text.libraryStatus)
        }
    }

    struct Find: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Photos and videos, newest first, narrowed the way the filter bar narrows them.",
            discussion: """
                Values given for one option are alternatives (--camera X-T4 --camera X100S); \
                different options narrow each other; every word has to be in a photo's names, \
                folders, camera or lens, its subjects or the text in it (and Lightroom's \
                keywords, collections and caption). \
                --shows finds photos by what the picture looks like, in your own words, and is the \
                one option that changes the order: the best match first, whatever its date. Other \
                options narrow what it finds. It needs a model that doesn't come with the app: `photolib model install`. \
                --facets counts each option's values over what the others let through: what to \
                narrow by next. An empty value (--camera "") is a photo whose headers name none. \
                --only-in finds what has one home: for the import folder, what isn't in its backup, \
                and for the backup, what's no longer on the working drive. --duplicated-in finds \
                what a location holds twice, under any name. Both go by what's in the files, as the \
                library does, which says a copy is probably the same: look before removing anything. \
                The Lightroom options need a catalog set, and leave out photos Lightroom doesn't have.
                """
        )

        @Argument(help: "Words to find in names, folders, cameras, lenses, subjects and the text in photos.")
        var words: [String] = []

        @Option(name: .customLong("year"), help: ArgumentHelp("Taken that year: 2024.", valueName: "yyyy"))
        var years: [String] = []

        @Option(name: .customLong("camera"), help: "As its headers name it: X-T4, iPhone 14 Pro.")
        var cameras: [String] = []

        @Option(name: .customLong("lens"), help: "As its headers name it: XF33mmF1.4 R LM WR.")
        var lenses: [String] = []

        @Option(name: .customLong("type"), help: "RAF, JPEG, HEIF, TIFF, DNG, MOV …")
        var types: [String] = []

        @Option(name: .customLong("location"), help: "A location's path: a copy in it.")
        var locations: [String] = []

        @Option(name: .customLong("only-in"), help: ArgumentHelp("A location's path: a file of it is there and in no other location.", valueName: "location"))
        var onlyIn: [String] = []

        @Option(name: .customLong("duplicated-in"), help: ArgumentHelp("A location's path: a file of it is there more than once.", valueName: "location"))
        var duplicatedIn: [String] = []

        @Option(name: .customLong("film"), help: "A film stock, for frames of rolls with details kept: \"Kodak Gold 200\", G200.")
        var films: [String] = []

        @Option(name: .customLong("subject"), help: "What's in it: dog, \"blue sky\"; utility for screenshots and receipts. --facets lists them.")
        var subjects: [String] = []

        @Option(help: ArgumentHelp("What the photo shows, in words: \"red bike in the snow\". Best match first.", valueName: "description"))
        var shows: String?

        @Option(name: .customLong("keyword"), help: "Lightroom: a keyword, or one above it (portugal finds lisbon).")
        var keywords: [String] = []

        @Option(name: .customLong("collection"), help: "Lightroom: a collection (not a smart one).")
        var collections: [String] = []

        @Option(name: .customLong("flag"), help: "Lightroom: picked, rejected or unflagged.")
        var flags: [String] = []

        @Option(name: .customLong("rating"), help: ArgumentHelp("Lightroom: stars, 1 to 5; 0 for none.", valueName: "stars"))
        var ratings: [Int] = []

        @Option(name: .customLong("label"), help: "Lightroom: Red, Yellow, Green, Blue, Purple; \"\" for none.")
        var labels: [String] = []

        @Flag(help: "Count each option's values too.")
        var facets = false

        @Option(help: "Items to list at most; 0 lists all.")
        var limit: Int = 100

        @OptionGroup var options: GlobalOptions

        func run() throws {
            let params = LibraryFindParams(
                years: years, cameras: cameras, lenses: lenses, types: types,
                locations: locations.map(Parse.path), keywords: keywords, collections: collections,
                flags: flags, ratings: ratings, labels: labels, text: words.joined(separator: " "),
                limit: limit, facets: facets, films: films,
                subjects: subjects, shows: shows,
                onlyIn: onlyIn.map(Parse.path), duplicatedIn: duplicatedIn.map(Parse.path)
            )
            try options.run("library.find", params, as: LibraryFindResult.self, text: Text.libraryFind)
        }
    }

    struct Similar: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "The photos that look most like one, nearest first.",
            discussion: """
                Compared by how they look, not by name or date. There's always a nearest, however \
                unlike it is: the distance says how near, 0 being the same picture. A photo that \
                hasn't been looked at yet is looked at now, if it has a thumbnail.
                """
        )

        @Argument(help: "A copy's path, or an id from library find --json.")
        var photo: String

        @Option(help: "Photos to list at most.")
        var limit: Int = 20

        @OptionGroup var options: GlobalOptions

        func run() throws {
            // An id is a fingerprint: hex, with no slash and no extension.
            let isID = photo.count == 64 && photo.allSatisfy(\.isHexDigit)
            let params = LibrarySimilarParams(photo: isID ? photo : Parse.path(photo), limit: limit)
            try options.run("library.similar", params, as: LibrarySimilarResult.self, text: Text.librarySimilar)
        }
    }

    struct Analyse: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Look at what's in photos that haven't been looked at yet, now.",
            discussion: """
                The app does this on its own after each scan, unless the analyse-photos setting \
                is off. One photo at a time, resting between them, and waiting while something \
                imports or copies or the Mac is hot or in Low Power Mode. Stopping it keeps \
                what's been done. Only photos with a thumbnail on this Mac can be looked at. With the \
                make-thumbnails setting on, the app makes the missing ones by itself, in the \
                background; `photolib library` says how far that is.
                """,
            aliases: ["analyze"]
        )

        @Flag(help: "Have Vision look at every photo again, also those that have been.")
        var everything = false

        @Flag(help: "Return the job at once instead of following it.")
        var noWait = false

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.runJob(
                "library.analyse", LibraryAnalyseParams(everything: everything), as: LibraryAnalysisInfo.self,
                noWait: noWait, status: { ($0.lastPass?.failed ?? 0) + ($0.search?.lastPass?.failed ?? 0) > 0 ? Exit.attention : Exit.ok }, text: Text.libraryAnalysis
            )
        }
    }

    struct Scan: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Look for photos added to the locations, or gone from them, now.",
            discussion: """
                Folders whose date hasn't changed aren't read again; --everything reads every \
                folder anyway. Files that are as they were are never read again. A location \
                whose drive isn't connected is skipped, and keeps what was found there.
                """
        )

        @Flag(help: "Read every folder, whatever its date says.")
        var everything = false

        @Flag(help: "Return the job at once instead of following it.")
        var noWait = false

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.runJob(
                "library.scan", LibraryScanParams(everything: everything), as: LibraryScanResult.self,
                noWait: noWait, status: { $0.unreadableCount > 0 ? Exit.attention : Exit.ok }, text: Text.libraryScan
            )
        }
    }
}

extension Text {
    static func libraryStatus(_ status: LibraryStatusResult) -> String {
        var lines = [
            "\(Format.count(status.contents, "photo or video", "photos and videos")) in \(Format.count(status.files, "file")), "
                + "\(Format.count(status.folders, "folder")) (each copy is a file; a RAW and its JPEG are two)",
        ]
        if !status.locations.isEmpty {
            lines.append(Format.table(status.locations.map { location in
                [location.name, location.online ? "online" : "offline", "scanned \(Format.ago(location.scannedAt))", location.path]
            }, indent: "  "))
        }
        if let lightroom = status.lightroom {
            var line = "Lightroom: \((lightroom.catalog as NSString).lastPathComponent), \(lightroom.state)"
            if let photos = lightroom.photos {
                line += "; \(Format.count(photos, "photo")) read \(Format.ago(lightroom.readAt))"
                if let matched = lightroom.matched { line += ", \(matched) of them in the library" }
            }
            if let message = lightroom.message { line += ". \(message)" }
            lines.append(line)
        }
        if let analysis = status.analysis { lines.append(libraryAnalysis(analysis)) }
        if status.scanning {
            lines.append("Scanning now" + (status.progress?.message.map { ": \($0)" } ?? ""))
        } else if let scan = status.lastScan {
            lines.append("Last scan \(Format.ago(status.lastScannedAt)): \(libraryScanLine(scan))")
        }
        return lines.joined(separator: "\n")
    }

    static func libraryAnalysis(_ info: LibraryAnalysisInfo) -> String {
        var line = "Looked at what's in \(info.analysed) of \(Format.count(info.photos, "photo"))"
        if info.ready > 0 { line += ", \(info.ready) to go" }
        if info.waiting > 0 { line += "; \(info.waiting) wait for a thumbnail" }
        if let failed = info.lastPass?.failed, failed > 0 { line += "; \(failed) couldn't be looked at last time" }
        if let search = info.search {
            line += ". \(search.analysed) can be found by a description"
            if search.ready > 0 { line += ", \(search.ready) to go" }
            if let failed = search.lastPass?.failed, failed > 0 { line += "; \(failed) failed last time" }
        }
        if info.running { line += ". At it now" + (info.progress?.message.map { ": \($0)" } ?? "") }
        if let thumbnails = info.thumbnails, let line2 = libraryThumbnails(thumbnails) { line += "\n" + line2 }
        return line
    }

    /// Nil when every photo that has to be looked at has one.
    static func libraryThumbnails(_ info: LibraryThumbnailsInfo) -> String? {
        var parts: [String] = []
        if info.missing > 0 {
            parts.append("\(info.missing) to make" + (info.enabled ? "" : " when they're shown: the make-thumbnails or analyse-photos setting is off"))
        }
        if info.offline > 0 { parts.append("\(info.offline) wait for a drive that isn't connected") }
        if info.large > 0 { parts.append("\(info.large) too large to make before they're shown") }
        if info.unreadable > 0 { parts.append("\(info.unreadable) can't be read") }
        if info.lastPass?.isFull == true { parts.append("stopped, because the thumbnail cache is as full as it may get") }
        return parts.isEmpty ? nil : "Thumbnails: " + parts.joined(separator: "; ")
    }

    static func librarySimilar(_ result: LibrarySimilarResult) -> String {
        guard !result.similar.isEmpty else { return "Nothing to compare \(result.item.name) with yet." }
        return Format.table(result.similar.map { similar in
            [
                String(format: "%.3f", similar.distance), String(similar.item.taken.prefix(16)), similar.item.name,
                similar.item.files.first?.paths.first ?? "",
            ]
        })
    }

    static func libraryScan(_ scan: LibraryScanResult) -> String {
        var lines = [libraryScanLine(scan)]
        if !scan.offline.isEmpty { lines.append("Not connected, kept as found before: \(scan.offline.joined(separator: ", "))") }
        if scan.unreadableCount > 0 {
            lines.append("Couldn't read \(Format.count(scan.unreadableCount, "file or folder", "files or folders")); tried again next time:")
            lines.append(contentsOf: scan.unreadable.map { "  \($0)" })
        }
        return lines.joined(separator: "\n")
    }

    private static func libraryScanLine(_ scan: LibraryScanResult) -> String {
        var line = "\(Format.count(scan.folders, "folder")) looked through, \(scan.foldersRead) changed; "
        line += "\(Format.count(scan.filesAdded, "file")) new or changed (\(scan.filesRecognised) known as copies, \(scan.filesRead) read)"
        if scan.filesRemoved > 0 { line += ", \(scan.filesRemoved) gone" }
        if scan.cancelled { line += "; stopped" }
        return line
    }

    static func libraryFind(_ result: LibraryFindResult) -> String {
        var lines: [String] = []
        for item in result.items {
            var head = item.match.map { String(format: "%.3f  ", $0) } ?? ""
            head += "\(item.taken.prefix(16))  \(item.name)  \(item.files.map(\.type).joined(separator: "+"))"
            let gear = [item.camera, item.lens].compactMap { $0 }
            if !gear.isEmpty { head += "  \(gear.joined(separator: " · "))" }
            if let lightroom = item.lightroom {
                var marks = [lightroom.flag?.capitalized, lightroom.rating.map { String(repeating: "★", count: $0) }, lightroom.label]
                    .compactMap { $0 }
                marks += lightroom.keywords.prefix(6)
                if !marks.isEmpty { head += "  [\(marks.joined(separator: ", "))]" }
            }
            if let subjects = item.seen?.subjects, !subjects.isEmpty { head += "  (\(subjects.prefix(4).joined(separator: ", ")))" }
            lines.append(head)
            guard let first = item.files.first?.paths.first else { continue }
            let copies = item.files.reduce(0) { $0 + $1.paths.count } - item.files.count
            lines.append("  \(first)" + (copies > 0 ? "  (+\(Format.count(copies, "copy", "copies")))" : ""))
        }
        if let facets = result.facets {
            if !lines.isEmpty { lines.append("") }
            for facet in LibraryFacet.allCases {
                guard let values = facets[facet.rawValue], !values.isEmpty else { continue }
                let shown = values.prefix(20).map { "\($0.title) (\($0.count))" }.joined(separator: ", ")
                lines.append("\(facet.title): \(shown)\(values.count > 20 ? ", …" : "")")
            }
        }
        var summary = result.matching == result.total
            ? Format.count(result.total, "item")
            : "\(result.matching) of \(Format.count(result.total, "item"))"
        if result.items.count < result.matching {
            let order = result.items.first?.match == nil ? "newest" : "best"
            summary += ", the \(order) \(result.items.count) shown — more beyond --limit"
        }
        if result.scannedAt == nil { summary += ". Not scanned since the app started: `photolib library scan`" }
        lines.append(summary)
        return lines.joined(separator: "\n")
    }
}