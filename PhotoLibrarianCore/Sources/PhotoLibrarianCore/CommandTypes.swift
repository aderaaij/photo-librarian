import Foundation

// The parameters each `photolib` method takes and the results it returns. Results are the
// command line's `--json` output, so field names are part of its interface: `docs/CLI.md`
// describes them. Paths are absolute, sizes are bytes, instants are ISO 8601, and a day is
// `yyyy-MM-dd`.

// MARK: - Jobs

/// Something that takes a while — an import, a mirror run, a removal waiting for the
/// user — kept by the app while it runs, and for a while after.
public struct JobInfo: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        case running
        case finished
        case failed
        case cancelled
    }

    /// `j1`, `j2`, … counted from the app's launch.
    public var id: String
    /// `import`, `photos.import`, `photos.remove`, `mirrors.run`, `mirrors.check`,
    /// `backups.resume`, `model.install`.
    public var kind: String
    public var title: String
    public var state: State
    public var startedAt: Date
    public var finishedAt: Date?
    public var progress: JobProgress?
    /// What the command that started it prints, once it's finished.
    public var result: JSONValue?
    public var error: CommandError?

    public init(
        id: String, kind: String, title: String, state: State, startedAt: Date, finishedAt: Date? = nil,
        progress: JobProgress? = nil, result: JSONValue? = nil, error: CommandError? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.state = state
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.progress = progress
        self.result = result
        self.error = error
    }
}

public struct JobRef: Codable, Sendable, Hashable {
    public var job: String

    public init(job: String) {
        self.job = job
    }
}

/// A plain answer: "Ejected FUJI_X".
public struct MessageResult: Codable, Sendable, Hashable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}

// MARK: - Status

public struct AppInfo: Codable, Sendable, Hashable {
    public var version: String
    public var build: String
    /// A development build: it writes to Photos and runs mirrors only when launched to.
    public var isDevelopmentBuild: Bool
    public var pid: Int32
    public var socketPath: String
    /// The import history's database.
    public var libraryPath: String
    /// Whether edits and removals reach the Photos library. False in a development build
    /// without `-debugAllowPhotoEdits YES`: they're logged as dry runs.
    public var writesToPhotos: Bool
    /// Whether mirrors copy. False in a development build without `-mirrorsFile`: a run only
    /// compares.
    public var mirrorsCopy: Bool

    public init(
        version: String, build: String, isDevelopmentBuild: Bool, pid: Int32, socketPath: String,
        libraryPath: String, writesToPhotos: Bool, mirrorsCopy: Bool
    ) {
        self.version = version
        self.build = build
        self.isDevelopmentBuild = isDevelopmentBuild
        self.pid = pid
        self.socketPath = socketPath
        self.libraryPath = libraryPath
        self.writesToPhotos = writesToPhotos
        self.mirrorsCopy = mirrorsCopy
    }
}

/// An import root: where it is, and whether it's there.
public struct RootInfo: Codable, Sendable, Hashable {
    public var path: String
    /// `Extreme SSD`, `photography`, `This Mac`.
    public var drive: String
    public var online: Bool
    /// For the backup: whether imports make a second copy at all.
    public var enabled: Bool

    public init(path: String, drive: String, online: Bool, enabled: Bool = true) {
        self.path = path
        self.drive = drive
        self.online = online
        self.enabled = enabled
    }
}

public struct BackupActivityInfo: Codable, Sendable, Hashable {
    /// `idle`, `checking` or `copying`.
    public var activity: String
    /// The mirror it's on.
    public var mirror: String?
    public var progress: JobProgress?
    /// Mirrors waiting their turn, by name.
    public var queued: [String]
    /// Enabled mirrors that are stale, failed last time, or have conflicts.
    public var problems: Int

    public init(activity: String, mirror: String?, progress: JobProgress?, queued: [String], problems: Int) {
        self.activity = activity
        self.mirror = mirror
        self.progress = progress
        self.queued = queued
        self.problems = problems
    }
}

public struct StatusResult: Codable, Sendable, Hashable {
    public var app: AppInfo
    public var importFolder: RootInfo?
    public var backupFolder: RootInfo?
    /// Copies waiting for the backup drive.
    public var pendingBackups: Int
    public var importing: Bool
    public var backingUp: Bool
    /// Cards, and folders opened for import.
    public var sources: [SourceInfo]
    public var backup: BackupActivityInfo
    public var photos: PhotosActivityInfo
    /// Jobs still running.
    public var jobs: [JobInfo]

    public init(
        app: AppInfo, importFolder: RootInfo?, backupFolder: RootInfo?, pendingBackups: Int, importing: Bool,
        backingUp: Bool, sources: [SourceInfo], backup: BackupActivityInfo, photos: PhotosActivityInfo, jobs: [JobInfo]
    ) {
        self.app = app
        self.importFolder = importFolder
        self.backupFolder = backupFolder
        self.pendingBackups = pendingBackups
        self.importing = importing
        self.backingUp = backingUp
        self.sources = sources
        self.backup = backup
        self.photos = photos
        self.jobs = jobs
    }
}

/// Shows a place in the app's window: `finder`, `library`, `photos`, `backup`, `history`, `settings`, or a
/// folder (`path`) — a source if it's open, a location if it's in one.
public struct OpenParams: Codable, Sendable, Hashable {
    public var place: String?
    public var path: String?
    /// An iCloud Photos asset to select, by its id.
    public var asset: String?
    /// With `finder`, where it looks: `library` or `photos`. Nil: where it last did.
    public var finderSource: String?

    public init(place: String?, path: String?, asset: String? = nil, finderSource: String? = nil) {
        self.place = place
        self.path = path
        self.asset = asset
        self.finderSource = finderSource
    }

    /// Whether `text` is a Photos asset's id (`7C9D…/L0/001`) rather than a path.
    public static func isAssetID(_ text: String) -> Bool {
        text.range(of: #"^[0-9A-Fa-f-]{36}/L0/\d{3}$"#, options: .regularExpression) != nil
    }
}

// MARK: - Sources: cards and folders

/// A card by its volume name or path, or a folder by its path.
public struct SourceRef: Codable, Sendable, Hashable {
    public var source: String

    public init(source: String) {
        self.source = source
    }
}

/// Whether a card can be formatted without losing anything.
public struct SafetyInfo: Codable, Sendable, Hashable {
    /// `safeToFormat`, `waitingForBackup`, `notImported` or `noBackup`.
    public var state: String
    /// Files that keep it from being safe.
    public var files: Int
    public var message: String

    public init(_ safety: CardSafety) {
        switch safety {
        case .safeToFormat:
            state = "safeToFormat"
            files = 0
            message = "Everything on the card is on both drives. It's safe to format in the camera."
        case .waitingForBackup(let count):
            state = "waitingForBackup"
            files = count
            message = "\(count) \(count == 1 ? "file is" : "files are") only on one drive so far; the backup waits for its drive."
        case .notImported(let count):
            state = "notImported"
            files = count
            message = "\(count) \(count == 1 ? "file isn't" : "files aren't") imported. Don't format the card."
        case .noBackup:
            state = "noBackup"
            files = 0
            message = "Everything is imported, but no backup is set up: the card is the only second copy."
        }
    }
}

/// A film roll: one source folder of scans.
public struct RollInfo: Codable, Sendable, Hashable {
    /// The roll's source folder: what `--roll` takes, besides the name.
    public var id: String
    /// Its folder's name where it goes: `2026-08-31 Kodak Gold 200 (8264)`.
    public var name: String
    /// The name its details give it, which `name` is unless one was given.
    public var suggestedName: String
    /// The source folder's own name: `Roll8264 G200 2343`.
    public var source: String
    public var developed: String
    /// Set when the development day is after today, which can't be right: the roll won't import.
    public var developedInFuture: Bool?
    public var camera: String?
    public var stock: String?
    /// Stops pushed (+) or pulled (−).
    public var push: Int?
    /// The lab's roll number.
    public var labRoll: String?
    /// The speed it was exposed at, when the film's box speed is known.
    public var exposureIndex: Int?
    public var shotFrom: String?
    public var shotTo: String?
    /// Lightroom keywords for it: `Film > Kodak > Gold 200`.
    public var keywords: [String]
    public var frames: Int
    /// Where it goes, under both roots: `film/2026/2026-08-31 Kodak Gold 200 (8264)`.
    public var folder: String?

    public init(_ roll: FilmRoll, frames: Int, folder: String?, today: DayKey = DayKey(.now)) {
        id = roll.id
        name = roll.name
        suggestedName = roll.suggestedName
        source = roll.source
        let details = roll.details
        developed = details.developed.description
        developedInFuture = details.isDeveloped(after: today) ? true : nil
        camera = details.camera
        stock = details.stock
        push = details.push
        labRoll = details.labRoll
        exposureIndex = details.exposureIndex
        shotFrom = details.shotFrom?.description
        shotTo = details.shotTo?.description
        keywords = details.keywords
        self.frames = frames
        self.folder = folder
    }
}

/// A folder's film roll after it's filed: the details the library keeps for it — or, when it
/// has none, what its name and frames suggest, which nothing's kept of until it's saved.
public struct FilmFolderInfo: Codable, Sendable, Hashable {
    /// Where it is under the root it's filed in: `film/2026/Roll8264 G200 2343`. The import
    /// folder's copy and the backup's share it.
    public var folder: String
    /// The copies of it that are there now: under the import folder, the backup, locations.
    public var paths: [String]
    /// Whether the library has details for it. Without, these are a guess.
    public var saved: Bool
    public var developed: String
    public var camera: String?
    public var stock: String?
    public var push: Int?
    public var labRoll: String?
    public var exposureIndex: Int?
    public var shotFrom: String?
    public var shotTo: String?
    public var frames: Int
    /// Lightroom keywords for it: `Film > Kodak > Gold 200`, to paste into the Keywording panel.
    public var keywords: [String]
    /// The folder name its details give it: `2026-08-31 Kodak Gold 200 (8264)`. The app
    /// never renames a folder; this is the name to give it, on both drives, with Lightroom.
    public var suggestedName: String
    public var updatedAt: Date?

