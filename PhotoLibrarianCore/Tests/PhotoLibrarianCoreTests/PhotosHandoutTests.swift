import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import PhotoLibrarianCore

/// Stands in for PhotoKit: gives each of an asset's files bytes of its own, in pieces.
private final class FakePhotos: PhotosFileReader {
    enum Ending { case whole, lost, short, empty, stalls }

    let ending: Ending
    /// The files read, in order.
    let reads = Mutex<[PhotosFile]>([])
    /// Told once the first piece has been handed over.
    let started: AsyncStream<Void>
    private let start: AsyncStream<Void>.Continuation

    init(_ ending: Ending = .whole) {
        self.ending = ending
        (started, start) = AsyncStream.makeStream()
    }

    static func bytes(of file: PhotosFile) -> Data {
        let seed = file.filename.utf8.reduce(UInt8(1)) { $0 &+ $1 }
        return Data((0..<Int(file.size ?? 90_000)).map { UInt8(truncatingIfNeeded: $0 &* 31) &+ seed })
    }

    func read(
        _ file: PhotosFile, of assetID: String, name: String, into write: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        reads.withLock { $0.append(file) }
        if ending == .empty { return }
        let data = Self.bytes(of: file)
        var offset = 0
        while offset < data.count {
            let end = min(offset + 16_384, data.count)
            try write(data[offset..<end])
            offset = end
            start.yield()
            switch ending {
            case .lost: throw URLError(.networkConnectionLost)
            case .short: return
            case .stalls: try await Task.sleep(for: .seconds(60))
            default: break
            }
        }
    }
}

/// What a photo in the Photos library hands over: which of its files, under what name, and that
/// nothing's left of one that didn't arrive.
struct PhotosHandoutTests {
    private static let taken = try! Fixture.date("2025-08-04T12:00:00Z")

    private static func file(_ version: PhotosFile.Version, _ name: String, _ type: UTType, size: Int64? = 90_000) -> PhotosFile {
        PhotosFile(version: version, filename: name, type: type, size: size)
    }

    private static func asset(
        _ files: [PhotosFile], video: Bool = false, edited: Bool = false, slow: Bool = false, modified: Date? = nil
    ) -> PhotosAssetFiles {
        PhotosAssetFiles(
            id: "A", created: taken, modified: modified, isVideo: video, isEdited: edited, isSlowMotion: slow, files: files
        )
    }

    private static let heic = file(.original(.photo), "IMG_0001.HEIC", .heic)
    private static let movie = file(.original(.liveMovie), "IMG_0001.MOV", .quickTimeMovie)
    private static let dng = UTType(filenameExtension: "dng")!

    // MARK: Which file

