import XCTest
@testable import wooloo

/// The Revoke sheet's model: it can be confirmed before any machine answers, and only as it was shown (design.md, phase 5).
@MainActor
final class CrewRevokeModelTests: XCTestCase {
    private struct Asked { var confirmed: [String] = [], expected: [[CrewLauncher.Revocation.Role]?] = [], startsAgain: [Bool] = [] }
    private final class Box { var asked = Asked(); var gate: CheckedContinuation<Void, Never>?; var cancellation: ProcessCancellation? }

    private func ends(_ hubs: [String]) -> CrewRevokeEnds {
        CrewRevokeEnds(terminals: hubs.map { CrewPlanTerminal(address: $0, state: "live", labels: ["crew.project": "crew-1", "crew.remote": "1"]) },
                       crew: "crew-1", hubRole: "lead", core: "core-1", root: "/p", hosts: nil, manifest: nil)
    }

    private func reply(_ warnings: [String]) throws -> CrewReply {
        let object: [String: Any] = ["version": 1, "root": "/p", "crew": "crew-1", "supported": true, "exists": true, "revision": "one", "writer": "lead",
                                     "instances": [], "actions": [], "warnings": warnings, "roles": []]
        return try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func model() -> CrewRevokeModel {
        let model = CrewRevokeModel()
        model.announce = { _ in }
        return model
    }

    private func until(_ what: String, _ holds: () -> Bool) async {
        for _ in 0..<500 where !holds() { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(holds(), what)
    }

    func testItIsConfirmedBeforeTheMachinesAnswer() async throws {
        let model = model(), box = Box(), first = CrewLauncher.Revocation(ends: ends(["t1"]), says: ["said"]), done = try reply(["Revoked: t1 was ended."])
        let work = CrewRevokeModel.Work(look: { asks in
            if asks { await withCheckedContinuation { box.gate = $0 } }
            return first
        }, revoke: { confirmed, expected, startsAgain, _, _ in
            box.asked.confirmed.append(confirmed)
            box.asked.expected.append(expected)
            box.asked.startsAgain.append(startsAgain)
            return done
        })
        let looking = Task { await model.look(work) }
        await until("a machine is asked") { box.gate != nil }
        XCTAssertEqual(model.phase, .ready)
        XCTAssertFalse(model.isComplete)
        model.startsAgain = false
        await model.revoke(first.ends, work)
        XCTAssertEqual(box.asked.confirmed, [first.ends.confirmation])
        XCTAssertEqual(box.asked.expected.count, 1)
        XCTAssertNil(box.asked.expected[0], "nothing was shown of the machines")
        XCTAssertEqual(box.asked.startsAgain, [false])
        XCTAssertEqual(model.phase, .done(.init(lines: ["Revoked: t1 was ended."], failed: false)))
        // The machines' late answer changes nothing.
        box.gate?.resume()
        await looking.value
        XCTAssertEqual(model.phase, .done(.init(lines: ["Revoked: t1 was ended."], failed: false)))
        await model.revoke(first.ends, work)
        XCTAssertEqual(box.asked.confirmed.count, 1, "once")
    }

    func testOnlyWhatWasShownIsConfirmed() async throws {
        let model = model(), box = Box(), done = try reply([]), role = CrewLauncher.Revocation.Role(role: "dev", machine: "box", address: "box/t2", session: "x")
        var whole = CrewLauncher.Revocation(ends: ends(["t1", "t9"]), says: [])
        whole.replaceIfIdle = [role]
        whole.lead = "create"
        let first = CrewLauncher.Revocation(ends: ends(["t1"]), says: []), later = whole
        let work = CrewRevokeModel.Work(look: { $0 ? later : first }, revoke: { confirmed, expected, _, _, _ in
            box.asked.confirmed.append(confirmed)
            box.asked.expected.append(expected)
            return done
        })
        await model.look(work)
        XCTAssertTrue(model.isComplete)
        await model.revoke(first.ends, work)
        XCTAssertEqual(box.asked.confirmed, [], "the button said something else by then")
        await model.revoke(later.ends, work)
        XCTAssertEqual(box.asked.confirmed, [later.ends.confirmation])
        XCTAssertEqual(box.asked.expected, [[role]])
        XCTAssertEqual(model.phase, .done(.init(lines: ["Revoked."], failed: false)))
    }

    /// The sheet says then that it can't tell what happens afterwards, so the result can't say that something else was confirmed.
    func testWithoutAPlanNothingWasConfirmedOfWhatIsReplaced() async throws {
        let first = CrewLauncher.Revocation(ends: ends(["t1"]), says: []), done = try reply([])
        for fails in [true, false] {
            let model = model(), box = Box()
            let work = CrewRevokeModel.Work(look: { asks in
                if asks, fails { throw CoreProtocolError.closed }
                return first
            }, revoke: { _, expected, _, _, _ in
                box.asked.expected.append(expected)
                return done
            })
            await model.look(work)
            XCTAssertTrue(model.isComplete)
            await model.revoke(first.ends, work)
            XCTAssertEqual(box.asked.expected.count, 1)
            XCTAssertNil(box.asked.expected.first ?? [], fails ? "the plan failed" : "there was no plan")
        }
    }

    func testMachinesThatCannotBeAskedStopNothing() async {
        let model = model(), first = CrewLauncher.Revocation(ends: ends(["t1"]), says: [])
        await model.look(.init(look: { asks in
            if asks { throw CoreProtocolError.closed }
            return first
        }, revoke: { _, _, _, _, _ in throw CoreProtocolError.closed }))
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.revocation, first)
        XCTAssertTrue(model.isComplete)
        XCTAssertNil(model.problem)
    }

    func testAListThatCannotBeReadIsSaidAndCanBeTriedAgain() async {
        let model = model(), first = CrewLauncher.Revocation(ends: ends([]), says: [])
        await model.look(.init(look: { _ in throw CrewLauncher.Failure("no list") }, revoke: { _, _, _, _, _ in throw CoreProtocolError.closed }))
        XCTAssertEqual(model.problem, "no list")
        XCTAssertNil(model.revocation)
        let work = CrewRevokeModel.Work(look: { asks in
            XCTAssertFalse(asks, "with nothing to end no machine is asked")
            return first
        }, revoke: { _, _, _, _, _ in
            XCTFail("nothing gives access")
            throw CoreProtocolError.closed
        })
        await model.look(work)
        XCTAssertNil(model.problem)
        XCTAssertTrue(model.isComplete)
        await model.revoke(first.ends, work)
        XCTAssertEqual(model.phase, .ready)
    }

    func testStopCancelsAndSaysWhatIsLeft() async {
        let model = model(), box = Box(), first = CrewLauncher.Revocation(ends: ends(["t1"]), says: [])
        let work = CrewRevokeModel.Work(look: { _ in first }, revoke: { _, _, _, cancellation, progress in
            box.cancellation = cancellation
            progress("t1 was ended. Waiting for another Crew command to finish.")
            await withCheckedContinuation { box.gate = $0 }
            throw CancellationError()
        })
        await model.look(work)
        let running = Task { await model.revoke(first.ends, work) }
        await until("it says how far it is") { model.phase == .running("t1 was ended. Waiting for another Crew command to finish.", stopping: false) }
        await model.look(work)
        XCTAssertTrue(model.isRunning, "a look does not take its place")
        XCTAssertFalse(box.cancellation?.isCancelled == true)
        model.stop()
        XCTAssertEqual(model.phase, .running("t1 was ended. Waiting for another Crew command to finish.", stopping: true))
        XCTAssertEqual(box.cancellation?.isCancelled, true)
        box.gate?.resume()
        await running.value
        XCTAssertEqual(model.phase, .done(.init(lines: ["Stopped before anything was ended: the machines still have access."], failed: true)))
    }
}
