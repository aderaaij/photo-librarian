import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What importing needs to know about a still.
public struct PhotoMetadata: Sendable, Hashable {
    public var capture: CaptureTime?
    public var cameraMake: String?
    public var cameraModel: String?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
}

public enum MetadataReader {
    /// Reads a still's EXIF/TIFF headers. ImageIO reads only the bytes it needs, so this
    /// stays cheap for a 56 MB RAF on a card.
    ///
    /// - Parameter type: what the file is, for a file whose name doesn't say — a download
    ///   still under its temporary name.
    public static func read(_ url: URL, type: UTType? = nil) -> PhotoMetadata {
        imageSource(url, type: type).map(read) ?? PhotoMetadata()
    }

    /// The same, from the start of a file: enough of it to hold the headers.
    public static func read(_ data: Data, type: UTType? = nil) -> PhotoMetadata {
        imageSource(data, type: type).map(read) ?? PhotoMetadata()
    }

    static func imageSource(_ url: URL, type: UTType?) -> CGImageSource? {
        CGImageSourceCreateWithURL(url as CFURL, sourceOptions(type))
    }

    static func imageSource(_ data: Data, type: UTType?) -> CGImageSource? {
        CGImageSourceCreateWithData(data as CFData, sourceOptions(type))
    }

    private static func sourceOptions(_ type: UTType?) -> CFDictionary {
        var options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let type { options[kCGImageSourceTypeIdentifierHint] = type.identifier }
        return options as CFDictionary
    }

    static func read(_ source: CGImageSource) -> PhotoMetadata {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
                as? [CFString: Any]
        else { return PhotoMetadata() }

        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String
            ?? exif[kCGImagePropertyExifDateTimeDigitized] as? String
            ?? tiff[kCGImagePropertyTIFFDateTime] as? String
        let make = (tiff[kCGImagePropertyTIFFMake] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (tiff[kCGImagePropertyTIFFModel] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return PhotoMetadata(
            capture: taken.flatMap { CaptureTime(exif: $0) },
            cameraMake: make?.isEmpty == false ? make : nil,
            cameraModel: model?.isEmpty == false ? model : nil,
            pixelWidth: properties[kCGImagePropertyPixelWidth] as? Int,
            pixelHeight: properties[kCGImagePropertyPixelHeight] as? Int
        )
    }

    /// Reads a movie's QuickTime metadata: the creation date a phone writes in local time,
    /// and the device. A camera's clips usually have neither, which is why a card's videos
    /// are dated by their file instead.
    public static func readMovie(_ url: URL, type: UTType? = nil) async -> PhotoMetadata {
        var options: [String: Any] = [:]
        if let mime = type?.preferredMIMEType { options[AVURLAssetOverrideMIMETypeKey] = mime }
        let asset = AVURLAsset(url: url, options: options)
        guard let items = try? await asset.load(.metadata) else { return PhotoMetadata() }
        func string(_ identifier: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first,
                  let value = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty
            else { return nil }
            return value
        }
        return PhotoMetadata(
            capture: await string(.quickTimeMetadataCreationDate).flatMap { CaptureTime(quickTime: $0) },
            cameraMake: await string(.quickTimeMetadataMake),
            cameraModel: await string(.quickTimeMetadataModel)
        )
    }
}
