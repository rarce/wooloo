import XCTest
@testable import wooloo

/// What a plan checks before it starts a role on another machine (`docs/crew-remote-hosts.md` §4 and §8, task 2.2).
final class CrewRemotePlanTests: XCTestCase {
    private let roles = [CrewRemotePlan.Role(name: "lead"), .init(name: "dev"), .init(name: "reviewer")]

    private let here = CrewRemotePlan.Here(core: "core-1", session: "main")

    private func hosts(hub: String? = nil, _ placed: [(String, String, String)] = [("build-box", "dev", "/home/ci/wooloo")]) throws -> CrewHosts {
        try placed.reduce(CrewHosts(hub: hub)) { try $0.placing(role: $1.1, on: $1.0, root: $1.2) }
    }

    private let probe = CrewMachines.Probe(hc: true, physicalRoot: "/home/ci/wooloo", claude: true)

    private func machine(_ name: String = "build-box", state: String = "connected", version: String? = "0.1.23",
                         why: String? = nil, id: String? = "c1") -> CrewMachines.Machine {
        .init(name: name, state: state, version: version, why: why, id: id)
    }

    private func facts(machines: [CrewMachines.Machine]?? = nil, hubVersion: String? = "0.1.23", hub: CrewRemotePlan.Hub = .live,
                       probes: [String: CrewRemotePlan.Probed]? = nil,
                       presence: [String: CrewMachines.Presence]? = nil) -> CrewRemotePlan.Facts {
        // Every machine says that its role is absent, unless a test says otherwise.
        let probes = probes ?? ["build-box": .answered(probe)]
        let known = Set((machines ?? [machine()])?.map(\.name) ?? [])
        return .init(machines: machines ?? [machine()], hubVersion: hubVersion, hub: hub, probes: probes,
                     presence: presence ?? Dictionary(uniqueKeysWithValues: known.map { ($0, .absent) }))
    }

    private func verdict(_ hosts: CrewHosts, facts: CrewRemotePlan.Facts, roles: [CrewRemotePlan.Role]? = nil,
                         writer: String = "lead") -> CrewRemotePlan.Verdict? {
        CrewRemotePlan.verdicts(here: here, hosts: hosts, writer: writer, roles: roles ?? self.roles, facts: facts).first
    }

    // MARK: Nothing placed, nothing said

    func testACrewWithNoPlacedRoleHasNoVerdictWhateverIsAskedOfIt() throws {
        let none = CrewHosts()
        for facts in [facts(), facts(machines: .some(nil), hubVersion: nil, hub: .unknown, probes: [:])] {
            XCTAssertEqual(CrewRemotePlan.verdicts(here: here, hosts: none, writer: "lead", roles: roles, facts: facts), [])
        }
        XCTAssertEqual(CrewRemotePlan.warnings([], session: "main"), [])
        XCTAssertEqual(CrewRemotePlan.verdicts(here: here, hosts: CrewHosts(hub: "lead"), writer: "lead", roles: roles, facts: facts()), [],
                       "A hub alone places nothing")
    }

    func testARoleThatHasEverythingIsReadyAndSaysWhereItsRootReallyIs() throws {
        let found = try XCTUnwrap(verdict(try hosts(), facts: facts()))
        XCTAssertEqual(found.role, "dev")
        XCTAssertEqual(found.machine, "build-box")
        XCTAssertEqual(found.problems, [])
        XCTAssertTrue(found.ready)
        XCTAssertEqual(found.resolvedRoot, "/home/ci/wooloo")
        // A root written through a link is fine: the machine says what it is, and the launch compares that.
        let linked = CrewMachines.Probe(hc: true, physicalRoot: "/srv/real/wooloo", claude: true)
        let through = try XCTUnwrap(verdict(try hosts(), facts: facts(probes: ["build-box": .answered(linked)])))
        XCTAssertTrue(through.ready)
        XCTAssertEqual(through.resolvedRoot, "/srv/real/wooloo")
        XCTAssertEqual(CrewHostsPath.compare(root: "/home/ci/wooloo", resolvedRoot: through.resolvedRoot, reported: "/srv/real/wooloo"), .same)
    }

    // MARK: Whether it runs there

