import Foundation
import PhotoLibrarianCore

/// All Photos: every photo in every location, each once (`LibraryModel`).
extension CommandServer {
    private var library: LibraryModel { app.library }

    func libraryStatus() async throws -> LibraryStatusResult {
        guard let index = library.index else { throw unavailableIndex }
        let state = try await Self.indexState(index)
        let scanned = Dictionary(state.roots.map { ($0.path, $0.scannedAt) }, uniquingKeysWith: { first, _ in first })
        return LibraryStatusResult(
            files: state.counts.files,
            contents: state.counts.contents,
            folders: state.counts.folders,
            locations: library.roots.map { root in
                LibraryLocationInfo(
                    path: root.path, name: root.name, online: library.online.contains(root.path), scannedAt: scanned[root.path]
                )
            },
            scanning: library.isScanning,
            progress: library.scanProgress.map(JobProgress.init),
            lastScannedAt: library.lastScanned,
            lastScan: library.lastReport.map(LibraryScanResult.init),
            lightroom: lightroomStatus,
            analysis: try await analysisInfo()
        )
    }

    // MARK: What's in the photos

    private func analysisInfo() async throws -> LibraryAnalysisInfo? {
        let analysis = library.analysis
        let roots = library.roots.map(\.path)
        guard let coverage = try await analysis.coverage(under: roots) else { return nil }
        var search: LibrarySearchInfo?
        if let model = library.search?.encoder.model, let coverage = try await analysis.searchCoverage(under: roots) {
            search = LibrarySearchInfo(coverage, model: model.id, lastPass: analysis.lastSearchReport)
        }
        let thumbnails = try await analysis.thumbnailCoverage(under: roots).map { coverage in
            LibraryThumbnailsInfo(
                coverage, enabled: settings.analysePhotos && settings.makeThumbnails, running: analysis.isMakingThumbnails,
                paused: analysis.pause, lastPass: analysis.lastThumbnailReport
            )
        }
        return LibraryAnalysisInfo(
            coverage, running: analysis.isRunning, progress: analysisProgress, lastPass: analysis.lastReport,
            search: search, thumbnails: thumbnails
        )
    }

    private var analysisProgress: JobProgress? {
        let analysis = library.analysis
        return analysis.progress.map { progress in
            guard analysis.isMakingThumbnails else { return JobProgress(progress) }
            return JobProgress(
                stage: "thumbnails", done: progress.done, total: progress.total,
                message: "Made \(progress.done) of \(progress.total) thumbnails" + (analysis.pause.map { ", \($0.reason)" } ?? "")
            )
        }
    }

    func libraryAnalyse(_ params: LibraryAnalyseParams) throws -> Outcome<LibraryAnalysisInfo> {
        guard library.index != nil else { throw unavailableIndex }
        let library = library
        let everything = params.everything ?? false
        return .job(JobWork(kind: "library.analyse", title: "Looking at what's in the photos") { job in
            job.onCancel = { library.analysis.cancel() }
            let report = try await self.polling(job, { self.analysisProgress }) {
                try await library.analysis.runAndWait(under: library.roots.map(\.path), everything: everything)
            }
            guard let report, let info = try await self.analysisInfo() else {
                throw CommandError(.unavailable, "There are no thumbnails on disk to look at. A development build needs -thumbnailCachePath.")
            }
            let searchReport = library.analysis.lastSearchReport
            if report.cancelled || searchReport?.cancelled == true || job.isCancelled {
                throw CommandError(.cancelled, "Stopped. What was looked at is kept, and the next pass goes on from there.")
            }
            if let report = [report, searchReport].compactMap(\.self).first(where: \.gaveUp) {
                throw CommandError(.failed, "\(report.failed) photos in a row couldn't be looked at, so it stopped. The next pass tries them again.")
            }
            return info
        })
    }

    func librarySimilar(_ params: LibrarySimilarParams) async throws -> LibrarySimilarResult {
        guard library.index != nil else { throw unavailableIndex }
        let catalog = try await library.currentCatalog()
        guard let item = await Self.item(params.photo, in: catalog) else {
            throw CommandError(.notFound, "No photo “\(params.photo)” in the library. Give an id from `photolib library find --json`, or a copy's path.")
        }
        guard !item.isVideo else { throw CommandError(.invalidArgument, "\(item.name) is a video: only photos are compared.") }
        let limit = params.limit ?? 20
        guard limit > 0 else { throw CommandError(.invalidArgument, "The limit is 1 or more.") }
        // More than asked for: a RAW and its JPEG can each be near, and are one item.
        guard let photos = try await library.similar(to: item, limit: 2 * limit + 2) else {
            throw CommandError(.unavailable, "\(item.name) hasn't been looked at, and has no thumbnail on this Mac yet: show it in All Photos first.")
        }
        let similar = LibraryFilter.Similar(id: item.id, name: item.name, photos: photos)
        return LibrarySimilarResult(
            item: LibraryItemInfo(item), similar: await Self.nearest(similar, in: catalog, limit: limit)
        )
    }

