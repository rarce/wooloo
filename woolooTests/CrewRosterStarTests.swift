import XCTest
@testable import wooloo

/// Where the roles run, as the Crew tab says it (`CrewRosterStar`).
final class CrewRosterStarTests: XCTestCase {
    private let crew = "/work/review", here = CrewRemotePlan.Here(core: "core-1", session: "main")
    private let box = CrewMachines.Machine(name: "build-box", state: "connected", version: "0.1.23", id: "box-1")

    private func hosts(session: String? = "main", core: String? = "box-1") throws -> CrewHosts {
        var hosts = try CrewHosts().placing(role: "dev", on: "build-box", root: "/srv/review")
        if let session, let core { hosts = try hosts.launched(XCTUnwrap(hosts.placement(on: "build-box")), on: "build-box", by: session, core: core) }
        return hosts
    }

    private func lead(_ address: String = "t1", core: String = "aaaa", state: String = "live", front: UInt64? = 20, argv: [String]? = ["claude"]) -> CrewPlanTerminal {
        CrewPlanTerminal(address: address, state: state, labels: ["crew.project": crew, "crew.tab": "lead", "crew.core": core, "crew.remote": "1"], pid: 10,
                         foreground: front.map { .init(pid: $0, argv: argv) })
    }

    private func dev(_ address: String = "build-box/t2", hub: String = "t1", hubCore: String = "aaaa", server: String? = "core-1",
                     session: String = "main") -> CrewPlanTerminal {
        var labels = ["crew.project": crew, "crew.tab": "dev", "crew.core": "bbbb", "crew.hub": hub, "crew.hub.core": hubCore, "crew.hub.session": session]
        labels["crew.hub.server"] = server
        return CrewPlanTerminal(address: address, labels: labels)
    }

    private func star(_ terminals: [CrewPlanTerminal], hosts: CrewHosts? = nil, machines: [CrewMachines.Machine]?? = nil) throws -> CrewRosterStar {
        let listed: [CrewMachines.Machine]? = machines ?? [box], hosts = try hosts ?? self.hosts()
        return CrewRosterStar.read(roles: ["lead", "dev"], writer: "lead", crew: crew, hosts: .hosts(hosts), terminals: terminals, here: here, machines: { listed })
    }

    func testACrewOfThisMacHasNoPlacesAndAsksForNoMachines() {
        for loaded in [CrewHostsFile.Loaded.missing, .hosts(CrewHosts())] {
            let star = CrewRosterStar.read(roles: ["lead", "dev"], writer: "lead", crew: crew, hosts: loaded, terminals: [lead()], here: here,
                                           machines: { XCTFail("core was asked for its machines"); return nil })
            XCTAssertEqual(star, CrewRosterStar())
        }
    }

    func testARoleThatReachesTheHubSaysOnlyItsMachine() throws {
        let place = try XCTUnwrap(star([lead(), dev()]).places["dev"])
        XCTAssertEqual(place, .init(machine: "build-box", address: "build-box/t2", openCommand: "env -u HC_SOCKET HC_SESSION=main hc attach build-box/t2", canRestart: true))
        XCTAssertNil(try star([lead(), dev()]).places["lead"])
        XCTAssertNil(try star([lead(front: nil), dev()]).places["dev"]?.line, "a list that says nothing of what is in front is no warning")
    }

    func testARoleThatCannotReachTheHubSaysWhy() throws {
        func line(_ terminals: [CrewPlanTerminal]) throws -> String? {
            let place = try star(terminals).places["dev"]
            XCTAssertEqual(place?.isWarning, place?.line != nil)
            // What the restart itself would refuse isn't offered; a lead at a shell doesn't stand in its way.
            XCTAssertEqual(place?.canRestart, place?.line?.contains("isn’t running Claude"))
            return place?.line
        }
        XCTAssertEqual(try line([lead("t5", core: "cccc"), dev()]), "lead has a new terminal since: start the crew again so that dev can reach it")
        XCTAssertEqual(try line([lead(state: "finished"), dev()]), "lead’s terminal was ended: start the crew again so that dev can reach it")
        XCTAssertEqual(try line([lead(core: "cccc"), dev()]), "lead has a new terminal since: start the crew again so that dev can reach it")
        XCTAssertEqual(try line([lead(front: 10, argv: ["zsh"]), dev()]), "lead isn’t running Claude (a shell is in front), so it gets no answer")
        XCTAssertEqual(try line([lead(), dev(server: "core-2")]), "Started by another herdr-core, which may be on another Mac")
        XCTAssertEqual(try line([lead(), dev(hub: "a/b")]), "Could not check whether it reaches lead")
    }