    public init(folder: String, paths: [String], saved: Bool, details: FilmDetails, frames: Int, updatedAt: Date?) {
        self.folder = folder
        self.paths = paths
        self.saved = saved
        developed = details.developed.description
        camera = details.camera
        stock = details.stock
        push = details.push
        labRoll = details.labRoll
        exposureIndex = details.exposureIndex
        shotFrom = details.shotFrom?.description
        shotTo = details.shotTo?.description
        self.frames = frames
        keywords = details.keywords
        suggestedName = details.folderName(otherwise: (folder as NSString).lastPathComponent)
        self.updatedAt = updatedAt
    }
}

/// A folder of scans, by its path.
public struct FilmFolderParams: Codable, Sendable, Hashable {
    public var folder: String

    public init(folder: String) {
        self.folder = folder
    }
}

/// Details to keep for a folder of scans. What isn't given stays as it was, or as guessed.
public struct FilmSetParams: Codable, Sendable, Hashable {
    public var folder: String
    public var edit: RollEdit

    public init(folder: String, edit: RollEdit) {
        self.folder = folder
        self.edit = edit
    }
}

/// Scans to straighten: the picture inside each one's border turned, the border as scanned.
public struct FilmStraightenParams: Codable, Sendable, Hashable {
    /// The scans' paths.
    public var files: [String]
    /// Degrees to turn the picture, counter-clockwise positive. Nil only finds the border.
    public var degrees: Double?
    /// Where to write the result, for one scan. Beside it as `<name>-straight.jpg` when nil.
    public var output: String?
    /// The frame's long side over its short side; the app's default is 1.494.
    public var aspect: Double?
    /// Margins given by hand, in pixels, by side: `left`, `top`, `right`, `bottom`. The
    /// rest are found.
    public var margins: [String: Int]?

    public init(files: [String], degrees: Double?, output: String? = nil, aspect: Double? = nil, margins: [String: Int]? = nil) {
        self.files = files
        self.degrees = degrees
        self.output = output
        self.aspect = aspect
        self.margins = margins
    }
}

/// A scan straightened, or only its border found.
public struct FilmStraightenResult: Codable, Sendable, Hashable {
    public var source: String
    /// The file written; nil when only the border was found.
    public var output: String?
    public var degrees: Double?
    /// How much the picture was enlarged to leave no corner empty; nil when only the border
    /// was found.
    public var zoom: Double?
    public var width: Int
    public var height: Int
    /// How far the picture is from each edge, which sides were worked out from the aspect
    /// rather than seen, and what to check.
    public var border: ScanBorder

    public init(source: String, output: String?, degrees: Double?, zoom: Double?, width: Int, height: Int, border: ScanBorder) {
        self.source = source
        self.output = output
        self.degrees = degrees
        self.zoom = zoom
        self.width = width
        self.height = height
        self.border = border
    }
}

/// A card or folder open for import.
public struct SourceInfo: Codable, Sendable, Hashable {
    /// Its path: what every command that takes a source accepts, besides a card's name.
    public var id: String
    public var name: String
    /// `card` or `folder`.
    public var kind: String
    /// `scanning`, `ready`, `importing`, `finished` or `failed`.
    public var phase: String
    public var error: String?
    /// `camera` or `film`.
    public var profile: String
    /// Shots: a RAW+JPEG pair is one.
    public var items: Int
    public var files: Int
    public var bytes: Int64
    /// Shots not imported yet: what an import picks by default.
    public var notImported: Int
    /// Shots with a name clash at a destination: never imported over.
    public var conflicts: Int
    public var rolls: [RollInfo]?
    /// Cards only.
    public var safety: SafetyInfo?
    public var progress: JobProgress?

    public init(
        id: String, name: String, kind: String, phase: String, error: String?, profile: String, items: Int,
        files: Int, bytes: Int64, notImported: Int, conflicts: Int, rolls: [RollInfo]?, safety: SafetyInfo?,
        progress: JobProgress?
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.phase = phase
        self.error = error
        self.profile = profile
        self.items = items
        self.files = files
        self.bytes = bytes
        self.notImported = notImported
        self.conflicts = conflicts
        self.rolls = rolls
        self.safety = safety
        self.progress = progress
    }
}

/// Changes to a film roll before it's imported — `roll` names one by name or folder, and
/// without it the change is to every roll — or to a folder's roll after (`film set`).
public struct RollEdit: Codable, Sendable, Hashable {
    public var roll: String?
    /// Empty: back to the name its details give it.
    public var name: String?
    public var developed: String?
    public var camera: String?
    public var stock: String?
    /// `+1`, `-1`, `0`. Empty clears it.
    public var push: String?
    /// Empty clears it.
    public var labRoll: String?
    public var shotFrom: String?
    public var shotTo: String?

    public init(
        roll: String? = nil, name: String? = nil, developed: String? = nil, camera: String? = nil,
        stock: String? = nil, push: String? = nil, labRoll: String? = nil, shotFrom: String? = nil, shotTo: String? = nil
    ) {
        self.roll = roll
        self.name = name
        self.developed = developed
        self.camera = camera
        self.stock = stock
        self.push = push
        self.labRoll = labRoll
        self.shotFrom = shotFrom
        self.shotTo = shotTo
    }

    public var isEmpty: Bool {
        [name, developed, camera, stock, push, labRoll, shotFrom, shotTo].allSatisfy { $0 == nil }
    }
}

/// Which shots an import takes, or a plan lists.
public struct SelectionSpec: Codable, Sendable, Hashable {
    /// `new`: what isn't imported yet, the way the app picks when a card is read. `all`:
    /// everything, including what's there already — those are verified, not copied again.
    public var mode: String
    /// Only shots taken on these days (`yyyy-MM-dd`).
    public var days: [String]
    /// Only these rolls, by name or folder.
    public var rolls: [String]
    /// Only these shots or files, by name: `DSCF1234` takes a pair, `DSCF1234.RAF` its RAW.
    public var files: [String]
    /// Only shots with these statuses: `new`, `partial`, `imported`, `archived`, `conflict`.
    public var statuses: [String]

    public init(mode: String = "new", days: [String] = [], rolls: [String] = [], files: [String] = [], statuses: [String] = []) {
        self.mode = mode
        self.days = days
        self.rolls = rolls
        self.files = files
        self.statuses = statuses
    }
}

public struct PlanParams: Codable, Sendable, Hashable {
    public var source: String
    /// `camera` or `film`; the app's suggestion when nil.
    public var profile: String?
    public var rolls: [RollEdit]
    public var filter: SelectionSpec
    public var limit: Int?

    public init(source: String, profile: String?, rolls: [RollEdit], filter: SelectionSpec, limit: Int?) {
        self.source = source
        self.profile = profile
        self.rolls = rolls
        self.filter = filter
        self.limit = limit
    }
}

public struct PlannedFileInfo: Codable, Sendable, Hashable {
    public var name: String
    /// `raw`, `image` or `video`.
    public var kind: String
    public var size: Int64
    public var path: String
    public var primaryPath: String
    /// `absent`, `sameSize` (there already) or `different` (a name clash: left alone).
    public var primaryExisting: String
    public var backupPath: String?
    public var backupExisting: String?

    public init(_ file: PlannedFile) {
        name = file.source.name
        kind = file.source.kind.rawValue
        size = file.source.size
        path = file.source.url.path(percentEncoded: false)
        primaryPath = file.primary.path(percentEncoded: false)
        primaryExisting = file.primaryExisting.name
        backupPath = file.backup?.path(percentEncoded: false)
        backupExisting = file.backupExisting?.name
    }
}

public struct PlannedItemInfo: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    /// `new`, `partial`, `imported`, `archived` (only on the backup) or `conflict`.
    public var status: String
    /// The camera's clock, with no time zone: `2026-09-25 14:03:07`.
    public var captured: String
    /// Where the date came from: `exif`, `movie` (a QuickTime creation date), `fileDate` or
    /// `assigned` (a film roll's development day).
    public var capturedFrom: String
    public var day: String
    /// Under both roots: `2026/09/25`.
    public var folder: String
    public var roll: String?
    public var camera: String?
    public var bytes: Int64
    public var files: [PlannedFileInfo]

    public init(_ item: PlannedItem, roll: String?) {
        id = item.item.id
        name = item.item.name
        status = item.status.rawValue
        captured = item.item.capture.isoText
        capturedFrom = item.item.capture.source.rawValue
        day = item.item.capture.dayKey.description
        folder = item.folder
        self.roll = roll
        camera = item.item.metadata.cameraModel
        bytes = item.item.totalSize
        files = item.files.map(PlannedFileInfo.init)
    }
}

/// A destination folder's share of a plan.
public struct PlanFolderInfo: Codable, Sendable, Hashable {
    public var folder: String
    public var items: Int
    public var bytes: Int64
    /// Shots by status.
    public var statuses: [String: Int]

    public init(folder: String, items: Int, bytes: Int64, statuses: [String: Int]) {
        self.folder = folder
        self.items = items
        self.bytes = bytes
        self.statuses = statuses
    }
}

