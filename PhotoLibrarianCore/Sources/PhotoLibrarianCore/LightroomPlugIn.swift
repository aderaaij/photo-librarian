import Foundation

/// Lightroom Classic's half of `LightroomHandoff`: a plug-in, written in Lua, that the app
/// carries and puts where Lightroom loads plug-ins from on its own.
///
/// Installing it is the user's action, never the app's own idea. It writes only its own
/// folder, `PhotoLibrarian.lrplugin`, and replaces only a folder that is this plug-in
/// (`isOurs`): anything else by that name is left alone.
public enum LightroomPlugIn {
    public static let folderName = "PhotoLibrarian.lrplugin"
    /// `LrToolkitIdentifier` in its `Info.lua`: how a folder by that name is known to be this one.
    public static let identifier = "com.ardennl.photolibrarian.lightroom"

    /// Where Lightroom Classic loads plug-ins from without being told:
    /// `~/Library/Application Support/Adobe/Lightroom/Modules`. Lightroom doesn't make the
    /// folder itself; a hand-made one is what it looks in.
    public static var modulesFolder: URL {
        URL.applicationSupportDirectory.appending(path: "Adobe/Lightroom/Modules", directoryHint: .isDirectory)
    }

    public enum InstallError: Error, LocalizedError, Equatable {
        /// Lightroom Classic's own settings folder isn't there: it doesn't seem to be installed.
        case noLightroom(String)
        /// Something else has the plug-in's name.
        case notOurs(String)
        /// The plug-in to install isn't where it should be.
        case noPlugIn(String)

        public var errorDescription: String? {
            switch self {
            case .noLightroom(let path):
                "Lightroom Classic doesn't seem to be set up on this Mac: \(path) isn't there. Open Lightroom Classic once, then try again."
            case .notOurs(let path):
                "\(path) is there already and isn't Photo Librarian's plug-in, so it's left alone."
            case .noPlugIn(let path):
                "The plug-in isn't at \(path)."
            }
        }
    }

    /// A plug-in folder's version, from its `Info.lua`: `1.0.0`.
    public static func version(of plugIn: URL) -> String? {
        guard let info = info(of: plugIn) else { return nil }
        func number(_ name: String) -> String? {
            guard let match = info.firstMatch(of: try! Regex("\\b\(name)\\s*=\\s*(\\d+)")) else { return nil }
            return match.output[1].substring.map(String.init)
        }
        guard let major = number("major"), let minor = number("minor") else { return nil }
        return "\(major).\(minor).\(number("revision") ?? "0")"
    }

    /// Whether the folder is this plug-in, by the identifier in its `Info.lua`.
    public static func isOurs(_ plugIn: URL) -> Bool {
        info(of: plugIn)?.contains(identifier) == true
    }

    private static func info(of plugIn: URL) -> String? {
        try? String(contentsOf: plugIn.appending(path: "Info.lua", directoryHint: .notDirectory), encoding: .utf8)
    }

    /// `Config.lua`: which `photolib` the installed plug-in asks, and through which socket
    /// (nil: the installed app's). Written at install, so a test instance's plug-in asks the
    /// test instance. And which install this is (`stamp`), which the plug-in says when it
    /// asks: Lightroom reads a plug-in when it starts, so the copy that's asking can be one
    /// from before.
    public static func config(photolib: String, socket: String?, stamp: String? = nil, version: String? = nil) -> String {
        """
        -- Written by Photo Librarian when it installed this plug-in: where to ask, and which
        -- install this is.
        return {
            photolib = \(luaString(photolib)),
            socket = \(socket.map(luaString) ?? "nil"),
            installed = \(stamp.map(luaString) ?? "nil"),
            version = \(version.map(luaString) ?? "nil"),
        }

        """
    }

    /// What an install is known by: when it was made, in whole seconds since 1970.
    public static func stamp(for date: Date) -> String {
        String(Int(date.timeIntervalSince1970.rounded(.down)))
    }

    /// When the install a stamp names was made.
    public static func date(ofStamp stamp: String) -> Date? {
        Int(stamp).map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    /// Which install a plug-in folder is, from its `Config.lua`. Nil for one installed before
    /// installs were stamped, and for the copy the app carries.
    public static func stamp(of plugIn: URL) -> String? {
        let config = plugIn.appending(path: "Config.lua", directoryHint: .notDirectory)
        guard let text = try? String(contentsOf: config, encoding: .utf8),
              let match = text.firstMatch(of: /\binstalled\s*=\s*"(\d+)"/) else { return nil }
        return String(match.output.1)
    }

    static func luaString(_ text: String) -> String {
        var out = "\""
        for character in text.unicodeScalars {
            switch character {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\0": out += "\\0"
            default: out.unicodeScalars.append(character)
            }
        }
        return out + "\""
    }

    /// Copies the plug-in at `source` into `modules`, with a `Config.lua` for this app, and
    /// returns where it is. An earlier copy of this plug-in is replaced; anything else by its
    /// name stops the install. Lightroom reads plug-ins when it starts.
    @discardableResult
    public static func install(
        _ source: URL, into modules: URL, photolib: String, socket: String?, at date: Date = .now
    ) throws -> URL {
        let files = FileManager.default
        guard isOurs(source) else { throw InstallError.noPlugIn(source.path(percentEncoded: false)) }
        let destination = modules.appending(path: folderName, directoryHint: .isDirectory)
        let exists = files.fileExists(atPath: destination.path(percentEncoded: false))
        if exists, !isOurs(destination) { throw InstallError.notOurs(destination.path(percentEncoded: false)) }
        // Lightroom doesn't make its plug-in folder itself; only that one folder is ever made.
        var isFolder: ObjCBool = false
        if !files.fileExists(atPath: modules.path(percentEncoded: false), isDirectory: &isFolder) || !isFolder.boolValue {
            try files.createDirectory(at: modules, withIntermediateDirectories: false)
        }

        // Made whole beside it first, so Lightroom never finds half a plug-in.
        let staged = modules.appending(path: ".\(folderName).\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try files.copyItem(at: source, to: staged)
            try Data(config(photolib: photolib, socket: socket, stamp: stamp(for: date), version: version(of: source)).utf8)
                .write(to: staged.appending(path: "Config.lua", directoryHint: .notDirectory), options: .atomic)
            if exists {
                _ = try files.replaceItemAt(destination, withItemAt: staged)
            } else {
                try files.moveItem(at: staged, to: destination)
            }
        } catch {
            try? files.removeItem(at: staged)
            throw error
        }
        return destination
    }
}

