import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PhotoLibrarianCore

/// Getting the model, with a small one and a server that's a dictionary.
struct PhotoModelInstallerTests {
    private static let contents: [(path: String, data: Data)] = [
        ("images.mlpackage/Manifest.json", Data("{}".utf8)),
        ("images.mlpackage/Data/weights/weight.bin", Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })),
        ("tokenizer.json", Data((0..<5_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })),
    ]
    private static let weights = contents[1]
    private static let total = Int64(contents.reduce(0) { $0 + $1.data.count })

    private static func folder(_ scratch: Scratch) -> PhotoModelFolder {
        PhotoModelFolder(
            url: scratch.path("Models/siglip"), compiled: scratch.path("compiled"),
            files: contents.map { file in
                PhotoModelFolder.File(
                    path: file.path, size: Int64(file.data.count), sha256: ContentHash.hex(SHA256.hash(data: file.data))
                )
            }
        )
    }

    private static func installer(_ folder: PhotoModelFolder, _ server: Server) -> PhotoModelInstaller {
        var installer = PhotoModelInstaller(folder: folder)
        installer.transport = server
        installer.freeSpace = { _ in .max }
        installer.retryDelay = .zero
        return installer
    }

    private static func holdsTheModel(_ folder: PhotoModelFolder) throws -> Bool {
        try contents.allSatisfy { try Data(contentsOf: folder.url.appending(path: $0.path)) == $0.data }
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    @Test func aWholeDownloadLandsInPlace() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        let server = Server(Self.contents)
        let reports = Mutex<[PhotoModelInstaller.Progress]>([])

        let outcome = try await Self.installer(folder, server).install { progress in reports.withLock { $0.append(progress) } }

        #expect(outcome == .installed(setAside: nil))
        #expect(folder.state == .ready)
        #expect(try Self.holdsTheModel(folder))
        #expect(try Fixture.names(in: scratch.path("Models")) == ["siglip"])
        // From the pinned revision, and nowhere else.
        #expect(server.asked.map(\.url.absoluteString) == Self.contents.map {
            "https://huggingface.co/FluidInference/siglip2-base-patch16-256-coreml/resolve/524a5a7d666f23002853831915cf1cc13734f73f/\($0.path)"
        })
        let done = reports.withLock { $0 }
        #expect(done.map(\.bytesDone) == done.map(\.bytesDone).sorted())
        #expect(done.last?.bytesDone == Self.total)
        #expect(done.allSatisfy { $0.byteCount == Self.total })
    }

    @Test func aModelThatsThereIsLeftAlone() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        _ = try await Self.installer(folder, Server(Self.contents)).install()

        let server = Server(Self.contents)
        var installer = Self.installer(folder, server)
        installer.freeSpace = { _ in 0 }
        #expect(try await installer.install() == .alreadyThere)
        #expect(server.asked.isEmpty)
        #expect(!Self.exists(folder.partial))
    }

    /// The right size and the wrong bytes, too few, and too many.
    @Test(arguments: [
        Data(repeating: 1, count: weights.data.count), weights.data.dropLast(), weights.data + [0],
    ]) func aWrongFileIsRefused(_ wrong: Data) async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        let server = Server(Self.contents)
        server.serve(wrong, at: Self.weights.path)

        await #expect(throws: PhotoModelInstaller.Problem.wrongContents(Self.weights.path)) {
            try await Self.installer(folder, server).install()
        }
        #expect(folder.state == .missing)
        #expect(!Self.exists(folder.partial.appending(path: Self.weights.path)))
        // What was right before it is kept, and the next go only asks for the rest.
        let next = Server(Self.contents)
        _ = try await Self.installer(folder, next).install()
        #expect(next.asked.map(\.url.lastPathComponent) == ["weight.bin", "tokenizer.json"])
        #expect(try Self.holdsTheModel(folder))
    }

    /// A network's sign-in page says how long it is, and it isn't as long as the file: what was
    /// downloaded before isn't given up for it.
    @Test func aSignInPageCostsNothing() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        let half = Self.weights.data.prefix(40_000)
        try Self.leave(half, at: Self.weights.path, in: folder)
        let server = Server(Self.contents, saysLength: true, goesOn: false)
        server.serve(Data("<html>".utf8), at: Self.weights.path)

        await #expect(throws: PhotoModelInstaller.Problem.unexpectedAnswer(Self.weights.path)) {
            try await Self.installer(folder, server).install()
        }
        #expect(try Data(contentsOf: folder.partial.appending(path: Self.weights.path)) == half)
        #expect(folder.state == .missing)
    }

    @Test func cancellingLeavesWhatCameAndNoModel() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        let server = Server(Self.contents, stallsAfter: 30_000)
        let task = Task { try await Self.installer(folder, server).install() }
        while folder.partialByteCount < 30_000 { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(folder.state == .missing)
        #expect(!Self.exists(folder.url))
        #expect(folder.partialByteCount == 30_002)

        // And the next go starts there.
        let next = Server(Self.contents)
        _ = try await Self.installer(folder, next).install()
        #expect(next.asked.map(\.offset) == [30_000, 0])
        #expect(try Self.holdsTheModel(folder))
    }

    @Test func aServerThatStartsOverIsStartedOverWith() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        try Self.leave(Self.weights.data.prefix(40_000), at: Self.weights.path, in: folder)
        _ = try await Self.installer(folder, Server(Self.contents, goesOn: false)).install()
        #expect(try Self.holdsTheModel(folder))
    }

    /// Half a file that isn't this file's: found out at the end, and got rid of.
    @Test func aWrongPartIsntBuiltOn() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        try Self.leave(Data(repeating: 9, count: 40_000), at: Self.weights.path, in: folder)
        await #expect(throws: PhotoModelInstaller.Problem.self) {
            try await Self.installer(folder, Server(Self.contents)).install()
        }
        #expect(!Self.exists(folder.partial.appending(path: Self.weights.path)))
        _ = try await Self.installer(folder, Server(Self.contents)).install()
        #expect(try Self.holdsTheModel(folder))
    }

    @Test func aLostConnectionIsPickedUpAgain() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        let server = Server(Self.contents, losesConnectionEvery: 30_000)
        _ = try await Self.installer(folder, server).install()
        #expect(server.asked.map(\.offset) == [0, 0, 30_000, 60_000, 90_000, 0])
        #expect(try Self.holdsTheModel(folder))

        // Not for ever: a connection that gets nowhere is an error to show.
        let other = try Scratch()
        let gone = Server(Self.contents, losesConnectionEvery: 0)
        await #expect(throws: URLError.self) { try await Self.installer(Self.folder(other), gone).install() }
        #expect(gone.asked.count == 4)
    }

    /// Room for the model, and for as much again: Core ML's own form of it.
    @Test func tooLittleSpaceIsRefused() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        let server = Server(Self.contents)
        var installer = Self.installer(folder, server)
        installer.freeSpace = { _ in 2 * Self.total - 1 }
        await #expect(throws: PhotoModelInstaller.Problem.notEnoughSpace(needed: 2 * Self.total, available: 2 * Self.total - 1)) {
            try await installer.install()
        }
        #expect(server.asked.isEmpty)
        #expect(!Self.exists(scratch.path("Models")))

        // What's there already needn't fit again.
        try Self.leave(Self.weights.data.prefix(1), at: Self.weights.path, in: folder)
        #expect(try await installer.install() == .installed(setAside: nil))
    }

    @Test func aFolderSomeoneDownloadedIsCopied() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        let given = scratch.path("Downloads/model")
        for file in Self.contents { try Self.put(file.data, at: given.appending(path: file.path)) }
        // As Hugging Face's own tools keep a download: links to the files.
        let blob = scratch.path("blob")
        try FileManager.default.moveItem(at: given.appending(path: "tokenizer.json"), to: blob)
        try FileManager.default.createSymbolicLink(at: given.appending(path: "tokenizer.json"), withDestinationURL: blob)

        #expect(try await PhotoModelInstaller(folder: folder, from: given).install() == .installed(setAside: nil))
        #expect(try Self.holdsTheModel(folder))
        let tokenizer = folder.url.appending(path: "tokenizer.json").path(percentEncoded: false)
        #expect(try FileManager.default.attributesOfItem(atPath: tokenizer)[.type] as? FileAttributeType == .typeRegular)
        // The folder it came from is as it was.
        #expect(try Fixture.names(in: given) == ["images.mlpackage", "tokenizer.json"])
    }

    @Test func aFolderIsCheckedLikeADownload() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        let given = scratch.path("given")
        await #expect(throws: PhotoModelInstaller.Problem.sourceIncomplete(given, Self.contents.map(\.path))) {
            try await PhotoModelInstaller(folder: folder, from: given).install()
        }
        for file in Self.contents.dropLast() { try Self.put(file.data, at: given.appending(path: file.path)) }
        await #expect(throws: PhotoModelInstaller.Problem.sourceIncomplete(given, ["tokenizer.json"])) {
            try await PhotoModelInstaller(folder: folder, from: given).install()
        }
        try Self.put(Data(count: 5_000), at: given.appending(path: "tokenizer.json"))
        await #expect(throws: PhotoModelInstaller.Problem.wrongContents("tokenizer.json")) {
            try await PhotoModelInstaller(folder: folder, from: given).install()
        }
        #expect(folder.state == .missing)
        #expect(Self.exists(given.appending(path: "tokenizer.json")))
    }

    /// What someone put there by hand isn't the app's to delete.
    @Test func anIncompleteFolderIsMovedAsideNotDeleted() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        try Self.put(Data("mine".utf8), at: folder.url.appending(path: "notes.txt"))
        try Self.put(Data(), at: scratch.path("Models/siglip-incomplete/older.txt"))

        let outcome = try await Self.installer(folder, Server(Self.contents)).install()
        #expect(outcome == .installed(setAside: scratch.path("Models").appending(path: "siglip-incomplete-2", directoryHint: .isDirectory)))
        #expect(try Data(contentsOf: scratch.path("Models/siglip-incomplete-2/notes.txt")) == Data("mine".utf8))
        #expect(try Fixture.names(in: scratch.path("Models/siglip-incomplete")) == ["older.txt"])
        #expect(try Self.holdsTheModel(folder))
    }

    @Test func aFileInItsPlaceIsLeftAlone() async throws {
        let scratch = try Scratch()
        let folder = Self.folder(scratch)
        try Self.put(Data("mine".utf8), at: folder.url)
        await #expect(throws: PhotoModelInstaller.Problem.placeTaken(folder.url)) {
            try await Self.installer(folder, Server(Self.contents)).install()
        }
        #expect(try Data(contentsOf: folder.url) == Data("mine".utf8))
    }

    @Test func aRequestSaysNothingAboutTheUser() throws {
        let request = HTTPModelTransport.request(PhotoModelFolder.downloads.appending(path: "tokenizer.json"), from: 100)
        #expect(request.allHTTPHeaderFields == [
            "User-Agent": "PhotoLibrarian", "Accept-Language": "*", "Accept-Encoding": "identity", "Range": "bytes=100-",
        ])
        func answer(_ status: Int, _ range: String?) throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(url: PhotoModelFolder.source, statusCode: status, httpVersion: nil, headerFields: range.map { ["Content-Range": $0] }))
        }
        #expect(HTTPModelTransport.start(of: try answer(206, "bytes 100-199/200")) == 100)
        #expect(HTTPModelTransport.start(of: try answer(200, nil)) == 0)
        #expect(HTTPModelTransport.start(of: try answer(404, nil)) == nil)
    }

    /// What's pinned is what the encoder reads, with a hash for each.
    @Test func everyFileHasAHash() {
        #expect(PhotoModelFolder.files.count == 7)
        #expect(PhotoModelFolder.files.allSatisfy { $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) })
        #expect(Set(PhotoModelFolder.files.map(\.sha256)).count == 7)
    }

    private static func put(_ data: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// As a download that was stopped leaves it.
    private static func leave(_ data: Data, at path: String, in folder: PhotoModelFolder) throws {
        try put(data, at: folder.partial.appending(path: path))
    }
}

