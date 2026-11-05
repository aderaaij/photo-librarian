import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A side of a scan.
public enum ScanSide: String, Codable, Sendable, CaseIterable, Hashable {
    case left, top, right, bottom
}

/// The picture inside a film scan's border: how far it is from each edge of the scan, in
/// pixels. A lab's scan is a white scanner margin, then the film's black rebate, then the
/// picture; the margins are everything outside the picture.
public struct ScanBorder: Codable, Sendable, Hashable {
    public var left: Int
    public var top: Int
    public var right: Int
    public var bottom: Int
    /// Sides the pixels couldn't settle, worked out from the frame's aspect ratio instead.
    public var inferred: [ScanSide]
    /// What a person should look at: an uncertain box, an aspect that doesn't fit.
    public var warnings: [String]

    public init(left: Int, top: Int, right: Int, bottom: Int, inferred: [ScanSide] = [], warnings: [String] = []) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
        self.inferred = inferred
        self.warnings = warnings
    }

    public subscript(side: ScanSide) -> Int {
        get {
            switch side {
            case .left: left
            case .top: top
            case .right: right
            case .bottom: bottom
            }
        }
        set {
            switch side {
            case .left: left = newValue
            case .top: top = newValue
            case .right: right = newValue
            case .bottom: bottom = newValue
            }
        }
    }

    /// The picture, in image coordinates (origin top left).
    public func pictureRect(width: Int, height: Int) -> CGRect {
        CGRect(x: left, y: top, width: width - left - right, height: height - top - bottom)
    }
}

/// What straightening a scan made.
public struct StraightenedScan: Sendable, Hashable {
    /// The file written.
    public var output: URL
    public var border: ScanBorder
    /// Degrees the picture was turned, counter-clockwise positive.
    public var degrees: Double
    /// How much the picture was enlarged so no corner was left empty.
    public var zoom: Double
    public var width: Int
    public var height: Int
}

public enum StraightenError: Error, LocalizedError, Sendable {
    /// ImageIO couldn't read the file.
    case unreadable(URL)
    case couldNotRender
    case couldNotEncode
    /// A file with the output's name is already there: nothing is ever written over.
    case nameTaken(URL)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let url): "Couldn't read \(url.lastPathComponent) as a picture."
        case .couldNotRender: "Couldn't draw the straightened picture."
        case .couldNotEncode: "Couldn't encode the straightened picture as a JPEG."
        case .nameTaken(let url): "\(url.path(percentEncoded: false)) is already there, and nothing is ever written over a file."
        }
    }
}

/// Straightens the picture inside a film scan while leaving its border exactly as scanned.
///
/// A lab scans the whole frame with its black rebate around it. The rebate's edges are
/// straight; a crooked horizon is inside them. So the picture inside is turned about its
/// centre, enlarged by just enough that no corner is left empty, and put back inside the
/// untouched border. The result is a new file beside the scan — never the scan itself.
public enum ScanStraightener {
    /// The picture's long side over its short side. A 36 × 24 mm negative is 1.5; a camera's
    /// gate is a little under, and the user's measured 1.494 across a roll.
    public static let defaultAspect = 1.494

    /// What the straightened copy of `19_10_2026_0145.jpg` is called: `19_10_2026_0145-straight.jpg`.
    public static func outputURL(for source: URL) -> URL {
        source.deletingLastPathComponent().appending(path: source.deletingPathExtension().lastPathComponent + "-straight.jpg")
    }

    /// Straightens the picture in `file` by `degrees` and writes the result to `output`, or
    /// beside the scan as `<name>-straight.jpg`. Never over a file that's there.
    ///
    /// `margins` fixes sides by hand where detection can't see the rebate (sun flare over
    /// it); the others are still detected.
    @concurrent
    public static func straighten(
        file: URL, degrees: Double, output: URL? = nil, aspect: Double = defaultAspect,
        margins: [ScanSide: Int] = [:], quality: Double = 0.99
    ) async throws -> StraightenedScan {
        guard let kind = MediaKind.of(file), kind != .video,
              let image = await Thumbnailer.fullSize(for: file, kind: kind)?.cgImage
        else { throw StraightenError.unreadable(file) }
        let border = detectBorder(in: image, aspect: aspect, fixed: margins)
        guard let (straightened, zoom) = straighten(image, inside: border, degrees: degrees) else {
            throw StraightenError.couldNotRender
        }
        let destination = output ?? outputURL(for: file)
        try write(straightened, to: destination, like: file, quality: quality)
        return StraightenedScan(
            output: destination, border: border, degrees: degrees, zoom: zoom,
            width: straightened.width, height: straightened.height
        )
    }

