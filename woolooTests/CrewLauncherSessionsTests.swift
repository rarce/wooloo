import XCTest
@testable import wooloo

/// The writer of the recorded sessions (`sessions.rs` of herdr-crew 0.17.0) and the generalized
/// project lock it holds.
final class CrewLauncherSessionsTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    private func directory() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-sessions-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return try XCTUnwrap(realpath(url.path, nil).map { String(cString: $0) })
    }

    private func file(_ directory: String) -> String { directory + "/" + CrewPlanSessions.file }

    func testRecordsReplaceAndForgetSessions() throws {
        let common = try directory()
        XCTAssertEqual(CrewPlanSessions.read(path: file(common)), [:])
        try CrewPlanSessions.record(commonDirectory: common, name: "lead", agent: "claude", session: "0f3c-11")
        try CrewPlanSessions.record(commonDirectory: common, name: "dev", agent: "codex", session: "0123abcd")
        try CrewPlanSessions.record(commonDirectory: common, name: "lead", agent: "claude", session: "0f3c-22")
        let all = CrewPlanSessions.read(path: file(common))
        XCTAssertEqual(all, ["lead": .init(agent: "claude", session: "0f3c-22"), "dev": .init(agent: "codex", session: "0123abcd")])
        try CrewPlanSessions.forget(commonDirectory: common, name: "dev")
        XCTAssertEqual(CrewPlanSessions.read(path: file(common)).keys.sorted(), ["lead"])
        // Forgetting what is not there writes nothing.
        let before = try Data(contentsOf: URL(fileURLWithPath: file(common)))
        try CrewPlanSessions.forget(commonDirectory: common, name: "nobody")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file(common))), before)
    }

    func testTheFileIsWrittenAsSerdeWritesIt() throws {
        let common = try directory()
        try CrewPlanSessions.record(commonDirectory: common, name: "b-dev", agent: "claude", session: "s-2")
        try CrewPlanSessions.record(commonDirectory: common, name: "a-lead", agent: "claude", session: "s-1")
        XCTAssertEqual(try String(contentsOfFile: file(common), encoding: .utf8), """
        {
          "version": 1,
          "sessions": {
            "a-lead": {
              "agent": "claude",
              "session": "s-1"
            },
            "b-dev": {
              "agent": "claude",
              "session": "s-2"
            }
          }
        }

        """)
        XCTAssertEqual(CrewPlanSessions.encode([:]), "{\n  \"version\": 1,\n  \"sessions\": {}\n}\n")
        // No temporary file is left behind.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: common).sorted(),
                       [CrewPlanSessions.file, CrewPlanSessions.lockFile])
    }

    func testNothingThatCouldBeTypedAsAnOptionOrBreakTheShellLineIsRecorded() throws {
        let common = try directory()
        for (name, agent, session) in [("lead", "claude", "-x"), ("lead", "claude", "a b"), ("../x", "claude", "abc"),
                                       ("lead", "vim", "abc"), ("", "claude", "abc"), ("lead", "claude", "")] {
            XCTAssertThrowsError(try CrewPlanSessions.record(commonDirectory: common, name: name, agent: agent, session: session),
                                 "\(name) \(agent) \(session)") {
                XCTAssertEqual($0.localizedDescription, "not a session to record: \(name) \(agent) \(session)")
            }
        }
        XCTAssertEqual(CrewPlanSessions.read(path: file(common)), [:])
    }

    func testARecordThatCannotBeReadIsReplaced() throws {
        let common = try directory()
        try "not json".write(toFile: file(common), atomically: true, encoding: .utf8)
        try CrewPlanSessions.record(commonDirectory: common, name: "lead", agent: "agy", session: "conv-1")
        XCTAssertEqual(CrewPlanSessions.read(path: file(common)), ["lead": .init(agent: "agy", session: "conv-1")])
        // So is one of another version, and one that is too large.
        try #"{"version":2,"sessions":{}}"#.write(toFile: file(common), atomically: true, encoding: .utf8)
        try CrewPlanSessions.record(commonDirectory: common, name: "lead", agent: "claude", session: "s")
        XCTAssertEqual(CrewPlanSessions.read(path: file(common)), ["lead": .init(agent: "claude", session: "s")])
        try String(repeating: " ", count: CrewPlanSessions.maxFile + 1).write(toFile: file(common), atomically: true, encoding: .utf8)
        try CrewPlanSessions.record(commonDirectory: common, name: "dev", agent: "claude", session: "t")
        XCTAssertEqual(CrewPlanSessions.read(path: file(common)), ["dev": .init(agent: "claude", session: "t")])
    }

    func testARecordThatIsNotARegularFileIsNotReplaced() throws {
        let common = try directory()
        try "elsewhere".write(toFile: common + "/elsewhere.json", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: file(common), withDestinationPath: common + "/elsewhere.json")
        XCTAssertThrowsError(try CrewPlanSessions.record(commonDirectory: common, name: "lead", agent: "claude", session: "s")) {
            XCTAssertEqual($0.localizedDescription, "\(file(common)) is not a regular file")
        }
        XCTAssertEqual(try String(contentsOfFile: common + "/elsewhere.json", encoding: .utf8), "elsewhere")
    }

    func testAWriterWaitsTwoSecondsForTheLockAndThenSaysItIsBusy() throws {
        let common = try directory()
        let held = try CrewProjectLock(commonDirectory: common, fileName: CrewPlanSessions.lockFile, wait: 1)
        defer { held.release() }
        let start = Date()
        XCTAssertThrowsError(try CrewPlanSessions.record(commonDirectory: common, name: "lead", agent: "claude", session: "s")) {
            XCTAssertEqual($0.localizedDescription, "the session record is busy")
        }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), CrewProjectLock.sessionsWait - 0.2)
        XCTAssertLessThan(Date().timeIntervalSince(start), CrewProjectLock.sessionsWait + 2)
        XCTAssertEqual(CrewPlanSessions.read(path: file(common)), [:])
        // The project's own lock is another file: held, it does not stop a record.
        held.release()
        let project = try CrewProjectLock(commonDirectory: common, wait: 1)
        defer { project.release() }
        XCTAssertNoThrow(try CrewPlanSessions.record(commonDirectory: common, name: "lead", agent: "claude", session: "s"))
    }

    func testASharedLockLetsOtherSharedHoldersInAndKeepsAnExclusiveOneOut() throws {
        let common = try directory()
        let first = try CrewProjectLock(commonDirectory: common, wait: 1, shared: true)
        let second = try CrewProjectLock(commonDirectory: common, wait: 1, shared: true)
        XCTAssertThrowsError(try CrewProjectLock(commonDirectory: common, wait: 0.2)) { XCTAssertEqual($0 as? CrewSaveError, .busy) }
        first.release()
        XCTAssertThrowsError(try CrewProjectLock(commonDirectory: common, wait: 0.2)) { XCTAssertEqual($0 as? CrewSaveError, .busy) }
        second.release()
        let exclusive = try CrewProjectLock(commonDirectory: common, wait: 0.2)
        XCTAssertThrowsError(try CrewProjectLock(commonDirectory: common, wait: 0.2, shared: true)) { XCTAssertEqual($0 as? CrewSaveError, .busy) }
        exclusive.release()
        // The lock's file name is the caller's; the default is herdr-crew's.
        XCTAssertTrue(FileManager.default.fileExists(atPath: common + "/" + CrewProjectLock.fileName))
        _ = try CrewProjectLock(commonDirectory: common, fileName: "other.lock", wait: 0.2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: common + "/other.lock"))
    }

    func testACancelledWaitStopsAtOnce() throws {
        let common = try directory()
        let held = try CrewProjectLock(commonDirectory: common, wait: 1)
        defer { held.release() }
        XCTAssertThrowsError(try CrewProjectLock(commonDirectory: common, wait: 30, isCancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
    }
}
