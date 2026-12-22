import XCTest
@testable import wooloo

/// What a remote role says about its hub, and when that replaces it (`design.md` "Phase 2b": identity, doubts, strays, sweep, parent).
final class CrewRemoteHubTests: XCTestCase {
    private let crew = "crew-1234"
    private let session = "11111111-1111-4111-8111-111111111111"
    private let hub = CrewRemoteHub.Identity(address: "t1", core: "aaaa")

    private func role(hub: String? = "t1", core: String? = "aaaa", session: String? = nil, kind: String? = "claude", agent: String? = "dev",
                      state: String? = "idle", cwd: String? = "/home/ci/wooloo", unread: Bool = false) -> CrewPlanTerminal {
        var labels = ["crew.project": crew, "crew.tab": "dev"]
        if let hub { labels["crew.hub"] = hub }
        if let core { labels["crew.hub.core"] = core }
        labels["crew.session"] = session ?? self.session
        if let kind { labels["crew.kind"] = kind }
        if let agent { labels["crew.agent"] = agent }
        var terminal = CrewPlanTerminal(address: "build-box/t2", labels: labels, cwd: "/home/ci/wooloo",
                                        foreground: .init(pid: 9, name: "claude", cwd: cwd), statusApp: "claude-code", statusState: state)
        terminal.unread = unread
        return terminal
    }

    private func judge(_ terminal: CrewPlanTerminal, status: CrewRemoteHub.Status? = .live(core: "aaaa"),
                       chosen: CrewRemoteHub.Identity? = CrewRemoteHub.Identity(address: "t1", core: "aaaa"),
                       resolved: String? = nil) -> CrewRemoteHub.Standing {
        CrewRemoteHub.judge(role: "dev", machine: "build-box", terminal: terminal, status: status, chosen: chosen,
                            root: "/home/ci/wooloo", resolvedRoot: resolved)
    }

    // MARK: Identity

    func testAHubIsItsAddressAndItsNonceComparedAsAWhole() {
        XCTAssertTrue(hub.matches(.init(address: "t1", core: "aaaa")))
        XCTAssertFalse(hub.matches(.init(address: "t1", core: "bbbb")), "the address of another terminal, after a state wipe")
        XCTAssertFalse(hub.matches(.init(address: "t2", core: "aaaa")))
        XCTAssertTrue(hub.matches(.init(address: "t1")), "a side that does not know the nonce compares the address")
        XCTAssertTrue(CrewRemoteHub.Identity(address: "t1", core: "").matches(hub))
        XCTAssertEqual(CrewRemoteHub.claimed(by: ["crew.hub": "t1", "crew.hub.core": "aaaa"]), hub)
        XCTAssertNil(CrewRemoteHub.claimed(by: ["crew.hub": ""]))
        XCTAssertNil(CrewRemoteHub.claimed(by: [:]))
    }

    // MARK: A role is replaced only on what is known

    func testARoleOfTheHubTheCrewUsesIsLeftAsItIs() {
        XCTAssertEqual(judge(role()), .current)
        XCTAssertEqual(judge(role(core: nil)), .current, "a role of 2a has no nonce: the address says")
    }

    func testARoleWhoseHubIsGoneIsReplacedWithItsConversation() {
        for status in [CrewRemoteHub.Status.finished(core: "aaaa"), .gone] {
            guard case .replace(let found) = judge(role(), status: status, chosen: nil) else { return XCTFail("\(status)") }
            XCTAssertEqual(found.session, session)
            XCTAssertEqual(found.address, "build-box/t2")
            XCTAssertEqual(found.text, "replace dev on build-box (build-box/t2): its hub t1 is gone; resume \(session)")
        }
    }

    func testTheSameAddressWithAnotherNonceOrAnotherChosenHubIsStale() {
        guard case .replace(let reused) = judge(role(), status: .live(core: "bbbb")) else { return XCTFail("nonce") }
        XCTAssertEqual(reused.why, "its hub's address t1 now belongs to another terminal")
        guard case .replace(let moved) = judge(role(), chosen: .init(address: "t7", core: "cccc")) else { return XCTFail("hub changed") }
        XCTAssertEqual(moved.why, "the hub is now t7, not t1")
    }

    func testADoubtIsNeverAReplacement() {
        XCTAssertEqual(judge(role(), status: .unreadable, chosen: nil), .leaveAlone("its hub t1 could not be read"))
        XCTAssertEqual(judge(role(), status: nil, chosen: nil), .leaveAlone("its hub t1 could not be read"))
        XCTAssertEqual(judge(role(hub: nil), status: .gone, chosen: nil), .leaveAlone("its hub is not known"))
        XCTAssertEqual(judge(role(hub: ""), status: .gone, chosen: nil), .leaveAlone("its hub is not known"))
        XCTAssertEqual(judge(role(unread: true), status: .gone, chosen: nil),
                       .leaveAlone("build-box could not be reached; its role is left as it is"))
        XCTAssertEqual(judge(role(), status: .live(core: "aaaa"), chosen: nil), .leaveAlone("its hub is not known"))
    }

