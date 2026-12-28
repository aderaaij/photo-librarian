import Foundation
import Observation
import Photos
import PhotoLibrarianCore

/// Importing from iCloud Photos into the archive, and what the archive already holds of
/// each photo.
///
/// Imports go to the import folder with the camera layout, so a phone photo taken on
/// 4 August 2025 lands in `2025/08/04` next to that day's camera photos, and is backed up
/// the same way (`PhotosImporter`).
@MainActor @Observable
final class PhotosImportModel {
    enum Phase: Equatable {
        case ready
        /// Reading which originals the picked assets have.
        case preparing
        case importing
        case finished
    }

    private(set) var phase: Phase = .ready
    /// What the archive holds of each asset, by local identifier, as the import history has
    /// it. An index, not the truth: removal looks at the drives themselves.
    private(set) var archive: [String: PhotosArchiveState] = [:]
    /// Assets that are exports of photos in the archive — a Lightroom export sent to the
    /// phone — by local identifier. Not imported: the archive has what they were made from.
    private(set) var exports: [String: PhotosExportRecord] = [:]
    /// How the exports relate: each original's, and an export edited again's parent.
    private(set) var family = ExportFamily()
    private(set) var progress: ImportProgress?
    private(set) var report: ImportReport?

    let settings: ImportSettings
    let store: LibraryStore?
    /// After an import: the history and the destinations are worth reading again.
    @ObservationIgnored var onImported: (@MainActor () -> Void)?
    /// Whenever `archive` changes.
    @ObservationIgnored var onArchiveChanged: (@MainActor () -> Void)?
    /// The import running: its report, or nil when it was cancelled before copying.
    @ObservationIgnored private var task: Task<ImportReport?, Never>?

    init(settings: ImportSettings, store: LibraryStore?) {
        self.settings = settings
        self.store = store
    }

    var isBusy: Bool { phase == .preparing || phase == .importing }

    // MARK: What's in the archive

    func reloadArchive() {
        Task { await loadArchive() }
    }

    /// Reads what the archive holds now, and returns once it has.
    func loadArchive() async {
        guard let store else { return }
        let (read, readExports) = await Self.readArchive(store)
        guard read != archive || readExports != exports else { return }
        archive = read
        if readExports != exports { family = ExportFamily(readExports) }
        exports = readExports
        onArchiveChanged?()
    }

    @concurrent
    nonisolated static func readArchive(_ store: LibraryStore) async -> ([String: PhotosArchiveState], [String: PhotosExportRecord]) {
        do {
            return (try store.photosArchive(), try store.photosExports())
        } catch {
            Log.store.error("Couldn't read what's imported from Photos: \(error.localizedDescription, privacy: .public)")
            return ([:], [:])
        }
    }

    /// Whether that part of the asset is in the archive: the photo or video — a pair's
    /// RAW — or the picture a pair's app rendered, or a Live Photo's movie.
    func isArchived(_ id: String, part: PhotosPick.Part) -> Bool {
        archive[id]?.has(part) ?? false
    }

    /// Which part of an asset an original the archive holds is.
    func part(of kind: PhotosResource.Kind, in state: PhotosArchiveState) -> PhotosPick.Part {
        if kind == .liveMovie { return .liveMovie }
        return state.isRawPair && kind.isStill && !state.rawKinds.contains(kind) ? .rendered : .main
    }

    /// The picks an import would copy: what isn't in the archive yet — and, once there's a
    /// backup to make, what's there without one. A Live Photo's movie only when movies are
    /// copied at all. Never an export of a photo the archive has.
    func importable(_ picks: Set<PhotosPick>) -> [PhotosPick] {
        // Read once, not once a pick: each read of an observed property is tracked when a
        // view asks, and a selection can run to thousands.
        let backupConfigured = settings.photosBackup != nil
        let copyLiveMovies = settings.copyLiveMovies
        let (archive, exports) = (archive, exports)
        return picks.filter { pick in
            guard pick.part != .liveMovie || copyLiveMovies, exports[pick.assetID] == nil else { return false }
            guard let state = archive[pick.assetID], state.has(pick.part) else { return true }
            guard backupConfigured else { return false }
            return state.withoutBackup.contains { part(of: $0, in: state) == pick.part }
        }
    }

