import Foundation
import Testing
@testable import PhotoLibrarianCore
@testable import PhotolibCLI

/// The line of imported files that Lightroom Classic's plug-in adds to its catalog.
struct LightroomHandoffTests {
    struct Imported {
        let scratch: Scratch
        let primary: Destination
        let store: LibraryStore
        let report: ImportReport
    }

    /// A card's three files imported, in line for Lightroom or not.
    func importCard(addToLightroom: Bool = true) async throws -> Imported {
        let scratch = try Scratch()
        let card = try ImporterTests().makeCard(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd/pictures"))
        let store = try LibraryStore()
        var importer = Importer(store: store)
        importer.addToLightroom = addToLightroom
        let plan = await ImportPlanner.plan(try await CardScanner.scan(card), primary: primary, backup: nil)
        let report = await importer.run(plan, primary: primary, backup: nil, sourceName: "FUJI") { _ in }
        return Imported(scratch: scratch, primary: primary, store: store, report: report)
    }

    @Test func whatAnImportNewlyPlacesWaitsForLightroom() async throws {
        let imported = try await importCard()
        #expect(imported.report.copied == 3)
        #expect(try imported.store.lightroomCounts().waiting == 3)

        // Imported again, everything is there already: nothing new to tell Lightroom about.
        var importer = Importer(store: imported.store)
        importer.addToLightroom = true
        let plan = await ImportPlanner.plan(
            try await CardScanner.scan(imported.scratch.path("card")), primary: imported.primary, backup: nil
        )
        let again = await importer.run(plan, primary: imported.primary, backup: nil, sourceName: "FUJI") { _ in }
        #expect(again.copied == 0)
        #expect(again.alreadyThere == 3)
        #expect(try imported.store.lightroomCounts().waiting == 3)
    }

    @Test func withTheSettingOffNothingWaitsUntilAnImportIsPutInLine() async throws {
        let imported = try await importCard(addToLightroom: false)
        #expect(try imported.store.lightroomCounts() == LightroomCounts())
        #expect(try await LightroomHandoff.offer(from: imported.store, limit: 0).files.isEmpty)

        let session = try #require(imported.report.sessionID)
        #expect(try imported.store.queueForLightroom(session: session) == 3)
        #expect(try imported.store.queueForLightroom(session: session) == 0)
        #expect(try imported.store.lightroomCounts().waiting == 3)
    }

    @Test func anOfferIsByFolderWithTheRawBeforeItsJPEG() async throws {
        let imported = try await importCard()
        let all = try await LightroomHandoff.offer(from: imported.store, limit: 0)
        #expect(all.files.map(\.fileName) == ["DSCF0002.JPG", "DSCF0001.RAF", "DSCF0001.JPG"])
        #expect(all.waiting == 3)
        #expect(all.held == 0)

        let some = try await LightroomHandoff.offer(from: imported.store, limit: 2)
        #expect(some.files.map(\.fileName) == ["DSCF0002.JPG", "DSCF0001.RAF"])
        #expect(some.waiting == 3)
    }

    @Test func whatThePlugInSaysIsKept() async throws {
        let imported = try await importCard()
        let ids = try await LightroomHandoff.offer(from: imported.store, limit: 0).files.compactMap(\.id)
        try #require(ids.count == 3)
        #expect(try imported.store.markInLightroom(Array(ids.prefix(2))) == 2)
        // Said twice, as after a round cut short: once is what counts.
        #expect(try imported.store.markInLightroom(Array(ids.prefix(2))) == 0)
        #expect(try imported.store.markRefusedByLightroom([ids[2]], reason: "The file is damaged.") == 1)

        var counts = try imported.store.lightroomCounts()
        #expect(counts.waiting == 0)
        #expect(counts.added == 2)
        #expect(counts.refused == 1)
        #expect(counts.lastAddedAt != nil)

        // What Lightroom wouldn't take isn't offered again on its own…
        #expect(try await LightroomHandoff.offer(from: imported.store, limit: 0).files.isEmpty)
        #expect(try imported.store.refusedByLightroom(limit: 10).map(\.lightroomError) == ["The file is damaged."])
        // …only when asked. What's in the catalog stays as it is.
        #expect(try imported.store.offerLightroomAgain() == 1)
        counts = try imported.store.lightroomCounts()
        #expect(counts.waiting == 1)
        #expect(counts.added == 2)
        #expect(counts.refused == 0)
        #expect(try imported.store.markInLightroom([ids[2]]) == 1)
        #expect(try imported.store.lightroomCounts().waiting == 0)
    }

    @Test func aFileGoneSinceIsTakenOutOfLine() async throws {
        let imported = try await importCard()
        try FileManager.default.removeItem(at: imported.primary.root.appending(path: "2026/09/25/DSCF0001.JPG"))

        let offer = try await LightroomHandoff.offer(from: imported.store, limit: 0)
        #expect(offer.files.map(\.fileName) == ["DSCF0002.JPG", "DSCF0001.RAF"])
        #expect(offer.waiting == 2)
        #expect(try imported.store.lightroomCounts().waiting == 2)
        let session = try #require(imported.report.sessionID)
        let gone = try imported.store.files(inSession: session, limit: 10).files.filter { $0.primaryMissingAt != nil }
        #expect(gone.map(\.fileName) == ["DSCF0001.JPG"])
    }

    @Test func filesOnADriveThatIsntThereWait() async throws {
        let imported = try await importCard()
        let root = imported.primary.root
        let away = imported.scratch.path("ssd/unplugged")
        try FileManager.default.moveItem(at: root, to: away)

        var offer = try await LightroomHandoff.offer(from: imported.store, limit: 0)
        #expect(offer.files.isEmpty)
        #expect(offer.held == 3)
        #expect(offer.waiting == 3)
        // Not gone: nobody could look.
        #expect(try imported.store.lightroomCounts().waiting == 3)

        try FileManager.default.moveItem(at: away, to: root)
        offer = try await LightroomHandoff.offer(from: imported.store, limit: 0)
        #expect(offer.files.count == 3)
        #expect(offer.held == 0)
    }

    @Test func originalsFromICloudPhotosWaitTheSameWay() async throws {
        let scratch = try Scratch()
        let library = try PhotosImporterTests().makeLibrary(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd/pictures"))
        let store = try LibraryStore()
        var importer = PhotosImporter(store: store)
        importer.addToLightroom = true

        let report = await importer.run(
            [library.plan("A", only: [.photo])], reader: library.reader, primary: primary, backup: nil
        ) { _ in }

        #expect(report.copied == 1)
        #expect(try await LightroomHandoff.offer(from: store, limit: 0).files.map(\.fileName) == ["IMG_0001.JPG"])
    }

    // MARK: What the plug-in reads and calls

    func file(_ id: Int64, _ path: String) -> LightroomFileInfo {
        LightroomFileInfo(ImportedFile(
            id: id, sessionId: "s", fileName: (path as NSString).lastPathComponent, size: 1, sha256: "x", captureTime: nil,
            cameraModel: nil, primaryPath: path, primaryVerifiedAt: .now, backupPath: nil, backupVerifiedAt: nil,
            lightroomQueuedAt: .now
        ))
    }

    @Test func thePlugInReadsALineAFile() {
        let folder = "/Volumes/Photo SSD/pictures/2026/12/25"
        let result = LightroomPendingResult(enabled: true, waiting: 5, held: 0, files: [
            file(12, "\(folder)/DSCF0001.RAF"),
            file(13, "\(folder)/a\ttab.JPG"),
            file(14, "\(folder)/it's.JPG"),
        ])
        // Its id, the import that placed it, its path.
        #expect(Text.lightroomPlain(result) == "#waiting\t5\n12\ts\t\(folder)/DSCF0001.RAF\n14\ts\t\(folder)/it's.JPG")
        #expect(Text.lightroomPlain(LightroomPendingResult(enabled: false, waiting: 0, held: 0, files: [])) == "#waiting\t0")
    }

    @Test func aPlugInThatAsksAllDayNeverStartsTheApp() throws {
        #expect(
            Photolib.hoistingGlobalOptions(["--quiet", "--no-launch", "lightroom", "pending", "--plain"])
                == ["lightroom", "pending", "--plain", "--quiet", "--no-launch"]
        )
        let added = try #require(try Photolib.parseAsRoot(["lightroom", "added", "12", "13", "--no-launch"]) as? Lightroom.Added)
        #expect(added.ids == [12, 13])
        #expect(added.options.noLaunch)
        // The plug-in says which install it is.
        let pending = try #require(
            try Photolib.parseAsRoot(["lightroom", "pending", "--plain", "--catalog", "/c.lrcat", "--plug-in", "1798490000"]) as? Lightroom.Pending
        )
        #expect(pending.plugIn == "1798490000")
        #expect(pending.catalog == "/c.lrcat")
        let refused = try #require(
            try Photolib.parseAsRoot(["lightroom", "refused", "--reason", "It's not a photo.", "14"]) as? Lightroom.Refused
        )
        #expect(refused.ids == [14])
        #expect(refused.reason == "It's not a photo.")
    }
}

