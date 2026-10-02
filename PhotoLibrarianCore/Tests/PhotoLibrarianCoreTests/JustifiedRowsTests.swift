import Foundation
import Testing
@testable import PhotoLibrarianCore

struct JustifiedRowsTests {
    @Test func everyRowButTheLastFillsTheWidthExactly() {
        let aspects = [1.5, 0.667, 1.5, 1.5, 1.333, 0.75, 1.5, 1.5, 1.5, 0.667, 1.5, 1.778]
        let rows = JustifiedRows.rows(aspects: aspects, width: 1000, height: 180, spacing: 4)

        #expect(rows.first?.range.lowerBound == 0)
        #expect(rows.last?.range.upperBound == aspects.count)
        for (row, next) in zip(rows, rows.dropFirst()) {
            #expect(row.range.upperBound == next.range.lowerBound)
            let widths = row.range.map { aspects[$0] * row.height }
            #expect(abs(widths.reduce(0, +) + 4 * Double(row.range.count - 1) - 1000) < 0.001)
        }
    }

    @Test func endsARowWhereItsHeightIsClosestToTheOneAskedFor() {
        // Three 3:2 photos fill 1016 points at exactly 224 tall.
        let rows = JustifiedRows.rows(aspects: [1.5, 1.5, 1.5, 1.5], width: 1016, height: 224, spacing: 4)

        #expect(rows.map(\.range) == [0..<3, 3..<4])
        #expect(abs(rows[0].height - 224) < 0.001)
    }

    @Test func leavesTheLastRowAtTheHeightAskedFor() {
        let rows = JustifiedRows.rows(aspects: [1.5, 0.667], width: 1000, height: 150, spacing: 4)

        #expect(rows == [JustifiedRows.Row(range: 0..<2, height: 150)])
    }

    /// Lower than asked, rather than cut off at the edge.
    @Test func fitsAPanoramaTooWideForTheHeightIntoTheWidth() {
        let rows = JustifiedRows.rows(aspects: [8], width: 1000, height: 200, spacing: 4)

        #expect(rows == [JustifiedRows.Row(range: 0..<1, height: 125)])
    }

    @Test func takesAShapeItCantUseAsSquare() {
        let rows = JustifiedRows.rows(aspects: [0, .nan, -1], width: 300, height: 100, spacing: 0)

        #expect(rows == [JustifiedRows.Row(range: 0..<3, height: 100)])
    }

    @Test func laysOutNothingWithoutRoom() {
        #expect(JustifiedRows.rows(aspects: [1.5], width: 0, height: 150, spacing: 4).isEmpty)
        #expect(JustifiedRows.rows(aspects: [], width: 1000, height: 150, spacing: 4).isEmpty)
    }
}
