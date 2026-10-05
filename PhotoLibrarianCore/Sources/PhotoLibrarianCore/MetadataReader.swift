import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What importing needs to know about a still, and what the library finds photos by.
public struct PhotoMetadata: Sendable, Hashable {
    public var capture: CaptureTime?
    public var cameraMake: String?
    public var cameraModel: String?
    /// As stored, before `orientation` turns it.
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// EXIF's 1–8. 5 to 8 are turned a quarter, so the picture is as wide as it's stored tall.
    public var orientation: Int?
    public var lensModel: String?
    /// Millimetres, as the lens was set, not the 35 mm equivalent.
    public var focalLength: Double?
    public var fNumber: Double?
    /// Seconds.
    public var exposureTime: Double?
    public var iso: Int?
    public var latitude: Double?
    public var longitude: Double?

    /// Width over height as the picture is shown, turned by its orientation.
    public var aspect: Double? {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else { return nil }
        let turned = (5...8).contains(orientation ?? 1)
        return turned ? Double(pixelHeight) / Double(pixelWidth) : Double(pixelWidth) / Double(pixelHeight)
    }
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
        let aux = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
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
            pixelHeight: properties[kCGImagePropertyPixelHeight] as? Int,
            orientation: properties[kCGImagePropertyOrientation] as? Int,
            lensModel: text(exif[kCGImagePropertyExifLensModel]) ?? text(aux[kCGImagePropertyExifAuxLensModel]),
            focalLength: positive(exif[kCGImagePropertyExifFocalLength]),
            fNumber: positive(exif[kCGImagePropertyExifFNumber]),
            exposureTime: positive(exif[kCGImagePropertyExifExposureTime]),
            iso: (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { $0 > 0 },
            latitude: coordinate(gps, kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef, negative: "S"),
            longitude: coordinate(gps, kCGImagePropertyGPSLongitude, kCGImagePropertyGPSLongitudeRef, negative: "W")
        )
    }

    private static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func positive(_ value: Any?) -> Double? {
        guard let number = value as? Double, number.isFinite, number > 0 else { return nil }
        return number
    }

    /// Degrees, south and west negative. A phone that hadn't found itself writes zeros for
    /// both, which isn't a place anyone took a photo, so that counts as none.
    private static func coordinate(
        _ gps: [CFString: Any], _ key: CFString, _ refKey: CFString, negative: String
    ) -> Double? {
        guard let degrees = gps[key] as? Double, degrees.isFinite, degrees != 0 else { return nil }
        return (gps[refKey] as? String)?.uppercased() == negative ? -degrees : degrees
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
        var metadata = PhotoMetadata(
            capture: await string(.quickTimeMetadataCreationDate).flatMap { CaptureTime(quickTime: $0) },
            cameraMake: await string(.quickTimeMetadataMake),
            cameraModel: await string(.quickTimeMetadataModel)
        )
        // Its shape as it plays: a phone held upright records sideways and turns it.
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let shown = size.applying(transform)
            metadata.pixelWidth = Int(abs(shown.width).rounded())
            metadata.pixelHeight = Int(abs(shown.height).rounded())
        }
        return metadata
    }
}
