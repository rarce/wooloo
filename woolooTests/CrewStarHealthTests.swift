import XCTest
@testable import wooloo

/// The star of a crew with roles on machines (`openspec/changes/crew-remote-hosts/design.md`, "Phase 4", H2, H3, H5).
final class CrewStarHealthTests: XCTestCase {
    private typealias Star = CrewStarHealth
    private let hub = CrewStarHealth.Identity(address: "t1", core: "aaaa")

    // MARK: The link of a role to its hub

    func testARoleReachesOnlyTheHubTheCrewUses() {
        XCTAssertEqual(Star.link(claimed: hub, status: .live(core: "aaaa"), chosen: hub), .reaches)
        XCTAssertEqual(Star.link(claimed: .init(address: "t1"), status: .live(core: "aaaa"), chosen: hub), .reaches, "a role of 2a names no nonce")
    }

    func testARoleCannotReachAHubThatEndedOrIsAnotherTerminal() {
        for status in [Star.Status.finished(core: "aaaa"), .finished(core: nil), .gone] {
            XCTAssertEqual(Star.link(claimed: hub, status: status, chosen: nil), .cannotReach("its hub t1 is gone"))
        }
        XCTAssertEqual(Star.link(claimed: hub, status: .live(core: "bbbb"), chosen: nil),
                       .cannotReach("its hub's address t1 now belongs to another terminal"))
        XCTAssertEqual(Star.link(claimed: hub, status: .live(core: "aaaa"), chosen: .init(address: "t7", core: "cccc")),
                       .cannotReach("the hub is now t7, not t1"))
    }

    func testWhatIsNotKnownIsNeverSaidToBeCut() {
        XCTAssertEqual(Star.link(claimed: nil, status: .gone, chosen: hub), .unknown("its hub is not known"))
        XCTAssertEqual(Star.link(claimed: hub, status: nil, chosen: hub), .unknown("its hub t1 could not be read"))
        XCTAssertEqual(Star.link(claimed: hub, status: .unreadable, chosen: hub), .unknown("its hub t1 could not be read"))
        XCTAssertEqual(Star.link(claimed: hub, status: .live(core: "aaaa"), chosen: nil), .unknown("its hub is not known"))
    }

    // MARK: The crew's hub

    func testTheHubIsTheOneLiveTerminalOfItsRoleOrWithTheMark() {
        func terminal(_ address: String, tab: String = "lead", state: String? = "live", crew: String = "crew-a", mark: Bool = false) -> Star.Terminal {
            var labels = ["crew.project": crew, "crew.tab": tab, "crew.core": "n-" + address]
            if mark { labels["crew.remote"] = "1" }
            return .init(address: address, state: state, labels: labels)
        }
        func chosen(_ terminals: [Star.Terminal], role: String? = "lead") -> Star.Identity? { Star.chosenHub(in: terminals, crew: "crew-a", hubRole: role) }
        let lead = terminal("t1")
        let others = [terminal("t2", tab: "dev"), terminal("m/t1"), terminal("t3", state: "finished"), terminal("t4", crew: "crew-b")]
        XCTAssertEqual(chosen([lead] + others), .init(address: "t1", core: "n-t1"))
        XCTAssertNil(chosen(others))
        XCTAssertNil(chosen([lead, terminal("t5", tab: "old", mark: true)]), "two hubs: none is chosen")
        XCTAssertEqual(chosen([terminal("t5", tab: "old", mark: true)], role: nil)?.address, "t5")
        XCTAssertNil(chosen([lead], role: nil))
        // A crew made before `crew.project` is named by its Space.
        XCTAssertEqual(chosen([.init(address: "t1", state: "live", labels: ["herdr.space": "crew-a", "crew.tab": "lead"])]), .init(address: "t1"))
    }

    // MARK: What is in front of the hub

    private func front(_ frontPid: UInt64?, pid: UInt64? = 10, state: String? = "live", argv: [String]? = nil, name: String? = nil,
                       app: String? = nil) -> Star.Hub {
        Star.hub(.record(.init(state: state, pid: pid, frontPid: frontPid, argv: argv, name: name, app: app)))
    }

    func testAHubThatIsNotThereOrNotLiveEnded() {
        XCTAssertEqual(Star.hub(.notFound), .ended)
        XCTAssertEqual(front(11, state: "finished", app: "claude-code"), .ended)
        XCTAssertEqual(front(nil, pid: nil, state: "finished"), .ended, "whatever else is missing")
    }

    func testAHubThatCoreHasNoProgramForYetIsNotKnown() {
        XCTAssertEqual(Star.hub(.failed), .unknown)
        XCTAssertEqual(front(nil), .unknown)
        XCTAssertEqual(front(11, pid: nil), .unknown)
        XCTAssertEqual(front(nil, app: "claude-code"), .unknown)
        XCTAssertEqual(front(10, state: nil), .unknown, "a record without a state is a doubt, not an end")
    }

    func testAShellInFrontIsAShellWhateverTheLastStatusSays() {
        XCTAssertEqual(front(10, argv: ["-zsh"]), .shell)
        XCTAssertEqual(front(10, argv: ["/bin/zsh", "-l"], app: "claude-code"), .shell)
    }

