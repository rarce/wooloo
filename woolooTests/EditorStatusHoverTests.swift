import XCTest
@testable import wooloo

/// The status bar's hover fill and pointing-hand cursor rules (#481, N4). Foundation only.
final class EditorStatusHoverTests: XCTestCase {
    func testTheFillIsOnlyForAnEnabledControlUnderThePointer() {
        XCTAssertEqual(EditorStatusHover.fillOpacity(hovering: false, pressed: false, enabled: true), 0)
        XCTAssertEqual(EditorStatusHover.fillOpacity(hovering: true, pressed: false, enabled: true), EditorStatusHover.hoverOpacity)
        XCTAssertEqual(EditorStatusHover.fillOpacity(hovering: true, pressed: true, enabled: true), EditorStatusHover.pressedOpacity)
        XCTAssertEqual(EditorStatusHover.fillOpacity(hovering: true, pressed: false, enabled: false), 0, "a disabled control has no fill")
        XCTAssertEqual(EditorStatusHover.fillOpacity(hovering: true, pressed: true, enabled: false), 0)
        XCTAssertEqual(EditorStatusHover.fillOpacity(hovering: false, pressed: true, enabled: true), 0, "a press that moved away has none")
    }

    func testADisabledControlIsDimmedButStillReadable() {
        XCTAssertLessThan(EditorStatusHover.disabledOpacity, 1)
        XCTAssertGreaterThan(EditorStatusHover.disabledOpacity, 0.2)
    }

    func testPressedIsStrongerThanHovered() {
        XCTAssertGreaterThan(EditorStatusHover.pressedOpacity, EditorStatusHover.hoverOpacity)
        XCTAssertGreaterThan(EditorStatusHover.hoverOpacity, 0)
    }

    func testTheCursorIsPushedOnEnteringAndPoppedOnLeaving() {
        var pointer = EditorStatusPointer()
        XCTAssertEqual(pointer.update(hovering: true, enabled: true), .push)
        XCTAssertNil(pointer.update(hovering: true, enabled: true), "never pushed twice")
        XCTAssertEqual(pointer.update(hovering: false, enabled: true), .pop)
        XCTAssertNil(pointer.update(hovering: false, enabled: true), "never popped twice")
    }

    func testADisabledControlNeverPushesAndOneDisabledUnderThePointerPops() {
        var pointer = EditorStatusPointer()
        XCTAssertNil(pointer.update(hovering: true, enabled: false))
        XCTAssertEqual(pointer.update(hovering: true, enabled: true), .push, "enabled under the pointer")
        XCTAssertEqual(pointer.update(hovering: true, enabled: false), .pop, "disabled under the pointer")
        XCTAssertNil(pointer.update(hovering: false, enabled: false))
    }

    func testAControlThatDisappearsUnderThePointerPopsOnce() {
        var pointer = EditorStatusPointer()
        XCTAssertEqual(pointer.update(hovering: true, enabled: true), .push)
        XCTAssertEqual(pointer.end(), .pop)
        XCTAssertNil(pointer.end(), "a second disappearance pops nothing")
        var fresh = EditorStatusPointer()
        XCTAssertNil(fresh.end(), "a control the pointer never entered pops nothing")
    }

    func testTheFillReachesPastTheFrameAndNeverAddsToIt() {
        XCTAssertGreaterThan(EditorStatusHover.horizontalReach, 0)
        XCTAssertGreaterThan(EditorStatusHover.verticalReach, 0)
    }
}
