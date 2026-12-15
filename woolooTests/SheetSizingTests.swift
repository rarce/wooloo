import XCTest
@testable import wooloo

final class SheetSizingTests: XCTestCase {
    func testASheetOpensAtTheSizeWanted() {
        XCTAssertEqual(SheetSizing.openingSize(current: CGSize(width: 700, height: 480), wanted: CGSize(width: 860, height: 600),
                                               available: CGSize(width: 1600, height: 900)),
                       CGSize(width: 860, height: 600))
        XCTAssertEqual(SheetSizing.openingSize(current: CGSize(width: 700, height: 480), wanted: CGSize(width: 860, height: 600),
                                               available: nil),
                       CGSize(width: 860, height: 600), "No screen to fit to")
    }

    func testItNeverShrinksWhatTheSheetAlreadyHas() {
        XCTAssertEqual(SheetSizing.openingSize(current: CGSize(width: 1000, height: 700), wanted: CGSize(width: 860, height: 600),
                                               available: CGSize(width: 1600, height: 900)),
                       CGSize(width: 1000, height: 700))
        // Width grows, height already larger.
        XCTAssertEqual(SheetSizing.openingSize(current: CGSize(width: 700, height: 650), wanted: CGSize(width: 860, height: 600),
                                               available: nil),
                       CGSize(width: 860, height: 650))
    }

    func testItFitsWhatTheScreenLeaves() {
        XCTAssertEqual(SheetSizing.openingSize(current: CGSize(width: 700, height: 480), wanted: CGSize(width: 860, height: 600),
                                               available: CGSize(width: 800, height: 520)),
                       CGSize(width: 800, height: 520))
        // Less room than the sheet has: it keeps its own size.
        XCTAssertEqual(SheetSizing.openingSize(current: CGSize(width: 700, height: 480), wanted: CGSize(width: 860, height: 600),
                                               available: CGSize(width: 600, height: 400)),
                       CGSize(width: 700, height: 480))
    }
}