/// Putting the plug-in where Lightroom loads plug-ins from.
struct LightroomPlugInTests {
    /// A plug-in folder like the real one, at a version.
    @discardableResult
    func makePlugIn(
        at url: URL, version: (Int, Int, Int) = (1, 0, 0), identifier: String = LightroomPlugIn.identifier
    ) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let info = """
            return {
                LrToolkitIdentifier = '\(identifier)',
                VERSION = { major = \(version.0), minor = \(version.1), revision = \(version.2), build = 7 },
            }
            """
        try Data(info.utf8).write(to: url.appending(path: "Info.lua"))
        try Data("return {}".utf8).write(to: url.appending(path: "Handoff.lua"))
        return url
    }

    @Test func installsWithWhereToAsk() throws {
        let scratch = try Scratch()
        let source = try makePlugIn(at: scratch.path("app/PhotoLibrarian.lrplugin"))
        _ = try scratch.folder("Lightroom")
        let modules = scratch.path("Lightroom/Modules")

        let installed = try LightroomPlugIn.install(
            source, into: modules, photolib: "/Applications/Photo Librarian.app/Contents/Helpers/photolib", socket: nil,
            at: Date(timeIntervalSince1970: 1_798_490_000.7)
        )

        #expect(installed.lastPathComponent == "PhotoLibrarian.lrplugin")
        #expect(LightroomPlugIn.isOurs(installed))
        #expect(LightroomPlugIn.version(of: installed) == "1.0.0")
        let config = try String(contentsOf: installed.appending(path: "Config.lua"), encoding: .utf8)
        #expect(config.contains(#"photolib = "/Applications/Photo Librarian.app/Contents/Helpers/photolib","#))
        #expect(config.contains("socket = nil,"))
        // Which install it is, for the plug-in to say when it asks: Lightroom may be running
        // the copy from before.
        #expect(config.contains(#"installed = "1798490000","#))
        #expect(config.contains(#"version = "1.0.0","#))
        #expect(LightroomPlugIn.stamp(of: installed) == "1798490000")
        #expect(LightroomPlugIn.date(ofStamp: "1798490000") == Date(timeIntervalSince1970: 1_798_490_000))
        #expect(LightroomPlugIn.stamp(of: source) == nil)
        // Nothing but the plug-in is left behind.
        #expect(try Fixture.names(in: modules) == ["PhotoLibrarian.lrplugin"])
        // The one the app carries is untouched: it has no Config of this install's.
        #expect(try Fixture.names(in: source) == ["Info.lua", "Handoff.lua"])
    }

    @Test func anEarlierCopyIsReplacedAndATestInstancesPlugInAsksItsOwnSocket() throws {
        let scratch = try Scratch()
        let modules = try scratch.folder("Modules")
        let old = try makePlugIn(at: scratch.path("old/PhotoLibrarian.lrplugin"), version: (0, 9, 0))
        try Data("old".utf8).write(to: old.appending(path: "Gone.lua"))
        try LightroomPlugIn.install(old, into: modules, photolib: "/old/photolib", socket: nil)

        let new = try makePlugIn(at: scratch.path("new/PhotoLibrarian.lrplugin"), version: (1, 2, 3))
        let installed = try LightroomPlugIn.install(
            new, into: modules, photolib: #"/tmp/it's "here"/photolib"#, socket: "/tmp/pl/photolib.sock"
        )

        #expect(LightroomPlugIn.version(of: installed) == "1.2.3")
        #expect(try Fixture.names(in: installed) == ["Info.lua", "Handoff.lua", "Config.lua"])
        let config = try String(contentsOf: installed.appending(path: "Config.lua"), encoding: .utf8)
        #expect(config.contains(#"photolib = "/tmp/it's \"here\"/photolib","#))
        #expect(config.contains(#"socket = "/tmp/pl/photolib.sock","#))
        #expect(try Fixture.names(in: modules) == ["PhotoLibrarian.lrplugin"])
    }

    @Test func aFolderThatIsntThePlugInIsLeftAlone() throws {
        let scratch = try Scratch()
        let modules = try scratch.folder("Modules")
        let theirs = try makePlugIn(at: modules.appending(path: "PhotoLibrarian.lrplugin"), identifier: "com.example.other")
        let before = try Data(contentsOf: theirs.appending(path: "Info.lua"))
        let source = try makePlugIn(at: scratch.path("app/PhotoLibrarian.lrplugin"))

        #expect(throws: LightroomPlugIn.InstallError.self) {
            try LightroomPlugIn.install(source, into: modules, photolib: "/p", socket: nil)
        }
        #expect(try Data(contentsOf: theirs.appending(path: "Info.lua")) == before)
        #expect(try Fixture.names(in: theirs) == ["Info.lua", "Handoff.lua"])
        #expect(try Fixture.names(in: modules) == ["PhotoLibrarian.lrplugin"])

        // And only the plug-in is ever installed, not any folder it's pointed at.
        let other = try scratch.folder("Other")
        #expect(throws: LightroomPlugIn.InstallError.self) {
            try LightroomPlugIn.install(theirs, into: other, photolib: "/p", socket: nil)
        }
        #expect(try Fixture.names(in: other).isEmpty)
    }

    @Test func thePlugInTheAppCarriesIsTheOneItInstalls() throws {
        let repository = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plugIn = repository.appending(path: "LightroomPlugin/PhotoLibrarian.lrplugin", directoryHint: .isDirectory)
        #expect(LightroomPlugIn.isOurs(plugIn))
        #expect(LightroomPlugIn.version(of: plugIn) != nil)
        for name in ["Handoff.lua", "Start.lua", "Stop.lua", "AddNow.lua", "ThisCatalog.lua", "Config.lua"] {
            #expect(FileManager.default.fileExists(atPath: plugIn.appending(path: name).path(percentEncoded: false)), "\(name) is missing")
        }
        // It ships asking the installed app: where else to ask is written when it's installed.
        let config = try String(contentsOf: plugIn.appending(path: "Config.lua"), encoding: .utf8)
        #expect(config.contains("photolib = nil"))
        #expect(config.contains("socket = nil"))
        // And is nobody's install.
        #expect(config.contains("installed = nil"))
        #expect(LightroomPlugIn.stamp(of: plugIn) == nil)
    }
}

