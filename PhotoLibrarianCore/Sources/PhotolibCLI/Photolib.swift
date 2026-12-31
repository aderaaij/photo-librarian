import ArgumentParser
import Foundation
import PhotoLibrarianCore

/// `photolib`: Photo Librarian from a terminal, for people and agents.
public struct Photolib: ParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "photolib",
        abstract: "Photo Librarian from the command line: import, back up, browse, find and look after iCloud Photos.",
        discussion: """
            photolib asks the running Photo Librarian app to do things, and the app does them \
            exactly as its window would: the same verified copies, the same backups, the same \
            refusals. If the app isn't running, photolib starts it in the menu bar.

            Originals are never modified, moved, deleted or overwritten. Imports copy. Mirrors \
            copy and never delete. Removing photos from iCloud Photos opens the app's \
            confirmation sheet, and nothing is removed until you click Remove there.

            Every command takes --json, which prints its result as JSON on standard output. \
            Long commands (import, mirrors run, photos import, photos find-exports, photos remove, model install) wait and show \
            progress on standard error; --no-wait returns a job at once, which `photolib jobs` \
            follows. Exit status: 0 done, 1 failed, 2 done but needs attention, 3 the app \
            couldn't be reached, 4 cancelled.

            `photolib reference` prints the whole manual, with every command, its JSON and \
            worked examples.
            """,
        version: "1",
        subcommands: [
            Status.self, Open.self,
            Sources.self, Plan.self, Import.self, Eject.self, Close.self, Film.self,
            History.self, Backups.self, Mirrors.self, Lightroom.self,
            Library.self, Model.self, Locations.self, Ls.self, Thumbnail.self,
            Photos.self,
            Settings.self, Jobs.self, Reference.self,
        ]
    )

    public init() {}

    /// Runs the command line. Every command takes the global options, and they can come
    /// before the command too — `photolib --json status` — so they're moved after it.
    public static func main() {
        main(Array(hoistingGlobalOptions(CommandLine.arguments.dropFirst())))
    }

    static func hoistingGlobalOptions(_ arguments: some Collection<String>) -> [String] {
        var global: [String] = []
        var rest = Array(arguments)
        while let first = rest.first {
            if ["--json", "--quiet", "-q", "--no-launch"].contains(first) || first.hasPrefix("--socket=") {
                global.append(rest.removeFirst())
            } else if first == "--socket", rest.count > 1 {
                global += rest.prefix(2)
                rest.removeFirst(2)
            } else {
                break
            }
        }
        return rest.isEmpty ? global : rest + global
    }
}

struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "What's going on: drives, cards, imports, backups, iCloud Photos, jobs.",
        discussion: """
            Start here. Shows whether the import folder and its backup are connected, how many \
            backups are owed, which cards and folders are open, what the mirrors are doing, and \
            any jobs running. In JSON, `app` says whether this is a development build, and \
            whether it really writes to Photos (`writesToPhotos`) and really copies mirrors \
            (`mirrorsCopy`).
            """
    )

    @OptionGroup var options: GlobalOptions

    func run() throws {
        try options.run("status", NoParams(), as: StatusResult.self, text: Text.status)
    }
}

struct Open: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show a place in the app's window: library, photos, backup, history, settings, a folder, a file or a photo; or the panel to find a photo in: finder.",
        discussion: """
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
            """
    )

    @Argument(help: ArgumentHelp("finder, library, photos, backup, history, settings, a folder's or file's path, or an asset id.", valueName: "place"))
    var place: String?

    @Option(name: .customLong("in"), help: ArgumentHelp("With finder: where the panel looks, library or photos.", valueName: "library|photos"))
    var finderSource: String?

    @OptionGroup var options: GlobalOptions

    func validate() throws {
        guard let finderSource else { return }
        guard place == "finder" else { throw ValidationError("--in is for `photolib open finder`.") }
        guard ["library", "photos"].contains(finderSource) else { throw ValidationError("--in is library or photos.") }
    }

    func run() throws {
        let params: OpenParams = if let place, OpenParams.isAssetID(place) {
            OpenParams(place: nil, path: nil, asset: place)
        } else if let place, place.contains("/") || place.hasPrefix("~") {
            OpenParams(place: nil, path: Parse.path(place))
        } else {
            OpenParams(place: place, path: nil, finderSource: finderSource)
        }
        try options.run("open", params, as: MessageResult.self, text: \.message)
    }
}

struct Jobs: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Long-running work started from photolib: list, follow, cancel.",
        discussion: """
            An import, a mirror run, an iCloud Photos import or a removal is a job. It runs in \
            the app, so it carries on if photolib is stopped or times out. Jobs are numbered \
            j1, j2, … from the app's launch, and kept until it quits.
            """,
        subcommands: [List.self, Show.self, Cancel.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Jobs since the app started, newest last.")

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("jobs.list", NoParams(), as: [JobInfo].self, text: Text.jobs)
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "A job's state, progress and result.",
            discussion: """
                With --wait, follows it to the end first. A finished job's `result` is what the \
                command that started it would have printed with --json.
                """
        )

        @Argument(help: "The job: j3, or 3.")
        var job: String

        @Flag(help: "Wait for it to end, showing progress.")
        var wait = false

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("jobs.show", JobRef(job: job), as: JobInfo.self, wait: wait, status: { job in
                switch job.state {
                case .running, .finished: Exit.ok
                case .failed: Exit.failed
                case .cancelled: Exit.cancelled
                }
            }, text: Text.job)
        }
    }

    struct Cancel: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Stop a job after the file in flight. What's already copied stays, verified."
        )

        @Argument(help: "The job: j3, or 3.")
        var job: String

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("jobs.cancel", JobRef(job: job), as: MessageResult.self, text: \.message)
        }
    }
}

struct Reference: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print the full manual as Markdown: concepts, every command, JSON, exit codes, examples.",
        discussion: "docs/CLI.md in the repository is this output."
    )

    func run() throws {
        print(Manual.markdown())
    }
}
