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

    private let minimum = CGSize(width: 700, height: 480)
    private let wanted = CGSize(width: 860, height: 600)

    private func plan(current: CGSize, opened: Bool = false, personResized: Bool = false, ready: Bool = true,
                      wanted: CGSize? = CGSize(width: 860, height: 600), minimum: CGSize? = nil) -> SheetSizing.Plan {
        SheetSizing.plan(current: current, minimum: minimum ?? self.minimum, wanted: wanted, opened: opened,
                         personResized: personResized, ready: ready, available: { CGSize(width: 1600, height: 900) })
    }

    func testAReadySheetOpensAtTheSizeWantedOnce() {
        XCTAssertEqual(plan(current: CGSize(width: 600, height: 400)), .init(size: wanted, opens: true, retry: false))
        // Once opened, only the minimum.
        XCTAssertEqual(plan(current: CGSize(width: 900, height: 700), opened: true),
                       .init(size: CGSize(width: 900, height: 700), opens: false, retry: false))
    }

    func testASheetNotReadyIsLookedAtAgainAndKeepsItsMinimum() {
        XCTAssertEqual(plan(current: CGSize(width: 600, height: 400), ready: false),
                       .init(size: minimum, opens: false, retry: true))
    }

    func testThePersonsSizeIsNotOverriddenButTheMinimumStillHolds() {
        // They made it small and the text got larger: the sheet grows to the new minimum, no further.
        let larger = CGSize(width: 800, height: 560)
        XCTAssertEqual(plan(current: CGSize(width: 720, height: 500), opened: true, personResized: true, minimum: larger),
                       .init(size: larger, opens: false, retry: false))
        // Before it opened, the person's drag spends the opening too: no opening size, no retry.
        XCTAssertEqual(plan(current: CGSize(width: 720, height: 500), personResized: true),
                       .init(size: CGSize(width: 720, height: 500), opens: false, retry: false))
        // A sheet with no opening size (Settings, Compare) only has its minimum.
        XCTAssertEqual(plan(current: CGSize(width: 600, height: 400), wanted: nil),
                       .init(size: minimum, opens: false, retry: false))
        XCTAssertEqual(plan(current: CGSize(width: 900, height: 700), personResized: true, wanted: nil, minimum: CGSize(width: 1000, height: 720)),
                       .init(size: CGSize(width: 1000, height: 720), opens: false, retry: false))
    }
}