public struct PlanResult: Codable, Sendable, Hashable {
    public var source: SourceInfo
    public var importFolder: String?
    public var backupFolder: String?
    public var folders: [PlanFolderInfo]
    /// The shots matching the filter, up to `limit`.
    public var items: [PlannedItemInfo]
    /// How many matched, before the limit.
    public var matched: Int
    public var truncated: Bool

    public init(
        source: SourceInfo, importFolder: String?, backupFolder: String?, folders: [PlanFolderInfo],
        items: [PlannedItemInfo], matched: Int, truncated: Bool
    ) {
        self.source = source
        self.importFolder = importFolder
        self.backupFolder = backupFolder
        self.folders = folders
        self.items = items
        self.matched = matched
        self.truncated = truncated
    }
}

public struct ImportParams: Codable, Sendable, Hashable {
    public var source: String
    public var profile: String?
    public var rolls: [RollEdit]
    public var select: SelectionSpec
    /// Work out what would be copied, and copy nothing.
    public var dryRun: Bool

    public init(source: String, profile: String?, rolls: [RollEdit], select: SelectionSpec, dryRun: Bool) {
        self.source = source
        self.profile = profile
        self.rolls = rolls
        self.select = select
        self.dryRun = dryRun
    }
}

public struct FailureInfo: Codable, Sendable, Hashable {
    public var file: String
    /// The file's path, or a Photos asset's id.
    public var id: String
    public var message: String

    public init(_ failure: FileFailure) {
        file = failure.fileName
        id = failure.id
        message = failure.message
    }
}

public struct ImportReportInfo: Codable, Sendable, Hashable {
    /// The import's record in the history.
    public var session: String?
    /// New, verified copies in the import folder.
    public var copied: Int
    /// There already, and verified identical.
    public var alreadyThere: Int
    public var backedUp: Int
    public var alreadyBackedUp: Int
    /// Backups waiting for the backup drive.
    public var backupPending: Int
    /// Backups that waited and are owed no longer: the file had gone from the import folder.
    public var goneBeforeBackup: Int
    public var bytesCopied: Int64
    public var failures: [FailureInfo]
    public var cancelled: Bool
    /// Folders in the import folder that received files.
    public var folders: [String]
    /// From iCloud Photos: exports of photos in the archive, linked to them instead of copied.
    public var exports: Int

    public init(_ report: ImportReport) {
        session = report.sessionID
        copied = report.copied
        alreadyThere = report.alreadyThere
        backedUp = report.backedUp
        alreadyBackedUp = report.alreadyBackedUp
        backupPending = report.backupPending
        goneBeforeBackup = report.goneBeforeBackup
        bytesCopied = report.bytesCopied
        failures = report.failures.map(FailureInfo.init)
        cancelled = report.cancelled
        folders = report.folders.map { $0.path(percentEncoded: false) }
        exports = report.exports
    }
}

public struct ImportResult: Codable, Sendable, Hashable {
    public var source: String
    public var dryRun: Bool
    /// Shots and files picked.
    public var items: Int
    public var files: Int
    public var bytes: Int64
    /// Where they go, under both roots.
    public var folders: [String]
    /// With `dryRun`, the shots it would import.
    public var planned: [PlannedItemInfo]?
    public var report: ImportReportInfo?
    /// For a card, after the import.
    public var safety: SafetyInfo?

    public init(
        source: String, dryRun: Bool, items: Int, files: Int, bytes: Int64, folders: [String],
        planned: [PlannedItemInfo]?, report: ImportReportInfo?, safety: SafetyInfo?
    ) {
        self.source = source
        self.dryRun = dryRun
        self.items = items
        self.files = files
        self.bytes = bytes
        self.folders = folders
        self.planned = planned
        self.report = report
        self.safety = safety
    }
}

// MARK: - History and backups owed

public struct LimitParams: Codable, Sendable, Hashable {
    public var limit: Int?

    public init(limit: Int?) {
        self.limit = limit
    }
}

public struct SessionInfo: Codable, Sendable, Hashable {
    public var id: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var source: String
    /// `card`, `folder` or `photos`; nil for imports made before it was recorded.
    public var origin: String?
    public var profile: String
    public var importFolder: String
    public var backupFolder: String?
    public var files: Int
    public var bytes: Int64
    public var pendingBackups: Int
    /// Files deleted or moved out of the import folder before their backup was made: never
    /// backed up by the import, and owed no longer.
    public var goneBeforeBackup: Int
    public var rolls: [String]

    public init(_ summary: SessionSummary) {
        id = summary.session.id
        startedAt = summary.session.startedAt
        finishedAt = summary.session.finishedAt
        source = summary.session.sourceName
        origin = summary.session.origin?.rawValue
        profile = summary.session.profile.rawValue
        importFolder = summary.session.primaryRoot
        backupFolder = summary.session.backupRoot
        files = summary.fileCount
        bytes = summary.byteCount
        pendingBackups = summary.pendingBackups
        goneBeforeBackup = summary.goneBeforeBackup
        rolls = summary.rollNames
    }
}

public struct ImportedFileInfo: Codable, Sendable, Hashable {
    public var name: String
    public var size: Int64
    /// SHA-256 of the file as it was read from the source.
    public var sha256: String
    public var captured: String?
    public var camera: String?
    public var primaryPath: String
    public var primaryVerifiedAt: Date
    /// Set with no `backupVerifiedAt`: the backup is still owed, unless `primaryMissingAt` is set.
    public var backupPath: String?
    public var backupVerifiedAt: Date?
    /// When the file was found gone from the import folder, deleted or moved: a backup it
    /// still owed is owed no longer.
    public var primaryMissingAt: Date?
    public var session: String

    public init(_ file: ImportedFile) {
        name = file.fileName
        size = file.size
        sha256 = file.sha256
        captured = file.captureTime
        camera = file.cameraModel
        primaryPath = file.primaryPath
        primaryVerifiedAt = file.primaryVerifiedAt
        backupPath = file.backupPath
        backupVerifiedAt = file.backupVerifiedAt
        primaryMissingAt = file.primaryMissingAt
        session = file.sessionId
    }
}

public struct FilmRollRecordInfo: Codable, Sendable, Hashable {
    public var name: String
    public var developed: String
    public var camera: String?
    public var stock: String?
    public var shotFrom: String?
    public var shotTo: String?
    public var folder: String

    public init(_ roll: FilmRollRecord) {
        name = roll.name
        developed = roll.developed
        camera = roll.camera
        stock = roll.stock
        shotFrom = roll.shotFrom
        shotTo = roll.shotTo
        folder = roll.folder
    }
}

public struct SessionParams: Codable, Sendable, Hashable {
    /// The session's id, or the start of it.
    public var session: String
    public var limit: Int?

    public init(session: String, limit: Int?) {
        self.session = session
        self.limit = limit
    }
}

public struct SessionDetail: Codable, Sendable, Hashable {
    public var session: SessionInfo
    public var folders: [String]
    public var rolls: [FilmRollRecordInfo]
    public var files: [ImportedFileInfo]
    public var truncated: Bool

    public init(session: SessionInfo, folders: [String], rolls: [FilmRollRecordInfo], files: [ImportedFileInfo], truncated: Bool) {
        self.session = session
        self.folders = folders
        self.rolls = rolls
        self.files = files
        self.truncated = truncated
    }
}

public struct PendingBackupsResult: Codable, Sendable, Hashable {
    public var count: Int
    public var backupFolderOnline: Bool
    public var files: [ImportedFileInfo]
    public var truncated: Bool

    public init(count: Int, backupFolderOnline: Bool, files: [ImportedFileInfo], truncated: Bool) {
        self.count = count
        self.backupFolderOnline = backupFolderOnline
        self.files = files
        self.truncated = truncated
    }
}

// MARK: - Mirrors

/// A mirror by its id, the start of its id, or its name.
public struct MirrorRef: Codable, Sendable, Hashable {
    public var mirror: String

    public init(mirror: String) {
        self.mirror = mirror
    }
}

public struct MirrorPlanInfo: Codable, Sendable, Hashable {
    public var checkedAt: Date
    public var sourceFiles: Int
    public var sourceBytes: Int64
    public var inSync: Int
    /// Not at the destination yet.
    public var missing: Int
    /// Newer at the source, under "replace with newer".
    public var changed: Int
    /// Different at the destination, under "keep": reported, never replaced.
    public var conflicts: Int
    public var bytesToCopy: Int64
    /// Folders it couldn't read, relative to the source.
    public var unreadable: [String]
    /// The first of what's missing, by relative path.
    public var missingSample: [String]
    public var conflictSample: [String]
    /// Of `conflictSample`, those where the destination's different file has a name differing
    /// only in case: how it's spelled there, by relative path.
    public var otherSpellings: [String: String]?

    public init(_ plan: MirrorPlan, sample: Int = 20) {
        checkedAt = plan.checkedAt
        sourceFiles = plan.sourceFileCount
        sourceBytes = plan.sourceBytes
        inSync = plan.inSync
        missing = plan.missing.count
        changed = plan.changed.count
        conflicts = plan.conflicts.count
        bytesToCopy = plan.bytesToCopy
        unreadable = plan.unreadable
        missingSample = plan.missing.prefix(sample).map(\.relativePath)
        let conflicts = plan.conflicts.prefix(sample)
        conflictSample = conflicts.map(\.source.relativePath)
        let spellings = conflicts.compactMap { conflict in conflict.otherSpelling.map { (conflict.source.relativePath, $0) } }
        otherSpellings = spellings.isEmpty ? nil : Dictionary(spellings) { first, _ in first }
    }
}