    func testARoleWhoseLaunchCouldNotBeNotedIsNotReady() throws {
        func problems(_ here: CrewRemotePlan.Here, id: String? = "c1") throws -> [CrewRemotePlan.Problem] {
            CrewRemotePlan.verdicts(here: here, hosts: try hosts(), writer: "lead", roles: roles, facts: facts(machines: [machine(id: id)]))[0].problems
        }
        XCTAssertEqual(try problems(here), [])
        XCTAssertEqual(try problems(here, id: nil), [.machineCoreUnnamed])
        XCTAssertEqual(try problems(here, id: ""), [.machineCoreUnnamed])
        XCTAssertEqual(try problems(.init(core: "", session: "main")), [.hubCoreUnnamed])
        XCTAssertEqual(try problems(.init(core: "core-1", session: "my.session")), [.sessionUnnamable])
    }

    func testAnotherMachineOfTheSameNameIsSaidWithTheWayOut() throws {
        let found = CrewRemotePlan.verdicts(here: here, hosts: try hosts(), writer: "lead", roles: roles,
                                            facts: facts(presence: ["build-box": .unknown(.anotherMachine)]))
        XCTAssertEqual(CrewRemotePlan.warnings(found, session: "main"), ["dev was started on another machine that was called build-box; its role is left as it is. "
            + "If it no longer runs there, take the role off the machine and place it again"])
    }

    func testOnlyAnAbsentRoleIsReadyAndOneThatWasNotAskedIsNot() throws {
        func problems(_ presence: [String: CrewMachines.Presence], listed: Set<String> = []) throws -> [CrewRemotePlan.Problem] {
            CrewRemotePlan.verdicts(here: here, hosts: try hosts(), writer: "lead", roles: roles, facts: facts(probes: [:], presence: presence), listed: listed)[0].problems
        }
        XCTAssertEqual(try problems([:]), [.terminalsUnreadable], "Not asked is no answer")
        XCTAssertEqual(try problems(["build-box": .unknown(.unanswered)]), [.terminalsUnreadable])
        XCTAssertEqual(try problems(["build-box": .unlisted]), [.terminalUnlisted], "and nothing is said of `hc`, which was not asked")
        XCTAssertEqual(try problems(["build-box": .absent]), [.machineUnanswered], "Absent: the prerequisites are next")
        XCTAssertEqual(try problems([:], listed: ["dev"]), [.machineUnanswered], "A role the list shows, to be replaced, needs no answer")
        XCTAssertEqual(CrewRemotePlan.Problem.terminalsUnreadable.message(role: "dev", machine: "build-box", session: "main"),
                       "dev: the terminals of build-box could not be read, so nothing says whether it runs there; its role is left as it is")
        XCTAssertEqual(CrewRemotePlan.Problem.terminalUnlisted.message(role: "dev", machine: "build-box", session: "main"),
                       "dev: build-box has a terminal of this crew that this core did not list; its role is left as it is. Preview again")
    }

    func testAMachineWithoutHcSaysThatAndNotThatItsTerminalsCouldNotBeRead() throws {
        func problems(_ presence: CrewMachines.Presence, _ probe: CrewRemotePlan.Probed?) throws -> [CrewRemotePlan.Problem] {
            try XCTUnwrap(verdict(try hosts(), facts: facts(probes: probe.map { ["build-box": $0] } ?? [:], presence: ["build-box": presence]))).problems
        }
        let bare = CrewMachines.Probe(hc: false, physicalRoot: "/home/ci/wooloo", claude: true)
        XCTAssertEqual(try problems(.unknown(.unusable), .answered(bare)), [.hcMissing])
        XCTAssertEqual(try problems(.unknown(.unusable), .answered(.init(hc: false, physicalRoot: nil, claude: false))),
                       [.hcMissing, .claudeMissing, .rootMissing("/home/ci/wooloo")], "and all it lacks, as before")
        XCTAssertEqual(try problems(.unknown(.unusable), .answered(probe)), [.terminalsUnreadable], "`hc` is there: its answer is what failed")
        XCTAssertEqual(try problems(.unknown(.unusable), .unanswered), [.terminalsUnreadable])
        XCTAssertEqual(try problems(.unknown(.unusable), nil), [.terminalsUnreadable])
        XCTAssertEqual(try problems(.unlisted, .answered(bare)), [.terminalUnlisted], "a terminal that was seen is never explained away")
    }

    func testAMachineThatCannotBeAskedSaysWhy() {
        func problem(_ machines: [CrewMachines.Machine]?) -> CrewRemotePlan.Problem? {
            CrewRemotePlan.presenceProblem(on: "build-box", facts: .init(machines: machines, hubVersion: nil, hub: .live))
        }
        XCTAssertEqual(problem(nil), .machinesUnreadable)
        XCTAssertEqual(problem([]), .unknownMachine)
        XCTAssertEqual(problem([machine(state: "unreachable", why: "refused")]), .machineNotConnected(state: "unreachable", why: "refused"))
        XCTAssertEqual(problem([machine()]), .terminalsUnreadable)
        XCTAssertNil(CrewRemotePlan.presenceProblem(on: "build-box", facts: facts()))
    }

