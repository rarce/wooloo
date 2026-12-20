import XCTest
@testable import wooloo

final class EditorHostActionsTests: XCTestCase {
    /// A caller sets only the actions it checks; the others are inert, and "no review opens here" is nil, which
    /// the editor reads to hide its links to Review.
    func testEveryActionHasAnInertDefault() {
        let actions = EditorHostActions()
        actions.onSave()
        actions.onReload()
        actions.onKeepEdits()
        actions.onCompareDisk()
        actions.onOpenFile("a.txt")
        actions.onScroll(.zero, nil)
        XCTAssertNil(actions.onReplaceText(0, NSRange(location: 0, length: 0), ""))
        XCTAssertNil(actions.onReviewChange)
        XCTAssertNil(actions.onOpenInReview)
    }

    func testAnActionIsSetOnItsOwn() {
        var saved = 0
        var actions = EditorHostActions()
        actions.onSave = { saved += 1 }
        actions.onSave()
        actions.onReload()
        XCTAssertEqual(saved, 1)
    }
}

/// The order in which the status bar gives up room (mac-fixes-editor-chrome): the document status truncates first,
/// the counts and the viewed item shorten next, then the changed-on-disk notice, then the Keep Mine message, and the
/// compact trailing items are never cut, so they come before all of them.
final class EditorStatusPriorityTests: XCTestCase {
    func testTheTrailingItemsOutrankEveryLeadingItem() {
        let leading = [EditorStatusPriority.status, EditorStatusPriority.counts, EditorStatusPriority.changedOnDisk, EditorStatusPriority.keptEdits]
        XCTAssertTrue(leading.allSatisfy { $0 < EditorStatusPriority.trailing })
    }

    func testTheLeadingItemsGiveUpRoomInTheSpecsOrder() {
        XCTAssertLessThan(EditorStatusPriority.status, EditorStatusPriority.counts)
        XCTAssertLessThan(EditorStatusPriority.counts, EditorStatusPriority.changedOnDisk)
        XCTAssertLessThan(EditorStatusPriority.changedOnDisk, EditorStatusPriority.keptEdits)
    }
}