public struct MirrorInfo: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var source: String
    public var destination: String
    public var include: [String]
    public var exclude: [String]
    /// `keep` or `replaceWithNewer`.
    public var changed: String
    public var pausedWhileRunning: [String]
    public var waitWhilePresent: [String]
    public var enabled: Bool
    /// Nil until looked at.
    public var sourceOnline: Bool?
    public var destinationOnline: Bool?
    /// `idle`, `queued`, `checking` or `copying`.
    public var state: String
    /// Why it isn't running when it otherwise would: "Lightroom Classic is open".
    public var blockedReason: String?
    /// No successful run in 48 hours.
    public var stale: Bool
    public var lastSuccess: Date?
    public var latestRun: MirrorRun?
    /// The latest compare since the app started.
    public var lastCompare: MirrorPlanInfo?

    public init(
        _ mirror: Mirror, sourceOnline: Bool?, destinationOnline: Bool?, state: String, blockedReason: String?,
        stale: Bool, lastSuccess: Date?, latestRun: MirrorRun?, lastCompare: MirrorPlanInfo?
    ) {
        id = mirror.id.uuidString
        name = mirror.name
        source = mirror.source
        destination = mirror.destination
        include = mirror.include
        exclude = mirror.exclude
        changed = mirror.changed.rawValue
        pausedWhileRunning = mirror.pausedWhileRunning
        waitWhilePresent = mirror.waitWhilePresent
        enabled = mirror.isEnabled
        self.sourceOnline = sourceOnline
        self.destinationOnline = destinationOnline
        self.state = state
        self.blockedReason = blockedReason
        self.stale = stale
        self.lastSuccess = lastSuccess
        self.latestRun = latestRun
        self.lastCompare = lastCompare
    }
}

/// A new mirror, or changes to one: only what's set changes.
public struct MirrorSpec: Codable, Sendable, Hashable {
    /// For a new one, start from `photos`, `yearFolders` or `lightroomCatalog`.
    public var preset: String?
    public var name: String?
    public var source: String?
    public var destination: String?
    public var include: [String]?
    public var exclude: [String]?
    public var addExclude: [String]?
    public var removeExclude: [String]?
    public var changed: String?
    public var pausedWhileRunning: [String]?
    public var waitWhilePresent: [String]?
    public var enabled: Bool?

    public init(
        preset: String? = nil, name: String? = nil, source: String? = nil, destination: String? = nil,
        include: [String]? = nil, exclude: [String]? = nil, addExclude: [String]? = nil, removeExclude: [String]? = nil,
        changed: String? = nil, pausedWhileRunning: [String]? = nil, waitWhilePresent: [String]? = nil, enabled: Bool? = nil
    ) {
        self.preset = preset
        self.name = name
        self.source = source
        self.destination = destination
        self.include = include
        self.exclude = exclude
        self.addExclude = addExclude
        self.removeExclude = removeExclude
        self.changed = changed
        self.pausedWhileRunning = pausedWhileRunning
        self.waitWhilePresent = waitWhilePresent
        self.enabled = enabled
    }
}

public struct MirrorAddParams: Codable, Sendable, Hashable {
    public var spec: MirrorSpec
    /// Add what the app suggests instead, the import folder's backup, when it isn't on the
    /// list already.
    public var suggested: Bool

    public init(spec: MirrorSpec, suggested: Bool) {
        self.spec = spec
        self.suggested = suggested
    }
}

public struct MirrorEditParams: Codable, Sendable, Hashable {
    public var mirror: String
    public var spec: MirrorSpec

    public init(mirror: String, spec: MirrorSpec) {
        self.mirror = mirror
        self.spec = spec
    }
}

/// One mirror, or every enabled one.
public struct MirrorsParams: Codable, Sendable, Hashable {
    public var mirror: String?
    public var limit: Int?

    public init(mirror: String?, limit: Int? = nil) {
        self.mirror = mirror
        self.limit = limit
    }
}

public struct MirrorRunsResult: Codable, Sendable, Hashable {
    /// Each mirror's record of what it did. Missing for a mirror that never started:
    /// cancelled while it waited.
    public var runs: [MirrorRun]
    /// A development build without `-mirrorsFile`: it compared, and copied nothing.
    public var dryRun: Bool
    /// The latest compare of each, by mirror id.
    public var compares: [String: MirrorPlanInfo]

    public init(runs: [MirrorRun], dryRun: Bool, compares: [String: MirrorPlanInfo]) {
        self.runs = runs
        self.dryRun = dryRun
        self.compares = compares
    }
}

// MARK: - Locations and folders

public struct LocationInfo: Codable, Sendable, Hashable {
    public var path: String
    public var name: String
    /// `importFolder`, `backup` or `added`.
    public var role: String
    public var online: Bool

    public init(path: String, name: String, role: String, online: Bool) {
        self.path = path
        self.name = name
        self.role = role
        self.online = online
    }
}

public struct PathParams: Codable, Sendable, Hashable {
    public var path: String

    public init(path: String) {
        self.path = path
    }
}

public struct FolderListParams: Codable, Sendable, Hashable {
    public var path: String
    /// Every folder beneath it too, the way "Show Photos in Subfolders" does.
    public var recursive: Bool
    /// Shots at most; the default is 500.
    public var limit: Int?

    public init(path: String, recursive: Bool, limit: Int?) {
        self.path = path
        self.recursive = recursive
        self.limit = limit
    }
}

public struct MediaFileInfo: Codable, Sendable, Hashable {
    public var name: String
    public var path: String
    /// `raw`, `image` or `video`.
    public var kind: String
    public var size: Int64
    public var modified: Date
    /// The iCloud Photos assets exported from it, as `photos` commands take them; absent
    /// when there are none.
    public var exports: [String]?

    public init(_ file: CardFile, exports: [String] = []) {
        name = file.name
        path = file.url.path(percentEncoded: false)
        kind = file.kind.rawValue
        size = file.size
        modified = file.modificationDate
        self.exports = exports.isEmpty ? nil : exports
    }
}

public struct FolderItemInfo: Codable, Sendable, Hashable {
    /// The shared base name: `DSCF1234` for a RAW+JPEG pair.
    public var name: String
    public var folder: String
    public var files: [MediaFileInfo]

    public init(_ item: FolderItem, folder: URL, exports: (URL) -> [String] = { _ in [] }) {
        name = item.name
        self.folder = folder.path(percentEncoded: false)
        files = item.files.map { MediaFileInfo($0, exports: exports($0.url)) }
    }
}

public struct FolderListResult: Codable, Sendable, Hashable {
    public var path: String
    public var online: Bool
    /// Its own folders; with `recursive`, every folder read beneath it.
    public var subfolders: [String]
    public var items: [FolderItemInfo]
    /// Sidecars, catalogs and anything else that isn't a photo or video.
    public var otherFiles: Int
    public var foldersRead: Int
    /// Folders that couldn't be read.
    public var unreadable: [String]
    public var truncated: Bool

    public init(
        path: String, online: Bool, subfolders: [String], items: [FolderItemInfo], otherFiles: Int,
        foldersRead: Int, unreadable: [String], truncated: Bool
    ) {
        self.path = path
        self.online = online
        self.subfolders = subfolders
        self.items = items
        self.otherFiles = otherFiles
        self.foldersRead = foldersRead
        self.unreadable = unreadable
        self.truncated = truncated
    }
}

public struct ThumbnailParams: Codable, Sendable, Hashable {
    /// A file's path, or a Photos asset's id.
    public var target: String
    /// The longest side, in pixels.
    public var size: Int
    /// Where to write the JPEG. Never over an existing file; a new file in the temporary
    /// folder when nil.
    public var output: String?

    public init(target: String, size: Int, output: String?) {
        self.target = target
        self.size = size
        self.output = output
    }
}

public struct ThumbnailResult: Codable, Sendable, Hashable {
    /// The JPEG written.
    public var path: String
    public var width: Int
    public var height: Int

    public init(path: String, width: Int, height: Int) {
        self.path = path
        self.width = width
        self.height = height
    }
}

// MARK: - The library: every photo in every location

/// What `library find` narrows to, as the filter bar does: values in one facet are
/// alternatives, facets narrow each other, and every word in `text` has to be found.
public struct LibraryFindParams: Codable, Sendable, Hashable {
    /// `2024`.
    public var years: [String]?
    /// As the photo's headers name it: `X-T4`. An empty string is a photo that names none.
    public var cameras: [String]?
    public var lenses: [String]?
    /// `RAF`, `JPEG`, `HEIF`, `TIFF`, `DNG`, `MOV`.
    public var types: [String]?
    /// Locations' paths: a photo with a copy in any of them.
    public var locations: [String]?
    /// Locations' paths: a photo with a file that's in one of them and in no other location.
    public var onlyIn: [String]?
    /// Locations' paths: a photo with a file that's in one of them more than once.
    public var duplicatedIn: [String]?
    /// Film stocks, `Kodak Gold 200`: frames of rolls the library has details for.
    public var films: [String]?
    /// What's in the photo, as the Subject column names it: `dog`, `blue sky`; `utility` for
    /// screenshots and receipts.
    public var subjects: [String]?
    /// What the photo shows, in words: `red bike in the snow`. Lists the best match first.
    public var shows: String?
    /// From the Lightroom catalog, when one's set. A keyword brings the keywords beneath it.
    public var keywords: [String]?
    public var collections: [String]?
    /// `picked`, `rejected` or `unflagged`.
    public var flags: [String]?
    /// 1 to 5 stars; 0 is none.
    public var ratings: [Int]?
    /// `Red`, `Yellow`, `Green`, `Blue`, `Purple`; an empty string is none.
    public var labels: [String]?
    /// Words found in its names, its folders, its camera and its lens — and in Lightroom's
    /// keywords, collections and caption, and what's in the photo: its subjects and any text.
    public var text: String?
    /// Items to list at most; 0 lists all. 100 when nil.
    public var limit: Int?
    /// Whether to count each facet's values too.
    public var facets: Bool?

