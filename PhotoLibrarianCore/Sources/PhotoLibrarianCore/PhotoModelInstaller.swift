import Foundation
import Synchronization

/// Puts the model that finds photos by a description in its folder (`PhotoModelFolder`):
/// downloaded from Hugging Face, or copied from a folder someone downloaded already. Only ever
/// when the user asks.
///
/// The files gather in `PhotoModelFolder.partial`, and each is read back from disk and checked by
/// size and SHA-256. Only when all of them are right is that folder renamed to the model's, in
/// one step, so half a download is never taken for a model. What's there when it's stopped — cancelled,
/// a network that went, the app quitting — stays, and the next go starts from there.
///
/// It deletes nothing but its own: a file by its exact path in `partial`, when what's in it is
/// wrong. A folder that's in the model's place without being a whole model is moved aside.
public struct PhotoModelInstaller: Sendable {
    public struct Progress: Sendable, Hashable {
        /// Of the whole model, with what an earlier go left.
        public var bytesDone: Int64
        public var byteCount: Int64
        public var filesDone: Int
        public var fileCount: Int
        /// The file it's on, by name.
        public var file: String
        /// Reading the file back, to check it.
        public var isChecking = false
    }

    public enum Outcome: Sendable, Hashable {
        /// Nothing to do.
        case alreadyThere
        /// `setAside` is where an incomplete folder that was in its place is now.
        case installed(setAside: URL?)
    }

    public enum Problem: Error, LocalizedError, Hashable {
        case notEnoughSpace(needed: Int64, available: Int64)
        /// It came whole, and isn't the file it should be. It's been discarded.
        case wrongContents(String)
        /// What's coming isn't the file: a network's sign-in page, say. Nothing's been kept of it.
        case unexpectedAnswer(String)
        case refused(status: Int)
        /// The folder to copy from lacks these, or they aren't the right size.
        case sourceIncomplete(URL, [String])
        /// Something that isn't a folder has the model's name.
        case placeTaken(URL)

        public var errorDescription: String? {
            switch self {
            case .notEnoughSpace(let needed, let available):
                """
                There isn't enough space: it needs \(needed.formatted(.byteCount(style: .file))), with room for the form \
                Core ML makes of it, and \(available.formatted(.byteCount(style: .file))) is free.
                """
            case .wrongContents(let file):
                "\(file) isn't the file it should be, so it wasn't kept."
            case .unexpectedAnswer(let file):
                "Something else came instead of \(file). A network that wants you to sign in first does that."
            case .refused(let status):
                "Hugging Face wouldn't give the file (HTTP \(status)). It may work later."
            case .sourceIncomplete(let folder, let files):
                """
                \(folder.path(percentEncoded: false)) doesn't have the whole model: missing, or not the right size, \
                is \(files[0])\(files.count > 1 ? " and \(files.count - 1) more" : "").
                """
            case .placeTaken(let url):
                "Something that isn't a folder is at \(url.path(percentEncoded: false)), where the model goes."
            }
        }
    }

    let folder: PhotoModelFolder
    /// The folder to copy from; nil when it's downloaded.
    let source: URL?
    var transport: any PhotoModelTransport
    var freeSpace: @Sendable (URL) -> Int64? = { $0.availableCapacity }
    /// Waited before asking again after a connection was lost, and longer each time.
    var retryDelay: Duration = .seconds(2)

    /// Downloads it, or copies it from `source`: a folder with the files as they are on the model's page.
    public init(folder: PhotoModelFolder, from source: URL? = nil) {
        self.folder = folder
        self.source = source
        transport = source == nil ? HTTPModelTransport() : FolderModelTransport()
    }

    /// Cancelling the task stops it at once.
    @concurrent
    public func install(progress: @escaping @Sendable (Progress) -> Void = { _ in }) async throws -> Outcome {
        guard folder.state != .ready else { return .alreadyThere }
        if let source {
            // Through links: that's what Hugging Face's own tools leave in a folder.
            let wrong = folder.files.filter { file in
                PhotoModelFolder.size(of: source.appending(path: file.path).resolvingSymlinksInPath()) != file.size
            }
            guard wrong.isEmpty else { throw Problem.sourceIncomplete(source, wrong.map(\.path)) }
        }
        try checkSpace()
        var before = Progress(bytesDone: 0, byteCount: folder.byteCount, filesDone: 0, fileCount: folder.files.count, file: "")
        for file in folder.files {
            try Task.checkCancellation()
            before.file = (file.path as NSString).lastPathComponent
            try await fetch(file) { [before] bytes, isChecking in
                var now = before
                now.bytesDone += bytes
                now.isChecking = isChecking
                progress(now)
            }
            before.bytesDone += file.size
            before.filesDone += 1
        }
        try Task.checkCancellation()
        return try place()
    }

