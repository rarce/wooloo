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
