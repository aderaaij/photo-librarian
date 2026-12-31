import Foundation
import Testing
@testable import PhotoLibrarianCore

struct FinderKeysTests {
    private func action(
        _ key: FinderKeys.Key, grid: Bool = false, narrowed: Bool = false, pick: Bool = false, selectedText: Bool = false
    ) -> FinderKeys.Action {
        FinderKeys.action(
            for: key, in: FinderKeys.State(isInGrid: grid, isNarrowed: narrowed, hasPick: pick, hasSelectedText: selectedText)
        )
    }

    @Test func aSpaceIsALetterInTheFieldAndOpensAPhotoInTheGrid() {
        #expect(action(.space, pick: true) == .passOn)
        #expect(action(.space, grid: true, pick: true) == .view)
        #expect(action(.space, grid: true) == .swallow)
    }

    @Test func escapeClearsTheSearchBeforeItPutsThePanelAway() {
        for grid in [false, true] {
            #expect(action(.escape, grid: grid, narrowed: true, pick: true) == .clearSearch)
            #expect(action(.escape, grid: grid, pick: true) == .putAway)
        }
    }

    @Test func returnOpensOnlyWhatsPicked() {
        #expect(action(.enter, narrowed: true) == .enterGrid)
        #expect(action(.enter, narrowed: true, pick: true) == .view)
        #expect(action(.enter, grid: true, pick: true) == .view)
    }

    @Test func leftAndRightAreTheFieldsUntilTheGridHasTheKeys() {
        #expect(action(.left, pick: true) == .passOn)
        #expect(action(.right, pick: true) == .passOn)
        #expect(action(.up, pick: true) == .passOn)
        #expect(action(.down) == .enterGrid)
        #expect(action(.left, grid: true, pick: true) == .move(.left))
        #expect(action(.up, grid: true, pick: true) == .move(.up))
        #expect(action(.right, grid: true) == .enterGrid)
    }

    @Test func typingInTheGridGoesOnWithTheSearch() {
        for key in [FinderKeys.Key.text, .delete, .commandEdit] {
            #expect(action(key, grid: true, pick: true) == .type)
            #expect(action(key) == .passOn)
        }
    }

    /// Selected words are copied as words; otherwise it's the photo.
    @Test func copyIsTheSelectedTextsBeforeThePhotos() {
        #expect(action(.commandC, pick: true, selectedText: true) == .passOn)
        #expect(action(.commandC, pick: true) == .copyPhoto)
        #expect(action(.commandC, grid: true, pick: true, selectedText: true) == .copyPhoto)
        #expect(action(.commandC, grid: true) == .swallow)
    }

    /// Someone in another app presses ⌘Q for that app.
    @Test func quitDoesntReachTheMenus() {
        #expect(action(.commandOther) == .swallow)
        #expect(action(.commandOther, grid: true, pick: true) == .swallow)
        #expect(action(.commandW, narrowed: true) == .putAway)
    }

    @Test func aNumberChoosesWhereToLook() {
        for grid in [false, true] { #expect(action(.commandNumber(2), grid: grid, pick: grid) == .showSource(2)) }
    }
}

struct PanelPlacementTests {
    let visible = CGRect(x: 0, y: 80, width: 1920, height: 970)
    let size = CGSize(width: 460, height: 600)

    @Test func hangsUnderTheMiddleOfTheIcon() {
        let frame = PanelPlacement.frame(size: size, icon: CGRect(x: 1000, y: 1050, width: 40, height: 30), visible: visible)
        #expect(frame == CGRect(x: 790, y: 444, width: 460, height: 600))
    }

    @Test func staysOnTheScreen() {
        let right = PanelPlacement.frame(size: size, icon: CGRect(x: 1890, y: 1050, width: 30, height: 30), visible: visible)
        #expect(right.maxX == 1914)
        let left = PanelPlacement.frame(size: size, icon: CGRect(x: 10, y: 1050, width: 30, height: 30), visible: visible)
        #expect(left.minX == 6)
    }

    @Test func goesToTheRightWithNoIconToHangUnder() {
        #expect(PanelPlacement.frame(size: size, icon: nil, visible: visible).maxX == 1914)
    }

    @Test func fitsASmallScreen() {
        let small = CGRect(x: -800, y: 0, width: 400, height: 300)
        let frame = PanelPlacement.frame(size: size, icon: CGRect(x: -500, y: 300, width: 30, height: 30), visible: small)
        #expect(small.insetBy(dx: 5.9, dy: 5.9).contains(frame))
    }
}
