import CryptoKit
import Foundation

public enum CopyError: Error, LocalizedError, Sendable {
    /// A different file already has this name. It was left alone.
    case conflict(URL)
    /// The copy read back differently from the source.
    case verificationFailed(URL)
    /// The source didn't match the hash it was expected to have.
    case sourceChanged(URL)

    public var errorDescription: String? {
        switch self {
        case .conflict(let url):
            "A different file named \(url.lastPathComponent) is already in \(url.deletingLastPathComponent().path(percentEncoded: false)). It was left alone."
        case .verificationFailed(let url):
            "The copy of \(url.lastPathComponent) didn't read back the same as the original, so it was discarded."
        case .sourceChanged(let url):
            "\(url.lastPathComponent) no longer matches what was imported, so it wasn't copied."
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
/// looks complete.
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
                // `moveItem` refuses to replace, so a name taken since the check above wins.
                try fm.moveItem(at: writer.temp, to: writer.final)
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

    /// SHA-256 of a file as it is on disk. `F_NOCACHE` asks for the disk rather than the
    /// cache a write just filled. On a network share the server may still answer from
    /// its own cache.
    public static func sha256(of url: URL, chunkSize: Int = 8 << 20) throws -> String {
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        _ = fcntl(descriptor, F_NOCACHE, 1)
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }

    /// Removes temporary files an interrupted import left behind. It only ever touches
    /// names this copier creates.
    public static func removeStalePartials(in folder: URL) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { return }
        for name in names where isTemporary(name) {
            try? fm.removeItem(at: folder.appending(path: name))
        }
    }

    static let temporarySuffix = ".photolibrarian-partial"

    static func temporaryName(for name: String) -> String { ".\(name)\(temporarySuffix)" }

    static func isTemporary(_ name: String) -> Bool {
        name.hasPrefix(".") && name.hasSuffix(temporarySuffix)
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// A copy in progress, under a hidden temporary name next to where it will end up.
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
            let temp = folder.appending(path: VerifiedCopier.temporaryName(for: final.lastPathComponent))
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
