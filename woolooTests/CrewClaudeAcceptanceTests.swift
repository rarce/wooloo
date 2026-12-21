import XCTest
@testable import wooloo

/// The record on this Mac of the Claude options a person confirmed, and the check a start makes.
final class CrewClaudeAcceptanceTests: XCTestCase {
    private var base: URL!
    private let crew = "crew-0123456789abcdef"

    override func setUpWithError() throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-accept-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private var directory: URL { CrewClaudeAcceptance.directory(in: base) }
    private var registry: CrewClaudeAcceptance { .files(in: directory) }
    private var file: String { directory.appendingPathComponent("\(crew).json").path }

    /// Options for a one-role crew from the text of its file.
    private func options(_ text: String) throws -> CrewClaudeOptions {
        let manifestText = """
        version = 1
        [workspace]
        label = "fx"
        [board]
        tab = "fx-status"
        writer = "fx-lead"
        [[roles]]
        name = "fx-lead"
        prompt = "Lead."
        """
        guard case .success(let manifest) = CrewManifest.parse(text: manifestText, root: "/repo") else { throw XCTSkip("manifest") }
        let parsed = CrewClaudeOptions.parse(text, roleNames: ["fx-lead"])
        XCTAssertEqual(parsed.problems, [])
        return CrewClaudeOptions.make(parsed.source, manifest: manifest, canonical: { .init(path: CrewClaudeOptions.lexicalPath($0), complete: true) })
    }

    private let sensitive = "[claude]\npermission_mode = \"acceptEdits\""
    private let other = "[claude]\npermission_mode = \"auto\""

    // MARK: Files

    func testNothingIsAcceptedUntilItIsRecorded() throws {
        XCTAssertNil(registry.accepted(crew))
        try registry.record(crew, "/repo", "f1")
        XCTAssertEqual(registry.accepted(crew), "f1")
        try registry.record(crew, "/repo", "f2")
        XCTAssertEqual(registry.accepted(crew), "f2", "Only the latest is kept")
        XCTAssertNil(registry.accepted("crew-fedcba9876543210"), "Another crew has its own")
        try registry.clear(crew)
        XCTAssertNil(registry.accepted(crew))
        XCTAssertNoThrow(try registry.clear(crew), "Forgetting nothing is fine")
    }

    /// A restart relaunches what was started: no preview, and sensitive options only as accepted.
    func testARestartNeedsNoPreviewButSensitiveOptionsMustBeTheAcceptedOnes() throws {
        XCTAssertNoThrow(try registry.authorizeRestart(.none, crew: crew), "no options")
        // #502: a crew that sets no mode has wooloo's Auto, which is sensitive, so only a mode that relaxes nothing is "plain".
        let plain = try options("[claude]\npermission_mode = \"plan\"\ndisallowed_tools = [\"Bash\"]")
        XCTAssertFalse(plain.hasSensitive)
        XCTAssertNoThrow(try registry.authorizeRestart(plain, crew: crew), "options that set nothing sensitive restart as they are")
        let unset = try options("")
        XCTAssertTrue(unset.hasSensitive)
        XCTAssertThrowsError(try registry.authorizeRestart(unset, crew: crew), "the default Auto is confirmed once, before a restart too")
        try registry.record(crew, "/repo", try XCTUnwrap(unset.fingerprint))
        XCTAssertNoThrow(try registry.authorizeRestart(unset, crew: crew), "a crew that confirmed it at its start")
        try registry.clear(crew)
        let risky = try options(sensitive)
        XCTAssertThrowsError(try registry.authorizeRestart(risky, crew: crew)) {
            XCTAssertTrue($0.localizedDescription.contains("Press Bring Up and confirm them"), $0.localizedDescription)
        }
        try registry.record(crew, "/repo", try XCTUnwrap(risky.fingerprint))
        XCTAssertNoThrow(try registry.authorizeRestart(risky, crew: crew))
        XCTAssertThrowsError(try registry.authorizeRestart(try options(other), crew: crew), "another options than the accepted")
        XCTAssertEqual(registry.accepted(crew), risky.fingerprint, "a restart forgets and records nothing")
    }

