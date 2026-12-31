import os

/// Unified logging on the app's own subsystem.
///
/// The level is chosen for what survives: the unified log keeps `.notice` and above on
/// disk, so everything needed to explain an import afterwards — counts, sizes, paths and
/// every error — is `.notice` or `.error`. Per-file traces are `.debug`.
public enum Log {
    public static let subsystem = "com.ardennl.PhotoLibrarian"

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let cards = Logger(subsystem: subsystem, category: "cards")
    public static let importer = Logger(subsystem: subsystem, category: "import")
    public static let store = Logger(subsystem: subsystem, category: "store")
    public static let photos = Logger(subsystem: subsystem, category: "photos")
    public static let backup = Logger(subsystem: subsystem, category: "backup")
    public static let thumbnails = Logger(subsystem: subsystem, category: "thumbnails")
    public static let library = Logger(subsystem: subsystem, category: "library")
    public static let shortcut = Logger(subsystem: subsystem, category: "shortcut")
}
