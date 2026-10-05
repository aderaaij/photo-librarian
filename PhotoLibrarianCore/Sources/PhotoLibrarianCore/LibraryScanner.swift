import Foundation

/// Goes through the library's folders and records every photo and video in them
/// (`LibraryIndex`): which copies there are, and what's in them.
///
/// Only reads. A folder whose own modification date is the one it was read with is taken as
/// recorded, so going through again costs one question per folder. A file is fingerprinted
/// (`ContentHash.quick`) and its headers read only when it's new or changed, and not even
/// then when it's a copy of one already read: the same name, size and date
/// (`LibraryIndex.fingerprint(ofCopy:)`). A drive that isn't there is skipped, and what was
/// recorded of it stays: unplugged isn't gone.
public struct LibraryScanner: Sendable {
    public struct Progress: Sendable, Hashable {
        /// The root being gone through.
        public var root: String?
        /// Folders looked at, and how many of those had changed and were read.
        public var folders = 0
        public var foldersRead = 0
        /// Files fingerprinted, and files known as copies without reading them.
        public var filesRead = 0
        public var filesRecognised = 0

        public init() {}
    }

    public struct Report: Sendable, Hashable, Codable {
        /// The roots gone through all the way.
        public var roots: [String] = []
        /// The roots whose drive isn't there.
        public var offline: [String] = []
        public var folders = 0
        public var foldersRead = 0
        /// Files new to the index, or changed since they were recorded.
        public var filesAdded = 0
        public var filesRead = 0
        public var filesRecognised = 0
        public var filesRemoved = 0
        /// Files and folders that couldn't be read, the first few of them. They're tried
        /// again next time.
        public var unreadable: [String] = []
        public var unreadableCount = 0
        public var cancelled = false

        public init() {}

        mutating func couldNotRead(_ path: String) {
            unreadableCount += 1
            if unreadable.count < 50 { unreadable.append(path) }
        }
    }

    let index: LibraryIndex

    public init(index: LibraryIndex) {
        self.index = index
    }

