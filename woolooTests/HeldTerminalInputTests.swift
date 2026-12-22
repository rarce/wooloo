import Foundation
import XCTest
@testable import wooloo

/// What becomes of the text that waits for a terminal (#559), without one.
final class HeldTerminalInputTests: XCTestCase {
    private typealias Held = HeldTerminalInput<String>

    /// Types a key as `CoreTerminalPresentation` does: held if the terminal can't take it or something waits already.
    private func type(_ key: String, at now: TimeInterval, into held: inout Held, ready: Bool, open: Bool = false, reached: inout [String]) {
        guard held.takesKey(at: now, ready: ready) else { return }
        if open && !held.isWaiting { held.wrote(at: now); reached.append(key) } else { held.hold(key, typed: true, at: now) }
    }

    private func send(_ held: inout Held, at now: TimeInterval, most: Int = .max, reached: inout [String]) {
        guard held.isWaiting, held.beginSending(at: now) else { return }
        for _ in 0..<most {
            guard let (id, item) = held.first else { break }
            reached.append(item)
            held.sent(id)
        }
        held.endSending()
    }

    func testTextGoesWithinTheLimitAndNotAfterIt() {
        for (age, expected) in [(4.9, ["y", "\r"]), (5, [])] {
            var held = Held(), reached: [String] = []
            type("y", at: 100, into: &held, ready: false, reached: &reached)
            type("\r", at: 100, into: &held, ready: false, reached: &reached)
            send(&held, at: 100 + age, reached: &reached)
            XCTAssertEqual(reached, expected)
            XCTAssertEqual(held.message(ready: true), expected.isEmpty ? .discarded(partSent: false) : nil)
        }
    }

    /// The person comes back to an old "y" and types a command before the screen is there: the command is whole.
    func testAKeyAfterAPauseBeginsAnotherRun() {
        var held = Held(), reached: [String] = []
        type("y", at: 0, into: &held, ready: false, reached: &reached)
        for (index, key) in ["r", "m", "\r"].enumerated() {
            type(key, at: 60 + Double(index) * 0.06, into: &held, ready: false, reached: &reached)
        }
        XCTAssertEqual(held.message(ready: false), .discarded(partSent: false))
        send(&held, at: 60.3, reached: &reached)
        XCTAssertEqual(reached, ["r", "m", "\r"])
    }

    /// The person types on while the text gets too old: the rest is refused, also when the screen is there, until they pause.
    func testTheRestOfARunIsRefusedUntilAPause() {
        var held = Held(), reached: [String] = []
        var now = 0.0
        while now < 7 {
            type("a", at: now, into: &held, ready: now >= 6, open: now >= 6, reached: &reached)
            if now >= 5.1 { XCTAssertEqual(held.message(ready: now >= 6), now >= 6 ? .pause(partSent: false) : .noScreen(partSent: false)) }
            now += 0.1
        }
        XCTAssertEqual(reached, [])
        held.tick(at: 7.5, ready: true, waitsForScreen: false, isLate: false)
        XCTAssertTrue(held.isRefusing)
        XCTAssertEqual(held.nextTick(ready: true, waitsForScreen: false) ?? 0, 7.9, accuracy: 0.11)
        held.tick(at: 8.1, ready: true, waitsForScreen: false, isLate: false)
        XCTAssertEqual(held.message(ready: true), .discarded(partSent: false))
        type("b", at: 8.2, into: &held, ready: true, open: true, reached: &reached)
        XCTAssertEqual(reached, ["b"])
    }

    /// The text got too old in front of the person, and no screen came: also a new run is refused until it does.
    func testALateScreenRefusesNewRunsToo() {
        var held = Held(), reached: [String] = []
        type("a", at: 0, into: &held, ready: false, reached: &reached)
        held.tick(at: 5, ready: false, waitsForScreen: true, isLate: true)
        type("b", at: 9, into: &held, ready: false, reached: &reached)
        XCTAssertFalse(held.isWaiting)
        XCTAssertEqual(held.message(ready: false), .noScreen(partSent: false))
        XCTAssertNil(held.nextTick(ready: false, waitsForScreen: true), "Nothing to wake for")
    }