    // MARK: Importing

    /// Copies the picked originals that aren't in the archive yet.
    ///
    /// Returns the import it started, or nil when it didn't: one is running already, or
    /// there's nothing to copy.
    @discardableResult
    func start(_ picks: Set<PhotosPick>) -> Task<ImportReport?, Never>? {
        guard !isBusy, let primary = settings.photosPrimary else { return nil }
        let picks = importable(picks)
        guard !picks.isEmpty else { return nil }
        let backup = settings.photosBackup
        let copyLiveMovies = settings.copyLiveMovies
        let archive = archive
        var importer = PhotosImporter(store: store)
        importer.rolls = RollFolders([settings.primary(for: .film), settings.backup(for: .film)].compactMap { $0 })
        importer.addToLightroom = settings.addImportsToLightroom
        phase = .preparing
        progress = nil
        report = nil
        task = Task {
            // A catch-up of a whole library can take hours; the Mac mustn't sleep on it.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Importing from iCloud Photos"
            )
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let plans = await PhotosResources.plan(
                picks, copyLiveMovies: copyLiveMovies, backupConfigured: backup != nil, archive: archive
            )
            if Task.isCancelled {
                phase = .ready
                return nil
            }
            phase = .importing
            let report = await importer.run(plans, reader: PhotosLibraryReader(), primary: primary, backup: backup) { progress in
                Task { @MainActor in
                    guard self.phase == .importing, self.progress.map(progress.isBehind) != true else { return }
                    self.progress = progress
                }
            }
            self.report = report
            phase = .finished
            reloadArchive()
            onImported?()
            return report
        }
        return task
    }

    /// Stops after the files in flight. Everything already copied stays, verified.
    func cancel() { task?.cancel() }


    /// Back to picking.
    func dismissReport() {
        guard phase == .finished else { return }
        report = nil
        progress = nil
        phase = .ready
    }
}

extension ImportProgress {
    /// Whether this is older than `other`. Downloads side by side report from different
    /// threads, and the reports can arrive out of order.
    func isBehind(_ other: ImportProgress) -> Bool {
        stage == other.stage && (filesDone, bytesDone) < (other.filesDone, other.bytesDone)
    }
}

/// What removing a selection from iCloud Photos would do, once the drives have been looked
/// at: which assets are safe to remove, and why the rest aren't.
struct PhotosRemovalReview: Identifiable {
    struct Skipped: Identifiable {
        let id: String
        /// Its file name, e.g. `IMG_1234.HEIC`.
        let name: String
        let verdict: PhotosRemoval.Verdict
    }

    /// Safe but for parts left out on purpose, which removing it loses.
    struct LeftOut: Identifiable {
        let id: String
        let name: String
        /// What's lost, e.g. "Live Photo movie", "HEIC".
        let parts: [String]
    }

    let id = UUID()
    /// Every copy made is on both drives, verified, and still there, and nothing was left
    /// out.
    let safe: [String]
    /// The same, with parts left out on purpose: removed only when the user says so.
    let leftOut: [LeftOut]
    let skipped: [Skipped]
    /// Of those that could go, the ones edited in Photos: their edits aren't in the archive.
    let edited: Set<String>

    /// What left-out parts there are, e.g. "Live Photo movie or HEIC".
    var leftOutParts: String {
        let parts = Set(leftOut.flatMap(\.parts)).sorted()
        return ListFormatter.localizedString(byJoining: parts).replacingOccurrences(of: " and ", with: " or ")
    }

    /// What confirming removes.
    func removing(includingLeftOut: Bool) -> [String] {
        safe + (includingLeftOut ? leftOut.map(\.id) : [])
    }
}

