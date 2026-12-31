import Foundation
import Testing
@testable import PhotoLibrarianCore

struct CaptureTimeTests {
    @Test func readsExifDates() throws {
        let time = try #require(CaptureTime(exif: "2026:09:25 14:03:22"))
        #expect(time.description == "2026-09-25 14:03:22")
        #expect(time.source == .exif)
    }

    @Test func ignoresSubsecondsAndOffsets() throws {
        let time = try #require(CaptureTime(exif: "2026:09:25 23:59:59.123+09:00"))
        #expect(time.dayKey == DayKey(year: 2026, month: 9, day: 25))
        #expect(time.hour == 23)
    }

    /// A camera whose clock was never set writes zeros. That must fall back, not file the
    /// photo under year 0.
    @Test(arguments: ["0000:00:00 00:00:00", "", "2026:13:01 00:00:00", "not a date"])
    func rejectsDatesThatArentDates(_ exif: String) {
        #expect(CaptureTime(exif: exif) == nil)
    }

    /// A date in a file that's later than the file itself was written by a clock that was
    /// wrong, once it's further ahead than clocks in different places are.
    @Test func aDateIsLaterThanItsFileOnlyBeyondWhatClocksDiffer() throws {
        let lisbon = try #require(TimeZone(identifier: "Europe/Lisbon"))
        let written = try Fixture.date("2026-10-06T11:21:20Z")
        let aYearAhead = try #require(CaptureTime(exif: "2027:10:02 18:14:39"))
        let nextEvening = try #require(CaptureTime(exif: "2026:10:07 23:00:00"))
        let before = try #require(CaptureTime(exif: "2026:10:02 18:14:39"))
        #expect(aYearAhead.isLater(thanFileWritten: written, timeZone: lisbon))
        #expect(!nextEvening.isLater(thanFileWritten: written, timeZone: lisbon))
        #expect(!before.isLater(thanFileWritten: written, timeZone: lisbon))
        // Only a date read from inside the file: a roll's day and a file's own date are given.
        let assigned = CaptureTime(assigned: DayKey(year: 2027, month: 10, day: 2))
        #expect(!assigned.isLater(thanFileWritten: written, timeZone: lisbon))
        #expect(!CaptureTime(fileDate: written.addingTimeInterval(30 * 86_400), timeZone: lisbon).isLater(thanFileWritten: written, timeZone: lisbon))
    }

    /// The same instant is a different day in Tokyo than in UTC. The folder follows the
    /// clock that took the photo.
    @Test func fileDatesAreReadInTheGivenZone() throws {
        let instant = try Fixture.date("2026-09-25T23:30:00Z")
        let utc = CaptureTime(fileDate: instant, timeZone: try #require(TimeZone(identifier: "UTC")))
        let tokyo = CaptureTime(fileDate: instant, timeZone: try #require(TimeZone(identifier: "Asia/Tokyo")))
        #expect(utc.dayKey == DayKey(year: 2026, month: 9, day: 25))
        #expect(tokyo.dayKey == DayKey(year: 2026, month: 9, day: 26))
        #expect(tokyo.source == .fileDate)
    }

    /// An iPhone movie's creation date is its local time plus the offset. The digits are
    /// what the phone showed, wherever this Mac is.
    @Test func readsAPhonesMovieDateAsItsLocalTime() throws {
        let time = try #require(CaptureTime(quickTime: "2025-08-04T23:14:03+0900"))
        #expect(time.description == "2025-08-04 23:14:03")
        #expect(time.source == .movie)
    }

    @Test func readsAMovieDateInUTCOnTheGivenClock() throws {
        let utcZone = try #require(TimeZone(identifier: "UTC"))
        let tokyoZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let utc = try #require(CaptureTime(quickTime: "2025-08-04T20:14:03Z", timeZone: utcZone))
        let tokyo = try #require(CaptureTime(quickTime: "2025-08-04T20:14:03Z", timeZone: tokyoZone))
        #expect(utc.description == "2025-08-04 20:14:03")
        #expect(tokyo.description == "2025-08-05 05:14:03")
        #expect(CaptureTime(quickTime: "not a date") == nil)
    }

    @Test func ordersByTheClock() throws {
        let earlier = try #require(CaptureTime(exif: "2026:09:24 23:59:59"))
        let later = try #require(CaptureTime(exif: "2026:09:25 00:00:00"))
        #expect(earlier < later)
    }
}

struct FolderTemplateTests {
    let capture = CaptureTime(year: 2026, month: 9, day: 5, hour: 8, source: .exif)!

    @Test func yearMonthDayMatchesTheArchive() {
        #expect(FolderTemplate.yearMonthDay.relativePath(for: capture) == "2026/09/05")
    }

    @Test func cameraNamesCantAddFolders() {
        #expect(FolderTemplate("{yyyy}/{camera}").relativePath(for: capture, camera: "X-T4/2") == "2026/X-T4-2")
    }

    @Test func cannotClimbOutOfItsRoot() {
        #expect(FolderTemplate("../{yyyy}/./{MM}//").relativePath(for: capture) == "2026/09")
    }

    @Test func driveNamesComeFromThePath() {
        #expect(Destination(root: URL(filePath: "/Volumes/Photo SSD/pictures")).driveName == "Photo SSD")
        #expect(Destination(root: URL(filePath: "/Users/someone/Pictures")).driveName == "This Mac")
    }
}