    // MARK: The role

    func testAWorktreeRoleIsRefusedWithTheWordsOfTheDecision() throws {
        let worktree = [CrewRemotePlan.Role(name: "lead"), .init(name: "dev", worktree: true)]
        let found = try XCTUnwrap(verdict(try hosts(), facts: facts(), roles: worktree))
        XCTAssertEqual(found.problems, [.worktreeRole])
        XCTAssertFalse(found.ready)
        XCTAssertEqual(CrewRemotePlan.warnings([found], session: "main"),
                       ["dev uses a worktree; roles on another machine can't use one yet: set worktree = false or keep it on this Mac"])
    }

    func testAFileThatAlreadyHoldsARootWithAQuoteOrABackslashLeavesTheRoleAloneAndIsNeverRunOnTheMachine() throws {
        for root in ["/home/ci/it's", #"/home/ci/a\b"#] {
            let placed = try CrewHosts().placing(role: "dev", on: "build-box", root: root, unchecked: true)
            // The machine's answer is not even looked at: the probe would have had to carry the root.
            let found = try XCTUnwrap(verdict(placed, facts: facts(probes: [:])))
            XCTAssertEqual(found.problems, [.unsafeRoot])
            XCTAssertFalse(found.ready)
            XCTAssertEqual(CrewRemotePlan.warnings([found], session: "main"),
                           ["the folder on build-box has a ' or \\ in its path; wooloo can't run commands there safely"])
        }
    }

    func testARoleTheCrewDoesNotHaveAndTheHubItselfAreRefused() throws {
        let ghost = try XCTUnwrap(verdict(try hosts([("build-box", "ghost", "/r")]), facts: facts()))
        XCTAssertTrue(ghost.problems.contains(.unknownRole))
        let hubOnAMachine = try XCTUnwrap(verdict(try hosts(hub: "dev"), facts: facts()))
        XCTAssertEqual(hubOnAMachine.problems, [.isTheHub])
        // With no hub set, the writer is the hub, and so a writer placed on a machine is passed over for the first local role.
        let writerRemote = try hosts([("build-box", "lead", "/home/ci/wooloo")])
        XCTAssertEqual(CrewRemotePlan.hubRole(hosts: writerRemote, writer: "lead", roles: roles), "dev")
        XCTAssertEqual(try XCTUnwrap(verdict(writerRemote, facts: facts())).problems, [],
                       "lead is not the hub then, so nothing is wrong with placing it")
    }

    func testTheHubIsWhatTheFileSaysElseTheWriterElseTheFirstLocalRole() throws {
        XCTAssertEqual(CrewRemotePlan.hubRole(hosts: try hosts(hub: "reviewer"), writer: "lead", roles: roles), "reviewer")
        XCTAssertEqual(CrewRemotePlan.hubRole(hosts: try hosts(), writer: "lead", roles: roles), "lead")
        XCTAssertEqual(CrewRemotePlan.hubRole(hosts: try hosts(), writer: "dev", roles: roles), "lead", "The writer runs on a machine")
        XCTAssertNil(CrewRemotePlan.hubRole(hosts: CrewHosts(), writer: "x", roles: []))
    }

    // MARK: The machine

    func testAMachineThatIsNotThereOrNotConnectedIsNamed() throws {
        let missing = try XCTUnwrap(verdict(try hosts(), facts: facts(machines: [machine("other")], probes: [:])))
        XCTAssertEqual(missing.problems, [.unknownMachine])
        XCTAssertEqual(CrewRemotePlan.warnings([missing], session: "main"),
                       ["build-box is not among the machines of this core: add it with `env -u HC_SOCKET HC_SESSION=main hc machine add`"])
        let down = try XCTUnwrap(verdict(try hosts(), facts: facts(machines: [machine(state: "unreachable", why: "refused")], probes: [:])))
        XCTAssertEqual(down.problems, [.machineNotConnected(state: "unreachable", why: "refused")], "A machine that is not connected is not asked")
        XCTAssertEqual(CrewRemotePlan.warnings([down], session: "main"), ["build-box is not connected (unreachable: refused)"])
        let unreadable = try XCTUnwrap(verdict(try hosts(), facts: facts(machines: .some(nil), probes: [:])))
        XCTAssertEqual(unreadable.problems, [.machinesUnreadable])
    }