    public init(
        years: [String]? = nil, cameras: [String]? = nil, lenses: [String]? = nil, types: [String]? = nil,
        locations: [String]? = nil, keywords: [String]? = nil, collections: [String]? = nil, flags: [String]? = nil,
        ratings: [Int]? = nil, labels: [String]? = nil, text: String? = nil, limit: Int? = nil, facets: Bool? = nil,
        films: [String]? = nil, subjects: [String]? = nil, shows: String? = nil,
        onlyIn: [String]? = nil, duplicatedIn: [String]? = nil
    ) {
        self.onlyIn = onlyIn
        self.duplicatedIn = duplicatedIn
        self.shows = shows
        self.subjects = subjects
        self.years = years
        self.cameras = cameras
        self.lenses = lenses
        self.types = types
        self.locations = locations
        self.films = films
        self.keywords = keywords
        self.collections = collections
        self.flags = flags
        self.ratings = ratings
        self.labels = labels
        self.text = text
        self.limit = limit
        self.facets = facets
    }
}

/// One of a library item's files — a RAW, the JPEG beside it — and every copy of it.
public struct LibraryFileInfo: Codable, Sendable, Hashable {
    /// `RAF`, `JPEG`.
    public var type: String
    /// Every copy, the import folder's first.
    public var paths: [String]

    public init(type: String, paths: [String]) {
        self.type = type
        self.paths = paths
    }
}

/// A photo or video in the library, once however many copies it has.
public struct LibraryItemInfo: Codable, Sendable, Hashable {
    /// Its first file's fingerprint: the same whichever drive it's on.
    public var id: String
    /// `DSCF1234`.
    public var name: String
    /// `2026-09-25 14:03:22`, the camera's clock.
    public var taken: String
    /// Where `taken` comes from: `exif`, `movie` (a phone's own record of its clock), or
    /// `fileDate`.
    public var takenFrom: String
    public var camera: String?
    public var lens: String?
    public var focalLength: Double?
    public var fNumber: Double?
    /// Seconds.
    public var exposureTime: Double?
    public var iso: Int?
    /// As it's shown, turned by its orientation.
    public var width: Int?
    public var height: Int?
    public var latitude: Double?
    public var longitude: Double?
    /// The locations holding a copy, by path, the import folder's first.
    public var locations: [String]
    public var files: [LibraryFileInfo]
    /// What the Lightroom catalog says, when one's read and has it.
    public var lightroom: LibraryLightroomInfo?
    /// The film roll it's a frame of, when the library has details for its folder. Then
    /// `taken` is the roll's day (`takenFrom: assigned`) and `camera` the roll's.
    public var film: FilmFolderInfo?
    /// What was seen in it, once it's been looked at.
    public var seen: LibrarySeenInfo?
    /// How well it fits the description asked for: only good for comparing with the others.
    public var match: Double?

    public init(
        id: String, name: String, taken: String, takenFrom: String, camera: String?, lens: String?,
        focalLength: Double?, fNumber: Double?, exposureTime: Double?, iso: Int?, width: Int?, height: Int?,
        latitude: Double?, longitude: Double?, locations: [String], files: [LibraryFileInfo],
        lightroom: LibraryLightroomInfo? = nil, film: FilmFolderInfo? = nil, seen: LibrarySeenInfo? = nil
    ) {
        self.seen = seen
        self.film = film
        self.id = id
        self.name = name
        self.taken = taken
        self.takenFrom = takenFrom
        self.camera = camera
        self.lens = lens
        self.focalLength = focalLength
        self.fNumber = fNumber
        self.exposureTime = exposureTime
        self.iso = iso
        self.width = width
        self.height = height
        self.latitude = latitude
        self.longitude = longitude
        self.locations = locations
        self.files = files
        self.lightroom = lightroom
    }
}

/// What's in a photo, as Vision saw it on this Mac.
public struct LibrarySeenInfo: Codable, Sendable, Hashable {
    /// Surest first: `dog`, `blue sky`.
    public var subjects: [String]
    /// The text in it, a line each; nil when there's none.
    public var text: String?
    /// A screenshot, a receipt, a document.
    public var utility: Bool

    public init(_ analysis: LibraryItem.ItemAnalysis) {
        subjects = analysis.subjects
        text = analysis.text.isEmpty ? nil : analysis.text
        utility = analysis.isUtility
    }
}

public struct LibrarySimilarParams: Codable, Sendable, Hashable {
    /// An item's id, as `library find` gives it, or the path of any copy of it.
    public var photo: String
    /// Items to list at most. 20 when nil.
    public var limit: Int?

    public init(photo: String, limit: Int?) {
        self.photo = photo
        self.limit = limit
    }
}

public struct LibrarySimilarItem: Codable, Sendable, Hashable {
    /// 0 for the same picture, up to 2: only good for comparing with the others.
    public var distance: Double
    public var item: LibraryItemInfo

    public init(distance: Double, item: LibraryItemInfo) {
        self.distance = distance
        self.item = item
    }
}

public struct LibrarySimilarResult: Codable, Sendable, Hashable {
    /// The photo they're compared with.
    public var item: LibraryItemInfo
    /// The nearest first.
    public var similar: [LibrarySimilarItem]

    public init(item: LibraryItemInfo, similar: [LibrarySimilarItem]) {
        self.item = item
        self.similar = similar
    }
}

public struct LibraryAnalyseParams: Codable, Sendable, Hashable {
    /// Look at every photo again, also those that have been.
    public var everything: Bool?

    public init(everything: Bool?) {
        self.everything = everything
    }
}

/// How much of the library's been looked at, and what a pass did.
public struct LibraryAnalysisInfo: Codable, Sendable, Hashable {
    /// Photos in the library; a RAW and its JPEG are one where one stands for both. No videos.
    public var photos: Int
    /// Of those, the ones that have been looked at.
    public var analysed: Int
    /// Have a thumbnail, and are looked at in the next pass.
    public var ready: Int
    /// Have no thumbnail on this Mac yet: `thumbnails` says what's happening about that.
    public var waiting: Int
    /// A pass is under way.
    public var running: Bool
    public var progress: JobProgress?
    /// What the last pass since the app started did.
    public var lastPass: AnalysisPass.Report?
    /// How many of the photos can be found by a description. Nil without a model for it.
    public var search: LibrarySearchInfo?
    /// The thumbnails that are made in the background for the photos still to be looked at.
    public var thumbnails: LibraryThumbnailsInfo?

    public init(
        _ coverage: AnalysisPass.Coverage, running: Bool, progress: JobProgress?, lastPass: AnalysisPass.Report?,
        search: LibrarySearchInfo? = nil, thumbnails: LibraryThumbnailsInfo? = nil
    ) {
        self.search = search
        self.thumbnails = thumbnails
        photos = coverage.photos
        analysed = coverage.analysed
        ready = coverage.ready
        waiting = coverage.waiting
        self.running = running
        self.progress = progress
        self.lastPass = lastPass
    }
}

/// The thumbnails still to be made of photos that haven't been looked at, from the originals.
public struct LibraryThumbnailsInfo: Codable, Sendable, Hashable {
    /// The analyse-photos and make-thumbnails settings are both on.
    public var enabled: Bool
    /// They're being made.
    public var running: Bool
    /// Why that waits: `busy`, `hot`, `lowPower`, `onBattery` or `inUse`.
    public var paused: PassConditions.Pause?
    /// Can be made now.
    public var missing: Int
    /// Only on drives that aren't connected: they wait for those.
    public var offline: Int
    /// Photos no copy of which could be read. They're tried again after a month.
    public var unreadable: Int
    /// Too large to open in the background: made when they're shown.
    public var large: Int
    /// What the last batch since the app started did.
    public var lastPass: ThumbnailPass.Report?

    public init(
        _ coverage: ThumbnailPass.Coverage, enabled: Bool, running: Bool, paused: PassConditions.Pause?,
        lastPass: ThumbnailPass.Report?
    ) {
        self.enabled = enabled
        self.running = running
        self.paused = running ? paused : nil
        missing = coverage.missing
        offline = coverage.offline
        unreadable = coverage.unreadable
        large = coverage.large
        self.lastPass = lastPass
    }
}

/// How many photos can be found by a description, and what the last pass for it did. Counted as
/// `LibraryAnalysisInfo` counts.
public struct LibrarySearchInfo: Codable, Sendable, Hashable {
    /// The model they're found by.
    public var model: String
    public var analysed: Int
    public var ready: Int
    public var waiting: Int
    public var lastPass: AnalysisPass.Report?

    public init(_ coverage: AnalysisPass.Coverage, model: String, lastPass: AnalysisPass.Report?) {
        self.model = model
        analysed = coverage.analysed
        ready = coverage.ready
        waiting = coverage.waiting
        self.lastPass = lastPass
    }
}

/// What a Lightroom catalog holds about a photo.
public struct LibraryLightroomInfo: Codable, Sendable, Hashable {
    /// Where Lightroom has it.
    public var path: String
    /// `picked`, `rejected`, or nil.
    public var flag: String?
    /// 1 to 5; nil for none.
    public var rating: Int?
    public var label: String?
    /// With every keyword above them: `lisbon` brings `portugal`.
    public var keywords: [String]
    public var collections: [String]
    public var caption: String?

    public init(_ photo: LightroomPhoto) {
        path = photo.path
        flag = photo.pick > 0 ? "picked" : photo.pick < 0 ? "rejected" : nil
        rating = photo.rating
        label = photo.label
        keywords = photo.keywords
        collections = photo.collections
        caption = photo.caption
    }
}

