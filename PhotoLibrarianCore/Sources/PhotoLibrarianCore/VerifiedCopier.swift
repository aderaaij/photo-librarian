import CryptoKit
import Foundation
import Synchronization

public enum CopyError: Error, LocalizedError, Sendable {
    /// A different file already has this name. It was left alone.
    case conflict(URL)
    /// The copy read back differently from the source.
    case verificationFailed(URL)
    /// The source didn't match the hash it was expected to have.
    case sourceChanged(URL)
    /// The drive it would be on has gone. Nothing was written where it was.
    case destinationUnavailable(URL)

    public var errorDescription: String? {
        switch self {
        case .conflict(let url):
            "A different file named \(url.lastPathComponent) is already in \(url.deletingLastPathComponent().path(percentEncoded: false)). It was left alone."
        case .verificationFailed(let url):
            "The copy of \(url.lastPathComponent) didn't read back the same as the original, so it was discarded."
        case .sourceChanged(let url):
            "\(url.lastPathComponent) no longer matches what was imported, so it wasn't copied."
        case .destinationUnavailable(let url):
            "\(url.driveName) isn't connected, so \(url.lastPathComponent) wasn't copied."
        }
    }
}

public enum CopyOutcome: Sendable, Hashable {
    /// Written, and read back identical.
    case copied
    /// Already there, byte for byte the same.
    case alreadyPresent
}

public struct CopyResult: Sendable {
    /// SHA-256 of the source, hex.
    public let digest: String
    public let size: Int64
    public let outcomes: [URL: CopyOutcome]
}

/// Copies files so that a copy is only ever there once it is known to be right.
///
/// This is where the one rule lives (see CLAUDE.md). An existing file is never
/// overwritten: if a destination already has the name, that file is hashed and accepted
/// only when it's identical; otherwise the copy fails with `.conflict` and the file is
/// left alone. A new copy is written under a hidden temporary name, read back, and only
/// then renamed into place, so an interrupted import never leaves a truncated photo that
/// looks complete. The one exception is `replace(_:at:)`, which only a `.replaceWithNewer`
/// mirror uses.
///
/// And a copy only ever lands on the drive it's meant for. A copy makes the folders it
/// needs, so one into a drive that has gone would make them again where the drive was —
/// on the Mac's own disk — and verify there. Every copy asks first (`checkDrive(of:)`).
public struct VerifiedCopier: Sendable {
    public var chunkSize = 8 << 20

    public init() {}

    /// Copies `source` to every destination, reading the source once.
    ///
    /// - Parameter digest: when given, the source must hash to it — a backup taken from
    ///   the primary copy is checked against the hash taken from the card.
    @concurrent
    public func copy(
        _ source: URL,
        to destinations: [URL],
        expecting digest: String? = nil,
        progress: @Sendable (Int64) -> Void = { _ in }
    ) async throws -> CopyResult {
        let fm = FileManager.default
        for destination in destinations { try Self.checkDrive(of: destination) }
        let attributes = try fm.attributesOfItem(atPath: source.path(percentEncoded: false))
        let dates = [
            FileAttributeKey.modificationDate: attributes[.modificationDate],
            .creationDate: attributes[.creationDate],
        ].compactMapValues { $0 }

        var existing: [URL] = []
        var writers: [Writer] = []
        defer { for writer in writers { writer.discard() } }
        for destination in destinations {
            if fm.fileExists(atPath: destination.path(percentEncoded: false)) {
                existing.append(destination)
            } else {
                writers.append(try Writer(final: destination))
            }
        }

        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            for writer in writers { try writer.handle.write(contentsOf: chunk) }
            size += Int64(chunk.count)
            progress(size)
        }
        let sourceDigest = Self.hex(hasher.finalize())
        if let digest, digest != sourceDigest { throw CopyError.sourceChanged(source) }
        // Something writing the source while it was read — an export still being saved —
        // makes a copy of half of it, which would still verify against what was read.
        let after = try fm.attributesOfItem(atPath: source.path(percentEncoded: false))
        guard (after[.size] as? NSNumber)?.int64Value == size,
              after[.modificationDate] as? Date == attributes[.modificationDate] as? Date
        else { throw CopyError.sourceChanged(source) }