/// Removing photos from iCloud Photos once they're safely in the archive — the one change
/// to the library that isn't to a photo's details, and the one exception to the one rule.
///
/// Only on the user's action, only after a check of the drives that finds every original of
/// the asset verified on both, and only after the user confirms what the check found.
/// Removed photos go to Recently Deleted, on every device, for 30 days.
@MainActor @Observable
final class PhotosRemovalModel {
    /// The drives are being checked.
    private(set) var isChecking = false
    private(set) var isRemoving = false
    /// Waiting for the user to confirm or cancel.
    private(set) var review: PhotosRemovalReview?
    /// `photolib` opened the sheet, not a click in the window: it says so, and waits a moment
    /// before Remove can be clicked, so a click meant for another app can't land on it.
    private(set) var askedFromCommandLine = false
    /// The last removal Photos refused.
    var error: String?

    /// How a review the sheet showed ended.
    enum Outcome: Sendable {
        /// Removed, and what was.
        case removed([String])
        /// A development build: nothing was removed.
        case dryRun([String])
        case cancelled
        case failed(String)
    }

    let store: LibraryStore?
    /// After a removal: the archive is worth reading again.
    @ObservationIgnored var onRemoved: (@MainActor () -> Void)?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    /// `photolib` waiting for the user to confirm or cancel.
    @ObservationIgnored private var outcomeWaiters: [CheckedContinuation<Outcome, Never>] = []

    init(store: LibraryStore?) {
        self.store = store
    }

    /// Whether the sheet is up: checking, or showing what the check found.
    var isPresented: Bool { isChecking || review != nil }

    /// Checks the drives for `ids`, then shows what removing them would do.
    func begin(_ ids: [String], fromCommandLine: Bool = false) {
        guard !isPresented, !isRemoving, let store, !ids.isEmpty else { return }
        askedFromCommandLine = fromCommandLine
        isChecking = true
        error = nil
        checkTask = Task {
            let found = await Self.check(ids, store: store)
            guard !Task.isCancelled else { return }
            review = found
            isChecking = false
            #if DEBUG
            DebugPhotosRemoval.confirmIfRequested(self)
            #endif
        }
    }

    /// Cancel: nothing is removed.
    func dismiss() {
        checkTask?.cancel()
        isChecking = false
        review = nil
        // The sheet closing as a confirmed removal starts isn't the user cancelling.
        if !isRemoving { finish(.cancelled) }
    }

    /// For `photolib`: checks the drives for `ids` and shows the sheet, then waits for the
    /// user. Nothing is removed without them.
    func reviewAndWait(_ ids: [String]) async -> Outcome {
        guard !isPresented, !isRemoving else { return .failed("The removal sheet is already open in Photo Librarian.") }
        begin(ids, fromCommandLine: true)
        guard isPresented else { return .failed("Nothing to check.") }
        return await withCheckedContinuation { outcomeWaiters.append($0) }
    }

    private func finish(_ outcome: Outcome) {
        let waiters = outcomeWaiters
        outcomeWaiters = []
        waiters.forEach { $0.resume(returning: outcome) }
    }