    @concurrent
    nonisolated static func item(_ reference: String, in catalog: LibraryCatalog) async -> LibraryItem? {
        guard reference.contains("/") || reference.hasPrefix("~") else {
            return catalog.items.first { item in item.parts.contains { $0.content.fingerprint == reference } }
        }
        let path = URL(filePath: (reference as NSString).expandingTildeInPath).standardizedFileURL.path(percentEncoded: false)
        return catalog.items.first { $0.paths.contains(path) }
    }

    @concurrent
    nonisolated static func nearest(
        _ similar: LibraryFilter.Similar, in catalog: LibraryCatalog, limit: Int
    ) async -> [LibrarySimilarItem] {
        catalog.apply(LibraryFilter(similar: similar)).items
            .filter { $0.id != similar.id }
            .prefix(limit)
            .map { LibrarySimilarItem(distance: Double(similar.distance(of: $0) ?? 0), item: LibraryItemInfo($0)) }
    }

    private var lightroomStatus: LibraryLightroomStatus? {
        guard !settings.lightroomCatalogPath.isEmpty else { return nil }
        let (state, message): (String, String?) = switch library.lightroom {
        case .off: ("off", "A development build reads a catalog only when given -lightroomCatalogPath.")
        case .waiting: ("waiting", "Lightroom has it open: it's read when Lightroom quits.")
        case .reading: ("reading", nil)
        case .read: ("read", nil)
        case .failed(let message): ("failed", message)
        }
        let record = library.lightroomRecord
        return LibraryLightroomStatus(
            catalog: settings.lightroomCatalogPath, state: state, message: message, readAt: record?.readAt,
            photos: record?.photos, matched: record == nil ? nil : library.catalog?.lightroomItems
        )
    }

    @concurrent
    nonisolated static func indexState(_ index: LibraryIndex) async throws -> (counts: LibraryIndex.Counts, roots: [IndexedRoot]) {
        (try index.counts(), try index.roots())
    }

    func libraryScan(_ params: LibraryScanParams) throws -> Outcome<LibraryScanResult> {
        guard library.index != nil else { throw unavailableIndex }
        guard !library.roots.isEmpty else {
            throw CommandError(.unavailable, "No locations to look through: set an import folder, or `photolib locations add <folder>`.")
        }
        let library = library
        let everything = params.everything ?? false
        return .job(JobWork(kind: "library.scan", title: "Updating the library") { job in
            job.onCancel = { library.cancelScan() }
            let report = await self.polling(job, { library.scanProgress.map(JobProgress.init) }) {
                await library.scanAndWait(everything: everything)
            }
            guard let report else { throw self.unavailableIndex }
            if report.cancelled || job.isCancelled {
                throw CommandError(.cancelled, "Stopped. What was read is kept, and the next scan goes on from there.")
            }
            return LibraryScanResult(report)
        })
    }

    func libraryFind(_ params: LibraryFindParams) async throws -> LibraryFindResult {
        guard library.index != nil else { throw unavailableIndex }
        let catalog = try await library.currentCatalog()
        var filter = LibraryFilter(text: params.text ?? "")
        func choose(_ values: [String]?, _ facet: LibraryFacet) {
            if let values, !values.isEmpty { filter.selected[facet] = Set(values) }
        }
        choose(params.years, .year)
        choose(params.cameras, .camera)
        choose(params.lenses, .lens)
        choose(params.types?.map { $0.uppercased() }, .type)
        choose(try params.locations?.map { try Self.absolute($0).folderKey }, .location)
        choose(try params.onlyIn?.map(location), .copies)
        choose(try params.duplicatedIn?.map(location), .duplicates)
        choose(params.films?.map { FilmStock.known(named: $0)?.title ?? $0 }, .film)
        if let subjects = params.subjects, !subjects.isEmpty {
            guard catalog.analysedItems > 0 else {
                throw CommandError(.unavailable, "No photo has been looked at yet. `photolib library analyse` looks at those with a thumbnail.")
            }
            choose(subjects.map { $0.replacingOccurrences(of: "_", with: " ") }, .subject)
        }
        if let words = params.shows {
            // Put there by hand since the app started.
            if library.search == nil { library.photoModel.refresh() }
            guard let search = library.search else {
                throw CommandError(.unavailable, "\(modelProblem) --subject and words find what Vision saw in them.")
            }
            do {
                filter.described = LibraryFilter.Described(words: words, scores: try await search.matches(words))
            } catch let problem as PhotoSearch.Problem {
                throw CommandError(problem == .noWords ? .invalidArgument : .unavailable, problem.localizedDescription)
            }
        }
        let lightroomAsked = [params.keywords, params.collections, params.flags, params.labels].contains { $0?.isEmpty == false }
            || params.ratings?.isEmpty == false
        if lightroomAsked, !catalog.hasLightroom {
            throw CommandError(.unavailable, settings.lightroomCatalogPath.isEmpty
                ? "No Lightroom catalog is set: `photolib settings set lightroom-catalog <path>`."
                : "The Lightroom catalog hasn't been read yet. `photolib library` says why.")
        }
        choose(params.keywords, .keyword)
        choose(params.collections, .collection)
        choose(try params.flags?.map(Self.flagValue), .flag)
        choose(params.ratings?.map(String.init), .rating)
        choose(params.labels, .label)
        // Typed the way it comes to mind: `--keyword Lisbon` finds `lisbon`.
        if !filter.selected.isEmpty { filter.selected = await Self.matchingCase(filter.selected, in: catalog) }
        let limit = params.limit ?? 100
        return await Self.find(
            catalog, filter, limit: limit, facets: params.facets ?? false, scannedAt: library.lastScanned
        )
    }

