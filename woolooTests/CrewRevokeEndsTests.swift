import XCTest
@testable import wooloo

/// What a Revoke ends, from what this Mac's core has (`openspec/changes/crew-remote-hosts/design.md`, H9).
final class CrewRevokeEndsTests: XCTestCase {
    private let crew = "crew-1"

    private func terminal(_ address: String, _ role: String? = nil, marked: Bool = false, state: String = "live", made: UInt64? = 100,
                          project: String? = "crew-1") -> CrewPlanTerminal {
        var labels: [String: String] = [:]
        if let project { labels["crew.project"] = project }
        if let role { labels["crew.tab"] = role }
        if marked { labels["crew.remote"] = "1" }
        return CrewPlanTerminal(address: address, state: state, labels: labels, createdMs: made)
    }

    private func ends(_ terminals: [CrewPlanTerminal], role: String? = "lead") -> CrewRevokeEnds {
        CrewRevokeEnds(terminals: terminals, crew: crew, hubRole: role, core: "core-1")
    }

    func testItNamesTheHubsAndTheirRecordsAndGoesThereAndBackAsText() throws {
        let made = ends([terminal("t1", "lead", marked: true), terminal("t2", "dev"), terminal("t3", "lead", state: "finished"),
                         terminal("t12", "dev", state: "finished"), terminal("build-box/t99", "dev"), terminal("t4", "lead", marked: true, project: "crew-2")])
        XCTAssertEqual(made.hubs, [.init(address: "t1", createdMs: 100)])
        XCTAssertEqual(made.records, [.init(address: "t3", createdMs: 100)])
        XCTAssertEqual([made.core, made.crew], ["core-1", "crew-1"])
        XCTAssertEqual(made.highest, 12, "finished terminals count, and a machine's do not")
        XCTAssertEqual(CrewRevokeEnds(confirmation: made.confirmation), made)
        for text in [nil, "", "x", "{}"] { XCTAssertNil(CrewRevokeEnds(confirmation: text), text ?? "nil") }
        XCTAssertTrue(ends([terminal("t2", "dev")]).isEmpty)
        XCTAssertFalse(ends([terminal("t3", marked: true, state: "finished")]).isEmpty, "a record alone may hold access")
    }

    /// Whoever types in the hub can take off or change any label of it, and break the files.
    func testWhatWasConfirmedEndsWhateverItsLabelsAndTheFilesSay() {
        let confirmed = ends([terminal("t1", "lead", marked: true), terminal("t2", "dev")])
        for (what, now) in [("as it was", terminal("t1", "lead", marked: true)), ("no mark", terminal("t1", "lead")),
                            ("another role's", terminal("t1", "dev")), ("another crew's", terminal("t1", "lead", project: "crew-2")),
                            ("nobody's", terminal("t1", project: nil)), ("no time", terminal("t1", "lead", made: nil))] {
            for role in ["lead", "dev", nil] {
                XCTAssertEqual(confirmed.found(in: [now, terminal("t2", "dev")], roleNow: role), .init(confirmed: ["t1"]), "\(what), \(role ?? "nil")")
            }
        }
        XCTAssertEqual(confirmed.found(in: [terminal("t1", project: nil).ended], roleNow: nil), .init(records: ["t1"]), "it ended by itself")
        XCTAssertEqual(confirmed.found(in: [], roleNow: "lead"), .init(gone: ["t1"]))
        // Core lost its records and counts from the start again: this t1 is another terminal.
        XCTAssertEqual(confirmed.found(in: [terminal("t1", "lead", made: 200)], roleNow: "lead"), .init(gone: ["t1"]))
    }

    /// Core lets the labels of a finished terminal be changed too, and it is the record that a machine still reads.
    func testAConfirmedRecordIsRemovedWhateverItsLabelsSayNow() {
        let confirmed = ends([terminal("t1", "lead", marked: true), terminal("t3", "lead", state: "finished")])
        for (what, now) in [("as it was", terminal("t3", "lead", state: "finished")), ("another role's", terminal("t3", "dev", state: "finished")),
                            ("another crew's", terminal("t3", "lead", state: "finished", project: "crew-2")), ("nobody's", terminal("t3", state: "finished", project: nil))] {
            let found = confirmed.found(in: [now], roleNow: "lead")
            XCTAssertEqual(found, .init(records: ["t3"], gone: ["t1"]), what)
            XCTAssertFalse(found.isDone, what)
        }
        XCTAssertEqual(confirmed.found(in: [terminal("t3", project: nil)], roleNow: "lead"), .init(confirmed: ["t3"], gone: ["t1"]), "core started it again")
        XCTAssertEqual(confirmed.found(in: [terminal("t3", "dev", state: "finished", made: 200)], roleNow: "lead"), .init(gone: ["t1", "t3"]), "another terminal")
    }