    func testClaudeIsKnownByItsReportOrByItsCommandLine() {
        XCTAssertEqual(front(11, argv: ["/usr/bin/vim"], app: "claude-code"), .agent, "an editor that Claude opened")
        XCTAssertEqual(front(11, argv: ["claude", "--resume", "x"]), .agent, "no status yet, as after fg")
        XCTAssertEqual(front(11, argv: ["node", "/opt/lib/bin/claude", "-n", "lead"]), .agent)
    }

    func testAnotherProgramIsNamedAsASentenceCanShowIt() {
        XCTAssertEqual(front(11, argv: ["/usr/bin/vim", "a.txt"]), .other("vim"))
        XCTAssertEqual(front(11, argv: ["node", "/srv/server.js"]), .other("node"))
        XCTAssertEqual(front(11, name: "less"), .other("less"))
        XCTAssertEqual(front(11, argv: ["codex"], app: "codex"), .other("codex"))
        XCTAssertEqual(front(11), .other("another program"))
        XCTAssertEqual(front(11, argv: ["\u{1b}\u{202e}\n"]), .other("another program"))
        XCTAssertEqual(front(11, argv: ["/x/\u{1b}[31mvi\u{202e}m\n"]), .other("[31mvim"))
        XCTAssertEqual(front(11, argv: [String(repeating: "a", count: 90)]), .other(String(repeating: "a", count: 40)))
    }

    func testAProgramNameIsLimitedInScalarsAndAnEmptyOneGivesWayToCoresName() {
        // One character made of 90 scalars.
        guard case .other(let name) = front(11, argv: ["e" + String(repeating: "\u{301}", count: 89)]) else { return XCTFail("not another program") }
        XCTAssertEqual(name.unicodeScalars.count, 40)
        XCTAssertEqual(front(11, argv: ["", "x"], name: "less"), .other("less"))
        XCTAssertEqual(front(11, argv: [""]), .other("another program"))
    }

    func testAnotherMachinesTextIsShownOnOneLineWithoutWhatCannotBeSeen() {
        XCTAssertEqual(Star.shown(" ssh: refused\r\n\tby\u{1b} build\u{202e}-box\u{2028}now ", limit: 200), "ssh: refused by build-box now")
        XCTAssertEqual(Star.shown("ab cd", limit: 3), "ab")
        XCTAssertEqual(Star.shown("\n\u{200b}", limit: 200), "")
    }

    // MARK: Which core launched a role

    private func origin(server: String? = nil, named: String? = nil, placed: String? = nil, noted: Bool = false) -> Star.Origin {
        var labels = ["crew.hub": "t1", "crew.hub.core": "aaaa"]
        labels["crew.hub.server"] = server
        labels["crew.hub.session"] = named
        return Star.origin(labels: labels, core: "core-1", placedSession: placed, labelsExpected: noted, session: "main")
    }

    func testTheIdOfTheCoreDecidesWhateverTheSessionIsCalled() {
        XCTAssertEqual(origin(server: "core-1", named: "other", placed: "other"), .here)
        XCTAssertEqual(origin(server: "core-2", named: "main", placed: "main"), .anotherCore(session: "main"))
        XCTAssertEqual(origin(server: "core-2"), .anotherCore(session: nil))
        XCTAssertEqual(origin(server: "core-2", named: "a b\n", placed: "main"), .anotherCore(session: nil), "a session that is no name is not shown")
    }

    func testWithNoIdTheLabelAndThenThePlacementSayTheSession() {
        XCTAssertEqual(origin(named: "main", placed: "other"), .here)
        XCTAssertEqual(origin(server: "", named: "other", placed: "main"), .anotherSession("other"))
        XCTAssertEqual(origin(placed: "main"), .here)
        XCTAssertEqual(origin(named: "../x", placed: "other"), .anotherSession("other"))
        XCTAssertEqual(origin(), .unsaid)
    }

    func testARoleWithNoIdIsNotTheLaunchOfAPlacementThatNotesTheMachinesCore() {
        XCTAssertEqual(origin(placed: "main", noted: true), .unsaid)
        XCTAssertEqual(origin(server: "", named: "main", placed: "main", noted: true), .unsaid, "another core's session may have the same name")
        XCTAssertEqual(origin(placed: "other", noted: true), .anotherSession("other"))
        XCTAssertEqual(origin(server: "core-1", placed: "main", noted: true), .here)
        XCTAssertEqual(origin(server: "core-2", placed: "main", noted: true), .anotherCore(session: nil))
    }

    func testAHubIsFoundHereOnlyByItsNonce() {
        XCTAssertEqual(Star.isFoundHere(hub, status: .live(core: "aaaa")), true)
        XCTAssertEqual(Star.isFoundHere(hub, status: .finished(core: "aaaa")), true)
        for status in [Star.Status.live(core: "bbbb"), .live(core: nil), .finished(core: "bbbb"), .finished(core: nil), .gone] {
            XCTAssertEqual(Star.isFoundHere(hub, status: status), false, "\(status)")
        }
        XCTAssertEqual(Star.isFoundHere(.init(address: "t1"), status: .live(core: nil)), false, "a role that names no nonce")
        XCTAssertEqual(Star.isFoundHere(nil, status: .gone), false)
        XCTAssertNil(Star.isFoundHere(hub, status: .unreadable))
        XCTAssertNil(Star.isFoundHere(hub, status: nil))
    }
}
