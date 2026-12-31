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
///
/// It's a file on a drive, or one in the Photos library (`PhotosAssetFiles`), which may have to
/// download first.
public struct Handout: Sendable, Hashable {
    enum Source: Sendable, Hashable {
        /// The copies on drives that are connected, in the library's order. One at least.
        case drives([CardFile])
        case photos(PhotosOriginal)
    }

    /// The file's name, which the copy gets.
    public let name: String
    public let kind: MediaKind
    /// Nil when Photos doesn't know it.
    public let size: Int64?
    let source: Source

    init(name: String, kind: MediaKind, size: Int64?, source: Source) {
        self.name = name
        self.kind = kind
        self.size = size
        self.source = source
    }

    /// `copies` are all of the same file.
    init?(copies: [CardFile]) {
        guard let first = copies.first else { return nil }
        self.init(name: first.url.lastPathComponent, kind: first.kind, size: first.size, source: .drives(copies))
    }

    var copies: [CardFile] { if case .drives(let copies) = source { copies } else { [] } }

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
    /// Which files it has in Photos hasn't been read yet: a moment later it has.
    case stillReading(name: String)
    /// It was edited in Photos, which has no file of the edit.
    case notRendered(name: String)
    /// Photos lists no picture or video for it.
    case noFile(name: String)

    public var errorDescription: String? {
        switch self {
        case .away(let name, let drives):
            "\(name) can't be copied: \(drives.formatted(.list(type: .and))) \(drives.count == 1 ? "isn't" : "aren't") connected."
        case .missing(let name):
            "\(name) isn't where it was any more. Update the library, or read the folder again."
        case .archive(let name, let root):
            "\((root as NSString).abbreviatingWithTildeInPath) is one of your photo folders. Another copy of \(name) there would be backed up as if it were a photo of its own, so nothing was written."
        case .stillReading(let name):
            "\(name) is still being read from Photos. Try again in a moment."
        case .notRendered(let name):
            "\(name) was edited, and Photos has no file of the edited version yet. Open it in Photos once, then try again."
        case .noFile(let name):
            "Photos has no picture or video to give for \(name)."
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
    private let task: Task<String, any Error>

    /// A file's size and date, which change when an app saves over it.
    private struct Stamp: Equatable {
        let size: Int64
        let modified: Date

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
                  let size = (attributes[.size] as? NSNumber)?.int64Value, let modified = attributes[.modificationDate] as? Date
            else { return nil }
            self.size = size
            self.modified = modified
        }
    }

    private final class Progress: Sendable {
        let state = Mutex<(state: State, made: Stamp?)>((.onItsWay, nil))
    }

    /// `copy` gives the SHA-256 of what it copied. The folder is this copy's own, and goes again,
    /// while it's empty, when there's no copy to be in it.
    fileprivate init(url: URL, copy: @escaping @Sendable () async throws -> String) {
        self.url = url
        task = Task.detached(priority: .userInitiated) { [progress] in
            do {
                let digest = try await copy()
                progress.state.withLock { $0 = (.there, Stamp(url)) }
                return digest
            } catch {
                rmdir(url.deletingLastPathComponent().path(percentEncoded: false))
                progress.state.withLock { $0 = (.failed, nil) }
                throw error
            }
        }
    }

    public var state: State { progress.state.withLock { $0.state } }

    /// Whether it can be handed over again: it's on its way, or there and as it was made. An app
    /// that was given its path can have saved over it, or taken it.
    public var canReuse: Bool {
        let (state, made) = progress.state.withLock { $0 }
        return switch state {
        case .onItsWay: true
        case .failed: false
        case .there: made != nil && Stamp(url) == made
        }
    }

    /// Waits for it, and gives the SHA-256 of what was copied.
    @discardableResult
    public func finished() async throws -> String {
        try await task.value
    }

    /// Stops it, if it's still being made, and with it a download.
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
            switch source {
            case .drives(let copies):
                return try await fromNearest(copies) { try await VerifiedCopier().copy($0, to: [url]) }.digest
            case .photos(let photo):
                let folder = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                return try await photo.copy(staging: folder) { incoming, dates in
                    _ = try incoming.place(at: url, dates: dates)
                    return try incoming.finish().digest
                }
            }
        }
    }

    /// Writes a copy where it was dropped, and gives the name it got: `url`, or the next free one
    /// (`DSCF1234 2.JPG`) when that's taken. A file that's there is never replaced. Refused in the
    /// archive, before anything's written.
    ///
    /// - Parameter prepared: the copy made in the temporary folder, there or on its way, so that a
    ///   slow share isn't read twice and nothing downloads twice. It's used only while it's still
    ///   what was copied there: an app that was given its path can have changed it since. Cancelling
    ///   it cancels this.
    @concurrent
    @discardableResult
    public func write(to url: URL, refusing archive: ArchiveRoots, prepared: TemporaryCopy? = nil) async throws -> URL {
        if let root = archive.root(containing: url) { throw HandoutError.archive(name: name, root: root) }
        // The copier makes the folders it needs, and this one is there or the drop is over.
        guard url.deletingLastPathComponent().isExistingFolder else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.deletingLastPathComponent().path(percentEncoded: false)])
        }
        if let prepared {
            var digest: String?
            do {
                digest = try await prepared.finished()
            } catch {
                // A download that failed or was stopped isn't started again behind anyone's back.
                if error is CancellationError { throw error }
                if case .photos = source { throw error }
            }
            do {
                if let digest { return try await Self.place(prepared.url, at: url, expecting: digest) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.app.notice("The temporary copy of \(name, privacy: .public) can't be used, so the original's read: \(error.localizedDescription, privacy: .public)")
            }
        }
        switch source {
        case .drives(let copies):
            return try await fromNearest(copies) { try await Self.place($0, at: url) }
        case .photos(let photo):
            return try await photo.copy(staging: url.deletingLastPathComponent()) { incoming, dates in
                while true {
                    let target = Self.freeName(for: url)
                    do {
                        if try incoming.place(at: target, dates: dates) == .copied { return target }
                    } catch CopyError.conflict {}
                }
            }
        }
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
    private func fromNearest<Result: Sendable>(_ copies: [CardFile], _ copy: (URL) async throws -> Result) async throws -> Result {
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
