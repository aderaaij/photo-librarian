import ArgumentParser
import Foundation
import PhotoLibrarianCore

struct Mirrors: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "The archive's backup: folders kept copied into others, one way, never deleting.",
        discussion: """
            A mirror copies what's missing at the destination and verifies every copy. It never \
            deletes, and never replaces a file at the destination — unless it's set to \
            replace-with-newer, which is for a Lightroom catalog, never for photos. Mirrors run \
            one at a time, on the schedule, when a drive connects, after an import, or when asked; \
            never while something's importing. A mirror with no successful run in 48 hours is \
            stale.

            A MIRROR is named by its name, its id, or the start of its id (4 characters at least).
            """,
        subcommands: [
            List.self, Show.self, Run.self, Check.self, Cancel.self, RunHistory.self,
            Add.self, Edit.self, Enable.self, Disable.self, Remove.self,
        ],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Every mirror: where from and to, and how it stands.")

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("mirrors.list", NoParams(), as: [MirrorInfo].self, text: Text.mirrors)
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "One mirror: its settings, its latest run, and its latest compare since the app started."
        )

        @Argument(help: "The mirror.") var mirror: String
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("mirrors.show", MirrorRef(mirror: mirror), as: MirrorInfo.self, text: Text.mirror)
        }
    }

    struct Run: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Compare and copy: one mirror (even one switched off), or every enabled one.",
            discussion: """
                Waits its turn behind a running mirror or an import. A mirror that waits for an \
                app (Lightroom Classic for its catalog) is skipped while it's open. Exit status \
                2 if a run failed, was skipped, or found conflicts.
                """
        )

        @Argument(help: "The mirror; every enabled one if left out.") var mirror: String?
        @Flag(help: "Return the job at once instead of following it.") var noWait = false
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.runJob("mirrors.run", MirrorsParams(mirror: mirror), as: MirrorRunsResult.self, noWait: noWait,
                               status: Mirrors.status, text: Text.mirrorRuns)
        }
    }

    struct Check: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Compare only, copying nothing: what's missing at the destination, and what differs.",
            discussion: "The health check: what's only on one drive."
        )

        @Argument(help: "The mirror; every enabled one if left out.") var mirror: String?
        @Flag(help: "Return the job at once instead of following it.") var noWait = false
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.runJob("mirrors.check", MirrorsParams(mirror: mirror), as: MirrorRunsResult.self, noWait: noWait,
                               status: Mirrors.status, text: Text.mirrorRuns)
        }
    }

    static func status(_ result: MirrorRunsResult) -> Int32 {
        if result.runs.contains(where: { $0.outcome == .cancelled }) { return Exit.cancelled }
        let trouble = result.runs.contains { $0.outcome == .failed || $0.outcome == .skipped || $0.conflicts > 0 }
        return trouble ? Exit.attention : Exit.ok
    }

    struct Cancel: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Stop a mirror, or the whole backup, after the file in flight. What's copied stays."
        )

        @Argument(help: "The mirror; everything running or waiting if left out.") var mirror: String?
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("mirrors.cancel", MirrorsParams(mirror: mirror), as: MessageResult.self, text: \.message)
        }
    }

    struct RunHistory: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "history", abstract: "Past runs and compares, newest first.")

        @Argument(help: "The mirror; every one if left out.") var mirror: String?
        @Option(help: "How many; 0 lists all.") var limit: Int = 20
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("mirrors.history", MirrorsParams(mirror: mirror, limit: limit), as: [MirrorRun].self, text: Text.runs)
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add a mirror, from a preset or from scratch, or the app's suggestions.",
            discussion: """
                Both folders have to exist; nothing creates them. Presets:
                  photos              Every photo, never replaced.
                  year-folders        Only the source's 20* folders, like ~/Pictures/2026.
                  lightroom-catalog   A Lightroom catalog folder: replaced with newer, previews
                                      left out, paused while Lightroom Classic runs.

                    photolib mirrors add --suggested
                    photolib mirrors add --preset lightroom-catalog --source "/Volumes/Extreme SSD/Lightroom" \\
                        --destination /Volumes/photography/lightroom_catalogue
                """
        )

        @Flag(help: "Add the app's suggestions: the import folder into its backup, and ~/Pictures' year folders.")
        var suggested = false

        @Option(help: ArgumentHelp("photos, year-folders or lightroom-catalog.", valueName: "preset"))
        var preset: String?

        @OptionGroup var spec: MirrorSpecOptions
        @Flag(help: "Add it switched off: it runs only when asked.") var disabled = false
        @OptionGroup var options: GlobalOptions

        func run() throws {
            var spec = try spec.spec()
            spec.preset = try preset.map(Mirrors.preset)
            if disabled { spec.enabled = false }
            try options.run("mirrors.add", MirrorAddParams(spec: spec, suggested: suggested), as: [MirrorInfo].self, text: Text.mirrors)
        }
    }

    struct Edit: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Change a mirror. Only what's given changes.")

        @Argument(help: "The mirror.") var mirror: String
        @OptionGroup var spec: MirrorSpecOptions
        @OptionGroup var options: GlobalOptions

        func run() throws {
            let spec = try spec.spec()
            try options.run("mirrors.edit", MirrorEditParams(mirror: mirror, spec: spec), as: MirrorInfo.self, text: Text.mirror)
        }
    }

    struct Enable: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Switch a mirror on: it runs on the schedule again.")

        @Argument(help: "The mirror.") var mirror: String
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("mirrors.edit", MirrorEditParams(mirror: mirror, spec: MirrorSpec(enabled: true)), as: MirrorInfo.self, text: Text.mirror)
        }
    }

    struct Disable: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Switch a mirror off: it runs only when asked.")

        @Argument(help: "The mirror.") var mirror: String
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("mirrors.edit", MirrorEditParams(mirror: mirror, spec: MirrorSpec(enabled: false)), as: MirrorInfo.self, text: Text.mirror)
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Take a mirror off the list. Nothing on either drive changes.")

        @Argument(help: "The mirror.") var mirror: String
        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("mirrors.remove", MirrorRef(mirror: mirror), as: MessageResult.self, text: \.message)
        }
    }

    static func preset(_ name: String) throws -> String {
        switch name {
        case "photos": "photos"
        case "year-folders", "yearFolders": "yearFolders"
        case "lightroom-catalog", "lightroomCatalog": "lightroomCatalog"
        default: throw ValidationError("The presets are photos, year-folders and lightroom-catalog.")
        }
    }
}

