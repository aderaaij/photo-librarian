import Foundation
import Testing
@testable import PhotoLibrarianCore

struct FolderDateTests {
    @Test func readsTheDateAnArchiveIsFiledBy() {
        #expect(date("/Volumes/Extreme SSD/pictures/2026/09/25") == .day(year: 2026, month: 9, day: 25))
        #expect(date("/Volumes/Extreme SSD/pictures/2026/09") == .month(year: 2026, month: 9))
        #expect(date("/Volumes/Extreme SSD/pictures/2026") == .year(2026))
        #expect(date("/Users/me/Pictures/2025/1/5") == .day(year: 2025, month: 1, day: 5))
    }

    @Test func readsLightroomsDayFolders() {
        #expect(date("/Photos/2026/2026-09-25") == .day(year: 2026, month: 9, day: 25))
        #expect(date("/Photos/2026-09-25 Lisbon") == .day(year: 2026, month: 9, day: 25))
        #expect(date("/Photos/2026-09-25_2") == .day(year: 2026, month: 9, day: 25))
    }

    /// Only a real day: a folder of rolls or variants isn't one, whatever its digits.
    @Test func leavesEverythingElseAlone() {
        #expect(date("/pictures/film/2026/Roll8264 G200 2343") == nil)
        #expect(date("/pictures/2026/09/25/exports") == nil)
        #expect(date("/lightroom/2024-mac-variants") == nil)
        #expect(date("/lightroom/2024-mac-variants/08") == nil)
        #expect(date("/pictures/2026/02/30") == nil)
        #expect(date("/pictures/2026/13") == nil)
        #expect(date("/pictures/2026/09/00") == nil)
        #expect(date("/pictures/100_FUJI") == nil)
        #expect(date("/pictures/0042") == nil)
        #expect(date("/pictures/2026-9-25") == nil)
        #expect(date("/pictures/2026-09-25x") == nil)
        #expect(date("/") == nil)
    }

    private func date(_ path: String) -> FolderDate? {
        FolderDate(URL(filePath: path, directoryHint: .isDirectory))
    }
}