    func testASendingThatWasCutSaysSo() {
        var held = Held(), reached: [String] = []
        for key in ["r", "m", " ", "x"] { type(key, at: 0, into: &held, ready: false, reached: &reached) }
        send(&held, at: 1, most: 2, reached: &reached)
        send(&held, at: 60, reached: &reached)
        XCTAssertEqual(reached, ["r", "m"])
        XCTAssertEqual(held.message(ready: true), .discarded(partSent: true))

        // So does one that was cut between two runs.
        held = Held(); reached = []
        type("a", at: 0, into: &held, ready: false, reached: &reached)
        type("b", at: 2, into: &held, ready: false, reached: &reached)
        send(&held, at: 3, most: 1, reached: &reached)
        send(&held, at: 60, reached: &reached)
        XCTAssertEqual(reached, ["a"])
        XCTAssertEqual(held.message(ready: true), .discarded(partSent: true))

        // The person comes back typing: they have to look at the line first.
        held = Held(); reached = []
        for key in ["r", "m", " ", "x"] { type(key, at: 0, into: &held, ready: false, reached: &reached) }
        send(&held, at: 1, most: 2, reached: &reached)
        type("\r", at: 60, into: &held, ready: true, reached: &reached)
        XCTAssertEqual(reached, ["r", "m"])
        XCTAssertEqual(held.message(ready: true), .pause(partSent: true))
    }

    /// The beginning went straight on, and then the terminal had to be attached again.
    func testAHeldRestOfARunThatWentStraightOnIsCutToo() {
        var held = Held(), reached: [String] = []
        type("a", at: 0, into: &held, ready: true, open: true, reached: &reached)
        type("b", at: 0.5, into: &held, ready: false, reached: &reached)
        held.tick(at: 5.5, ready: false, waitsForScreen: true, isLate: true)
        XCTAssertEqual(held.message(ready: false), .noScreen(partSent: true))
    }

    func testAnOldClickGoesAloneAndSilently() {
        var held = Held(), reached: [String] = []
        held.hold("click", typed: false, at: 0)
        type("a", at: 4, into: &held, ready: false, reached: &reached)
        send(&held, at: 6, reached: &reached)
        XCTAssertEqual(reached, ["a"])
        held.hold("click", typed: false, at: 10)
        send(&held, at: 16, reached: &reached)
        XCTAssertEqual(reached, ["a"])
        XCTAssertNil(held.message(ready: true))
    }

    func testTheNoticeOutlivesFastTypingAndEndsByItself() {
        var held = Held(), reached: [String] = []
        type("a", at: 0, into: &held, ready: false, reached: &reached)
        send(&held, at: 10, reached: &reached)
        var other = held
        for now in [10.1, 11, 11.9] {
            type("b", at: now, into: &held, ready: true, open: true, reached: &reached)
            XCTAssertNotNil(held.message(ready: true))
        }
        type("b", at: 12, into: &held, ready: true, open: true, reached: &reached)
        XCTAssertNil(held.message(ready: true))
        XCTAssertEqual(reached, ["b", "b", "b", "b"])
        other.tick(at: 17.9, ready: true, waitsForScreen: false, isLate: false)
        XCTAssertNotNil(other.message(ready: true))
        other.tick(at: 18, ready: true, waitsForScreen: false, isLate: false)
        XCTAssertNil(other.message(ready: true))
    }

    /// Lost while one of its keys was on its way: that key may have gone, and one that comes later is not taken for it.
    func testALossDuringASendingSaysThatAPartMayHaveGone() {
        var held = Held()
        held.hold("a", typed: true, at: 0)
        XCTAssertTrue(held.beginSending(at: 1))
        let id = held.first!.id
        held.lose(.events, at: 1, withSent: false)
        XCTAssertEqual(held.message(ready: true), .pause(partSent: true, reason: .events))
        held.hold("b", typed: true, at: 3)
        held.sent(id)
        XCTAssertEqual(held.first?.item, "b")
    }

    /// While what waits is being sent, a new key joins it, however old it has become: it neither drops it nor overtakes it.
    func testAKeyDuringASendingDropsNothing() {
        var held = Held()
        held.hold("a", typed: true, at: 0)
        held.hold("b", typed: true, at: 0)
        XCTAssertTrue(held.beginSending(at: 4.9))
        held.sent(held.first!.id)
        XCTAssertTrue(held.takesKey(at: 5.5, ready: true))
        XCTAssertEqual(held.first?.item, "b")
        XCTAssertNil(held.message(ready: true))
    }

    /// The person is back at the terminal: the click belongs to what they do now, not to the old text.
    func testAClickAfterTheOldTextIsKept() {
        var held = Held()
        held.hold("old", typed: true, at: 0)
        held.hold("click", typed: false, at: 4)
        XCTAssertTrue(held.takesKey(at: 5.5, ready: false))
        XCTAssertEqual(held.first?.item, "click")
    }

