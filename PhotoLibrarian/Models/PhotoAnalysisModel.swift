import Foundation
import Observation
import PhotoLibrarianCore

/// Looks at what's in the library's photos, in the background (`AnalysisPass`): after each
/// scan, and when asked. Vision's pass, then — with a model to find photos by a description —
/// the one that makes their vectors. One pass at a time, one photo at a time, resting as long as it works,
/// and not while something imports or copies, a scan reads the drives, the Mac's hot or it's
/// saving power.
@MainActor @Observable
final class PhotoAnalysisModel {
    private(set) var isRunning = false
    /// How far the pass is; nil until it knows how much there is to do.
    private(set) var progress: AnalysisPass.Progress?
    private(set) var lastReport: AnalysisPass.Report?
    /// What the pass for finding photos by a description did.
    private(set) var lastSearchReport: AnalysisPass.Report?
    /// Why the last pass couldn't be made at all: the index couldn't be read.
    @ObservationIgnored private var lastError: (any Error)?

    /// Whether something else needs the drives or the Mac more.
    @ObservationIgnored var isBusy: @MainActor () -> Bool = { false }
    /// There are new results to show: now and then while it runs, and when it ends.
    @ObservationIgnored var onResults: @MainActor () -> Void = {}

    @ObservationIgnored private let index: LibraryIndex?
    @ObservationIgnored private let settings: ImportSettings
    @ObservationIgnored private let encoder: (any PhotoEncoder)?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What to go through next, when a pass is asked for while one runs.
    @ObservationIgnored private var next: [String]?

    init(index: LibraryIndex?, settings: ImportSettings, encoder: (any PhotoEncoder)?) {
        self.index = index
        self.settings = settings
        self.encoder = encoder
    }

    /// The pass, when there's an index and a thumbnail cache on disk to read. A development
    /// build has the cache only with `-thumbnailCachePath`, so it never reads the user's.
    private func pass() async -> AnalysisPass? {
        guard let index, let cache = await ThumbnailLoader.shared.diskCache() else { return nil }
        return AnalysisPass(index: index, cache: cache)
    }

    /// The pass for finding photos by a description, when there's a model for it.
    private func searchPass() async -> AnalysisPass? {
        guard let index, let encoder, let cache = await ThumbnailLoader.shared.diskCache() else { return nil }
        return AnalysisPass(index: index, cache: cache, encoder: encoder)
    }

    /// Looks at what hasn't been looked at, unless it's switched off.
    func startOnItsOwn(under roots: [String]) {
        guard settings.analysePhotos else { return }
        start(under: roots)
    }

    /// Starts a pass, or has one follow the one that's running: what a scan just found isn't
    /// in the running one's list.
    func start(under roots: [String]) {
        guard task == nil else {
            next = roots
            return
        }
        isRunning = true
        task = Task(priority: .background) {
            var roots = roots
            while true {
                next = nil
                await run(under: roots)
                guard let following = next, !Task.isCancelled else { break }
                roots = following
            }
            next = nil
            task = nil
            isRunning = false
        }
    }

    /// Stops after the photo in hand. What's been looked at is kept, and the next pass goes on
    /// from there.
    func cancel() {
        next = nil
        task?.cancel()
    }

    /// Runs one and waits for it: for `photolib`. With `everything`, Vision looks at every photo
    /// again; the vectors stay, since the same model would make the same ones. Nil when there's no index, or no thumbnails on disk.
    func runAndWait(under roots: [String], everything: Bool) async throws -> AnalysisPass.Report? {
        guard let index, await pass() != nil else { return nil }
        if everything { try await Self.markStale(index) }
        start(under: roots)
        await task?.value
        if let lastError { throw lastError }
        return lastReport
    }

    /// Off the main actor: it waits its turn to write.
    @concurrent
    nonisolated private static func markStale(_ index: LibraryIndex) async throws {
        try index.markAnalysesStale()
    }

    func coverage(under roots: [String]) async throws -> AnalysisPass.Coverage? {
        try await pass()?.coverage(under: roots)
    }

    func searchCoverage(under roots: [String]) async throws -> AnalysisPass.Coverage? {
        try await searchPass()?.coverage(under: roots)
    }

    /// Looks at one photo now, from its cached thumbnail; nil when it has none.
    func analyseNow(_ item: LibraryItem) async throws -> FeaturePrint? {
        try await pass()?.analyseNow(item)
    }

    private func run(under roots: [String]) async {
        guard let pass = await pass() else { return }
        let searchPass = await searchPass()
        lastError = nil
        lastSearchReport = nil
        let shown = ProgressThrottle<AnalysisPass.Progress>(every: .milliseconds(500)) { [weak self] progress in
            guard let self, self.isRunning else { return }
            self.progress = progress
        }
        // What's found so far can be searched as it goes; reading the catalog again isn't free.
        let showing = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled { onResults() }
            }
        }
        defer {
            showing.cancel()
            progress = nil
        }
        do {
            let hold: @Sendable () async -> Void = { [weak self] in
                await self?.waitUntilFree()
                await AnalysisPass.untilTheMacIsCool()
            }
            let progress: @Sendable (AnalysisPass.Progress) -> Void = { progress in
                Task { @MainActor in shown.send(progress) }
            }
            let report = try await pass.run(under: roots, hold: hold, progress: progress)
            lastReport = report
            if report.analysed > 0 { onResults() }
            guard let searchPass, !Task.isCancelled else { return }
            let searchReport = try await searchPass.run(under: roots, hold: hold, progress: progress)
            lastSearchReport = searchReport
            if searchReport.analysed > 0 { onResults() }
        } catch {
            lastError = error
            Log.library.error("Couldn't look at the photos: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func waitUntilFree() async {
        while isBusy(), !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10))
        }
    }
}