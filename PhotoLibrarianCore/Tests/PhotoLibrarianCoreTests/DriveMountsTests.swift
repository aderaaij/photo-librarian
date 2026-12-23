import Foundation
import Testing
@testable import PhotoLibrarianCore

struct DriveMountsTests {
    @Test func aDriveUnderVolumesIsKnownFromItsPath() {
        #expect(DriveMounts.mountPoint(of: "/Volumes/Photo SSD/pictures/2026", others: []) == "/Volumes/Photo SSD")
        #expect(DriveMounts.mountPoint(of: "/Volumes/Photo SSD", others: []) == "/Volumes/Photo SSD")
        #expect(DriveMounts.mountPoint(of: "/Volumes", others: []) == nil)
        #expect(DriveMounts.mountPoint(of: "/Users/someone/Pictures", others: []) == nil)
    }

    @Test func aShareMountedElsewhereIsKnownOnceSeen() {
        let mounts: Set = ["/Users/someone/Mounts/photo", "/Users/someone/Mounts/photo/inner"]
        #expect(DriveMounts.mountPoint(of: "/Users/someone/Mounts/photo/2026", others: mounts) == "/Users/someone/Mounts/photo")
        #expect(DriveMounts.mountPoint(of: "/Users/someone/Mounts/photo/inner/a", others: mounts) == "/Users/someone/Mounts/photo/inner")
        // Another folder whose name only starts the same.
        #expect(DriveMounts.mountPoint(of: "/Users/someone/Mounts/photography", others: mounts) == nil)
    }

    @Test func aRememberedShareHasItsNameAndPlace() {
        let share = "/Users/someone-\(UUID().uuidString)/Mounts/photography"
        let folder = URL(filePath: share + "/lightroom/", directoryHint: .isDirectory)
        #expect(folder.driveName == "This Mac")
        #expect(folder.pathOnDrive == nil)

        DriveMounts.remember([share])
        #expect(folder.driveName == "photography")
        #expect(folder.pathOnDrive == "lightroom")
        #expect(URL(filePath: share).pathOnDrive == "")
    }

    /// The share has gone and a folder is where it was, on the Mac's own disk.
    @Test func aFolderLeftWhereAShareWasIsntAvailable() throws {
        let scratch = try Scratch()
        let share = scratch.path("Mounts/photography")
        let folder = share.appending(path: "lightroom", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(folder.isAvailableFolder)

        DriveMounts.remember([share.folderKey])
        #expect(!folder.isAvailableFolder)
        #expect(folder.isExistingFolder)
        #expect(scratch.url.isAvailableFolder)

        let mirror = Mirror(name: "Photos", source: scratch.url.path, destination: folder.path)
        #expect(throws: MirrorError.self) { try MirrorRunner.checkRoots(of: mirror) }
    }

    @Test func theSystemsOwnVolumesArentDrives() {
        let mounted = DriveMounts.mountedOutsideVolumes()
        #expect(!mounted.contains("/"))
        #expect(!mounted.contains { $0.hasPrefix("/System/") || $0.hasPrefix("/Volumes/") })
        DriveMounts.remember(["/", "/System/Volumes/Data"])
        #expect(!DriveMounts.remembered.contains("/"))
        #expect(!DriveMounts.remembered.contains("/System/Volumes/Data"))
    }
}
