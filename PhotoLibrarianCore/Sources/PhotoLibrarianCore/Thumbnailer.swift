import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

/// A decoded thumbnail. Boxed so it can cross actors whatever `CGImage`'s own
/// `Sendable` status is — it is immutable once made.
public struct Thumbnail: @unchecked Sendable {
    public let cgImage: CGImage

    public init(cgImage: CGImage) {
        self.cgImage = cgImage
    }

    public var width: Int { cgImage.width }
    public var height: Int { cgImage.height }
    /// Roughly what it costs to keep in memory.
    public var byteCost: Int { cgImage.bytesPerRow * cgImage.height }
}

/// Small images for the import grid.
public enum Thumbnailer {
    /// A thumbnail no larger than `maxPixelSize` on its long edge, upright.
    ///
    /// Stills come from the preview the camera embedded in the file, which is quick even
    /// for a RAW — decoding the RAW itself takes about a second a photo. Only when that
    /// preview is missing or tiny is the image decoded.
    ///
    /// The embedded preview does when it's at least `embeddedAtLeast` on its long edge, by
    /// default half the size asked for. The viewer takes a RAW's at any size worth showing,
    /// and decodes the RAW only to look at it at 100% (`fullSize`).
    @concurrent
    public static func thumbnail(
        for url: URL, kind: MediaKind, maxPixelSize: Int, embeddedAtLeast: Int? = nil
    ) async -> Thumbnail? {
        switch kind {
        case .video:
            return await videoFrame(url, maxPixelSize: maxPixelSize)
        case .raw, .image:
            return still(url, maxPixelSize: maxPixelSize, embeddedAtLeast: embeddedAtLeast ?? maxPixelSize / 2)
        }
    }

    /// Every pixel of a still, upright: to look at it at 100%. A RAW is decoded, which takes
    /// one to one and a half seconds for an X-T4 RAF; a JPEG from the same camera, a tenth
    /// of that. Nil for a video.
    @concurrent
    public static func fullSize(for url: URL, kind: MediaKind) async -> Thumbnail? {
        guard kind != .video,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        // Asked for no size, ImageIO makes nothing from a RAF.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(Thumbnail.init)
    }

    static func still(_ url: URL, maxPixelSize: Int, embeddedAtLeast: Int) -> Thumbnail? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let embedded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
           max(embedded.width, embedded.height) >= embeddedAtLeast {
            return Thumbnail(cgImage: embedded)
        }
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(Thumbnail.init)
    }

    static func videoFrame(_ url: URL, maxPixelSize: Int) async -> Thumbnail? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        guard let frame = try? await generator.image(at: .zero) else { return nil }
        return Thumbnail(cgImage: frame.image)
    }
}
