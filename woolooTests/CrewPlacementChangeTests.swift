import XCTest
@testable import wooloo

/// Where a role runs is changed only once its old place let it go, or the person accepted that nobody knows (design.md, T2, "Moving a role").
final class CrewPlacementChangeTests: XCTestCase {
    private typealias Change = CrewPlacementChange
    private var sandbox: WorkspaceGitSandbox!
    private var root = ""
    private var core: FakeCore!
    private var connection: CoreConnection!
    private var common: String { root + "/.git" }
    private var sessions: URL { URL(fileURLWithPath: sandbox.path("state/herdr-core")) }
    private let conversation = "22222222-2222-4222-8222-222222222222"
    private let there = CrewPlacementChange.Place(machine: "other-box", root: "/srv/fx")

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try sandbox.sh("git init -q -b main repo && mkdir -p repo/.herdr state/herdr-core")
        root = try CrewManifest.mainRootBlocking(of: sandbox.path("repo"))
        try manifest()
        core = FakeCore()
        core.machines = [["name": "build-box", "state": "connected", "version": "0.1.23", "id": "core-box"],
                         ["name": "other-box", "state": "connected", "version": "0.1.23", "id": "core-other"]]
        core.terminalsAnswer = ["build-box": (0, #"{"terminals":[]}"#, ""), "other-box": (0, #"{"terminals":[]}"#, "")]
        connection = CoreConnection(transport: core.connect())
        try connection.open()
    }

    override func tearDown() {
        connection?.close()
        sandbox?.tearDown()
    }

    private func manifest(_ extra: String = "") throws {
        try """
        version = 1
        [workspace]
        label = "fx"
        [board]
        tab = "fx-status"
        writer = "fx-lead"
        [[roles]]
        name = "fx-lead"
        prompt = "You are {{NAME}}."
        [[roles]]
        name = "fx-dev"
        prompt = "You are {{NAME}}."
        \(extra)
        """.write(toFile: root + "/.herdr/crew.toml", atomically: true, encoding: .utf8)
    }

    /// The hosts file, and fx-dev's conversation as a launch records it.
    private func placed(session: String? = "crew-test", core id: String? = "core-box", hub: String? = nil) throws {
        var hosts = try CrewHosts(hub: hub).placing(role: "fx-dev", on: "build-box", root: "/home/ci/fx", session: session, core: id)
        hosts.hub = hub
        try write(hosts)
        try CrewPlanSessions.record(commonDirectory: common, name: "fx-dev", agent: "claude", session: conversation)
    }

    private func write(_ hosts: CrewHosts) throws { try hosts.encode().write(toFile: common + "/" + CrewHosts.file, atomically: true, encoding: .utf8) }
    private var hosts: CrewHosts { CrewHostsStore.read(path: common + "/" + CrewHosts.file) }
    private var recorded: String? { CrewPlanSessions.read(path: common + "/" + CrewPlanSessions.file)["fx-dev"]?.session }

    private func terminal(_ address: String, _ role: String = "fx-dev", _ labels: [String: String] = [:], state: String = "live") -> CoreTerminal {
        CoreTerminal(address: address, labels: ["crew.project": CrewRoot.crewID(root: root), "crew.tab": role].merging(labels) { $1 }, state: state)
    }

    private func move(_ role: String = "fx-dev", from machine: String? = "build-box", to place: Change.Place?, accepted: Change.Unanswered? = nil,
                      limit: TimeInterval = 5, after: () throws -> Void = {}) throws -> Change.Outcome {
        try Change.save(role, from: machine, to: place, accepted: accepted, root: root, session: "crew-test", core: .asking(connection, limit: limit),
                        stateDirectory: sessions, lockWait: 1, afterForgetting: after)
    }

    private func assertRefused(_ text: String, _ role: String = "fx-dev", from machine: String? = "build-box", to place: Change.Place?,
                               accepted: Change.Unanswered? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let before = (hosts, recorded)
        XCTAssertThrowsError(try move(role, from: machine, to: place, accepted: accepted), file: file, line: line) {
            XCTAssertEqual($0.localizedDescription, text, file: file, line: line)
        }
        XCTAssertEqual(hosts, before.0, "a refused move writes nothing", file: file, line: line)
        XCTAssertEqual(recorded, before.1, file: file, line: line)
    }

    private let access = "build-box keeps its access to fx-lead until you press Revoke"

    // MARK: A role that its old place let go

    func testARoleThatDoesNotRunThereIsMovedWithoutItsConversation() throws {
        for place in [there, nil] {
            try placed()
            guard case .saved(let saved, let warnings) = try move(to: place) else { return XCTFail("not moved") }
            XCTAssertEqual(warnings, [access])
            XCTAssertEqual(saved, hosts)
            XCTAssertEqual(hosts.machine(of: "fx-dev"), place?.machine)
            XCTAssertNil(hosts.placement(on: "build-box"))
            XCTAssertNil(recorded, "the transcript is in the old place")
            if place != nil { XCTAssertEqual(hosts.placement(on: "other-box"), .init(role: "fx-dev", root: "/srv/fx", session: nil), "nothing was launched there") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: common + "/" + CrewHosts.file), "a crew with no role on a machine has no file")
    }

    func testARoleOfThisMacIsPlacedOnceItHasNoTerminalHere() throws {
        try CrewPlanSessions.record(commonDirectory: common, name: "fx-dev", agent: "claude", session: conversation)
        core.terminals = [terminal("t1", "fx-lead"), terminal("t3")]
        assertRefused("fx-dev has a terminal on this Mac (t3). Close its tab before you move it.", from: nil, to: there)
        core.terminals = [terminal("t1", "fx-lead"), terminal("t3", state: "finished")]
        // The records of a session that is not this one.
        let other = sessions.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let record = other.appendingPathComponent("terminals.json")
        try Data(#"{"terminals":{"t1":{"state":"live","labels":{"crew.project":"\#(CrewRoot.crewID(root: root))","crew.tab":"fx-dev"}}}}"#.utf8).write(to: record)
        assertRefused("fx-dev has a terminal on this Mac in session a. Close its tab there before you move it.", from: nil, to: there)
        try FileManager.default.removeItem(at: record)
        XCTAssertEqual(try move(from: nil, to: there), .saved(try CrewHosts().placing(role: "fx-dev", on: "other-box", root: "/srv/fx"), warnings: []))
        XCTAssertNil(recorded)
        XCTAssertEqual(core.callsTo("machine.exec").count, 0, "it leaves no machine")
    }

    func testWhatIsAlreadySoChangesNothing() throws {
        try placed()
        let before = hosts
        XCTAssertEqual(try move(to: .init(machine: "build-box", root: "/home/ci/fx/")), .saved(before, warnings: []))
        XCTAssertEqual(recorded, conversation)
        XCTAssertEqual(core.callsTo("machine.exec").count + core.callsTo("terminal.list").count, 0)
        XCTAssertEqual(try move("fx-lead", from: nil, to: nil), .saved(before, warnings: []))
        // Another folder on the same machine is another place.
        guard case .saved = try move(to: .init(machine: "build-box", root: "/srv/fx")) else { return XCTFail("not moved") }
        XCTAssertEqual(hosts.placement(on: "build-box"), .init(role: "fx-dev", root: "/srv/fx", session: nil))
        XCTAssertNil(recorded)
    }

    // MARK: A role that may run there

    func testARoleThatRunsInItsOldPlaceIsNotMoved() throws {
        let another = "Another herdr-core started fx-dev on build-box (its session is called b; it may be on another Mac). Stop it on build-box before you move it."
        for (labels, text) in [([:], "fx-dev has a terminal on build-box. Close it there before you move it."),
                               (["crew.hub.server": "core-z", "crew.hub.session": "b"], another)] as [([String: String], String)] {
            try placed()
            core.terminals = [terminal("build-box/t2", "fx-dev", labels)]
            for place in [there, nil, .init(machine: "build-box", root: "/srv/fx")] { assertRefused(text, to: place) }
        }
        core.terminals = []
        core.terminalsAnswer["build-box"] = (0, #"{"terminals":[{"address":"t7","state":"live"}]}"#, "")
        assertRefused("build-box has a terminal of this crew that this core did not list. Close it on build-box before you move fx-dev.", to: there)
    }

    func testARoleOfAnotherSessionIsMovedOnlyWhenItsMachineLetItGo() throws {
        let text = "fx-dev was started from session a; move it from there or stop it first"
        try placed(session: "a", core: nil)
        assertRefused(text, to: there)
        try placed(session: "a")
        core.unreachableMachines = ["build-box"]
        assertRefused(text, to: there)
        core.unreachableMachines = []
        core.machines[0]["id"] = "core-new"
        assertRefused(text, to: there)
        core.machines[0]["id"] = "core-box"
        guard case .saved = try move(to: there) else { return XCTFail("not moved") }
    }

    /// Nothing was launched there from this checkout.
    func testARoleThatWasNeverLaunchedIsMovedWithAWarningWhenItsMachineDoesNotAnswer() throws {
        try placed(session: nil, core: nil)
        core.unreachableMachines = ["build-box"]
        guard case .saved(_, let warnings) = try move(to: there) else { return XCTFail("not moved") }
        XCTAssertEqual(warnings, ["build-box could not be checked: if fx-dev runs there, it goes on until you close it"])
        XCTAssertEqual(hosts.machine(of: "fx-dev"), "other-box")
    }

    // MARK: Move Anyway

    /// Each way in which nobody can tell whether the role runs there. Nothing is written until the person accepts it, and then the role is moved.
    func testWhenTheOldMachineCannotTellThePersonDecides() throws {
        let risk = "If it does, two copies of fx-dev may be working until you close one. "
        let seen = "The crew's plan says so when build-box is connected again. ", anew = "fx-dev starts a new conversation in its new place. "
        let keeps = "build-box keeps its access to fx-lead until you press Revoke."
        let silent = "build-box doesn't answer, so wooloo can't tell whether fx-dev still runs there."
        let gone = "build-box is no longer among herdr-core's machines, so wooloo can't tell whether fx-dev still runs there."
        let other = "build-box is now another machine, so wooloo can't ask the one where fx-dev was started."
        let unseen = "wooloo can't see build-box from this Mac, so it can't tell you. "
        let machines = core.machines
        let cases: [(what: String, make: (FakeCore) -> Void, question: String, risk: String)] = [
            ("not connected", { $0.unreachableMachines = ["build-box"] }, silent, risk + seen + anew + keeps),
            ("connected, and the command fails", { $0.terminalsAnswer["build-box"] = (127, "", "hc: not found") }, silent, risk + seen + anew + keeps),
            ("removed", { $0.machines.removeFirst() }, gone, risk + unseen + anew + keeps),
            ("another machine, which has no such role", { $0.machines[0]["id"] = "core-new" }, other,
             risk + "wooloo can't see the old machine from this Mac, so it can't tell you. " + anew + "The old machine keeps its access to fx-lead until you press Revoke.")]
        for (what, make, question, risk) in cases {
            for place in [there, nil] {
                core.update { $0.machines = machines; $0.unreachableMachines = []; $0.terminalsAnswer["build-box"] = (0, #"{"terminals":[]}"#, ""); $0.terminals = [] }
                try placed()
                let before = hosts
                core.update(make)
                guard case .unanswered(let unanswered) = try move(to: place) else { return XCTFail("\(what): moved") }
                XCTAssertEqual(unanswered.question, question, what)
                XCTAssertEqual(unanswered.risk, risk, what)
                XCTAssertEqual(hosts, before, what)
                XCTAssertEqual(recorded, conversation, what)
                guard case .saved(_, let warnings) = try move(to: place, accepted: unanswered) else { return XCTFail("\(what): not moved") }
                XCTAssertEqual(warnings, [question == other ? "The old " + access : access], what)
                XCTAssertEqual(hosts.machine(of: "fx-dev"), place?.machine, what)
                XCTAssertNil(recorded, "\(what): the old copy has that conversation")
            }
        }
    }

    /// `build-box` as core lists it once it is called old-box: alone, or with another machine that has its old name.
    private func rename(state: String = "connected", taken: Bool) {
        core.update {
            $0.machines = [["name": "old-box", "state": state, "version": "0.1.23", "id": "core-box"],
                           ["name": "other-box", "state": "connected", "version": "0.1.23", "id": "core-other"]]
            if taken { $0.machines.append(["name": "build-box", "state": "connected", "version": "0.1.23", "id": "core-new"]) }
            $0.terminals = []
            $0.terminalsAnswer["old-box"] = (0, #"{"terminals":[]}"#, "")
        }
    }

    /// A machine is the id of its core and its name only a label: what it says under its present name is the answer.
    func testAMachineThatWasRenamedAnswersUnderItsPresentName() throws {
        for taken in [false, true] {
            for place in [there, nil] {
                rename(taken: taken)
                try placed()
                core.terminals = [terminal("old-box/t2", "fx-dev", ["crew.hub.server": core.coreID])]
                assertRefused("fx-dev has a terminal on build-box, now called old-box. Close it there before you move it.", to: place)
                core.terminals = [terminal("old-box/t2", "fx-dev", ["crew.hub.server": "core-z", "crew.hub.session": "b"])]
                assertRefused("Another herdr-core started fx-dev on build-box, now called old-box (its session is called b; it may be on another Mac). "
                    + "Stop it on old-box before you move it.", to: place)
                core.terminals = []
                core.terminalsAnswer["old-box"] = (0, #"{"terminals":[{"address":"t7","state":"live"}]}"#, "")
                assertRefused("build-box, now called old-box, has a terminal of this crew that this core did not list. Close it on old-box before you move fx-dev.", to: place)

                rename(taken: taken)
                guard case .saved(_, let warnings) = try move(to: place) else { return XCTFail("its machine let it go") }
                XCTAssertEqual(warnings, ["old-" + access.dropFirst("build-".count)])
                XCTAssertEqual(hosts.machine(of: "fx-dev"), place?.machine)

                rename(state: "unreachable", taken: taken)
                try placed()
                guard case .unanswered(let unanswered) = try move(to: place) else { return XCTFail("moved") }
                XCTAssertEqual(unanswered.question, "build-box, now called old-box, doesn't answer, so wooloo can't tell whether fx-dev still runs there.")
                XCTAssertTrue(unanswered.risk.contains("The crew's plan says so when old-box is connected again. "), unanswered.risk)
                XCTAssertTrue(unanswered.risk.hasSuffix("old-box keeps its access to fx-lead until you press Revoke."), unanswered.risk)
                guard case .saved = try move(to: place, accepted: unanswered) else { return XCTFail("not moved") }
            }
        }
    }

    /// The same machine and folder under its present name is no move: the role may go on running, with its conversation.
    func testTheNameOfARenamedMachineIsCorrected() throws {
        for taken in [false, true] {
            rename(taken: taken)
            try placed()
            core.terminals = [terminal("old-box/t2", "fx-dev", ["crew.hub.server": core.coreID])]
            XCTAssertEqual(try move(to: .init(machine: "old-box", root: "/home/ci/fx/")), .renamed(hosts))
            XCTAssertEqual(hosts.machines, ["old-box": .init(role: "fx-dev", root: "/home/ci/fx", session: "crew-test", core: "core-box")])
            XCTAssertEqual(recorded, conversation)
            // Another folder there is a move, and the names of another session's core are its own.
            try placed()
            assertRefused("fx-dev has a terminal on build-box, now called old-box. Close it there before you move it.", to: .init(machine: "old-box", root: "/srv/fx"))
            try placed(session: "a")
            assertRefused("fx-dev was started from session a; move it from there or stop it first", to: .init(machine: "old-box", root: "/home/ci/fx"))
        }
        XCTAssertEqual(core.callsTo("machine.exec").filter { $0.params["on"] as? String == "build-box" }.count, 0)
    }

    func testAMachineHoldsOneRoleWhateverItIsCalled() throws {
        rename(taken: false)
        try write(CrewHosts().placing(role: "fx-ops", on: "build-box", root: "/srv/a", session: "crew-test", core: "core-box"))
        XCTAssertThrowsError(try move(from: nil, to: .init(machine: "old-box", root: "/srv/fx"))) {
            XCTAssertEqual($0 as? CrewHosts.Failure, .machineTaken(machine: "old-box", role: "fx-ops"))
        }
    }

    // MARK: The machine it goes to

    /// The notes of the launch go with the first move, so what tells of an old copy there is that the person once let the crew run on that machine.
    func testAPlaceThatDoesNotAnswerIsSaidWhenAnOldCopyMayBeThere() throws {
        let copy = "other-box could not be checked, and a role of this crew was allowed to run there before: if an old copy of fx-dev still runs there, "
            + "it is fx-dev again, with its old conversation, once other-box answers"
        func go(_ allowed: Bool, from machine: String?) throws -> [String] {
            if machine == nil { try? FileManager.default.removeItem(atPath: common + "/" + CrewHosts.file) } else { try placed() }
            guard case .saved(_, let warnings) = try Change.save("fx-dev", from: machine, to: there, root: root, session: "crew-test", core: .asking(connection, limit: 5),
                                                                 wasAllowed: { machine, _ in allowed && machine == "other-box" }, stateDirectory: sessions, lockWait: 1) else { return ["not moved"] }
            return warnings
        }
        for machine in ["build-box", nil] {
            let own = machine == nil ? [] : [access]
            core.unreachableMachines = ["other-box"]
            XCTAssertEqual(try go(true, from: machine), own + [copy])
            XCTAssertEqual(try go(false, from: machine), own, "a first place there needs no warning")
            core.unreachableMachines = []
            XCTAssertEqual(try go(true, from: machine), own)
        }
        core.terminalsAnswer["other-box"] = (0, #"{"terminals":[{"address":"t7","state":"live"}]}"#, "")
        XCTAssertThrowsError(try go(true, from: "build-box")) {
            XCTAssertEqual($0.localizedDescription, "other-box has a terminal of this crew that this core did not list. Close it on other-box before you place fx-dev there.")
        }
        core.terminals = [terminal("other-box/t4", "fx-dev", ["crew.hub.server": "core-z"])]
        assertRefused("Another herdr-core started fx-dev on other-box (it may be on another Mac). Stop it on other-box before you place fx-dev there.", to: there)
    }

    /// Both machines hang: core and they have one limit, and a machine that hangs takes nothing from the other's time.
    func testTheTwoMachinesAreAskedAtOnceWithinOneLimit() throws {
        try placed()
        core.holdReplyIf = { $0.method == "machine.exec" }
        defer { core.update { $0.holdReplyIf = nil } }
        let began = ProcessInfo.processInfo.systemUptime
        guard case .unanswered = try Change.save("fx-dev", from: "build-box", to: there, root: root, session: "crew-test", core: .asking(connection, limit: 1),
                                                 wasAllowed: { _, _ in true }, stateDirectory: sessions, lockWait: 1) else { return XCTFail("moved") }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 1.9)
        XCTAssertEqual(Set(core.callsTo("machine.exec").compactMap { $0.params["on"] as? String }), ["build-box", "other-box"])
    }

    /// Core and the machines have one limit in all: what the list of machines took is not given again to the machines.
    func testAListThatIsSlowTakesFromTheTimeOfTheMachines() throws {
        try placed()
        let machines = core.machines
        core.overrides["machine.list"] = { _ in Thread.sleep(forTimeInterval: 1.2); return ["machines": machines.map { ["id": "core-of-\($0["name"] ?? "")"].merging($0) { $1 } }] }
        core.holdReplyIf = { $0.method == "machine.exec" }
        defer { core.update { $0.holdReplyIf = nil } }
        let began = ProcessInfo.processInfo.systemUptime
        guard case .unanswered(let unanswered) = try Change.save("fx-dev", from: "build-box", to: there, root: root, session: "crew-test", core: .asking(connection, limit: 2),
                                                                 stateDirectory: sessions, lockWait: 1) else { return XCTFail("moved") }
        XCTAssertEqual(unanswered.why, .silent, "the list was read, and the machine asked")
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 2.9)
    }

    // MARK: What the app decides

    /// `placeCrewRole` only adds the connection: the project of a worktree, and what the person let run on a machine before.
    func testTheAppsMoveFindsTheProjectAndWhatWasAccepted() throws {
        try sandbox.sh("cd repo && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x && git worktree add -q ../tree")
        let runtime = URL(fileURLWithPath: sandbox.path("runtime"))
        try CrewHostsAcceptance.files(in: CrewHostsAcceptance.directory(in: runtime)).record(CrewRoot.crewID(root: root), [.init(machine: "other-box", hub: "fx-lead", text: "x")])
        func save(_ accepted: Change.Unanswered?, cancelled: Bool = false) throws -> Change.Outcome {
            try Change.save("fx-dev", from: "build-box", to: there, accepted: accepted, in: sandbox.path("tree"), session: "crew-test", connection: connection,
                            runtimeRoot: runtime, stateDirectory: sessions, isCancelled: { cancelled })
        }
        try placed()
        core.unreachableMachines = ["build-box", "other-box"]
        guard case .unanswered(let unanswered) = try save(nil) else { return XCTFail("moved") }
        XCTAssertThrowsError(try save(unanswered, cancelled: true)) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(hosts.machine(of: "fx-dev"), "build-box")
        guard case .saved(let saved, let warnings) = try save(unanswered) else { return XCTFail("not moved") }
        XCTAssertEqual(saved, hosts)
        XCTAssertEqual(hosts.machine(of: "fx-dev"), "other-box")
        XCTAssertEqual(warnings.count, 2, "\(warnings)")
    }

    func testAMoveHoldsTheProjectsLockAndACancelStopsItUntilTheEnd() throws {
        try placed()
        let before = hosts, lock = try CrewProjectLock(commonDirectory: common, wait: 1)
        XCTAssertThrowsError(try move(to: there), "a start, a save or another move has it")
        XCTAssertEqual(core.callsTo("terminal.list").count, 0)
        lock.release()
        _ = try move(to: there) { XCTAssertThrowsError(try CrewProjectLock(commonDirectory: self.common, wait: 0.2), "held while it writes") }
        // Pressed while the machine is asked.
        try placed()
        let asked = core.callsTo("machine.exec").count
        XCTAssertThrowsError(try Change.save("fx-dev", from: "build-box", to: there, root: root, session: "crew-test", core: .asking(connection, limit: 5),
                                             stateDirectory: sessions, lockWait: 1, isCancelled: { self.core.callsTo("machine.exec").count > asked })) {
            XCTAssertTrue($0 is CancellationError, "\($0)")
        }
        XCTAssertEqual(hosts, before)
        XCTAssertEqual(recorded, conversation)
    }

    /// Whatever the machine that has the name now says of the role, the old one said nothing.
    func testAnotherMachineOfThatNameDoesNotAnswerForTheOldOne() throws {
        for terminals in [[], [terminal("build-box/t2")], [terminal("build-box/t2", "fx-dev", ["crew.hub.server": "core-z"])]] {
            try placed()
            core.machines[0]["id"] = "core-new"
            core.terminals = terminals
            guard case .unanswered(let unanswered) = try move(to: there) else { return XCTFail("moved") }
            XCTAssertEqual(unanswered.why, .anotherMachine)
            guard case .saved = try move(to: there, accepted: unanswered) else { return XCTFail("not moved") }
        }
        XCTAssertEqual(core.callsTo("machine.exec").count, 0, "it is not asked")
        // Placed again under the same name and folder, on the new machine: what the old launch noted goes.
        try placed()
        core.terminals = []
        let same = Change.Place(machine: "build-box", root: "/home/ci/fx")
        guard case .unanswered(let unanswered) = try move(to: same) else { return XCTFail("moved") }
        guard case .saved = try move(to: same, accepted: unanswered) else { return XCTFail("not moved") }
        XCTAssertEqual(hosts.placement(on: "build-box"), .init(role: "fx-dev", root: "/home/ci/fx", session: nil))
        XCTAssertNil(recorded)
    }

    /// What was accepted is one situation: the machine is asked again, and its answer comes first.
    func testAnAcceptanceIsNoAnswer() throws {
        try placed()
        core.unreachableMachines = ["build-box"]
        guard case .unanswered(let silent) = try move(to: there) else { return XCTFail("moved") }
        core.unreachableMachines = []
        core.terminals = [terminal("build-box/t2")]
        assertRefused("fx-dev has a terminal on build-box. Close it there before you move it.", to: there, accepted: silent)
        // Nobody would see the old copy now, which is not what the person read.
        core.terminals = []
        core.machines.removeFirst()
        guard case .unanswered(let gone) = try move(to: there, accepted: silent) else { return XCTFail("moved") }
        XCTAssertFalse(gone.canBeSeen)
        XCTAssertEqual(recorded, conversation)
    }

    func testAMachineThatDoesNotAnswerKeepsTheFolderOfItsRole() throws {
        try placed()
        core.unreachableMachines = ["build-box"]
        assertRefused("build-box doesn't answer, so wooloo can't tell whether fx-dev still runs there. Its folder can't be changed until build-box answers.",
                      to: .init(machine: "build-box", root: "/srv/fx"))
    }

    /// It is this core that said nothing, and not the machine.
    func testAListOfMachinesThatCannotBeReadIsNoSilenceOfTheMachine() throws {
        try placed()
        core.overrides["machine.list"] = { _ in ["machines": 5] }
        assertRefused("wooloo could not read the machines of herdr-core, so build-box can't be asked whether fx-dev runs there. Try again.", to: there)
        // Nothing would change, unless the name leads to another machine now.
        assertRefused("wooloo could not read the machines of herdr-core, so nothing was changed. Try again.", to: .init(machine: "build-box", root: "/home/ci/fx"))
    }

    func testAMachineThatHangsIsWaitedForNoLongerThanTheLimit() throws {
        try placed()
        core.holdReplyIf = { $0.method == "machine.exec" }
        defer { core.update { $0.holdReplyIf = nil } }
        let began = ProcessInfo.processInfo.systemUptime
        guard case .unanswered(let unanswered) = try move(to: there, limit: 0.5) else { return XCTFail("moved") }
        XCTAssertEqual(unanswered.why, .silent)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 3)
    }

    // MARK: What stops between the two files

    /// wooloo can end between the two writes: the role is then where it was, and the old conversation is nowhere to be resumed from.
    func testTheConversationIsForgottenBeforeTheRoleIsMoved() throws {
        try placed()
        let before = hosts
        _ = try move(to: there) {
            XCTAssertNil(self.recorded)
            XCTAssertEqual(self.hosts, before)
        }
        XCTAssertEqual(hosts.machine(of: "fx-dev"), "other-box")
        // A move that fails there leaves everything as it was.
        try placed()
        struct Full: Error {}
        XCTAssertThrowsError(try move(to: there) { throw Full() }) { XCTAssertTrue($0 is Full) }
        XCTAssertEqual(hosts, before)
        XCTAssertEqual(recorded, conversation)
    }

    // MARK: Where a role cannot go

    func testWhatCannotBePlacedIsRefused() throws {
        try manifest("""
        [[roles]]
        name = "fx-qa"
        prompt = "Test."
        worktree = true
        [worktrees]
        dir = ".worktrees"
        base = "origin/main"
        """)
        try placed()
        assertRefused("fx-lead is the crew's hub, the lead the remote roles call back to; it runs on this Mac, not on other-box.", "fx-lead", from: nil, to: there)
        assertRefused("fx-qa uses a worktree; roles on another machine can't use one yet: set worktree = false or keep it on this Mac.", "fx-qa", from: nil, to: there)
        assertRefused("The crew has no role fx-ops.", "fx-ops", from: nil, to: there)
        assertRefused("fx-dev was moved meanwhile: it is on build-box now. Nothing was changed.", from: "other-box", to: nil)
        assertRefused("fx-dev was moved meanwhile: it is on build-box now. Nothing was changed.", from: nil, to: there)
        core.terminals = [terminal("other-box/t4")]
        assertRefused("other-box has a terminal that says it is fx-dev (other-box/t4). Close it there before you place fx-dev on other-box.", to: there)
        core.terminals = []
        try write(hosts.placing(role: "fx-ops", on: "other-box", root: "/srv/a"))
        XCTAssertThrowsError(try move(to: there)) { XCTAssertEqual($0 as? CrewHosts.Failure, .machineTaken(machine: "other-box", role: "fx-ops")) }
        XCTAssertEqual(recorded, conversation)
        // One that the crew no longer has can only be taken off.
        XCTAssertEqual(try move("fx-ops", from: "other-box", to: nil), .saved(hosts, warnings: []))
        XCTAssertEqual(hosts.machines.keys.sorted(), ["build-box"])
        try "{".write(toFile: common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try move(to: there)) { XCTAssertTrue($0 is CrewHostsStore.Unreadable) }
    }

    /// With no hub in the file the first role of this Mac is it, and the one that comes back would be before it: the machines have access to the other.
    func testAMoveDoesNotChangeWhichRoleIsTheHub() throws {
        let hosts = try CrewHosts().placing(role: "fx-lead", on: "build-box", root: "/srv/a").placing(role: "fx-qa", on: "other-box", root: "/srv/a")
        let names = ["fx-lead", "fx-dev", "fx-qa"]
        XCTAssertEqual(hosts.hubRole(writer: "fx-lead", roles: names), "fx-dev")
        let back = try Change.placing("fx-lead", in: nil, over: hosts, hub: "fx-dev", writer: "fx-lead", names: names)
        XCTAssertEqual(back.hubRole(writer: "fx-lead", roles: names), "fx-dev")
        XCTAssertNil(try Change.placing("fx-qa", in: nil, over: hosts, hub: "fx-dev", writer: "fx-lead", names: names).hub, "nothing to say")
        let last = try Change.placing("fx-qa", in: nil, over: hosts.removing(role: "fx-lead"), hub: "fx-dev", writer: "fx-lead", names: names)
        XCTAssertNil(last.hub, "no machine is left")
    }
}
