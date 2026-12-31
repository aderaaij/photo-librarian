import Foundation
import Synchronization

/// A photo on its way out of the app — dragged into another one, or copied to paste there —
/// and **always as a copy, never as the original**.
///
/// With an original's path on a pasteboard, the Finder moves the file when it's dropped on the
/// same volume, and an editor opens it in place and saves over it. So what's handed over is
/// either a copy the app writes where it's dropped (`write(to:refusing:prepared:)`), or the
/// path of one it made in the temporary folder (`temporaryCopy(in:)`), which the system empties
/// by itself. An original's own path never leaves this type.
public struct Handout: Sendable, Hashable {
    /// The file's name, which the copy gets.
    public let name: String
    public let kind: MediaKind
    public let size: Int64
    /// The copies on drives that are connected, in the library's order. One at least.
    let copies: [CardFile]

    /// `copies` are all of the same file.
    init?(copies: [CardFile]) {
        guard let first = copies.first else { return nil }
        name = first.url.lastPathComponent
        kind = first.kind
        size = first.size
        self.copies = copies
    }

    /// A shot in a folder: of a pair the JPEG, which looks the way the camera showed it and
    /// opens anywhere; a RAW on its own is itself.
    public init(_ shot: some Shot) {
        self.init(copies: [shot.previewFile])!
    }

    /// The copies in the order to read them: a disk's before a network share's, and otherwise as
    /// the library has them. Asks each drive what it is, so off the main actor.
    func nearestFirst(isNetwork: (URL) -> Bool = ThumbnailPass.isNetwork) -> [CardFile] {
        let ranked = copies.map { (file: $0, isNetwork: isNetwork($0.url)) }
        return ranked.filter { !$0.isNetwork }.map(\.file) + ranked.filter(\.isNetwork).map(\.file)
    }
}

extension LibraryItem {
    /// What dragging or copying it hands over: a pair's JPEG, otherwise its first file, from the
    /// copies on a drive that's connected. A pair whose JPEG is only on a drive that isn't gives
    /// its RAW. Throws `HandoutError.away` when no drive it's on is connected.
    public func handout(online: Set<String>) throws(HandoutError) -> Handout {
        let preferred = parts.filter { $0.kind == .image } + parts.filter { $0.kind != .image }
        for part in preferred {
            let there = part.copies.filter { file in online.contains { Self.isUnder(file.folder, $0) } }
            if let handout = Handout(copies: there.map(CardFile.init)) { return handout }
        }
        var seen = Set<String>()
        throw .away(name: name, drives: roots.map { URL(filePath: $0).driveName }.filter { seen.insert($0).inserted })
    }
}

public enum HandoutError: Error, LocalizedError, Hashable, Sendable {
    /// Every drive it's on is disconnected.
    case away(name: String, drives: [String])
    /// Its drives are there, and it isn't on them any more.
    case missing(name: String)
    /// It was dropped into the archive, where a copy would be backed up as a photo of its own.
    case archive(name: String, root: String)

    public var errorDescription: String? {
        switch self {
        case .away(let name, let drives):
            "\(name) can't be copied: \(drives.formatted(.list(type: .and))) \(drives.count == 1 ? "isn't" : "aren't") connected."
        case .missing(let name):
            "\(name) isn't where it was any more. Update the library, or read the folder again."
        case .archive(let name, let root):
            "\((root as NSString).abbreviatingWithTildeInPath) is one of your photo folders. Another copy of \(name) there would be backed up as if it were a photo of its own, so nothing was written."
        }
    }
}

/// A copy in the temporary folder, there or on its way. Its path is known from the start, and a
/// file is only at it once all of it is: the copier renames it into place.
public final class TemporaryCopy: Sendable {
    public enum State: Sendable, Equatable {
        case onItsWay
        case there
        case failed
    }

    public let url: URL
    private let progress = Progress()
    private let task: Task<CopyResult, any Error>

    private final class Progress: Sendable {
        let state = Mutex(State.onItsWay)
    }

    fileprivate init(url: URL, copy: @escaping @Sendable () async throws -> CopyResult) {
        self.url = url
        task = Task.detached(priority: .userInitiated) { [progress] in
            do {
                let result = try await copy()
                progress.state.withLock { $0 = .there }
                return result
            } catch {
                progress.state.withLock { $0 = .failed }
                throw error
            }
        }
    }

