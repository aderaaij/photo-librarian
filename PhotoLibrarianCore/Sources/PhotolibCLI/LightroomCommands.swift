import ArgumentParser
import Foundation
import PhotoLibrarianCore

struct Lightroom: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Hand imports to Lightroom Classic: what's waiting for its plug-in, and the plug-in itself.",
        discussion: """
            Photo Librarian never writes a Lightroom catalog. With add-imports-to-lightroom on, \
            the new files of each import are put in line, and Photo Librarian's plug-in in \
            Lightroom Classic adds them to the catalog where they are, as Synchronize Folder \
            would, while Lightroom is open. Only what an import placed is added, never whatever \
            else is in a folder. While Lightroom is closed they wait.

            `install` puts the plug-in where Lightroom loads plug-ins from. Lightroom reads \
            plug-ins when it starts, and lists a new one switched off: quit and reopen it, \
            then choose File › Plug-in Manager › Photo Librarian › Enable, once. `photolib \
            lightroom` says how far that is. The plug-in asks which catalog takes the imports \
            the first time some wait; Library › Plug-in Extras changes the answer. `pending`, \
            `added` and `refused` are what the plug-in itself calls.

                photolib settings set add-imports-to-lightroom true
                photolib lightroom install
                photolib lightroom                   # how it stands
                photolib lightroom queue latest      # hand over the last import too
            """,
        subcommands: [Status.self, Install.self, Queue.self, Retry.self, Pending.self, Added.self, Refused.self],
        defaultSubcommand: Status.self
    )

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "How many files wait for Lightroom, what it wouldn't take, and whether its plug-in is installed and asking."
        )

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("lightroom.status", NoParams(), as: LightroomStatusResult.self, status: { status in
                status.refused > 0 ? Exit.attention : Exit.ok
            }, text: Text.lightroomStatus)
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Put Photo Librarian's plug-in where Lightroom Classic loads plug-ins from.",
            discussion: """
                ~/Library/Application Support/Adobe/Lightroom/Modules. It writes only its own \
                folder there, PhotoLibrarian.lrplugin, and replaces only an earlier copy of \
                itself. Lightroom reads plug-ins when it starts, so quit and reopen it after, \
                and it lists a new one switched off: File › Plug-in Manager › Photo Librarian › \
                Enable, the first time. The plug-in then says in Lightroom that it's running. \
                A development build installs only into a folder given with --to, for \
                Lightroom's Plug-in Manager to add from there.
                """
        )

        @Option(help: ArgumentHelp("Put it in this folder instead.", valueName: "folder"))
        var to: String?

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("lightroom.install", LightroomInstallParams(to: to.map(Parse.path)), as: LightroomPlugInInfo.self) { plugIn in
                Text.lightroomInstalled(plugIn)
            }
        }
    }

    struct Queue: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Hand over an earlier import too: one made before add-imports-to-lightroom was on.",
            discussion: "Its files that Lightroom wasn't told about are put in line. One already in the catalog is found there, not added twice."
        )

        @Argument(help: ArgumentHelp("The import's id or the start of it, as `photolib history` lists them, or latest.", valueName: "import"))
        var session: String

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("lightroom.queue", SessionParams(session: session, limit: nil), as: MessageResult.self, text: \.message)
        }
    }

    struct Retry: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Offer Lightroom again what it wouldn't take."
        )

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("lightroom.retry", NoParams(), as: MessageResult.self, text: \.message)
        }
    }

    struct Pending: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "What Lightroom is to be given now. Its plug-in asks this every few seconds.",
            discussion: """
                Only files that are where their import put them: one deleted or moved since is \
                taken out of line, and one whose drive isn't connected waits for it. --plain \
                prints what the plug-in reads: a first line "#waiting", a tab, and how many wait \
                in all, then a line a file: its id, the import that placed it and its path, \
                with tabs between.
                """
        )

        @Option(help: "Files to hand over at most; 0 for all.")
        var limit: Int = 25

        @Flag(help: "A line a file: id, import, path, with tabs between.")
        var plain = false

        @Option(help: ArgumentHelp("The catalog asking, for `lightroom status` to show.", valueName: "path"))
        var catalog: String?

        @Option(name: .customLong("plug-in"), help: ArgumentHelp("Which install the asking plug-in is, as its Config.lua has it.", valueName: "install"))
        var plugIn: String?

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run(
                "lightroom.pending", LightroomPendingParams(limit: limit, catalog: catalog, plugIn: plugIn), as: LightroomPendingResult.self,
                text: plain ? Text.lightroomPlain : Text.lightroomPending
            )
        }
    }

    struct Added: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "The plug-in's word that files are in the catalog: added, or found already there."
        )

        @Argument(help: "The files' ids, as `lightroom pending` gives them.")
        var ids: [Int64]

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("lightroom.added", LightroomReportParams(ids: ids), as: MessageResult.self, text: \.message)
        }
    }

    struct Refused: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "The plug-in's word that Lightroom wouldn't take files, and why.",
            discussion: "They're kept with the reason and not offered again until `lightroom retry`."
        )

        @Argument(help: "The files' ids, as `lightroom pending` gives them.")
        var ids: [Int64]

        @Option(help: "Why, in Lightroom's words.")
        var reason: String = "Lightroom gave no reason."

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("lightroom.refused", LightroomReportParams(ids: ids, reason: reason), as: MessageResult.self, text: \.message)
        }
    }
}

