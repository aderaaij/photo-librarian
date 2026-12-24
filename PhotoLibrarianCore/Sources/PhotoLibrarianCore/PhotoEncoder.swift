import CoreGraphics
import Foundation

/// Turns photos and words into vectors in one shared space, where a photo is near the words
/// that describe it: a CLIP-style model, an image encoder and a text encoder trained together.
///
/// Everything around the model — the pass, the index, the search — knows only this, so another
/// model is another type that conforms, and nothing else.
public protocol PhotoEncoder: Sendable {
    var model: PhotoModel { get }

    /// Any length: it's scaled to 1 when it's kept.
    func vector(of photo: Thumbnail) async throws -> [Float]
    func vector(of words: String) async throws -> [Float]
}

public struct PhotoModel: Sendable, Hashable {
    /// The model, its variant and how photos are fed to it: `name-variant/1`. Vectors carry it
    /// (`PhotoVector.model`), and only vectors of one id are compared, so change it when a photo's
    /// vector would come out differently. The next pass then makes them all again.
    public let id: String
    /// How well a photo has to match to be shown at all. Every model scores on a scale of its own:
    /// a good match is 0.3 to one and 0.1 to another.
    public let cutOff: Float

    public init(id: String, cutOff: Float) {
        self.id = id
        self.cutOff = cutOff
    }
}

#if DEBUG
/// Stands in for a model, in tests and in a development build (`-debugColourEncoder YES`): it knows
/// how much of a picture is which colour, and the colours' names. Enough to go the whole way
/// with; it says nothing about how well a real model finds anything.
public struct ColourEncoder: PhotoEncoder {
    public let model: PhotoModel

    static let colours: [(name: String, red: Double, green: Double, blue: Double)] = [
        ("red", 0.85, 0.1, 0.1), ("orange", 0.95, 0.55, 0.1), ("yellow", 0.95, 0.9, 0.2), ("green", 0.15, 0.6, 0.2),
        ("blue", 0.15, 0.3, 0.85), ("purple", 0.5, 0.15, 0.6), ("black", 0, 0, 0), ("grey", 0.5, 0.5, 0.5), ("white", 1, 1, 1),
    ]

    public init(id: String = "colours/1") {
        model = PhotoModel(id: id, cutOff: 0.5)
    }

    public func vector(of photo: Thumbnail) async throws -> [Float] {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(
                data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
            context?.draw(photo.cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        var vector = [Float](repeating: 0, count: Self.colours.count)
        for pixel in stride(from: 0, to: pixels.count, by: 4) {
            let (red, green, blue) = (Double(pixels[pixel]) / 255, Double(pixels[pixel + 1]) / 255, Double(pixels[pixel + 2]) / 255)
            func distance(_ index: Int) -> Double {
                let colour = Self.colours[index]
                return pow(red - colour.red, 2) + pow(green - colour.green, 2) + pow(blue - colour.blue, 2)
            }
            if let nearest = Self.colours.indices.min(by: { distance($0) < distance($1) }) { vector[nearest] += 1 }
        }
        return vector
    }

    /// Words that name no colour are as near to one as to another.
    public func vector(of words: String) async throws -> [Float] {
        let words = Set(words.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        let named = Self.colours.map { words.contains($0.name) ? Float(1) : 0 }
        return named.contains(1) ? named : named.map { _ in 1 }
    }
}
#endif