/// What's said after an install, which Lightroom itself says nothing about: it reads plug-ins
/// when it starts, and lists a new one switched off.
struct LightroomConnectionTests {
    /// Ten minutes after the plug-in was installed.
    let now = Date(timeIntervalSince1970: 1_798_490_600)
    let stamp = LightroomPlugIn.stamp(for: Date(timeIntervalSince1970: 1_798_490_000))

    /// Times are seconds before `now`.
    func state(
        installed: Bool = true, stamped: Bool = true, lightroomLaunched: TimeInterval? = nil, listeningFor: TimeInterval = 3600,
        heard: TimeInterval? = nil, with heardWith: String? = nil
    ) -> LightroomConnection {
        LightroomConnection.state(.init(
            installed: installed, stamp: stamped ? stamp : nil,
            lightroomRunning: lightroomLaunched != nil, lightroomLaunchedAt: lightroomLaunched.map { now.addingTimeInterval(-$0) },
            listeningSince: now.addingTimeInterval(-listeningFor),
            lastHeard: heard.map { now.addingTimeInterval(-$0) }, heardWith: heardWith
        ), now: now)
    }

    @Test func installedIsNotYetAsking() {
        #expect(state(installed: false) == .notInstalled)
        #expect(state() == .lightroomClosed)
        // Lightroom reads plug-ins when it starts: one open since before the install hasn't.
        #expect(state(lightroomLaunched: 3600) == .needsRestart)
        // Started since, and silent: switched off there, as Lightroom lists a new plug-in.
        #expect(state(lightroomLaunched: 300) == .notAsking)
        // Unless it, or this app, has only just started.
        #expect(state(lightroomLaunched: 10) == .waiting)
        #expect(state(lightroomLaunched: 300, listeningFor: 10) == .waiting)
        #expect(state(lightroomLaunched: 300, heard: 120, with: stamp) == .notAsking)
    }

