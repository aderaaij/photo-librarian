import Foundation
import ImageIO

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
    public static func read(_ url: URL) -> PhotoMetadata {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, noCache),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, noCache) as? [CFString: Any]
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
}