public struct LibraryFacetValueInfo: Codable, Sendable, Hashable {
    /// What `library find` takes: `2024`, `X-T4`, a location's path. Empty for photos that
    /// have none.
    public var value: String
    public var title: String
    public var count: Int

    public init(value: String, title: String, count: Int) {
        self.value = value
        self.title = title
        self.count = count
    }
}

public struct LibraryFindResult: Codable, Sendable, Hashable {
    /// Items in the whole library.
    public var total: Int
    /// Items that match.
    public var matching: Int
    /// Newest first — or, asked for by a description, the best match first — up to the limit.
    public var items: [LibraryItemInfo]
    /// Each facet's values (`year`, `camera`, `lens`, `type`, `location`, `copies`, `duplicates`,
    /// and from Lightroom `keyword`, `collection`, `flag`, `rating`, `label`; `subject` once photos
    /// have been looked at), counted over what the other facets and the words let through. A
    /// value of `copies` is the path of the one location that holds a file of the photo, or
    /// how many locations hold all of it. Only when asked for.
    public var facets: [String: [LibraryFacetValueInfo]]?
    /// When the drives were last gone through; nil when they haven't been since the app started.
    public var scannedAt: Date?

    public init(
        total: Int, matching: Int, items: [LibraryItemInfo], facets: [String: [LibraryFacetValueInfo]]?,
        scannedAt: Date?
    ) {
        self.total = total
        self.matching = matching
        self.items = items
        self.facets = facets
        self.scannedAt = scannedAt
    }
}

public struct LibraryScanParams: Codable, Sendable, Hashable {
    /// Read every folder, even those whose date says nothing in them changed.
    public var everything: Bool?

    public init(everything: Bool?) {
        self.everything = everything
    }
}

/// What a scan of the library's locations found.
public struct LibraryScanResult: Codable, Sendable, Hashable {
    /// Locations gone through, and those whose drive isn't there.
    public var locations: [String]
    public var offline: [String]
    public var folders: Int
    /// Folders that had changed and were read.
    public var foldersRead: Int
    /// Files new to the library, or changed.
    public var filesAdded: Int
    /// Of those, the files read, and the ones known as copies of a file read before.
    public var filesRead: Int
    public var filesRecognised: Int
    public var filesRemoved: Int
    /// The first few files and folders that couldn't be read, and how many there were.
    public var unreadable: [String]
    public var unreadableCount: Int
    public var cancelled: Bool

    public init(_ report: LibraryScanner.Report) {
        locations = report.roots
        offline = report.offline
        folders = report.folders
        foldersRead = report.foldersRead
        filesAdded = report.filesAdded
        filesRead = report.filesRead
        filesRecognised = report.filesRecognised
        filesRemoved = report.filesRemoved
        unreadable = report.unreadable
        unreadableCount = report.unreadableCount
        cancelled = report.cancelled
    }
}

public struct LibraryLocationInfo: Codable, Sendable, Hashable {
    public var path: String
    public var name: String
    public var online: Bool
    /// When a scan last went all the way through it.
    public var scannedAt: Date?

    public init(path: String, name: String, online: Bool, scannedAt: Date?) {
        self.path = path
        self.name = name
        self.online = online
        self.scannedAt = scannedAt
    }
}

/// The Lightroom catalog All Photos reads, if one's set.
public struct LibraryLightroomStatus: Codable, Sendable, Hashable {
    public var catalog: String
    /// `waiting` (Lightroom has it open), `reading`, `read`, `failed`, or `off` (a development
    /// build given no `-lightroomCatalogPath`).
    public var state: String
    public var message: String?
    /// When it was last read, how many photos it had, and how many of them are in All Photos.
    public var readAt: Date?
    public var photos: Int?
    public var matched: Int?

    public init(catalog: String, state: String, message: String?, readAt: Date?, photos: Int?, matched: Int?) {
        self.catalog = catalog
        self.state = state
        self.message = message
        self.readAt = readAt
        self.photos = photos
        self.matched = matched
    }
}

public struct LibraryStatusResult: Codable, Sendable, Hashable {
    /// Files found in every location, what's in them — copies count once — and folders.
    public var files: Int
    public var contents: Int
    public var folders: Int
    public var locations: [LibraryLocationInfo]
    public var scanning: Bool
    public var progress: JobProgress?
    /// The last scan since the app started, and what it found.
    public var lastScannedAt: Date?
    public var lastScan: LibraryScanResult?
    /// Nil when no catalog is set.
    public var lightroom: LibraryLightroomStatus?
    /// What's in the photos, as far as they've been looked at. Nil when there are no thumbnails
    /// on disk to look at.
    public var analysis: LibraryAnalysisInfo?

    public init(
        files: Int, contents: Int, folders: Int, locations: [LibraryLocationInfo], scanning: Bool,
        progress: JobProgress?, lastScannedAt: Date?, lastScan: LibraryScanResult?, lightroom: LibraryLightroomStatus? = nil,
        analysis: LibraryAnalysisInfo? = nil
    ) {
        self.analysis = analysis
        self.lightroom = lightroom
        self.files = files
        self.contents = contents
        self.folders = folders
        self.locations = locations
        self.scanning = scanning
        self.progress = progress
        self.lastScannedAt = lastScannedAt
        self.lastScan = lastScan
    }
}

// MARK: - The model that finds photos by a description

public struct ModelInstallParams: Codable, Sendable, Hashable {
    /// A folder with the model's files, to copy it from. Downloaded when nil.
    public var from: String?

    public init(from: String? = nil) {
        self.from = from
    }
}

public struct ModelStatusResult: Codable, Sendable, Hashable {
    /// `ready`, `missing`, `incomplete` (its folder is there, and not all of it), `downloading`, or
    /// `copying` from a folder.
    public var state: String
    /// `siglip2-base-patch16-256`.
    public var name: String
    /// Where it is, or goes.
    public var folder: String
    /// The page its files come from.
    public var source: String
    /// The whole model's size.
    public var bytes: Int64
    /// What a stopped download has left, to go on from.
    public var partialBytes: Int64
    /// The files that aren't there or aren't the right size, when it's `incomplete`.
    public var wrongFiles: [String]?
    /// Whether the app finds photos with it now.
    public var inUse: Bool
    /// While it's `downloading` or `copying`.
    public var progress: JobProgress?
    /// Why the last download failed, since the app started.
    public var error: String?

    public init(
        state: String, name: String, folder: String, source: String, bytes: Int64, partialBytes: Int64,
        wrongFiles: [String]? = nil, inUse: Bool, progress: JobProgress? = nil, error: String? = nil
    ) {
        self.state = state
        self.name = name
        self.folder = folder
        self.source = source
        self.bytes = bytes
        self.partialBytes = partialBytes
        self.wrongFiles = wrongFiles
        self.inUse = inUse
        self.progress = progress
        self.error = error
    }
}

public struct ModelInstallResult: Codable, Sendable, Hashable {
    /// It was there already, and nothing was done.
    public var alreadyThere: Bool
    /// Where an incomplete folder that was in the model's place was moved to.
    public var setAside: String?
    public var model: ModelStatusResult

    public init(alreadyThere: Bool, setAside: String? = nil, model: ModelStatusResult) {
        self.alreadyThere = alreadyThere
        self.setAside = setAside
        self.model = model
    }
}

// MARK: - Lightroom Classic: handing imports over

/// A file an import placed, as Lightroom's plug-in is told about it.
public struct LightroomFileInfo: Codable, Sendable, Hashable {
    /// What `lightroom added` and `lightroom refused` name it by.
    public var id: Int64
    public var path: String
    public var queuedAt: Date?
    public var addedAt: Date?
    /// Why Lightroom wouldn't take it, in the plug-in's words.
    public var error: String?
    /// The import that placed it: the plug-in's Latest Import collection goes by it.
    public var session: String?

    public init(_ file: ImportedFile) {
        id = file.id ?? 0
        path = file.primaryPath
        session = file.sessionId
        queuedAt = file.lightroomQueuedAt
        addedAt = file.lightroomAddedAt
        error = file.lightroomError
    }
}

public struct LightroomPendingParams: Codable, Sendable, Hashable {
    /// Files to hand over at most; 0 for all.
    public var limit: Int?
    /// The catalog Lightroom has open, when its plug-in asks: `lightroom status` shows it.
    public var catalog: String?
    /// Which install the asking plug-in is, as its `Config.lua` has it: Lightroom may still
    /// be running the copy from before.
    public var plugIn: String?

    public init(limit: Int?, catalog: String? = nil, plugIn: String? = nil) {
        self.limit = limit
        self.catalog = catalog
        self.plugIn = plugIn
    }
}

public struct LightroomPendingResult: Codable, Sendable, Hashable {
    /// Whether imports are handed to Lightroom at all (`add-imports-to-lightroom`).
    public var enabled: Bool
    /// Everything still to hand over.
    public var waiting: Int
    /// Of those, files whose drive isn't connected: they wait for it.
    public var held: Int
    /// To add now, a RAW before the JPEG beside it.
    public var files: [LightroomFileInfo]

    public init(enabled: Bool, waiting: Int, held: Int, files: [LightroomFileInfo]) {
        self.enabled = enabled
        self.waiting = waiting
        self.held = held
        self.files = files
    }
}

public struct LightroomReportParams: Codable, Sendable, Hashable {
    public var ids: [Int64]
    /// For `lightroom refused`: why Lightroom wouldn't take them.
    public var reason: String?

    public init(ids: [Int64], reason: String? = nil) {
        self.ids = ids
        self.reason = reason
    }
}