    /// Off the main actor: narrowing tens of thousands of items takes a moment.
    @concurrent
    nonisolated static func find(
        _ catalog: LibraryCatalog, _ filter: LibraryFilter, limit: Int, facets: Bool, scannedAt: Date?
    ) async -> LibraryFindResult {
        let result = catalog.apply(filter)
        let shown = limit > 0 ? Array(result.items.prefix(limit)) : result.items
        return LibraryFindResult(
            total: catalog.items.count,
            matching: result.items.count,
            items: shown.map { item in
                var info = LibraryItemInfo(item)
                info.match = filter.described?.score(of: item).map(Double.init)
                return info
            },
            facets: facets
                ? Dictionary(uniqueKeysWithValues: result.facets.map { facet, values in
                    (facet.rawValue, values.map { LibraryFacetValueInfo(value: $0.value, title: $0.title, count: $0.count) })
                })
                : nil,
            scannedAt: scannedAt
        )
    }

    /// A location, by its path. Anything else is refused rather than found nowhere: nothing
    /// that's only in a folder that isn't a location would read as everything being backed up.
    private func location(_ path: String) throws -> String {
        let key = try Self.absolute(path).folderKey
        // Typed the way it comes to mind, like every other value.
        guard let root = library.roots.first(where: { $0.path == key })
            ?? library.roots.first(where: { $0.path.lowercased() == key.lowercased() })
        else {
            throw CommandError(.notFound, "\(key) isn't a location. `photolib locations` lists them.")
        }
        return root.path
    }

    static func flagValue(_ flag: String) throws -> String {
        switch flag.lowercased() {
        case "picked", "pick", "flagged": return "picked"
        case "rejected", "reject": return "rejected"
        case "unflagged", "none", "": return ""
        default: throw CommandError(.invalidArgument, "“\(flag)” isn't a flag: use picked, rejected or unflagged.")
        }
    }

    /// Each value as the library spells it, where it has one that differs only in case.
    @concurrent
    nonisolated static func matchingCase(
        _ selected: [LibraryFacet: Set<String>], in catalog: LibraryCatalog
    ) async -> [LibraryFacet: Set<String>] {
        let known = catalog.apply(LibraryFilter()).facets
        return selected.reduce(into: [:]) { result, entry in
            let spellings = Dictionary(
                (known[entry.key] ?? []).map { ($0.value.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first }
            )
            result[entry.key] = Set(entry.value.map { spellings[$0.lowercased()] ?? $0 })
        }
    }

    private var unavailableIndex: CommandError {
        CommandError(.unavailable, "The library's index couldn't be opened: \(library.indexError ?? "no reason given").")
    }
}

extension LibraryItemInfo {
    init(_ item: LibraryItem) {
        let preview = item.parts.first { $0.kind == .image }?.content ?? item.parts[0].content
        self.init(
            id: item.id,
            name: item.name,
            taken: item.capture.description,
            takenFrom: item.capture.source.rawValue,
            camera: item.camera,
            lens: item.lens,
            focalLength: preview.focalLength,
            fNumber: preview.fNumber,
            exposureTime: preview.exposureTime,
            iso: preview.iso,
            width: preview.width,
            height: preview.height,
            latitude: item.parts.lazy.compactMap(\.content.latitude).first,
            longitude: item.parts.lazy.compactMap(\.content.longitude).first,
            locations: item.roots,
            files: zip(item.parts, item.types).map { part, type in
                LibraryFileInfo(type: type, paths: part.copies.map(\.path))
            },
            lightroom: item.lightroom.map(LibraryLightroomInfo.init),
            film: item.roll.map { roll in
                FilmFolderInfo(
                    folder: roll.folder, paths: [], saved: true, details: roll.details, frames: roll.frames.count,
                    updatedAt: roll.updatedAt
                )
            },
            seen: item.analysis.map(LibrarySeenInfo.init)
        )
    }
}

extension JobProgress {
    init(_ progress: AnalysisPass.Progress) {
        self.init(
            stage: "analysing", done: progress.done, total: progress.total,
            message: "Looked at \(progress.done) of \(progress.total) photos"
        )
    }

    init(_ progress: LibraryScanner.Progress) {
        let found = progress.filesRead + progress.filesRecognised
        self.init(
            stage: "scanning",
            done: progress.folders,
            current: progress.root,
            message: "Looked through \(progress.folders) folders; \(found) new files"
        )
    }
}