    public var state: State { progress.state.withLock { $0 } }

    /// Waits for it, and gives the SHA-256 of what was copied.
    @discardableResult
    public func finished() async throws -> String {
        try await task.value.digest
    }

    /// Stops it, if it's still being made.
    public func cancel() { task.cancel() }
}

extension Handout {
    /// Starts a copy in the temporary folder, in a folder of its own so that it keeps its name.
    /// Verified, and with the original's dates, like any copy the app makes. Nothing in the app
    /// removes it: macOS clears that folder.
    public func temporaryCopy(in temporaryFolder: URL = FileManager.default.temporaryDirectory) -> TemporaryCopy {
        let url = temporaryFolder
            .appending(path: "PhotoLibrarian-copies/\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .notDirectory)
        return TemporaryCopy(url: url) {
            try await self.fromNearest { try await VerifiedCopier().copy($0, to: [url]) }
        }
    }

    /// Whether a temporary copy made before can be handed over again: it's on its way, or there
    /// and as it was made. An app that was given its path can have saved over it, or taken it.
    public func canReuse(_ copy: TemporaryCopy) -> Bool {
        switch copy.state {
        case .onItsWay: return true
        case .failed: return false
        case .there:
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: copy.url.path(percentEncoded: false)),
                  let modified = attributes[.modificationDate] as? Date
            else { return false }
            return (attributes[.size] as? NSNumber)?.int64Value == size
                && copies.contains { abs($0.modificationDate.timeIntervalSince(modified)) <= 2 }
        }
    }

    /// Writes a copy where it was dropped, and gives the name it got: `url`, or the next free one
    /// (`DSCF1234 2.JPG`) when that's taken. A file that's there is never replaced. Refused in the
    /// archive, before anything's written.
    ///
    /// - Parameter prepared: the copy already made in the temporary folder, so that a slow share
    ///   isn't read twice. It's used only while it's still what was copied there: an app that was
    ///   given its path can have changed it since.
    @concurrent
    @discardableResult
    public func write(to url: URL, refusing archive: ArchiveRoots, prepared: TemporaryCopy? = nil) async throws -> URL {
        if let root = archive.root(containing: url) { throw HandoutError.archive(name: name, root: root) }
        // The copier makes the folders it needs, and this one is there or the drop is over.
        guard url.deletingLastPathComponent().isExistingFolder else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.deletingLastPathComponent().path(percentEncoded: false)])
        }
        if let prepared, let digest = try? await prepared.finished() {
            do {
                return try await Self.place(prepared.url, at: url, expecting: digest)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.app.notice("The temporary copy of \(name, privacy: .public) can't be used, so the original's read: \(error.localizedDescription, privacy: .public)")
            }
        }
        return try await fromNearest { try await Self.place($0, at: url) }
    }

    /// Copies `source` to the first free name from `url` on.
    private static func place(_ source: URL, at url: URL, expecting digest: String? = nil) async throws -> URL {
        while true {
            let target = freeName(for: url)
            do {
                let result = try await VerifiedCopier().copy(source, to: [target], expecting: digest)
                if result.outcomes[target] == .copied { return target }
                // Another copy took the name in the meantime: on to the next.
            } catch CopyError.conflict {}
        }
    }

    /// `url`, or `<name> 2.<extension>` and on, whichever nothing has yet.
    static func freeName(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var candidate = url
        var number = 2
        // Attributes rather than `fileExists`, which takes a link that leads nowhere for a free name.
        while (try? FileManager.default.attributesOfItem(atPath: candidate.path(percentEncoded: false))) != nil {
            candidate = folder.appending(path: ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)", directoryHint: .notDirectory)
            number += 1
        }
        return candidate
    }

    /// Does it with the nearest copy that's there, and with the next when that one fails.
    private func fromNearest<Result: Sendable>(_ copy: (URL) async throws -> Result) async throws -> Result {
        var failure: (any Error)?
        for file in nearestFirst() where FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)) {
            do {
                return try await copy(file.url)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
        let away = copies.map(\.url).filter { url in
            url.driveMountPoint.map { !URL(filePath: $0, directoryHint: .isDirectory).isAvailableFolder } ?? false
        }
        if !away.isEmpty { throw HandoutError.away(name: name, drives: Set(away.map(\.driveName)).sorted()) }
        throw HandoutError.missing(name: name)
    }
}