    /// Only finds the picture inside the border; nothing is written.
    @concurrent
    public static func detectBorder(
        of file: URL, aspect: Double = defaultAspect, margins: [ScanSide: Int] = [:]
    ) async throws -> (border: ScanBorder, width: Int, height: Int) {
        guard let kind = MediaKind.of(file), kind != .video,
              let image = await Thumbnailer.fullSize(for: file, kind: kind)?.cgImage
        else { throw StraightenError.unreadable(file) }
        return (detectBorder(in: image, aspect: aspect, fixed: margins), image.width, image.height)
    }

    // MARK: Finding the picture

    /// The picture inside the border.
    ///
    /// From each edge inward a line of pixels is the white margin, then the black rebate,
    /// then the picture. Two ideas of "black" are tried, since a rebate isn't always as black
    /// as the next, and a picture's night sky or dark road can be as black as the rebate: the
    /// combination of sides whose picture has the frame's aspect ratio wins. When none does,
    /// the side the two ideas disagree on most is worked out from the aspect instead.
    public static func detectBorder(in image: CGImage, aspect: Double = defaultAspect, fixed: [ScanSide: Int] = [:]) -> ScanBorder {
        let gray = Luminance(image)
        let candidates = gray.marginCandidates()
        return resolve(candidates, width: gray.width, height: gray.height, aspect: aspect, fixed: fixed)
    }

    /// Picks one margin a side so the picture has the frame's aspect ratio.
    static func resolve(
        _ candidates: [ScanSide: [Int]], width: Int, height: Int, aspect: Double, fixed: [ScanSide: Int] = [:]
    ) -> ScanBorder {
        let short = Double(min(width, height))
        let plausible = Int(short * 0.012)...Int(short * 0.11)
        let disagreement = max(8, Int(short / 220))
        var options: [ScanSide: [Int]] = [:]
        for side in ScanSide.allCases {
            if let value = fixed[side] {
                options[side] = [value]
                continue
            }
            let all = Array(Set(candidates[side] ?? [])).sorted()
            let inRange = all.filter { plausible.contains($0) }
            options[side] = inRange.isEmpty ? all : inRange
        }

        func aspectError(_ margins: [ScanSide: Int]) -> Double {
            let pictureWidth = width - margins[.left]! - margins[.right]!
            let pictureHeight = height - margins[.top]! - margins[.bottom]!
            guard pictureWidth > 0, pictureHeight > 0 else { return .infinity }
            let ratio = Double(max(pictureWidth, pictureHeight)) / Double(min(pictureWidth, pictureHeight))
            return abs(ratio - aspect) / aspect
        }

        var best: [ScanSide: Int]?
        var bestError = Double.infinity
        for left in options[.left]! {
            for top in options[.top]! {
                for right in options[.right]! {
                    for bottom in options[.bottom]! {
                        let margins: [ScanSide: Int] = [.left: left, .top: top, .right: right, .bottom: bottom]
                        let error = aspectError(margins)
                        if error < bestError { (best, bestError) = (margins, error) }
                    }
                }
            }
        }
        let disagreeing = ScanSide.allCases.filter { side in
            let values = options[side]!
            return values.count > 1 && values.max()! - values.min()! > disagreement
        }
        if let best, bestError <= 0.008 {
            return ScanBorder(left: best[.left]!, top: best[.top]!, right: best[.right]!, bottom: best[.bottom]!)
        }

        // Nothing fits: work one side out from the aspect — the side whose candidates
        // disagree most, or lie outside anything plausible — and warn when more than one did.
        func spread(_ side: ScanSide) -> Int {
            let values = candidates[side] ?? []
            let outside = values.contains { !plausible.contains($0) } ? 100_000 : 0
            return ((values.max() ?? 0) - (values.min() ?? 0)) + outside
        }
        let free = ScanSide.allCases.filter { fixed[$0] == nil }
        let wild = (free.isEmpty ? ScanSide.allCases : free).max { spread($0) < spread($1) }!
        var margins: [ScanSide: Int] = [:]
        for side in ScanSide.allCases where side != wild {
            margins[side] = options[side]!.min()!
        }
        let landscape = width > height
        let inferred: Double
        switch wild {
        case .left, .right:
            let pictureHeight = Double(height - margins[.top]! - margins[.bottom]!)
            let pictureWidth = landscape ? pictureHeight * aspect : pictureHeight / aspect
            inferred = Double(width) - Double(margins[wild == .left ? .right : .left]!) - pictureWidth
        case .top, .bottom:
            let pictureWidth = Double(width - margins[.left]! - margins[.right]!)
            let pictureHeight = landscape ? pictureWidth / aspect : pictureWidth * aspect
            inferred = Double(height) - Double(margins[wild == .top ? .bottom : .top]!) - pictureHeight
        }
        margins[wild] = Int(inferred.rounded())
        var warnings: [String] = []
        if !plausible.contains(margins[wild]!) || disagreeing.count > 1 {
            let seen = ScanSide.allCases.map { "\($0.rawValue) \(candidates[$0] ?? [])" }.joined(separator: ", ")
            warnings.append("The border is uncertain (candidates: \(seen)). Check the result, or give the margins by hand.")
        }
        return ScanBorder(
            left: margins[.left]!, top: margins[.top]!, right: margins[.right]!, bottom: margins[.bottom]!,
            inferred: [wild], warnings: warnings
        )
    }

