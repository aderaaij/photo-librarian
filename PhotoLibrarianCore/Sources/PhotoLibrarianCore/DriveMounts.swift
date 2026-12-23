import Foundation
import Synchronization

/// Where drives are, for the ones that aren't under `/Volumes`.
///
/// macOS mounts a drive under `/Volumes`, and there the path alone says which drive a folder
/// is on. An automounter can put a network share anywhere: AutoMounter keeps them in its own
/// folder in the home folder. Such a path says nothing by itself, least of all while the
/// share is gone, so each place a drive is seen at is remembered.
public enum DriveMounts {
    private static let known = Mutex<Set<String>>([])

    /// Every place outside `/Volumes` a drive has been seen at, as `remember` was told.
    public static var remembered: Set<String> { known.withLock { $0 } }

    public static func remember(_ mountPoints: some Sequence<String>) {
        let outside = mountPoints.filter(isOutsideVolumes)
        known.withLock { $0.formUnion(outside) }
    }

    /// The drives mounted outside `/Volumes` now, without the ones macOS keeps for itself
    /// (simulator runtimes, the system's own volumes). It reads the kernel's list and asks no
    /// drive anything, so an asleep NAS can't hold it up.
    public static func mountedOutsideVolumes() -> [String] {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&list, MNT_NOWAIT)
        guard count > 0, let list else { return [] }
        return (0..<Int(count)).compactMap { index in
            var mount = list[index]
            guard mount.f_flags & UInt32(MNT_DONTBROWSE) == 0 else { return nil }
            let path = withUnsafeBytes(of: &mount.f_mntonname) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            return isOutsideVolumes(path) ? path : nil
        }
    }

    /// The mount point of the drive a path is on: `/Volumes/<name>`, or the closest of
    /// `others` above it. Nil on the Mac's own disk.
    static func mountPoint(of path: String, others: Set<String>) -> String? {
        let components = path.split(separator: "/")
        if components.count > 1, components[0] == "Volumes" { return "/Volumes/\(components[1])" }
        return others.filter { path == $0 || path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    private static func isOutsideVolumes(_ path: String) -> Bool {
        path.hasPrefix("/") && path != "/" && !path.hasPrefix("/Volumes/") && !path.hasPrefix("/System/")
    }
}

extension URL {
    /// Where the drive this is on is mounted, or was when it was last connected: worked out
    /// from the path, asking no drive. Nil on the Mac's own disk.
    public var driveMountPoint: String? {
        DriveMounts.mountPoint(of: folderKey, others: DriveMounts.remembered)
    }

    /// The path from the drive's top: `pictures` for `/Volumes/Photo SSD/pictures`, empty for
    /// the drive itself. Nil on the Mac's own disk.
    public var pathOnDrive: String? {
        driveMountPoint.map { String(folderKey.dropFirst($0.count).drop { $0 == "/" }) }
    }
}
