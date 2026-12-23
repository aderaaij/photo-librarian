import AppKit
import PhotoLibrarianCore

/// A mounted camera card.
struct MountedCard: Sendable, Hashable, Identifiable {
    let url: URL
    let name: String

    var id: String { url.path(percentEncoded: false) }
}

/// Tells the app when volumes come and go.
@MainActor
final class VolumeMonitor {
    var onChange: (@MainActor () -> Void)?
    private var observers: [any NSObjectProtocol] = []

    private static let mountPointsKey = "driveMountPoints"

    /// Notes where drives are mounted outside `/Volumes`, and keeps that between launches: a
    /// share that's gone when the app starts still has a name, and a folder left in its place
    /// isn't copied into. A development build only reads it, like every other default.
    static func rememberMountPoints() {
        let defaults = UserDefaults.standard
        let saved = Set(defaults.stringArray(forKey: mountPointsKey) ?? [])
        DriveMounts.remember(saved)
        DriveMounts.remember(DriveMounts.mountedOutsideVolumes())
        #if !DEBUG
        let all = DriveMounts.remembered
        if all != saved { defaults.set(all.sorted(), forKey: mountPointsKey) }
        #endif
    }

    init() {
        let center = NSWorkspace.shared.notificationCenter
        let names = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    Self.rememberMountPoints()
                    self?.onChange?()
                }
            })
        }
    }

    /// Local volumes with a `DCIM` folder at their root. Network shares are never asked:
    /// a card is always local, and a stat against an asleep NAS can stall for seconds.
    @concurrent
    nonisolated static func mountedCards() async -> [MountedCard] {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeIsLocalKey, .volumeIsRootFileSystemKey]
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []
        return volumes.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsLocal == true,
                  values.volumeIsRootFileSystem != true,
                  CardScanner.isCameraCard(url)
            else { return nil }
            return MountedCard(url: url, name: values.volumeName ?? url.lastPathComponent)
        }
    }
}