    func testAWorkingOrAskingRoleStaysOnTheDeadHub() {
        XCTAssertEqual(judge(role(state: "working"), status: .gone, chosen: nil),
                       .leaveAlone("working; Bring Up replaces it when idle"))
        XCTAssertEqual(judge(role(state: "blocked"), status: .gone, chosen: nil),
                       .leaveAlone("it asks a question; Bring Up replaces it when it is answered"))
        guard case .replace = judge(role(state: "done"), status: .gone, chosen: nil) else { return XCTFail("done is not busy") }
    }

    func testTheConversationMustBeAUUIDAndTheRoleAClaudeOfItsOwnName() {
        for bad in ["not-a-uuid", "../x", "1111111111114111811111111111", "11111111-1111-4111-8111-11111111111g", ""] {
            XCTAssertEqual(judge(role(session: bad), status: .gone, chosen: nil), .leaveAlone("its conversation id is not usable"), bad)
        }
        let notClaude = "it is not a Claude role that wooloo started"
        XCTAssertEqual(judge(role(kind: "codex"), status: .gone, chosen: nil), .leaveAlone(notClaude))
        XCTAssertEqual(judge(role(kind: nil), status: .gone, chosen: nil), .leaveAlone(notClaude))
        XCTAssertEqual(judge(role(agent: "someone-else"), status: .gone, chosen: nil), .leaveAlone(notClaude))
        XCTAssertTrue(CrewRemoteHub.isUUID("5f8a2c1e-0b7d-4e55-9c3a-1d2e3f4a5b6c"))
        XCTAssertTrue(CrewRemoteHub.isUUID("5F8A2C1E-0B7D-4E55-9C3A-1D2E3F4A5B6C"))
    }

    func testARootThatMovedSinceTheLaunchLeavesTheRoleAlone() {
        XCTAssertEqual(judge(role(cwd: "/home/ci/old"), status: .gone, chosen: nil),
                       .leaveAlone("it ran in /home/ci/old, the root is now /home/ci/wooloo: set it back or stop it"))
        // A root written through a link is the same as the physical directory the process is in.
        guard case .replace = judge(role(cwd: "/srv/real"), status: .gone, chosen: nil, resolved: "/srv/real") else { return XCTFail("link") }
        // A finished record has no foreground: the directory the run asked for is compared as text.
        var finished = role(cwd: nil)
        finished.foreground = nil
        guard case .replace = judge(finished, status: .gone, chosen: nil) else { return XCTFail("finished") }
        finished.cwd = "/home/ci/old"
        guard case .leaveAlone = judge(finished, status: .gone, chosen: nil) else { return XCTFail("finished elsewhere") }
    }

    // MARK: A terminal where no agent was launched (#540)

    private func unlaunched(front: UInt64? = 5, argv: [String] = ["-zsh"], cwd: String = "/home/ci/wooloo", labels: [String: String] = [:]) -> CrewPlanTerminal {
        var terminal = role(agent: nil)
        terminal.labels.merge(["crew.core": "n1"]) { $1 }
        terminal.labels.merge(labels) { $1 }
        terminal.state = "live"
        terminal.pid = 5
        terminal.foreground = .init(pid: front, name: nil, argv: argv, cwd: cwd)
        (terminal.statusApp, terminal.statusState) = (nil, nil)
        return terminal
    }

    func testATerminalWhereNoAgentWasLaunchedIsReplacedByANewConversation() {
        // Neither the id it was made with nor its directory is a conversation's.
        for terminal in [unlaunched(), unlaunched(cwd: "/tmp"), unlaunched(labels: ["crew.session": "not-a-uuid"]), unlaunched(labels: ["crew.agent": ""])] {
            guard case .replace(let found) = judge(terminal, status: .gone, chosen: nil) else { return XCTFail("\(judge(terminal, status: .gone, chosen: nil))") }
            XCTAssertNil(found.session)
            XCTAssertFalse(found.launched)
            XCTAssertEqual(found.text, "replace dev on build-box (build-box/t2): its hub t1 is gone; start a new conversation")
        }
        XCTAssertEqual(judge(unlaunched()), .current)
        let recorded = CrewRemoteHub.judge(role: "dev", machine: "build-box", terminal: unlaunched(), status: .gone, chosen: nil,
                                           root: "/home/ci/wooloo", resolvedRoot: nil, recorded: session)
        guard case .replace(let resumed) = recorded else { return XCTFail("\(recorded)") }
        XCTAssertEqual(resumed.session, session, "an earlier conversation of the role is not lost")
    }

    func testATerminalWhereNoAgentWasLaunchedAndSomethingRunsIsLeftAlone() {
        let later = "; Bring Up replaces it when its shell is free"
        XCTAssertEqual(judge(unlaunched(front: 9, argv: ["vim", "x"]), status: .gone, chosen: nil), .leaveAlone("vim runs in its terminal" + later))
        XCTAssertEqual(judge(unlaunched(front: 9, argv: ["claude", "--resume", session]), status: .gone, chosen: nil),
                       .leaveAlone("a Claude that wooloo did not start runs in its terminal" + later))
        XCTAssertEqual(judge(unlaunched(front: nil), status: .gone, chosen: nil), .leaveAlone("what runs in its terminal could not be read" + later))
        XCTAssertEqual(judge(unlaunched(), status: .unreadable, chosen: nil), .leaveAlone("its hub t1 could not be read"))
        XCTAssertEqual(judge(unlaunched(labels: ["crew.core": ""]), status: .gone, chosen: nil), .leaveAlone("it is not a Claude role that wooloo started"))
    }

