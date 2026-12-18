import XCTest
@testable import wooloo

final class ReviewUpdatesTests: XCTestCase {
    func testAThrottleWaitsForQuietBeforeRefreshing() {
        var throttle = ReviewThrottle()
        XCTAssertNil(throttle.deadline)
        throttle.note(10)
        XCTAssertFalse(throttle.isDue(10.2))
        XCTAssertTrue(throttle.isDue(10.3))
        throttle.note(10.2)
        XCTAssertFalse(throttle.isDue(10.4), "Another change moves the quiet deadline")
        XCTAssertEqual(throttle.deadline, 10.5)
    }

    func testAWriterThatNeverPausesStillRefreshesEveryTwoSeconds() {
        var throttle = ReviewThrottle()
        var refreshes: [TimeInterval] = []
        for tick in 0...62 {
            let now = Double(tick) / 10
            throttle.note(now)                 // a change every 100 ms
            if throttle.isDue(now) { refreshes.append(now); throttle.served() }
        }
        XCTAssertEqual(refreshes.count, 3)
        XCTAssertEqual(refreshes[0], 2, accuracy: 0.11)
    }

    func testAServedThrottleIsIdle() {
        var throttle = ReviewThrottle()
        throttle.note(1)
        throttle.served()
        XCTAssertFalse(throttle.isPending)
        XCTAssertFalse(throttle.isDue(100))
    }

    func testThePollIsImmediateThenEveryTwoSeconds() {
        var poll = ReviewPoll()
        XCTAssertEqual(poll.next(now: 5, visible: true, windowActive: true, inFlight: false), 5)
        poll.didPoll(at: 5, duration: 0.1, changed: true)
        XCTAssertEqual(poll.next(now: 5.1, visible: true, windowActive: true, inFlight: false), 7)
    }

    func testThePollSleepsWhileHiddenInactiveOrRunning() {
        var poll = ReviewPoll()
        poll.didPoll(at: 0, duration: 0, changed: true)
        XCTAssertNil(poll.next(now: 1, visible: false, windowActive: true, inFlight: false))
        XCTAssertNil(poll.next(now: 1, visible: true, windowActive: false, inFlight: false))
        XCTAssertNil(poll.next(now: 1, visible: true, windowActive: true, inFlight: true), "No overlap")
    }

    func testAMinuteWithoutChangesSlowsItToTenSecondsAndAChangeBringsItBack() {
        var poll = ReviewPoll()
        poll.didPoll(at: 0, duration: 0, changed: true)
        for second in stride(from: 2.0, through: 58, by: 2) { poll.didPoll(at: second, duration: 0, changed: false) }
        XCTAssertEqual(poll.next(now: 59, visible: true, windowActive: true, inFlight: false), 58 + 2)
        poll.didPoll(at: 60, duration: 0, changed: false)
        XCTAssertEqual(poll.next(now: 60, visible: true, windowActive: true, inFlight: false), 70)
        poll.didPoll(at: 70, duration: 0, changed: true)
        XCTAssertEqual(poll.next(now: 70, visible: true, windowActive: true, inFlight: false), 72)
    }

    func testAShownTabStartsOverAtTheFastRate() {
        var poll = ReviewPoll()
        poll.didPoll(at: 0, duration: 0, changed: true)
        poll.didPoll(at: 100, duration: 0, changed: false)
        XCTAssertEqual(poll.next(now: 100, visible: true, windowActive: true, inFlight: false), 110)
        poll.reset(at: 200)
        poll.didPoll(at: 200, duration: 0, changed: false)
        XCTAssertEqual(poll.next(now: 200, visible: true, windowActive: true, inFlight: false), 202)
    }

    func testASlowReadSlowsItsOwnPoll() {
        var poll = ReviewPoll()
        poll.didPoll(at: 10, duration: 2, changed: true)
        XCTAssertEqual(poll.next(now: 12, visible: true, windowActive: true, inFlight: false), 16, "3 × 2 s")
        poll.didPoll(at: 16, duration: 0.1, changed: true)
        XCTAssertEqual(poll.next(now: 16.1, visible: true, windowActive: true, inFlight: false), 18)
    }
}
