import Foundation

/// Compares and copies mirrors. Everything here runs off the main actor: listing a big
/// archive over SMB takes most of a minute.
public enum MirrorRunner {
    /// Dates this close are the same date, as rsync compares them. FAT and exFAT keep
    /// modification times to two seconds.
    static let dateTolerance: TimeInterval = 2

    /// A file written to this recently may still be being written: a Lightroom export, a
    /// Finder copy. It waits for the next run.
    public static let settleTime: TimeInterval = 60

    /// Compares the source with the destination, copying nothing.
    ///
    /// Walks the source (skipping hidden files, symlinks and `exclude`, keeping only what
    /// `include` allows at the top level, looking inside packages), then lists each
    /// destination folder that should hold something — one listing per folder, never a walk
    /// of the destination. Files are the same when size and modification date match, dates
    /// within two seconds, as rsync compares.
    @concurrent
    public static func plan(
        _ mirror: Mirror,
        progress: @escaping @Sendable (MirrorProgress) -> Void = { _ in }
    ) async throws -> MirrorPlan {
        try checkRoots(of: mirror)
        if let busy = inUse(mirror) { throw MirrorError.inUse(busy) }
        let foldsCase = !Destination(root: mirror.destinationURL).isCaseSensitive
        return try compare(try walk(mirror), of: mirror, foldsCase: foldsCase, progress: progress)
    }

    /// The compare itself, on a source already walked. `foldsCase` says that the destination
    /// takes names differing only in case for one; it only matters for two such names in the
    /// source, neither of them copied yet. For what the destination already has, its own answer
    /// counts (`entry(at:)`), since a network share's flags can't be relied on.
    static func compare(
        _ source: SourceListing,
        of mirror: Mirror,
        foldsCase: Bool,
        progress: @Sendable (MirrorProgress) -> Void = { _ in }
    ) throws -> MirrorPlan {
        var plan = MirrorPlan(mirror: mirror)
        plan.sourceFileCount = source.files.count
        plan.sourceBytes = source.files.reduce(0) { $0 + $1.size }
        plan.unreadable = source.unreadable

        // By the folder they're in, so each destination folder is listed once.
        let byFolder = Dictionary(grouping: source.files) { folderPath(of: $0.relativePath) }
        let folders = byFolder.keys.sorted(by: inFinderOrder)
        // What's missing so far, by its path in one case.
        var claimed: [String: MirrorFile] = [:]
        for (index, folder) in folders.enumerated() {
            try Task.checkCancellation()
            progress(MirrorProgress(
                foldersDone: index, folderCount: folders.count,
                currentFolder: folder.isEmpty ? mirror.destinationURL.lastPathComponent : folder
            ))
            let listing = try destinationListing(of: folder, in: mirror)
            let files = byFolder[folder, default: []].sorted { inFinderOrder($0.relativePath, $1.relativePath) }
            // Only made when a name isn't there as spelled.
            lazy var spellings = Dictionary(grouping: listing.keys.sorted()) { $0.lowercased() }
            for file in files {
                let name = name(of: file.relativePath)
                if let existing = listing[name] {
                    compare(file, with: existing, under: mirror.changed, into: &plan)
                    continue
                }
                if let other = spellings[name.lowercased()]?.first,
                   compareWithOtherSpelling(file, other, in: mirror, into: &plan) {
                    continue
                }
                if foldsCase {
                    let path = file.relativePath.lowercased()
                    if let first = claimed[path] {
                        // A case-sensitive source with both spellings, and a destination with
                        // room for one: the first is copied, and this one never can be.
                        if isSameContent(file, at: sourceURL(of: file, in: mirror), as: first, at: sourceURL(of: first, in: mirror)) == false {
                            plan.conflicts.append(MirrorDifference(
                                source: file, destinationSize: first.size, destinationModified: first.modified,
                                otherSpelling: spelling(of: first, for: file)
                            ))
                            continue
                        }
                    } else {
                        claimed[path] = file
                    }
                }
                plan.missing.append(file)
            }
        }
        progress(MirrorProgress(foldersDone: folders.count, folderCount: folders.count, currentFolder: nil))

        Log.backup.notice("""
            Compared \(mirror.name, privacy: .public): \(plan.sourceFileCount) files, \(plan.inSync) in sync, \
            \(plan.missing.count) missing, \(plan.changed.count) changed, \(plan.conflicts.count) conflicts, \
            \(plan.unreadable.count) unreadable folders
            """)
        for conflict in plan.conflicts {
            Log.backup.debug("""
                Differs at the destination: \(conflict.source.relativePath, privacy: .public) \
                \(conflict.explanation ?? "", privacy: .public)
                """)
        }
        return plan
    }

