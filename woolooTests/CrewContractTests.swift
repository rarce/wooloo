import XCTest
@testable import wooloo

/// The Crew contract v1 (docs/crew-claude-nativo.md): what the pinned helper writes, labels and
/// types, recorded in woolooTests/Fixtures/Crew by scripts/crew-fixtures.py, and the fake core
/// the native port is tested against. `scripts/crew-fixtures.py --check` compares the fixtures
/// with the helper itself; these tests hold the Swift side to them.
final class CrewContractTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Crew")

    /// Labels every role terminal the helper starts carries; adoption depends on all of them.
    static let roleLabels: Set<String> = ["crew.core", "crew.project", "crew.tab", "crew.agent", "crew.kind",
                                         "crew.session", "herdr.space", "herdr.tab", "wooloo.space"]

    private struct Record {
        let name: String
        let args: [String]
        let exit: Int
        let stdout: Any
        let stderr: String
    }

    private func records(in scenario: String) throws -> [Record] {
        let directory = Self.fixtures.appendingPathComponent(scenario)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.first?.isNumber == true && $0.hasSuffix(".json") }.sorted()
        return try names.map { name in
            let value = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent(name)))
            let record = try XCTUnwrap(value as? [String: Any], name)
            return Record(name: name, args: record["args"] as? [String] ?? [], exit: record["exit"] as? Int ?? -1,
                          stdout: record["stdout"] ?? NSNull(), stderr: record["stderr"] as? String ?? "")
        }
    }

    private func json(_ path: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixtures.appendingPathComponent(path)))
    }

    private func reply(_ record: Record) throws -> CrewReply {
        let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(record.stdout as? [String: Any], record.name))
        return try JSONDecoder().decode(CrewReply.self, from: data)
    }

    func testEveryProtocolReplyDecodes() throws {
        let scenarios = try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path)
            .filter { !$0.hasSuffix(".md") }.sorted()
        XCTAssertEqual(scenarios, ["board", "edit", "edit-live", "inspect", "manifests", "new", "plan", "rejected", "save", "save-new",
                                   "skill", "start", "start-inline", "worktree"])
        var decoded = 0
        for scenario in scenarios {
            for record in try records(in: scenario) where record.args == ["wooloo-v1"] && record.exit == 0 {
                XCTAssertNoThrow(try reply(record), "\(scenario)/\(record.name)")
                decoded += 1
            }
        }
        XCTAssertGreaterThanOrEqual(decoded, 20)
    }

    func testRejectedManifestsAreReportedAndForeignAgentsOpenReadOnly() throws {
        for record in try records(in: "rejected") {
            if record.name.contains("read-only") {
                let reply = try reply(record)
                XCTAssertFalse(reply.supported)
                XCTAssertNotNil(reply.readOnlyReason)
            } else {
                XCTAssertEqual(record.exit, 1, record.name)
                XCTAssertTrue(record.stderr.contains("{ROOT}/.herdr/crew.toml"), record.name)
            }
        }
        let positioned = try records(in: "rejected").filter { $0.stderr.contains("crew.toml:") }.map(\.name)
        XCTAssertTrue(positioned.contains("01-unknown-key.json"), "Unknown keys carry their line and column")
    }

    func testStartedRolesCarryTheContractLabelsAndLaunchLine() throws {
        let terminals = try XCTUnwrap(json("start/terminals-after-start.json") as? [[String: Any]])
        XCTAssertEqual(terminals.count, 2)
        for terminal in terminals {
            let labels = try XCTUnwrap(terminal["labels"] as? [String: String])
            XCTAssertEqual(Set(labels.keys), Self.roleLabels)
            XCTAssertEqual(labels["crew.kind"], "claude")
            XCTAssertEqual(labels["crew.agent"], labels["crew.tab"])
            let role = try XCTUnwrap(labels["crew.tab"])
            let session = try XCTUnwrap(labels["crew.session"])
            let argv = try XCTUnwrap((terminal["foreground"] as? [String: Any])?["argv"] as? [String])
            XCTAssertEqual(Array(argv.prefix(5)), ["claude", "--session-id", session, "-n", "\(role)-\(session)"],
                           "Today's helper names each conversation after its role and id")
            XCTAssertEqual(Array(argv[5...6]), ["--append-system-prompt-file", "{ROOT}/.herdr/prompts/\(role).txt"])
            XCTAssertEqual(argv.last, "Confirm your role in one line and wait for instructions from fx-lead.",
                           "The start message is a positional argument, never typed later")
            let env = try XCTUnwrap(terminal["env"] as? [String])
            XCTAssertEqual(env.map { $0.components(separatedBy: "=")[0] },
                           ["CREW_HC_BIN", "HC_SESSION", "WOOLOO_CREW_INSTANCE", "CREW_HOST"])
            XCTAssertTrue(env.contains("WOOLOO_CREW_INSTANCE=\(labels["crew.core"] ?? "")"))
        }
        let dev = try XCTUnwrap(terminals.first { ($0["labels"] as? [String: String])?["crew.tab"] == "fx-dev" })
        let devArgv = (dev["foreground"] as? [String: Any])?["argv"] as? [String] ?? []
        XCTAssertEqual(Array(devArgv[7...12]), ["--model", "sonnet", "--effort", "high", "--fallback-model", "haiku"])
    }

    func testRecoveryResumesTheSameConversation() throws {
        let plan = try reply(records(in: "start").first { $0.name == "05-plan-lost.json" }!)
        XCTAssertEqual(plan.actions.map(\.action), ["running", "resume"])
        let terminals = try XCTUnwrap(json("start/terminals-after-recover.json") as? [[String: Any]])
        let dev = try XCTUnwrap(terminals.first { ($0["labels"] as? [String: String])?["crew.tab"] == "fx-dev" })
        let session = (dev["labels"] as? [String: String])?["crew.session"]
        let argv = (dev["foreground"] as? [String: Any])?["argv"] as? [String] ?? []
        XCTAssertEqual(Array(argv.prefix(3)), ["claude", "--resume", session ?? "-"])
        XCTAssertNotEqual(argv.last, "Confirm your role in one line and wait for instructions from fx-lead.",
                          "A resumed role gets no start message")
    }

    func testLegacyMessagingRepliesAndRefusals() throws {
        let records = try records(in: "start")
        let peer = try XCTUnwrap(records.first { $0.name == "07-peer.json" })
        let recipient = try XCTUnwrap((peer.stdout as? [String: Any])?["recipient"] as? [String: Any])
        XCTAssertEqual(Set(recipient.keys), ["address", "checkout", "conversation", "nativeName", "role", "token"])
        XCTAssertEqual(recipient["nativeName"] as? String, "fx-dev-\(recipient["conversation"] as? String ?? "")")
        let send = try XCTUnwrap(records.first { $0.name == "08-send.json" })
        XCTAssertEqual(send.exit, 0)
        XCTAssertNotNil((send.stdout as? [String: Any])?["messageId"])
        XCTAssertEqual(records.first { $0.name == "09-send-repeat.json" }?.exit, 1, "A repeated message is refused")
        XCTAssertEqual(records.first { $0.name == "11-peer-unbound.json" }?.exit, 1)
    }

    func testFakeCoreSplitsTheHelpersLaunchLinesAsTheShellDoes() throws {
        let calls = try String(contentsOf: Self.fixtures.appendingPathComponent("start/hc-calls-start.jsonl"), encoding: .utf8)
        let sends = try calls.split(separator: "\n").compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String]
        }.filter { $0.first == "send" }
        let terminals = try XCTUnwrap(json("start/terminals-after-start.json") as? [[String: Any]])
        XCTAssertEqual(sends.count, 2)
        for send in sends {
            let terminal = terminals.first { $0["address"] as? String == send[1] }
            let argv = (terminal?["foreground"] as? [String: Any])?["argv"] as? [String]
            XCTAssertEqual(FakeCore.shellWords(send[2]), argv)
        }
        XCTAssertEqual(FakeCore.shellWords(#"a 'b c' "d \"e\"" f\ g"#), ["a", "b c", #"d "e""#, "f g"])
    }

    func testFakeCoreSimulatesAnAgentLaunch() throws {
        let core = FakeCore()
        core.tracksShells = true
        core.lostConversations = ["gone"]
        let connection = CoreConnection(transport: core.connect())
        try connection.open()
        defer { connection.close() }
        let address = try connection.call("terminal.run", ["cwd": "/repo", "labels": ["crew.tab": "fx-lead"]],
                                          as: CoreTerminal.self).address
        /// The call's JSON-RPC result, or its error as `CoreProtocolError.remote`.
        @discardableResult func call(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
            let reply = try JSONSerialization.jsonObject(with: connection.callRaw(method, params)) as? [String: Any]
            if let error = reply?["error"] as? [String: Any] {
                throw CoreProtocolError.remote(kind: (error["data"] as? [String: Any])?["kind"] as? String,
                                               message: error["message"] as? String ?? "")
            }
            return reply?["result"] as? [String: Any] ?? [:]
        }
        func facts() throws -> [String: Any] { try call("terminal.get", ["terminal": address]) }
        var terminal = try facts()
        XCTAssertEqual((terminal["foreground"] as? [String: Any])?["pid"] as? Int, terminal["pid"] as? Int, "Shell in front")
        XCTAssertNil(terminal["status_ms"])

        XCTAssertThrowsError(try call("terminal.send", ["terminal": address, "text": "x", "if": "idle"])) { XCTAssertEqual($0 as? CoreProtocolError, .remote(kind: "status_mismatch", message: "refused terminal.send")) }
        try call("terminal.send", ["terminal": address, "text": "claude --resume gone"])
        XCTAssertNil(try facts()["status"] as? [String: Any], "A lost conversation leaves the shell in front")

        try call("terminal.send", ["terminal": address, "text": "claude -n 'fx lead' hi"])
        terminal = try facts()
        XCTAssertEqual((terminal["foreground"] as? [String: Any])?["argv"] as? [String], ["claude", "-n", "fx lead", "hi"])
        XCTAssertEqual((terminal["status"] as? [String: Any])?["app"] as? String, "claude-code")
        XCTAssertEqual((terminal["status"] as? [String: Any])?["state"] as? String, "idle")
        XCTAssertEqual(terminal["status_ms"] as? Int, 1)
        try call("terminal.send", ["terminal": address, "text": "hello", "if": "idle"])
        XCTAssertEqual(core.sent[address], ["claude --resume gone", "claude -n 'fx lead' hi", "hello"])
        XCTAssertEqual(try facts()["status_ms"] as? Int, 1, "Text typed into a running agent starts nothing")
    }
}
