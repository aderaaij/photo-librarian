import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotoLibrarianCore

/// Straightening a film scan: the picture inside the border turns, the border doesn't.
struct StraightenTests {
    /// A lab's scan: a white scanner margin, the black rebate, and a mid-grey picture with a
    /// black vertical line down its middle and a black horizontal line across it. The
    /// margins differ a side, so a side mixed up with another shows.
    struct Scan {
        var picture = CGSize(width: 2988, height: 2000)
        var white: [ScanSide: Int] = [.left: 40, .top: 30, .right: 50, .bottom: 60]
        var black: [ScanSide: Int] = [.left: 100, .top: 90, .right: 110, .bottom: 120]
        /// The bottom part of the picture that's as black as the rebate, as a dusk road is.
        var blackBottom: CGFloat = 0
        /// Sun flare over the left rebate, so it isn't black there.
        var flareLeft = false
        var lines = true

        func margin(_ side: ScanSide) -> Int { white[side]! + black[side]! }
        var width: Int { Int(picture.width) + margin(.left) + margin(.right) }
        var height: Int { Int(picture.height) + margin(.top) + margin(.bottom) }

        func image() -> CGImage {
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )!
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(gray: 0.01, alpha: 1)
            // Core Graphics' origin is the bottom left.
            context.fill(CGRect(
                x: white[.left]!, y: white[.bottom]!,
                width: width - white[.left]! - white[.right]!, height: height - white[.top]! - white[.bottom]!
            ))
            let frame = CGRect(x: CGFloat(margin(.left)), y: CGFloat(margin(.bottom)), width: picture.width, height: picture.height)
            context.setFillColor(gray: 0.5, alpha: 1)
            context.fill(frame)
            if blackBottom > 0 {
                context.setFillColor(gray: 0.02, alpha: 1)
                context.fill(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height * blackBottom))
            }
            if flareLeft {
                context.setFillColor(red: 0.9, green: 0.5, blue: 0.2, alpha: 1)
                context.fill(CGRect(x: white[.left]!, y: white[.bottom]!, width: black[.left]!, height: height - white[.top]! - white[.bottom]!))
            }
            if lines {
                context.setFillColor(gray: 0, alpha: 1)
                context.fill(CGRect(x: frame.midX - 3, y: frame.minY, width: 6, height: frame.height))
                context.fill(CGRect(x: frame.minX, y: frame.midY - 3, width: frame.width, height: 6))
            }
            return context.makeImage()!
        }

        @discardableResult
        func write(to url: URL) throws -> URL {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            let properties: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.95,
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "SP-3000"],
            ]
            CGImageDestinationAddImage(destination, image(), properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            return url
        }
    }

    func within(_ border: ScanBorder, of scan: Scan, tolerance: Int = 3) -> Bool {
        ScanSide.allCases.allSatisfy { abs(border[$0] - scan.margin($0)) <= tolerance }
    }

    @Test func findsThePictureInsideTheRebate() {
        let scan = Scan()
        let border = ScanStraightener.detectBorder(in: scan.image())
        #expect(within(border, of: scan), "\(border)")
        #expect(border.inferred.isEmpty)
        #expect(border.warnings.isEmpty)
    }

    @Test func aPortraitScanIsFoundToo() {
        let scan = Scan(picture: CGSize(width: 2000, height: 2988))
        let border = ScanStraightener.detectBorder(in: scan.image())
        #expect(within(border, of: scan), "\(border)")
    }

    @Test func aPictureAsBlackAsTheRebateIsSettledByTheAspect() {
        let scan = Scan(blackBottom: 0.3, lines: false)
        let border = ScanStraightener.detectBorder(in: scan.image())
        #expect(within(border, of: scan), "\(border)")
        #expect(border.inferred == [.bottom])
    }

    @Test func aRebateUnderSunFlareIsSettledByTheAspect() {
        let scan = Scan(flareLeft: true)
        let border = ScanStraightener.detectBorder(in: scan.image())
        #expect(within(border, of: scan), "\(border)")
        #expect(border.inferred == [.left])
    }

    @Test func aSideGivenByHandIsKept() {
        let scan = Scan(flareLeft: true)
        let border = ScanStraightener.detectBorder(in: scan.image(), fixed: [.left: scan.margin(.left)])
        #expect(within(border, of: scan), "\(border)")
        #expect(border.inferred.isEmpty)
        #expect(border.warnings.isEmpty)
    }

    @Test func turnsThePictureCounterClockwiseAndLeavesTheBorderAlone() throws {
        let scan = Scan()
        let original = scan.image()
        let border = ScanStraightener.detectBorder(in: original)
        let (turned, zoom) = try #require(ScanStraightener.straighten(original, inside: border, degrees: 2))
        #expect(turned.width == original.width && turned.height == original.height)
        #expect(abs(zoom - ScanStraightener.zoom(for: 2, width: scan.picture.width, height: scan.picture.height)) < 1e-9)
        #expect(zoom > 1.03 && zoom < 1.06)

        let before = Luminance(original), after = Luminance(turned)
        // The white margin and the rebate are untouched, on every side.
        for (x, y) in [(5, 5), (scan.width - 5, 5), (5, scan.height - 5), (scan.width - 5, scan.height - 5)] {
            #expect(after[x, y] > 250, "white at \(x),\(y): \(after[x, y])")
        }
        let rebate = (x: scan.white[.left]! + 50, y: scan.height / 2)
        #expect(after[rebate.x, rebate.y] == before[rebate.x, rebate.y])
        #expect(after[rebate.x, rebate.y] < 10)
        // No corner of the picture was left empty: the zoom covers it.
        let picture = border.pictureRect(width: scan.width, height: scan.height)
        for (x, y) in [(Int(picture.minX) + 2, Int(picture.minY) + 2), (Int(picture.maxX) - 3, Int(picture.maxY) - 3)] {
            #expect(after[x, y] > 100 && after[x, y] < 160, "picture at \(x),\(y): \(after[x, y])")
        }
        // The vertical line's top went left and its bottom went right: counter-clockwise.
        func darkest(row y: Int) -> Int {
            (Int(picture.minX)..<Int(picture.maxX)).min { after[$0, y] < after[$1, y] }!
        }
        let top = darkest(row: Int(picture.minY) + 60), bottom = darkest(row: Int(picture.maxY) - 60)
        #expect(bottom - top > 20, "top \(top), bottom \(bottom)")
    }

    @Test func writesANewFileBesideTheScanAndNeverOverOne() async throws {
        let scratch = try Scratch()
        let scan = Scan()
        let file = try scan.write(to: scratch.path("film/2026/roll/19_10_2026_0145.jpg"))

        let result = try await ScanStraightener.straighten(file: file, degrees: 1.5)

        #expect(result.output == scratch.path("film/2026/roll/19_10_2026_0145-straight.jpg"))
        #expect(within(result.border, of: scan), "\(result.border)")
        #expect(result.width == scan.width && result.height == scan.height)
        let written = try #require(CGImageSourceCreateWithURL(result.output as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(written, 0, nil) as? [CFString: Any])
        let tiff = try #require(properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        #expect(tiff[kCGImagePropertyTIFFModel] as? String == "SP-3000")
        // The colour profile is embedded, as in the lab's scans, which ImageIO alone leaves out.
        let bytes = try [UInt8](Data(contentsOf: result.output))
        let app2 = [UInt8]("ICC_PROFILE".utf8)
        #expect(bytes.indices.contains { bytes[$0...].starts(with: app2) })
        #expect((properties[kCGImagePropertyProfileName] as? String)?.contains("sRGB") == true, "\(String(describing: properties[kCGImagePropertyProfileName]))")
        #expect(try Fixture.names(in: scratch.path("film/2026/roll")) == ["19_10_2026_0145.jpg", "19_10_2026_0145-straight.jpg"])

        // Again, the same way (an identical file) or another way (a different one): the
        // name is taken, and what's there is left alone.
        for degrees in [1.5, 2.0] {
            await #expect(throws: StraightenError.self) {
                try await ScanStraightener.straighten(file: file, degrees: degrees)
            }
        }
        #expect(try Fixture.names(in: scratch.path("film/2026/roll")) == ["19_10_2026_0145.jpg", "19_10_2026_0145-straight.jpg"])
        let again = try #require(CGImageSourceCreateWithURL(result.output as CFURL, nil))
        #expect(CGImageSourceCopyPropertiesAtIndex(again, 0, nil) as? [CFString: Any] != nil)
    }
}
