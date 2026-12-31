import AppKit
import Foundation
import IOKit.ps
import Observation
import PhotoLibrarianCore
import Synchronization

/// Looks at what's in the library's photos, in the background (`AnalysisPass`): after each
/// scan, and when asked. Vision's pass, then — with a model to find photos by a description —
/// the one that makes their vectors. One pass at a time, one photo at a time, resting as long as it works,
/// and not while something imports or copies, a scan reads the drives, the Mac's hot or it's
/// saving power.
///
/// On its own it also makes the thumbnails those passes wait for (`ThumbnailPass`), a batch at a
/// time with both passes after each, so photos can be found as it goes. That reads originals, so it
/// waits as well while the Mac's on battery and while someone's using the app.
@MainActor @Observable
final class PhotoAnalysisModel {
    private(set) var isRunning = false
    /// How far the pass is, or making thumbnails; nil until it knows how much there is to do.
    private(set) var progress: AnalysisPass.Progress?
    /// It's making thumbnails now, not looking at them.
    private(set) var isMakingThumbnails = false
    /// Why it's waiting; nil when it isn't.
    private(set) var pause: PassConditions.Pause?
    private(set) var lastReport: AnalysisPass.Report?
    /// What the pass for finding photos by a description did.
    private(set) var lastSearchReport: AnalysisPass.Report?
    /// What the last round of making thumbnails did.
    private(set) var lastThumbnailReport: ThumbnailPass.Report?
    /// Why the last pass couldn't be made at all: the index couldn't be read.
    @ObservationIgnored private var lastError: (any Error)?

    /// Whether something else needs the drives or the Mac more.
    @ObservationIgnored var isBusy: @MainActor () -> Bool = { false }
    /// Whether a mirror's reading the drives, if only to compare.
    @ObservationIgnored var isReadingDrives: @MainActor () -> Bool = { false }
    /// There are new results to show: now and then while it runs, and when it ends.
    @ObservationIgnored var onResults: @MainActor () -> Void = {}

    /// How many thumbnails are made before both passes look at them. Each round goes through the whole
    /// index a few times, so not too few.
    private static let batch = 500

    @ObservationIgnored private let index: LibraryIndex?
    @ObservationIgnored private let settings: ImportSettings
    /// Makes the photos' vectors; nil until there's a model.
    @ObservationIgnored var encoder: (any PhotoEncoder)?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What to go through on its own, next.
    @ObservationIgnored private var next: [String]?
    /// Passes someone's waiting for, which go first.
    @ObservationIgnored private var asked: [(roots: [String], done: CheckedContinuation<Void, Never>)] = []

