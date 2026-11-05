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
        subcommands: [List.self, Show.self, SetDetails.self, Forget.self, Straighten.self],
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

    struct Straighten: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Straighten the picture inside a scan's border, into a new file beside it.",
            discussion: """
                A lab scans the whole frame, black rebate and all. The rebate's edges are \
                straight; a crooked horizon is inside them. This turns the picture inside the \
                border by the angle given, enlarges it by just enough that no corner is left \
                empty, and puts it back inside the untouched border. The scan itself is never \
                touched: the result is a new JPEG beside it, `<name>-straight.jpg`, with the \
                scan's headers — the one new file photolib makes in the archive, so the backup \
                picks it up and Lightroom finds it next to the scan. It never writes over a \
                file: to try another angle, give --output, or move the first result away.

                Positive degrees turn the picture counter-clockwise (the right side goes up), \
                negative clockwise. Half a degree is visible; three is a lot. Find the angle by \
                eye against a grid, or measure a horizon, and check the result with `thumbnail`.

                The border is found from the pixels. Where a picture is as black as the rebate \
                (a dusk road), or sun flare covers the rebate, a side is worked out from the \
                frame's aspect ratio instead and reported as inferred; an uncertain border is a \
                warning (exit status 2). --detect only reports the border, and --margins fixes \
                sides by hand.

                    photolib film straighten 19_10_2026_0145.jpg --angle 1.8
                    photolib film straighten 19_10_2026_0148.jpg --angle -1 --output ~/Desktop/0148-flat.jpg
                    photolib film straighten *.jpg --detect
                    photolib film straighten 19_10_2026_0161.jpg --angle -0.5 --margins 160,auto,auto,auto
                """
        )

        @Argument(help: ArgumentHelp("The scans.", valueName: "file"))
        var files: [String]

        // `.unconditional`: `--angle -1` is a value, not a missing value and a flag.
        @Option(name: .shortAndLong, parsing: .unconditional, help: ArgumentHelp(
            "Degrees to turn the picture: positive is counter-clockwise, negative clockwise.", valueName: "degrees"
        ))
        var angle: Double?

        @Option(name: .shortAndLong, help: ArgumentHelp("Where to write it, for one scan. Must not exist yet.", valueName: "path"))
        var output: String?

        @Option(help: "The frame's long side over its short side, for a camera whose gate isn't 1.494.")
        var aspect: Double?

        @Option(help: ArgumentHelp(
            "Margins by hand, in pixels from each edge: left,top,right,bottom. `auto` keeps a side as found.", valueName: "L,T,R,B"
        ))
        var margins: String?

        @Flag(help: "Only find the picture inside the border; write nothing.")
        var detect = false

        @OptionGroup var options: GlobalOptions

        func validate() throws {
            if !detect, angle == nil {
                throw ValidationError("Give --angle <degrees>, or --detect to only find the border.")
            }
            if output != nil, files.count != 1 {
                throw ValidationError("--output is for one scan at a time.")
            }
            if let margins, Parse.margins(margins) == nil {
                throw ValidationError("--margins wants four values, left,top,right,bottom, each a number of pixels or `auto`.")
            }
        }

        func run() throws {
            let params = FilmStraightenParams(
                files: files.map(Parse.path), degrees: detect ? nil : angle, output: output.map(Parse.path),
                aspect: aspect, margins: margins.flatMap(Parse.margins)
            )
            try options.run(
                "film.straighten", params, as: [FilmStraightenResult].self,
                status: { $0.contains { !$0.border.warnings.isEmpty } ? Exit.attention : Exit.ok },
                text: Text.straightened
            )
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

extension Parse {
    /// `160,auto,auto,120` → the sides given by hand. Nil when it isn't four values.
    static func margins(_ text: String) -> [String: Int]? {
        let values = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard values.count == 4 else { return nil }
        var margins: [String: Int] = [:]
        for (side, value) in zip(["left", "top", "right", "bottom"], values) {
            if value.lowercased() == "auto" || value.isEmpty { continue }
            guard let pixels = Int(value), pixels >= 0 else { return nil }
            margins[side] = pixels
        }
        return margins
    }
}

extension Text {
    static func straightened(_ results: [FilmStraightenResult]) -> String {
        results.map { result in
            let border = result.border
            var line = "\((result.source as NSString).lastPathComponent): picture \(border.left),\(border.top),\(border.right),\(border.bottom) px in from the left, top, right and bottom"
            if !border.inferred.isEmpty {
                line += " (\(border.inferred.map(\.rawValue).joined(separator: ", ")) worked out from the aspect)"
            }
            if let output = result.output, let degrees = result.degrees, let zoom = result.zoom {
                let turned = (degrees >= 0 ? "+" : "") + degrees.formatted(.number.precision(.fractionLength(2)))
                let enlarged = ((zoom - 1) * 100).formatted(.number.precision(.fractionLength(1)))
                line += "\n  turned \(turned)°, enlarged \(enlarged)% → \(output)"
            }
            for warning in border.warnings { line += "\n  ! \(warning)" }
            return line
        }.joined(separator: "\n")
    }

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