    func testAHubMadeSinceIsEndedToo() {
        let confirmed = ends([terminal("t1", "lead", marked: true), terminal("t8", "dev", state: "finished")])
        func new(_ terminal: CrewPlanTerminal, roleNow: String? = "lead") -> [String] { confirmed.found(in: [terminal], roleNow: roleNow).new }
        XCTAssertEqual(new(terminal("t9", "lead", marked: true)), ["t9"])
        XCTAssertEqual(new(terminal("t10", "lead")), ["t10"], "a machine can take the mark off by typing in it")
        XCTAssertEqual(new(terminal("t9", "two", marked: true), roleNow: "two"), ["t9"], "a save made another role the hub's")
        XCTAssertEqual(new(terminal("t9", "two"), roleNow: "two"), [], "that role's ordinary terminal gave no access")
        XCTAssertEqual(new(terminal("t9", "dev")), [])
        XCTAssertEqual(new(terminal("t9", "lead", marked: true, project: "crew-2")), [], "another crew's hub on the same core")
        XCTAssertEqual(new(terminal("t9", "lead", marked: true, project: nil), roleNow: nil), [])
        XCTAssertEqual(confirmed.found(in: [terminal("build-box/t9", "lead", marked: true)], roleNow: "lead"), .init(gone: ["t1"]), "a machine's terminal is no hub")
    }

    /// By typing `hc label` in the hub a machine could mark the person's own shell.
    func testAnOlderTerminalThatIsMarkedSinceIsNamedAndNotEnded() {
        let before = [terminal("t1", "lead", marked: true), terminal("t2", project: nil), terminal("t3", "dev")]
        let confirmed = ends(before)
        let found = confirmed.found(in: [before[0], terminal("t2", marked: true), terminal("t3", "dev", marked: true)], roleNow: "lead")
        XCTAssertEqual(found, .init(confirmed: ["t1"], markedSince: ["t2", "t3"]))
        // An older terminal of the role that a save made the hub's is neither ended nor named.
        XCTAssertEqual(confirmed.found(in: before, roleNow: "dev"), .init(confirmed: ["t1"]))
    }

    func testTheRecordsOfBothRolesGoAndEachIsSaidOnce() {
        let confirmed = ends([terminal("t1", "lead", marked: true), terminal("t2", "lead", state: "finished"), terminal("t3", "lead", state: "finished")])
        let now = [terminal("t10", "two", state: "finished"), terminal("t2", "lead", marked: true, state: "finished"), terminal("t4", "dev", state: "finished"),
                   terminal("t5", "lead", state: "finished", project: "crew-2")]
        let found = confirmed.found(in: now, roleNow: "two")
        XCTAssertEqual(found.records, ["t2", "t10"])
        XCTAssertEqual(confirmed.found(in: [terminal("t2", "lead", state: "finished")], roleNow: "two").records, ["t2"], "the role as it was confirmed")
        XCTAssertEqual(found.gone, ["t1", "t3"])
        XCTAssertFalse(found.isDone)
        XCTAssertTrue(CrewRevokeEnds.Found(markedSince: ["t2"], gone: ["t1"]).isDone)
    }

    /// With a hosts file that cannot be read nothing says the hub's role: only the mark does.
    func testWithNoRoleOnlyAMarkedTerminalIsAHub() {
        let writer = terminal("t1", "lead"), record = terminal("t4", "lead", state: "finished")
        XCTAssertTrue(ends([writer, record], role: nil).isEmpty)
        XCTAssertEqual(ends([writer, terminal("t2", "two", marked: true)], role: nil).hubs.map(\.address), ["t2"])
        XCTAssertEqual(ends([writer], role: nil).found(in: [writer, terminal("t9", "lead"), terminal("t10")], roleNow: nil), .init())
    }

    func testTheNumberOfAnAddress() {
        for (address, number) in [("t1", 1), ("t012", 12)] { XCTAssertEqual(CrewRevokeEnds.number(of: address), number) }
        for address in ["", "t", "1", "tx", "t1x", "t-1", "t+1", "m/t1", "t٣", "t99999999999999999999"] { XCTAssertNil(CrewRevokeEnds.number(of: address), address) }
    }

    func testWhatCoreKnowsIsReadWithoutAskingAMachineAndLeavesNoChannelOpen() throws {
        let core = FakeCore()
        core.keepsFinished = true
        core.terminals = [CoreTerminal(address: "t1"), CoreTerminal(address: "t2", state: "finished"), CoreTerminal(address: "slow-box/t1")]
        core.slowMachines = ["slow-box"]
        let connection = CoreConnection(transport: core.connect())
        try connection.open(banner: nil)
        defer { connection.close() }
        XCTAssertEqual(try CrewPlanTerminal.known(on: connection).map(\.address), ["t1", "t2", "slow-box/t1"])
        XCTAssertEqual(core.calls.map(\.method).filter { $0 != "hello" }, ["events.subscribe"])
    }
}

private extension CrewPlanTerminal {
    var ended: CrewPlanTerminal {
        var copy = self
        copy.state = "finished"
        return copy
    }
}
