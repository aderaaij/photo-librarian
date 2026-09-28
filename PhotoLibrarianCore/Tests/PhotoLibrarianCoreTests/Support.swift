import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import PhotoLibrarianCore

/// A folder under the temporary directory, removed when the test is done with it.
final class Scratch {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "PhotoLibrarianTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        // Some tests lock folders on purpose; unlock them so the cleanup works.
        let fm = FileManager.default
        if let paths = fm.enumerator(atPath: url.path(percentEncoded: false))?.allObjects as? [String] {
            for path in paths {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.appending(path: path).path(percentEncoded: false))
            }
        }
        try? fm.removeItem(at: url)
    }

    func path(_ relative: String) -> URL { url.appending(path: relative) }

    func folder(_ relative: String) throws -> URL {
        let folder = url.appending(path: relative, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

enum Fixture {
    /// A small JPEG with `DateTimeOriginal` and a camera model — a stand-in camera file.
    @discardableResult
    static func jpeg(at url: URL, taken: String = "2026:09:25 14:03:22", model: String = "X-T4", shade: CGFloat = 0.5) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(
            data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(red: shade, green: 0.4, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: model],
        ]
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    /// Arbitrary bytes: a stand-in RAW or video the metadata reader can't parse.
    @discardableResult
    static func bytes(_ count: Int, at url: URL, seed: UInt8 = 7, modified: Date? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) })
        try data.write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path(percentEncoded: false))
        }
        return url
    }

    static func modificationDate(of url: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.modificationDate] as? Date
    }

    static func names(in folder: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)))
    }

    static func date(_ iso: String) throws -> Date { try Date(iso, strategy: .iso8601) }
}
