import ArgumentParser
import Foundation
import PhotoLibrarianCore

/// Which shots of a card or folder: shared by `plan` and `import`.
struct PickOptions: ParsableArguments {
    @Option(name: .customLong("day"), help: ArgumentHelp("Only shots taken on this day. Repeatable.", valueName: "yyyy-MM-dd"))
    var days: [String] = []

    @Option(name: .customLong("roll"), help: ArgumentHelp("Only this film roll, by name or folder. Repeatable.", valueName: "roll"))
    var rolls: [String] = []

    @Option(name: .customLong("file"), help: ArgumentHelp(
        "Only this shot (DSCF1234, both files of a pair) or file (DSCF1234.RAF). Repeatable.", valueName: "name"
    ))
    var files: [String] = []

    @Option(name: .customLong("status"), help: ArgumentHelp(
        "Only shots with this status: new, partial, imported, archived, conflict. Repeatable.", valueName: "status"
    ))
    var statuses: [String] = []

    func spec(mode: String) -> SelectionSpec {
        SelectionSpec(mode: mode, days: days, rolls: rolls, files: files, statuses: statuses)
    }
}

/// What a film roll can't say about itself: before it's imported (`import`, `plan`), or for
/// its folder after (`film set`).
struct FilmDetailOptions: ParsableArguments {
    @Option(help: ArgumentHelp("The day the roll was developed: it decides the year folder.", valueName: "yyyy-MM-dd"))
    var developed: String?

    @Option(help: ArgumentHelp("The camera it was shot with. Empty clears it.", valueName: "name"))
    var camera: String?

    @Option(help: ArgumentHelp("The film stock, e.g. \"Kodak Gold 200\"; a lab's code (G200) works. Empty clears it.", valueName: "name"))
    var stock: String?

    @Option(parsing: .unconditional, help: ArgumentHelp("Stops it was pushed or pulled in development: +1, -1. 0 or empty clears it.", valueName: "stops"))
    var push: String?

    @Option(name: .customLong("lab-roll"), help: ArgumentHelp("The lab's roll number, on the negatives' sleeve. Empty clears it.", valueName: "number"))
    var labRoll: String?

    @Option(name: .customLong("shot-from"), help: ArgumentHelp("The first day it was shot. Empty clears it.", valueName: "yyyy-MM-dd"))
    var shotFrom: String?

    @Option(name: .customLong("shot-to"), help: ArgumentHelp("The last day it was shot. Empty clears it.", valueName: "yyyy-MM-dd"))
    var shotTo: String?

    func edit(name: String? = nil) -> RollEdit {
        RollEdit(
            name: name, developed: developed, camera: camera, stock: stock, push: push, labRoll: labRoll,
            shotFrom: shotFrom, shotTo: shotTo
        )
    }
}

/// A film roll's details, typed in before importing it.
struct RollOptions: ParsableArguments {
    @Option(name: .customLong("roll-name"), help: ArgumentHelp(
        "Name the roll's folder (one roll: pick it with --roll). Without it, its details name it. Empty goes back to that.",
        valueName: "name"
    ))
    var name: String?

    @OptionGroup var details: FilmDetailOptions

    /// The edit for each roll picked with `--roll`, or for every roll.
    func edits(for rolls: [String]) -> [RollEdit] {
        let edit = details.edit(name: name)
        guard !edit.isEmpty else { return [] }
        if rolls.isEmpty { return [edit] }
        return rolls.map { roll in
            var edit = edit
            edit.roll = roll
            return edit
        }
    }
}

struct Sources: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Cards Photo Librarian sees, and folders open for import.",
        discussion: """
            A card is any local volume with a DCIM folder. For a card, `safety` says whether \
            it's safe to format in the camera: everything on it on both drives.
            """
    )

    @OptionGroup var options: GlobalOptions

    func run() throws {
        try options.run("sources.list", NoParams(), as: [SourceInfo].self, text: Text.sources)
    }
}

