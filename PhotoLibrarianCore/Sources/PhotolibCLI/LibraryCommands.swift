import ArgumentParser
import Foundation
import PhotoLibrarianCore

struct History: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Past imports: when, from where, how much, and backups still owed.",
        discussion: """
            The history is the app's own index of what it copied, with each file's SHA-256 as \
            read from the source and where both copies are. It's an index, not the truth: the \
            drives are.
            """,
        subcommands: [List.self, Show.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Imports, newest first.")

        @Option(help: "How many; 0 lists all.")
        var limit: Int = 20

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("history.list", LimitParams(limit: limit), as: [SessionInfo].self, text: Text.history)
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "One import: its folders, film rolls and files.")

        @Argument(help: "The import's id, or the start of it.")
        var session: String

        @Option(help: "Files to list at most; 0 lists all.")
        var limit: Int = 200

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("history.show", SessionParams(session: session, limit: limit), as: SessionDetail.self, text: Text.session)
        }
    }
}

struct Backups: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Import backups that are waiting for the backup drive.",
        discussion: """
            When the backup drive isn't connected during an import, its copies wait, and run as \
            soon as the drive is back. `mirrors` is the archive's own backup.
            """,
        subcommands: [Pending.self, Resume.self],
        defaultSubcommand: Pending.self
    )

    struct Pending: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Files whose backup copy is still owed.")

        @Option(help: "Files to list at most; 0 lists all.")
        var limit: Int = 100

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("backups.pending", LimitParams(limit: limit), as: PendingBackupsResult.self, text: Text.pending)
        }
    }

    struct Resume: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Make the owed backup copies now. The app does it on its own when the drive connects."
        )

        @Flag(help: "Return the job at once instead of following it.")
        var noWait = false

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.runJob("backups.resume", NoParams(), as: ImportReportInfo.self, noWait: noWait, status: { report in
                report.failures.isEmpty ? Exit.ok : Exit.attention
            }, text: Text.backupReport)
        }
    }
}

struct Locations: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Folders to browse: the import folder, its backup, and folders added.",
        discussion: "Read-only: browsing never creates, renames, moves or deletes anything. `photolib ls` reads them.",
        subcommands: [List.self, Add.self, Remove.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Every location, and whether its drive is there.")

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("locations.list", NoParams(), as: [LocationInfo].self, text: Text.locations)
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add a folder to Locations.")

        @Argument(help: "The folder.")
        var path: String

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("locations.add", PathParams(path: Parse.path(path)), as: LocationInfo.self) { location in
                "Added \(location.name): \(location.path)"
            }
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Take a folder off Locations. The folder itself is untouched.")

        @Argument(help: "The folder.")
        var path: String

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("locations.remove", PathParams(path: Parse.path(path)), as: MessageResult.self, text: \.message)
        }
    }
}

struct Ls: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ls",
        abstract: "The photos and videos in a folder, a RAW and its JPEG as one shot.",
        discussion: """
            Skips what the app skips: hidden files, exFAT's ._ files, @eaDir, #recycle. \
            Sidecars and other files are counted, not listed. --recursive reads every folder \
            beneath it too: over a network share that's a few hundred files a second.
            """
    )

    @Argument(help: "The folder.")
    var path: String

    @Flag(name: .shortAndLong, help: "Every folder beneath it too.")
    var recursive = false

    @Option(help: "Shots to list at most; 0 lists all.")
    var limit: Int = 500

    @OptionGroup var options: GlobalOptions

    func run() throws {
        let params = FolderListParams(path: Parse.path(path), recursive: recursive, limit: limit)
        try options.run("folders.list", params, as: FolderListResult.self, status: { $0.online ? Exit.ok : Exit.failed }, text: Text.folder)
    }
}

struct Thumbnail: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Write a JPEG of a photo or video — a file, or an iCloud Photos asset — to look at.",
        discussion: """
            For an agent that wants to see a picture: prints the JPEG's path. A RAW's embedded \
            preview is used when it's big enough, so it's quick. It never writes over a file, \
            and never into the archive — the import and backup folders, mirrors, locations, \
            open cards and folders. Without --output, it's a new file in the temporary folder.

                photolib thumbnail /Volumes/Extreme\\ SSD/pictures/2026/09/25/DSCF1234.RAF
                photolib thumbnail 7C9D…/L0/001 --size 1600
            """
    )

    @Argument(help: ArgumentHelp("A photo or video's path, or an iCloud Photos asset id.", valueName: "file-or-id"))
    var target: String

    @Option(help: "The long side, in pixels.")
    var size: Int = 1024

    @Option(name: .shortAndLong, help: ArgumentHelp("Where to write it. Must not exist yet.", valueName: "path"))
    var output: String?

    @OptionGroup var options: GlobalOptions

    func run() throws {
        let isFile = target.hasPrefix("/") || target.hasPrefix("~") || target.hasPrefix(".")
            || FileManager.default.fileExists(atPath: Parse.path(target))
        let params = ThumbnailParams(target: isFile ? Parse.path(target) : target, size: size, output: output.map(Parse.path))
        try options.run("thumbnail", params, as: ThumbnailResult.self, text: \.path)
    }
}

struct Settings: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Where imports go, the backup, templates, schedules and switches.",
        discussion: """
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

            Template tokens: \(FolderTemplate.tokens).
            """,
        subcommands: [List.self, Get.self, Change.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Every setting, its value and what it does.")

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("settings.get", SettingParams(key: nil, value: nil), as: [SettingInfo].self, text: Text.settings)
        }
    }

    struct Get: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "One setting's value.")

        @Argument(help: "The setting.")
        var key: String

        @OptionGroup var options: GlobalOptions

        func run() throws {
            try options.run("settings.get", SettingParams(key: key, value: nil), as: [SettingInfo].self) { settings in
                settings.first.map { Text.settingValue($0.value) } ?? ""
            }
        }
    }

    struct Change: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "set",
            abstract: "Change a setting, as Settings in the app does.",
            discussion: """
                Switches take true or false. A folder has to be there now. An empty value \
                ("") unsets a folder, or puts a template back to its default.
                """
        )

        @Argument(help: "The setting.")
        var key: String

        @Argument(help: "Its new value.")
        var value: String

        @OptionGroup var options: GlobalOptions

        func run() throws {
            let value = key.hasSuffix("-folder") && !value.isEmpty ? Parse.path(value) : value
            try options.run("settings.set", SettingParams(key: key, value: value), as: SettingInfo.self) { setting in
                "\(setting.key) = \(Text.settingValue(setting.value))"
            }
        }
    }
}
