import Foundation
import Testing
@testable import PhotoLibrarianCore

/// Removing a photo from iCloud can't be taken back after 30 days, so what counts as safe
/// is pinned: the photo itself — a pair's RAW — and every copy made, verified on both
/// drives, still there, and Photos' size. What was left out on purpose is only lost with
/// the user's say-so (`leftOut`).
struct PhotosRemovalTests {
    /// A Live Photo imported whole to both drives, as the importer records it.
    func importLivePhoto(in scratch: Scratch, kinds: Set<PhotosResource.Kind> = [.photo, .liveMovie], backup: Bool = true) async throws -> (LibraryStore, Destination, Destination) {
        let still = try Fixture.jpeg(at: scratch.path("phone/IMG_0001.JPG"), taken: "2025:08:04 23:30:00")
        let movie = try Fixture.bytes(40_000, at: scratch.path("phone/IMG_0001.MOV"), seed: 3)
        var reader = FakeReader(files: [:])
        var resources: [PhotosResource] = []
        for (kind, name, url) in [(PhotosResource.Kind.photo, "IMG_0001.JPG", still), (.liveMovie, "IMG_0001.MOV", movie)]
        where kinds.contains(kind) {
            let resource = PhotosResource(assetID: "A", kind: kind, filename: name, size: nil)
            reader.files[resource.failureID] = url
            resources.append(resource)
        }
        let store = try LibraryStore()
        let primary = Destination(root: try scratch.folder("ssd"))
        let nas = Destination(root: try scratch.folder("nas"))
        let asset = PhotosAssetPlan(id: "A", cloudID: nil, creationDate: nil, resources: resources)
        _ = await PhotosImporter(store: store).run([asset], reader: reader, primary: primary, backup: backup ? nas : nil) { _ in }
        return (store, primary, nas)
    }

    func verdict(_ store: LibraryStore, originals: Set<PhotosResource.Kind> = [.photo, .liveMovie], hasUnrecognised: Bool = false) async throws -> PhotosRemoval.Verdict {
        let candidate = PhotosRemoval.Candidate(
            id: "A", originals: originals, hasUnrecognised: hasUnrecognised,
            archived: try store.photosFiles(for: ["A"])["A"] ?? []
        )
        return try #require(await PhotosRemoval.check([candidate])["A"])
    }

    @Test func safeOnceEveryOriginalIsOnBothDrives() async throws {
        let scratch = try Scratch()
        let (store, _, _) = try await importLivePhoto(in: scratch)

        #expect(try await verdict(store) == .safe)
    }

    @Test func aLiveMovieLeftOutIsTheUsersToLose() async throws {
        let scratch = try Scratch()
        let (store, _, _) = try await importLivePhoto(in: scratch, kinds: [.photo])

        #expect(try await verdict(store) == .leftOut([.liveMovie]))
        // Once the asset has no movie to lose, the still is enough.
        #expect(try await verdict(store, originals: [.photo]) == .safe)
    }

    @Test func notSafeWithoutThePhotoItself() async throws {
        let scratch = try Scratch()
        let (store, _, _) = try await importLivePhoto(in: scratch, kinds: [.liveMovie])

        #expect(try await verdict(store) == .missing(.photo))
    }

    /// Halide keeps a DNG and the HEIC it rendered. The DNG is what counts; the HEIC left
    /// out is the user's to lose, but a HEIC without its DNG isn't safe at all.
    @Test func aRawPairNeedsItsRaw() async throws {
        let scratch = try Scratch()
        let heic = try Fixture.jpeg(at: scratch.path("phone/IMG_2285.HEIC"), taken: "2026:09:28 18:20:00")
        let dng = try Fixture.bytes(30_000, at: scratch.path("phone/IMG_2285.DNG"))
        let reader = FakeReader(files: ["H/photo": heic, "H/alternatePhoto": dng])
        let resources = [
            PhotosResource(assetID: "H", kind: .photo, filename: "IMG_2285.HEIC", size: nil),
            PhotosResource(assetID: "H", kind: .alternatePhoto, filename: "IMG_2285.DNG", size: nil),
        ]
        let primary = Destination(root: try scratch.folder("ssd"))
        let nas = Destination(root: try scratch.folder("nas"))
        func verdict(_ store: LibraryStore) async throws -> PhotosRemoval.Verdict {
            let candidate = PhotosRemoval.Candidate(
                id: "H", originals: [.photo, .alternatePhoto], hasUnrecognised: false,
                archived: try store.photosFiles(for: ["H"])["H"] ?? [], rawKinds: [.alternatePhoto]
            )
            return try #require(await PhotosRemoval.check([candidate])["H"])
        }

        let rawOnly = try LibraryStore()
        _ = await PhotosImporter(store: rawOnly).run(
            [PhotosAssetPlan(id: "H", cloudID: nil, creationDate: nil, resources: [resources[1]], originals: [.photo, .alternatePhoto])],
            reader: reader, primary: primary, backup: nas
        ) { _ in }
        let state = try #require(try rawOnly.photosArchive()["H"])
        #expect(state.hasMain)
        #expect(!state.hasRendered)
        #expect(try await verdict(rawOnly) == .leftOut([.photo]))

        let renderedOnly = try LibraryStore()
        _ = await PhotosImporter(store: renderedOnly).run(
            [PhotosAssetPlan(id: "H", cloudID: nil, creationDate: nil, resources: [resources[0]], originals: [.photo, .alternatePhoto])],
            reader: reader, primary: primary, backup: nas
        ) { _ in }
        #expect(try renderedOnly.photosArchive()["H"]?.hasMain == false)
        #expect(try await verdict(renderedOnly) == .missing(.alternatePhoto))
    }

