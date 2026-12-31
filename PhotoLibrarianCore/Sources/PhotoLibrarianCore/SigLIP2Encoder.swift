import CoreGraphics
import CoreML
import Foundation

/// SigLIP 2 (Google's, base, 256 px), as Core ML: finds photos by a description in English and, less
/// surely, in many other languages. On the processor and the Neural Engine, never the graphics
/// processor: it's there for the window.
///
/// Its files aren't part of the app (`PhotoModelFolder`). Each half is read when it's first needed
/// and let go of once it hasn't been for a while: the words' half alone is over half a gigabyte.
public struct SigLIP2Encoder: PhotoEncoder {
    /// Change the number after the slash when photos are fed to it in another way.
    ///
    /// The cut-off is from real photos, by eye: what a photo shows is mostly at 0.1 to 0.2, and
    /// things in none of them stay under 0.09. It lets a few near misses in, at the end.
    public let model = PhotoModel(id: "siglip2-base-patch16-256/1", cutOff: 0.08)

    static let side = 256
    static let textLength = 64

    private let images: KeptWhileUsed<CoreMLModel>
    private let texts: KeptWhileUsed<CoreMLModel>
    private let tokenizer: KeptWhileUsed<GemmaTokenizer>

    public init(folder: PhotoModelFolder) {
        images = KeptWhileUsed { try await folder.load(PhotoModelFolder.images) }
        texts = KeptWhileUsed { try await folder.load(PhotoModelFolder.texts) }
        tokenizer = KeptWhileUsed {
            try GemmaTokenizer(json: Data(contentsOf: folder.url.appending(path: PhotoModelFolder.tokenizer), options: .mappedIfSafe))
        }
    }

    @concurrent
    public func vector(of photo: Thumbnail) async throws -> [Float] {
        let pixels = try Self.pixels(of: photo.cgImage)
        return try await images.value().vector(of: MLShapedArray(scalars: pixels, shape: [1, 3, Self.side, Self.side]))
    }

    @concurrent
    public func vector(of words: String) async throws -> [Float] {
        let line = try await tokenizer.value().line(words, length: Self.textLength)
        return try await texts.value().vector(of: MLShapedArray(scalars: line, shape: [1, Self.textLength]))
    }

    /// A photo the way the model was trained to see one: the whole of it, squeezed into a square
    /// — not cropped — and each of its reds, then greens, then blues from -1 to 1.
    static func pixels(of image: CGImage) throws -> [Float] {
        let (width, height) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw CocoaError(.fileReadCorruptFile) }
        // Rows first, then columns: each turns what it's given on its side, so twice is upright.
        let rows = shrunk(pixels, width: width, height: height)
        let square = shrunk(rows, width: height, height: side)
        var planes = [Float](repeating: 0, count: 3 * side * side)
        for channel in 0..<3 {
            for pixel in 0..<side * side {
                planes[channel * side * side + pixel] = Float(square[pixel * 4 + channel]) / 127.5 - 1
            }
        }
        return planes
    }

    /// Every row made `side` pixels long, and the picture turned on its side: `side` rows of
    /// `height`. As Pillow's `BILINEAR` does it, which the model's own tools use: every pixel that
    /// falls under the new one counts, by how near its middle it is, and the result's rounded.
    static func shrunk(_ pixels: [UInt8], width: Int, height: Int) -> [UInt8] {
        let scale = Double(width) / Double(side)
        let reach = max(scale, 1)
        var result = [UInt8](repeating: 0, count: side * height * 4)
        pixels.withUnsafeBufferPointer { pixels in
            result.withUnsafeMutableBufferPointer { result in
                for column in 0..<side {
                    let middle = (Double(column) + 0.5) * scale
                    let first = max(0, Int(middle - reach + 0.5))
                    let last = min(width, Int(middle + reach + 0.5))
                    let shares = (first..<last).map { max(0, 1 - abs(Double($0) + 0.5 - middle) / reach) }
                    let total = shares.reduce(0, +)
                    let weights = shares.map { Float($0 / total) }
                    weights.withUnsafeBufferPointer { weights in
                        for row in 0..<height {
                            var sum = SIMD4<Float>(repeating: 0.5)
                            var source = (row * width + first) * 4
                            for weight in weights {
                                sum += weight * SIMD4(
                                    Float(pixels[source]), Float(pixels[source + 1]), Float(pixels[source + 2]), 0
                                )
                                source += 4
                            }
                            let target = (column * height + row) * 4
                            for channel in 0..<3 { result[target + channel] = UInt8(min(sum[channel], 255)) }
                        }
                    }
                }
            }
        }
        return result
    }
}