    struct Case: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let asset: PhotosAssetFiles
        let file: String
        let name: String
        let kind: MediaKind
    }

    @Test(arguments: [
        Case(testDescription: "unedited", asset: asset([heic]), file: "IMG_0001.HEIC", name: "IMG_0001.HEIC", kind: .image),
        Case(
            testDescription: "edited, the same kind of file",
            asset: asset([heic, file(.editedPhoto, "FullSizeRender.heic", .heic)], edited: true),
            file: "FullSizeRender.heic", name: "IMG_0001.HEIC", kind: .image
        ),
        Case(
            testDescription: "edited, another kind of file",
            asset: asset([file(.original(.photo), "IMG_0002.PNG", .png), file(.editedPhoto, "FullSizeRender.jpg", .jpeg)], edited: true),
            file: "FullSizeRender.jpg", name: "IMG_0002.jpg", kind: .image
        ),
        Case(
            testDescription: "edited, and its extension says something else",
            asset: asset([file(.original(.photo), "IMG_0002.PNG", .png), file(.editedPhoto, "render.jpg", .heic)], edited: true),
            file: "render.jpg", name: "IMG_0002.heic", kind: .image
        ),
        Case(
            testDescription: "edited, and undone since",
            asset: asset([heic, file(.editedPhoto, "FullSizeRender.heic", .heic)]),
            file: "IMG_0001.HEIC", name: "IMG_0001.HEIC", kind: .image
        ),
        Case(
            testDescription: "a RAW pair, the picture first",
            asset: asset([heic, file(.original(.alternatePhoto), "IMG_0001.DNG", dng)]),
            file: "IMG_0001.HEIC", name: "IMG_0001.HEIC", kind: .image
        ),
        Case(
            testDescription: "a RAW pair, the RAW first",
            asset: asset([file(.original(.photo), "IMG_0001.DNG", dng), file(.original(.alternatePhoto), "IMG_0001.HEIC", .heic)]),
            file: "IMG_0001.HEIC", name: "IMG_0001.HEIC", kind: .image
        ),
        Case(
            testDescription: "an edited RAW pair",
            asset: asset(
                [heic, file(.original(.alternatePhoto), "IMG_0001.DNG", dng), file(.editedPhoto, "FullSizeRender.jpeg", .jpeg)], edited: true
            ),
            file: "FullSizeRender.jpeg", name: "IMG_0001.jpeg", kind: .image
        ),
        Case(
            testDescription: "a RAW on its own",
            asset: asset([file(.original(.photo), "IMG_0003.DNG", dng)]), file: "IMG_0003.DNG", name: "IMG_0003.DNG", kind: .raw
        ),
        Case(testDescription: "a Live Photo", asset: asset([movie, heic]), file: "IMG_0001.HEIC", name: "IMG_0001.HEIC", kind: .image),
        Case(
            testDescription: "a video", asset: asset([file(.original(.video), "IMG_0004.MOV", .quickTimeMovie)], video: true),
            file: "IMG_0004.MOV", name: "IMG_0004.MOV", kind: .video
        ),
        Case(
            testDescription: "an edited video, not its poster",
            asset: asset([
                file(.original(.video), "clip.mp4", .mpeg4Movie), file(.editedPhoto, "FullSizeRender.jpg", .jpeg),
                file(.editedVideo, "FullSizeRender.mov", .quickTimeMovie),
            ], video: true, edited: true),
            file: "FullSizeRender.mov", name: "clip.mov", kind: .video
        ),
        Case(
            testDescription: "slow motion",
            asset: asset([file(.original(.video), "IMG_0005.MOV", .quickTimeMovie)], video: true, edited: true, slow: true),
            file: "IMG_0005.MOV", name: "IMG_0005.MOV", kind: .video
        ),
    ])
    func whatPhotosShowsIsHandedOver(_ kind: Case) async throws {
        let scratch = try Scratch()
        let photos = FakePhotos()
        let handout = try Handout(kind.asset, reader: photos)
        #expect(handout.name == kind.name)
        #expect(handout.kind == kind.kind)

        let desktop = try scratch.folder("Desktop")
        let written = try await handout.write(to: desktop.appending(path: handout.name), refusing: ArchiveRoots([]))

        let read = photos.reads.withLock { $0 }
        #expect(read.map(\.filename) == [kind.file])
        #expect(try Data(contentsOf: written) == FakePhotos.bytes(of: try #require(read.first)))
        #expect(try Fixture.names(in: desktop) == [kind.name])
        #expect(try Fixture.modificationDate(of: written) == Self.taken)
    }

    /// The original isn't what Photos shows, and may be what was cropped out.
    @Test func anEditWithNoFileOfItIsRefused() throws {
        #expect(throws: HandoutError.notRendered(name: "IMG_0001.HEIC")) {
            try Handout(Self.asset([Self.heic], edited: true), reader: FakePhotos())
        }
        #expect(throws: HandoutError.notRendered(name: "IMG_0004.MOV")) {
            try Handout(Self.asset([Self.file(.original(.video), "IMG_0004.MOV", .quickTimeMovie)], video: true, edited: true), reader: FakePhotos())
        }
        #expect(throws: HandoutError.noFile(name: "IMG_0001.MOV")) { try Handout(Self.asset([Self.movie]), reader: FakePhotos()) }
    }

    // MARK: The copy

    /// An export is named after the camera's file, and would land beside it.
    @Test func nothingIsReadForADropIntoTheArchive() async throws {
        let scratch = try Scratch()
        let day = try scratch.folder("pictures/2026/09/25")
        let export = Self.file(.original(.photo), "DSCF7242.jpg", .jpeg)
        let photos = FakePhotos()
        let handout = try Handout(Self.asset([export]), reader: photos)
        await #expect {
            try await handout.write(to: day.appending(path: handout.name), refusing: ArchiveRoots([scratch.path("pictures").folderKey]))
        } throws: { error in
            if case HandoutError.archive = error { true } else { false }
        }
        #expect(try Fixture.names(in: day).isEmpty)
        #expect(photos.reads.withLock { $0.isEmpty })
    }

    @Test(arguments: [true, false])
    func aTakenNameGetsTheNextFreeOne(hasPrepared: Bool) async throws {
        let scratch = try Scratch()
        let desktop = try scratch.folder("Desktop")
        let handout = try Handout(Self.asset([Self.heic]), reader: FakePhotos())
        let taken = try Fixture.bytes(10, at: desktop.appending(path: "IMG_0001.HEIC"), seed: 9)
        let prepared = hasPrepared ? handout.temporaryCopy(in: try scratch.folder("tmp")) : nil
        for number in 2...3 {
            let written = try await handout.write(to: taken, refusing: ArchiveRoots([]), prepared: prepared)
            #expect(written.lastPathComponent == "IMG_0001 \(number).HEIC")
        }
        #expect(try Data(contentsOf: taken).count == 10)
        #expect(try Fixture.names(in: desktop).count == 3)
    }

    /// The drop takes the download the drag started, rather than a second one.
    @Test func whatTheDragStartedIsWhatsDropped() async throws {
        let scratch = try Scratch()
        let photos = FakePhotos()
        let handout = try Handout(Self.asset([Self.heic]), reader: photos)
        let temporary = handout.temporaryCopy(in: try scratch.folder("tmp"))
        let written = try await handout.write(
            to: try scratch.folder("Desktop").appending(path: handout.name), refusing: ArchiveRoots([]), prepared: temporary
        )
        #expect(photos.reads.withLock { $0.count } == 1)
        #expect(try Data(contentsOf: written) == Data(contentsOf: temporary.url))
        #expect(temporary.canReuse)
        // An app that was given its path saved over it.
        try Data(repeating: 1, count: 90_000).write(to: temporary.url)
        #expect(!temporary.canReuse)
    }

    @Test(arguments: [FakePhotos.Ending.lost, .short, .empty])
    fileprivate func aDownloadThatFailsLeavesNothing(_ ending: FakePhotos.Ending) async throws {
        let scratch = try Scratch()
        let photos = FakePhotos(ending)
        let handout = try Handout(Self.asset([Self.heic]), reader: photos)
        let (desktop, tmp) = (try scratch.folder("Desktop"), try scratch.folder("tmp"))
        await #expect(throws: (any Error).self) {
            try await handout.write(to: desktop.appending(path: handout.name), refusing: ArchiveRoots([]))
        }
        let temporary = handout.temporaryCopy(in: tmp)
        // The drop that was waiting for it fails with it, and doesn't start another download.
        await #expect(throws: (any Error).self) {
            try await handout.write(to: desktop.appending(path: handout.name), refusing: ArchiveRoots([]), prepared: temporary)
        }
        #expect(photos.reads.withLock { $0.count } == 2)
        #expect(temporary.state == .failed)
        #expect(try Fixture.names(in: desktop).isEmpty)
        #expect(try Fixture.names(in: tmp.appending(path: "PhotoLibrarian-copies")).isEmpty)
    }

    @Test func aDownloadThatsCancelledLeavesNothing() async throws {
        let scratch = try Scratch()
        let (desktop, tmp) = (try scratch.folder("Desktop"), try scratch.folder("tmp"))
        let photos = FakePhotos(.stalls)
        let handout = try Handout(Self.asset([Self.heic]), reader: photos)
        let temporary = handout.temporaryCopy(in: tmp)
        let drop = Task {
            try await handout.write(to: desktop.appending(path: handout.name), refusing: ArchiveRoots([]), prepared: temporary)
        }
        for await _ in photos.started { break }
        temporary.cancel()
        await #expect(throws: CancellationError.self) { try await drop.value }
        #expect(photos.reads.withLock { $0.count } == 1)

        // And one straight to where it was dropped, with no copy in between.
        let direct = FakePhotos(.stalls)
        let large = try Handout(Self.asset([Self.heic]), reader: direct)
        let write = Task { try await large.write(to: desktop.appending(path: large.name), refusing: ArchiveRoots([])) }
        for await _ in direct.started { break }
        write.cancel()
        await #expect(throws: CancellationError.self) { try await write.value }

        #expect(try Fixture.names(in: desktop).isEmpty)
        #expect(try Fixture.names(in: tmp.appending(path: "PhotoLibrarian-copies")).isEmpty)
    }

    /// Edited again, it's another photo to hand over: the copy made before isn't given for it.
    @Test func anEditSinceIsAnotherHandout() throws {
        let photos = FakePhotos()
        let before = try Handout(Self.asset([Self.heic], modified: Self.taken), reader: photos)
        #expect(try before == Handout(Self.asset([Self.heic], modified: Self.taken), reader: FakePhotos()))
        #expect(try before != Handout(Self.asset([Self.heic], modified: Self.taken + 1), reader: photos))
    }
}