public struct LightroomPlugInInfo: Codable, Sendable, Hashable {
    /// Where the plug-in is, or would be: the folder Lightroom loads plug-ins from on its own.
    public var path: String
    /// The version there; nil when it isn't installed.
    public var installed: String?
    /// The version this app carries.
    public var bundled: String?
    /// Installed, and the version the app carries.
    public var upToDate: Bool
    /// Which install the copy there is: when it was made, in seconds since 1970. Nil for one
    /// made before installs were stamped.
    public var stamp: String?
    /// How it stands with Lightroom, in words: what's left to do there, or that it's asking.
    public var note: String?

    public init(path: String, installed: String?, bundled: String?, stamp: String? = nil, note: String? = nil) {
        self.path = path
        self.installed = installed
        self.bundled = bundled
        upToDate = installed != nil && installed == bundled
        self.stamp = stamp
        self.note = note
    }
}

public struct LightroomInstallParams: Codable, Sendable, Hashable {
    /// A folder to put the plug-in in, instead of the one Lightroom loads from on its own.
    public var to: String?

    public init(to: String?) {
        self.to = to
    }
}

public struct LightroomStatusResult: Codable, Sendable, Hashable {
    /// Whether imports are handed to Lightroom at all (`add-imports-to-lightroom`).
    public var enabled: Bool
    public var waiting: Int
    public var added: Int
    public var refused: Int
    public var lastAddedAt: Date?
    /// The newest of what Lightroom wouldn't take, with its reasons.
    public var refusedFiles: [LightroomFileInfo]
    public var plugIn: LightroomPlugInInfo
    public var lightroomRunning: Bool
    /// When the plug-in last asked what's new, since the app started; nil if it hasn't.
    public var lastAskedAt: Date?
    /// The catalog it asked for.
    public var catalog: String?
    /// Lightroom's own "Treat JPEG files next to raw files as separate photos". Off, a JPEG
    /// beside a RAW may not become a photo of its own. Nil when it can't be read.
    public var jpegsAreSeparatePhotos: Bool?
    /// How the plug-in stands with Lightroom: `connected` when the installed copy is asking.
    public var connection: LightroomConnection?

    public init(
        enabled: Bool, counts: LightroomCounts, refusedFiles: [LightroomFileInfo], plugIn: LightroomPlugInInfo,
        lightroomRunning: Bool, lastAskedAt: Date?, catalog: String?, jpegsAreSeparatePhotos: Bool?,
        connection: LightroomConnection? = nil
    ) {
        self.enabled = enabled
        waiting = counts.waiting
        added = counts.added
        refused = counts.refused
        lastAddedAt = counts.lastAddedAt
        self.refusedFiles = refusedFiles
        self.plugIn = plugIn
        self.lightroomRunning = lightroomRunning
        self.lastAskedAt = lastAskedAt
        self.catalog = catalog
        self.jpegsAreSeparatePhotos = jpegsAreSeparatePhotos
        self.connection = connection
    }
}

// MARK: - Settings

public struct SettingInfo: Codable, Sendable, Hashable {
    public var key: String
    public var value: JSONValue
    /// `path`, `bool`, `string`, `template`, `choice`, `shortcut` or `paths`.
    public var type: String
    public var choices: [String]?
    public var description: String
    /// Whether `settings set` can change it.
    public var writable: Bool

    public init(key: String, value: JSONValue, type: String, choices: [String]?, description: String, writable: Bool) {
        self.key = key
        self.value = value
        self.type = type
        self.choices = choices
        self.description = description
        self.writable = writable
    }
}

public struct SettingParams: Codable, Sendable, Hashable {
    public var key: String?
    /// For `settings set`: the new value, as typed. `true`/`false` for a switch.
    public var value: String?

    public init(key: String?, value: String?) {
        self.key = key
        self.value = value
    }
}

// MARK: - iCloud Photos

/// Which assets of the Photos library a command acts on. Everything set narrows it.
public struct PhotosQuery: Codable, Sendable, Hashable {
    /// Local identifiers, as `photos list` prints them.
    public var ids: [String]
    /// Taken on or after this day (`yyyy-MM-dd`), by this Mac's calendar.
    public var from: String?
    /// Taken on or before this day.
    public var to: String?
    /// `photo` or `video`.
    public var media: String?
    /// `notImported`, `imported`, `onBothDrives`, `waitingForBackup`, `withoutBackup` or
    /// `exports`.
    public var archive: String?
    public var favorites: Bool
    /// The file name it was taken with, e.g. `IMG_1234` or `IMG_1234.HEIC`; `*` and `?` work.
    public var name: String?
    public var oldestFirst: Bool
    public var limit: Int?
    public var offset: Int?

    public init(
        ids: [String] = [], from: String? = nil, to: String? = nil, media: String? = nil, archive: String? = nil,
        favorites: Bool = false, name: String? = nil, oldestFirst: Bool = false, limit: Int? = nil, offset: Int? = nil
    ) {
        self.ids = ids
        self.from = from
        self.to = to
        self.media = media
        self.archive = archive
        self.favorites = favorites
        self.name = name
        self.oldestFirst = oldestFirst
        self.limit = limit
        self.offset = offset
    }

    /// Whether it picks out particular assets — by id, date, name or a count — rather than
    /// a kind of asset across the whole library. An edit has to.
    public var picksAssets: Bool {
        !ids.isEmpty || from != nil || to != nil || name != nil || limit != nil
    }

    /// Whether it narrows the library at all. An import, a removal check or a removal can go
    /// by what the archive holds — everything not imported yet — but not by nothing.
    public var isNarrowed: Bool {
        picksAssets || archive != nil
    }
}

/// What the archive holds of an asset.
public struct PhotosArchiveInfo: Codable, Sendable, Hashable {
    /// `notImported`, `partial`, `imported` (no backup), `waitingForBackup` or
    /// `onBothDrives` — or `export`: not imported, and not to be, because it's an export of a
    /// photo the archive has (`export` says which).
    public var status: String
    /// Originals in the import folder: `photo`, `alternatePhoto`, `video`, `liveMovie`.
    public var kinds: [String]
    /// Of those, verified at the backup.
    public var backedUp: [String]
    public var removedAt: Date?
    /// For an export, what it was made from.
    public var export: PhotosExportInfo?

    public init(status: String, kinds: [String], backedUp: [String], removedAt: Date?, export: PhotosExportInfo? = nil) {
        self.status = status
        self.kinds = kinds
        self.backedUp = backedUp
        self.removedAt = removedAt
        self.export = export
    }
}

/// What an export was made from — a Lightroom export's source — and where the archive has it.
public struct PhotosExportInfo: Codable, Sendable, Hashable {
    /// The file it was made from, e.g. `DSCF7242.RAF`.
    public var source: String
    /// When the source was taken, by the camera's clock: `2026-09-27 20:07:21`.
    public var captured: String?
    /// What made it, e.g. `Adobe Photoshop Lightroom Classic 15.5.1 (Macintosh)`.
    public var software: String?
    /// Where the source was found, the import folder's copy first.
    public var paths: [String]
    public var foundAt: Date
    /// Its own name in Photos.
    public var filename: String?
    /// For an export edited again — in Lightroom mobile, saved to the camera roll — the
    /// export it was made from, by asset id.
    public var derivedFrom: String?
    /// The exports edited again from it, by asset id.
    public var editedAgainAs: [String]

    public init(_ record: PhotosExportRecord, derivedFrom: String? = nil, editedAgainAs: [String] = []) {
        source = record.sourceName
        captured = record.sourceCapture
        software = record.software
        paths = record.sourcePaths
        foundAt = record.foundAt
        filename = record.fileName
        self.derivedFrom = derivedFrom
        self.editedAgainAs = editedAgainAs
    }
}

/// An asset `photos find-exports` found to be an export.
public struct PhotosExportFoundInfo: Codable, Sendable, Hashable {
    public var id: String
    /// Its own name in Photos, e.g. `DSCF7242.jpg`.
    public var filename: String?
    public var export: PhotosExportInfo

    public init(id: String, filename: String?, export: PhotosExportInfo) {
        self.id = id
        self.filename = filename
        self.export = export
    }
}

/// An export whose source isn't in the archive: it's imported like any photo.
public struct PhotosExportUnmatchedInfo: Codable, Sendable, Hashable {
    public var id: String
    public var filename: String
    /// The file it names as its source.
    public var source: String
    public var captured: String?

    public init(id: String, filename: String, source: String, captured: String?) {
        self.id = id
        self.filename = filename
        self.source = source
        self.captured = captured
    }
}

public struct PhotosFindExportsResult: Codable, Sendable, Hashable {
    /// Assets matched.
    public var matched: Int
    /// Of those, the ones read: single stills that aren't imported or known exports.
    public var checked: Int
    /// Exports of photos in the archive, now linked to them.
    public var found: [PhotosExportFoundInfo]
    public var unmatched: [PhotosExportUnmatchedInfo]
    public var failures: [FailureInfo]
    public var cancelled: Bool

    public init(
        matched: Int, checked: Int, found: [PhotosExportFoundInfo], unmatched: [PhotosExportUnmatchedInfo],
        failures: [FailureInfo], cancelled: Bool
    ) {
        self.matched = matched
        self.checked = checked
        self.found = found
        self.unmatched = unmatched
        self.failures = failures
        self.cancelled = cancelled
    }
}

public struct CoordinateInfo: Codable, Sendable, Hashable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct PhotosAssetInfo: Codable, Sendable, Hashable {
    /// Its local identifier: what every `photos` command takes.
    public var id: String
    /// The name it was taken with.
    public var filename: String?
    /// An instant: PhotoKit has no wall clock.
    public var created: Date?
    /// `photo` or `video`.
    public var media: String
    /// `live`, `raw`, `panorama`, `hdr`, `screenshot`, `portrait`, `slomo`, `timelapse`,
    /// `cinematic`.
    public var subtypes: [String]
    public var favorite: Bool
    public var width: Int
    public var height: Int
    /// Seconds, for a video.
    public var duration: Double?
    public var archive: PhotosArchiveInfo

