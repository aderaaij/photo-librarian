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
            lightroom: lightroomStatus
        )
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
        choose(params.films?.map { FilmStock.known(named: $0)?.title ?? $0 }, .film)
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
            items: shown.map(LibraryItemInfo.init),
            facets: facets
                ? Dictionary(uniqueKeysWithValues: result.facets.map { facet, values in
                    (facet.rawValue, values.map { LibraryFacetValueInfo(value: $0.value, title: $0.title, count: $0.count) })
                })
                : nil,
            scannedAt: scannedAt
        )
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
            }
        )
    }
}

extension JobProgress {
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
