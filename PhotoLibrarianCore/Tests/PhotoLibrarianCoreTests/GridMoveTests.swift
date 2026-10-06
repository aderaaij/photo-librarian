import Foundation
import Testing
@testable import PhotoLibrarianCore

struct GridMoveTests {
    /// Two sections: a landscape row over a row with a portrait in the middle, then one row.
    let sections: [[GridMove.Row]] = [
        [
            GridMove.Row(range: 0..<3, widths: [300, 300, 300]),
            GridMove.Row(range: 3..<6, widths: [400, 100, 400]),
        ],
        [
            GridMove.Row(range: 0..<2, widths: [450, 450]),
        ],
    ]

    private func move(_ section: Int, _ index: Int, up: Bool) -> GridMove.Place? {
        GridMove.vertical(
            from: GridMove.Place(section: section, index: index), up: up,
            sectionCount: sections.count, spacing: 4
        ) { sections[$0] }
    }

    @Test func goesToThePictureWhoseMiddleIsNearest() {
        // The middle of the top row sits over the narrow portrait.
        #expect(move(0, 1, up: false) == GridMove.Place(section: 0, index: 4))
        // The right-hand landscape's middle, 708, is nearest the top row's last picture.
        #expect(move(0, 5, up: true) == GridMove.Place(section: 0, index: 2))
    }

    @Test func crossesIntoTheNextSectionAndBack() {
        #expect(move(0, 3, up: false) == GridMove.Place(section: 1, index: 0))
        #expect(move(1, 1, up: true) == GridMove.Place(section: 0, index: 5))
    }

    @Test func stopsAtTheTopAndTheBottom() {
        #expect(move(0, 2, up: true) == nil)
        #expect(move(1, 0, up: false) == nil)
    }

    @Test func skipsSectionsWithNothingInThem() {
        let rows: [[GridMove.Row]] = [GridMove.squares(count: 3, columns: 3), [], GridMove.squares(count: 2, columns: 3)]
        let below = GridMove.vertical(from: GridMove.Place(section: 0, index: 1), up: false, sectionCount: 3, spacing: 4) { rows[$0] }

        #expect(below == GridMove.Place(section: 2, index: 1))
    }

    @Test func goesDownFromAFullRowIntoAShorterLastOne() {
        let rows = GridMove.squares(count: 6, columns: 4)
        let below = GridMove.vertical(from: GridMove.Place(section: 0, index: 3), up: false, sectionCount: 1, spacing: 4) { _ in rows }

        #expect(rows.map(\.range) == [0..<4, 4..<6])
        #expect(below == GridMove.Place(section: 0, index: 5))
    }

    @Test func countsColumnsTheWayAnAdaptiveGridDoes() {
        // Four 150-point squares and three 4-point gaps make 612.
        #expect(GridMove.columns(width: 612, minimum: 150, spacing: 4) == 4)
        #expect(GridMove.columns(width: 611, minimum: 150, spacing: 4) == 3)
        #expect(GridMove.columns(width: 40, minimum: 150, spacing: 4) == 1)
    }
}