extension Text {
    static func lightroomStatus(_ status: LightroomStatusResult) -> String {
        var lines: [[String]] = []
        lines.append(["Add imports", status.enabled ? "on" : "off (`photolib settings set add-imports-to-lightroom true` turns it on)"])
        lines.append(["Waiting", status.waiting == 0 ? "none" : Format.count(status.waiting, "file")])
        var added = status.added == 0 ? "none yet" : Format.count(status.added, "file")
        if let last = status.lastAddedAt { added += ", the last \(ago(last))" }
        lines.append(["Added", added])
        if status.refused > 0 {
            lines.append(["Refused", "\(Format.count(status.refused, "file")) (`photolib lightroom retry` offers them again)"])
        }
        let place = (status.plugIn.path as NSString).abbreviatingWithTildeInPath
        let plugIn: String = switch (status.plugIn.installed, status.plugIn.bundled) {
        case (nil, _): "not installed (`photolib lightroom install` puts it in \(place))"
        case (let installed?, let bundled?) where installed != bundled:
            "\(installed) installed, and this app has \(bundled) (`photolib lightroom install` updates it)"
        case (let installed?, _): "\(installed), in \(place)"
        }
        lines.append(["Plug-in", plugIn])
        var lightroom = status.lightroomRunning ? "running" : "not running"
        if let asked = status.lastAskedAt {
            lightroom += "; its plug-in last asked \(ago(asked))"
            if let catalog = status.catalog { lightroom += ", for \(((catalog as NSString).lastPathComponent as NSString).deletingPathExtension)" }
        } else if status.lightroomRunning {
            lightroom += ", but its plug-in hasn't asked since Photo Librarian started"
        }
        lines.append(["Lightroom", lightroom])
        var out = [Format.table(lines)]
        // What's left to do in Lightroom before the installed plug-in is the one asking.
        if status.connection?.needsAction == true, let note = status.plugIn.note { out.append(note) }
        if status.jpegsAreSeparatePhotos == false {
            out.append("""
                Lightroom's “Treat JPEG files next to raw files as separate photos” is off (its Settings › General): \
                a JPEG beside a RAW may not become a photo of its own.
                """)
        }
        if !status.refusedFiles.isEmpty {
            out.append("Lightroom wouldn't take:")
            out.append(Format.table(status.refusedFiles.map { [($0.path as NSString).lastPathComponent, $0.error ?? ""] }, indent: "  "))
        }
        return out.joined(separator: "\n")
    }

    /// An install says what Lightroom itself won't: what's left to do there.
    static func lightroomInstalled(_ plugIn: LightroomPlugInInfo) -> String {
        var out = "Installed version \(plugIn.installed ?? "?") at \(plugIn.path)."
        if let note = plugIn.note { out += "\n\(note)" }
        return out
    }

    /// "just now" for what a relative date would call "now" or "in 0 seconds".
    private static func ago(_ date: Date) -> String {
        Date.now.timeIntervalSince(date) < 60 ? "just now" : Format.ago(date)
    }

    static func lightroomPending(_ result: LightroomPendingResult) -> String {
        guard result.enabled else { return "Imports aren't handed to Lightroom: add-imports-to-lightroom is off." }
        guard result.waiting > 0 else { return "Nothing waits for Lightroom." }
        var out = ["\(Format.count(result.waiting, "file")) for Lightroom to add."]
        if result.held > 0 { out.append("\(Format.count(result.held, "file")) on a drive that isn't connected: they wait for it.") }
        out.append(Format.table(result.files.map { [String($0.id), $0.path] }, indent: "  "))
        let more = result.waiting - result.held - result.files.count
        if more > 0 { out.append("  …and \(more) more: --limit 0 lists all") }
        return out.joined(separator: "\n")
    }

    /// What the plug-in reads: nothing it would have to guess at. A line a file: its id, the
    /// import that placed it, its path, with tabs between. A path with a tab or a line break in
    /// it can't be told this way, and is left out.
    static func lightroomPlain(_ result: LightroomPendingResult) -> String {
        var out = ["#waiting\t\(result.waiting)"]
        for file in result.files where !file.path.contains(where: { $0 == "\t" || $0.isNewline }) {
            let session = (file.session ?? "").filter { $0 != "\t" && !$0.isNewline }
            out.append("\(file.id)\t\(session)\t\(file.path)")
        }
        return out.joined(separator: "\n")
    }
}