struct Plan: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "What's on a card or in a folder, where each shot would go, and what's imported already.",
        discussion: """
            SOURCE is a card's name (FUJI_X), its path, or any folder — a lab's film delivery, \
            say — which this opens for import, the way "Import from Folder…" does.

            Each shot's status: new (not in the import folder), partial (some of its files \
            are), imported, archived (not in the import folder but on the backup: a year retired \
            off the working drive), conflict (a different file has its name there; it's never \
            imported over).

            Camera imports go to {yyyy}/{MM}/{dd} by the camera's clock. Film goes to \
            film/{yyyy}/{roll}, the year it was developed: --profile film, and the roll options \
            set a roll's details first. A roll's folder is named by them — 2026-08-31 Kodak Gold \
            200 (8264): developed, film, push, lab roll — unless --roll-name names it. Both \
            roots use the same layout.
            """
    )

    @Argument(help: ArgumentHelp("A card's name or path, or a folder.", valueName: "source"))
    var source: String

    @Option(help: ArgumentHelp("File as camera (by day taken) or film (by roll). The app suggests one.", valueName: "profile"))
    var profile: String?

    @Flag(help: "Only what an import would pick: shots not imported yet.")
    var new = false

    @OptionGroup var pick: PickOptions
    @OptionGroup var roll: RollOptions

    @Option(help: "Shots to list at most; 0 lists all. The folder summary always counts every shot.")
    var limit: Int = 200

    @OptionGroup var options: GlobalOptions

    func run() throws {
        let params = PlanParams(
            source: Parse.source(source), profile: profile, rolls: roll.edits(for: pick.rolls),
            filter: pick.spec(mode: new ? "new" : "all"), limit: limit
        )
        try options.run("sources.plan", params, as: PlanResult.self, text: Text.plan)
    }
}

struct Import: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Copy a card's or folder's shots into the import folder, verified, and back them up.",
        discussion: """
            Picks what isn't imported yet, as the app does when a card is read; --all takes \
            everything (what's there already is verified, not copied again). The pick options \
            narrow it. Every copy is written under a temporary name, read back, and only then \
            named; a name already taken by a different file is a conflict, and left alone. The \
            backup copy goes to the backup folder in the same layout, or waits for its drive.

            --dry-run lists what would be copied and copies nothing. For a card, the result says \
            whether it's now safe to format in the camera. Exit status 2 if any file failed.

                photolib import FUJI_X
                photolib import FUJI_X --day 2026-09-25 --dry-run
                photolib import ~/Downloads/Roll8264 --profile film --developed 2026-09-20 --stock G200 --camera "Olympus 35 RC"
            """
    )

    @Argument(help: ArgumentHelp("A card's name or path, or a folder.", valueName: "source"))
    var source: String

    @Option(help: ArgumentHelp("File as camera (by day taken) or film (by roll). The app suggests one.", valueName: "profile"))
    var profile: String?

    @Flag(help: "Everything, not only what isn't imported yet.")
    var all = false

    @OptionGroup var pick: PickOptions
    @OptionGroup var roll: RollOptions

    @Flag(help: "Work out what would be copied, and copy nothing.")
    var dryRun = false

    @Flag(help: "Return the job at once instead of following it.")
    var noWait = false

    @OptionGroup var options: GlobalOptions

    func run() throws {
        let params = ImportParams(
            source: Parse.source(source), profile: profile, rolls: roll.edits(for: pick.rolls),
            select: pick.spec(mode: all ? "all" : "new"), dryRun: dryRun
        )
        try options.runJob("sources.import", params, as: ImportResult.self, noWait: noWait, status: { result in
            guard let report = result.report else { return Exit.ok }
            if report.cancelled { return Exit.cancelled }
            return report.failures.isEmpty ? Exit.ok : Exit.attention
        }, text: Text.importResult)
    }
}

struct Eject: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Eject a card. Nothing on it is deleted: formatting happens in the camera.",
        discussion: "Says whether it was safe to format: everything on it on both drives."
    )

    @Argument(help: ArgumentHelp("The card's name or path.", valueName: "card"))
    var card: String

    @OptionGroup var options: GlobalOptions

    func run() throws {
        try options.run("sources.eject", SourceRef(source: Parse.source(card)), as: MessageResult.self, text: \.message)
    }
}

struct Close: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Close a folder opened for import. The folder itself is untouched."
    )

    @Argument(help: ArgumentHelp("The folder's name or path.", valueName: "folder"))
    var folder: String

    @OptionGroup var options: GlobalOptions

    func run() throws {
        try options.run("sources.close", SourceRef(source: Parse.source(folder)), as: MessageResult.self, text: \.message)
    }
}
