import CryptoKit
import Foundation

public enum ContentHashError: Error, LocalizedError, Sendable, Equatable {
    /// Its size or modification date changed while it was read: something was writing it.
    case changedWhileRead(URL)
    /// It ended before its size said it would, though nothing seemed to change it.
    case endedEarly(URL)
    /// A folder, say.
    case notAFile(URL)

    public var errorDescription: String? {
        switch self {
        case .changedWhileRead(let url):
            "\(url.lastPathComponent) changed while it was being read."
        case .endedEarly(let url):
            "\(url.lastPathComponent) ended before its size said it would."
        case .notAFile(let url):
            "\(url.path(percentEncoded: false)) isn't a file."
        }
    }
}

/// Fingerprints of what's in a file, for telling which files are the same photo whatever
/// they're called and whichever drive they're on.
///
/// Two, from cheap to certain. `quick(of:)` reads the ends of a file, however big it is,
/// and only sorts: which files could be copies of each other at all. `sha256(of:)` reads
/// every byte, and is what an import records (`importedFile.sha256`). Both are stored and
/// compared later, so their formats are pinned (`ContentHashTests`): changing either makes
/// every stored value wrong.
public enum ContentHash {
    public struct QuickRead: Sendable, Equatable {
        /// SHA-256, hex, of the size and the two ends. See `quick(of:edge:)`.
        public let quick: String
        /// The whole file's SHA-256, when it was small enough to be read whole anyway.
        public let full: String?
    }

    /// SHA-256 of a file as it is on disk, lower-case hex. `F_NOCACHE` asks for the disk
    /// rather than the cache a write just filled. On a network share the server may still
    /// answer from its own cache.
    public static func sha256(of url: URL, chunkSize: Int = 8 << 20) throws -> String {
        let handle = try openFromDisk(url)
        defer { try? handle.close() }
        return try digest(of: handle, chunkSize: chunkSize).digest
    }

    /// A fingerprint from a file's size and its two ends, for finding what could be copies
    /// of each other without reading every file whole.
    ///
    /// It's the SHA-256, lower-case hex, of three things in this order: the size as an
    /// 8-byte little-endian `UInt64`, the first `edge` bytes, and the last `edge` bytes. A
    /// file no bigger than `2 * edge` is read whole instead, which costs no more; its ends
    /// are then its first and last `min(edge, size)` bytes, overlapping, so the definition
    /// is the same for every size, and it gets its whole-file hash as `full` too (the value
    /// `sha256(of:)` gives). `edge` is part of the format: digests taken with different
    /// edges never match.
    ///
    /// What a match may claim. Different quick digests are certain: the files differ. The
    /// same quick digest only says the files are *probably* the same. It never sees the
    /// middle of a file, which is where bit rot or a torn copy would be. So it can group
    /// files and say "probably a copy", but it must never drive an action — removing
    /// something, replacing it, or counting it as backed up. Anything acted on is read
    /// whole again first, with `ContentCheck.verify`.
    ///
    /// A file whose size or modification date changed while it was read isn't
    /// fingerprinted (`changedWhileRead`), as `VerifiedCopier` won't copy one: what was
    /// read could be half of the old file and half of the new. Nor is one that ends before
    /// its size said (`endedEarly`).
    public static func quick(of url: URL, edge: Int = 64 << 10) throws -> QuickRead {
        try quick(of: url, edge: edge, afterFirstRead: {})
    }

    /// `afterFirstRead` is a test seam: it runs between the reads, before the file is
    /// looked at again.
    static func quick(of url: URL, edge: Int, afterFirstRead: () throws -> Void) throws -> QuickRead {
        precondition(edge > 0, "A quick digest needs ends to read.")
        let before = try Stamp(of: url)
        let handle = try openFromDisk(url)
        defer { try? handle.close() }
        let descriptor = handle.fileDescriptor

        let size = before.size
        let head: Data
        let tail: Data
        let full: String?
        let complete: Bool
        if size <= 2 * Int64(edge) {
            let whole = try read(descriptor, at: 0, count: Int(size))
            try afterFirstRead()
            head = whole.prefix(edge)
            tail = whole.suffix(edge)
            full = hex(SHA256.hash(data: whole))
            complete = whole.count == size
        } else {
            head = try read(descriptor, at: 0, count: edge)
            try afterFirstRead()
            tail = try read(descriptor, at: size - Int64(edge), count: edge)
            full = nil
            complete = head.count == edge && tail.count == edge
        }
        // Changed first: a file cut short while it was read ends early because it changed.
        guard try Stamp(of: url) == before else { throw ContentHashError.changedWhileRead(url) }
        guard complete else { throw ContentHashError.endedEarly(url) }

        var hasher = SHA256()
        withUnsafeBytes(of: UInt64(size).littleEndian) { hasher.update(bufferPointer: $0) }
        hasher.update(data: head)
        hasher.update(data: tail)
        return QuickRead(quick: hex(hasher.finalize()), full: full)
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Opens a file to be read from the disk: see `sha256(of:)`.
    static func openFromDisk(_ url: URL) throws -> FileHandle {
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        _ = fcntl(descriptor, F_NOCACHE, 1)
        return handle
    }

    /// Hashes the rest of an open file, `chunkSize` at a time, calling `eachChunk` before
    /// every read: a cancellation check, say. Returns the hash and how many bytes it read.
    static func digest(
        of handle: FileHandle,
        chunkSize: Int,
        eachChunk: () throws -> Void = {}
    ) throws -> (digest: String, size: Int64) {
        var hasher = SHA256()
        var size: Int64 = 0
        while true {
            try eachChunk()
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (hex(hasher.finalize()), size)
    }

    /// Up to `count` bytes from `offset`: fewer only where the file ends first.
    private static func read(_ descriptor: Int32, at offset: Int64, count: Int) throws -> Data {
        var data = Data(count: count)
        let done = try data.withUnsafeMutableBytes { buffer in
            var done = 0
            while done < count {
                let n = pread(descriptor, buffer.baseAddress! + done, count - done, off_t(offset) + off_t(done))
                if n > 0 {
                    done += n
                } else if n == 0 {
                    break
                } else if errno != EINTR {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            return done
        }
        data.count = done
        return data
    }

    /// What says a file is still the one that was read: its size and modification date,
    /// the two things `VerifiedCopier` and rsync go by. `stat` follows a symlink, as `open`
    /// does, so both see the same file.
    struct Stamp: Equatable {
        let size: Int64
        let seconds: Int
        let nanoseconds: Int

        init(of url: URL) throws {
            var info = stat()
            guard stat(url.path(percentEncoded: false), &info) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            // Opening a named pipe would wait for a writer that never comes.
            guard info.st_mode & S_IFMT == S_IFREG else { throw ContentHashError.notAFile(url) }
            size = Int64(info.st_size)
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }
}