/// Where the files of `SigLIP2Encoder` are. They're 784 MB and don't come with the app:
/// `PhotoModelInstaller` puts them there when the user asks, or the user does by hand.
public struct PhotoModelFolder: Sendable {
    public static let name = "siglip2-base-patch16-256"
    /// Fluid Inference's Core ML version of Google's model, both under Apache 2.0, at the revision the
    /// sizes and hashes below are of.
    static let repository = "https://huggingface.co/FluidInference/siglip2-base-patch16-256-coreml"
    public static let revision = "524a5a7d666f23002853831915cf1cc13734f73f"
    /// Its page, for a person to look at.
    public static let source = URL(string: "\(repository)/tree/\(revision)")!
    /// What each file's path is added to, to download it.
    static let downloads = URL(string: "\(repository)/resolve/\(revision)/")!

    static let images = "siglip2-base-patch16-256-image-fp16"
    static let texts = "siglip2-base-patch16-256-text-fp16"
    static let tokenizer = "tokenizer.json"

    struct File: Sendable, Hashable {
        let path: String
        let size: Int64
        /// As Hugging Face has it, lower-case hex.
        let sha256: String
    }

    /// What has to be there. By size too: a copy that was stopped half-way isn't a model, and
    /// another model's vectors would pass for this one's. The hashes are for `PhotoModelInstaller`:
    /// reading all of it at every launch would be too much.
    static let files: [File] = [
        File(path: "\(images).mlpackage/Manifest.json", size: 617,
             sha256: "964a40aa63c2d201a30f0aeab68aef8abc95c854a34f4cae533051cd99996e72"),
        File(path: "\(images).mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 140_042,
             sha256: "702fdc0b557984e16e4bbcce4eec3568f08a7459bd3c27c770a487823bda808b"),
        File(path: "\(images).mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 184_692_800,
             sha256: "da086438b60ada3566f8c91bd8a632462f28d344186e7f60cb5abd223d2e99a8"),
        File(path: "\(texts).mlpackage/Manifest.json", size: 617,
             sha256: "a5dfacf23259261d32c5af26c5cfe4c41a44f0584739b2ef10e70c7f11c2a620"),
        File(path: "\(texts).mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 128_779,
             sha256: "69fce0f538fbe78c45b953e1cc396fb912d701c6f985ac825bdec92833aca452"),
        File(path: "\(texts).mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 564_620_224,
             sha256: "9a52dd8222973b6b4cdf55983689bb2fa18a27fcd20b83f8d8fb89de544530b5"),
        File(path: tokenizer, size: 34_363_038,
             sha256: "caefd63119539a63be2d55ef3e05023fbb793948c4bda5bc0c366b42a382f903"),
    ]

    public enum State: Sendable, Hashable {
        case ready
        case missing
        /// These aren't there, or aren't the size they should be.
        case incomplete([String])
    }

    public let url: URL
    /// Where Core ML's own form of it is kept: a cache, made at first use.
    let compiled: URL
    /// `Self.files`, but for tests.
    let files: [File]

    public init(url: URL, compiled: URL) {
        self.init(url: url, compiled: compiled, files: Self.files)
    }

    init(url: URL, compiled: URL, files: [File]) {
        self.url = url
        self.compiled = compiled
        self.files = files
    }

