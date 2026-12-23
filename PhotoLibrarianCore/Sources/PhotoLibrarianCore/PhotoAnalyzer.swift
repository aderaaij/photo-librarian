import CoreGraphics
import Foundation
import Vision

/// Looks at a photo with Vision, on this Mac: what's in it, the text in it, how it looks next
/// to other photos, and whether it's a picture taken to keep something.
public enum PhotoAnalyzer {
    /// Bump when an analysis would come out differently — another request, revision or
    /// threshold. The next pass then looks at every photo again (`AnalysisPass`).
    public static let version = 1

    /// Past this it's a page of a book, and every word of it is searched on every keystroke.
    static let longestText = 2000

    public struct Result: Sendable {
        public var analysis: PhotoAnalysis
        public var print: FeaturePrint
    }

    /// The revisions are named rather than left to the system: a macOS update with a new
    /// default would otherwise mix prints that can't be compared.
    @concurrent
    public static func analyse(_ thumbnail: Thumbnail, fingerprint: String) async throws -> Result {
        var text = RecognizeTextRequest(.revision3)
        text.recognitionLevel = .accurate
        text.automaticallyDetectsLanguage = true
        let (labels, lines, print, aesthetics) = try await ImageRequestHandler(thumbnail.cgImage).perform(
            ClassifyImageRequest(.revision2), text, GenerateImageFeaturePrintRequest(.revision2),
            CalculateImageAestheticsScoresRequest(.revision1)
        )
        return Result(
            analysis: PhotoAnalysis(
                fingerprint: fingerprint,
                subjects: subjects(labels),
                text: self.text(lines),
                isUtility: aesthetics.isUtility,
                score: Double(aesthetics.overallScore)
            ),
            print: FeaturePrint(fingerprint: fingerprint, vector: try vector(print))
        )
    }

    /// Vision scores a photo against all of its thirteen hundred labels. Kept are the ones
    /// right nine times in ten, by each label's own curve: a plain confidence means something
    /// else for every label.
    static func subjects(_ labels: [ClassificationObservation]) -> [String] {
        labels
            .filter { $0.hasMinimumRecall(0.01, forPrecision: 0.9) }
            .sorted { $0.confidence > $1.confidence }
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }

    static func text(_ lines: [RecognizedTextObservation]) -> String {
        let read = lines.compactMap { $0.topCandidates(1).first }
            // Leaves and brickwork read as letters, but not surely.
            .filter { $0.confidence >= 0.5 }
            .map { $0.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return String(read.joined(separator: "\n").prefix(longestText))
    }

    enum AnalysisError: Error, LocalizedError {
        case unknownPrint

        var errorDescription: String? { "Vision described the photo in a form this version doesn't know." }
    }

    static func vector(_ print: FeaturePrintObservation) throws -> [Float] {
        guard print.elementType == .float, print.data.count == print.elementCount * MemoryLayout<Float>.size,
              print.elementCount > 0
        else { throw AnalysisError.unknownPrint }
        return print.data.withUnsafeBytes { bytes in
            (0..<print.elementCount).map { bytes.loadUnaligned(fromByteOffset: $0 * MemoryLayout<Float>.size, as: Float.self) }
        }
    }
}