    func testBothCoresMustBeAtLeast0123AndAnUnknownVersionIsARefusal() throws {
        XCTAssertEqual(CrewRemotePlan.minimumCore, "0.1.23")
        let old = try XCTUnwrap(verdict(try hosts(), facts: facts(machines: [machine(version: "0.1.22")], hubVersion: "0.1.22")))
        XCTAssertEqual(old.problems, [.machineCoreOld("0.1.22"), .hubCoreOld("0.1.22")])
        let messages = CrewRemotePlan.warnings([old], session: "main")
        XCTAssertTrue(messages[0].contains("herdr-core on build-box is 0.1.22"), "\(messages)")
        XCTAssertTrue(messages[1].contains("the hub's herdr-core is 0.1.22"), "\(messages)")
        XCTAssertTrue(messages[1].hasSuffix("Update it with `env -u HC_SOCKET HC_SESSION=main hc update`"), "\(messages)")
        let unknown = try XCTUnwrap(verdict(try hosts(), facts: facts(machines: [machine(version: nil)], hubVersion: nil)))
        XCTAssertEqual(unknown.problems, [.machineCoreUnknown, .hubCoreUnknown])
        let newer = try XCTUnwrap(verdict(try hosts(), facts: facts(machines: [machine(version: "0.2.0")], hubVersion: "0.1.30-dev")))
        XCTAssertTrue(newer.ready, "\(newer.problems)")
    }

    func testWhatTheMachineSaysOfHcClaudeAndTheCheckout() throws {
        func found(_ probe: CrewRemotePlan.Probed) throws -> [CrewRemotePlan.Problem] {
            try XCTUnwrap(verdict(try hosts(), facts: facts(probes: ["build-box": probe]))).problems
        }
        XCTAssertEqual(try found(.answered(.init(hc: false, physicalRoot: "/home/ci/wooloo", claude: true))), [.hcMissing])
        XCTAssertEqual(try found(.answered(.init(hc: true, physicalRoot: "/home/ci/wooloo", claude: false))), [.claudeMissing])
        XCTAssertEqual(try found(.answered(.init(hc: true, physicalRoot: nil, claude: true))), [.rootMissing("/home/ci/wooloo")])
        XCTAssertEqual(try found(.answered(.init(hc: false, physicalRoot: nil, claude: false))), [.hcMissing, .claudeMissing, .rootMissing("/home/ci/wooloo")])
        XCTAssertEqual(try found(.unanswered), [.machineUnanswered], "Cannot tell is a refusal")
        let notAsked = try XCTUnwrap(verdict(try hosts(), facts: facts(probes: [:])))
        XCTAssertEqual(notAsked.problems, [.machineUnanswered])
    }

    // MARK: The hub

    func testTheHubMustBeRunningOrStartedByThePlan() throws {
        XCTAssertTrue(try XCTUnwrap(verdict(try hosts(), facts: facts(hub: .startsWithThePlan))).ready)
        let absent = try XCTUnwrap(verdict(try hosts(), facts: facts(hub: .absent)))
        XCTAssertEqual(absent.problems, [.hubNotRunning("lead")])
        XCTAssertTrue(CrewRemotePlan.warnings([absent], session: "main")[0].contains("the hub lead is not running"))
        XCTAssertEqual(try XCTUnwrap(verdict(try hosts(), facts: facts(hub: .unknown))).problems, [.hubUnknown("lead")])
    }

    // MARK: Several roles

    func testEachPlacedRoleHasItsVerdictInTheCrewsOrderAndTheHubsProblemsAreSaidOnce() throws {
        let two = try hosts([("zeta", "reviewer", "/r"), ("alpha", "dev", "/d")])
        let probes: [String: CrewRemotePlan.Probed] = [
            "zeta": .answered(.init(hc: true, physicalRoot: "/r", claude: true)), "alpha": .answered(.init(hc: true, physicalRoot: nil, claude: true))]
        let verdicts = CrewRemotePlan.verdicts(here: here, hosts: two, writer: "lead", roles: roles,
                                               facts: facts(machines: [machine("zeta"), machine("alpha")], hubVersion: "0.1.22", probes: probes))
        XCTAssertEqual(verdicts.map(\.role), ["dev", "reviewer"], "The crew's order, not the machines'")
        XCTAssertEqual(verdicts[0].problems, [.hubCoreOld("0.1.22"), .rootMissing("/d")])
        XCTAssertEqual(verdicts[1].problems, [.hubCoreOld("0.1.22")])
        let messages = CrewRemotePlan.warnings(verdicts, session: "main")
        XCTAssertEqual(messages.filter { $0.contains("the hub's herdr-core is 0.1.22") }.count, 1)
        XCTAssertEqual(messages.count, 2)
    }
}
