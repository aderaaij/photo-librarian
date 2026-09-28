import Foundation

/// What a template fills its tokens with.
public struct TemplateValues: Sendable, Hashable {
    /// The date the folder is filed under: when a shot was taken, or when a roll was developed.
    public var date: CaptureTime
    public var camera: String?
    public var roll: String?

    public init(date: CaptureTime, camera: String? = nil, roll: String? = nil) {
        self.date = date
        self.camera = camera
        self.roll = roll
    }
}

/// How a shot becomes a folder under a destination, e.g. `{yyyy}/{MM}/{dd}`.
public struct FolderTemplate: Sendable, Hashable, Codable {
    public var pattern: String

    public init(_ pattern: String) { self.pattern = pattern }

    /// `2026/09/25` — one folder per day.
    public static let yearMonthDay = FolderTemplate("{yyyy}/{MM}/{dd}")

    /// `film/2026/Roll8264 G200 2343` — one folder per roll, under the year it was developed.
    public static let filmRoll = FolderTemplate("film/{yyyy}/{roll}")

    public static let tokens = "{yyyy} year · {yy} short year · {MM} month · {dd} day · {camera} camera model · {roll} film roll"

    public func relativePath(for capture: CaptureTime, camera: String? = nil) -> String {
        relativePath(for: TemplateValues(date: capture, camera: camera))
    }

    /// The subfolder for a shot. Empty components and `.`/`..` are dropped, and names can't
    /// contain `/`, so a template can never climb out of its root or add a level.
    public func relativePath(for values: TemplateValues) -> String {
        let date = values.date
        let expanded = pattern
            .replacingOccurrences(of: "{yyyy}", with: String(format: "%04d", date.year))
            .replacingOccurrences(of: "{yy}", with: String(format: "%02d", date.year % 100))
            .replacingOccurrences(of: "{MM}", with: String(format: "%02d", date.month))
            .replacingOccurrences(of: "{dd}", with: String(format: "%02d", date.day))
            .replacingOccurrences(of: "{camera}", with: Self.pathSafe(values.camera, otherwise: "Unknown Camera"))
            .replacingOccurrences(of: "{roll}", with: Self.pathSafe(values.roll, otherwise: "Untitled Roll"))
        return expanded
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            .joined(separator: "/")
    }

    private static func pathSafe(_ name: String?, otherwise fallback: String) -> String {
        let name = (name ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return fallback }
        return name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }
}

/// Where imports go: a root folder that has to exist already, and the subfolders beneath it.
public struct Destination: Sendable, Hashable, Codable {
    public var root: URL
    public var template: FolderTemplate

    public init(root: URL, template: FolderTemplate = .yearMonthDay) {
        self.root = root
        self.template = template
    }

    /// Whether the root is there right now.
    ///
    /// Nothing ever creates the root. Under `/Volumes`, a missing root means the drive is
    /// unplugged, and creating it would put photos on the boot disk instead.
    public var isAvailable: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// The folder a shot goes in.
    public func folder(for values: TemplateValues) -> URL {
        let relative = template.relativePath(for: values)
        return relative.isEmpty ? root : root.appending(path: relative, directoryHint: .isDirectory)
    }

    public func folder(for capture: CaptureTime, camera: String?) -> URL {
        folder(for: TemplateValues(date: capture, camera: camera))
    }

    /// `Photo SSD` for anything under `/Volumes/Photo SSD`, `This Mac` otherwise.
    /// Readable while the drive is unplugged, when the volume can't be asked its name.
    public var driveName: String {
        let components = root.pathComponents
        if components.count > 2, components[1] == "Volumes" { return components[2] }
        return "This Mac"
    }

    /// Whether names differing only in case are different files here. The NAS says yes;
    /// APFS and exFAT as macOS formats them say no.
    public var isCaseSensitive: Bool {
        (try? root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames ?? false
    }
}