    public init(
        id: String, filename: String?, created: Date?, media: String, subtypes: [String], favorite: Bool,
        width: Int, height: Int, duration: Double?, archive: PhotosArchiveInfo
    ) {
        self.id = id
        self.filename = filename
        self.created = created
        self.media = media
        self.subtypes = subtypes
        self.favorite = favorite
        self.width = width
        self.height = height
        self.duration = duration
        self.archive = archive
    }
}

public struct PhotosListResult: Codable, Sendable, Hashable {
    /// How many matched, before `limit` and `offset`.
    public var total: Int
    public var assets: [PhotosAssetInfo]

    public init(total: Int, assets: [PhotosAssetInfo]) {
        self.total = total
        self.assets = assets
    }
}

/// An asset's details: what the inspector shows and edits.
public struct PhotosMetadataInfo: Codable, Sendable, Hashable {
    public var id: String
    public var caption: String
    public var keywords: [String]
    /// 0 for none, up to 5.
    public var rating: Int
    public var favorite: Bool
    public var date: Date?
    public var location: CoordinateInfo?
    /// Whether Photos lets its details change. A shared asset may not.
    public var editable: Bool

    public init(
        id: String, caption: String, keywords: [String], rating: Int, favorite: Bool, date: Date?,
        location: CoordinateInfo?, editable: Bool
    ) {
        self.id = id
        self.caption = caption
        self.keywords = keywords
        self.rating = rating
        self.favorite = favorite
        self.date = date
        self.location = location
        self.editable = editable
    }
}

public struct PhotosOriginalInfo: Codable, Sendable, Hashable {
    /// `photo`, `alternatePhoto`, `video` or `liveMovie`.
    public var kind: String
    public var filename: String
    /// Nil before macOS 27.
    public var size: Int64?
    public var isRaw: Bool

    public init(_ resource: PhotosResource) {
        kind = resource.kind.rawValue
        filename = resource.filename
        size = resource.size
        isRaw = resource.isRaw
    }
}

public struct PhotosArchivedFileInfo: Codable, Sendable, Hashable {
    public var kind: String
    public var file: ImportedFileInfo

    public init(_ archived: PhotosArchivedFile) {
        kind = archived.kind.rawValue
        file = ImportedFileInfo(archived.file)
    }
}

public struct PhotosAssetDetail: Codable, Sendable, Hashable {
    public var asset: PhotosAssetInfo
    public var details: PhotosMetadataInfo
    /// What Photos holds of it: the originals the app copies.
    public var originals: [PhotosOriginalInfo]
    /// Edited in Photos: the archive keeps the original, not the edit.
    public var edited: Bool
    /// Where the archive's copies are, as the import history has them.
    public var archived: [PhotosArchivedFileInfo]

    public init(
        asset: PhotosAssetInfo, details: PhotosMetadataInfo, originals: [PhotosOriginalInfo], edited: Bool,
        archived: [PhotosArchivedFileInfo]
    ) {
        self.asset = asset
        self.details = details
        self.originals = originals
        self.edited = edited
        self.archived = archived
    }
}

public struct PhotosStatusResult: Codable, Sendable, Hashable {
    /// `authorized`, `limited`, `denied`, `restricted` or `notDetermined`.
    public var access: String
    public var photos: Int?
    public var videos: Int?
    /// Assets with anything in the archive, by the import history.
    public var archived: Int
    public var onBothDrives: Int
    public var activity: PhotosActivityInfo

    public init(access: String, photos: Int?, videos: Int?, archived: Int, onBothDrives: Int, activity: PhotosActivityInfo) {
        self.access = access
        self.photos = photos
        self.videos = videos
        self.archived = archived
        self.onBothDrives = onBothDrives
        self.activity = activity
    }
}

public struct PhotosActivityInfo: Codable, Sendable, Hashable {
    /// `ready`, `preparing`, `importing` or `finished`.
    public var importPhase: String
    public var progress: JobProgress?
    /// Whether the removal sheet is open in the app.
    public var removalOpen: Bool

    public init(importPhase: String, progress: JobProgress?, removalOpen: Bool) {
        self.importPhase = importPhase
        self.progress = progress
        self.removalOpen = removalOpen
    }
}

/// Changes to assets' details. Only what's set changes.
public struct PhotosEditParams: Codable, Sendable, Hashable {
    public var query: PhotosQuery
    /// Empty clears it.
    public var caption: String?
    public var addKeywords: [String]
    public var removeKeywords: [String]
    /// 0 to 5.
    public var rating: Int?
    public var favorite: Bool?
    /// An exact date and time, for one asset only.
    public var date: Date?
    /// Seconds to move every date by, keeping their spacing.
    public var shift: Double?
    public var location: CoordinateInfo?
    public var clearLocation: Bool

    public init(
        query: PhotosQuery, caption: String? = nil, addKeywords: [String] = [], removeKeywords: [String] = [],
        rating: Int? = nil, favorite: Bool? = nil, date: Date? = nil, shift: Double? = nil,
        location: CoordinateInfo? = nil, clearLocation: Bool = false
    ) {
        self.query = query
        self.caption = caption
        self.addKeywords = addKeywords
        self.removeKeywords = removeKeywords
        self.rating = rating
        self.favorite = favorite
        self.date = date
        self.shift = shift
        self.location = location
        self.clearLocation = clearLocation
    }

    public var hasChanges: Bool {
        caption != nil || !addKeywords.isEmpty || !removeKeywords.isEmpty || rating != nil || favorite != nil
            || date != nil || shift != nil || location != nil || clearLocation
    }
}

public struct PhotosEditResult: Codable, Sendable, Hashable {
    /// A development build without `-debugAllowPhotoEdits`: logged, not written.
    public var dryRun: Bool
    /// Assets that changed.
    public var changed: Int
    /// Ids Photos doesn't let change.
    public var notEditable: [String]
    /// Every asset's details before, so a change can be put back.
    public var before: [PhotosMetadataInfo]
    /// As Photos has them now: what took, even when part of the change didn't.
    public var after: [PhotosMetadataInfo]
    /// What Photos refused, if it refused anything.
    public var error: String?

    public init(
        dryRun: Bool, changed: Int, notEditable: [String], before: [PhotosMetadataInfo], after: [PhotosMetadataInfo],
        error: String? = nil
    ) {
        self.dryRun = dryRun
        self.changed = changed
        self.notEditable = notEditable
        self.before = before
        self.after = after
        self.error = error
    }
}

public struct PhotosImportSummary: Codable, Sendable, Hashable {
    /// Assets matched.
    public var matched: Int
    /// Of those, assets with anything to import or back up.
    public var importable: Int
    /// Of those matched, exports of photos in the archive already known, which aren't
    /// imported. The import finds more as it goes: `report.exports`.
    public var exports: Int
    public var report: ImportReportInfo?

    public init(matched: Int, importable: Int, exports: Int = 0, report: ImportReportInfo?) {
        self.matched = matched
        self.importable = importable
        self.exports = exports
        self.report = report
    }
}

public struct RemovalItemInfo: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    /// Why it stays; parts that removing it loses, for `leftOut`.
    public var reason: String?
    public var verdict: String?
    public var parts: [String]?

    public init(id: String, name: String, reason: String? = nil, verdict: String? = nil, parts: [String]? = nil) {
        self.id = id
        self.name = name
        self.reason = reason
        self.verdict = verdict
        self.parts = parts
    }
}

/// What removing assets from iCloud Photos would do, from a fresh look at both drives.
public struct RemovalReviewInfo: Codable, Sendable, Hashable {
    /// Every original verified on both drives, there now, at the size Photos has.
    public var safe: [RemovalItemInfo]
    /// Safe but for a part left out on purpose — a Live Photo's movie, a RAW pair's HEIC —
    /// which removing it loses. Only with "Also remove" ticked.
    public var leftOut: [RemovalItemInfo]
    /// Staying, and why.
    public var skipped: [RemovalItemInfo]
    /// Of those that could go, edited in Photos: the edits aren't in the archive.
    public var edited: [String]

    public init(safe: [RemovalItemInfo], leftOut: [RemovalItemInfo], skipped: [RemovalItemInfo], edited: [String]) {
        self.safe = safe
        self.leftOut = leftOut
        self.skipped = skipped
        self.edited = edited
    }
}

public struct RemovalResult: Codable, Sendable, Hashable {
    /// `removed`, `dryRun`, `nothingSafe`, `cancelled` or `failed`.
    public var outcome: String
    /// Moved to Recently Deleted, on every device, for 30 days.
    public var removed: [String]
    public var review: RemovalReviewInfo
    public var message: String?

    public init(outcome: String, removed: [String], review: RemovalReviewInfo, message: String?) {
        self.outcome = outcome
        self.removed = removed
        self.review = review
        self.message = message
    }
}

// MARK: - Core types, as the command line names them

extension Existing {
    var name: String {
        switch self {
        case .absent: "absent"
        case .sameSize: "sameSize"
        case .different: "different"
        }
    }
}

extension CaptureTime {
    /// `2026-09-25 14:03:07`: the camera's clock, no time zone.
    public var isoText: String {
        String(format: "%04d-%02d-%02d %02d:%02d:%02d", year, month, day, hour, minute, second)
    }
}

extension DayKey {
    /// Reads `yyyy-MM-dd`.
    public init?(text: String) {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]), parts[0] > 1800 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }
}
