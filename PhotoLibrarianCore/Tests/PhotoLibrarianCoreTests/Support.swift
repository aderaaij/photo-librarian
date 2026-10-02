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
    static func jpeg(
        at url: URL, taken: String = "2026:09:25 14:03:22", model: String = "X-T4", shade: CGFloat = 0.5, type: UTType = .jpeg
    ) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(
            data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(red: shade, green: 0.4, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: model],
        ]
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    /// A Lightroom export: a JPEG that names the file it was made from, as Lightroom's XMP
    /// does with metadata set to "All Metadata".
    @discardableResult
    static func export(
        at url: URL, of source: String, taken: String = "2026:09:25 14:03:22", documentID: String? = nil,
        shade: CGFloat = 0.8
    ) throws -> URL {
        try jpeg(at: url, taken: taken, shade: shade)
        var values = [
            "crs:RawFileName": source,
            "xmpMM:PreservedFileName": source,
            "xmp:CreatorTool": "Adobe Photoshop Lightroom Classic 15.5.1 (Macintosh)",
        ]
        if let documentID { values["xmpMM:OriginalDocumentID"] = documentID }
        try addXMP(values, to: url)
        return url
    }

    /// Adds XMP to a file in place, keeping what's there: `prefix:Name` → value.
    static func addXMP(_ values: [String: String], to url: URL) throws {
        let metadata = CGImageMetadataCreateMutable()
        let namespaces = [
            "crs": "http://ns.adobe.com/camera-raw-settings/1.0/",
            "xmpMM": "http://ns.adobe.com/xap/1.0/mm/",
            "xmp": "http://ns.adobe.com/xap/1.0/",
        ]
        for (prefix, namespace) in namespaces {
            guard CGImageMetadataRegisterNamespaceForPrefix(metadata, namespace as CFString, prefix as CFString, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        for (path, value) in values {
            guard CGImageMetadataSetValueWithPath(metadata, nil, path as CFString, value as CFString) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, CGImageSourceGetType(source)!, 1, nil)!
        let options: [CFString: Any] = [kCGImageDestinationMetadata: metadata, kCGImageDestinationMergeMetadata: true]
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try (data as Data).write(to: url)
    }

    /// Says what a file was derived from, the way Lightroom does: `xmpMM:DerivedFrom`, a
    /// structure with the other file's `stRef:documentID`.
    static func addDerivedFrom(_ documentID: String, to url: URL) throws {
        let metadata = CGImageMetadataCreateMutable()
        let namespaces = ["xmpMM": "http://ns.adobe.com/xap/1.0/mm/", "stRef": "http://ns.adobe.com/xap/1.0/sType/ResourceRef#"]
        for (prefix, namespace) in namespaces {
            guard CGImageMetadataRegisterNamespaceForPrefix(metadata, namespace as CFString, prefix as CFString, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let field = CGImageMetadataTagCreate(
            namespaces["stRef"]! as CFString, "stRef" as CFString, "documentID" as CFString, .string, documentID as CFString
        )!
        let structure = CGImageMetadataTagCreate(
            namespaces["xmpMM"]! as CFString, "xmpMM" as CFString, "DerivedFrom" as CFString, .structure,
            ["documentID": field] as CFDictionary
        )!
        guard CGImageMetadataSetTagWithPath(metadata, nil, "xmpMM:DerivedFrom" as CFString, structure) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, CGImageSourceGetType(source)!, 1, nil)!
        let options: [CFString: Any] = [kCGImageDestinationMetadata: metadata, kCGImageDestinationMergeMetadata: true]
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try (data as Data).write(to: url)
    }

    /// Adds a second XMP packet to a JPEG, after its first: what iOS does to a photo an app
    /// saves to the camera roll.
    static func appendXMPPacket(_ xmp: String, to url: URL) throws {
        var bytes = [UInt8](try Data(contentsOf: url))
        let signature = Array("http://ns.adobe.com/xap/1.0/\0".utf8)
        var offset = 2
        var insertAt: Int?
        while offset + 4 <= bytes.count, bytes[offset] == 0xFF, bytes[offset + 1] != 0xDA {
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            if bytes[offset + 1] == 0xE1, Array(bytes[(offset + 4)..<(offset + 4 + signature.count)]) == signature {
                insertAt = offset + 2 + length
            }
            offset += 2 + length
        }
        guard let insertAt else { throw CocoaError(.fileReadCorruptFile) }
        let payload = signature + Array(xmp.utf8)
        let length = payload.count + 2
        bytes.insert(contentsOf: [0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + payload, at: insertAt)
        try Data(bytes).write(to: url)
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