/// A mirror's fields, for `add` and `edit`.
struct MirrorSpecOptions: ParsableArguments {
    @Option(help: "Its name.") var name: String?
    @Option(help: ArgumentHelp("The folder copied from.", valueName: "path")) var source: String?
    @Option(help: ArgumentHelp("The folder copied into.", valueName: "path")) var destination: String?

    @Option(help: ArgumentHelp("Copy only the source's own entries matching this, like 20*. Repeatable; replaces the list.", valueName: "pattern"))
    var include: [String] = []
    @Flag(help: "Copy all of the source's entries.") var clearInclude = false

    @Option(help: ArgumentHelp("Leave out names matching this at any depth. Repeatable; replaces the list.", valueName: "pattern"))
    var exclude: [String] = []
    @Option(help: ArgumentHelp("Add a pattern to leave out. Repeatable.", valueName: "pattern")) var addExclude: [String] = []
    @Option(help: ArgumentHelp("Stop leaving out a pattern. Repeatable.", valueName: "pattern")) var removeExclude: [String] = []

    @Option(help: ArgumentHelp("keep (never replace; photos) or replace-with-newer (a Lightroom catalog).", valueName: "rule"))
    var changed: String?

    @Option(help: ArgumentHelp("Don't run while this app runs, by bundle id. Repeatable; replaces the list.", valueName: "bundle-id"))
    var pauseWhileRunning: [String] = []
    @Flag(help: "Don't wait for any app.") var clearPauseWhileRunning = false

    @Option(help: ArgumentHelp("Wait while a non-empty file like this is in the source folder. Repeatable; replaces the list.", valueName: "pattern"))
    var waitWhilePresent: [String] = []
    @Flag(help: "Don't wait for any file.") var clearWaitWhilePresent = false

    func spec() throws -> MirrorSpec {
        var spec = MirrorSpec(name: name, source: source.map(Parse.path), destination: destination.map(Parse.path))
        if clearInclude { spec.include = [] } else if !include.isEmpty { spec.include = include }
        if !exclude.isEmpty { spec.exclude = exclude }
        if !addExclude.isEmpty { spec.addExclude = addExclude }
        if !removeExclude.isEmpty { spec.removeExclude = removeExclude }
        if let changed {
            switch changed {
            case "keep": spec.changed = "keep"
            case "replace-with-newer", "replaceWithNewer": spec.changed = "replaceWithNewer"
            default: throw ValidationError("--changed is keep or replace-with-newer.")
            }
        }
        if clearPauseWhileRunning { spec.pausedWhileRunning = [] } else if !pauseWhileRunning.isEmpty { spec.pausedWhileRunning = pauseWhileRunning }
        if clearWaitWhilePresent { spec.waitWhilePresent = [] } else if !waitWhilePresent.isEmpty { spec.waitWhilePresent = waitWhilePresent }
        return spec
    }
}