    /// Room for what's still to come, and for Core ML's own form of the model, which is about as
    /// large again and is made at first use.
    private func checkSpace() throws {
        var place = folder.url.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: place.path(percentEncoded: false)), place.pathComponents.count > 1 {
            place.deleteLastPathComponent()
        }
        let needed = folder.byteCount - folder.partialByteCount + folder.byteCount
        if let available = freeSpace(place), available < needed {
            throw Problem.notEnoughSpace(needed: needed, available: available)
        }
    }

    /// One file, whole and checked, in `partial`.
    private func fetch(_ file: PhotoModelFolder.File, progress: @escaping @Sendable (Int64, Bool) -> Void) async throws {
        let target = folder.partial.appending(path: file.path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = PhotoModelFolder.size(of: target), size > file.size { try discard(target) }
        do {
            try await receive(file, into: target) { progress($0, false) }
            progress(file.size, true)
            guard try VerifiedCopier.sha256(of: target) == file.sha256 else { throw Problem.wrongContents(file.path) }
        } catch let problem as Problem {
            if case .wrongContents = problem { try discard(target) }
            throw problem
        }
    }

    /// Asks for what `target` lacks of the file, and again a few times when the connection's
    /// lost: from where it got to, and with nothing counted against it once it gets further.
    private func receive(_ file: PhotoModelFolder.File, into target: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var losses = 0
        while true {
            let offset = PhotoModelFolder.size(of: target) ?? 0
            progress(offset)
            guard offset < file.size else { return }
            let partial = try PartialFile(target, of: file)
            defer { partial.close() }
            do {
                try await transport.fetch((source ?? PhotoModelFolder.downloads).appending(path: file.path), from: offset) { start, length in
                    try partial.begin(at: start, length: length)
                } receive: { data in
                    progress(try partial.write(data))
                }
                try partial.finish()
                return
            } catch let error as URLError where [.networkConnectionLost, .timedOut].contains(error.code) {
                partial.close()
                losses = (PhotoModelFolder.size(of: target) ?? 0) > offset ? 1 : losses + 1
                guard losses <= 3 else { throw error }
                Log.library.notice("Lost the connection while downloading \(file.path, privacy: .public): asking again")
                try await Task.sleep(for: retryDelay * losses)
            }
        }
    }

    /// Only ever a file the installer made, by its exact path.
    private func discard(_ target: URL) throws {
        try FileManager.default.removeItem(at: target)
    }

    /// Everything's there and checked: one rename makes it the model.
    private func place() throws -> Outcome {
        var setAside: URL?
        let path = folder.url.path(percentEncoded: false)
        // Whatever's there, a link that leads nowhere too.
        if (try? FileManager.default.attributesOfItem(atPath: path)) != nil {
            switch folder.state {
            // Put there by hand meanwhile.
            case .ready: return .alreadyThere
            case .missing: throw Problem.placeTaken(folder.url)
            case .incomplete: setAside = try moveAside()
            }
        }
        do {
            try VerifiedCopier.moveWithoutReplacing(folder.partial, to: folder.url)
        } catch {
            if let setAside { try? VerifiedCopier.moveWithoutReplacing(setAside, to: folder.url) }
            throw error
        }
        return .installed(setAside: setAside)
    }

    /// A folder that isn't a whole model isn't the app's to delete: it gets a name that's free.
    private func moveAside() throws -> URL {
        let parent = folder.url.deletingLastPathComponent()
        var number = 1
        while true {
            let name = "\(folder.url.lastPathComponent)-incomplete" + (number > 1 ? "-\(number)" : "")
            let aside = parent.appending(path: name, directoryHint: .isDirectory)
            do {
                try VerifiedCopier.moveWithoutReplacing(folder.url, to: aside)
                return aside
            } catch let error as POSIXError where error.code == .EEXIST && number < 100 {
                number += 1
            }
        }
    }
}

/// The part of a file that's there, and what's added to it. Written from wherever the transport
/// gives its bytes, one piece at a time.
private final class PartialFile: Sendable {
    private struct State {
        var handle: FileHandle?
        var size: Int64
    }

    private let file: PhotoModelFolder.File
    private let state: Mutex<State>