    func testTheConnectionEndsInTheMiddleOfARun() {
        var held = Held(), reached: [String] = []
        for (index, key) in ["r", "m", " "].enumerated() {
            type(key, at: Double(index) * 0.1, into: &held, ready: true, open: true, reached: &reached)
        }
        held.lose(.connection, at: 0.3, withSent: true, awaitsScreen: true)
        XCTAssertEqual(held.message(ready: false, connected: false), .noConnection(partSent: true))
        // A pause without a connection does not lift it.
        held.tick(at: 20, ready: false, waitsForScreen: false, isLate: false)
        held.refuse(.connection, at: 20)
        XCTAssertEqual(held.message(ready: false, connected: false), .noConnection(partSent: true))
        XCTAssertEqual(held.message(ready: false), .noScreen(partSent: true, reason: .connection))
        // The screen comes long after the last key, and the pause counts from there.
        held.tick(at: 30, ready: true, waitsForScreen: false, isLate: false)
        XCTAssertEqual(held.nextTick(ready: true, waitsForScreen: false), 31)
        type("x", at: 30.5, into: &held, ready: true, open: true, reached: &reached)
        XCTAssertEqual(held.message(ready: true), .pause(partSent: true, reason: .connection))
        held.tick(at: 31.5, ready: true, waitsForScreen: false, isLate: false)
        XCTAssertEqual(held.message(ready: true), .discarded(partSent: true, reason: .connection))
        XCTAssertNil(held.message(ready: true, connected: false))
        type("ls", at: 31.6, into: &held, ready: true, open: true, reached: &reached)
        XCTAssertEqual(reached, ["r", "m", " ", "ls"])
    }

    func testAnEndedConnectionSaysNothingToWhoTypedNothing() {
        var held = Held(), reached: [String] = []
        held.lose(.connection, at: 0, withSent: true, awaitsScreen: true)
        XCTAssertNil(held.message(ready: false, connected: false))
        type("a", at: 1, into: &held, ready: true, open: true, reached: &reached)
        held.lose(.connection, at: 2, withSent: true, awaitsScreen: true)
        XCTAssertNil(held.message(ready: false, connected: false), "The run was over")
        held.hold("click", typed: false, at: 3)
        held.lose(.connection, at: 3, withSent: true, awaitsScreen: true)
        XCTAssertFalse(held.isWaiting)
        XCTAssertNil(held.message(ready: false, connected: false))
        // The first key without a connection is said at once.
        held.refuse(.connection, at: 9)
        XCTAssertEqual(held.message(ready: false, connected: false), .noConnection(partSent: false))
    }

    /// Typed blind while the window showed no terminal: a key right after the screen is refused, and who types nothing sees nothing.
    func testKeysThatNobodySawMayHaveBegunTheRun() {
        for types in [true, false] {
            var held = Held(), reached: [String] = []
            held.mayMissKeys(at: 0)
            held.tick(at: 5, ready: true, waitsForScreen: false, isLate: false)
            XCTAssertNil(held.message(ready: true))
            if types {
                type("d", at: 5.5, into: &held, ready: true, open: true, reached: &reached)
                XCTAssertEqual(held.message(ready: true), .pause(partSent: false, reason: .connection))
            }
            let end = types ? 6.5 : 6
            held.tick(at: end, ready: true, waitsForScreen: false, isLate: false)
            XCTAssertEqual(held.message(ready: true), types ? .discarded(partSent: false, reason: .connection) : nil)
            type("ls", at: end, into: &held, ready: true, open: true, reached: &reached)
            XCTAssertEqual(reached, ["ls"])
        }
    }

    /// Lost events break what waits; keys that go straight on are not touched by them. A program that ends breaks both.
    func testLostEventsAndAProgramThatEnded() {
        for (reason, withSent) in [(HeldTerminalInputLoss.events, false), (.program, true)] {
            var held = Held(), reached: [String] = []
            type("a", at: 0, into: &held, ready: true, open: true, reached: &reached)
            held.lose(reason, at: 0.1, withSent: withSent)
            XCTAssertEqual(held.message(ready: true), withSent ? .pause(partSent: true, reason: reason) : nil)
            held = Held()
            type("b", at: 0, into: &held, ready: false, reached: &reached)
            held.lose(reason, at: 0.1, withSent: withSent)
            XCTAssertEqual(held.message(ready: true), .pause(partSent: false, reason: reason))
        }
    }