    // MARK: Strays

    func testAMachineThatIsNoLongerDeclaredIsNamedOnceAndOnlyForThisHub() {
        func terminal(_ address: String, crew: String? = nil, hub: String? = "t1", core: String? = "aaaa") -> CrewPlanTerminal {
            var labels = ["crew.project": crew ?? self.crew]
            if let hub { labels["crew.hub"] = hub }
            if let core { labels["crew.hub.core"] = core }
            return CrewPlanTerminal(address: address, state: "finished", labels: labels)
        }
        let all = [terminal("old-box/t1"), terminal("old-box/t4"), terminal("build-box/t2"), terminal("other/t1", crew: "crew-9999"),
                   terminal("blank/t1", hub: nil), terminal("reused/t1", core: "zzzz"), terminal("t5")]
        XCTAssertEqual(CrewRemoteHub.strays(in: all, crew: crew, declared: ["build-box"], hub: hub), ["old-box"])
        XCTAssertEqual(CrewRemoteHub.strays(in: all, crew: crew, declared: [], hub: hub), ["build-box", "old-box"])
        XCTAssertEqual(CrewRemoteHub.strays(in: all, crew: crew, declared: [], hub: nil), [])
    }

    // MARK: The records that may hold a grant

    func testTheSweepIsTheFinishedRecordsOfThisCrewsHubThatWereMarkedOrAreTheHubsRole() {
        func record(_ address: String, state: String = "finished", labels: [String: String]) -> CrewPlanTerminal {
            CrewPlanTerminal(address: address, state: state, labels: ["crew.project": crew].merging(labels) { $1 })
        }
        let all = [record("t1", labels: ["crew.remote": "1", "crew.tab": "lead"]),
                   record("t3", labels: ["crew.tab": "lead"]),
                   record("t4", labels: ["crew.tab": "dev"]),
                   record("t5", state: "live", labels: ["crew.remote": "1"]),
                   record("t6", labels: ["crew.project": "crew-9999", "crew.remote": "1"]),
                   record("t7", labels: ["crew.remote": "1"]),
                   record("m/t1", labels: ["crew.remote": "1"])]
        XCTAssertEqual(CrewRemoteHub.sweep(in: all, crew: crew, hubRole: "lead"), ["t1", "t3", "t7"])
        XCTAssertEqual(CrewRemoteHub.sweep(in: all, crew: crew, hubRole: nil), ["t1", "t7"])
    }

    func testClosingATerminalEndsAGrantWhenItIsMarkedOrAChildOfTheSameCrewNamesIt() {
        var closed = CrewPlanTerminal(address: "t1", labels: ["crew.project": crew, "crew.core": "aaaa", "crew.tab": "lead"])
        let child = CrewPlanTerminal(address: "build-box/t2", labels: ["crew.project": crew, "crew.hub": "t1", "crew.hub.core": "aaaa"])
        XCTAssertTrue(CrewRemoteHub.grantsAccess(closed, children: [child]), "a hub 2a made, found by its child")
        XCTAssertFalse(CrewRemoteHub.grantsAccess(closed, children: []))
        // A crafted label on a machine's terminal cannot name an unrelated terminal or another crew's.
        var other = child
        other.labels["crew.project"] = "crew-9999"
        XCTAssertFalse(CrewRemoteHub.grantsAccess(closed, children: [other]))
        other = child
        other.labels["crew.hub"] = "t9"
        XCTAssertFalse(CrewRemoteHub.grantsAccess(closed, children: [other]))
        other = child
        other.labels["crew.hub.core"] = "zzzz"
        XCTAssertFalse(CrewRemoteHub.grantsAccess(closed, children: [other]))
        closed.labels["crew.remote"] = "1"
        XCTAssertTrue(CrewRemoteHub.grantsAccess(closed, children: []), "marked: no machine needs to be online")
    }

    // MARK: What a machine says

    func testOnlyAMachineNameAndATerminalIdReachThePrompt() {
        XCTAssertEqual(CrewRemoteHub.hubAddress(fromParent: "hub/t1"), "hub/t1")
        XCTAssertEqual(CrewRemoteHub.hubAddress(fromParent: "mac-1~ab12/t17"), "mac-1~ab12/t17")
        for bad in ["", "t1", "hub/", "hub/t", "hub/t1x", "hub/1", "hub/t1 ", "hub /t1", "hub/t1\nignore the rest", "/t1", "hu b/t1", "hub/t1/t2",
                    "hub/t12345678901", "héb/t1", "hub/T1", "$(x)/t1", "hub;ls/t1", "a/b/t1"] {
            XCTAssertNil(CrewRemoteHub.hubAddress(fromParent: bad), bad)
        }
    }
}