    init(_ url: URL, of file: PhotoModelFolder.File) throws {
        self.file = file
        let path = url.path(percentEncoded: false)
        if !FileManager.default.fileExists(atPath: path), !FileManager.default.createFile(atPath: path, contents: nil) {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
        let handle = try FileHandle(forWritingTo: url)
        let size = Int64(try handle.seekToEnd())
        state = Mutex(State(handle: handle, size: size))
    }

    /// The bytes that come start at `start`, which is the file's beginning when the server doesn't
    /// go on from where it was asked to. Checked before anything that's there is given up.
    func begin(at start: Int64, length: Int64?) throws {
        try state.withLock { state in
            guard start <= state.size, length.map({ start + $0 == file.size }) ?? true else {
                throw PhotoModelInstaller.Problem.unexpectedAnswer(file.path)
            }
            try state.handle?.truncate(atOffset: UInt64(start))
            state.size = start
        }
    }

    /// Gives how much of the file there is now.
    func write(_ data: Data) throws -> Int64 {
        try state.withLock { state in
            guard let handle = state.handle else { throw CancellationError() }
            guard state.size + Int64(data.count) <= file.size else {
                throw PhotoModelInstaller.Problem.wrongContents(file.path)
            }
            try handle.write(contentsOf: data)
            state.size += Int64(data.count)
            return state.size
        }
    }

    /// Flushes it to the disk. It has to be whole.
    func finish() throws {
        try state.withLock { state in
            guard state.size == file.size else { throw PhotoModelInstaller.Problem.wrongContents(file.path) }
            try state.handle?.synchronize()
        }
        close()
    }

    func close() {
        state.withLock { state in
            try? state.handle?.close()
            state.handle = nil
        }
    }
}

// MARK: - Where the files come from

/// Gets a file's bytes from an offset on. `begin` is told where they start and how many are
/// coming, if that's known; then `receive` gets them in order, one call at a time. What either throws
/// ends the fetch, and is thrown by it.
protocol PhotoModelTransport: Sendable {
    func fetch(
        _ url: URL, from offset: Int64,
        begin: @escaping @Sendable (_ start: Int64, _ length: Int64?) throws -> Void,
        receive: @escaping @Sendable (Data) throws -> Void
    ) async throws
}

/// Copies from a folder.
struct FolderModelTransport: PhotoModelTransport {
    func fetch(
        _ url: URL, from offset: Int64,
        begin: @escaping @Sendable (Int64, Int64?) throws -> Void,
        receive: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        try handle.seek(toOffset: UInt64(offset))
        try begin(offset, size - offset)
        while let data = try handle.read(upToCount: 4 << 20), !data.isEmpty {
            try Task.checkCancellation()
            try receive(data)
        }
    }
}

/// Downloads. Nothing about the user or the Mac goes with a request: no cookies, and neither the
/// app's version nor the user's languages, which `URLSession` would send by itself.
struct HTTPModelTransport: PhotoModelTransport {
    static func request(_ url: URL, from offset: Int64) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("PhotoLibrarian", forHTTPHeaderField: "User-Agent")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        // Compressed, a range would be of something else.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        return request
    }

    /// Where the bytes of an answer start: `bytes 100-199/200`.
    static func start(of answer: HTTPURLResponse) -> Int64? {
        switch answer.statusCode {
        case 200: 0
        case 206:
            answer.value(forHTTPHeaderField: "Content-Range")?.split(separator: " ").last?.split(separator: "-").first
                .flatMap { Int64($0) }
        default: nil
        }
    }

    func fetch(
        _ url: URL, from offset: Int64,
        begin: @escaping @Sendable (Int64, Int64?) throws -> Void,
        receive: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        try Task.checkCancellation()
        let download = Download(begin: begin, receive: receive)
        let session = URLSession(configuration: .ephemeral, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: Self.request(url, from: offset))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.start(task, continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// The session's delegate rather than its async bytes: those come one at a time.
    private final class Download: NSObject, URLSessionDataDelegate {
        private struct State {
            var continuation: CheckedContinuation<Void, any Error>?
            /// Why it was stopped from here, rather than the error stopping it gives.
            var problem: (any Error)?
        }

        private let begin: @Sendable (Int64, Int64?) throws -> Void
        private let receive: @Sendable (Data) throws -> Void
        private let state = Mutex(State())

        init(begin: @escaping @Sendable (Int64, Int64?) throws -> Void, receive: @escaping @Sendable (Data) throws -> Void) {
            self.begin = begin
            self.receive = receive
        }

        func start(_ task: URLSessionDataTask, _ continuation: CheckedContinuation<Void, any Error>) {
            state.withLock { $0.continuation = continuation }
            task.resume()
        }

        private func stop(_ task: URLSessionTask, _ problem: any Error) {
            state.withLock { if $0.problem == nil { $0.problem = problem } }
            task.cancel()
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            do {
                guard let answer = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                guard let start = HTTPModelTransport.start(of: answer) else {
                    throw PhotoModelInstaller.Problem.refused(status: answer.statusCode)
                }
                try begin(start, answer.expectedContentLength >= 0 ? answer.expectedContentLength : nil)
                completionHandler(.allow)
            } catch {
                state.withLock { $0.problem = error }
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            do { try receive(data) } catch { stop(dataTask, error) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (continuation, problem) = state.withLock { state in
                defer { state.continuation = nil }
                return (state.continuation, state.problem)
            }
            if let problem {
                continuation?.resume(throwing: problem)
            } else if let error {
                continuation?.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
            } else {
                continuation?.resume()
            }
        }
    }
}