    @Test func theCopyThatAsksIsTheOneInstalled() {
        #expect(state(lightroomLaunched: 300, heard: 5, with: stamp) == .connected)
        // A long round of adding reports, and doesn't ask, for half a minute.
        #expect(state(lightroomLaunched: 300, heard: 40, with: stamp) == .connected)
        // Asking with an earlier copy, or one from before installs were stamped.
        #expect(state(lightroomLaunched: 3600, heard: 5, with: "1798480000") == .needsRestart)
        #expect(state(lightroomLaunched: 3600, heard: 5, with: nil) == .needsRestart)
        // An install from before stamps can't be told from the copy that asks.
        #expect(state(stamped: false, lightroomLaunched: 3600, heard: 5, with: nil) == .connected)
        #expect(state(stamped: false, lightroomLaunched: 3600) == .notAsking)
        // Whatever asks with this install's stamp is connected: a stand-in for Lightroom too.
        #expect(state(heard: 5, with: stamp) == .connected)
    }

    @Test func whatIsLeftToDoIsSaid() throws {
        #expect(LightroomConnection.allCases.filter(\.needsAction) == [.needsRestart, .notAsking])
        #expect(LightroomConnection.notInstalled.note(hasAsked: false, catalog: nil) == nil)
        let enable = "File › Plug-in Manager › Photo Librarian › Enable"
        // A plug-in that has never asked is still switched off in Lightroom, as it lists a new one.
        for state in [LightroomConnection.lightroomClosed, .needsRestart, .notAsking] {
            #expect(try #require(state.note(hasAsked: false, catalog: nil)).contains(enable), "\(state)")
        }
        #expect(try #require(LightroomConnection.needsRestart.note(hasAsked: true, catalog: nil)).contains(enable) == false)
        #expect(try #require(LightroomConnection.needsRestart.note(hasAsked: true, catalog: nil)).hasPrefix("Quit Lightroom and open it again"))
        #expect(
            LightroomConnection.connected.note(hasAsked: true, catalog: "/Volumes/Photo SSD/Lightroom/My Catalog-v13.lrcat")
                == "Connected: Lightroom's plug-in is asking, for My Catalog-v13."
        )
        #expect(LightroomConnection.connected.note(hasAsked: true, catalog: nil) == "Connected: Lightroom's plug-in is asking.")
        // A copy in a folder it was given isn't where Lightroom looks: it has to be added there.
        for state in [LightroomConnection.lightroomClosed, .needsRestart, .notAsking] {
            #expect(try #require(state.note(hasAsked: true, catalog: nil, ownFolder: true)).contains("Plug-in Manager › Add"), "\(state)")
        }
        #expect(LightroomConnection.connected.note(hasAsked: true, catalog: nil, ownFolder: true) == "Connected: Lightroom's plug-in is asking.")
    }
}