    /// Another program answers at the address: the rest of the run does not reach it, and nothing is said of a line that is gone.
    func testAnotherProgramGetsNothingOfTheRun() {
        var held = Held(), reached: [String] = []
        type("a", at: 0, into: &held, ready: true, open: true, reached: &reached)
        held.lose(.connection, at: 0.1, withSent: true, awaitsScreen: true)
        held.changedProgram(at: 2)
        type("b", at: 2, into: &held, ready: true, open: true, reached: &reached)
        XCTAssertEqual(reached, ["a"])
        XCTAssertEqual(held.message(ready: true), .pause(partSent: false, reason: .program))
        // The window's other connection is not back yet, and ends once more: that does not make it the same program again.
        held.refuse(.connection, at: 2.1)
        held.lose(.connection, at: 2.2, withSent: true, awaitsScreen: true)
        XCTAssertEqual(held.message(ready: true), .pause(partSent: false, reason: .program))
    }

    /// Whatever happens, what reaches the terminal is whole runs of keys, in order and once. Only a run that was cut may miss its end, and
    /// then the message says so.
    func testOnlyWholeRunsReachTheTerminal() {
        struct Generator: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        var whole = 0, cut = 0, lost = 0
        for seed in 0..<2_000 {
            var random = Generator(state: UInt64(seed))
            var held = Held(), reached: [String] = [], runs: [[String]] = []
            var now = 0.0, lastKey = -100.0, ready = Bool.random(using: &random), front = true, late = false, known = Set<Int>()
            var connected = true
            for step in 0..<Int.random(in: 5...80, using: &random) {
                // Mostly fast typing, at times a pause, rarely an absence.
                switch Int.random(in: 0..<20, using: &random) {
                case 0: now += Double.random(in: 4...12, using: &random)
                case 1, 2: now += Double.random(in: 0.9...2, using: &random)
                default: now += Double.random(in: 0...0.4, using: &random)
                }
                switch Int.random(in: 0..<20, using: &random) {
                case 0: ready = false; late = false
                case 1: ready = connected
                case 16:
                    connected.toggle()
                    ready = false
                    late = false
                    if !connected { held.lose(.connection, at: now, withSent: true, awaitsScreen: true); held.mayMissKeys(at: now) }
                case 17: held.lose(.program, at: now, withSent: true)
                case 18: held.lose(.events, at: now, withSent: false)
                case 2: front.toggle(); if front { ready = false; late = false }
                case 3: late = !ready
                case 4: held.tick(at: now, ready: ready, waitsForScreen: connected && front && !ready, isLate: late)
                case 5, 6: if ready && front { send(&held, at: now, most: Int.random(in: 1...6, using: &random), reached: &reached) }
                default:
                    let key = "\(step)"
                    if now - lastKey >= held.times.pause { runs.append([]) }
                    lastKey = now
                    runs[runs.count - 1].append(key)
                    // Without a connection the window may show no terminal, and then nobody sees the key.
                    if !connected {
                        if Bool.random(using: &random) { held.refuse(.connection, at: now) }
                    } else {
                        type(key, at: now, into: &held, ready: ready, open: ready && front, reached: &reached)
                    }
                }
                checkCuts(seed)
            }
            // What still waits goes now, if it may.
            connected = true
            ready = true
            send(&held, at: now, reached: &reached)
            checkCuts(seed)
            /// A run is cut once part of it has gone and another part is neither gone nor waiting. The message says it at that moment.
            func checkCuts(_ seed: Int) {
                var copy = held, there = Set(reached)
                while let (id, key) = copy.first { there.insert(key); copy.sent(id) }
                let arrived = Set(reached)
                for (index, run) in runs.enumerated() where !known.contains(index) {
                    guard run.contains(where: arrived.contains), !run.allSatisfy(there.contains) else { continue }
                    known.insert(index)
                    switch held.message(ready: ready, connected: connected) {
                    case .noConnection(true), .noScreen(true, _), .pause(true, _), .discarded(true, _): break
                    default: XCTFail("A cut run is said, seed \(seed)")
                    }
                }
            }
            XCTAssertEqual(reached.compactMap(Int.init), reached.compactMap(Int.init).sorted(), "In order, seed \(seed)")
            XCTAssertEqual(Set(reached).count, reached.count, "Once, seed \(seed)")
            let arrived = Set(reached)
            for run in runs {
                let part = run.filter(arrived.contains)
                if part.isEmpty { lost += 1; continue }
                if part == run { whole += 1; continue }
                XCTAssertEqual(part, Array(run.prefix(part.count)), "Never an end without its beginning, seed \(seed)")
                cut += 1
            }
            if (testRun?.totalFailureCount ?? 0) > 0 { return }
        }
        // The sequences reach every outcome.
        XCTAssertGreaterThan(whole, 100)
        XCTAssertGreaterThan(cut, 100)
        XCTAssertGreaterThan(lost, 100)
    }
}