    /// Copies what `plan` found missing — and, for `.replaceWithNewer`, replaces what
    /// changed — with `VerifiedCopier`, keeping each file's dates. `shouldPause` is asked
    /// before each file; when it says yes, the run stops there (`paused`).
    @concurrent
    public static func run(
        _ plan: MirrorPlan,
        settle: TimeInterval = settleTime,
        copier: VerifiedCopier = VerifiedCopier(),
        shouldPause: @escaping @Sendable () -> Bool = { false },
        progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }
    ) async -> MirrorReport {
        let mirror = plan.mirror
        var report = MirrorReport()
        let work = plan.missing.map { (file: $0, replacing: false) }
            + (mirror.changed == .replaceWithNewer ? plan.changed.map { (file: $0.source, replacing: true) } : [])
        guard !work.isEmpty else { return report }

        // A drive can go between the compare and the run. Nothing is written then: a
        // destination that isn't there is never created.
        do {
            try checkRoots(of: mirror)
        } catch {
            Log.backup.notice("\(mirror.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            report.failures = work.map { FileFailure(url: sourceURL(of: $0.file, in: mirror), error: error) }
            return report
        }

        let byteCount = work.reduce(Int64(0)) { $0 + $1.file.size }
        Log.backup.notice("""
            Mirror \(mirror.name, privacy: .public): \(work.count) files, \(byteCount) bytes \
            → \(mirror.destination, privacy: .public)
            """)
        var cleaned = Set<URL>()
        var bytesDone: Int64 = 0
        for (index, entry) in work.enumerated() {
            if Task.isCancelled {
                report.cancelled = true
                break
            }
            if shouldPause() {
                report.paused = true
                break
            }
            if let busy = inUse(mirror) {
                Log.backup.notice("\(mirror.name, privacy: .public): \(busy, privacy: .public) appeared; paused")
                report.paused = true
                report.pausedFor = busy
                break
            }
            // A run can take hours, and a drive can go in the middle. Copying into a
            // destination that's gone would make its folders again somewhere else.
            if let gone = missingRoot(of: mirror) {
                Log.backup.notice("\(mirror.name, privacy: .public): \(gone.localizedDescription, privacy: .public)")
                report.failures += work[index...].map {
                    FileFailure(url: sourceURL(of: $0.file, in: mirror), error: gone)
                }
                break
            }
            let from = sourceURL(of: entry.file, in: mirror)
            let to = destinationURL(of: entry.file, in: mirror)
            // Only a file that's the one compared, and has sat still for a while, is copied.
            // One still being written would give a torn copy that looks complete.
            guard isSettled(from, as: entry.file, for: settle) else {
                Log.backup.debug("Not settled, left for next time: \(entry.file.relativePath, privacy: .public)")
                report.deferred += 1
                bytesDone += entry.file.size
                continue
            }
            if cleaned.insert(to.deletingLastPathComponent()).inserted {
                VerifiedCopier.removeStalePartials(in: to.deletingLastPathComponent())
            }
            let name = from.lastPathComponent
            let base = bytesDone
            let count = work.count
            let update: @Sendable (Int64) -> Void = { bytes in
                progress(ImportProgress(
                    stage: .backingUp, filesDone: index, fileCount: count,
                    bytesDone: base + bytes, byteCount: byteCount, currentFile: name
                ))
            }
            update(0)
            do {
                if entry.replacing {
                    let hadCopy = try checkStillNewer(from, than: to)
                    let result = try await copier.replace(from, at: to, progress: update)
                    if hadCopy { report.replaced += 1 } else { report.copied += 1 }
                    report.bytesCopied += result.size
                    Log.backup.debug("Replaced \(entry.file.relativePath, privacy: .public)")
                } else {
                    let result = try await copier.copy(from, to: [to], progress: update)
                    if result.outcomes[to] == .copied {
                        report.copied += 1
                        report.bytesCopied += result.size
                    }
                }
            } catch is CancellationError {
                report.cancelled = true
                break
            } catch {
                Log.backup.error("""
                    \(entry.file.relativePath, privacy: .public) → \(mirror.destination, privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """)
                report.failures.append(FileFailure(url: from, error: error))
            }
            bytesDone += entry.file.size
        }
        Log.backup.notice("""
            Mirror \(mirror.name, privacy: .public) done: \(report.copied) copied, \(report.replaced) replaced, \
            \(report.bytesCopied) bytes, \(report.failures.count) failed\
            \(report.paused ? ", paused" : "")\(report.cancelled ? ", stopped" : "")
            """)
        return report
    }

    // MARK: Roots

    /// Both folders have to be there, on their drives, and apart.
    static func checkRoots(of mirror: Mirror) throws {
        guard mirror.sourceURL.isAvailableFolder else { throw MirrorError.sourceUnavailable(mirror.source) }
        guard mirror.destinationURL.isAvailableFolder else { throw MirrorError.destinationUnavailable(mirror.destination) }
        if overlap(mirror.sourceURL, mirror.destinationURL) { throw MirrorError.overlapping }
    }

    /// The root that's gone, if one is. A few stats, cheap enough to ask before every file.
    private static func missingRoot(of mirror: Mirror) -> MirrorError? {
        if !mirror.sourceURL.isAvailableFolder { return .sourceUnavailable(mirror.source) }
        if !mirror.destinationURL.isAvailableFolder { return .destinationUnavailable(mirror.destination) }
        return nil
    }

    /// The first `waitWhilePresent` file in the source's own folder that isn't empty: the
    /// source is in use. A catalog's lock and its write-ahead log are there only while
    /// Lightroom has it open — or after it didn't close it cleanly.
    static func inUse(_ mirror: Mirror) -> String? {
        guard !mirror.waitWhilePresent.isEmpty,
              let urls = try? FileManager.default.contentsOfDirectory(
                  at: mirror.sourceURL, includingPropertiesForKeys: [.fileSizeKey], options: []
              )
        else { return nil }
        return urls.first { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return size > 0 && matches(url.lastPathComponent, mirror.waitWhilePresent)
        }?.lastPathComponent
    }

    /// Whether the file is still the one the compare saw, and hasn't been written to for
    /// `settle` seconds.
    static func isSettled(_ url: URL, as file: MirrorFile, for settle: TimeInterval) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let modified = values.contentModificationDate
        else { return false }
        return Int64(values.fileSize ?? -1) == file.size
            && abs(modified.timeIntervalSince(file.modified)) <= dateTolerance
            && Date.now.timeIntervalSince(modified) >= settle
    }

    /// Whether one folder is the other, or inside it. Compared by path components, as
    /// written and with links resolved, `/private/var` and `/var` as one, and case folded:
    /// wrongly calling two folders one only stops a mirror, while missing that they are
    /// would copy a folder into itself.
    static func overlap(_ a: URL, _ b: URL) -> Bool {
        func spellings(_ url: URL) -> [[String]] {
            [url.standardizedFileURL, url.resolvingSymlinksInPath()].map { url in
                var path = url.path(percentEncoded: false)
                if !path.hasSuffix("/") { path += "/" }
                return CardScanner.withoutPrivatePrefix(path)
                    .split(separator: "/")
                    .map { $0.lowercased() }
            }
        }
        for x in spellings(a) {
            for y in spellings(b) where x.starts(with: y) || y.starts(with: x) {
                return true
            }
        }
        return false
    }

    // MARK: Source

    struct SourceListing {
        var files: [MirrorFile] = []
        /// Folders that couldn't be read, relative to the source.
        var unreadable: [String] = []
    }

    /// Every file the mirror copies from, under its source.
    ///
    /// Synchronous on purpose, like `CardScanner.listMedia`: a `DirectoryEnumerator` can't
    /// be iterated from an async context in Swift 6. It throws when the source itself
    /// can't be read, and `CancellationError` once the task is cancelled.
    static func walk(_ mirror: Mirror) throws -> SourceListing {
        // The enumerator doesn't follow a link at the root: `~/Pictures` linked to another
        // drive would look empty, and an empty source looks backed up.
        let root = mirror.sourceURL.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
        ]
        // A source that can't be read at all is an error, not one unreadable folder.
        _ = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        var listing = SourceListing()
        // No `.skipsPackageDescendants`: a package is a folder of files to back up like any
        // other — a `.photoslibrary`, a `.lrdata` nobody excluded.
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles],
            errorHandler: { url, error in
                var path = CardScanner.relativePath(of: url, under: root)
                while path.hasSuffix("/") { path.removeLast() }
                Log.backup.error("""
                    \(mirror.name, privacy: .public) couldn't read \(path, privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """)
                listing.unreadable.append(path)
                return true
            }
        ) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: mirror.source])
        }

        let keySet = Set(keys)
        for case let url as URL in enumerator {
            if Task.isCancelled { throw CancellationError() }
            let level = enumerator.level
            let name = url.lastPathComponent
            // The path under the root is the entry's last `level` names, however the URL
            // spells the root (`/private/var` or `/var`).
            let relativePath = url.pathComponents.suffix(level).joined(separator: "/")
            guard let values = try? url.resourceValues(forKeys: keySet) else {
                enumerator.skipDescendants()
                listing.unreadable.append(relativePath)
                continue
            }
            // A link could lead anywhere — into the destination, round in a circle. It's
            // neither followed nor copied.
            if values.isSymbolicLink == true { continue }
            let isFolder = values.isDirectory == true

            // `include` picks among the source's own entries: `20*` takes `2026/` and
            // everything in it, whatever it's called.
            let included = level > 1 || mirror.include.isEmpty || matches(name, mirror.include)
            if !included || matches(name, mirror.exclude) {
                if isFolder { enumerator.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true else { continue }
            listing.files.append(MirrorFile(
                relativePath: relativePath,
                size: Int64(values.fileSize ?? 0),
                modified: values.contentModificationDate ?? .distantPast
            ))
        }
        return listing
    }

    /// Whether `name` matches any of the patterns, the shell's way (`fnmatch`): `20*`,
    /// `*Previews.lrdata`, `Icon?`.
    static func matches(_ name: String, _ patterns: [String]) -> Bool {
        patterns.contains { fnmatch($0, name, 0) == 0 }
    }

    // MARK: Destination

    private struct Listed {
        let size: Int64
        let modified: Date
        let isFolder: Bool
    }

    /// One destination folder, by name. A folder that isn't there yet holds nothing, so
    /// everything meant for it is missing — unless the whole destination went, which
    /// throws rather than reporting every file as missing.
    private static func destinationListing(of folder: String, in mirror: Mirror) throws -> [String: Listed] {
        let url = folder.isEmpty
            ? mirror.destinationURL
            : mirror.destinationURL.appending(path: folder, directoryHint: .isDirectory)
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        let urls: [URL]
        do {
            // Hidden files too: names are looked up, never walked, and a file hidden by
            // its flag rather than its name is still a file with that name.
            urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [])
        } catch {
            guard mirror.destinationURL.isExistingFolder else {
                throw MirrorError.destinationUnavailable(mirror.destination)
            }
            return [:]
        }
        var listing: [String: Listed] = [:]
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            listing[url.lastPathComponent] = Listed(
                size: Int64(values?.fileSize ?? -1),
                modified: values?.contentModificationDate ?? .distantPast,
                isFolder: values?.isDirectory == true
            )
        }
        return listing
    }

    /// What the destination opens under exactly this path, whatever it's spelled there. The
    /// copier looks the same way before it writes, so this is what it would find: nothing on a
    /// drive that tells the names apart, the other file on one that doesn't.
    private static func entry(at url: URL) -> Listed? {
        // Always asked afresh: a listing's answer is for the spelling it listed.
        var info = stat()
        guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return Listed(
            size: Int64(info.st_size),
            modified: Date(timeIntervalSince1970: modified),
            isFolder: info.st_mode & S_IFMT == S_IFDIR
        )
    }

    /// Sorts a file whose name the destination lists only in another case. The NAS keeps
    /// `DSCF6307.jpg` and `DSCF6307.JPG` as two files, but over SMB the Mac sees one, so a copy
    /// under the second name would meet the first. The same content is in sync, whatever it's
    /// called; different content is a conflict, never replaced: it isn't this mirror's copy.
    /// False when the name is free after all — the drive tells the two apart — or when the
    /// contents couldn't be read: then it's missing, and copying it says what's wrong.
    private static func compareWithOtherSpelling(
        _ file: MirrorFile, _ spelling: String, in mirror: Mirror, into plan: inout MirrorPlan
    ) -> Bool {
        let url = destinationURL(of: file, in: mirror)
        guard let existing = entry(at: url) else { return false }
        if !existing.isFolder {
            let there = MirrorFile(relativePath: file.relativePath, size: existing.size, modified: existing.modified)
            guard let same = isSameContent(file, at: sourceURL(of: file, in: mirror), as: there, at: url) else { return false }
            if same {
                plan.inSync += 1
                return true
            }
        }
        plan.conflicts.append(MirrorDifference(
            source: file, destinationSize: existing.size, destinationModified: existing.modified, otherSpelling: spelling
        ))
        return true
    }

    /// Whether two files under different spellings hold the same thing. Size and date settle
    /// most, as rsync would; the same size on another date is read, since two spellings are more
    /// often two pictures than a copy that lost its date. Nil when they couldn't be read.
    private static func isSameContent(_ a: MirrorFile, at aURL: URL, as b: MirrorFile, at bURL: URL) -> Bool? {
        guard a.size == b.size else { return false }
        if abs(a.modified.timeIntervalSince(b.modified)) <= dateTolerance { return true }
        do {
            // The ends first: different ends are different files, without reading them whole.
            guard try ContentHash.quick(of: aURL).quick == ContentHash.quick(of: bURL).quick else { return false }
            return try ContentHash.sha256(of: aURL) == ContentHash.sha256(of: bURL)
        } catch {
            Log.backup.error("""
                Couldn't compare \(a.relativePath, privacy: .public) with its other spelling: \
                \(error.localizedDescription, privacy: .public)
                """)
            return nil
        }
    }

    /// How `first` is spelled, as far as it differs: its name, or its path when the case of a
    /// folder is what differs.
    private static func spelling(of first: MirrorFile, for file: MirrorFile) -> String {
        folderPath(of: first.relativePath) == folderPath(of: file.relativePath)
            ? name(of: first.relativePath) : first.relativePath
    }

    /// Sorts one source file into the plan by what the destination has under its name.
    private static func compare(
        _ file: MirrorFile, with existing: Listed?, under changed: Mirror.Changed, into plan: inout MirrorPlan
    ) {
        guard let existing else {
            plan.missing.append(file)
            return
        }
        let difference = MirrorDifference(
            source: file, destinationSize: existing.size, destinationModified: existing.modified
        )
        if existing.isFolder {
            plan.conflicts.append(difference)
            return
        }
        switch changed {
        case .keep:
            // Photos don't change after import, and not every tool that copied them kept
            // their dates: the same size is the same file. The copier still compares bytes
            // before it counts anything as copied.
            if existing.size == file.size { plan.inSync += 1 } else { plan.conflicts.append(difference) }
        case .replaceWithNewer:
            let sourceIsNewerBy = file.modified.timeIntervalSince(existing.modified)
            if sourceIsNewerBy > dateTolerance {
                // Whatever the size: a SQLite catalog can change without growing.
                plan.changed.append(difference)
            } else if sourceIsNewerBy < -dateTolerance || existing.size != file.size {
                // Newer at the destination — something else wrote it — or the same date and
                // different: not ours to replace.
                plan.conflicts.append(difference)
            } else {
                plan.inSync += 1
            }
        }
    }

    /// A `.replaceWithNewer` copy is replaced only by a newer one. The compare said this
    /// one is, but the destination could have changed since, so it's asked again just
    /// before. Returns whether there's a copy to replace at all.
    private static func checkStillNewer(_ source: URL, than destination: URL) throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path(percentEncoded: false)) else { return false }
        let sourceDate = try fm.attributesOfItem(atPath: source.path(percentEncoded: false))[.modificationDate] as? Date
        let destinationDate = try fm.attributesOfItem(atPath: destination.path(percentEncoded: false))[.modificationDate] as? Date
        guard let sourceDate, let destinationDate,
              sourceDate.timeIntervalSince(destinationDate) > dateTolerance
        else { throw CopyError.conflict(destination) }
        return true
    }

    // MARK: Paths

    private static func sourceURL(of file: MirrorFile, in mirror: Mirror) -> URL {
        mirror.sourceURL.appending(path: file.relativePath, directoryHint: .notDirectory)
    }

    private static func destinationURL(of file: MirrorFile, in mirror: Mirror) -> URL {
        mirror.destinationURL.appending(path: file.relativePath, directoryHint: .notDirectory)
    }

    /// `2026/09/28` for `2026/09/28/IMG_2285.DNG`; empty for a file at the root.
    private static func folderPath(of relativePath: String) -> String {
        guard let slash = relativePath.lastIndex(of: "/") else { return "" }
        return String(relativePath[..<slash])
    }

    private static func name(of relativePath: String) -> String {
        guard let slash = relativePath.lastIndex(of: "/") else { return relativePath }
        return String(relativePath[relativePath.index(after: slash)...])
    }

    /// The Finder's order: `2` before `10`.
    private static func inFinderOrder(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }
}
