import XCTest
@testable import wooloo

/// The machine picker of a role (`CrewPlacementFacts`): what it offers and what it says before anything is saved.
final class CrewPlacementFormTests: XCTestCase {
    private let box = CrewMachines.Machine(name: "build-box", state: "connected", version: "0.1.23", id: "box-1")

    private func facts(_ hosts: CrewHosts? = nil, machines: [CrewMachines.Machine]? = nil, worktree: Set<String> = []) -> CrewPlacementFacts {
        CrewPlacementFacts(hosts: hosts.map { .hosts($0) } ?? .missing, machines: machines ?? [box], writer: "lead", roles: ["lead", "dev", "qa"], worktreeRoles: worktree)
    }

    private func placed(session: String? = "main") throws -> CrewHosts {
        let hosts = try CrewHosts().placing(role: "dev", on: "build-box", root: "/srv/app")
        guard let session else { return hosts }
        return try hosts.launched(XCTUnwrap(hosts.placement(on: "build-box")), on: "build-box", by: session, core: "box-1")
    }

    func testAPersonWithoutMachinesSeesNoPicker() throws {
        func offered(_ hosts: CrewHostsFile.Loaded, _ machines: [CrewMachines.Machine]?) -> Bool {
            CrewPlacementFacts(hosts: hosts, machines: machines, writer: "lead", roles: ["lead"]).isOffered
        }
        XCTAssertFalse(offered(.missing, []))
        XCTAssertFalse(offered(.missing, nil), "a core that lists no machines, or didn't answer")
        XCTAssertFalse(offered(.hosts(CrewHosts()), []))
        XCTAssertTrue(offered(.missing, [box]))
        XCTAssertTrue(offered(.hosts(try placed()), nil), "a role can always be taken off")
        XCTAssertTrue(offered(.unreadable, []))
        XCTAssertEqual(CrewPlacementFacts(hosts: .unreadable, machines: [], writer: "lead", roles: []).problem, CrewRosterStar.unreadableHosts)
    }

    func testTheMachinesThatCannotTakeTheRoleSayWhy() throws {
        let machines = [CrewMachines.Machine(name: "old", state: "connected", version: "0.1.20"), .init(name: "off", state: "unreachable"), box,
                        .init(name: "free", state: "connected")]
        let facts = facts(try placed(), machines: machines)
        XCTAssertEqual(facts.options(for: "qa").map(\.title),
                       ["This Mac", "build-box (runs dev)", "free", "off (not connected)", "old (herdr-core 0.1.20, needs 0.1.23)"])
        XCTAssertEqual(facts.options(for: "dev").map(\.title),
                       ["This Mac", "build-box", "free", "off (not connected)", "old (herdr-core 0.1.20, needs 0.1.23)"])
        XCTAssertEqual(facts.change(of: "qa", to: "build-box", folder: "/srv/app"), .incomplete("qa can’t be placed on build-box: runs dev."))
        XCTAssertEqual(self.facts(try placed(), machines: []).options(for: "dev").map(\.title), ["This Mac", "build-box"], "core has it no more")
    }

    func testTheHubAndARoleWithAWorktreeStayHere() throws {
        XCTAssertEqual(facts().staysHere("lead"), "lead runs on this Mac: the roles on other machines send their messages to it.")
        XCTAssertTrue(facts(worktree: ["qa"]).staysHere("qa")?.hasPrefix("qa uses a worktree of its own") == true)
        XCTAssertNil(facts().staysHere("dev"))
        XCTAssertNil(facts(try placed(), worktree: ["dev"]).staysHere("dev"), "it can be taken off")
    }

    func testWhatTheButtonDoes() throws {
        let none = facts(), there = facts(try placed())
        XCTAssertEqual(none.change(of: "dev", to: nil, folder: ""), .none)
        XCTAssertEqual(none.change(of: "dev", to: "build-box", folder: ""), .incomplete("Type the folder of this project on build-box."))
        for (folder, said) in [("srv/app", "whole path"), ("~/app", "whole path"), ("/srv/../app", ".."), ("/srv/it's", "'"), ("/a\u{7}", "character")] {
            guard case .incomplete(let why) = none.change(of: "dev", to: "build-box", folder: folder) else { return XCTFail(folder) }
            XCTAssertTrue(why.contains(said), why)
        }
        XCTAssertEqual(none.change(of: "dev", to: "build-box", folder: " /srv//app/ "),
                       .ready(title: "Place on build-box", place: .init(machine: "build-box", root: "/srv/app")))
        XCTAssertEqual(there.change(of: "dev", to: "build-box", folder: "/srv/app"), .none)
        XCTAssertEqual(there.change(of: "dev", to: "build-box", folder: "/srv/two"),
                       .ready(title: "Change Folder", place: .init(machine: "build-box", root: "/srv/two")))
        XCTAssertEqual(there.change(of: "dev", to: nil, folder: ""), .ready(title: "Run on This Mac", place: nil))
        let more = facts(try placed(), machines: [box, .init(name: "studio", state: "connected")])
        XCTAssertEqual(more.change(of: "dev", to: "studio", folder: "/srv/app"),
                       .ready(title: "Move to studio", place: .init(machine: "studio", root: "/srv/app")))
        let another = facts(try placed(), machines: [.init(name: "build-box", state: "connected", id: "box-2")])
        XCTAssertEqual(another.change(of: "dev", to: "build-box", folder: "/srv/app"),
                       .ready(title: "Place Again on build-box", place: .init(machine: "build-box", root: "/srv/app")))
    }