    /// A copy that isn't the size Photos says the original is can't stand in for it.
    @Test func notSafeWhenTheCopyIsntTheSizePhotosHas() async throws {
        let scratch = try Scratch()
        let (store, _, _) = try await importLivePhoto(in: scratch)
        let archived = try store.photosFiles(for: ["A"])["A"] ?? []
        let still = try #require(archived.first { $0.kind == .photo })
        let movie = try #require(archived.first { $0.kind == .liveMovie })

        let right = PhotosRemoval.Candidate(
            id: "A", originals: [.photo, .liveMovie], hasUnrecognised: false, archived: archived,
            sizes: [.photo: still.file.size, .liveMovie: movie.file.size]
        )
        let wrong = PhotosRemoval.Candidate(
            id: "A", originals: [.photo, .liveMovie], hasUnrecognised: false, archived: archived,
            sizes: [.photo: still.file.size, .liveMovie: movie.file.size + 1]
        )
        #expect(PhotosRemoval.evaluate(right) == .safe)
        #expect(PhotosRemoval.evaluate(wrong) == .differs(.liveMovie))
    }

    @Test func notSafeWithoutABackup() async throws {
        let scratch = try Scratch()
        let (store, _, _) = try await importLivePhoto(in: scratch, backup: false)

        #expect(try await verdict(store) == .noBackup)
    }

    @Test func notSafeWhileTheBackupWaits() async throws {
        let scratch = try Scratch()
        let still = try Fixture.jpeg(at: scratch.path("phone/IMG_0001.JPG"), taken: "2025:08:04 23:30:00")
        let resource = PhotosResource(assetID: "A", kind: .photo, filename: "IMG_0001.JPG", size: nil)
        let store = try LibraryStore()
        _ = await PhotosImporter(store: store).run(
            [PhotosAssetPlan(id: "A", cloudID: nil, creationDate: nil, resources: [resource])],
            reader: FakeReader(files: ["A/photo": still]),
            primary: Destination(root: try scratch.folder("ssd")),
            backup: Destination(root: scratch.path("nas"))   // unplugged
        ) { _ in }

        #expect(try await verdict(store, originals: [.photo]) == .waitingForBackup)
    }

    @Test func notSafeWhenACopyIsGoneOrChanged() async throws {
        let scratch = try Scratch()
        let (store, primary, nas) = try await importLivePhoto(in: scratch)
        let movie = nas.root.appending(path: "2025/08/04/IMG_0001.MOV")
        try FileManager.default.removeItem(at: movie)

        #expect(try await verdict(store) == .fileGone(movie.path(percentEncoded: false)))

        try Fixture.bytes(40_000, at: movie, seed: 3)   // back again
        let still = primary.root.appending(path: "2025/08/04/IMG_0001.JPG")
        try Data("changed".utf8).write(to: still)

        #expect(try await verdict(store) == .fileGone(still.path(percentEncoded: false)))
    }

    @Test func notSafeWhenNothingOrNotEverythingCanBeCopied() async throws {
        let scratch = try Scratch()
        let (store, _, _) = try await importLivePhoto(in: scratch)

        #expect(try await verdict(store, hasUnrecognised: true) == .unrecognised)
        let never = PhotosRemoval.Candidate(id: "B", originals: [.photo], hasUnrecognised: false, archived: [])
        #expect(await PhotosRemoval.check([never])["B"] == .notImported)
    }
}