    /// Goes through `roots`, the newest folders first. With `everything`, every folder is
    /// read whatever its date says.
    @concurrent
    public func scan(
        _ roots: [URL], everything: Bool = false, progress: @escaping @Sendable (Progress) -> Void = { _ in }
    ) async -> Report {
        var report = Report()
        var shown = Progress()
        for root in Self.outermost(roots) {
            let key = root.folderKey
            guard !Task.isCancelled else {
                report.cancelled = true
                break
            }
            guard root.isAvailableFolder else {
                report.offline.append(key)
                continue
            }
            shown.root = key
            progress(shown)
            do {
                try await scan(root, everything: everything, report: &report, progress: &shown, notify: progress)
                try index.finishedScanning(root: key)
                report.roots.append(key)
            } catch is CancellationError {
                report.cancelled = true
                break
            } catch {
                report.couldNotRead(key)
                Log.library.error("Couldn't scan \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        Log.library.notice("""
            Scanned \(report.roots.count) roots (\(report.offline.count) offline): \(report.folders) folders, \
            \(report.foldersRead) read; \(report.filesAdded) files added, \(report.filesRead) read, \
            \(report.filesRecognised) known as copies, \(report.filesRemoved) gone, \
            \(report.unreadableCount) unreadable\(report.cancelled ? ", cancelled" : "")
            """)
        return report
    }

    /// Roots inside another root are gone through as part of it.
    static func outermost(_ roots: [URL]) -> [URL] {
        var seen = Set<String>()
        let unique = roots.filter { seen.insert($0.folderKey).inserted }
        return unique.filter { root in
            let key = root.folderKey
            return !unique.contains { other in
                let outer = other.folderKey
                return outer != key && (outer == "/" || key.hasPrefix(outer + "/"))
            }
        }
    }

    private func scan(
        _ root: URL, everything: Bool, report: inout Report, progress: inout Progress,
        notify: @Sendable (Progress) -> Void
    ) async throws {
        /// A stack: the next folder is last. The newest first, as Locations shows them.
        var pending = [root]
        while let folder = pending.popLast() {
            try Task.checkCancellation()
            let key = folder.folderKey
            report.folders += 1
            progress.folders += 1
            // Asked before the folder's read: anything added while it's read moves the date on,
            // so the next scan reads it again.
            let modified = Self.modificationDate(of: folder)
            let recorded = try index.folder(key)
            if !everything, let recorded, let date = recorded.modified, date == modified {
                let subfolders = recorded.subfolders.map { folder.appending(path: $0, directoryHint: .isDirectory) }
                pending.append(contentsOf: FolderOrder.newestFirst.sorted(subfolders).reversed())
                if progress.folders % 50 == 0 { notify(progress) }
                continue
            }
            let contents: FolderContents
            do {
                contents = try await FolderContents.read(folder)
            } catch {
                // The root itself: its drive went away. Anything else is left as recorded.
                if key == root.folderKey { throw error }
                report.couldNotRead(key)
                continue
            }
            report.foldersRead += 1
            progress.foldersRead += 1
            let update = try await read(contents, key: key, modified: modified, recorded: recorded, report: &report, progress: &progress)
            try index.apply(update)
            // In the root's spelling, as every path in the index is: a listing can give
            // `/private/tmp/…` for a folder opened as `/tmp/…`.
            let subfolders = update.folder.subfolders.map { folder.appending(path: $0, directoryHint: .isDirectory) }
            pending.append(contentsOf: FolderOrder.newestFirst.sorted(subfolders).reversed())
            notify(progress)
        }
    }

    /// What a folder that was just listed holds now, against what was recorded of it.
    private func read(
        _ contents: FolderContents, key: String, modified: Double?, recorded: IndexedFolder?,
        report: inout Report, progress: inout Progress
    ) async throws -> FolderUpdate {
        let known = Dictionary(try index.files(inFolder: key).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let files = contents.items.flatMap(\.files)
        let changed = files.filter { file in
            guard let known = known[file.name] else { return true }
            return known.size != file.size || Self.seconds(known.modified) != Self.seconds(file.modificationDate)
        }

        var update = FolderUpdate(
            folder: IndexedFolder(path: key, modified: modified, subfolders: [], readAt: .now),
            files: [], contents: [], removedPaths: [], removedFolders: []
        )
        let index = index
        await withTaskGroup(of: Examined.self) { group in
            var next = changed.makeIterator()
            // A few at a time: each read waits on the drive, and over SMB on the network.
            for _ in 0..<3 {
                guard let file = next.next() else { break }
                group.addTask { await Self.examine(file, in: key, index: index) }
            }
            while let examined = await group.next() {
                switch examined {
                case .recognised(let file):
                    update.files.append(file)
                    report.filesRecognised += 1
                    progress.filesRecognised += 1
                case .read(let file, let content):
                    update.files.append(file)
                    if let content { update.contents.append(content) }
                    report.filesRead += 1
                    progress.filesRead += 1
                case .failed(let path):
                    report.couldNotRead(path)
                    // Read again next time, whatever the folder's date says then.
                    update.folder.modified = nil
                }
                if let file = next.next() {
                    group.addTask { await Self.examine(file, in: key, index: index) }
                }
            }
        }
        report.filesAdded += update.files.count

        let names = Set(files.map(\.name))
        update.removedPaths = known.values.filter { !names.contains($0.name) }.map(\.path)
        report.filesRemoved += update.removedPaths.count
        let subfolders = contents.subfolders.map(\.lastPathComponent)
        update.folder.subfolders = subfolders
        let present = Set(subfolders)
        update.removedFolders = (recorded?.subfolders ?? [])
            .filter { !present.contains($0) }
            .map { Self.path(of: $0, in: key) }
        return update
    }

    private enum Examined: Sendable {
        /// A copy of a file already read.
        case recognised(IndexedFile)
        /// Read; with what's in it, unless that was known already.
        case read(IndexedFile, IndexedContent?)
        case failed(String)
    }

    @concurrent
    private static func examine(_ file: CardFile, in folder: String, index: LibraryIndex) async -> Examined {
        let path = Self.path(of: file.name, in: folder)
        let modified = file.modificationDate.timeIntervalSince1970
        func record(_ fingerprint: String) -> IndexedFile {
            IndexedFile(
                path: path, folder: folder, name: file.name, size: file.size, modified: modified,
                kind: file.kind, fingerprint: fingerprint
            )
        }
        do {
            if let fingerprint = try index.fingerprint(ofCopy: file.name, size: file.size, modified: modified) {
                return .recognised(record(fingerprint))
            }
            let fingerprint = try ContentHash.quick(of: file.url).quick
            let content = try index.hasContent(fingerprint) ? nil : await content(of: file, fingerprint: fingerprint)
            return .read(record(fingerprint), content)
        } catch {
            Log.library.error("Couldn't read \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .failed(path)
        }
    }

    /// Dated the way an import files it: a still by its EXIF capture time, a video by its
    /// file's date — unless it says, as a phone's does, what the clock read where it was
    /// taken (`CaptureTime.Source.movie`) — and anything without a date by its file's.
    static func content(of file: CardFile, fingerprint: String) async -> IndexedContent {
        let fileDate = CaptureTime(fileDate: file.modificationDate)
        switch file.kind {
        case .video:
            let metadata = await MetadataReader.readMovie(file.url)
            let capture = metadata.capture.flatMap { $0.source == .movie ? $0 : nil } ?? fileDate
            return IndexedContent(fingerprint: fingerprint, capture: capture, metadata: metadata)
        case .raw, .image:
            let metadata = MetadataReader.read(file.url)
            return IndexedContent(fingerprint: fingerprint, capture: metadata.capture ?? fileDate, metadata: metadata)
        }
    }

    static func path(of name: String, in folder: String) -> String {
        folder == "/" ? "/" + name : folder + "/" + name
    }

    /// Whole seconds: what every file system here agrees on (`ThumbnailKey`).
    private static func seconds(_ date: Date) -> Int64 { seconds(date.timeIntervalSince1970) }
    private static func seconds(_ interval: Double) -> Int64 { Int64(interval.rounded(.down)) }

    /// From `stat`, not the URL's resource values: a URL keeps those it was asked for, and
    /// the root's is the same URL every time.
    private static func modificationDate(of folder: URL) -> Double? {
        var info = stat()
        guard stat(folder.path(percentEncoded: false), &info) == 0 else { return nil }
        return Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
    }
}
