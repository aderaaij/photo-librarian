import Foundation
import Testing
@testable import PhotoLibrarianCore

/// The library: every photo under its roots, once however many drives hold a copy.
struct LibraryTests {
    /// An SSD that holds the recent years, and a NAS that holds them too and everything before.
    private struct Archive {
        let scratch: Scratch
        let ssd: URL
        let nas: URL
        let index: LibraryIndex

        init() throws {
            scratch = try Scratch()
            ssd = try scratch.folder("ssd/pictures")
            nas = try scratch.folder("nas/lightroom")
            index = try LibraryIndex()
        }

        var roots: [LibraryRoot] {
            [LibraryRoot(path: ssd.folderKey, name: "SSD"), LibraryRoot(path: nas.folderKey, name: "NAS")]
        }

        @discardableResult
        func scan(everything: Bool = false) async -> LibraryScanner.Report {
            await LibraryScanner(index: index).scan([ssd, nas], everything: everything)
        }

        func catalog(stacked: Bool = true, rolls: [RollDetailsRecord] = []) throws -> LibraryCatalog {
            LibraryCatalog(
                rows: try index.catalogRows(under: roots.map(\.path)), roots: roots, stacked: stacked, rolls: FilmFolders(rolls)
            )
        }

        /// A copy that keeps its date, as `VerifiedCopier` and rsync make one.
        func copy(_ relative: String, from: URL, to: URL, as name: String? = nil) throws {
            let source = from.appending(path: relative)
            var target = to.appending(path: relative)
            if let name { target = target.deletingLastPathComponent().appending(path: name) }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: target)
            let date = try #require(try Fixture.modificationDate(of: source))
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target.path(percentEncoded: false))
        }
    }

    @Test func aPhotoOnBothDrivesIsOneItemAndOldYearsAreThereToo() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"), taken: "2024:05:03 10:00:00")
        try archive.copy("2024/05/03/DSCF0001.JPG", from: archive.ssd, to: archive.nas)
        try Fixture.jpeg(at: archive.nas.appending(path: "2015/01/01/IMG_0001.JPG"), taken: "2015:01:01 12:00:00", model: "Canon EOS 40D")

        let report = await archive.scan()
        let items = try archive.catalog().items

        #expect(items.map(\.name) == ["DSCF0001", "IMG_0001"])
        #expect(items[0].roots == [archive.ssd.folderKey, archive.nas.folderKey])
        #expect(items[0].parts[0].copies.count == 2)
        #expect(items[1].roots == [archive.nas.folderKey])
        #expect(items[1].camera == "Canon EOS 40D")
        // The NAS's copy is known by its name, size and date, without reading it.
        #expect(report.filesRead == 2)
        #expect(report.filesRecognised == 1)
    }

    @Test func aCopyUnderAnotherNameIsStillOnePhoto() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"))
        try archive.copy("2024/05/03/DSCF0001.JPG", from: archive.ssd, to: archive.nas, as: "holiday.jpg")

        let report = await archive.scan()

        #expect(try archive.catalog().items.count == 1)
        #expect(report.filesRead == 2)
    }

    @Test func differentPhotosWithTheSameNameStayApart() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"), taken: "2024:05:03 10:00:00", shade: 0.1)
        try Fixture.jpeg(at: archive.nas.appending(path: "2019/02/01/DSCF0001.JPG"), taken: "2019:02:01 10:00:00", shade: 0.9)

        await archive.scan()

        #expect(try archive.catalog().items.map(\.capture.year) == [2024, 2019])
    }

    @Test func aRawAndItsJPEGAreOneItemUnlessUnstacked() async throws {
        let archive = try Archive()
        try Fixture.bytes(4096, at: archive.ssd.appending(path: "2026/09/25/DSCF0001.RAF"))
        try Fixture.jpeg(at: archive.ssd.appending(path: "2026/09/25/DSCF0001.JPG"))
        try archive.copy("2026/09/25/DSCF0001.RAF", from: archive.ssd, to: archive.nas)
        try archive.copy("2026/09/25/DSCF0001.JPG", from: archive.ssd, to: archive.nas)

        await archive.scan()

        let stacked = try archive.catalog().items
        #expect(stacked.count == 1)
        #expect(stacked[0].types == ["RAF", "JPEG"])
        // Dated by the JPEG, which says when it was taken: the RAF here has no headers.
        #expect(stacked[0].capture.description == "2026-09-25 14:03:22")
        let files = stacked[0].files(online: [archive.ssd.folderKey, archive.nas.folderKey])
        #expect(files.map(\.url.lastPathComponent) == ["DSCF0001.RAF", "DSCF0001.JPG"])
        #expect(files.allSatisfy { $0.url.path(percentEncoded: false).hasPrefix(archive.ssd.folderKey) })
        #expect(try archive.catalog(stacked: false).items.count == 2)
    }

    /// Unplugged isn't gone: what's on a drive that isn't there stays, and shows from the
    /// copies that are.
    @Test func anUnpluggedDriveKeepsItsPhotos() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"))
        try archive.copy("2024/05/03/DSCF0001.JPG", from: archive.ssd, to: archive.nas)
        try Fixture.jpeg(at: archive.nas.appending(path: "2015/01/01/IMG_0001.JPG"), taken: "2015:01:01 12:00:00")
        await archive.scan()

        let unplugged = archive.scratch.path("nas-unplugged")
        try FileManager.default.moveItem(at: archive.scratch.path("nas"), to: unplugged)
        let report = await archive.scan()

        #expect(report.offline == [archive.nas.folderKey])
        let items = try archive.catalog().items
        #expect(items.map(\.name) == ["DSCF0001", "IMG_0001"])
        let files = items[0].files(online: [archive.ssd.folderKey])
        #expect(files[0].url.path(percentEncoded: false).hasPrefix(archive.ssd.folderKey))
        #expect(items[0].root(of: files[0]) == archive.ssd.folderKey)
        // With nothing connected, the NAS's photo is shown by the copy whose thumbnail may be cached.
        let away = items[1].files(online: [archive.ssd.folderKey])
        #expect(items[1].root(of: away[0]) == archive.nas.folderKey)
    }

    /// The import folder's copy is shown while its drive is there, and the backup's when it isn't.
    @Test func showsTheImportFoldersCopyFirstThenTheBackups() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"))
        try archive.copy("2024/05/03/DSCF0001.JPG", from: archive.ssd, to: archive.nas)
        await archive.scan()
        let item = try #require(try archive.catalog().items.first)

        let both = item.files(online: [archive.ssd.folderKey, archive.nas.folderKey])
        #expect(item.root(of: both[0]) == archive.ssd.folderKey)
        let nasOnly = item.files(online: [archive.nas.folderKey])
        #expect(item.root(of: nasOnly[0]) == archive.nas.folderKey)
    }

    @Test func findsWhatWasAddedAndForgetsWhatWentAway() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"))
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/04/DSCF0002.JPG"), taken: "2024:05:04 09:00:00", shade: 0.2)
        await archive.scan()

        try FileManager.default.removeItem(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"))
        try FileManager.default.removeItem(at: archive.ssd.appending(path: "2024/05/04"))
        try Fixture.jpeg(at: archive.ssd.appending(path: "2026/10/01/DSCF0003.JPG"), taken: "2026:10:01 09:00:00", shade: 0.3)
        let report = await archive.scan()

        let names = try archive.catalog().items.map(\.name)
        #expect(names == ["DSCF0003"])
        #expect(report.filesRemoved == 1)
        // Until they're pruned, what the files that went away held is still known.
        let before = try archive.index.counts()
        #expect(before.contents == 3)
        try archive.index.prune(keeping: archive.roots.map(\.path))
        let after = try archive.index.counts()
        #expect(after.contents == 1)
    }

    /// A folder with the date it was read with is taken as recorded: going through the NAS
    /// again asks once per folder instead of listing every file.
    @Test func anUnchangedFolderIsNotReadAgain() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"))
        try Fixture.jpeg(at: archive.nas.appending(path: "2015/01/01/IMG_0001.JPG"), taken: "2015:01:01 12:00:00")
        await archive.scan()

        let again = await archive.scan()
        #expect(again.folders > 0)
        #expect(again.foldersRead == 0)
        #expect(again.filesRead == 0)

        let everything = await archive.scan(everything: true)
        #expect(everything.foldersRead == everything.folders)
        // Listed, but no file that's as it was is read again.
        #expect(everything.filesRead == 0)
        #expect(try archive.catalog().items.count == 2)
    }

    @Test func removingALocationForgetsWhatWasFoundThere() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.nas.appending(path: "2015/01/01/IMG_0001.JPG"))
        await archive.scan()

        try archive.index.prune(keeping: [archive.ssd.folderKey])

        let counts = try archive.index.counts()
        #expect(counts.files == 0)
        #expect(counts.contents == 0)
        #expect(try archive.index.catalogRows(under: [archive.nas.folderKey]).isEmpty)
    }

    @Test func rootsInsideAnotherAreGoneThroughAsPartOfIt() {
        let roots = ["/Volumes/SSD/pictures", "/Volumes/SSD/pictures/film", "/Volumes/SSD/pictures2", "/Volumes/SSD/pictures"]
            .map { URL(filePath: $0, directoryHint: .isDirectory) }

        #expect(LibraryScanner.outermost(roots).map(\.folderKey) == ["/Volumes/SSD/pictures", "/Volumes/SSD/pictures2"])
    }

    // MARK: Narrowing

    @Test func facetsNarrowEachOtherButNotThemselves() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"), taken: "2024:05:03 10:00:00", model: "X-T4", shade: 0.1)
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/06/01/DSCF0002.JPG"), taken: "2024:06:01 10:00:00", model: "X100S", shade: 0.2)
        try Fixture.jpeg(at: archive.ssd.appending(path: "2026/01/01/DSCF0003.JPG"), taken: "2026:01:01 10:00:00", model: "X-T4", shade: 0.3)
        await archive.scan()
        let catalog = try archive.catalog()

        let fuji = catalog.apply(LibraryFilter(selected: [.camera: ["X-T4"]]))
        #expect(fuji.items.map(\.name) == ["DSCF0003", "DSCF0001"])
        #expect(counts(fuji, .year) == ["2026": 1, "2024": 1])
        // The camera chosen doesn't narrow the cameras: another can be added.
        #expect(counts(fuji, .camera) == ["X-T4": 2, "X100S": 1])

        let both = catalog.apply(LibraryFilter(selected: [.camera: ["X-T4"], .year: ["2024"]]))
        #expect(both.items.map(\.name) == ["DSCF0001"])
        #expect(counts(both, .camera) == ["X-T4": 1, "X100S": 1])
        #expect(counts(both, .year) == ["2026": 1, "2024": 1])

        let either = catalog.apply(LibraryFilter(selected: [.camera: ["X-T4", "X100S"], .year: ["2024"]]))
        #expect(either.items.map(\.name) == ["DSCF0002", "DSCF0001"])
    }

    @Test func aChosenValueStaysWhenNothingHasIt() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"))
        await archive.scan()

        let result = try archive.catalog().apply(LibraryFilter(selected: [.camera: ["X-T4"]], text: "nothing"))

        #expect(result.items.isEmpty)
        #expect(counts(result, .camera) == ["X-T4": 0])
    }

    @Test func wordsFindNamesFoldersAndCameras() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "film/2026/Roll8264 G200 2343/01.jpg"), model: "PF2700", shade: 0.1)
        try Fixture.jpeg(at: archive.ssd.appending(path: "2026/09/25/DSCF0001.JPG"), shade: 0.2)
        await archive.scan()
        let catalog = try archive.catalog()

        #expect(catalog.apply(LibraryFilter(text: "roll8264")).items.map(\.name) == ["01"])
        #expect(catalog.apply(LibraryFilter(text: "x-t4 dscf")).items.map(\.name) == ["DSCF0001"])
        #expect(catalog.apply(LibraryFilter(text: "pf2700 x-t4")).items.isEmpty)
    }

    @Test func daysAreNewestFirstAndEachDayInTheOrderItWasTaken() async throws {
        let archive = try Archive()
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/A.JPG"), taken: "2024:05:03 09:00:00", shade: 0.1)
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/B.JPG"), taken: "2024:05:03 18:00:00", shade: 0.2)
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/04/C.JPG"), taken: "2024:05:04 08:00:00", shade: 0.3)
        await archive.scan()

        let days = try archive.catalog().apply(LibraryFilter()).days

        #expect(days.map(\.day.description) == ["2024-05-04", "2024-05-03"])
        #expect(days.map { $0.items.map(\.name) } == [["C"], ["A", "B"]])
    }

    /// What's in one location has one home, and what a location has twice is a duplicate:
    /// by what's in the files, whatever they're called.
    @Test func copiesSayWhatHasOneHomeAndDuplicatesWhatIsThereTwice() async throws {
        let archive = try Archive()
        let (ssd, nas) = (archive.ssd.folderKey, archive.nas.folderKey)
        // Backed up.
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/03/DSCF0001.JPG"), taken: "2024:05:03 10:00:00", shade: 0.1)
        try archive.copy("2024/05/03/DSCF0001.JPG", from: archive.ssd, to: archive.nas)
        // Not backed up yet.
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/04/DSCF0002.JPG"), taken: "2024:05:04 10:00:00", shade: 0.2)
        // Retired off the working drive.
        try Fixture.jpeg(at: archive.nas.appending(path: "2015/01/01/IMG_0001.JPG"), taken: "2015:01:01 12:00:00", shade: 0.3)
        // Renamed on the working drive after a sync that never deletes took it: twice on the backup.
        try Fixture.jpeg(at: archive.ssd.appending(path: "2024/05/05/harbour.JPG"), taken: "2024:05:05 10:00:00", shade: 0.4)
        try archive.copy("2024/05/05/harbour.JPG", from: archive.ssd, to: archive.nas)
        try archive.copy("2024/05/05/harbour.JPG", from: archive.ssd, to: archive.nas, as: "DSCF0003.JPG")
        await archive.scan()
        let catalog = try archive.catalog()

        let all = catalog.apply(LibraryFilter())
        #expect(counts(all, .copies) == [ssd: 1, nas: 1, "2": 2])
        #expect(titles(all, .copies) == ["Only in SSD", "Only in NAS", "In 2 Locations"])
        #expect(counts(all, .duplicates) == [nas: 1])
        #expect(titles(all, .duplicates) == ["NAS"])
        #expect(catalog.duplicatedItems == 1)

        #expect(catalog.apply(LibraryFilter(selected: [.copies: [ssd]])).items.map(\.name) == ["DSCF0002"])
        #expect(catalog.apply(LibraryFilter(selected: [.copies: [nas]])).items.map(\.name) == ["IMG_0001"])
        #expect(catalog.apply(LibraryFilter(selected: [.copies: ["2"]])).items.map(\.name) == ["harbour", "DSCF0001"])
        let twice = catalog.apply(LibraryFilter(selected: [.duplicates: [nas]])).items
        #expect(twice.map(\.name) == ["harbour"])
        #expect(twice.first?.parts[0].copies.map(\.name) == ["harbour.JPG", "DSCF0003.JPG", "harbour.JPG"])
        // In the location too, and only there: the facets narrow each other.
        #expect(catalog.apply(LibraryFilter(selected: [.location: [ssd], .copies: [nas]])).items.isEmpty)
    }

    /// A shot is as safe as its least copied file: a RAW whose JPEG reached the backup without it
    /// is only on the working drive, though the shot's on both.
    @Test func aPairWithOneFileBackedUpIsOnlyWhereTheOtherIs() async throws {
        let archive = try Archive()
        try Fixture.bytes(4096, at: archive.ssd.appending(path: "2026/09/25/DSCF0001.RAF"))
        try Fixture.jpeg(at: archive.ssd.appending(path: "2026/09/25/DSCF0001.JPG"))
        try archive.copy("2026/09/25/DSCF0001.JPG", from: archive.ssd, to: archive.nas)
        await archive.scan()

        let pair = try #require(try archive.catalog().items.first)
        #expect(pair.roots == [archive.ssd.folderKey, archive.nas.folderKey])
        #expect(pair.onlyIn == [archive.ssd.folderKey])
        #expect(pair.locationCount == 1)
        #expect(pair.duplicatedIn.isEmpty)
        // Unstacked, each file says where it is.
        let files = try archive.catalog(stacked: false).items
        #expect(files.first { $0.types == ["RAF"] }?.onlyIn == [archive.ssd.folderKey])
        #expect(files.first { $0.types == ["JPEG"] }?.onlyIn == [])
        #expect(files.first { $0.types == ["JPEG"] }?.locationCount == 2)
    }

    /// A scan says when it was scanned, and that a scanner took it. Its roll says what it is.
    @Test func aFilmFrameIsDatedAndDescribedByItsRoll() async throws {
        let archive = try Archive()
        let roll = "film/2026/Roll8264 G200 2343"
        try Fixture.jpeg(at: archive.ssd.appending(path: "\(roll)/01.jpg"), taken: "2026:09:10 15:56:00", model: "SP-3000", shade: 0.1)
        try archive.copy("\(roll)/01.jpg", from: archive.ssd, to: archive.nas)
        try Fixture.jpeg(at: archive.ssd.appending(path: "film/2026/Roll9999/02.jpg"), taken: "2026:09:12 10:00:00", model: "SP-3000", shade: 0.2)
        try Fixture.jpeg(at: archive.ssd.appending(path: "2026/09/25/DSCF0001.JPG"), taken: "2026:09:25 10:00:00", shade: 0.3)
        await archive.scan()
        let details = FilmDetails(
            developed: DayKey(year: 2026, month: 8, day: 31), camera: "Olympus 35 RC", stock: "Kodak Gold 200",
            shotFrom: DayKey(year: 2026, month: 8, day: 2)
        )

        let catalog = try archive.catalog(rolls: [RollDetailsRecord(folder: roll, frames: ["01.jpg"], details: details)])

        let frame = try #require(catalog.items.first { $0.roll != nil })
        #expect(frame.capture.dayKey == DayKey(year: 2026, month: 8, day: 2))
        #expect(frame.camera == "Olympus 35 RC")
        #expect(frame.roots.count == 2)
        #expect(catalog.filmItems == 1)
        let all = catalog.apply(LibraryFilter())
        #expect(counts(all, .film) == ["Kodak Gold 200": 1])
        #expect(catalog.apply(LibraryFilter(selected: [.film: ["Kodak Gold 200"]])).items.map(\.id) == [frame.id])
        #expect(catalog.apply(LibraryFilter(text: "gold 200")).items.map(\.id) == [frame.id])
        // A scan of a roll the library knows nothing about is still what its headers say.
        #expect(catalog.items.first { $0.capture.dayKey == DayKey(year: 2026, month: 9, day: 12) }?.camera == "SP-3000")
    }

    /// A lab's scanner with its clock a year ahead dated two rolls to a day that hadn't come,
    /// and they came first in everything that's newest first. Nothing's taken after its file
    /// was written.
    @Test func aDateLaterThanItsFileIsNotBelieved() async throws {
        let archive = try Archive()
        let written = try Fixture.date("2030-10-06T12:00:00Z")
        func touch(_ url: URL, _ date: Date) throws {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
        }
        // The scanner's clock, a year ahead of the file, in a copy on each drive.
        let ahead = try Fixture.jpeg(at: archive.ssd.appending(path: "2031/10/02/ahead.jpg"), taken: "2031:10:02 18:14:39", model: "SP-3000", shade: 0.1)
        try touch(ahead, written)
        try archive.copy("2031/10/02/ahead.jpg", from: archive.ssd, to: archive.nas)
        // A camera on another zone's clock is a day ahead of its file at most.
        let abroad = try Fixture.jpeg(at: archive.ssd.appending(path: "2030/10/07/abroad.jpg"), taken: "2030:10:07 21:00:00", shade: 0.2)
        try touch(abroad, written)
        // A copy written since the date in the file: that date may be right.
        let copied = try Fixture.jpeg(at: archive.ssd.appending(path: "2031/10/02/copied.jpg"), taken: "2031:10:02 18:20:04", shade: 0.3)
        try touch(copied, written)
        let later = archive.nas.appending(path: "2031/10/02/copied.jpg")
        try FileManager.default.copyItem(at: copied, to: later)
        try touch(later, try Fixture.date("2031-11-01T12:00:00Z"))

        await archive.scan()
        let items = try archive.catalog().items
        func item(_ name: String) throws -> LibraryItem { try #require(items.first { $0.name == name }) }

        #expect(try item("ahead").capture == CaptureTime(fileDate: written))
        #expect(try item("ahead").capture.source == .fileDate)
        #expect(try item("ahead").parts[0].copies.count == 2)
        #expect(try item("abroad").capture.description == "2030-10-07 21:00:00")
        #expect(try item("copied").capture.description == "2031-10-02 18:20:04")
        #expect(try item("copied").parts[0].copies.count == 2)
        // What the file says is still what the index holds.
        #expect(try item("ahead").parts[0].content.capture == "2031-10-02 18:14:39")
        #expect(items.map(\.name) == ["copied", "abroad", "ahead"])
    }

    /// Renamed on both drives, a roll's folder is found again from what the index holds,
    /// whether or not anyone's looked at All Photos.
    @Test func aRollRenamedOnBothDrivesIsFoundInTheIndex() async throws {
        let archive = try Archive()
        let old = "film/2026/Roll8264 G200 2343"
        let new = "film/2026/2026-08-31 Kodak Gold 200 (8264)"
        for (number, name) in ["01.jpg", "02.jpg"].enumerated() {
            try Fixture.jpeg(at: archive.ssd.appending(path: "\(old)/\(name)"), shade: 0.1 * Double(number + 1))
            try archive.copy("\(old)/\(name)", from: archive.ssd, to: archive.nas)
        }
        await archive.scan()
        var roll = RollDetailsRecord(
            folder: old, frames: ["01.jpg", "02.jpg"], details: FilmDetails(developed: DayKey(year: 2026, month: 8, day: 31))
        )
        roll.id = 1
        let rolls = FilmFolders([roll])
        let roots = archive.roots.map(\.path)
        #expect(rolls.moved(folders: try archive.index.fileNames(under: roots), roots: roots).isEmpty)

        for drive in [archive.ssd, archive.nas] {
            try FileManager.default.moveItem(at: drive.appending(path: old), to: drive.appending(path: new))
        }
        await archive.scan()

        let moves = rolls.moved(folders: try archive.index.fileNames(under: roots), roots: roots)
        #expect(moves.map(\.id) == [1])
        #expect(moves.map(\.folder) == [new])
    }

    private func counts(_ result: LibraryCatalog.Result, _ facet: LibraryFacet) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: (result.facets[facet] ?? []).map { ($0.value, $0.count) })
    }

    private func titles(_ result: LibraryCatalog.Result, _ facet: LibraryFacet) -> [String] {
        (result.facets[facet] ?? []).map(\.title)
    }
}
