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
        CrewHostsConsent.accepting(CrewHostsConsent.request(machine: machine, hub: hub))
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

    func testTheAcceptedWordsDecideWhetherAStartAsksAgain() throws {
        let store = CrewHostsAcceptance.files(in: directory)
        try store.record(crew, [answer("build-box")])
        let accepted = store.accepted(crew)
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: ["build-box"], hub: "lead", accepted: accepted), [])
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: ["build-box"], hub: "other", accepted: accepted).count, 1)
        let changed = [CrewHostsConsent.Accepted(machine: "build-box", hub: "lead", text: "older words")]
        XCTAssertEqual(CrewRemoteLaunch.consents(starting: ["build-box"], hub: "lead", accepted: changed).count, 1, "Other words ask again")
    }
}