    /// How large the model is.
    public var byteCount: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Where `PhotoModelInstaller` gathers the files until all of them are there: beside the
    /// folder, so that putting it in place is one rename.
    public var partial: URL {
        url.deletingLastPathComponent()
            .appending(path: "\(url.lastPathComponent).photolibrarian-download", directoryHint: .isDirectory)
    }

    /// How much of the model a stopped download has left there, to go on from.
    public var partialByteCount: Int64 {
        files.reduce(0) { sum, file in
            let size = Self.size(of: partial.appending(path: file.path)) ?? 0
            return sum + (size <= file.size ? size : 0)
        }
    }

    static func size(of file: URL) -> Int64? {
        // Asked afresh: a URL keeps the values it was asked for.
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    /// `~/Library/Application Support/PhotoLibrarian/Models/siglip2-base-patch16-256`
    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "PhotoLibrarian/Models/\(name)", directoryHint: .isDirectory)
    }

    public var state: State {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder), isFolder.boolValue
        else { return .missing }
        let wrong = files.filter { file in
            let values = try? url.appending(path: file.path).resourceValues(forKeys: [.fileSizeKey])
            return values?.fileSize.map(Int64.init) != file.size
        }
        return wrong.isEmpty ? .ready : .incomplete(wrong.map(\.path))
    }

    /// Compiles it when it hasn't been yet, and again when what's kept can't be read.
    func load(_ name: String) async throws -> CoreMLModel {
        let kept = compiled.appending(path: "\(name).mlmodelc", directoryHint: .isDirectory)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        let files = FileManager.default
        if files.fileExists(atPath: kept.path(percentEncoded: false)) {
            if let model = try? await MLModel.load(contentsOf: kept, configuration: configuration) { return CoreMLModel(model) }
            try files.removeItem(at: kept)
        }
        let made = try await MLModel.compileModel(at: url.appending(path: "\(name).mlpackage", directoryHint: .isDirectory))
        try files.createDirectory(at: compiled, withIntermediateDirectories: true)
        try files.moveItem(at: made, to: kept)
        return CoreMLModel(try await MLModel.load(contentsOf: kept, configuration: configuration))
    }
}

/// A Core ML model with one input and one output, a vector.
///
/// Unchecked, but safe: the model's never changed, and Core ML's asynchronous prediction may be
/// asked for from anywhere, also while another is under way.
struct CoreMLModel: @unchecked Sendable {
    private let model: MLModel

    init(_ model: MLModel) { self.model = model }

    func vector(of input: MLShapedArray<some MLShapedArrayScalar>) async throws -> [Float] {
        guard let name = model.modelDescription.inputDescriptionsByName.keys.first else { throw PhotoSearch.Problem.unusableVector }
        let features = try MLDictionaryFeatureProvider(dictionary: [name: MLFeatureValue(shapedArray: input)])
        let output = try await model.prediction(from: features)
        guard let name = output.featureNames.first, let vector = output.featureValue(for: name)?.shapedArrayValue(of: Float.self)
        else { throw PhotoSearch.Problem.unusableVector }
        return vector.scalars
    }
}

/// Something large that's made when it's first asked for, and let go of once no one has for a
/// while.
actor KeptWhileUsed<Value: Sendable> {
    private let idle: Duration
    private let make: @Sendable () async throws -> Value
    private var made: Task<Value, any Error>?
    private var release: Task<Void, Never>?

    init(for idle: Duration = .seconds(120), make: @escaping @Sendable () async throws -> Value) {
        self.idle = idle
        self.make = make
    }

    func value() async throws -> Value {
        release?.cancel()
        let made = made ?? Task { [make] in try await make() }
        self.made = made
        do {
            let value = try await made.value
            release?.cancel()
            release = Task { [idle] in
                try? await Task.sleep(for: idle)
                if !Task.isCancelled { self.made = nil }
            }
            return value
        } catch {
            self.made = nil
            throw error
        }
    }
}