    func testTheRecordIsPrivateAndSaysWhatWasAcceptedWhen() throws {
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        try CrewClaudeAcceptance.files(in: directory, now: { moment }).record(crew, "/repo", "f1")
        func mode(_ path: String) throws -> Int {
            try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        }
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try mode(directory.path), 0o700)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as? [String: Any])
        XCTAssertEqual(record["version"] as? Int, 1)
        XCTAssertEqual(record["root"] as? String, "/repo")
        XCTAssertEqual(record["fingerprint"] as? String, "f1")
        XCTAssertEqual(record["accepted"] as? String, "2027-01-15T08:00:00Z")
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(left, ["\(crew).json"], "No temporary file is left")
    }

    func testARecordThatCannotBeTrustedIsNoAcceptance() throws {
        try registry.record(crew, "/repo", "f1")
        for content in ["not json", "{\"version\":2,\"root\":\"/r\",\"fingerprint\":\"f1\",\"accepted\":\"x\"}",
                        "{\"version\":1}", String(repeating: "x", count: CrewClaudeAcceptance.maxBytes + 1)] {
            try content.write(toFile: file, atomically: true, encoding: .utf8)
            XCTAssertNil(registry.accepted(crew), content.prefix(20).description)
        }
        // A link in its place is not followed, nor a directory read.
        try? FileManager.default.removeItem(atPath: file)
        try "{\"version\":1,\"root\":\"/r\",\"fingerprint\":\"f1\",\"accepted\":\"x\"}"
            .write(toFile: base.appendingPathComponent("elsewhere.json").path, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: base.appendingPathComponent("elsewhere.json").path)
        XCTAssertNil(registry.accepted(crew))
        try FileManager.default.removeItem(atPath: file)
        try FileManager.default.createDirectory(atPath: file, withIntermediateDirectories: false)
        XCTAssertNil(registry.accepted(crew))
    }

    func testOnlyACrewIdBecomesAFileName() throws {
        for id in ["", "crew-", "../crew-1", "crew-1/../x", "crew-XYZ", "other-1234", "crew-" + String(repeating: "a", count: 40)] {
            XCTAssertFalse(CrewClaudeAcceptance.valid(crew: id), id)
            XCTAssertNil(registry.accepted(id))
            XCTAssertThrowsError(try registry.record(id, "/repo", "f1"), id)
            XCTAssertNoThrow(try registry.clear(id))
        }
        XCTAssertTrue(CrewClaudeAcceptance.valid(crew: crew))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "Nothing was made for a bad id")
    }

    func testARecordThatCannotBeWrittenIsAnError() throws {
        try "x".write(toFile: base.appendingPathComponent("crew").path, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try registry.record(crew, "/repo", "f1")) { error in
            XCTAssertTrue(error.localizedDescription.hasPrefix("Could not record the confirmation of the Claude options"))
        }
        XCTAssertNil(registry.accepted(crew))
    }

    // MARK: The check a start makes

    private func authorize(_ options: CrewClaudeOptions, confirmed: String? = nil, preview: String? = "token") throws {
        try registry.authorize(options, crew: crew, root: "/repo", confirmed: confirmed, preview: preview)
    }

    func testACrewWithNoClaudeRoleHasNoOptionsAndForgetsWhatWasAccepted() throws {
        try registry.record(crew, "/repo", "f1")
        try authorize(.none, preview: nil)
        XCTAssertNil(registry.accepted(crew))
    }

    /// #502: a crew that sets no mode starts in wooloo's Auto, and Auto is confirmed like any option that relaxes asking.
    func testACrewThatSetsNoModeIsAskedOnceAboutWoolooDefault() throws {
        let unset = try options("")
        let fingerprint = try XCTUnwrap(unset.fingerprint)
        XCTAssertTrue(unset.hasSensitive)
        XCTAssertThrowsError(try authorize(unset)) { error in
            XCTAssertTrue("\(error)".hasPrefix("The Claude options of this crew need your confirmation before it starts."), "\(error)")
        }
        XCTAssertThrowsError(try authorize(unset, preview: nil))
        try authorize(unset, confirmed: fingerprint)
        XCTAssertEqual(registry.accepted(crew), fingerprint)
        try authorize(unset)
        // Asking for Auto by name is the same start: already accepted.
        try authorize(try options("[claude]\npermission_mode = \"auto\""))
        // Going back to Claude's default forgets it, so returning to wooloo's asks again.
        try authorize(try options("[claude]\npermission_mode = \"default\""))
        XCTAssertNil(registry.accepted(crew))
        XCTAssertThrowsError(try authorize(unset))
    }

    func testOptionsThatRelaxNothingStartWithoutAskingButNeedAPlan() throws {
        let calm = try options("[claude]\npermission_mode = \"plan\"")
        XCTAssertNotNil(calm.fingerprint)
        XCTAssertThrowsError(try authorize(calm, preview: nil)) { error in
            XCTAssertEqual("\(error)", "Preview the crew before starting it: its Claude options are part of the plan.")
        }
        try registry.record(crew, "/repo", "f1")
        try authorize(calm)
        XCTAssertNil(registry.accepted(crew), "Nothing sensitive is left to remember")
    }

    func testSensitiveOptionsNeedTheConfirmationOfTheseExactOptions() throws {
        let options = try options(sensitive)
        let fingerprint = try XCTUnwrap(options.fingerprint)
        XCTAssertThrowsError(try authorize(options)) { error in
            XCTAssertTrue("\(error)".hasPrefix("The Claude options of this crew need your confirmation before it starts."), "\(error)")
        }
        XCTAssertThrowsError(try authorize(options, confirmed: "not the fingerprint"))
        XCTAssertNil(registry.accepted(crew), "A refused start records nothing")
        XCTAssertThrowsError(try authorize(options, confirmed: fingerprint, preview: nil), "Without a plan there is nothing confirmed")
        try authorize(options, confirmed: fingerprint)
        XCTAssertEqual(registry.accepted(crew), fingerprint)
        // Accepted once, they start again as they are.
        try authorize(options)
    }

    func testChangingTheOptionsAsksAgainAndSoDoesReturningToThem() throws {
        let first = try options(sensitive)
        try authorize(first, confirmed: first.fingerprint)
        let changed = try options(other)
        XCTAssertThrowsError(try authorize(changed), "Another mode")
        XCTAssertThrowsError(try authorize(changed, confirmed: first.fingerprint), "The confirmation was of the old options")
        try authorize(changed, confirmed: changed.fingerprint)
        XCTAssertThrowsError(try authorize(first), "Back to the first: only the latest is accepted")

        let more = try options(other + "\nallowed_tools = [\"Edit\"]")
        XCTAssertThrowsError(try authorize(more))
        try authorize(more, confirmed: more.fingerprint)
        // Dropping to options that relax nothing, then back, asks again.
        try authorize(try options("[claude]\npermission_mode = \"plan\""))
        XCTAssertNil(registry.accepted(crew))
        XCTAssertThrowsError(try authorize(more))
    }

    func testAConfirmationDoesNotCarryToAnotherCrew() throws {
        let options = try options(sensitive)
        try authorize(options, confirmed: options.fingerprint)
        XCTAssertThrowsError(try registry.authorize(options, crew: "crew-fedcba9876543210", root: "/other",
                                                    confirmed: nil, preview: "token"))
    }

    func testAnUnwritableRecordRefusesTheStart() throws {
        let options = try options(sensitive)
        try "x".write(toFile: base.appendingPathComponent("crew").path, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try authorize(options, confirmed: options.fingerprint))
    }
}