    func testWhatIsSaidBeforeTheButton() throws {
        let place = CrewPlacementChange.Place(machine: "build-box", root: "/srv/app")
        let first = facts().notes(of: "dev", to: place)
        XCTAssertTrue(first[0].contains("new conversation"))
        XCTAssertTrue(first.contains { $0.hasSuffix(CrewHostsConsent.text(machine: "build-box", hub: "lead")) })
        XCTAssertTrue(first.contains(CrewRevokeWords.removing))
        XCTAssertFalse(first.contains { $0.contains("keeps its access") })
        let back = facts(try placed()).notes(of: "dev", to: nil)
        XCTAssertEqual(back.count, 2)
        XCTAssertEqual(back[1], "build-box keeps its access to lead until you press Revoke.")
        XCTAssertEqual(facts(try placed(session: nil)).notes(of: "dev", to: nil).count, 1, "it never started there")
    }

    /// The writer can be placed only when another role is the hub. It is said before the button, and nothing changes the writer.
    func testPlacingTheBoardsWriterSaysThatNobodyWillWriteIt() throws {
        let facts = CrewPlacementFacts(hosts: .hosts(CrewHosts(hub: "lead")), machines: [box], writer: "dev", roles: ["lead", "dev", "qa"])
        XCTAssertNil(facts.staysHere("dev"))
        XCTAssertNotNil(facts.staysHere("lead"))
        let place = CrewPlacementChange.Place(machine: "build-box", root: "/srv/app")
        XCTAssertTrue(facts.notes(of: "dev", to: place)[0].hasPrefix("dev is the board’s writer. On build-box it can’t write the board"))
        XCTAssertFalse(facts.notes(of: "qa", to: place).contains { $0.contains("writer") })
        XCTAssertFalse(facts.notes(of: "dev", to: nil).contains { $0.contains("writer") })
    }

    /// A machine is the id of its core. Under its new name it is the same place, and to choose it only corrects the name.
    func testARenamedMachineIsTheSamePlace() throws {
        let renamed = CrewMachines.Machine(name: "old-box", state: "connected", version: "0.1.23", id: "box-1"), other = CrewMachines.Machine(name: "build-box", state: "connected", id: "box-2")
        func facts(_ machines: [CrewMachines.Machine], session: String? = "main") throws -> CrewPlacementFacts {
            CrewPlacementFacts(hosts: .hosts(try placed()), machines: machines, writer: "lead", roles: ["lead", "dev", "qa"], session: session)
        }
        let alone = try facts([renamed]), both = try facts([renamed, other])
        XCTAssertEqual(alone.options(for: "dev").map(\.title), ["This Mac", "old-box", "build-box (now called old-box)"])
        XCTAssertTrue(alone.options(for: "dev").allSatisfy { $0.why == nil })
        XCTAssertEqual(alone.options(for: "qa").map(\.title), ["This Mac", "old-box (runs dev)"], "one role on a machine, whatever its name")
        let correct = CrewPlacementChange.Place(machine: "old-box", root: "/srv/app")
        for facts in [alone, both] {
            XCTAssertEqual(facts.renamedNote(of: "dev"), "build-box is now called old-box. Choose old-box, with the same folder, and dev goes on as it is.")
            XCTAssertEqual(facts.change(of: "dev", to: "old-box", folder: "/srv/app"), .ready(title: "Use the New Name", place: correct))
            XCTAssertEqual(facts.notes(of: "dev", to: correct), ["Only the name is corrected. dev goes on as it is, with its conversation."])
            XCTAssertEqual(facts.change(of: "dev", to: "old-box", folder: "/srv/two"), .ready(title: "Change Folder", place: .init(machine: "old-box", root: "/srv/two")))
            XCTAssertTrue(facts.notes(of: "dev", to: nil).contains("old-box keeps its access to lead until you press Revoke."))
        }
        XCTAssertEqual(both.change(of: "dev", to: "build-box", folder: "/srv/app"),
                       .ready(title: "Place Again on build-box", place: .init(machine: "build-box", root: "/srv/app")), "the name is another machine's")
        // Only the session that launched it can correct the name: for another one it is a change like any other.
        let elsewhere = try facts([renamed], session: "other")
        XCTAssertEqual(elsewhere.change(of: "dev", to: "old-box", folder: "/srv/app"), .ready(title: "Change Folder", place: correct))
        XCTAssertGreaterThan(elsewhere.notes(of: "dev", to: correct).count, 1)
        XCTAssertNil(try facts([box]).renamedNote(of: "dev"))
    }

    func testAFailureIsSaidInWords() {
        XCTAssertEqual(CrewPlacementFacts.words(CrewHosts.Failure.machineTaken(machine: "build-box", role: "qa")),
                       "build-box already runs qa, and a machine has one role. Nothing was changed.")
        XCTAssertEqual(CrewPlacementFacts.words(CrewSaveError.refused("dev has a terminal here.")), CrewSaveError.refused("dev has a terminal here.").localizedDescription)
    }
}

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