    /// The plan that resumes the role after `/exit` leaves it alone then, so its restart isn't offered. A list that says nothing of what is in front is still no warning.
    func testARestartIsNotOfferedWhenTheLeadsTerminalHasAnotherProgramOrCannotBeTold() throws {
        let editor = try XCTUnwrap(star([lead(argv: ["vim", "notes"]), dev()]).places["dev"])
        XCTAssertEqual(editor.line, "lead isn’t running Claude (vim is in front), so it gets no answer")
        XCTAssertFalse(editor.canRestart)
        let untold = try XCTUnwrap(star([lead(front: nil), dev()]).places["dev"])
        XCTAssertNil(untold.line)
        XCTAssertFalse(untold.canRestart)
        XCTAssertEqual(try star([lead(front: 10, argv: ["zsh"]), dev()]).places["dev"]?.canRestart, true)
    }

    /// The other machine writes what follows its name in an address, and the commands are pasted in a shell of this Mac.
    func testNoCommandHoldsWhatAMachineWroteAsAnAddress() throws {
        for id in ["t9; echo PWNED > /tmp/pwned #", "t9$(id)", "t9\nid", "t", "x9", "t9/t1", "../t9", ""] {
            let copy = try star([lead(), dev(), dev("old-box/" + id)]).copies["dev"]
            XCTAssertEqual(copy?.origin, .ours, id)
            XCTAssertNil(copy?.endCommand, id)
            let place = try star([lead(), dev("build-box/" + id)]).places["dev"]
            XCTAssertNil(place?.openCommand, id)
            XCTAssertNil(CrewMachines.command("kill", terminal: "old-box/" + id, session: "main"), id)
        }
        for address in ["old box/t9", "t9; id", "old-box", "/t9", ""] { XCTAssertNil(CrewMachines.advised("rm", terminal: address, session: "main"), address) }
        XCTAssertEqual(CrewMachines.advised("rm", terminal: "t9", session: "main"), "`env -u HC_SOCKET HC_SESSION=main hc rm t9`")
        XCTAssertEqual(CrewMachines.command("kill", terminal: "box~1a2b/t9", session: "main"), "env -u HC_SOCKET HC_SESSION=main hc kill box~1a2b/t9")
    }

    func testARoleWithNoTerminalInTheListIsNeverSaidToBeStopped() throws {
        func place(_ machines: [CrewMachines.Machine]?, _ hosts: CrewHosts? = nil) throws -> CrewRosterStar.Place {
            try XCTUnwrap(star([lead()], hosts: hosts, machines: .some(machines)).places["dev"])
        }
        XCTAssertEqual(try place([box]), .init(machine: "build-box", line: "No terminal seen on build-box"))
        XCTAssertEqual(try place([.init(name: "build-box", state: "down", id: "box-1")]),
                       .init(machine: "build-box", line: "build-box is not connected: it may still run there", isWarning: true))
        XCTAssertEqual(try place([.init(name: "build-box", state: "down")], hosts(session: nil)).line, "build-box is not connected", "it was never started there")
        XCTAssertEqual(try place([]).line, "build-box is not among herdr-core’s machines: it may still run there")
        XCTAssertEqual(try place([.init(name: "build-box", state: "connected", id: "box-2")]).line,
                       "build-box is now another machine, not the one where it was started")
        XCTAssertEqual(try place(nil).line, "Could not read herdr-core’s machines")
        let row = try XCTUnwrap(CrewRoster.rows(roles: ["dev"], writer: nil, terminals: [], board: nil, star: star([lead()])).first)
        XCTAssertEqual(row.notRunningLine, "No terminal seen on build-box")
        XCTAssertEqual(row.spokenState, "No terminal seen on build-box")
    }

    /// The warning that Move Anyway needs: also while the role runs in its new place, and when it came back to this Mac.
    func testAnOldCopyIsToldWithTheCommandThatEndsIt() throws {
        let old = dev("old-box/t7")
        let copy = CrewRosterStar.Copy(machine: "old-box", address: "old-box/t7", endCommand: "env -u HC_SOCKET HC_SESSION=main hc kill old-box/t7")
        XCTAssertEqual(try star([lead(), dev(), old]).copies, ["dev": copy])
        XCTAssertNil(try star([lead(), dev(), old]).places["dev"]?.line)
        XCTAssertEqual(try star([lead(), old]).copies, ["dev": copy])
        let home = CrewRosterStar.read(roles: ["lead", "dev"], writer: "lead", crew: crew, hosts: .missing, terminals: [lead(), old], here: here, machines: { nil })
        XCTAssertEqual(home, CrewRosterStar(copies: ["dev": copy]))
        XCTAssertEqual(try star([lead(), dev()]).copies, [:])
    }

