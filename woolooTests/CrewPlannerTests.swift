import XCTest
@testable import wooloo

/// `CrewPlanner` against herdr-crew: the plans the pinned helper made for crafted terminals
/// (woolooTests/Fixtures/Crew/plan/cases.json, `scenario_plan` of scripts/crew-fixtures.py) and for
/// the recorded scenarios, replayed through the native planner, then what the helper does not decide
/// (the preview token, the names in use, the conversations kept beyond a terminal, as herdr-crew
/// 0.17.0 plans them).
final class CrewPlannerTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Crew")

    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    // MARK: Helpers

    /// A real directory: the crew's id is a hash of its canonical path.
    private func makeRoot() throws -> String {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-plan-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directories.append(base)
        return try XCTUnwrap(realpath(base.path, nil).map { String(cString: $0) })
    }

    private func manifests() throws -> [String: String] {
        guard case .object(let root) = try CrewJSON.parse(Array(Data(contentsOf: Self.fixtures.appendingPathComponent("plan/cases.json")))),
              case .object(let object)? = root["manifests"] else { throw CrewJSONError(message: "no manifests") }
        var result: [String: String] = [:]
        for entry in object.entries { if case .string(let text) = entry.value { result[entry.key] = text } }
        return result
    }

    private func parse(_ text: String, root: String) throws -> CrewManifest {
        switch CrewManifest.parse(text: text, root: root) {
        case .success(let manifest): return manifest
        case .failure(let errors): throw XCTSkip("manifest refused: \(errors)")
        }
    }

    private func terminals(_ json: CrewJSON, root: String) throws -> [CrewPlanTerminal] {
        let text = json.compact.replacingOccurrences(of: "{ROOT}", with: root)
            .replacingOccurrences(of: "{CREW}", with: CrewPlanner.crewID(root: root))
            .replacingOccurrences(of: "{CREW1}", with: CrewPlanner.crewID(root: root))
        return try JSONDecoder().decode([CrewPlanTerminal].self, from: Data(text.utf8))
    }

    /// What the helper's reply says of a plan, as the reply words it.
    private struct Words: Equatable {
        var actions: [String]
        var steps: [String]
        var warnings: [String]
        var instances: [String]
    }

    private func words(_ preview: CrewPlanner.Preview, root: String) -> Words {
        Words(actions: preview.actions.map { "\($0.role):\($0.action)" },
              steps: preview.steps.map { $0.replacingOccurrences(of: root, with: "{ROOT}") },
              warnings: preview.warnings.map { $0.replacingOccurrences(of: root, with: "{ROOT}") },
              instances: preview.instances.map { "\($0.role)@\($0.address):\($0.session ?? "-")" })
    }

    private func expected(_ reply: CrewJSON) -> Words {
        func strings(_ key: String) -> [String] {
            guard case .object(let object) = reply, case .array(let items)? = object[key] else { return [] }
            return items.compactMap { if case .string(let text) = $0 { text } else { nil } }
        }
        var actions: [String] = [], instances: [String] = []
        if case .object(let object) = reply {
            if case .array(let items)? = object["actions"] {
                for item in items {
                    if case .object(let entry) = item, case .string(let role)? = entry["role"], case .string(let action)? = entry["action"] {
                        actions.append("\(role):\(action)")
                    }
                }
            }
            if case .array(let items)? = object["instances"] {
                for item in items {
                    if case .object(let entry) = item, case .string(let role)? = entry["role"], case .string(let address)? = entry["address"] {
                        var session = "-"
                        if case .string(let value)? = entry["session"] { session = value }
                        instances.append("\(role)@\(address):\(session)")
                    }
                }
            }
        }
        return Words(actions: actions, steps: strings("steps"), warnings: strings("warnings"), instances: instances)
    }

    private func preview(_ manifest: CrewManifest, text: String, _ terminals: [CrewPlanTerminal],
                         environment: CrewPlanner.Environment = CrewPlanner.Environment()) throws -> CrewPlanner.Preview {
        try CrewPlanner.preview(manifest, manifestText: text, terminals: terminals, appSpace: "space-1", environment: environment)
    }

    // MARK: Against the helper

    func testEveryCaseOfTheCorpusPlansAsTheHelperPlanned() throws {
        let manifestTexts = try manifests()
        guard case .object(let root) = try CrewJSON.parse(Array(Data(contentsOf: Self.fixtures.appendingPathComponent("plan/cases.json")))),
              case .array(let cases)? = root["cases"] else { return XCTFail("no cases") }
        XCTAssertGreaterThanOrEqual(cases.count, 55)
        var planned = 0, refused = 0
        for entry in cases {
            guard case .object(let item) = entry, case .string(let name)? = item["name"], case .string(let key)? = item["manifest"],
                  let text = manifestTexts[key], let terminalsJSON = item["terminals"] else { XCTFail("malformed case"); continue }
            let directory = try makeRoot()
            let manifest = try parse(text, root: directory)
            var environment = CrewPlanner.Environment()
            if case .array(let names)? = item["worktrees"] {
                environment.worktrees = Set(names.compactMap { if case .string(let value) = $0 { value } else { nil } })
            }
            let live = try terminals(terminalsJSON, root: directory)
            if case .number(.unsigned(0))? = item["exit"] {
                guard let reply = item["reply"] else { XCTFail("\(name): no reply"); continue }
                let result = try preview(manifest, text: text, live, environment: environment)
                // The corpus' terminals carry no `crew.core`: the one warning that wooloo adds for a tab
                // resumed without it (CrewAdoptionTests) is not the helper's.
                var got = words(result, root: directory)
                got.warnings.removeAll { $0.contains("is not bound to this core") }
                XCTAssertEqual(got, expected(reply), name)
                XCTAssertEqual(result.token.count, 16, name)
                planned += 1
            } else {
                guard case .string(let message)? = item["error"] else { XCTFail("\(name): no error"); continue }
                XCTAssertThrowsError(try preview(manifest, text: text, live, environment: environment), name) { error in
                    XCTAssertEqual("herdr-crew: \((error as? CrewPlanner.Failure)?.description ?? "")\n", message, name)
                }
                refused += 1
            }
        }
        XCTAssertGreaterThanOrEqual(planned, 50)
        XCTAssertEqual(refused, 7, "Terminals that two roles claim, and manifests a start cannot run")
    }

    /// The plans recorded in the scenarios of the phase-0 fixtures, with the terminals the app gave.
    func testRecordedPlansOfTheStartScenarios() throws {
        let manifestTexts = try manifests()
        let scenarios: [(String, String, String)] = [
            ("start", "01-plan.json", "base"), ("start", "03-plan-again.json", "base"), ("start", "05-plan-lost.json", "base"),
            ("worktree", "01-plan.json", "worktrees"), ("edit-live", "01-plan.json", "base"),
        ]
        for (folder, file, key) in scenarios {
            let record = try CrewJSON.parse(Array(Data(contentsOf: Self.fixtures.appendingPathComponent("\(folder)/\(file)"))))
            guard case .object(let object) = record, case .object(let stdin)? = object["stdin"], let live = stdin["terminals"],
                  let reply = object["stdout"] else { return XCTFail("\(folder)/\(file): malformed") }
            let directory = try makeRoot()
            let text = try XCTUnwrap(manifestTexts[key])
            let result = try preview(try parse(text, root: directory), text: text, try terminals(live, root: directory))
            XCTAssertEqual(words(result, root: directory), expected(reply), "\(folder)/\(file)")
        }
    }

    func testTheRecordedStartPlansDecideCreateRunningAndResume() throws {
        func actions(_ folder: String, _ file: String) throws -> [String] {
            let record = try CrewJSON.parse(Array(Data(contentsOf: Self.fixtures.appendingPathComponent("\(folder)/\(file)"))))
            guard case .object(let object) = record, let reply = object["stdout"] else { return [] }
            return expected(reply).actions
        }
        XCTAssertEqual(try actions("start", "01-plan.json"), ["fx-lead:create", "fx-dev:create"])
        XCTAssertEqual(try actions("start", "03-plan-again.json"), ["fx-lead:running", "fx-dev:running"])
        XCTAssertEqual(try actions("start", "05-plan-lost.json"), ["fx-lead:running", "fx-dev:resume"])
    }

    // MARK: Decisions the helper tables do not reach

    private let lead = "11111111-1111-4111-8111-111111111111"
    private let dev = "22222222-2222-4222-8222-222222222222"

    private func terminal(_ address: String, tab: String?, role: String? = nil, kind: String? = "claude", session: String? = nil,
                          crew: String, front: Bool = false, name: String? = nil, state: String = "live",
                          herdrTab: String? = nil, created: UInt64 = 1, hub: String? = nil, hubCore: String? = nil,
                          statusState: String? = nil, cwd: String? = nil) -> CrewPlanTerminal {
        var labels = ["herdr.space": "space-1", "herdr.tab": herdrTab ?? "tab-\(address)", "crew.project": crew]
        if let hub { labels["crew.hub"] = hub }
        if let hubCore { labels["crew.hub.core"] = hubCore }
        if let tab { labels["crew.tab"] = tab }
        if let role { labels["crew.agent"] = role }
        if let kind { labels["crew.kind"] = kind }
        if let session { labels["crew.session"] = session }
        // Nothing runs in it: its shell is in front, as core says once it has looked.
        var foreground: CrewPlanTerminal.Foreground? = .init(pid: 1, name: "zsh", argv: ["-zsh"])
        if front { foreground = .init(pid: 9, name: "claude", argv: ["claude"] + (name.map { ["-n", $0] } ?? [])) }
        return CrewPlanTerminal(address: address, state: state, labels: labels, pid: 1, createdMs: created, cwd: cwd,
                                foreground: foreground, statusApp: front ? "claude-code" : nil, statusState: statusState)
    }

    private func base() throws -> (root: String, crew: String, text: String, manifest: CrewManifest) {
        let root = try makeRoot()
        let text = try XCTUnwrap(manifests()["base"])
        return (root, CrewPlanner.crewID(root: root), text, try parse(text, root: root))
    }

    func testAMissingTabResumesTheConversationKeptBeyondItsTerminal() throws {
        let (_, _, text, manifest) = try base()
        var environment = CrewPlanner.Environment()
        environment.recorded = ["fx-lead": .init(kind: .claude, session: lead)]
        let result = try preview(manifest, text: text, [], environment: environment)
        XCTAssertEqual(result.actions.map { "\($0.role):\($0.action)" }, ["fx-lead:resume", "fx-dev:create"])
        let resumed = result.plan.steps.compactMap { step -> String? in
            if case .resumeAgent(_, let name, let pane, _, let session) = step { "\(name) \(pane.text) \(session)" } else { nil }
        }
        XCTAssertEqual(resumed, ["fx-lead <pane of \"fx-lead\"> \(lead)"])
    }

    func testAStartedFreshOrWithoutResumeOrOfAnotherKindDoesNotResumeWhatWasKept() throws {
        let (_, _, text, manifest) = try base()
        var environment = CrewPlanner.Environment()
        environment.recorded = ["fx-lead": .init(kind: .claude, session: lead), "fx-dev": .init(kind: .codex, session: dev)]
        environment.fresh = true
        XCTAssertEqual(try preview(manifest, text: text, [], environment: environment).actions.map(\.action), ["create", "create"])
        environment.fresh = false
        environment.resume = false
        XCTAssertEqual(try preview(manifest, text: text, [], environment: environment).actions.map(\.action), ["create", "create"])
        environment.resume = true
        XCTAssertEqual(try preview(manifest, text: text, [], environment: environment).actions.map(\.action), ["resume", "create"],
                       "A conversation of another agent is not the role's")
    }

    func testAStoppedTabStartsANewConversationWhenAskedAndResumesTheRecordedOtherwise() throws {
        let (_, crew, text, manifest) = try base()
        let stopped = [terminal("t1", tab: "fx-lead", crew: crew, front: true, name: "fx-lead"),
                       terminal("t2", tab: "fx-dev", crew: crew)]
        var environment = CrewPlanner.Environment()
        environment.recorded = ["fx-dev": .init(kind: .claude, session: dev)]
        var result = try preview(manifest, text: text, stopped, environment: environment)
        XCTAssertEqual(result.actions.map { "\($0.role):\($0.action)" }, ["fx-lead:running", "fx-dev:resume"])
        XCTAssertEqual(result.plan.verdicts.last?.verdict.text, "resume (session \(dev))")
        environment.fresh = true
        result = try preview(manifest, text: text, stopped, environment: environment)
        XCTAssertEqual(result.actions.map(\.action), ["running", "new"])
        XCTAssertEqual(result.plan.verdicts.last?.verdict.text, "new conversation")
        let starts = result.plan.steps.compactMap { step -> String? in
            if case .startAgent(_, let name, let pane, _, _) = step { "\(name) \(pane.text)" } else { nil }
        }
        XCTAssertEqual(starts, ["fx-dev t2"], "The conversation starts in the tab that is there")
    }

    func testAPaneOwnRecordWinsOverTheFileAndAnUnknownAgentIsNeverResumed() throws {
        let (_, crew, text, manifest) = try base()
        var environment = CrewPlanner.Environment()
        environment.recorded = ["fx-dev": .init(kind: .claude, session: "from-the-file")]
        let own = [terminal("t1", tab: "fx-dev", kind: "claude", session: dev, crew: crew)]
        XCTAssertEqual(try preview(manifest, text: text, own, environment: environment).plan.verdicts.last?.verdict.text,
                       "resume (session \(dev))")
        let unknown = [terminal("t1", tab: "fx-dev", kind: "gemini", session: dev, crew: crew)]
        let result = try preview(manifest, text: text, unknown, environment: environment)
        XCTAssertEqual(result.actions.map(\.action), ["create", "stopped"])
        XCTAssertTrue(result.warnings.contains { $0.contains("its recorded gemini session") })
    }

    func testATabNoAgentWasLaunchedInHoldsNoConversation() throws {
        let (_, crew, text, manifest) = try base()
        // wooloo's own tab, made by a start that stopped: its core, its kind and the id it was made with.
        var bare = terminal("t1", tab: "fx-dev", kind: "claude", session: "made-with", crew: crew)
        bare.labels["crew.core"] = "abcd1234abcd1234"
        var environment = CrewPlanner.Environment()
        environment.recorded = ["fx-dev": .init(kind: .claude, session: dev)]
        // What is recorded for the role is resumed, in that tab, and the id the tab was made with is not.
        let resumed = try preview(manifest, text: text, [bare], environment: environment)
        XCTAssertEqual(resumed.plan.verdicts.last?.verdict.text, "resume (session \(dev))")
        XCTAssertFalse(resumed.plan.steps.contains { "\($0)".contains("made-with") })
        // With nothing recorded, a new conversation starts in the tab.
        let fresh = try preview(manifest, text: text, [bare])
        XCTAssertEqual(fresh.actions.last?.action, "new")
        // Without `crew.core` the label is the helper's or older, and its session is offered as before.
        var older = bare
        older.labels["crew.core"] = nil
        XCTAssertEqual(try preview(manifest, text: text, [older]).plan.verdicts.last?.verdict.text, "resume (session made-with)")
    }

    func testWarningsAndStepsOfWorktreesSchemaAndBoard() throws {
        let root = try makeRoot()
        let text = try XCTUnwrap(manifests()["worktrees"])
        let manifest = try parse(text, root: root)
        var environment = CrewPlanner.Environment()
        environment.skillInstalled = true
        environment.statusExists = true
        let result = try preview(manifest, text: text, [], environment: environment)
        XCTAssertEqual(result.steps, ["create the worktree of wt-dev in \(root)/.worktrees/wt-dev from origin/main"])
        let starts = result.plan.steps.compactMap { step -> [String]? in
            if case .startAgent(let args, let name, _, _, _) = step { [name] + args } else { nil }
        }
        XCTAssertEqual(starts.first, ["wt-lead"])
        XCTAssertTrue(try XCTUnwrap(starts.last).contains("--add-dir"), "A role in a worktree sees the project's skill")
        XCTAssertTrue(result.plan.steps.contains { if case .writeSchema = $0 { true } else { false } })
        XCTAssertFalse(result.plan.steps.contains { if case .seedStatus = $0 { true } else { false } },
                       "A board that exists is not seeded again")
        environment.worktrees = ["wt-dev"]
        XCTAssertEqual(try preview(manifest, text: text, [], environment: environment).steps, [])
    }

    func testAnUnsupportedManifestHasNoPlan() throws {
        let root = try makeRoot()
        let text = try XCTUnwrap(manifests()["codex"])
        let manifest = try parse(text, root: root)
        XCTAssertThrowsError(try preview(manifest, text: text, [])) { error in
            XCTAssertEqual((error as? CrewPlanner.Failure)?.description, "Wooloo start requires Claude roles and JSON memory")
        }
    }

    // MARK: Names in use

    func testWarnsWhenAnotherLiveClaudeSessionAlreadyUsesTheRoleName() throws {
        let (_, crew, text, manifest) = try base()
        let others = [terminal("t7", tab: nil, kind: nil, crew: "", front: true, name: "fx-dev"),
                      terminal("t8", tab: nil, kind: nil, crew: "", front: true, name: "unrelated"),
                      terminal("t9", tab: nil, kind: nil, crew: "", front: true, name: "fx-lead", state: "exited"),
                      terminal("host/t1", tab: nil, kind: nil, crew: "", front: true, name: "fx-dev"),
                      terminal("t1", tab: "fx-lead", crew: crew, front: true, name: "fx-lead")]
        let result = try preview(manifest, text: text, others)
        XCTAssertEqual(result.actions.map { "\($0.role):\($0.action)" }, ["fx-lead:running", "fx-dev:create"])
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(try XCTUnwrap(result.warnings.first).hasPrefix(
            "another live Claude session in terminal t7 is already named \"fx-dev\""), result.warnings.joined())
        XCTAssertTrue(CrewPlanner.sessionNameWarnings(result.plan, manifest: manifest, terminals: []).isEmpty)
    }

    func testAnNpmInstalledClaudeSessionAlsoHoldsTheName() throws {
        let (_, crew, text, manifest) = try base()
        var npm = terminal("t7", tab: nil, kind: nil, crew: "", front: true)
        npm.foreground = .init(pid: 9, name: "node", argv: ["node", "/usr/lib/node_modules/@anthropic-ai/claude-code/bin/claude", "-n", "fx-dev"])
        let result = try preview(manifest, text: text, [npm, terminal("t1", tab: "fx-lead", crew: crew, front: true, name: "fx-lead")])
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(try XCTUnwrap(result.warnings.first).contains("terminal t7 is already named \"fx-dev\""))
    }

    func testTheNameOfAClaudeSessionComesFromItsOwnArguments() {
        func name(_ argv: [String]?) -> String? {
            CrewPlanner.claudeName(of: CrewPlanTerminal(address: "t", state: "live", labels: [:], pid: nil, createdMs: nil, cwd: nil,
                                                          foreground: argv.map { .init(pid: 1, name: nil, argv: $0) }, statusApp: nil))
        }
        XCTAssertEqual(name(["claude", "-n", "a"]), "a")
        XCTAssertEqual(name(["/usr/local/bin/claude", "--name", "b"]), "b")
        XCTAssertEqual(name(["claude", "--name=c"]), "c")
        XCTAssertEqual(name(["node", "/usr/lib/node_modules/@anthropic-ai/claude-code/bin/claude", "-n", "d"]), "d",
                       "An npm install runs under node")
        XCTAssertEqual(name(["/usr/bin/env", "node", "/x/bin/claude", "--name=e"]), nil, "Only node itself is looked through")
        XCTAssertEqual(name(["node", "/x/bin/claude.js", "-n", "f"]), nil)
        XCTAssertNil(name(["node", "/x/server.js", "-n", "g"]))
        XCTAssertNil(name(["node"]))
        XCTAssertNil(name(["claude", "-n"]))
        XCTAssertNil(name(["claude"]))
        XCTAssertNil(name(["zsh", "-n", "a"]))
        XCTAssertNil(name(nil))
    }

    // MARK: The preview token

    func testThePreviewTokenIsStableAndChangesWithWhatTheStartWouldDo() throws {
        let (_, crew, text, manifest) = try base()
        let running = [terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")]
        let first = try preview(manifest, text: text, running)
        XCTAssertEqual(try preview(manifest, text: text, running).token, first.token)
        XCTAssertNotEqual(try preview(manifest, text: text, []).token, first.token, "Another plan")
        XCTAssertNotEqual(try preview(manifest, text: text + "\n", running).token, first.token, "Another manifest")
        let otherSession = [terminal("t1", tab: "fx-lead", role: "fx-lead", session: dev, crew: crew, front: true, name: "fx-lead")]
        XCTAssertNotEqual(try preview(manifest, text: text, otherSession).token, first.token, "Another conversation in the pane")
        var seeded = CrewPlanner.Environment()
        seeded.statusExists = true
        XCTAssertNotEqual(try preview(manifest, text: text, running, environment: seeded).token, first.token,
                          "A board seeded since changes the steps")
        let moved = [terminal("t5", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")]
        XCTAssertNotEqual(try preview(manifest, text: text, moved).token, first.token, "Another pane")
    }

    func testAStartPresentingAStaleTokenIsRefused() throws {
        XCTAssertNoThrow(try CrewPlanner.validate(token: "0123456789abcdef", against: "0123456789abcdef"))
        XCTAssertNoThrow(try CrewPlanner.validate(token: nil, against: "0123456789abcdef"), "A start without a preview plans for itself")
        XCTAssertThrowsError(try CrewPlanner.validate(token: "0123456789abcdef", against: "fedcba9876543210")) { error in
            XCTAssertEqual((error as? CrewPlanner.Failure)?.description, "The crew plan changed. Preview again before starting.")
        }
    }

    func testTheTokenIgnoresTheTerminalsOfOtherCrewsUnlessTheyTakeARoleName() throws {
        let (_, crew, text, manifest) = try base()
        let mine = [terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")]
        let other = terminal("t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: "crew-0000000000000000", front: true, name: "elsewhere")
        // The lead's conversation is wooloo's own: a crew of the helper's would name fx-dev's `fx-dev-<uuid>`, which
        // no other session can share, and warn of nothing.
        var environment = CrewPlanner.Environment()
        environment.nativeConversations = [lead]
        XCTAssertEqual(try preview(manifest, text: text, mine + [other], environment: environment).token,
                       try preview(manifest, text: text, mine, environment: environment).token)
        let taking = terminal("t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: "crew-0000000000000000", front: true, name: "fx-dev")
        XCTAssertNotEqual(try preview(manifest, text: text, mine + [taking], environment: environment).token,
                          try preview(manifest, text: text, mine, environment: environment).token,
                          "The warning that another session has the name is part of the plan")
    }

    // MARK: Instances

    func testTwoTerminalsOfARoleOrOfATabRefuseThePlan() {
        func state(_ tabs: [(String, String)], panes: [(String, String)]) -> CrewPlanState {
            CrewPlanState(workspace: .init(id: "s", tabs: tabs.map { .init(id: $0.0, label: $0.1) },
                                           panes: panes.map { .init(id: $0.0, tabID: $0.1, agentSession: nil, sessionAgent: nil) }),
                          agents: [])
        }
        XCTAssertNoThrow(try CrewPlanner.validateInstances(state([("a", "r1"), ("b", "r2")], panes: [("p1", "a"), ("p2", "b")])))
        XCTAssertNoThrow(try CrewPlanner.validateInstances(CrewPlanState(workspace: nil, agents: [])))
        XCTAssertThrowsError(try CrewPlanner.validateInstances(state([("a", "r1"), ("b", "r1")], panes: [])))
        XCTAssertThrowsError(try CrewPlanner.validateInstances(state([("a", "r1")], panes: [("p1", "a"), ("p2", "a")])))
        XCTAssertNoThrow(try CrewPlanner.validateInstances(state([("a", "r1"), ("b", "R1")], panes: [])), "Roles compare byte by byte")
    }

    // MARK: Terminals as the core lists them

    func testTerminalsAreReadLeniently() throws {
        let json = """
        {"terminals": [
          {"address": "t1", "state": "live", "pid": 10, "created_ms": 5, "cwd": "/x",
           "labels": {"crew.tab": "a", "n": 3, "m": null}, "foreground": {"pid": 11, "name": "claude", "argv": ["claude", 4]},
           "status": {"app": "claude-code", "state": "idle"}, "future": [1, 2]},
          {"state": "live"},
          {"address": 5},
          {"address": "t2", "labels": "none", "pid": "x", "foreground": null, "status": null}
        ]}
        """
        let list = try JSONDecoder().decode(CrewPlanTerminal.List.self, from: Data(json.utf8))
        XCTAssertEqual(list.terminals.map(\.address), ["t1", "t2"], "A record without an address is not a terminal")
        let first = list.terminals[0]
        XCTAssertEqual(first.labels, ["crew.tab": "a"], "Only text labels are read")
        XCTAssertEqual(first.pid, 10)
        XCTAssertEqual(first.statusApp, "claude-code")
        XCTAssertFalse(first.shellInFront)
        let second = list.terminals[1]
        XCTAssertTrue(second.labels.isEmpty)
        XCTAssertNil(second.pid)
        XCTAssertNil(second.foreground)
        var shell = first
        shell.foreground = .init(pid: 10, name: "zsh", argv: ["zsh"])
        XCTAssertTrue(shell.shellInFront, "The shell is in front when its own process is")
    }

    func testPlacementKeepsACrewInTheSpaceOfItsOldestTerminal() throws {
        let crew = "crew-x"
        let young = terminal("t1", tab: "a", crew: crew, created: 9)
        var old = terminal("t2", tab: "b", crew: crew, created: 3)
        old.labels["herdr.space"] = "space-9"
        XCTAssertEqual(CrewPlanner.placement([young, old], wanted: "w", project: crew), "space-9")
        XCTAssertEqual(CrewPlanner.placement([], wanted: "w", project: crew), "w")
        XCTAssertEqual(CrewPlanner.placement([], wanted: nil, project: crew), crew)
        XCTAssertEqual(CrewPlanner.placement([young, terminal("t3", tab: "b", crew: crew, created: 9)], wanted: nil, project: crew), "space-1")
    }

    func testTheCrewOfATerminalCamesFromItsProjectLabelOrItsLegacySpaceLabel() {
        func crew(_ labels: [String: String]) -> String? {
            CrewPlanner.crew(of: CrewPlanTerminal(address: "t", state: "live", labels: labels, pid: nil, createdMs: nil, cwd: nil,
                                                    foreground: nil, statusApp: nil))
        }
        XCTAssertEqual(crew(["crew.project": "crew-a"]), "crew-a")
        XCTAssertEqual(crew(["herdr.space": "crew-b"]), "crew-b")
        XCTAssertEqual(crew(["crew.project": "crew-a", "herdr.space": "crew-b"]), "crew-a")
        XCTAssertNil(crew(["crew.project": ""]))
        XCTAssertNil(crew([:]))
    }

    func testShellWordsAreQuotedOnlyWhenTheyNeedIt() {
        XCTAssertEqual(CrewPlanner.shellWord("abc-1_2.3/x:y+z"), "abc-1_2.3/x:y+z")
        XCTAssertEqual(CrewPlanner.shellWord("it's"), "'it'\\''s'")
        XCTAssertEqual(CrewPlanner.shellWord("a b"), "'a b'")
        XCTAssertEqual(CrewPlanner.shellWord(""), "''")
    }

    // MARK: Roles on a machine (#440)

    /// The terminals the hub's core listed are `terminals` (the plan reads them for the remote roles' hubs), and `hubs` what it says of the
    /// hub addresses they claim: the lead's terminal `t1`, live, unless a test says otherwise.
    private func remoteEnvironment(unreachable: Set<String> = [], terminals: [CrewPlanTerminal] = [],
                                   hubs: [String: CrewRemoteHub.Status] = ["t1": .live(core: nil)],
                                   presence: CrewMachines.Presence? = nil, placedBy session: String? = "main", on core: String? = nil) throws
        -> CrewPlanner.Environment {
        var environment = CrewPlanner.Environment()
        let hosts = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo", session: session, core: core)
        let facts = CrewRemotePlan.Facts(machines: [.init(name: "build-box", state: "connected", version: "0.1.23", id: "c1")],
                                         hubVersion: "0.1.23", hub: .absent,
                                         probes: ["build-box": .answered(.init(hc: true, physicalRoot: "/home/ci/wooloo", claude: true))],
                                         presence: presence.map { ["build-box": $0] } ?? [:])
        environment.remote = CrewRemotePlan.Input(here: .init(core: "core-1", session: "main"), hosts: hosts, facts: facts, unreachable: unreachable, terminals: terminals, hubStatuses: hubs)
        return environment
    }

    private func remotePreview(_ manifest: CrewManifest, text: String, _ terminals: [CrewPlanTerminal],
                               environment: CrewPlanner.Environment) throws -> CrewPlanner.Preview {
        try CrewPlanner.preview(manifest, manifestText: text, terminals: terminals, appSpace: "space-1", hosts: environment.remote?.hosts ?? CrewHosts(),
                                environment: environment)
    }

    func testAStoppedRemoteTabIsResumedWithAWarningWhenNoLeadWouldRunToCallBack() throws {
        let (_, crew, text, manifest) = try base()
        // The lead's tab is there with no agent and nothing recorded: it is not started, so the hub is not running.
        let stopped = terminal("t1", tab: "fx-lead", kind: nil, crew: crew)
        let remote = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: "t1")
        let result = try remotePreview(manifest, text: text, [stopped, remote], environment: try remoteEnvironment(terminals: [stopped, remote]))
        XCTAssertEqual(result.plan.verdicts.last?.verdict.text, "resume (session \(dev))", "Reachable, it is resumed as any stopped tab is")
        XCTAssertTrue(result.warnings.contains("fx-dev on build-box has no lead to call back to"), "\(result.warnings)")
    }

    func testAStoppedRemoteTabHasNoWarningWhenTheLeadRunsOrIsStartedByThePlan() throws {
        let (_, crew, text, manifest) = try base()
        let remote = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: "t1")
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        let up = try remotePreview(manifest, text: text, [running, remote], environment: try remoteEnvironment(terminals: [running, remote]))
        XCTAssertFalse(up.warnings.contains { $0.contains("no lead to call back to") }, "\(up.warnings)")
        // The lead's terminal is gone, and its core says so: the role it called is replaced, and the plan starts the lead too.
        let orphan = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: "t1", cwd: "/home/ci/wooloo")
        var environment = try remoteEnvironment(terminals: [orphan], hubs: ["t1": .gone])
        environment.recorded = ["fx-lead": .init(kind: .claude, session: lead)]
        let starts = try remotePreview(manifest, text: text, [orphan], environment: environment)
        XCTAssertEqual(starts.plan.verdicts.first?.verdict.action, "resume")
        XCTAssertFalse(starts.warnings.contains { $0.contains("no lead to call back to") }, "\(starts.warnings)")
    }

    // MARK: Whether a role runs on its machine (#440 phase 4)

    func testOnlyAnAbsentRoleIsCreatedOrResumedAndEveryDoubtLeavesItAlone() throws {
        let (_, crew, text, manifest) = try base()
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        func verdict(_ presence: CrewMachines.Presence?, recorded: Bool) throws -> CrewPlanVerdict? {
            var environment = try remoteEnvironment(terminals: [running], presence: presence)
            if recorded { environment.recorded = ["fx-dev": .init(kind: .claude, session: dev)] }
            return try remotePreview(manifest, text: text, [running], environment: environment).plan.verdicts.last?.verdict
        }
        XCTAssertEqual(try verdict(.absent, recorded: true)?.text, "resume (session \(dev))")
        XCTAssertEqual(try verdict(.absent, recorded: false)?.action, "create")
        let doubts: [CrewMachines.Presence?] = [nil, .unlisted, .unknown(.unanswered), .unknown(.machinesUnreadable)]
        for doubt in doubts {
            for recorded in [true, false] {
                XCTAssertEqual(try verdict(doubt, recorded: recorded)?.action, "skip", "\(String(describing: doubt))")
            }
        }
    }

    func testARoleBesideAnotherOneOfTheCrewIsNeitherReplacedNorResumed() throws {
        let (_, crew, text, manifest) = try base()
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        let old = terminal("build-box/t9", tab: "fx-old", session: dev, crew: crew, hub: "t1")
        let why = "fx-dev: build-box still runs fx-old, another role of this crew; stop it first"
        // Its hub is gone, it is stopped, or it is not listed at all (its machine even says that it is absent).
        for (hub, listed) in [("t7", true), ("t1", true), ("t1", false)] {
            let own = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: hub, cwd: "/home/ci/wooloo")
            let terminals = [running, old] + (listed ? [own] : [])
            let result = try remotePreview(manifest, text: text, terminals, environment: try remoteEnvironment(
                terminals: terminals, hubs: ["t1": .live(core: nil), "t7": .gone], presence: .absent))
            XCTAssertEqual(result.plan.verdicts.last?.verdict.text, "leave alone (\(why))", "\(hub) \(listed)")
            XCTAssertTrue(result.warnings.contains(why), "\(result.warnings)")
            XCTAssertEqual(dropped(result), [])
        }
        // A role that runs is still shown as running.
        let live = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, name: "fx-dev", hub: "t1")
        let up = try remotePreview(manifest, text: text, [running, old, live], environment: try remoteEnvironment(terminals: [running, old, live]))
        XCTAssertEqual(up.plan.verdicts.last?.verdict.action, "running")
    }

    // MARK: Which core and session a role comes from (#440 phase 4, H5 and H6)

    /// The role on `build-box/t2`, idle, whose hub `t7` is `status` here: it would be replaced if it were this core's.
    private func from(_ labels: [String: String], status: CrewRemoteHub.Status = .gone, placedBy session: String? = nil,
                      on core: String? = nil, nonce: String? = "n7") throws -> CrewPlanner.Preview {
        let (_, crew, text, manifest) = try base()
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        var remote = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: "t7", hubCore: nonce, cwd: "/home/ci/wooloo")
        remote.labels.merge(labels) { $1 }
        return try remotePreview(manifest, text: text, [running, remote], environment: try remoteEnvironment(
            terminals: [running, remote], hubs: ["t1": .live(core: nil), "t7": status], placedBy: session, on: core))
    }

    private let byAnotherCore = "fx-dev was started by another herdr-core (its session is called main; it may be on another Mac), so its role is left as it is. "
        + "Bring it up from the wooloo that started it, or stop it on build-box"

    func testARoleOfAnotherCoreOrSessionIsLeftAloneAndOneOfThisOneIsJudgedByItsHub() throws {
        func left(_ result: CrewPlanner.Preview, _ why: String, line: UInt = #line) {
            XCTAssertEqual(result.actions.map(\.action), ["running", "skip"], line: line)
            XCTAssertEqual(result.warnings, [why], line: line)
            XCTAssertEqual(dropped(result), [], line: line)
        }
        // The id of the core decides, whatever the session is called.
        left(try from(["crew.hub.server": "core-2", "crew.hub.session": "main"], placedBy: "main"), byAnotherCore)
        left(try from(["crew.hub.server": "core-2", "crew.hub.session": "a b"], placedBy: "main"),
             byAnotherCore.replacingOccurrences(of: "its session is called main; ", with: ""))
        XCTAssertEqual(dropped(try from(["crew.hub.server": "core-1", "crew.hub.session": "a"], placedBy: "a")).count, 1)
        // Without it, the session of the label, and else the one of the placement.
        let fromA = "fx-dev was started from session a; bring it up from there or stop it first"
        left(try from(["crew.hub.session": "a"], placedBy: "main"), fromA)
        left(try from([:], placedBy: "a"), fromA)
        XCTAssertEqual(dropped(try from(["crew.hub.server": "", "crew.hub.session": "main"], placedBy: "a")).count, 1)
        XCTAssertEqual(dropped(try from([:], placedBy: "main")).count, 1)
    }

    func testARoleThatNothingSaysTheSessionOfIsJudgedOnlyWhenItsHubIsFoundHere() throws {
        XCTAssertEqual(dropped(try from([:], status: .finished(core: "n7"))).count, 1)
        XCTAssertEqual(dropped(try from([:], status: .live(core: "n7"))).first?.why, "the hub is now t1, not t7")
        let why = "nothing says which session started fx-dev, and its hub t7 is not on this core; bring it up from the session that started it, or stop it"
        for (status, nonce) in [(CrewRemoteHub.Status.gone, "n7"), (.live(core: "n8"), "n7"), (.finished(core: nil), "n7"), (.finished(core: "n7"), nil)] {
            let result = try from([:], status: status, nonce: nonce)
            XCTAssertEqual(result.warnings, [why], "\(status)")
            XCTAssertEqual(dropped(result), [])
        }
        XCTAssertEqual(try from([:], status: .unreadable).warnings, ["fx-dev: its hub t7 could not be read"])
    }

    /// The placement notes the machine's core, so this session's launch gave the role its id: one without it may be another core's.
    func testARoleWithoutTheIdOfItsCoreIsNotTakenForTheLaunchThePlacementNotes() throws {
        let why = "nothing says which session started fx-dev, and its hub t7 is not on this core; bring it up from the session that started it, or stop it"
        for labels in [[:], ["crew.hub.server": "", "crew.hub.session": "main"]] {
            for status in [CrewRemoteHub.Status.gone, .live(core: "n8")] {
                let result = try from(labels, status: status, placedBy: "main", on: "c1")
                XCTAssertEqual(result.actions.map(\.action), ["running", "skip"])
                XCTAssertEqual(result.warnings, [why])
                XCTAssertEqual(dropped(result), [])
            }
            XCTAssertEqual(dropped(try from(labels, status: .finished(core: "n7"), placedBy: "main", on: "c1")).count, 1, "its hub was here")
            XCTAssertEqual(dropped(try from(labels, placedBy: "main")).count, 1, "launched before the core was noted")
        }
        XCTAssertEqual(dropped(try from(["crew.hub.server": "core-1", "crew.hub.session": "main"], placedBy: "main", on: "c1")).count, 1)
    }

    /// The machine lists its terminals to every core that added it: with the same crew id, the other Mac's role is there beside this one's.
    func testOneTerminalOfAnotherCoreIsEnoughToLeaveTheRoleAloneInAnyOrder() throws {
        let (_, crew, text, manifest) = try base()
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        var ours = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: "t7", cwd: "/home/ci/wooloo")
        ours.labels["crew.hub.server"] = "core-1"
        var theirs = terminal("build-box/t3", tab: "fx-dev", role: "fx-dev", session: lead, crew: crew, front: true, name: "fx-dev", hub: "t1", cwd: "/home/ci/wooloo")
        theirs.labels.merge(["crew.hub.server": "core-2", "crew.hub.session": "main"]) { $1 }
        for both in [[ours, theirs], [theirs, ours]] {
            let environment = try remoteEnvironment(terminals: [running] + both, hubs: ["t1": .live(core: nil), "t7": .gone])
            let here = CrewPlanner.fromHere([running] + both, hosts: try XCTUnwrap(environment.remote).hosts, here: .init(core: "core-1", session: "main"))
            XCTAssertEqual(here.map(\.address), ["t1", "build-box/t2"])
            let result = try remotePreview(manifest, text: text, here, environment: environment)
            XCTAssertEqual(result.warnings, [byAnotherCore])
            XCTAssertEqual(dropped(result), [])
        }
    }

    /// A crew whose file has a writer on a machine starts as it did, and its plan says that nobody writes the board.
    func testAWriterOnAMachineIsAWarningAndStopsNothing() throws {
        let (_, crew, text, manifest) = try base()
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        func plan(_ text: String, _ manifest: CrewManifest) throws -> CrewPlanner.Preview {
            try remotePreview(manifest, text: text, [running], environment: try remoteEnvironment(terminals: [running], presence: .absent))
        }
        let before = try plan(text, manifest), other = text.replacingOccurrences(of: "writer = \"fx-lead\"", with: "writer = \"fx-dev\"")
        XCTAssertNotEqual(other, text)
        let after = try plan(other, try CrewManifest.parse(text: other, root: manifest.root).get())
        XCTAssertEqual(after.actions.map(\.action), before.actions.map(\.action))
        XCTAssertEqual(after.actions.map(\.action), ["running", "create"])
        XCTAssertEqual(after.warnings.filter { !before.warnings.contains($0) },
                       ["fx-dev is the board's writer, but it runs on build-box and can't write it, so nobody does: choose a writer that runs on this Mac"])
    }

    func testAPlacementOfAnotherSessionIsReleasedOnlyByTheSameMachineThatSaysTheRoleIsNotThere() throws {
        let (_, crew, text, manifest) = try base()
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        func plan(_ presence: CrewMachines.Presence?, core: String?) throws -> CrewPlanner.Preview {
            try remotePreview(manifest, text: text, [running], environment: try remoteEnvironment(
                terminals: [running], presence: presence, placedBy: "a", on: core))
        }
        XCTAssertEqual(try plan(.absent, core: "c1").actions.map(\.action), ["running", "create"])
        // No session can stop a role on a machine that is not there any more.
        let rebuilt = try plan(.unknown(.anotherMachine), core: "c2")
        XCTAssertEqual(rebuilt.actions.map(\.action), ["running", "skip"])
        XCTAssertEqual(rebuilt.warnings, ["fx-dev was started on another machine that was called build-box; its role is left as it is. "
            + "If it no longer runs there, place fx-dev again, there or elsewhere"])
        let held = "fx-dev was started from session a; bring it up from there or stop it first"
        for (presence, core) in [(CrewMachines.Presence.absent, nil), (.unlisted, "c1"), (.unknown(.unanswered), "c1"),
                                 (nil, "c1")] as [(CrewMachines.Presence?, String?)] {
            let result = try plan(presence, core: core)
            XCTAssertEqual(result.actions.map(\.action), ["running", "skip"])
            XCTAssertEqual(result.warnings, [held], "\(String(describing: presence))")
        }
    }

    func testNothingIsReplacedOnAnotherMachineOfTheSameName() throws {
        let (_, crew, text, manifest) = try base()
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        var remote = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: "t7", cwd: "/home/ci/wooloo")
        remote.labels["crew.hub.server"] = "core-1"
        for (core, drops) in [("c1", 1), ("c2", 0)] {
            let result = try remotePreview(manifest, text: text, [running, remote], environment: try remoteEnvironment(
                terminals: [running, remote], hubs: ["t7": .gone], on: core))
            XCTAssertEqual(dropped(result).count, drops)
            XCTAssertEqual(result.warnings.contains { $0.hasPrefix("fx-dev was started on another machine that was called build-box") }, drops == 0)
        }
    }

    // MARK: What is in front of the hub (#440 phase 4, H4)

    /// The lead on `t1` with `front` there, and the developer on `build-box/t2`, nil when it has no terminal (its machine says that it is absent).
    private func hubPlan(_ front: CrewPlanTerminal.Foreground?, dev remote: Bool = true, devFront: Bool = true, hub claimed: String = "t1",
                         recorded: Bool = true, fresh: Set<String> = [], change: (inout CrewPlanTerminal) -> Void = { _ in }) throws -> CrewPlanner.Preview {
        let (_, crew, text, manifest) = try base()
        var lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: recorded ? self.lead : nil, crew: crew)
        lead.foreground = front
        var terminals = [lead]
        if remote {
            var role = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: devFront,
                                name: devFront ? "fx-dev" : nil, hub: claimed, cwd: "/home/ci/wooloo")
            change(&role)
            terminals.append(role)
        }
        var environment = try remoteEnvironment(terminals: terminals, hubs: ["t1": .live(core: nil), "t7": .gone], presence: .absent)
        environment.freshRoles = fresh
        return try remotePreview(manifest, text: text, terminals, environment: environment)
    }

    private let shell = CrewPlanTerminal.Foreground(pid: 1, name: "zsh", argv: ["-zsh"])
    private let vim = CrewPlanTerminal.Foreground(pid: 9, name: "vim", argv: ["/usr/bin/vim", "notes.txt"])
    private let hubHasVim = "fx-lead (t1) has vim in front, not Claude: what a role on a machine sends to it is typed there. Exit it and press Bring Up"
    private let devHasNoOne = "the hub fx-lead has vim in front, not Claude, so fx-dev would have no one to call back to"

    func testAHubAtAShellIsResumedInItsTerminalAndTheRolesOnMachinesStay() throws {
        let result = try hubPlan(shell)
        XCTAssertEqual(result.actions.map(\.action), ["resume", "running"])
        XCTAssertEqual(result.plan.steps.compactMap { step -> String? in
            if case .resumeAgent(_, let name, let pane, _, let session) = step { "\(name) \(pane.text) \(session)" } else { nil }
        }, ["fx-lead t1 \(lead)"])
        XCTAssertEqual(dropped(result), [])
        let said = "fx-lead (t1) is at a shell, not Claude: what a role on a machine sends to it is typed there as a command until this plan resumes it. "
            + "If Claude is only suspended there (Ctrl+Z), type fg in it instead of starting this plan"
        XCTAssertEqual(result.warnings.filter { $0.contains("at a shell") }, [said])
        XCTAssertEqual(result.plan.untilStarted, [said])
        // A new conversation chosen for it, and one with nothing to resume, which no start mends.
        let anew = try hubPlan(shell, fresh: ["fx-lead"])
        XCTAssertEqual(anew.actions.first?.action, "new")
        XCTAssertTrue(anew.warnings.contains { $0.contains("until this plan starts Claude in it. If Claude is only suspended") }, "\(anew.warnings)")
        let stopped = try hubPlan(shell, recorded: false)
        XCTAssertEqual(stopped.actions.first?.action, "stopped")
        XCTAssertTrue(stopped.warnings.contains { $0.contains("until Claude runs there again. If Claude is only suspended there (Ctrl+Z), type fg in it") })
        XCTAssertEqual(stopped.plan.untilStarted, [])
    }

    func testAHubThatRunsClaudeHasNothingSaidOfIt() throws {
        let result = try hubPlan(.init(pid: 9, name: "claude", argv: ["claude", "-n", "fx-lead"]))
        XCTAssertEqual(result.actions.map(\.action), ["running", "running"])
        XCTAssertEqual(result.warnings.filter { $0.contains("fx-lead (t1)") }, [])
    }

    func testAHubWithAnotherProgramGetsNothingAndNoRoleIsStartedOnAMachineMeanwhile() throws {
        // The role runs: it stays.
        let running = try hubPlan(vim)
        XCTAssertEqual(running.actions.map(\.action), ["skip", "running"])
        XCTAssertTrue(running.warnings.contains(hubHasVim), "\(running.warnings)")
        // It is not there, it is stopped in its terminal, or its hub is gone: it is neither started, resumed nor replaced.
        for result in [try hubPlan(vim, dev: false), try hubPlan(vim, devFront: false), try hubPlan(vim, hub: "t7")] {
            XCTAssertEqual(result.actions.map(\.action), ["skip", "skip"])
            XCTAssertEqual(result.warnings.filter { $0.contains("vim") }, [hubHasVim, devHasNoOne])
            XCTAssertEqual(dropped(result), [])
            XCTAssertFalse(result.plan.steps.contains {
                switch $0 {
                case .createTab, .createRemoteTab, .startAgent, .resumeAgent, .writePrompt: true
                default: false
                }
            }, "\(result.plan.steps.map(\.text))")
        }
    }

    func testAHubThatCoreHasNoProgramForYetIsLeftAloneAndSoIsWhatWouldStart() throws {
        let why = "fx-lead: t1 has no program yet, or it could not be read; its role is left as it is. Preview again"
        let running = try hubPlan(nil)
        XCTAssertEqual(running.actions.map(\.action), ["skip", "running"])
        XCTAssertTrue(running.warnings.contains(why), "\(running.warnings)")
        for result in [try hubPlan(nil, dev: false), try hubPlan(nil, devFront: false)] {
            XCTAssertEqual(result.actions.map(\.action), ["skip", "skip"])
            XCTAssertTrue(result.warnings.contains("could not tell whether the hub fx-lead is running"), "\(result.warnings)")
            XCTAssertFalse(result.warnings.contains { $0.contains("is not running") }, "\(result.warnings)")
        }
    }

    func testARoleOnAMachineWithNoProgramYetIsNotTakenForAStoppedOne() throws {
        let claude = CrewPlanTerminal.Foreground(pid: 9, name: "claude", argv: ["claude", "-n", "fx-lead"])
        let why = "fx-dev: build-box/t2 has no program yet, or it could not be read; its role is left as it is. Preview again"
        // Whatever its hub: one that is gone does not replace it either.
        for hub in ["t1", "t7"] {
            for change: (inout CrewPlanTerminal) -> Void in [{ $0.foreground = nil }, { $0.pid = nil }] {
                let result = try hubPlan(claude, hub: hub, change: change)
                XCTAssertEqual(result.actions.map(\.action), ["running", "skip"], hub)
                XCTAssertTrue(result.warnings.contains(why), "\(result.warnings)")
                XCTAssertEqual(dropped(result), [])
            }
        }
    }

    /// A role taken off its machine whose terminal is still there gives the plan something to read of machines, and no placed role: the lead is planned
    /// as without it, and the role's conversation is not opened a second time.
    func testACrewWhoseLastRoleWasTakenOffItsMachinePlansItsLeadAsItDid() throws {
        let (_, crew, text, manifest) = try base()
        for front in [vim, nil, shell] {
            var lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew)
            lead.foreground = front
            let left = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, name: "fx-dev", hub: "t1",
                                cwd: "/home/ci/wooloo")
            var environment = CrewPlanner.Environment()
            environment.recorded = ["fx-dev": .init(kind: .claude, session: dev)]
            let before = try preview(manifest, text: text, [lead, left], environment: environment)
            environment.remote = CrewRemotePlan.Input(here: .init(core: "core-1", session: "main"), hosts: CrewHosts(),
                                                      facts: .init(machines: nil, hubVersion: nil, hub: .absent),
                                                      terminals: [lead, left])
            let after = try preview(manifest, text: text, [lead, left], environment: environment)
            XCTAssertEqual(after.plan.verdicts.first?.verdict, before.plan.verdicts.first?.verdict)
            XCTAssertEqual(after.actions.last?.action, "skip")
            func ofTheLead(_ plan: CrewPlan) -> [String] { plan.steps.map(\.text).filter { $0.contains("fx-lead") && !$0.contains("can still reach") } }
            XCTAssertEqual(ofTheLead(after.plan), ofTheLead(before.plan))
            XCTAssertTrue(after.warnings.contains { $0.hasPrefix("build-box has a terminal that says it is fx-dev (build-box/t2) with the conversation") }, "\(after.warnings)")
            XCTAssertFalse(after.plan.steps.contains { $0.warning == nil && $0.text.contains("fx-dev") }, "\(after.plan.steps.map(\.text))")
        }
    }

    func testACrewWithNoRoleOnAMachinePlansItsLeadAsItDid() throws {
        let (_, crew, text, manifest) = try base()
        var lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew)
        lead.foreground = vim
        XCTAssertEqual(try preview(manifest, text: text, [lead], environment: .init()).actions.first?.action, "running")
        lead.foreground = nil
        XCTAssertEqual(try preview(manifest, text: text, [lead], environment: .init()).actions.first?.action, "resume")
        lead.foreground = shell
        let result = try preview(manifest, text: text, [lead], environment: .init())
        XCTAssertEqual(result.actions.first?.action, "resume")
        XCTAssertFalse(result.warnings.contains { $0.contains("at a shell") }, "\(result.warnings)")
    }

    // MARK: Remote roles and their hub (#440 phase 2b)

    private func dropped(_ result: CrewPlanner.Preview) -> [CrewRemoteHub.Replacement] {
        result.plan.steps.compactMap { if case .dropRemoteTab(let replacement) = $0 { replacement } else { nil } }
    }

    private func standing(hub claimed: String? = "t1", hubCore: String? = nil, statuses: [String: CrewRemoteHub.Status],
                          state: String? = nil, session: String? = nil,
                          cwd: String? = "/home/ci/wooloo", kind: String? = "claude", leadCore: String? = nil, front: Bool = false) throws
        -> (CrewPlanner.Preview, CrewPlanTerminal) {
        let (_, crew, text, manifest) = try base()
        var running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        if let leadCore { running.labels["crew.core"] = leadCore }
        let remote = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", kind: kind, session: session ?? dev, crew: crew,
                              front: front, name: front ? "fx-dev" : nil, hub: claimed, hubCore: hubCore, statusState: state, cwd: cwd)
        let result = try remotePreview(manifest, text: text, [running, remote],
                                       environment: try remoteEnvironment(terminals: [running, remote], hubs: statuses))
        return (result, remote)
    }

    func testARoleWhoseHubIsGoneIsReplacedWithItsConversation() throws {
        let (result, remote) = try standing(hub: "t7", statuses: ["t7": .gone])
        XCTAssertEqual(result.plan.verdicts.last?.verdict.text, "resume (session \(dev))")
        let replacement = try XCTUnwrap(dropped(result).first)
        XCTAssertEqual(replacement.address, remote.address)
        XCTAssertEqual(replacement.hub.address, "t7")
        XCTAssertEqual(replacement.text, "replace fx-dev on build-box (build-box/t2): its hub t7 is gone; resume \(dev)")
        // The drop comes before the tab that replaces it.
        let steps = result.plan.steps.map(\.text)
        let drop = try XCTUnwrap(steps.firstIndex { $0.hasPrefix("replace fx-dev") })
        let create = try XCTUnwrap(steps.firstIndex { $0.hasPrefix("create tab \"fx-dev\"") })
        XCTAssertLessThan(drop, create, "\(steps)")
        XCTAssertEqual(result.plan.strays, [])
    }

    func testAHubThatFinishedOrWhoseAddressIsAnotherTerminalNowReplacesTheRole() throws {
        let finished = try standing(hub: "t7", statuses: ["t7": .finished(core: nil)]).0
        XCTAssertEqual(dropped(finished).first?.why, "its hub t7 is gone")
        // The lead's `t1` of another launch has another nonce than the one the role was made against.
        let reused = try standing(hubCore: "old", statuses: ["t1": .live(core: "new")], leadCore: "new").0
        XCTAssertEqual(dropped(reused).first?.why, "its hub's address t1 now belongs to another terminal")
        let moved = try standing(hub: "t7", statuses: ["t7": .live(core: nil)]).0
        XCTAssertEqual(dropped(moved).first?.why, "the hub is now t1, not t7")
    }

    func testARoleOfTheHubTheCrewUsesIsNotTouched() throws {
        let (current, _) = try standing(hubCore: "n1", statuses: ["t1": .live(core: "n1")], leadCore: "n1", front: true)
        XCTAssertEqual(dropped(current), [])
        XCTAssertEqual(current.plan.verdicts.last?.verdict.action, "running")
    }

    func testADoubtIsNeverAReplacement() throws {
        func left(_ result: CrewPlanner.Preview, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(dropped(result), [], file: file, line: line)
            XCTAssertEqual(result.plan.verdicts.last?.verdict.action, "skip", file: file, line: line)
            XCTAssertTrue(result.warnings.contains("fx-dev: \(why)"), "\(result.warnings)", file: file, line: line)
        }
        left(try standing(statuses: ["t1": .unreadable]).0, "its hub t1 could not be read")
        left(try standing(statuses: [:]).0, "its hub t1 could not be read")
        left(try standing(hub: nil, statuses: [:]).0, "its hub is not known")
        left(try standing(hub: "t7", statuses: ["t7": .gone], state: "working").0, "working; Bring Up replaces it when idle")
        left(try standing(hub: "t7", statuses: ["t7": .gone], state: "blocked").0, "it asks a question; Bring Up replaces it when it is answered")
        left(try standing(hub: "t7", statuses: ["t7": .gone], session: "not-a-uuid").0, "its conversation id is not usable")
        left(try standing(hub: "t7", statuses: ["t7": .gone], kind: "agent").0, "it is not a Claude role that wooloo started")
        left(try standing(hub: "t7", statuses: ["t7": .gone], cwd: "/elsewhere").0,
             "it ran in /elsewhere, the root is now /home/ci/wooloo: set it back or stop it")
    }

    func testAMachineTheHostsFileNoLongerNamesThatCanStillReachTheHubIsSaidOnce() throws {
        let (_, crew, text, manifest) = try base()
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        let old = terminal("old-box/t5", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, state: "finished", hub: "t1")
        let other = terminal("old-box/t6", tab: "fx-x", role: "fx-x", session: dev, crew: crew, hub: "t1")
        let elsewhere = terminal("gone-box/t1", tab: "fx-y", role: "fx-y", session: dev, crew: "another-crew", hub: "t1")
        let result = try remotePreview(manifest, text: text, [running, old, other, elsewhere],
                                       environment: try remoteEnvironment(terminals: [running, old, other, elsewhere]))
        XCTAssertEqual(result.plan.strays, ["old-box"])
        XCTAssertEqual(result.warnings.filter { $0.contains("can still reach") }, ["old-box can still reach fx-lead until its terminal is replaced; Revoke ends it"])
    }

    /// Neither the stopped tab a role has here nor its terminal on the machine where it is placed is touched while it runs on a third one.
    func testARoleThatRunsWhereItIsNotPlacedIsNeitherResumedInItsTabNorReplaced() throws {
        let (_, crew, text, manifest) = try base()
        let hub = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        let stray = terminal("old-box/t5", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, name: "fx-dev", hub: "t1")
        let here = terminal("t3", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew)
        let orphan = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: "t7", cwd: "/home/ci/wooloo")
        for (other, hosts) in [(here, CrewHosts()), (orphan, nil)] as [(CrewPlanTerminal, CrewHosts?)] {
            for runsThere in [true, false] {
                let terminals = [hub, other] + (runsThere ? [stray] : [])
                var environment = try remoteEnvironment(terminals: terminals, hubs: ["t1": .live(core: nil), "t7": .gone])
                if let hosts { environment.remote?.hosts = hosts }
                let result = try remotePreview(manifest, text: text, terminals, environment: environment)
                XCTAssertEqual(result.actions.last?.action, runsThere ? "skip" : "resume", "\(other.address) \(runsThere): \(result.warnings)")
                XCTAssertEqual(result.warnings.contains { $0.hasPrefix("old-box has a terminal that says it is fx-dev (old-box/t5) with the conversation") }, runsThere, "\(result.warnings)")
                XCTAssertEqual(result.plan.steps.contains { $0.warning == nil && $0.text.contains("fx-dev") }, !runsThere, "\(result.plan.steps.map(\.text))")
            }
        }
    }

    // MARK: What a machine's row counts for (#440)

    private func created(_ result: CrewPlanner.Preview) -> [String] {
        result.plan.steps.compactMap { step -> String? in
            if case .createTab = step { step.text } else { nil }
        }
    }

    /// The machine writes what its terminals say, so with fx-dev placed there they are fx-dev's or nobody's: the lead starts, in its own Space.
    func testAMachineThatWritesOtherLabelsOnItsTerminalsStopsOnlyItsOwnRole() throws {
        let (root, crew, text, manifest) = try base()
        let forgeries: [(what: String, labels: [String: String], second: [String: String]?, dev: String)] = [
            ("a second fx-dev", [:], [:], "skip"),
            ("the lead's tab", ["herdr.tab": "tab-t1"], nil, "running"),
            ("the lead's agent", ["crew.agent": "fx-lead"], nil, "running"),
            ("another Space", ["herdr.space": "theirs", "wooloo.space": "theirs"], nil, "running"),
            ("a tab that no role has", [:], ["crew.tab": "fx-nobody", "crew.agent": "fx-nobody"], "running"),
            ("a second terminal as the lead", [:], ["crew.tab": "fx-lead", "crew.agent": "fx-lead"], "running"),
        ]
        for forged in forgeries {
            var own = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, name: "fx-dev", hub: "t1", cwd: "/home/ci/wooloo")
            own.labels.merge(forged.labels) { $1 }
            var terminals = [own]
            if let second = forged.second {
                var other = own
                other.address = "build-box/t3"
                other.labels.merge(second) { $1 }
                terminals.append(other)
            }
            // The lead closed, as another terminal of the machine would have it, and the lead there.
            let environment = try remoteEnvironment(terminals: terminals, hubs: ["t1": .live(core: nil)])
            let closed = try remotePreview(manifest, text: text, terminals, environment: environment)
            XCTAssertEqual(closed.actions.first?.action, "create", "\(forged.what): \(closed.warnings)")
            XCTAssertEqual(created(closed), ["create tab \"fx-lead\" in space-1 (\(root))"], forged.what)

            let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew)
            let there = try remoteEnvironment(terminals: [lead] + terminals)
            let stopped = try remotePreview(manifest, text: text, [lead] + terminals, environment: there)
            XCTAssertEqual(stopped.actions.map(\.action), ["resume", forged.dev], "\(forged.what): \(stopped.warnings)")
            XCTAssertEqual(stopped.instances.first { $0.role == "fx-lead" }?.address, "t1", forged.what)
            XCTAssertEqual(CrewPlanner.woolooSpace(CrewPlanner.crewTerminals(terminals, crew: crew, hosts: try XCTUnwrap(there.remote).hosts), wanted: "ours"), "ours")
        }
    }

    func testTwoTerminalsOfAPlacedRoleLeaveItAloneAndSayWhich() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        let there = (2...6).map { terminal("build-box/t\($0)", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, hub: "t1") }
        let here = terminal("t3", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true)
        func plan(_ terminals: [CrewPlanTerminal]) throws -> CrewPlanner.Preview {
            try remotePreview(manifest, text: text, [lead] + terminals, environment: try remoteEnvironment(terminals: [lead] + terminals))
        }
        for (terminals, said) in [(Array(there.prefix(2)), "2 live terminals say they are fx-dev (build-box/t2, build-box/t3)"),
                                  ([here, there[0]], "2 live terminals say they are fx-dev (t3, build-box/t2)"),
                                  (there, "5 live terminals say they are fx-dev (build-box/t2, build-box/t3, build-box/t4, …)")] {
            let result = try plan(terminals)
            XCTAssertEqual(result.actions.map(\.action), ["running", "skip"])
            XCTAssertEqual(result.warnings, ["fx-dev: \(said); its role is left as it is. Close all but one"])
        }
        // Two of this core are still refused: they are no machine's word.
        XCTAssertThrowsError(try plan([here, terminal("t4", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew)]))
    }

    private let sameConversation = "build-box has a terminal that says it is fx-dev (build-box/t9) with the conversation that fx-dev would resume, and "
        + "wooloo-crew-hosts.json does not place fx-dev there, so its role is left as it is. Start a new conversation for fx-dev, or close that terminal on "
        + "build-box (its conversation stays there), or take build-box out of herdr-core with `env -u HC_SOCKET HC_SESSION=main hc machine rm build-box`, which only suspends the access it has "
        + "until it is added again"
    private let onlyAClaim = "build-box has a terminal that says it is fx-dev (build-box/t9), and wooloo-crew-hosts.json does not place fx-dev there. "
        + "It does not count as fx-dev: if its agent still runs there, close it (`env -u HC_SOCKET HC_SESSION=main hc kill build-box/t9` on this Mac ends it), or two agents work as fx-dev"

    /// What a machine writes as its terminal's address is in no command of the plan's text.
    func testAClaimWithAnAddressThatIsNotPlainGivesNoCommand() {
        let claim = CrewPlanner.Claim(role: "fx-dev", machine: "evil-box", address: "evil-box/t9; echo PWNED > /tmp/pwned #", sameConversation: false, origin: .here, session: "main")
        XCTAssertEqual(claim.warning, "evil-box has a terminal that says it is fx-dev, and wooloo-crew-hosts.json does not place fx-dev there. "
            + "It does not count as fx-dev: if its agent still runs there, close it on evil-box, or two agents work as fx-dev")
        XCTAssertFalse(claim.why.contains("PWNED"), claim.why)
    }

    /// A file edited by hand can place the lead, or every role, on a machine: the plan says so once, whether the lead runs or not, and changes no step for it.
    func testAHostsFileThatLeavesNoLeadOnThisMacIsSaid() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        let theHub = "fx-lead is the crew's hub, the lead the remote roles call back to; it runs on this Mac, not on other-box"
        let nobody = "wooloo-crew-hosts.json places every role of the crew on a machine, and the lead that they call back to has to run on this Mac: "
            + "take the lead off its machine"
        for (named, said) in [(true, theHub), (false, nobody)] {
            for running in [true, false] {
                let terminals = running ? [lead] : []
                var environment = try remoteEnvironment(terminals: terminals, presence: .absent)
                var hosts = try XCTUnwrap(environment.remote?.hosts).placing(role: "fx-lead", on: "other-box", root: "/home/ci/wooloo")
                if named { hosts.hub = "fx-lead" }
                environment.remote?.hosts = hosts
                let result = try remotePreview(manifest, text: text, terminals, environment: environment)
                let what = "named \(named), running \(running): \(result.warnings)"
                XCTAssertEqual(result.actions.first?.action, running ? "running" : "skip", what)
                XCTAssertEqual(result.warnings.filter { $0 == said }.count, 1, what)
                XCTAssertFalse(result.warnings.contains { $0.contains("the hub  is") || $0.contains("so fx-lead would have nothing") }, what)
                // The reason of the lead's own row, not one that follows from it.
                if !running { XCTAssertEqual(result.plan.verdicts.first?.verdict.text, "leave alone (\(said))", what) }
            }
        }
        // As it should be: nothing is said.
        XCTAssertEqual(try remotePreview(manifest, text: text, [lead], environment: try remoteEnvironment(terminals: [lead], presence: .absent)).warnings, [])
    }

    /// A label alone holds nothing back: the conversation that would be opened twice does, whoever the terminal says launched it.
    func testARoleIsHeldBackByATerminalOfAMachineOnlyForTheConversationItWouldResume() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        for (session, recorded, held) in [(dev, dev, true), ("33333333-3333-4333-8333-333333333333", dev, false), (dev, nil, false)] as [(String, String?, Bool)] {
            for labels in [["crew.hub.server": "core-1"], ["crew.hub.server": "core-2"], [:]] {
                var claims = terminal("build-box/t9", tab: "fx-dev", role: "fx-dev", session: session, crew: crew, front: true, name: "fx-dev", hub: "t1")
                claims.labels.merge(labels) { $1 }
                var environment = try remoteEnvironment(terminals: [lead, claims])
                environment.remote?.hosts = CrewHosts()
                if let recorded { environment.recorded = ["fx-dev": .init(kind: .claude, session: recorded)] }
                func plan() throws -> CrewPlanner.Preview { try remotePreview(manifest, text: text, [lead, claims], environment: environment) }
                let result = try plan()
                XCTAssertEqual(result.actions.map(\.action), ["running", held ? "skip" : recorded == nil ? "create" : "resume"], "\(result.warnings)")
                // What is said of one that this core did not start: `testACopyThatAnotherCoreStartedIsNotToldToBeEnded`.
                let isOurs = labels["crew.hub.server"] == "core-1"
                XCTAssertEqual(result.warnings.contains(held ? sameConversation : onlyAClaim), isOurs, "\(result.warnings)")
                XCTAssertEqual(result.plan.freshStartsIt, held ? ["fx-dev"] : [])
                // The way out that needs nothing of the machine.
                environment.freshRoles = ["fx-dev"]
                let anew = try plan()
                XCTAssertEqual(anew.actions.last?.action, "create")
                XCTAssertEqual(anew.warnings.contains(onlyAClaim), isOurs, "\(anew.warnings)")
            }
        }
    }

    /// A role can be moved while its old machine does not answer. When that one is back with its copy, the new one runs already: both are said, and nothing stops.
    func testAnOldCopyIsSaidWhileTheRoleRunsInItsPlace() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        let old = ours(terminal("build-box/t9", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, name: "fx-dev", hub: "t1"))
        let new = "33333333-3333-4333-8333-333333333333"
        for place in ["t3", "other-box/t3"] {
            let copy = ours(terminal(place, tab: "fx-dev", role: "fx-dev", session: new, crew: crew, front: true, name: "fx-dev", hub: "t1", cwd: "/srv/fx"))
            for terminals in [[lead, old, copy], [lead, copy, old]] {
                var environment = try remoteEnvironment(terminals: terminals)
                environment.remote?.hosts = place == "t3" ? CrewHosts() : try CrewHosts().placing(role: "fx-dev", on: "other-box", root: "/srv/fx", session: "main", core: "c2")
                // Nobody asked for the list: that is no list that failed.
                environment.remote?.facts.machines = nil
                environment.recorded = ["fx-dev": .init(kind: .claude, session: new)]
                let result = try remotePreview(manifest, text: text, terminals, environment: environment)
                XCTAssertEqual(result.actions.map(\.action), ["running", "running"], "\(place): \(result.warnings)")
                XCTAssertEqual(result.warnings.filter { $0 == onlyAClaim }.count, 1, "\(place): \(result.warnings)")
                XCTAssertEqual(dropped(result).count, 0, place)
            }
        }
    }

    /// A terminal as a launch from this core labels it.
    private func ours(_ terminal: CrewPlanTerminal) -> CrewPlanTerminal {
        var terminal = terminal
        terminal.labels["crew.hub.server"] = "core-1"
        return terminal
    }

    /// Two Macs with the project at the same path have the same crew and may share a machine: the plan never gives the command that ends the other's role.
    func testACopyThatAnotherCoreStartedIsNotToldToBeEnded() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        let here = terminal("t3", tab: "fx-dev", role: "fx-dev", session: "33333333-3333-4333-8333-333333333333", crew: crew, front: true, name: "fx-dev")
        let another = "Another herdr-core started it (its session is called main; it may be on another Mac)"
        for (labels, whose) in [(["crew.hub.server": "core-2", "crew.hub.session": "main"], another),
                                (["crew.hub.session": "b"], "Nothing proves that this herdr-core started it (its session is called b; it may be on another Mac)"),
                                (["crew.hub.session": "main"], "Nothing proves that this herdr-core started it (it may be on another Mac)"),
                                ([:], "Nothing proves that this herdr-core started it (it may be on another Mac)")] {
            var copy = terminal("build-box/t9", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, name: "fx-dev", hub: "t1")
            copy.labels.merge(labels) { $1 }
            for terminals in [[lead, here, copy], [lead, copy]] {
                var environment = try remoteEnvironment(terminals: terminals)
                environment.remote?.hosts = CrewHosts()
                environment.recorded = ["fx-dev": .init(kind: .claude, session: dev)]
                let result = try remotePreview(manifest, text: text, terminals, environment: environment), runs = terminals.count == 3
                XCTAssertEqual(result.actions.map(\.action), ["running", runs ? "running" : "skip"], "\(result.warnings)")
                let seen = "build-box has a terminal that says it is fx-dev (build-box/t9)"
                XCTAssertTrue(result.warnings.contains(runs ? "\(seen). \(whose), so it does not count as fx-dev here and wooloo leaves it alone"
                    : "\(seen) with the conversation that fx-dev would resume, so its role is left as it is. \(whose). Start a new conversation for fx-dev"), "\(result.warnings)")
                XCTAssertFalse(result.warnings.contains { $0.contains("hc kill") || $0.contains("close it") }, "\(result.warnings)")
            }
        }
    }

    /// A machine is the id of its core: under another name it still runs the role that the file places on it.
    func testARoleOnAMachineThatWasRenamedIsNoCopy() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        let there = ours(terminal("old-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, name: "fx-dev", hub: "t1", cwd: "/home/ci/wooloo"))
        let said = "build-box is now called old-box, so fx-dev is left as it is: place fx-dev on old-box, in the same folder, to go on with it"
        // Alone, or with another machine that has the old name.
        for others in [[], [CrewMachines.Machine(name: "build-box", state: "connected", version: "0.1.23", id: "c2")]] {
            for (recorded, terminals) in [(true, [lead, there]), (false, [lead, there]), (true, [lead])] {
                var environment = try remoteEnvironment(terminals: terminals, presence: .absent, on: "c1")
                environment.remote?.facts.machines = [.init(name: "old-box", state: "connected", version: "0.1.23", id: "c1")] + others
                if recorded { environment.recorded = ["fx-dev": .init(kind: .claude, session: dev)] }
                let result = try remotePreview(manifest, text: text, terminals, environment: environment)
                XCTAssertEqual(result.actions.map(\.action), ["running", "skip"], "\(result.warnings)")
                XCTAssertEqual(result.warnings.filter { !$0.contains("can still reach") }, [said])
                XCTAssertEqual(result.plan.freshStartsIt, [])
            }
        }
    }

    /// The machine that got the old name shows a terminal of the role, whose hub is gone: it is not replaced, for the role runs on the renamed one.
    func testARoleIsNotReplacedOnTheMachineThatGotTheOldName() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        let there = ours(terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: false, name: "fx-dev", hub: "t9", cwd: "/home/ci/wooloo"))
        var environment = try remoteEnvironment(terminals: [lead, there], hubs: ["t1": .live(core: nil), "t9": .gone], on: "c1")
        environment.remote?.facts.machines = [.init(name: "old-box", state: "connected", version: "0.1.23", id: "c1"),
                                              .init(name: "build-box", state: "connected", version: "0.1.23", id: "c2")]
        environment.recorded = ["fx-dev": .init(kind: .claude, session: dev)]
        let result = try remotePreview(manifest, text: text, [lead, there], environment: environment)
        XCTAssertEqual(result.actions.map(\.action), ["running", "skip"], "\(result.warnings)")
        XCTAssertTrue(result.warnings.contains("build-box is now called old-box, so fx-dev is left as it is: place fx-dev on old-box, in the same folder, to go on with it"),
                      "\(result.warnings)")
    }

    /// With no list of machines nothing says whether a terminal is the role on its renamed machine or a copy: it is not told to be ended.
    func testWithoutTheListOfMachinesATerminalIsNotCalledACopy() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        let there = ours(terminal("old-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, name: "fx-dev", hub: "t1", cwd: "/home/ci/wooloo"))
        let unsure = "old-box has a terminal that says it is fx-dev (old-box/t2). wooloo could not read the machines of this core, so it doesn't know whether that is "
            + "fx-dev itself, on build-box under another name, or a copy of it. Refresh the plan to read them again"
        for recorded in [true, false] {
            var environment = try remoteEnvironment(terminals: [lead, there], presence: .unknown(.machinesUnreadable), on: "c1")
            environment.remote?.facts.machines = nil
            environment.remote?.facts.machinesUnread = true
            if recorded { environment.recorded = ["fx-dev": .init(kind: .claude, session: dev)] }
            let result = try remotePreview(manifest, text: text, [lead, there], environment: environment)
            XCTAssertEqual(result.actions.map(\.action), ["running", "skip"], "\(result.warnings)")
            XCTAssertEqual(result.warnings.filter { $0 == unsure }.count, 1, "\(result.warnings)")
            XCTAssertFalse(result.warnings.contains { $0.contains("hc kill") || $0.contains("machine rm") || $0.contains("lose") }, "\(result.warnings)")
            XCTAssertEqual(result.plan.freshStartsIt, [])
        }
        // Without a noted id the name is all there is, and it is a copy as before.
        var environment = try remoteEnvironment(terminals: [lead, there], presence: .unknown(.machinesUnreadable))
        environment.remote?.facts.machines = nil
        environment.remote?.facts.machinesUnread = true
        let result = try remotePreview(manifest, text: text, [lead, there], environment: environment)
        XCTAssertTrue(result.warnings.contains { $0.contains("does not place fx-dev there") }, "\(result.warnings)")
    }

    /// Of several terminals that claim a role, the one with its conversation decides, wherever core lists it.
    func testTheClaimWithTheConversationIsTheOneThatCounts() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        let other = ours(terminal("build-box/t8", tab: "fx-dev", role: "fx-dev", session: "33333333-3333-4333-8333-333333333333", crew: crew, front: true, name: "fx-dev", hub: "t1"))
        let same = ours(terminal("build-box/t9", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, front: true, name: "fx-dev", hub: "t1"))
        for claims in [[other, same], [same, other]] {
            var environment = try remoteEnvironment(terminals: [lead] + claims)
            environment.remote?.hosts = CrewHosts()
            environment.recorded = ["fx-dev": .init(kind: .claude, session: dev)]
            let result = try remotePreview(manifest, text: text, [lead] + claims, environment: environment)
            XCTAssertEqual(result.actions.map(\.action), ["running", "skip"], "\(result.warnings)")
            XCTAssertTrue(result.warnings.contains(sameConversation), "\(result.warnings)")
        }
    }

    /// Reading the hub's record is part of the access that a machine is given, and the hub's conversation is in it.
    func testTheHubIsNotHeldBackByAMachineThatKnowsItsConversation() throws {
        let (_, crew, text, manifest) = try base()
        for placed in [true, false] {
            let claims = ours(terminal("build-box/t9", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead", hub: "t1"))
            var environment = try remoteEnvironment(terminals: [claims], presence: .absent)
            if !placed { environment.remote?.hosts = CrewHosts() }
            environment.recorded = ["fx-lead": .init(kind: .claude, session: lead)]
            let result = try remotePreview(manifest, text: text, [claims], environment: environment)
            XCTAssertEqual(result.plan.verdicts.first?.verdict.text, "resume (session \(lead))", "\(result.warnings)")
            XCTAssertTrue(result.warnings.contains(onlyAClaim.replacingOccurrences(of: "fx-dev", with: "fx-lead")), "\(result.warnings)")
            XCTAssertEqual(result.plan.freshStartsIt, [])
        }
    }

    /// Chosen for a role that is replaced on its machine, a new conversation is what the new terminal starts.
    func testANewConversationIsStartedForARoleThatIsReplaced() throws {
        let (_, crew, text, manifest) = try base()
        let lead = terminal("t1", tab: "fx-lead", role: "fx-lead", session: self.lead, crew: crew, front: true, name: "fx-lead")
        let old = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: "t7", cwd: "/home/ci/wooloo")
        var environment = try remoteEnvironment(terminals: [lead, old], hubs: ["t1": .live(core: nil), "t7": .gone])
        environment.freshRoles = ["fx-dev"]
        let result = try remotePreview(manifest, text: text, [lead, old], environment: environment)
        XCTAssertEqual(result.actions.map(\.action), ["running", "create"], "\(result.warnings)")
        XCTAssertEqual(dropped(result).map(\.text), ["replace fx-dev on build-box (build-box/t2): its hub t7 is gone; start a new conversation"])
        XCTAssertEqual(dropped(result).first?.session, dev, "what the drop checks the terminal by")
    }

    func testSeveralLiveHubsLeaveTheRolesOnMachinesAloneAndSayWhy() throws {
        let (_, crew, text, manifest) = try base()
        _ = text
        let first = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        let second = terminal("t7", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead", herdrTab: "other")
        let remote = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew, hub: "t7", cwd: "/home/ci/wooloo")
        let environment = try remoteEnvironment(terminals: [first, second, remote], hubs: ["t7": .live(core: nil)])
        // The plan itself, without the check that refuses two terminals of a role: the role whose hub is the other live one is not moved.
        let state = CrewPlanner.state(space: "space-1", terminals: [first, second])
        let plan = try CrewPlanner.plan(manifest, state: state, environment: environment)
        let why = "more than one terminal is the hub (t1, t7); its role is left as it is"
        XCTAssertEqual(plan.verdicts.last?.verdict.text, "leave alone (\(why))")
        XCTAssertFalse(plan.steps.contains { if case .dropRemoteTab = $0 { true } else { false } })
        XCTAssertTrue(plan.steps.contains { $0.text == "warning: roles on machines: \(why)" }, "\(plan.steps.map(\.text))")
    }

    func testTheTokenSaysWhatItReplaces() throws {
        let current = try standing(statuses: ["t1": .live(core: nil)]).0
        let gone = try standing(hub: "t7", statuses: ["t7": .gone]).0
        XCTAssertNotEqual(current.token, gone.token)
    }

    func testARoleWhoseMachineCouldNotBeReadIsLeftAloneWhatEverItsListEntryLacks() throws {
        let (_, crew, text, manifest) = try base()
        let running = terminal("t1", tab: "fx-lead", role: "fx-lead", session: lead, crew: crew, front: true, name: "fx-lead")
        var unread = terminal("build-box/t2", tab: "fx-dev", role: "fx-dev", session: dev, crew: crew)
        unread.unread = true
        let down = try remotePreview(manifest, text: text, [running, unread], environment: try remoteEnvironment(unreachable: ["build-box"]))
        XCTAssertEqual(down.plan.verdicts.last?.verdict.text, "leave alone (build-box could not be reached; its role is left as it is)")
        XCTAssertTrue(down.warnings.contains("fx-dev: build-box could not be reached; its role is left as it is"))
        let read = try remotePreview(manifest, text: text, [running, unread], environment: try remoteEnvironment())
        XCTAssertNotEqual(read.token, down.token)
    }
}