/// Stands in for Hugging Face.
private final class Server: PhotoModelTransport {
    struct Asked: Sendable {
        let url: URL
        let offset: Int64
    }

    private struct State {
        var files: [String: Data]
        var asked: [Asked] = []
    }

    private let state: Mutex<State>
    private let saysLength: Bool
    private let goesOn: Bool
    private let stallsAfter: Int?
    private let losesConnectionEvery: Int?

    /// `goesOn`: it gives the rest of a file when that's asked for, rather than all of it.
    init(
        _ files: [(path: String, data: Data)], saysLength: Bool = false, goesOn: Bool = true, stallsAfter: Int? = nil,
        losesConnectionEvery: Int? = nil
    ) {
        state = Mutex(State(files: Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.data) })))
        self.saysLength = saysLength
        self.goesOn = goesOn
        self.stallsAfter = stallsAfter
        self.losesConnectionEvery = losesConnectionEvery
    }

    var asked: [Asked] { state.withLock { $0.asked } }

    func serve(_ data: Data, at path: String) { state.withLock { $0.files[path] = data } }

    func fetch(
        _ url: URL, from offset: Int64,
        begin: @escaping @Sendable (Int64, Int64?) throws -> Void,
        receive: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        let data = try state.withLock { state in
            state.asked.append(Asked(url: url, offset: offset))
            guard let file = state.files.first(where: { url.path(percentEncoded: false).hasSuffix("/\($0.key)") }) else {
                throw PhotoModelInstaller.Problem.refused(status: 404)
            }
            return file.value
        }
        let start = goesOn ? Int(offset) : 0
        let rest = Data(data.dropFirst(start))
        try begin(Int64(start), saysLength ? Int64(rest.count) : nil)
        var sent = 0
        while sent < rest.count {
            if let stallsAfter, sent >= stallsAfter { try await Task.sleep(for: .seconds(60)) }
            if let losesConnectionEvery, sent >= losesConnectionEvery { throw URLError(.networkConnectionLost) }
            let piece = rest.dropFirst(sent).prefix(1_000)
            try receive(Data(piece))
            sent += piece.count
        }
    }
}
