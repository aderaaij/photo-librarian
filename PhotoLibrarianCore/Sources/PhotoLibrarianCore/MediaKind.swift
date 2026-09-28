import Foundation

/// What a file on a card is, as far as importing is concerned.
public enum MediaKind: String, Codable, Sendable, Comparable {
    case raw
    case image
    case video

    /// RAW first, so a RAW+JPEG pair lists its RAW first.
    private var rank: Int {
        switch self {
        case .raw: 0
        case .image: 1
        case .video: 2
        }
    }

    public static func < (a: MediaKind, b: MediaKind) -> Bool { a.rank < b.rank }

    public static func of(_ url: URL) -> MediaKind? { of(extension: url.pathExtension) }

    public static func of(extension ext: String) -> MediaKind? {
        let ext = ext.lowercased()
        if rawExtensions.contains(ext) { return .raw }
        if imageExtensions.contains(ext) { return .image }
        if videoExtensions.contains(ext) { return .video }
        return nil
    }

    private static let rawExtensions: Set<String> = [
        "raf", "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2",
        "orf", "rw2", "pef", "srw", "3fr", "iiq", "x3f", "rwl", "gpr",
    ]
    /// `hif` is Fujifilm's name for HEIF.
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "hif", "heic", "heif", "tif", "tiff", "png"]
    private static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "mts", "m2ts", "avi"]
}