        var outcomes: [URL: CopyOutcome] = [:]
        for writer in writers {
            try writer.finish()
            guard try Self.sha256(of: writer.temp, chunkSize: chunkSize) == sourceDigest else {
                throw CopyError.verificationFailed(writer.final)
            }
            // Keeping the camera's dates lets a mirroring sync (rsync compares size and
            // mtime) see its own copy and this one as the same file.
            try? fm.setAttributes(dates, ofItemAtPath: writer.temp.path(percentEncoded: false))
            do {
                // Never replaces, so a name taken since the check above wins.
                try Self.moveWithoutReplacing(writer.temp, to: writer.final)
                writer.placed()
                outcomes[writer.final] = .copied
            } catch {
                guard fm.fileExists(atPath: writer.final.path(percentEncoded: false)) else { throw error }
                existing.append(writer.final)
            }
        }
        for url in existing {
            guard try Self.sha256(of: url, chunkSize: chunkSize) == sourceDigest else {
                throw CopyError.conflict(url)
            }
            outcomes[url] = .alreadyPresent
        }
        return CopyResult(digest: sourceDigest, size: size, outcomes: outcomes)
    }

    /// Replaces the file at `destination` with a verified copy of `source`, or copies it
    /// there when there's nothing yet.
    ///
    /// This is the one exception to "a copy never replaces anything", and it exists only
    /// for `.replaceWithNewer` mirrors: a Lightroom catalog changes with every edit, and a
    /// backup that could never be refreshed would stay the first day's catalog forever.
    /// Never use it for photos, and never on an original: `destination` is always a
    /// mirror's own copy. Whether the source is newer is the caller's question
    /// (`MirrorRunner` asks it again just before).
    ///
    /// Every other promise `copy(_:to:)` makes still holds. The new copy is written under a
    /// hidden temporary name next to the destination while the source is hashed, flushed,
    /// read back and compared, and given the source's dates. Only then does `rename(2)`
    /// put it over the old copy, in one step: the name always holds either the old copy or
    /// the verified new one, never a partial file. A failure anywhere before that leaves
    /// the old copy as it was. A source that changed while it was read — a catalog
    /// Lightroom was writing — is refused, because that copy could be torn.
    @concurrent
    public func replace(
        _ source: URL,
        at destination: URL,
        progress: @Sendable (Int64) -> Void = { _ in }
    ) async throws -> CopyResult {
        let fm = FileManager.default
        try Self.checkDrive(of: destination)
        let sourcePath = source.path(percentEncoded: false)
        let before = try fm.attributesOfItem(atPath: sourcePath)
        let dates = [
            FileAttributeKey.modificationDate: before[.modificationDate],
            .creationDate: before[.creationDate],
        ].compactMapValues { $0 }

        let writer = try Writer(final: destination)
        defer { writer.discard() }
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            try writer.handle.write(contentsOf: chunk)
            size += Int64(chunk.count)
            progress(size)
        }
        let digest = Self.hex(hasher.finalize())

        try writer.finish()
        guard try Self.sha256(of: writer.temp, chunkSize: chunkSize) == digest else {
            throw CopyError.verificationFailed(destination)
        }
        let after = try fm.attributesOfItem(atPath: sourcePath)
        guard (after[.size] as? NSNumber)?.int64Value == size,
              after[.modificationDate] as? Date == before[.modificationDate] as? Date
        else { throw CopyError.sourceChanged(source) }
        try? fm.setAttributes(dates, ofItemAtPath: writer.temp.path(percentEncoded: false))
        guard rename(writer.temp.path(percentEncoded: false), destination.path(percentEncoded: false)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        writer.placed()
        return CopyResult(digest: digest, size: size, outcomes: [destination: .copied])
    }

    /// A copy whose bytes arrive in pieces rather than from a file — from the Photos
    /// library, say — and whose folder is only known once they've all arrived, because it
    /// comes from the date inside them.
    ///
    /// It keeps the promises `copy(_:to:)` keeps. The bytes go to a hidden temporary file
    /// in `staging`, are read back from disk and checked against what arrived, and only
    /// then move to their name with a rename that refuses to replace. A name already
    /// taken is accepted only by an identical file; a different one is left alone. Moving
    /// into place is a rename, so `staging` has to be on the same volume: the destination
    /// root.
    ///
    /// One writer at a time: PhotoKit calls back on a serial queue.
    public final class Incoming: Sendable {
        /// The name it will have, e.g. `IMG_1234.HEIC`.
        public let name: String
        /// Where the bytes are until they're placed. Read the date from here.
        public let temporary: URL
        private let state: Mutex<State>
        private let chunkSize: Int

        private struct State {
            var handle: FileHandle?
            var hasher = SHA256()
            var size: Int64 = 0
            var digest: String?
            var isPlaced = false
        }

        public init(name: String, staging: URL, chunkSize: Int = 8 << 20) throws {
            let fm = FileManager.default
            try VerifiedCopier.checkDrive(of: staging)
            let temporary = staging.appending(path: VerifiedCopier.temporaryName(for: name, tag: VerifiedCopier.newTag()))
            guard fm.createFile(atPath: temporary.path(percentEncoded: false), contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path(percentEncoded: false)])
            }
            let handle: FileHandle
            do {
                handle = try FileHandle(forWritingTo: temporary)
            } catch {
                try? fm.removeItem(at: temporary)
                throw error
            }
            self.name = name
            self.temporary = temporary
            self.chunkSize = chunkSize
            state = Mutex(State(handle: handle))
        }

        public func write(_ data: Data) throws {
            try state.withLock { state in
                guard let handle = state.handle else { throw CocoaError(.fileWriteUnknown) }
                state.hasher.update(data: data)
                try handle.write(contentsOf: data)
                state.size += Int64(data.count)
            }
        }

        /// Flushes to the disk and reads it back. Throws `verificationFailed` when the disk
        /// doesn't hold what arrived.
        public func finish() throws -> (digest: String, size: Int64) {
            try state.withLock { state in
                if let digest = state.digest { return (digest, state.size) }
                guard let handle = state.handle else { throw CocoaError(.fileWriteUnknown) }
                try handle.synchronize()
                try handle.close()
                state.handle = nil
                let digest = VerifiedCopier.hex(state.hasher.finalize())
                guard try VerifiedCopier.sha256(of: temporary, chunkSize: chunkSize) == digest else {
                    throw CopyError.verificationFailed(temporary.deletingLastPathComponent().appending(path: name))
                }
                state.digest = digest
                return (digest, state.size)
            }
        }

        /// Moves the finished copy to `final`, creating its folder. Never replaces: a file
        /// already there is hashed, and counts only when it's identical. Otherwise it's a
        /// `conflict`, and that file is left alone.
        public func place(at final: URL, dates: [FileAttributeKey: Any] = [:]) throws -> CopyOutcome {
            let digest = try finish().digest
            let fm = FileManager.default
            try VerifiedCopier.checkDrive(of: final)
            try fm.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !dates.isEmpty {
                try? fm.setAttributes(dates, ofItemAtPath: temporary.path(percentEncoded: false))
            }
            do {
                try VerifiedCopier.moveWithoutReplacing(temporary, to: final)
                state.withLock { $0.isPlaced = true }
                return .copied
            } catch {
                guard fm.fileExists(atPath: final.path(percentEncoded: false)) else { throw error }
            }
            guard try VerifiedCopier.sha256(of: final, chunkSize: chunkSize) == digest else {
                throw CopyError.conflict(final)
            }
            return .alreadyPresent
        }

        /// Closes and removes the temporary file unless it made it into place. Safe to call
        /// more than once.
        public func discard() {
            let isPlaced = state.withLock { state in
                try? state.handle?.close()
                state.handle = nil
                return state.isPlaced
            }
            if !isPlaced { try? FileManager.default.removeItem(at: temporary) }
        }
    }

    /// Refuses a destination whose drive has gone: its mount point isn't there, or is a
    /// folder left on the Mac's own disk (`isAvailableFolder`).
    ///
    /// An import and a mirror look at their roots before they start, and can then run for
    /// hours. Without this, a share that drops out halfway — one an automounter keeps in the
    /// home folder, where anything can make folders — would have its folders made again
    /// where it was, and every copy after that written to the Mac's own disk, read back, and
    /// counted as the backup. A file found in such a folder isn't the drive's copy either,
    /// so this is asked before anything is looked for, not just before writing.
    ///
    /// A few stats of the mount point, none of the destination's own folders: cheap enough
    /// for every file. A path that names no drive is the Mac's own disk, and always there.
    static func checkDrive(of destination: URL) throws {
        guard let mountPoint = destination.driveMountPoint,
              !URL(filePath: mountPoint, directoryHint: .isDirectory).isAvailableFolder
        else { return }
        throw CopyError.destinationUnavailable(destination)
    }

    /// SHA-256 of a file as it is on disk: `ContentHash.sha256(of:)`, the same hash the
    /// library index keeps.
    public static func sha256(of url: URL, chunkSize: Int = 8 << 20) throws -> String {
        try ContentHash.sha256(of: url, chunkSize: chunkSize)
    }

    /// Renames a finished copy to its name, unless the name is taken: then it throws, and
    /// what has the name is left alone.
    ///
    /// `moveItem` on its own checks first and renames after, so two copies finishing at
    /// the same moment could both find the name free, and the second would replace the
    /// first. `RENAME_EXCL` makes the check part of the rename. A volume that can't do
    /// that — some network shares — gets `moveItem`, which still never replaces a file
    /// that was there before it looked.
    static func moveWithoutReplacing(_ temporary: URL, to final: URL) throws {
        let from = temporary.path(percentEncoded: false)
        let to = final.path(percentEncoded: false)
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard code == ENOTSUP || code == EOPNOTSUPP || code == EINVAL else {
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO, userInfo: [NSFilePathErrorKey: to])
        }
        try FileManager.default.moveItem(at: temporary, to: final)
    }

    /// Removes temporary files an interrupted import left behind. It only ever touches
    /// names this copier creates, and only ones nothing has written to for `age`: an import's
    /// backup and a mirror can be copying into the same folder at once, and one's cleanup
    /// mustn't remove the other's copy in progress. A download waiting on iCloud can sit
    /// idle for minutes, hence an hour.
    public static func removeStalePartials(in folder: URL, untouchedFor age: TimeInterval = 3600) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { return }
        for name in names where isTemporary(name) {
            let url = folder.appending(path: name)
            // By when anything last happened to it: a finished copy about to be renamed has
            // had the source's old modification date put back, but setting it is a change.
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .attributeModificationDateKey])
            let touched = [values?.contentModificationDate, values?.attributeModificationDate].compactMap { $0 }.max()
            guard let touched, Date.now.timeIntervalSince(touched) >= age else { continue }
            try? fm.removeItem(at: url)
        }
    }

    static let temporarySuffix = ".photolibrarian-partial"

    /// For copies that can run side by side under the same name: two `IMG_0001.JPG`s from
    /// different years, both waiting for their day to be known, or an import's backup and
    /// a mirror copying the same photo into the same folder at once.
    static func temporaryName(for name: String, tag: String) -> String { ".\(name).\(tag)\(temporarySuffix)" }

    /// A short random tag that tells one copy's temporary file from another's.
    static func newTag() -> String { UUID().uuidString.prefix(8).lowercased() }

    /// Every form: tagged, and the untagged `.<name>.photolibrarian-partial` older builds wrote.
    static func isTemporary(_ name: String) -> Bool {
        name.hasPrefix(".") && name.hasSuffix(temporarySuffix)
    }

    static func hex(_ digest: SHA256.Digest) -> String { ContentHash.hex(digest) }

    /// A copy in progress, under a hidden temporary name next to where it will end up.
    ///
    /// The name is this copy's own. Two copies of one file into one folder at once — an
    /// import's backup and a mirror, say — would otherwise truncate each other's file.
    /// Each writes its own instead, and the second to finish finds the name taken, hashes
    /// what's there, and counts it as already present.
    private final class Writer {
        let final: URL
        let temp: URL
        let handle: FileHandle
        private var isClosed = false
        private var isPlaced = false

        init(final: URL) throws {
            let fm = FileManager.default
            let folder = final.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let temp = folder.appending(
                path: VerifiedCopier.temporaryName(for: final.lastPathComponent, tag: VerifiedCopier.newTag())
            )
            guard fm.createFile(atPath: temp.path(percentEncoded: false), contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temp.path(percentEncoded: false)])
            }
            do {
                handle = try FileHandle(forWritingTo: temp)
            } catch {
                try? fm.removeItem(at: temp)
                throw error
            }
            self.final = final
            self.temp = temp
        }

        /// Flushes to the disk and closes.
        func finish() throws {
            try handle.synchronize()
            try handle.close()
            isClosed = true
        }

        func placed() { isPlaced = true }

        /// Closes and removes the temporary file unless it made it into place.
        func discard() {
            if !isClosed { try? handle.close() }
            if !isPlaced { try? FileManager.default.removeItem(at: temp) }
        }
    }
}