    // MARK: Turning the picture

    /// The scan with the picture inside `border` turned by `degrees` (counter-clockwise
    /// positive), enlarged by `zoom` — the least that leaves no corner empty — and the
    /// border as it was. Nil when a context can't be made.
    public static func straighten(_ image: CGImage, inside border: ScanBorder, degrees: Double) -> (image: CGImage, zoom: Double)? {
        let width = image.width, height = image.height
        let picture = border.pictureRect(width: width, height: height)
        guard picture.width > 0, picture.height > 0, let crop = image.cropping(to: picture) else { return nil }
        let zoom = zoom(for: degrees, width: picture.width, height: picture.height)

        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Core Graphics' origin is the bottom left; the border's is the top left.
        let frame = CGRect(x: picture.minX, y: CGFloat(border.bottom), width: picture.width, height: picture.height)
        context.saveGState()
        context.clip(to: frame)
        context.translateBy(x: frame.midX, y: frame.midY)
        context.rotate(by: degrees * .pi / 180)
        context.scaleBy(x: zoom, y: zoom)
        context.translateBy(x: -frame.midX, y: -frame.midY)
        context.interpolationQuality = .high
        context.draw(crop, in: frame)
        context.restoreGState()
        return context.makeImage().map { ($0, zoom) }
    }

    /// How much a picture turned by `degrees` has to grow to still cover its own frame.
    public static func zoom(for degrees: Double, width: CGFloat, height: CGFloat) -> Double {
        let angle = abs(degrees) * .pi / 180
        let w = Double(width), h = Double(height)
        return max((w * cos(angle) + h * sin(angle)) / w, (h * cos(angle) + w * sin(angle)) / h)
    }

    // MARK: Writing

    /// Writes `image` as a JPEG at `url`, carrying over the scan's headers, written aside
    /// and read back the way an import is, and never over a file that's there.
    public static func write(_ image: CGImage, to url: URL, like source: URL, quality: Double = 0.99) throws {
        guard let data = jpeg(image, like: source, quality: quality) else { throw StraightenError.couldNotEncode }
        let incoming = try VerifiedCopier.Incoming(name: url.lastPathComponent, staging: url.deletingLastPathComponent())
        defer { incoming.discard() }
        try incoming.write(data)
        let outcome: CopyOutcome
        do {
            outcome = try incoming.place(at: url)
        } catch CopyError.conflict {
            throw StraightenError.nameTaken(url)
        }
        // The same picture turned the same way again is byte-identical, and so "already
        // present" to the copier; to the person it's still a name that's taken.
        guard outcome == .copied else { throw StraightenError.nameTaken(url) }
    }

