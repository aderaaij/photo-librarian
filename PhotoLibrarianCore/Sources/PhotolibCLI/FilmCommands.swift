import ArgumentParser
import Foundation
import PhotoLibrarianCore

struct Film: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Film rolls after they're filed: the camera, film and development kept for a folder of scans.",
        discussion: """
            A scan can't say what it was shot on: its headers name the scanner and the day it \
            was scanned. So a roll's details are kept in the app's library, for its folder — \
            typed in at import, or here after. All Photos then dates a frame by its roll (the \
            first day shot, or else the day developed), gives it the roll's camera, and \
            narrows by film.

            A folder is its path, or where it is under the import folder: \
            film/2026/Roll8264 G200 2343. The import folder's copy and the backup's share \
            those details. Nothing is written into the scans, and no folder is renamed: \
            `show` gives the name its details would give it, to rename it by — on both drives, \
            with Lightroom, which finds photos by path. A renamed folder keeps its details: \
            the library finds its frames again.

            `show` and `set` also give Lightroom keywords for the roll, in the hierarchy \
            Film > Kodak > Gold 200, Film > Camera > …, Film > Exposure > EI 400, \
            Film > Development > Push +1, to paste into Lightroom's Keywording panel.
            """,
        subcommands: [List.self, Show.self, SetDetails.self, Forget.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Every roll the library has details for.")

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("film.list", NoParams(), as: [FilmFolderInfo].self, text: Text.filmRolls)
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "A folder's roll: what's kept for it, or what its name and frames suggest.",
            discussion: """
                Without details kept, it's a guess from the folder's name (a lab's \
                Roll8264 +1 G200 2343: lab roll, push, film), the lab's file names \
                (31_08_2026_0001.jpg: the day scanned) and the frames' headers. Nothing is kept \
                until `film set`.

                    photolib film show "film/2026/Roll8264 G200 2343"
                """
        )

        @Argument(help: "The folder: a path, or where it is under the import folder.")
        var folder: String

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("film.show", FilmFolderParams(folder: Parse.filmFolder(folder)), as: FilmFolderInfo.self, text: Text.filmRoll)
        }
    }

    struct SetDetails: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "set",
            abstract: "Keep details for a folder's roll. What isn't given stays as it was, or as guessed.",
            discussion: """
                    photolib film set "film/2026/Roll8264 G200 2343" --camera "Olympus 35 RC" \\
                        --stock G200 --developed 2026-08-31
                    photolib film set ~/Pictures/film/Roll01 --push +1
                """
        )

        @Argument(help: "The folder: a path, or where it is under the import folder.")
        var folder: String

        @OptionGroup var details: FilmDetailOptions

        @OptionGroup var options: GlobalOptions

        func run() throws {
            let params = FilmSetParams(folder: Parse.filmFolder(folder), edit: details.edit())
            try options.run("film.set", params, as: FilmFolderInfo.self, text: Text.filmRoll)
        }
    }

    struct Forget: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Forget a folder's roll details. Nothing on disk changes."
        )

        @Argument(help: "The folder: a path, or where it is under the import folder.")
        var folder: String

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("film.forget", FilmFolderParams(folder: Parse.filmFolder(folder)), as: MessageResult.self) { $0.message }
        }
    }
}

extension Parse {
    /// A path, or a folder here, becomes an absolute path; anything else is where a folder is
    /// under the import folder, as the app keeps it.
    static func filmFolder(_ text: String) -> String {
        if text.hasPrefix("/") || text.hasPrefix("~") || text == "." || text.hasPrefix("./") || text.hasPrefix("..") {
            return path(text)
        }
        var isFolder: ObjCBool = false
        let here = path(text)
        if FileManager.default.fileExists(atPath: here, isDirectory: &isFolder), isFolder.boolValue { return here }
        return text
    }
}

extension Text {
    static func filmRolls(_ rolls: [FilmFolderInfo]) -> String {
        guard !rolls.isEmpty else {
            return "No roll details kept yet. `photolib film show <folder>` guesses a folder's; `photolib film set` keeps them."
        }
        return Format.table([["Folder", "Developed", "Film", "Camera", "Frames"]] + rolls.map { roll in
            [
                roll.folder, roll.developed, filmLine(roll), roll.camera ?? "—", String(roll.frames),
            ]
        })
    }

    static func filmRoll(_ roll: FilmFolderInfo) -> String {
        var out = ["\(roll.folder)\(roll.saved ? "" : " — a guess: nothing's kept until `photolib film set`")"]
        var rows: [[String]] = [
            ["Developed", roll.developed],
            ["Camera", roll.camera ?? "—"],
            ["Film", filmLine(roll)],
        ]
        if let labRoll = roll.labRoll { rows.append(["Lab roll", labRoll]) }
        if let from = roll.shotFrom {
            rows.append(["Shot", from == roll.shotTo || roll.shotTo == nil ? from : "\(from) … \(roll.shotTo ?? "")"])
        }
        rows.append(["Frames", String(roll.frames)])
        for (index, path) in roll.paths.enumerated() { rows.append([index == 0 ? "Copies" : "", path]) }
        if roll.paths.isEmpty { rows.append(["Copies", "none connected"]) }
        if !roll.keywords.isEmpty { rows.append(["Keywords", roll.keywords.joined(separator: ", ")]) }
        let name = (roll.folder as NSString).lastPathComponent
        if roll.suggestedName != name {
            rows.append(["Name", "\(roll.suggestedName) — rename it on both drives, with Lightroom"])
        }
        out.append(Format.table(rows, indent: "  "))
        return out.joined(separator: "\n")
    }

    /// `Kodak Gold 200, EI 400 (+1)`
    static func filmLine(_ roll: FilmFolderInfo) -> String {
        guard let stock = roll.stock else { return "—" }
        guard let exposure = roll.exposureIndex else { return stock }
        let push = roll.push.map { $0 > 0 ? " (+\($0))" : " (\($0))" } ?? ""
        return "\(stock), EI \(exposure)\(push)"
    }
}
