import Foundation

/// The check before acting on "these files are the same": every copy read again, whole,
/// at the time of the action.
///
/// A hash in the library index says what a file was when it was read, and a quick match
/// (`ContentHash.quick`) only that two files are probably the same. Anything that acts on
/// sameness — removing one of two copies, say, or counting a file as backed up — calls this
/// first, the way `PhotosRemoval.check` looks at the drives again before a removal. Only
/// `identical` counts. Every other verdict means the action doesn't happen.
public enum ContentCheck {
    public enum Verdict: Sendable, Hashable {
        /// Read whole just now, and every byte is what was expected.
        case identical
        /// Nothing at that path. A drive that isn't connected is this too.
        case missing
        /// Not the size expected, so it can't be the same file and wasn't read. The size
        /// it is.
        case differentSize(Int64)
        /// The size expected, but not the bytes.
        case differentContent
        /// Its size or modification date changed while it was read, so what was read says
        /// nothing about what's there now.
        case changedWhileRead
        /// It couldn't be read, and why.
        case unreadable(String)
    }

    public struct CopyCheck: Sendable, Hashable {
        public let url: URL
        public let verdict: Verdict
    }

    /// Reads every copy again, whole, and says of each whether it's the file with this
    /// SHA-256 (as `ContentHash.sha256(of:)` gives it) and size, in the order given.
    ///
    /// One copy at a time, on purpose. Copies are often on the same drive or the same
    /// network share, and reading one device from several places at once only slows each
    /// read down.
    ///
    /// Throws only `CancellationError`, checked between chunks and between copies: a check
    /// that was stopped has no answer, and mustn't be mistaken for one.
    @concurrent
    public static func verify(
        _ copies: [URL],
        sha256: String,
        size: Int64,
        chunkSize: Int = 8 << 20
    ) async throws -> [CopyCheck] {
        let expected = sha256.lowercased()
        var checks: [CopyCheck] = []
        for url in copies {
            try Task.checkCancellation()
            let verdict = try check(url, sha256: expected, size: size, chunkSize: chunkSize) {
                try Task.checkCancellation()
            }
            checks.append(CopyCheck(url: url, verdict: verdict))
        }
        return checks
    }

    /// One copy. `eachChunk` runs before every read; the only error it lets through is
    /// `CancellationError`.
    static func check(
        _ url: URL,
        sha256: String,
        size: Int64,
        chunkSize: Int,
        eachChunk: () throws -> Void
    ) throws -> Verdict {
        do {
            let before = try ContentHash.Stamp(of: url)
            guard before.size == size else { return .differentSize(before.size) }
            let handle = try ContentHash.openFromDisk(url)
            defer { try? handle.close() }
            let read = try ContentHash.digest(of: handle, chunkSize: chunkSize, eachChunk: eachChunk)
            guard try ContentHash.Stamp(of: url) == before else { return .changedWhileRead }
            guard read.size >= size else {
                return .unreadable(ContentHashError.endedEarly(url).localizedDescription)
            }
            return read.size == size && read.digest == sha256 ? .identical : .differentContent
        } catch let error as CancellationError {
            throw error
        } catch let error as POSIXError where error.code == .ENOENT {
            return .missing
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }
}