    /// A JPEG of `image` with `source`'s EXIF, TIFF, IPTC and GPS headers, upright, and its
    /// colour profile embedded.
    ///
    /// ImageIO's quality runs from 0.99 (about libjpeg's 94) straight to 1 (its 100, three
    /// times the bytes), so 0.99 is the most a scan gets. And for the standard sRGB space
    /// ImageIO writes only the EXIF colour-space tag, no profile; Lightroom reads the tag, but
    /// the lab's scans carry the profile, so the copy does too (`embeddingProfile`).
    static func jpeg(_ image: CGImage, like source: URL, quality: Double) -> Data? {
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let reader = CGImageSourceCreateWithURL(source as CFURL, nil),
           let read = CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyGPSDictionary] {
                if var dictionary = read[key] as? [CFString: Any] {
                    dictionary[kCGImagePropertyTIFFOrientation] = nil
                    properties[key] = dictionary
                }
            }
        }
        properties[kCGImagePropertyOrientation] = 1
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        guard let profile = image.colorSpace?.copyICCData() as Data? else { return data as Data }
        return embeddingProfile(profile, in: data as Data)
    }

    /// `jpeg` with `profile` as its ICC segment (APP2, after the APP0/APP1 segments a file
    /// starts with), unless it has one already. A profile under 64 KB, as sRGB's is, fits
    /// in one chunk.
    static func embeddingProfile(_ profile: Data, in jpeg: Data) -> Data {
        let bytes = [UInt8](jpeg)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8, profile.count <= 65_519 - 16 else { return jpeg }
        let tag = Array("ICC_PROFILE\0".utf8)
        var index = 2
        while index + 4 <= bytes.count, bytes[index] == 0xFF, (0xE0...0xEF).contains(bytes[index + 1]) {
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            if bytes[index + 1] == 0xE2, index + 4 + tag.count <= bytes.count, Array(bytes[index + 4..<index + 4 + tag.count]) == tag {
                return jpeg
            }
            index += 2 + length
        }
        var segment: [UInt8] = [0xFF, 0xE2]
        let length = 2 + tag.count + 2 + profile.count
        segment += [UInt8(length >> 8), UInt8(length & 0xFF)]
        segment += tag + [1, 1] + [UInt8](profile)
        return Data(bytes[..<index] + segment + bytes[index...])
    }
}

/// A scan's pixels as 8-bit luminance, for finding its border.
struct Luminance {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init(_ image: CGImage) {
        let width = image.width, height = image.height
        self.width = width
        self.height = height
        var buffer = [UInt8](repeating: 0, count: width * height)
        buffer.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // A bitmap context's first row in memory is the image's top row.
        pixels = buffer
    }

    subscript(x: Int, y: Int) -> UInt8 { pixels[y * width + x] }

    /// How far the picture is from each edge, two ways: with the rebate taken as what's
    /// darker than 12, and as what's darker than 28.
    func marginCandidates() -> [ScanSide: [Int]] {
        var columnDark12 = [Int](repeating: 0, count: width), columnDark28 = columnDark12, columnWhite = columnDark12
        var rowDark12 = [Int](repeating: 0, count: height), rowDark28 = rowDark12, rowWhite = rowDark12
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<height {
                let row = y * width
                for x in 0..<width {
                    let value = buffer[row + x]
                    if value < 28 {
                        columnDark28[x] += 1
                        rowDark28[y] += 1
                        if value < 12 {
                            columnDark12[x] += 1
                            rowDark12[y] += 1
                        }
                    } else if value > 238 {
                        columnWhite[x] += 1
                        rowWhite[y] += 1
                    }
                }
            }
        }
        func flags(_ counts: [Int], of total: Int, atLeast fraction: Double) -> [Bool] {
            let needed = Int((Double(total) * fraction).rounded(.up))
            return counts.map { $0 >= needed }
        }
        let gap = max(4, min(width, height) / 275)
        let columnLimit = width / 4, rowLimit = height / 4
        let columnWhiteFlags = flags(columnWhite, of: height, atLeast: 0.9)
        let rowWhiteFlags = flags(rowWhite, of: width, atLeast: 0.9)
        var candidates: [ScanSide: [Int]] = [:]
        for (columnDark, rowDark) in [(columnDark12, rowDark12), (columnDark28, rowDark28)] {
            let columns = flags(columnDark, of: height, atLeast: 0.85)
            let rows = flags(rowDark, of: width, atLeast: 0.85)
            candidates[.left, default: []].append(Self.edge(dark: columns, white: columnWhiteFlags, limit: columnLimit, gap: gap))
            candidates[.right, default: []].append(Self.edge(dark: columns.reversed(), white: columnWhiteFlags.reversed(), limit: columnLimit, gap: gap))
            candidates[.top, default: []].append(Self.edge(dark: rows, white: rowWhiteFlags, limit: rowLimit, gap: gap))
            candidates[.bottom, default: []].append(Self.edge(dark: rows.reversed(), white: rowWhiteFlags.reversed(), limit: rowLimit, gap: gap))
        }
        return candidates
    }

    /// From an edge inward: the white scanner margin, then the black rebate, then the
    /// picture. Where there's a black run within `limit`, the picture starts after it —
    /// small gaps in the run are sprocket marks and the grey ramp into the margin. Where
    /// there's none, it starts after the white.
    static func edge(dark: [Bool], white: [Bool], limit: Int, gap: Int) -> Int {
        let limit = min(limit, dark.count)
        if let first = dark[..<limit].firstIndex(of: true) {
            var last = first
            var index = first
            while index < limit, index - last <= gap {
                if dark[index] { last = index }
                index += 1
            }
            return last + 1
        }
        var index = 0
        while index < limit, white[index] { index += 1 }
        return index
    }
}
