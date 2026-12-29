import XCTest
@testable import wooloo

/// What the Revoke sheet says and when it is offered (design.md, phase 5).
final class CrewRevokeWordsTests: XCTestCase {
    private func ends(hubs: [String], records: [String] = [], role: String? = "lead") -> CrewRevokeEnds {
        func terminal(_ address: String, _ state: String) -> CrewPlanTerminal {
            CrewPlanTerminal(address: address, state: state, labels: ["crew.project": "crew-1", "crew.remote": "1"])
        }
        return CrewRevokeEnds(terminals: hubs.map { terminal($0, "live") } + records.map { terminal($0, "finished") }, crew: "crew-1", hubRole: role,
                              core: "core-1", root: "/p", hosts: nil, manifest: nil)
    }

    func testItIsOfferedWheneverAMachineMayHaveAccess() throws {
        var asked = 0
        func offers(_ hosts: CrewHostsFile.Loaded, marked: Bool = false, noted: Bool = false, listed: Bool? = false) -> Bool {
            CrewRevokeWords.offers(hosts: hosts, marked: marked, noted: noted) { asked += 1; return listed }
        }
        let placed = try CrewHosts().placing(role: "dev", on: "box", root: "/srv/x")
        XCTAssertFalse(offers(.missing), "a crew of this Mac only")
        XCTAssertFalse(offers(.hosts(CrewHosts())))
        XCTAssertTrue(offers(.hosts(placed)))
        XCTAssertTrue(offers(.unreadable), "it may place a role")
        XCTAssertTrue(offers(.missing, marked: true), "the last role was taken off its machine")
        XCTAssertEqual(asked, 0, "core is not asked about any of them")
        XCTAssertTrue(offers(.missing, noted: true, listed: nil), "the list can't be read")
        XCTAssertTrue(offers(.missing, noted: true, listed: true), "an ended hub whose record is still there")
        XCTAssertFalse(offers(.missing, noted: true, listed: false), "the list says it, not the note")
        XCTAssertEqual(asked, 3)
    }

    func testItSaysWhatEnds() {
        XCTAssertEqual(CrewRevokeWords.ends(ends(hubs: ["t1"])), ["Ends lead’s terminal. What Claude is doing in it stops."])
        XCTAssertEqual(CrewRevokeWords.ends(ends(hubs: ["t1", "t4"], records: ["t2"])),
                       ["Ends 2 terminals of lead (t1, t4). What Claude is doing in them stops.",
                        "Removes the record of an ended terminal that a machine may still read (t2)."])
        XCTAssertEqual(CrewRevokeWords.ends(ends(hubs: [], records: ["t2", "t3"], role: nil)),
                       ["Removes the records of 2 ended terminals that a machine may still read (t2, t3)."])
        XCTAssertEqual(CrewRevokeWords.ends(ends(hubs: [])), [])
    }

    func testItSaysWhatTheCrewDoesAfterwards() {
        var revocation = CrewLauncher.Revocation(ends: ends(hubs: ["t1"]), says: [])
        XCTAssertEqual(CrewRevokeWords.after(revocation, startsAgain: true), ["wooloo could not tell what happens to the crew afterwards."])
        revocation.lead = "resume (session abc)"
        revocation.replaceIfIdle = [.init(role: "dev", machine: "box", address: "box/t2", session: "x"),
                                    .init(role: "qa", machine: "far", address: "far/t2", session: nil)]
        revocation.strays = ["old"]
        XCTAssertEqual(CrewRevokeWords.after(revocation, startsAgain: true), [
            "lead starts again in a new terminal and resumes its conversation.",
            "dev on box is replaced if it is idle then, and resumes its conversation. If it is busy it is left alone, with no access to the new terminal.",
            "qa on far is replaced if it is idle then, and starts a new conversation. If it is busy it is left alone, with no access to the new terminal.",
            "old has no role in the crew any more and can still reach lead’s terminal: this ends that.",
        ])
        XCTAssertEqual(CrewRevokeWords.after(revocation, startsAgain: false), [
            "The crew is not started again. Start Crew… does it, and gives access to the machines that still have a role.",
            "old has no role in the crew any more and can still reach lead’s terminal: this ends that.",
        ])
        revocation.lead = "create"
        XCTAssertEqual(CrewRevokeWords.after(revocation, startsAgain: true).first, "lead starts again in a new terminal, with a new conversation.")
    }

    /// A command is on a line of its own, to be copied; one in a sentence stays in it.
    func testACommandAloneOnItsLineIsOneToCopy() {
        XCTAssertEqual(CrewRevokeWords.parts("Nothing was ended.\n1. Find it:\n`hc ls`\n\nRun `hc rm` and `hc ls` then.\n`hc rm` or `hc ls`"),
                       [.text("Nothing was ended."), .text("1. Find it:"), .command("hc ls"), .text("Run `hc rm` and `hc ls` then."), .text("`hc rm` or `hc ls`")])
    }

    /// Task 5.5: taking a machine away is not a Revoke.
    func testItSaysThatRemovingAMachineOnlySuspends() {
        XCTAssertTrue(CrewRevokeWords.removing.contains("only suspends its access"))
        XCTAssertTrue(CrewRevokeWords.removing.contains("adding the machine again gives it back, with no new start"))
    }
}