    init(index: LibraryIndex?, settings: ImportSettings) {
        self.index = index
        self.settings = settings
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

    /// Makes what the two wait for.
    private func thumbnailPass() async -> ThumbnailPass? {
        guard let cache = await ThumbnailLoader.shared.diskCache() else { return nil }
        let passes = [await pass(), await searchPass()].compactMap(\.self)
        return passes.isEmpty ? nil : ThumbnailPass(passes: passes, cache: cache, budget: ThumbnailLoader.budget)
    }

    /// Looks at what hasn't been looked at, unless it's switched off. One that's under way starts
    /// over soon: what a scan just found isn't in its list.
    func startOnItsOwn(under roots: [String]) {
        guard settings.analysePhotos else { return }
        next = roots
        go()
    }

    private func go() {
        guard task == nil else { return }
        isRunning = true
        task = Task(priority: .background) {
            while !Task.isCancelled {
                if !asked.isEmpty {
                    let (roots, done) = asked.removeFirst()
                    _ = await run(under: roots, makingThumbnails: false)
                    done.resume()
                } else if let roots = next {
                    next = nil
                    let isDone = await run(under: roots, makingThumbnails: settings.makeThumbnails)
                    if !isDone, next == nil, !Task.isCancelled { next = roots }
                } else {
                    break
                }
            }
            for (_, done) in asked { done.resume() }
            asked = []
            task = nil
            isRunning = false
            // Switched off and on again before this had stopped.
            if next != nil { go() }
        }
    }

    /// Stops after the photo in hand. What's been looked at is kept, and the next pass goes on
    /// from there.
    func cancel() {
        next = nil
        task?.cancel()
    }

    /// Runs one and waits for it: for `photolib`. With `everything`, Vision looks at every photo
    /// again; the vectors stay, since the same model would make the same ones. It makes no
    /// thumbnails, which can take hours; making them waits for it, and goes on after. Nil when
    /// there's no index, or no thumbnails on disk.
    func runAndWait(under roots: [String], everything: Bool) async throws -> AnalysisPass.Report? {
        guard let index, await pass() != nil else { return nil }
        if everything { try await Self.markStale(index) }
        // Stopped, but not at its end yet: one that's asked for now is for after it.
        if task?.isCancelled == true { await task?.value }
        await withCheckedContinuation { done in
            asked.append((roots, done))
            go()
        }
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

    func thumbnailCoverage(under roots: [String]) async throws -> ThumbnailPass.Coverage? {
        try await thumbnailPass()?.coverage(under: roots)
    }

    /// Looks at one photo now, from its cached thumbnail; nil when it has none.
    func analyseNow(_ item: LibraryItem) async throws -> FeaturePrint? {
        try await pass()?.analyseNow(item)
    }

    /// Both passes, and with `makingThumbnails` a batch of thumbnails and both again, until there's
    /// none to make. False when it stopped for something that goes first.
    private func run(under roots: [String], makingThumbnails: Bool) async -> Bool {
        guard let pass = await pass() else { return true }
        let thumbnailPass = makingThumbnails ? await thumbnailPass() : nil
        lastError = nil
        lastSearchReport = nil
        let shown = ProgressThrottle<AnalysisPass.Progress>(every: .milliseconds(500)) { [weak self] progress in
            guard let self, self.isRunning, !self.isMakingThumbnails else { return }
            self.progress = progress
        }
        let shownMade = ProgressThrottle<AnalysisPass.Progress>(every: .milliseconds(500)) { [weak self] progress in
            guard let self, self.isMakingThumbnails else { return }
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
            pause = nil
            isMakingThumbnails = false
        }
        var looking = Looking()
        var searching = Looking()
        do {
            try await look(pass, under: roots, &looking, shown: shown)
            lastReport = looking.report
            // Asked for only now: the model may have come while Vision was at it.
            let searchPass = await searchPass()
            if let searchPass, !Task.isCancelled {
                try await look(searchPass, under: roots, &searching, shown: shown)
                lastSearchReport = searching.report
            }
            if looking.report.analysed + searching.report.analysed > 0 { onResults() }

            guard let thumbnailPass, !Task.isCancelled else { return true }
            let missing = try await thumbnailPass.coverage(under: roots).missing
            guard missing > 0 else { return true }
            var made = 0
            while !Task.isCancelled {
                let before = made
                isMakingThumbnails = true
                progress = AnalysisPass.Progress(done: min(made, missing), total: missing)
                let report = try await thumbnailPass.run(under: roots, limit: Self.batch, hold: { [weak self] in
                    await self?.mayReadOriginals() ?? false
                }, progress: { count in
                    Task { @MainActor in shownMade.send(AnalysisPass.Progress(done: min(before + count, missing), total: missing)) }
                })
                lastThumbnailReport = report
                made += report.made
                isMakingThumbnails = false
                progress = nil
                let analysed = looking.report.analysed + searching.report.analysed
                try await look(pass, under: roots, &looking, shown: shown)
                lastReport = looking.report
                if let searchPass, !Task.isCancelled {
                    try await look(searchPass, under: roots, &searching, shown: shown)
                    lastSearchReport = searching.report
                }
                if looking.report.analysed + searching.report.analysed > analysed { onResults() }
                if hasMoreUrgent { return false }
                // Short of a batch, that was all there is: or all there's room for.
                if report.made < Self.batch { break }
            }
        } catch {
            lastError = error
            Log.library.error("Couldn't look at the photos: \(error.localizedDescription, privacy: .public)")
        }
        return true
    }

    /// One pass's part in a run: what it's done in all, and the photos it can't do.
    private struct Looking {
        var report = AnalysisPass.Report()
        var failed = Set<String>()
    }

    private func look(
        _ pass: AnalysisPass, under roots: [String], _ looking: inout Looking, shown: ProgressThrottle<AnalysisPass.Progress>
    ) async throws {
        guard !looking.report.gaveUp else { return }
        let failed = Mutex(looking.failed)
        let report = try await pass.run(under: roots, skipping: looking.failed, hold: { [weak self] in
            await self?.waitUntilFree()
        }, progress: { progress in
            Task { @MainActor in shown.send(progress) }
        }, failed: { photo in
            failed.withLock { _ = $0.insert(photo) }
        })
        looking.failed = failed.withLock { $0 }
        looking.report.analysed += report.analysed
        looking.report.failed += report.failed
        looking.report.waiting = report.waiting
        looking.report.cancelled = report.cancelled
        looking.report.gaveUp = report.gaveUp
    }

    // MARK: Giving way

    /// Someone's waiting for a pass, or a scan found more.
    private var hasMoreUrgent: Bool { !asked.isEmpty || next != nil }

    private func waitUntilFree() async {
        while let pause = conditions.pause(readingOriginals: false), !Task.isCancelled {
            self.pause = pause
            try? await Task.sleep(for: .seconds(10))
        }
        goesOn()
    }

    /// Told to the views only when it's news.
    private func goesOn() {
        if pause != nil { pause = nil }
    }

    /// Waits until an original may be read; false when something else goes first.
    private func mayReadOriginals() async -> Bool {
        while !hasMoreUrgent, !Task.isCancelled {
            guard let pause = conditions.pause(readingOriginals: true) else {
                goesOn()
                return true
            }
            self.pause = pause
            try? await Task.sleep(for: .seconds(5))
        }
        goesOn()
        return false
    }

    private var conditions: PassConditions {
        let process = ProcessInfo.processInfo
        var conditions = PassConditions()
        conditions.isBusy = isBusy() || (isMakingThumbnails && isReadingDrives())
        conditions.isHot = process.thermalState == .serious || process.thermalState == .critical
        conditions.isInLowPowerMode = process.isLowPowerModeEnabled
        conditions.isOnBattery = Self.isOnBattery
        conditions.isInUse = Self.isInUse
        return conditions
    }

    private static var isOnBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
        else { return false }
        return source as String == kIOPSBatteryPowerValue
    }

    /// The app's in front, and the keyboard or mouse was used in the last minute.
    private static var isInUse: Bool {
        guard NSApp.isActive, let any = CGEventType(rawValue: ~0) else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) < 60
    }
}