    @concurrent
    nonisolated static func check(_ ids: [String], store: LibraryStore) async -> PhotosRemovalReview {
        let originals = await PhotoKitReads.run {
            var originals: [String: PhotosOriginals] = [:]
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
                originals[asset.localIdentifier] = PhotosResources.originals(of: asset)
            }
            return originals
        }
        let archived = (try? store.photosFiles(for: ids)) ?? [:]
        let candidates = ids.compactMap { id -> PhotosRemoval.Candidate? in
            guard let asset = originals[id] else { return nil }
            return PhotosRemoval.Candidate(
                id: id,
                originals: Set(asset.resources.map(\.kind)),
                hasUnrecognised: asset.hasUnrecognised,
                archived: archived[id] ?? [],
                sizes: Dictionary(asset.resources.compactMap { resource in resource.size.map { (resource.kind, $0) } }) { first, _ in first },
                rawKinds: Set(asset.resources.filter(\.isRaw).map(\.kind))
            )
        }
        let verdicts = await PhotosRemoval.check(candidates)
        var safe: [String] = []
        var leftOut: [PhotosRemovalReview.LeftOut] = []
        var skipped: [PhotosRemovalReview.Skipped] = []
        for id in ids {
            guard let verdict = verdicts[id], let resources = originals[id]?.resources else { continue }
            // Named by what's kept: a pair's RAW, not the picture rendered from it.
            let name = (resources.first(where: \.isRaw) ?? resources.first)?.filename ?? id
            switch verdict {
            case .safe:
                safe.append(id)
            case .leftOut(let kinds):
                let parts = resources.filter { kinds.contains($0.kind) }.map { resource in
                    resource.kind == .liveMovie ? "Live Photo movie" : (resource.filename as NSString).pathExtension.uppercased()
                }
                leftOut.append(PhotosRemovalReview.LeftOut(id: id, name: name, parts: parts))
            default:
                skipped.append(PhotosRemovalReview.Skipped(id: id, name: name, verdict: verdict))
            }
        }
        let candidatesToGo = Set(safe + leftOut.map(\.id))
        return PhotosRemovalReview(
            safe: safe,
            leftOut: leftOut,
            skipped: skipped,
            edited: candidatesToGo.filter { originals[$0]?.hasEdits == true }
        )
    }

    /// Removes what the review found safe — with what was left out on purpose, if the user
    /// said so — and is still safe now: the drives are checked again first, since the sheet
    /// may have sat open while one was unplugged.
    func confirm(includingLeftOut: Bool) {
        guard let review, !isRemoving, let store else { return }
        let chosen = review.removing(includingLeftOut: includingLeftOut)
        guard !chosen.isEmpty else { return }
        self.review = nil
        isRemoving = true
        Task {
            let again = await Self.check(chosen, store: store)
            let stillOK = Set(again.removing(includingLeftOut: includingLeftOut))
            let safe = chosen.filter(stillOK.contains)
            if safe.count < chosen.count {
                Log.photos.notice("\(chosen.count - safe.count) assets were no longer safe to remove; they stay")
                error = "^[\(chosen.count - safe.count) item](inflect: true) stayed: \(again.skipped.first.map { $0.verdict.reason(backup: "the backup drive") } ?? "no longer safe to remove")."
            }
            var outcome = Outcome.removed([])
            do {
                if !safe.isEmpty {
                    if try await PhotosEditor.remove(safe) {
                        outcome = .removed(safe)
                        do { try store.markRemovedFromPhotos(safe) } catch {
                            Log.store.error("Couldn't record removal: \(error.localizedDescription, privacy: .public)")
                        }
                    } else {
                        outcome = .dryRun(safe)
                    }
                }
            } catch {
                Log.photos.error("Photos refused to remove \(safe.count) assets: \(error.localizedDescription, privacy: .public)")
                self.error = error.localizedDescription
                outcome = .failed(error.localizedDescription)
            }
            isRemoving = false
            finish(outcome)
            onRemoved?()
        }
    }
}

extension PhotosRemoval.Verdict {
    /// Why an asset stays, for the removal sheet.
    func reason(backup: String) -> String {
        switch self {
        case .safe: "Safe to remove"
        case .notImported: "Not imported"
        case .missing(.alternatePhoto): "Its RAW isn't imported"
        case .missing: "The photo itself isn't imported"
        case .leftOut: "Part of it wasn't imported"
        case .unrecognised: "It has a kind of original Photo Librarian doesn't copy"
        case .differs: "The copy isn't the size Photos has for it"
        case .noBackup: "Imported without a backup. Choose a Backup folder in Settings, then Import it again to back it up"
        case .waitingForBackup: "Waiting for its backup to \(backup)"
        case .fileGone(let path):
            URL(filePath: path).driveName == "This Mac"
                ? "Not found at \(path)"
                : "Not found at \(path) — is \(URL(filePath: path).driveName) connected?"
        }
    }
}

extension PhotosArchiveState {
    /// Whether that part of the asset is here: the photo or video — a pair's RAW — or the
    /// picture a pair's app rendered, or a Live Photo's movie.
    func has(_ part: PhotosPick.Part) -> Bool {
        switch part {
        case .main: hasMain
        case .rendered: hasRendered
        case .liveMovie: hasLiveMovie
        }
    }
}
