import XCTest
@testable import wooloo

/// What the person accepted about roles on other machines, kept on this Mac (task 2.2's consent, `CrewHostsAcceptance`).
final class CrewHostsAcceptanceTests: XCTestCase {
    private var directory: URL!
    private let crew = "crew-00ff00ff00ff00ff"

    override func setUp() {
        super.setUp()
        directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-accept-\(UUID().uuidString.prefix(8))")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func answer(_ machine: String, hub: String = "lead") -> CrewHostsConsent.Accepted {
        CrewHostsConsent.accepting(CrewHostsConsent.request(machine: machine, hub: hub, core: "id-" + machine))
    }

    func testNothingIsAcceptedUntilTheyAccept() throws {
        let store = CrewHostsAcceptance.files(in: directory)
        XCTAssertEqual(store.accepted(crew), [])
        try store.record(crew, [answer("build-box")])
        XCTAssertEqual(store.accepted(crew), [answer("build-box")])
        XCTAssertEqual(CrewHostsAcceptance.files(in: directory).accepted(crew), [answer("build-box")], "It is kept on disk")
        XCTAssertEqual(store.accepted("crew-00ff00ff00ff0001"), [], "Another crew has its own")
    }

    func testAnAnswerForAMachineReplacesTheEarlierOneAndKeepsTheOthers() throws {
        let store = CrewHostsAcceptance.files(in: directory)
        try store.record(crew, [answer("build-box"), answer("gpu-box")])
        try store.record(crew, [answer("build-box", hub: "other")])
        XCTAssertEqual(Set(store.accepted(crew).map(\.machine)), ["build-box", "gpu-box"])
        XCTAssertEqual(store.accepted(crew).first { $0.machine == "build-box" }?.hub, "other")
    }

    func testTheRecordIsPrivateAndOnlyForACrewId() throws {
        let store = CrewHostsAcceptance.files(in: directory)
        try store.record(crew, [answer("build-box")])
        var status = stat()
        XCTAssertEqual(stat(directory.appendingPathComponent("\(crew).json").path, &status), 0)
        XCTAssertEqual(status.st_mode & 0o777, 0o600)
        XCTAssertThrowsError(try store.record("../escape", [answer("build-box")]))
        XCTAssertEqual(store.accepted("../escape"), [])
    }

    func testAFileThatIsNotTheFormatAcceptsNothing() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "{ not json".write(to: directory.appendingPathComponent("\(crew).json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewHostsAcceptance.files(in: directory).accepted(crew), [])
        try #"{"version":2,"accepted":[]}"#.write(to: directory.appendingPathComponent("\(crew).json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewHostsAcceptance.files(in: directory).accepted(crew), [])
        XCTAssertEqual(CrewHostsAcceptance.none.accepted(crew), [])
    }

    /// A record of before the id was kept is read, and counts for no machine.
    func testTheMachinesIdIsKept() throws {
        let store = CrewHostsAcceptance.files(in: directory), request = CrewHostsConsent.request(machine: "build-box", hub: "lead", core: "box-1")
        let before = CrewHostsConsent.accepting(CrewHostsConsent.request(machine: "build-box", hub: "lead"))
        try store.record(crew, [before])
        func asks(_ core: String?) -> Bool {
            CrewHostsConsent.required(at: .starting, machine: "build-box", hub: "lead", core: core, accepted: store.accepted(crew)) != nil
        }
        XCTAssertTrue(asks("box-1"))
        for unknown in [nil, ""] { XCTAssertTrue(asks(unknown), "a machine without an id is always asked about") }
        try store.record(crew, [CrewHostsConsent.accepting(request)])
        XCTAssertFalse(asks("box-1"))
        XCTAssertTrue(asks("box-2"), "another machine that has the name now")
    }

    func testTheAcceptedWordsDecideWhetherAStartAsksAgain() throws {
        let store = CrewHostsAcceptance.files(in: directory)
        try store.record(crew, [answer("build-box")])
        let accepted = store.accepted(crew)
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: ["build-box"], hub: "lead", cores: ["build-box": "id-build-box"], accepted: accepted), [])
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: ["build-box"], hub: "other", cores: ["build-box": "id-build-box"], accepted: accepted).count, 1)
        let changed = [CrewHostsConsent.Accepted(machine: "build-box", hub: "lead", text: "older words", core: "id-build-box")]
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: ["build-box"], hub: "lead", cores: ["build-box": "id-build-box"], accepted: changed).count, 1, "Other words ask again")
    }
}