    /// Only what this core is proved to have started is told to be ended: another Mac with the project at the same path has the same crew.
    func testTheCommandIsThereOnlyForACopyOfThisCore() throws {
        func copy(_ terminal: CrewPlanTerminal, machines: [CrewMachines.Machine]?? = nil, hosts: CrewHosts? = nil) throws -> CrewRosterStar.Copy? {
            let copy = try star([lead(), terminal], hosts: hosts, machines: machines).copies["dev"]
            XCTAssertEqual(copy?.endCommand != nil, copy?.origin == .ours)
            XCTAssertTrue(copy?.line.hasPrefix("old-box has a terminal that says it is this role too. ") ?? true)
            return copy
        }
        XCTAssertEqual(try copy(dev("old-box/t7", server: "core-2"))?.origin, .anotherCore)
        XCTAssertEqual(try copy(dev("old-box/t7", server: nil))?.origin, .unproved)
        XCTAssertEqual(try copy(dev("old-box/t7", server: nil, session: "other"))?.origin, .unproved)
        // With no list the machine may be the role's own, under another name; without a noted id the name is all there is.
        XCTAssertEqual(try copy(dev("old-box/t7"), machines: .some(nil))?.origin, .mayBeTheRole)
        XCTAssertEqual(try copy(dev("old-box/t7"), machines: .some(nil), hosts: hosts(session: nil))?.origin, .ours)
    }

    /// A machine is the id of its core: under another name it still runs the role, which is no copy, and the row says how to go on.
    func testARoleOnAMachineThatWasRenamedIsNoCopy() throws {
        let renamed = CrewMachines.Machine(name: "old-box", state: "connected", version: "0.1.23", id: "box-1")
        let said = "build-box is now called old-box: place dev on old-box, in the same folder, to go on with it"
        // Alone, or with another machine that has the old name and says it runs the role.
        for (machines, terminals) in [([renamed], [lead(), dev("old-box/t2")]),
                                      ([renamed, .init(name: "build-box", state: "connected", id: "box-2")], [lead(), dev(), dev("old-box/t2")])] {
            let star = try star(terminals, machines: machines)
            XCTAssertEqual(star.copies, [:])
            XCTAssertEqual(star.places["dev"], .init(machine: "build-box", address: "old-box/t2", openCommand: "env -u HC_SOCKET HC_SESSION=main hc attach old-box/t2",
                                                     line: said, isWarning: true))
        }
        // Another core's terminal there is not the role, and a machine that doesn't answer lists none.
        for terminals in [[lead(), dev("old-box/t2", server: "core-2")], [lead()]] {
            XCTAssertEqual(try star(terminals, machines: [renamed]).places["dev"], .init(machine: "build-box", line: said, isWarning: true))
        }
    }

    func testARoleWithATerminalHereAndOnItsMachineSaysSo() throws {
        let local = CrewPlanTerminal(address: "t9", labels: ["crew.project": crew, "crew.tab": "dev"])
        let place = try XCTUnwrap(star([lead(), dev(), local]).places["dev"])
        XCTAssertEqual(place.line, "It has a terminal on this Mac too (t9), and the crew places it on build-box: close one")
        XCTAssertTrue(place.isWarning)
    }

    func testABoardsWriterOnAMachineIsSaid() throws {
        func problem(_ writer: String?) throws -> String? {
            CrewRosterStar.read(roles: ["lead", "dev"], writer: writer, crew: crew, hosts: .hosts(try hosts()), terminals: [lead(), dev()], here: here,
                                machines: { [box] }).writerProblem
        }
        let said = "dev is the board's writer, but it runs on build-box and can't write it, so nobody does: choose a writer that runs on this Mac."
        XCTAssertEqual(try problem("dev"), said)
        XCTAssertNil(try problem("lead"))
        XCTAssertNil(try problem(nil))
        // What the board reads: the hosts file alone.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wooloo-writer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        XCTAssertNil(CrewRosterStar.writerProblem("dev", root: root.path))
        try hosts().encode().write(to: root.appendingPathComponent(".git/" + CrewHosts.file), atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewRosterStar.writerProblem("dev", root: root.path), said)
        XCTAssertNil(CrewRosterStar.writerProblem("lead", root: root.path))
    }

    func testAHostsFileThatCannotBeReadIsSaid() {
        let star = CrewRosterStar.read(roles: ["dev"], writer: nil, crew: crew, hosts: .unreadable, terminals: [dev()], here: here, machines: { nil })
        XCTAssertEqual(star, CrewRosterStar(problem: CrewRosterStar.unreadableHosts))
    }

    /// The row says "Checking build-box…" of a place with no line, not "Not running".
    func testWhereTheRolesArePlacedIsKnownWithoutCore() throws {
        let placed = CrewRosterStar.placed(roles: ["lead", "dev"], hosts: .hosts(try hosts()))
        XCTAssertEqual(placed.places, ["dev": .init(machine: "build-box")])
        XCTAssertEqual(placed.unread.places, ["dev": .init(machine: "build-box", line: "Could not be checked")])
        XCTAssertEqual(CrewRosterStar.placed(roles: ["dev"], hosts: .missing), CrewRosterStar())
        XCTAssertEqual(CrewRosterStar.placed(roles: ["dev"], hosts: .unreadable), CrewRosterStar(problem: CrewRosterStar.unreadableHosts))
    }

    func testAListThatCouldNotBeReadLeavesWhereTheRolesAre() throws {
        XCTAssertEqual(try star([lead(), dev()]).unread.places, ["dev": .init(machine: "build-box", line: "Could not be checked")])
    }
}
