import XCTest
@testable import wooloo

/// What the picker keeps while the sheet is open.
@MainActor
final class CrewPlacementModelTests: XCTestCase {
    private final class Box { var saves: [(String, String?, CrewPlacementChange.Place?, CrewPlacementChange.Unanswered?)] = [] }
    private let place = CrewPlacementChange.Place(machine: "studio", root: "/srv/app")

    private func model(_ hosts: CrewHosts, _ box: Box, _ outcome: @escaping @MainActor () throws -> CrewPlacementChange.Outcome) async -> (CrewPlacementModel, CrewPlacementModel.Work) {
        let facts = CrewPlacementFacts(hosts: .hosts(hosts), machines: [.init(name: "studio", state: "connected")], writer: "lead", roles: ["lead", "dev", "qa"])
        let work = CrewPlacementModel.Work(load: { facts }, save: { box.saves.append(($0, $1, $2, $3)); return try outcome() })
        let model = CrewPlacementModel()
        model.announce = { _ in }
        await model.load(work)
        return (model, work)
    }

    func testAChoiceIsPendingUntilItIsSaved() async throws {
        let box = Box(), after = try CrewHosts().placing(role: "dev", on: "studio", root: "/srv/app")
        let (model, work) = await model(CrewHosts(), box) { .saved(after, warnings: ["Something to know"]) }
        XCTAssertEqual(model.pending, [])
        model.choose(.init(machine: "studio", folder: ""), for: "dev")
        XCTAssertEqual(model.pending, ["dev"])
        model.putBack("dev")
        XCTAssertEqual(model.pending, [])
        XCTAssertNil(model.choice(of: "dev").machine)
        model.choose(.init(machine: "studio", folder: "/srv/app"), for: "dev")
        model.choose(.init(machine: "studio", folder: "/srv/qa"), for: "qa")
        XCTAssertEqual(model.choice(of: "dev").folder, "/srv/app", "going to another role and back loses nothing")
        await model.load(work)
        XCTAssertEqual(model.pending, ["dev", "qa"], "reading again keeps them")
        model.putBack("qa")
        await model.save("dev", to: place, work)
        XCTAssertEqual(model.pending, [])
        XCTAssertEqual(model.choice(of: "dev"), .init(machine: "studio", folder: "/srv/app"))
        XCTAssertEqual(model.said["dev"], .init(lines: ["dev runs on studio the next time the crew starts.", "Something to know."], failed: false))
        XCTAssertNil(model.saving)
        XCTAssertNil(box.saves[0].1)
    }

    /// The buttons that stay below the page are there when there is something to press, and only then.
    func testTheButtonIsOfferedOnlyForAChangeThatCanBeSaved() async throws {
        let (model, _) = await model(CrewHosts(), Box()) { .saved(CrewHosts(), warnings: []) }
        XCTAssertFalse(CrewPlacementModel().change(of: "dev").isReady, "before the crew is read")
        XCTAssertFalse(model.change(of: "dev").isReady, "nothing is chosen")
        model.choose(.init(machine: "studio", folder: ""), for: "dev")
        XCTAssertFalse(model.change(of: "dev").isReady, "the folder is missing")
        model.choose(.init(machine: "studio", folder: "/srv/app"), for: "dev")
        XCTAssertTrue(model.change(of: "dev").isReady)
        model.choose(.init(machine: "studio", folder: "/srv/app"), for: "lead")
        XCTAssertFalse(model.change(of: "lead").isReady, "it stays on this Mac")
        model.putBack("dev")
        XCTAssertFalse(model.change(of: "dev").isReady)
    }

    func testACorrectedNameIsNoMove() async throws {
        let hosts = try CrewHosts().placing(role: "dev", on: "build-box", root: "/srv/app"), after = try CrewHosts().placing(role: "dev", on: "studio", root: "/srv/app")
        let (model, work) = await model(hosts, Box()) { .renamed(after) }
        model.choose(.init(machine: "studio", folder: "/srv/app"), for: "dev")
        await model.save("dev", to: place, work)
        XCTAssertEqual(model.said["dev"], .init(lines: ["The name was corrected. dev goes on as it was."], failed: false))
        XCTAssertEqual(model.pending, [])
        XCTAssertEqual(model.facts?.hosts, after)
    }

    /// Move Anyway accepts what was shown, and what is shown by then when it is something else.
    func testAMachineThatDoesNotAnswerAsksThePerson() async throws {
        let hosts = try CrewHosts().placing(role: "dev", on: "build-box", root: "/srv/app"), box = Box()
        let silent = CrewPlacementChange.Unanswered(role: "dev", machine: "build-box", now: "build-box", why: .silent, hub: "lead")
        let gone = CrewPlacementChange.Unanswered(role: "dev", machine: "build-box", now: "build-box", why: .notListed, hub: "lead")
        var outcomes: [CrewPlacementChange.Outcome] = [.unanswered(silent), .unanswered(gone), .saved(CrewHosts(), warnings: [])]
        let (model, work) = await model(hosts, box) { outcomes.removeFirst() }
        await model.save("dev", to: place, work)
        XCTAssertEqual(model.questions["dev"], .init(place: place, unanswered: silent))
        XCTAssertNil(model.said["dev"])
        await model.save("dev", to: place, accepted: silent, work)
        XCTAssertEqual(model.questions["dev"], .init(place: place, unanswered: gone))
        await model.save("dev", to: place, accepted: gone, work)
        XCTAssertNil(model.questions["dev"])
        XCTAssertEqual(box.saves.map(\.1), ["build-box", "build-box", "build-box"])
        XCTAssertEqual(box.saves.map(\.3), [nil, silent, gone])
    }

    func testAFailureKeepsTheChoice() async {
        let (model, work) = await model(CrewHosts(), Box()) { throw CrewSaveError.refused("dev has a terminal on this Mac (t2)") }
        model.choose(.init(machine: "studio", folder: "/srv/app"), for: "dev")
        await model.save("dev", to: place, work)
        XCTAssertEqual(model.said["dev"]?.failed, true)
        XCTAssertEqual(model.pending, ["dev"])
        model.choose(.init(machine: "studio", folder: "/srv/b"), for: "dev")
        XCTAssertNil(model.said["dev"], "what was said was of the earlier choice")
    }
}
