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
    @concurrent
    public static func thumbnail(for url: URL, kind: MediaKind, maxPixelSize: Int) async -> Thumbnail? {
        switch kind {
        case .video:
            return await videoFrame(url, maxPixelSize: maxPixelSize)
        case .raw, .image:
            return still(url, maxPixelSize: maxPixelSize)
        }
    }

    static func still(_ url: URL, maxPixelSize: Int) -> Thumbnail? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let embedded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
           max(embedded.width, embedded.height) >= maxPixelSize / 2 {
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
