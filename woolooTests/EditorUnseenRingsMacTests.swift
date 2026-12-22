import XCTest
import AppKit
@testable import wooloo

/// The ring in the gutter is not a control and not a note mark (#481 N10).
@MainActor
final class EditorUnseenRingsMacTests: XCTestCase {
    func testARingTakesNoClick() {
        let view = EditorUnseenRingView(ring: EditorUnseenRing(line: 3, identity: "a"))
        XCTAssertNil(view.hitTest(NSPoint(x: 3, y: 3)), "the click falls to the margin as before")
        XCTAssertFalse(view is EditorNoteMarkView)
    }

    func testARingIsAnAccessibilityElementWithItsLine() {
        let view = EditorUnseenRingView(ring: EditorUnseenRing(line: 40, identity: "a"))
        XCTAssertTrue(view.isAccessibilityElement())
        XCTAssertEqual(view.accessibilityLabel(), "Changed on disk, not seen yet, line 40")
        view.update(EditorUnseenRing(line: 41, identity: "a"))
        XCTAssertEqual(view.accessibilityLabel(), "Changed on disk, not seen yet, line 41")
    }

    func testTheRingSitsClearOfGitsBarsAndTheNumbers() {
        XCTAssertGreaterThanOrEqual(EditorUnseenRingGeometry.leading, 7, "past the deletion wedge that reaches 6")
        XCTAssertLessThanOrEqual(EditorUnseenRingGeometry.leading + EditorUnseenRingGeometry.size, 20, "before the line numbers")
        XCTAssertEqual(EditorUnseenRingGeometry.size, 6)
        XCTAssertEqual(EditorUnseenRingGeometry.leading, 10)
    }

    func testTheMarginsClickHandlingDoesNotSeeARingAsANoteMark() {
        let gutter = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 100))
        let ring = EditorUnseenRingView(ring: EditorUnseenRing(line: 1, identity: "a"))
        ring.frame = NSRect(x: 10, y: 10, width: 6, height: 6)
        gutter.addSubview(ring)
        XCTAssertFalse(EditorNoteMarkView.isMark(at: NSPoint(x: 12, y: 12), in: gutter))
        XCTAssertTrue(gutter.hitTest(NSPoint(x: 12, y: 12)) === gutter, "the gutter takes the click, as with no ring")
    }
}
