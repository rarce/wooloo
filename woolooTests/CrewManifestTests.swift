import XCTest
@testable import wooloo

/// `CrewManifest` and `CrewTOML` against herdr-crew: the golden fixtures of
/// woolooTests/Fixtures/Crew (scripts/crew-fixtures.py) must be accepted and rejected as the pinned
/// helper did, at the same line and column; the rest ports `config.rs`'s unit tests.
final class CrewManifestTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Crew")

    // MARK: Golden fixtures

    private struct Case {
        let name: String
        let text: String
        let record: [String: Any]
    }

    /// Each `NN-<name>.json` reply of `scenario` with the `<name>.toml` it answered.
    private func cases(in scenario: String) throws -> [Case] {
        let directory = Self.fixtures.appendingPathComponent(scenario)
        return try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.first?.isNumber == true && $0.hasSuffix(".json") }.sorted()
            .map { file in
                let name = String(file.dropFirst(3).dropLast(5))
                let text = try String(contentsOf: directory.appendingPathComponent(name + ".toml"), encoding: .utf8)
                let record = try XCTUnwrap(JSONSerialization.jsonObject(
                    with: Data(contentsOf: directory.appendingPathComponent(file))) as? [String: Any])
                return Case(name: "\(scenario)/\(name)", text: text, record: record)
            }
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.fixtures.appendingPathComponent(path), encoding: .utf8)
    }

    private func reply(_ path: String) throws -> [String: Any] {
        let record = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixtures.appendingPathComponent(path)))
        return try XCTUnwrap((record as? [String: Any])?["stdout"] as? [String: Any], path)
    }

    /// The manifest matches what the helper reported for it.
    private func assertMatches(_ manifest: CrewManifest, _ reply: [String: Any], _ name: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let roles = reply["roles"] as? [[String: Any]] ?? []
        XCTAssertEqual(manifest.roles.map(\.name), roles.map { $0["name"] as? String ?? "" }, name, file: file, line: line)
        for (role, expected) in zip(manifest.roles, roles) {
            let (model, effort) = role.modelAndEffort
            XCTAssertEqual(role.kind.rawValue, expected["agent"] as? String, "\(name) \(role.name)", file: file, line: line)
            XCTAssertEqual(role.prompt, expected["prompt"] as? String, "\(name) \(role.name)", file: file, line: line)
            XCTAssertEqual(model, expected["model"] as? String, "\(name) \(role.name)", file: file, line: line)
            XCTAssertEqual(effort, expected["effort"] as? String, "\(name) \(role.name)", file: file, line: line)
            let checkout = role.worktree ? manifest.worktreePath(role.name) : manifest.root
            XCTAssertEqual(checkout, expected["checkout"] as? String, "\(name) \(role.name)", file: file, line: line)
        }
        XCTAssertEqual(manifest.board.writer, reply["writer"] as? String, name, file: file, line: line)
        XCTAssertEqual(manifest.isEditable, reply["supported"] as? Bool, name, file: file, line: line)
        XCTAssertEqual(manifest.isTree ? "Tree" : "Tabs", reply["topology"] as? String, name, file: file, line: line)
        XCTAssertEqual(manifest.usesWikiMemory ? "Wiki" : "JSON", reply["memory"] as? String, name, file: file, line: line)
        XCTAssertEqual(manifest.codexWorkers.map(\.name), reply["workers"] as? [String], name, file: file, line: line)
    }

    func testEveryManifestTheHelperAcceptedParsesToTheSameCrew() throws {
        var checked = 0
        for scenario in ["manifests", "rejected"] {
            for item in try cases(in: scenario) where item.record["exit"] as? Int == 0 {
                let reply = try XCTUnwrap(item.record["stdout"] as? [String: Any])
                switch CrewManifest.parse(text: item.text, root: "{ROOT}") {
                case .success(let manifest): assertMatches(manifest, reply, item.name)
                case .failure(let errors): XCTFail("\(item.name): \(errors)")
                }
                checked += 1
            }
        }
        // Replies recorded from other scenarios, for the manifests they were given.
        for (manifest, reply) in [("manifests/base.toml", "inspect/01-inspect.json"),
                                  ("manifests/base.toml", "start/01-plan.json"),
                                  ("manifests/worktrees.toml", "worktree/03-inspect-from-worktree.json"),
                                  ("save/crew-after-save.toml", "save/02-save.json"),
                                  ("save-new/crew-after-save.toml", "save-new/01-save.json")] {
            switch CrewManifest.parse(text: try text(manifest), root: "{ROOT}") {
            case .success(let parsed): assertMatches(parsed, try self.reply(reply), reply)
            case .failure(let errors): XCTFail("\(manifest): \(errors)")
            }
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 15)
    }

    func testEveryManifestTheHelperRejectedFailsWithTheSameErrors() throws {
        var positioned = 0
        let rejected = try cases(in: "rejected").filter { $0.record["exit"] as? Int != 0 }
        XCTAssertGreaterThanOrEqual(rejected.count, 30)
        for item in rejected {
            guard case .failure(let errors) = CrewManifest.parse(text: item.text, root: "{ROOT}") else {
                XCTFail("\(item.name) was accepted")
                continue
            }
            // herdr-crew prints one line per error: "herdr-crew: <file>[:line:col]: message".
            let stderr = try XCTUnwrap(item.record["stderr"] as? String)
                .replacingOccurrences(of: "herdr-crew: herdr-crew: ", with: "herdr-crew: ")
                .replacingOccurrences(of: #" by herdr-crew [0-9.]+ "#, with: " ", options: .regularExpression)
            let lines = stderr.split(separator: "\n").map { $0.replacingOccurrences(of: "herdr-crew: {ROOT}/", with: "") }
            XCTAssertEqual(errors.errors.map(\.description), lines, item.name)
            let first = try XCTUnwrap(lines.first)
            if let match = first.firstMatch(of: #/crew\.toml:(\d+):(\d+): /#) {
                XCTAssertEqual(errors.first.line, Int(match.1), item.name)
                XCTAssertEqual(errors.first.column, Int(match.2), item.name)
                positioned += 1
            } else {
                XCTAssertNil(errors.first.line, item.name)
            }
        }
        XCTAssertGreaterThanOrEqual(positioned, 15)
    }

    func testCrewsWithOtherAgentsTreesOrWikiMemoryAreReadOnlyWithTheReason() throws {
        for (fixture, reason) in [("rejected/read-only-codex-role.toml", "Codex roles (fx-dev)"),
                                  ("rejected/read-only-wiki-memory.toml", "Wiki memory"),
                                  ("rejected/read-only-codex-tree.toml", "Codex roles (fx-lead) and Codex tree topology"),
                                  ("manifests/pi-and-agy-roles.toml", "Agy and Pi roles (fx-dev, fx-agy)"),
                                  ("manifests/agy-tree.toml", "Agy roles (fx-lead) and agy tree topology")] {
            let manifest = try CrewManifest.parse(text: text(fixture), root: "/r").get()
            XCTAssertFalse(manifest.isEditable, fixture)
            XCTAssertEqual(manifest.readOnlyReason?.contains("because of its \(reason)."), true,
                           "\(fixture): \(manifest.readOnlyReason ?? "nil")")
        }
        XCTAssertNil(try CrewManifest.parse(text: text("manifests/base.toml"), root: "/r").get().readOnlyReason)
    }

    func testEveryTOMLFormIsReadWithItsValues() throws {
        let manifest = try CrewManifest.parse(text: text("manifests/toml-forms.toml"), root: "/r").get()
        XCTAssertEqual(manifest.commonPrompt, "Line one continues. Tab:\t, quote:\", unicode: é 😀, escape: \u{1B}, hex: A.\nBoard in {{STATUS}}.")
        XCTAssertEqual(manifest.startMessage, "Confirm «your» role, then wait.")
        XCTAssertEqual(manifest.label, "forms")
        XCTAssertEqual(manifest.board, CrewManifest.Board(tab: "forms-status", file: "./.herdr/board.json", writer: "forms-lead"))
        XCTAssertEqual(manifest.boardPath, "/r/./.herdr/board.json", "Joined as herdr-crew joins it")
        XCTAssertEqual(manifest.claude, CrewManifest.ClaudeOptions(model: "opus", effort: "max"))
        XCTAssertEqual(manifest.codex.additionalDirs, ["/tmp/shared", "relative/dir"])
        XCTAssertEqual(manifest.agy.sandbox, false)
        XCTAssertEqual(manifest.roles[0].prompt, "You are {{NAME}} in {{REPO}}; peers: {{PEERS}}; run {{LAUNCHER}}.")
        XCTAssertNil(manifest.startMessage(for: "forms-lead"), "An empty role message means none")
        XCTAssertEqual(manifest.startMessage(for: "forms-dev-3"), "Confirm «your» role, then wait.")
        XCTAssertEqual(manifest.roles[1].claudeOverrides, CrewManifest.ClaudeOptions(effort: "low"))
        XCTAssertEqual(manifest.roles[1].claude, CrewManifest.ClaudeOptions(model: "opus", effort: "low"))
    }

    // MARK: Ports of herdr-crew's config.rs tests

    private static let min = """
        version = 1
        [workspace]
        label = "p"
        [board]
        tab = "p-status"
        writer = "p-lead"
        [[roles]]
        name = "p-lead"
        prompt = '''You are {{NAME}}.'''

        """

    private static let worktrees = """
        # A project whose developer and reviewer work in their own worktrees and can have extra instances.
        version = 1

        common_prompt = '''
        The status board is {{STATUS}} (format in {{SCHEMA}}); only globex-lead writes it.
        '''

        [workspace]
        label = "globex"

        [board]
        tab = "globex-status"
        file = ".herdr/status.json"
        writer = "globex-lead"

        [worktrees]
        dir = ".worktrees"
        base = "origin/main"

        [[roles]]
        name = "globex-lead"
        prompt = '''
        You are {{NAME}}, the lead, in {{REPO}}. When more hands are needed, and only after the user
        agrees, run: {{LAUNCHER}} add globex-dev
        '''

        [[roles]]
        name = "globex-dev"
        prompt = '''
        You are {{NAME}}, a developer working in your own worktree.
        '''
        worktree = true
        extra = true

        [[roles]]
        name = "globex-reviewer"
        prompt = '''
        You are {{NAME}}, a reviewer working in your own worktree.
        '''
        worktree = true
        extra = true

        """

    private func parse(_ text: String, root: String = "/r/p") throws -> CrewManifest {
        try CrewManifest.parse(text: text, root: root).get()
    }

    private func errors(_ text: String) -> [CrewManifestError] {
        guard case .failure(let errors) = CrewManifest.parse(text: text, root: "/r/p") else {
            XCTFail("accepted:\n\(text)")
            return []
        }
        return errors.errors
    }

    private func messages(_ text: String) -> [String] { errors(text).map(\.message) }

    func testAcceptsTheExamples() throws {
        let manifest = try parse(Self.worktrees, root: "/r/globex")
        XCTAssertEqual(manifest.board.tab, "globex-status")
        XCTAssertEqual(manifest.worktrees, CrewManifest.Worktrees(dir: ".worktrees", remote: "origin", branch: "main"))
        let dev = try XCTUnwrap(manifest.role("globex-dev"))
        XCTAssertTrue(dev.extra && dev.worktree)
        XCTAssertTrue(manifest.commonPrompt?.contains("{{STATUS}}") == true)
    }

    func testMemoryDefaultsToJSONAndValidatesItsMode() throws {
        let plain = try parse(Self.min)
        XCTAssertEqual(plain.memory, .json)
        XCTAssertEqual(plain.boardPath, "/r/p/.herdr/status.json")
        let wiki = Self.min.replacingOccurrences(of: "[workspace]", with: "[memory]\nmode = \"wiki\"\n[workspace]")
        XCTAssertTrue(try parse(wiki).usesWikiMemory)

        let jsonMemory = Self.min.replacingOccurrences(of: "You are {{NAME}}.", with: "Memory {{MEMORY}} {{MEMORY_SCHEMA}}")
        XCTAssertEqual(messages(jsonMemory), [
            "roles[0].prompt: placeholder {{MEMORY}} needs [memory] mode = \"wiki\"",
            "roles[0].prompt: placeholder {{MEMORY_SCHEMA}} needs [memory] mode = \"wiki\"",
        ])
        XCTAssertNoThrow(try parse(jsonMemory.replacingOccurrences(of: "[workspace]", with: "[memory]\nmode = \"wiki\"\n[workspace]")))
        let sqlite = Self.min.replacingOccurrences(of: "[workspace]", with: "[memory]\nmode = \"sqlite\"\n[workspace]")
        XCTAssertEqual(messages(sqlite), ["memory.mode \"sqlite\": expected \"json\" or \"wiki\""])
        let backend = Self.min.replacingOccurrences(of: "[workspace]", with: "[memory]\nmode = \"wiki\"\nbackend = \"local\"\n[workspace]")
        XCTAssertEqual(messages(backend), ["unknown key \"backend\" in [memory]"])
    }

    func testBoardFileDefaults() throws {
        let manifest = try parse(Self.min)
        XCTAssertEqual(manifest.board.file, ".herdr/status.json")
        XCTAssertNil(manifest.commonPrompt)
    }

    func testBasicStringsAreAcceptedToo() throws {
        let text = Self.min.replacingOccurrences(of: "'''You are {{NAME}}.'''", with: "\"\"\"You are {{NAME}}.\\nBye.\"\"\"")
        XCTAssertEqual(try parse(text).roles[0].prompt, "You are {{NAME}}.\nBye.")
    }

    func testUnknownKeysAreReportedWithPositionAllAtOnce() {
        let worktree = errors(Self.min + "worktre = true\n")
        XCTAssertEqual(worktree.map(\.description), [".herdr/crew.toml:10:1: unknown key \"worktre\" in roles[0]"])
        let many = errors("zz = 1\n" + Self.min + "args = [\"-x\"]\n[roles.claude]\neffrot = \"low\"\n[roles.codex]\nmodle = \"x\"\n")
        XCTAssertEqual(many.map { "\($0.line!):\($0.column!) \($0.message)" }, [
            "1:1 unknown key \"zz\" in the top level",
            "11:1 unknown key \"args\" in roles[0]",
            "13:1 unknown key \"effrot\" in roles[0].claude",
            "15:1 unknown key \"modle\" in roles[0].codex",
        ])
    }

    func testClaudeOptionsHaveDefaultsRoleOverridesAndProblems() throws {
        let text = Self.min.replacingOccurrences(of: "version = 1", with: "version = 1\n[claude]\nmodel = \"opus\"\neffort = \"high\"")
        let manifest = try parse(text + "[roles.claude]\nmodel = \"sonnet\"\n")
        XCTAssertEqual(manifest.roles[0].claude, CrewManifest.ClaudeOptions(model: "sonnet", effort: "high"))
        XCTAssertEqual(manifest.roles[0].claudeOverrides, CrewManifest.ClaudeOptions(model: "sonnet"))
        XCTAssertEqual(messages(Self.min + "[roles.claude]\neffort = \"ultra\"\n"),
                       ["roles[0].claude.effort: expected one of low, medium, high, xhigh, max"])
        let bad = CrewManifest.ClaudeOptions(model: "--dangerously-skip-permissions", effort: "ultra", fallbackModel: "opus,")
        XCTAssertEqual(bad.problems.count, 3)
        XCTAssertTrue(CrewManifest.ClaudeOptions(model: "sonnet", effort: "high", fallbackModel: "opus,haiku").problems.isEmpty)
    }

    func testInactiveAgentOptionsArePreserved() throws {
        let manifest = try parse(Self.min + "[roles.codex]\nmodel = \"custom\"\n[roles.pi]\nmodel = \"sonnet\"\n")
        XCTAssertEqual(manifest.roles[0].kind, .claude)
        XCTAssertEqual(manifest.roles[0].codex.model, "custom")
        XCTAssertEqual(manifest.roles[0].pi.model, "sonnet")
        XCTAssertEqual(manifest.roles[0].modelAndEffort.model, nil)
        XCTAssertTrue(manifest.isEditable)
    }

    func testAgentDefaultsRoleOverridesAndExtras() throws {
        let text = Self.worktrees
            .replacingOccurrences(of: "version = 1", with: "version = 1\nkind = \"codex\"")
            .replacingOccurrences(of: "[workspace]", with: "[codex]\nmodel = \"account-model\"\nadditional_dirs = [\"/board\"]\n[workspace]")
            .replacingOccurrences(of: "name = \"globex-lead\"", with: "name = \"globex-lead\"\nkind = \"claude\"")
        let manifest = try parse(text, root: "/r/globex")
        XCTAssertEqual(manifest.roles.map(\.kind), [.claude, .codex, .codex])
        XCTAssertEqual(manifest.sessionRole("globex-dev-2")?.codex.model, "account-model")
        XCTAssertEqual(manifest.readOnlyReason?.contains("Codex roles (globex-dev, globex-reviewer)"), true)
    }

    func testPromptFilesAreGoneAndInvalidTOMLHasAPosition() {
        let prompt = errors(Self.min.replacingOccurrences(of: "'''You are {{NAME}}.'''", with: "[\"main.txt\"]"))
        XCTAssertEqual(prompt.count, 1)
        XCTAssertEqual(prompt.first?.line, 9)
        XCTAssertEqual(prompt.first?.message, "invalid type: sequence, expected a string")
        let invalid = errors("version = \n")
        XCTAssertEqual(invalid.count, 1)
        XCTAssertEqual(invalid.first?.line, 1)
    }

    func testVersionAndAllErrorsAtOnce() {
        XCTAssertEqual(messages(Self.min.replacingOccurrences(of: "version = 1", with: "version = 2")),
                       ["version 2 is not supported (supports 1)"])
        let text = Self.min.replacingOccurrences(of: "version = 1", with: "version = 3")
            .replacingOccurrences(of: "writer = \"p-lead\"", with: "writer = \"x\"")
        XCTAssertEqual(errors(text).count, 2)
    }

    func testRoleNameShape() {
        XCTAssertTrue(messages(Self.min.replacingOccurrences(of: "\"p-lead\"", with: "\"Lead_1\""))
            .contains("roles[0].name \"Lead_1\": must match [a-z][a-z0-9_-]{0,31}"))
        let long = Self.min.replacingOccurrences(of: "name = \"p-lead\"", with: "name = \"\(String(repeating: "a", count: 30))\"") + "extra = true\n"
        XCTAssertTrue(messages(long).contains { $0.contains("at most 29 characters") })
        XCTAssertTrue(CrewManifest.isAgentName("a" + String(repeating: "b", count: 31)))
        XCTAssertFalse(CrewManifest.isAgentName("a" + String(repeating: "b", count: 32)))
        XCTAssertFalse(CrewManifest.isAgentName("1a"))
        XCTAssertFalse(CrewManifest.isAgentName(""))
    }

    func testUniqueNamesExtraClashAndBoardTab() {
        let text = Self.min + "extra = true\n[[roles]]\nname = \"p-lead-2\"\nprompt = ''\n[[roles]]\nname = \"p-lead\"\nprompt = ''\n[[roles]]\nname = \"p-status\"\nprompt = ''\n"
        let found = messages(text)
        XCTAssertTrue(found.contains("roles[1].name \"p-lead-2\" clashes with the extra instances of p-lead"), "\(found)")
        XCTAssertTrue(found.contains("roles[2].name \"p-lead\" is repeated (already in roles[0])"), "\(found)")
        XCTAssertTrue(found.contains("board.tab \"p-status\" is the same as the name of roles[3]"), "\(found)")
    }

    func testAtLeastOneRoleAndTheWriterIsARole() {
        XCTAssertTrue(messages(Self.min.replacingOccurrences(of: "writer = \"p-lead\"", with: "writer = \"boss\""))
            .contains("board.writer \"boss\" is not a role in roles[]"))
        XCTAssertEqual(messages(Self.min.components(separatedBy: "[[roles]]")[0]), ["roles[] is empty: at least one role is needed"])
    }

    func testWorktreeNeedsTheTableAndABaseLikeRemoteBranch() {
        XCTAssertEqual(messages(Self.min + "worktree = true\n"), ["roles[0] p-lead asks for a worktree but [worktrees] is missing"])
        XCTAssertEqual(messages(Self.min.replacingOccurrences(of: "[[roles]]", with: "[worktrees]\ndir = \"w\"\nbase = \"main\"\n[[roles]]")),
                       ["worktrees.base \"main\": must look like remote/branch"])
    }

    func testGeneratedPathsStayInsideTheProjectAndOutsideGitMetadata() throws {
        for path in ["", ".", "..", "../outside.json", "sub/../../outside", "/tmp/outside", ".git/hooks/hook", "a/.GIT"] {
            for table in ["board", "worktrees"] {
                let text = table == "board"
                    ? Self.min.replacingOccurrences(of: "[board]", with: "[board]\nfile = \(CrewManifest.debugQuoted(path))")
                    : Self.min.replacingOccurrences(of: "[[roles]]", with: "[worktrees]\ndir = \(CrewManifest.debugQuoted(path))\nbase = 'origin/main'\n[[roles]]")
                XCTAssertTrue(messages(text).contains { $0.hasPrefix("\(table).") }, "\(table) \(path)")
            }
        }
        XCTAssertNoThrow(try parse(Self.min.replacingOccurrences(of: "[board]", with: "[board]\nfile = './nested/status.json'")))
        XCTAssertEqual(CrewManifest.relativePathProblem("."), "must name a path inside the project")
        XCTAssertEqual(CrewManifest.relativePathProblem("a/../b"), "must be relative to the project, without ..")
        XCTAssertEqual(CrewManifest.relativePathProblem("x/.git"), "must not point inside Git metadata (.git)")
    }

    func testUnknownPlaceholdersPointAtTheirLineAndColumn() {
        let text = Self.min
            .replacingOccurrences(of: "[workspace]", with: "common_prompt = '''\nBoard: {{STATUS}}.\nRun {{LAUNCH}}.\n'''\n[workspace]")
            .replacingOccurrences(of: "'''You are {{NAME}}.'''", with: "'''You are {{NAME}} in {{ROOT}}.'''")
        XCTAssertEqual(errors(text).map(\.description), [
            ".herdr/crew.toml:4:5: common_prompt: unknown placeholder {{LAUNCH}}",
            ".herdr/crew.toml:13:33: roles[0].prompt: unknown placeholder {{ROOT}}",
        ])
        let found = CrewManifest.placeholderNames(in: Array("a {{NAME}} b {{LAUNCH}} {{}} {{REPO".utf8))
        XCTAssertEqual(found.map(\.offset), [2, 13, 24])
        XCTAssertEqual(found.map(\.name), ["NAME", "LAUNCH", ""])
    }

    func testStartMessageTopLevelAndPerRole() throws {
        let text = Self.min.replacingOccurrences(of: "[workspace]", with: "start_message = '''Confirma tu rol «ahora» y espera.'''\n[workspace]")
            + "[[roles]]\nname = \"p-dev\"\nprompt = ''\nstart_message = 'Só tú'\n[[roles]]\nname = \"p-quiet\"\nprompt = ''\nstart_message = ''\n"
        let manifest = try parse(text)
        XCTAssertEqual(manifest.startMessage(for: "p-lead"), "Confirma tu rol «ahora» y espera.")
        XCTAssertEqual(manifest.startMessage(for: "p-dev"), "Só tú")
        XCTAssertNil(manifest.startMessage(for: "p-quiet"))
        XCTAssertNil(try parse(Self.min).startMessage(for: "p-lead"))
    }

    func testStartMessageIsOneShortLine() throws {
        let text = Self.min.replacingOccurrences(of: "[workspace]", with: "start_message = '''Línea «uno»\ny dos'''\n[workspace]")
            + "start_message = '\(String(repeating: "é", count: 101))'\n"
        XCTAssertEqual(errors(text).map(\.description), [
            ".herdr/crew.toml:2:17: start_message: must be one line, without control characters",
            ".herdr/crew.toml:12:17: roles[0].start_message: 202 bytes, at most 200",
        ])
        XCTAssertNoThrow(try parse(Self.min + "start_message = '\(String(repeating: "é", count: 100))'\n"))
        for control in ["a\\tb", "a\\u001bb", "a\\u007fb"] {
            XCTAssertEqual(errors(Self.min + "start_message = \"\(control)\"\n").map(\.description),
                           [".herdr/crew.toml:10:17: roles[0].start_message: must be one line, without control characters"], control)
        }
        XCTAssertEqual(messages(Self.min + "start_message = '--help'\n"),
                       ["roles[0].start_message: must not start with \"-\", which the agent would read as an option"])
    }

    func testSessionsOrderAndWorktreePaths() throws {
        let manifest = try parse(Self.worktrees, root: "/r/globex")
        XCTAssertEqual(manifest.sessionOrder("globex-reviewer")?.index, 2)
        XCTAssertEqual(manifest.sessionOrder("globex-dev-3")?.index, 1)
        XCTAssertEqual(manifest.sessionOrder("globex-dev-3")?.instance, 3)
        XCTAssertNil(manifest.sessionOrder("globex-lead-2"))
        XCTAssertNil(manifest.sessionOrder("globex-dev-1"))
        XCTAssertNil(manifest.sessionOrder("globex-dev-02"))
        XCTAssertTrue(manifest.isKnownTab("globex-status") && manifest.isKnownTab("globex-reviewer-2") && !manifest.isKnownTab("6"))
        XCTAssertEqual(manifest.worktreePath("globex-dev-2"), "/r/globex/.worktrees/globex-dev-2")
        XCTAssertEqual(CrewManifest.extraNumber("a-b-12", base: "a-b"), 12)
        XCTAssertNil(CrewManifest.extraNumber("a-b-99999999999", base: "a-b"))
    }

    func testPiRolesInheritOptionsAndCheckTheirLaunch() throws {
        let text = Self.worktrees.replacingOccurrences(of: "version = 1", with: "version = 1\nkind = \"pi\"")
            .replacingOccurrences(of: "[workspace]", with: "[pi]\nprovider = \"anthropic\"\nmodel = \"sonnet\"\nthinking = \"high\"\n[workspace]")
        let manifest = try parse(text, root: "/r/globex")
        XCTAssertTrue(manifest.roles.allSatisfy { $0.kind == .pi })
        XCTAssertEqual(manifest.sessionRole("globex-dev-2")?.pi.provider, "anthropic")
        XCTAssertEqual(messages(Self.min + "kind = \"pi\"\n[roles.pi]\nthinking = \"ultra\"\n"),
                       ["roles[0].pi.thinking: expected one of off, minimal, low, medium, high, xhigh, max"])
        XCTAssertEqual(messages(Self.min + "kind = \"pi\"\n[roles.pi]\nprovider = \"anthropic\"\n"),
                       ["roles[0].pi.provider: requires an effective model in [pi] or [roles.pi]"])
        let mention = "start_message = \"@p-lead: confirm your role\"\n"
        XCTAssertTrue(messages(Self.min + "kind = \"pi\"\n" + mention).contains { $0.contains("roles[0]: the start_message of a pi role") })
        XCTAssertNoThrow(try parse(Self.min + mention))
    }

    func testCodexWorkersOnlyInCodexTreeAndTreeRules() throws {
        let tree = "codex_tree = true\nkind = \"codex\"\n" + Self.min
        let workers = "[[codex_workers]]\nname = \"dev\"\nmodel = \"gpt-6-luna\"\n[[codex_workers]]\nname = \"reviewer\"\nreasoning_effort = \"high\"\n"
        let manifest = try parse(tree + workers)
        XCTAssertEqual(manifest.codexWorkers, [CrewManifest.CodexWorker(name: "dev", model: "gpt-6-luna", reasoningEffort: nil),
                                               CrewManifest.CodexWorker(name: "reviewer", model: nil, reasoningEffort: "high")])
        XCTAssertTrue(manifest.isTree)
        XCTAssertFalse(manifest.isKnownTab("dev"))
        XCTAssertTrue(messages("kind = \"codex\"\n" + Self.min + workers).contains("codex_workers applies only with codex_tree = true"))
        let contradiction = messages("codex_tree = true\nexperimental_codex_tree = false\nkind = \"codex\"\n" + Self.min + workers)
        XCTAssertFalse(contradiction.contains { $0.contains("codex_workers applies") })
        XCTAssertTrue(contradiction.contains { $0.contains("contradictory") })
        let bad = messages(tree + "[[codex_workers]]\nname = \"dev-a\"\n[[codex_workers]]\nname = \"dev-a\"\nreasoning_effort = \"huge\"\n")
        XCTAssertTrue(bad.contains { $0.contains("codex_workers[0].name \"dev-a\": must match") })
        XCTAssertTrue(bad.contains { $0.contains("codex_workers[1].name \"dev-a\" is repeated") })
        XCTAssertTrue(bad.contains { $0.contains("codex_workers[1].reasoning_effort: expected one of") })
        XCTAssertEqual(messages(tree + "[[codex_workers]]\nname = \"dev\"\nsandbox = \"read-only\"\n"),
                       ["unknown key \"sandbox\" in codex_workers[0]"])
        for suffix in ["extra = true\n", "worktree = true\n", "[[roles]]\nname = \"second\"\nprompt = \"Worker\"\n"] {
            XCTAssertTrue(messages(tree + suffix).contains { $0.contains("codex_tree requires exactly one Codex coordinator") }, suffix)
        }
        XCTAssertTrue(messages("agy_tree = true\n" + tree).contains("codex_tree and agy_tree cannot both be enabled"))
        let agyConflict = messages("agy_tree = true\nexperimental_agy_tree = false\n" + Self.min + "[[roles]]\nname = \"p-dev\"\nprompt = \"Dev\"\n")
        XCTAssertEqual(agyConflict, ["agy_tree and experimental_agy_tree cannot have contradictory values"])
        XCTAssertTrue(try parse("agy_tree = true\nexperimental_agy_tree = true\nkind = \"agy\"\n" + Self.min).agyTree)
        XCTAssertFalse(try parse("codex_tree = false\nexperimental_codex_tree = false\n" + Self.min).codexTree)
    }

    func testAgyOptionsDetectEffortConflicts() {
        XCTAssertNotNil(CrewManifest.AgyOptions(model: "gemini-4-neon-high", effort: "low").launchProblem)
        XCTAssertNotNil(CrewManifest.AgyOptions(model: "gemini-pro-orchestrator-neon", effort: "high").launchProblem)
        XCTAssertNil(CrewManifest.AgyOptions(model: "gemini-4-neon", effort: "high").launchProblem)
        XCTAssertEqual(CrewManifest.AgyOptions(model: "--print", effort: "ultra", mode: "turbo").problems.count, 3)
        XCTAssertEqual(CrewManifest.CodexOptions(model: "--exec", profile: "../other", approvalPolicy: "untrusted").problems.count, 3)
        XCTAssertTrue(CrewManifest.CodexOptions(reasoningEffort: "ultra").problems.isEmpty)
    }

    // MARK: TOML reader

    private func toml(_ text: String) throws -> CrewTOML.Table {
        try CrewTOML.parse(text).get()
    }

    private func tomlError(_ text: String) -> String {
        guard case .failure(let error) = CrewTOML.parse(text) else { return "accepted" }
        guard let offset = error.offset else { return "- \(error.message)" }
        let (line, column) = CrewTOML.lineColumn(in: text, offset: offset)
        return "\(line):\(column) \(error.message)"
    }

    func testSpansOfKeysValuesAndTables() throws {
        let text = "# c\nname = \"é\" # after\n[board]\ntab = 'x'\n\n[[roles]]\nname = \"a\"\n[roles.claude]\nmodel = \"m\"\n[[roles]]\nname = \"b\"\n"
        let bytes = Array(text.utf8)
        func source(_ span: Range<Int>) -> String { String(decoding: bytes[span], as: UTF8.self) }
        let root = try toml(text)
        XCTAssertEqual(root.kind, .root)
        let name = try XCTUnwrap(root.entry("name"))
        XCTAssertEqual(source(name.key.span), "name")
        XCTAssertEqual(source(name.item.span), "\"é\"")
        XCTAssertEqual(name.item.string, "é")
        let board = try XCTUnwrap(root["board"]?.table)
        XCTAssertEqual(board.kind, .header)
        XCTAssertEqual(source(try XCTUnwrap(board.header)), "[board]")
        XCTAssertEqual(source(try XCTUnwrap(board.section)), "[board]\ntab = 'x'\n\n")
        let roles = try XCTUnwrap(root["roles"]?.array)
        XCTAssertTrue(roles.isArrayOfTables)
        XCTAssertEqual(roles.items.map { source($0.span) }, ["[[roles]]", "[[roles]]"])
        let first = try XCTUnwrap(roles.items[0].table)
        XCTAssertEqual(source(try XCTUnwrap(first.section)), "[[roles]]\nname = \"a\"\n")
        let claude = try XCTUnwrap(first["claude"]?.table)
        XCTAssertEqual(source(try XCTUnwrap(claude.header)), "[roles.claude]")
        XCTAssertEqual(source(try XCTUnwrap(claude.section)), "[roles.claude]\nmodel = \"m\"\n")
        XCTAssertEqual(source(try XCTUnwrap(roles.items[1].table?.section)), "[[roles]]\nname = \"b\"\n")
        let dotted = try toml("a.b.c = 1\nx = { y = [1, 2], z = {} }\n")
        XCTAssertEqual(dotted["a"]?.table?.kind, .dotted)
        XCTAssertEqual(dotted["x"]?.table?.kind, .inline)
        XCTAssertEqual(dotted["x"]?.table?["y"]?.array?.items.count, 2)
        XCTAssertEqual(try toml("[a.b]\n")["a"]?.table?.kind, .implicit)
        XCTAssertEqual(root.keys, ["board", "name", "roles"], "Ordered by key, as herdr-crew's reader orders them")
    }

    func testStringsAndEscapes() throws {
        let table = try toml(#"""
        basic = "a\tb\nc\"d\\e\u00e9\U0001F600\x41\e\b\f\r"
        literal = 'C:\path\{{x}}'
        ml = """
        one \
           two
        three"""
        mll = '''
        raw \n ''quoted'' '''
        quotes = """a""b"""""
        "quoted key" = 1
        'literal key' = 2
        """#)
        XCTAssertEqual(table["basic"]?.string, "a\tb\nc\"d\\eé😀A\u{1B}\u{8}\u{C}\r")
        XCTAssertEqual(table["literal"]?.string, "C:\\path\\{{x}}")
        XCTAssertEqual(table["ml"]?.string, "one two\nthree")
        XCTAssertEqual(table["mll"]?.string, "raw \\n ''quoted'' ")
        XCTAssertEqual(table["quotes"]?.string, "a\"\"b\"\"")
        XCTAssertNotNil(table["quoted key"])
        XCTAssertNotNil(table["literal key"])
    }

    func testNumbersBooleansAndDates() throws {
        let table = try toml("""
            a = +1_000
            b = 0xDEAD_beef
            c = 0o755
            d = 0b1010
            e = -3.5e-2
            f = inf
            g = -nan
            h = true
            i = 1979-05-27T07:32:00.999-07:00
            j = 1979-05-27 07:32:00
            k = 07:32
            l = 99999999999999999999
            """)
        func integer(_ key: String) -> Int64? { if case .integer(let value)? = table[key]?.value { value.value } else { nil } }
        XCTAssertEqual(integer("a"), 1000)
        XCTAssertEqual(integer("b"), 0xDEADBEEF)
        XCTAssertEqual(integer("c"), 0o755)
        XCTAssertEqual(integer("d"), 10)
        XCTAssertNil(integer("l"), "Too large, kept as digits")
        if case .float(let value)? = table["e"]?.value { XCTAssertEqual(value.value, -0.035) } else { XCTFail("e") }
        if case .float(let value)? = table["f"]?.value { XCTAssertEqual(value.value, .infinity) } else { XCTFail("f") }
        if case .float(let value)? = table["g"]?.value { XCTAssertTrue(value.value.isNaN) } else { XCTFail("g") }
        XCTAssertEqual(table["h"]?.value, .boolean(true))
        XCTAssertEqual(table["i"]?.value, .datetime("1979-05-27T07:32:00.999-07:00"))
        XCTAssertEqual(table["j"]?.value, .datetime("1979-05-27 07:32:00"))
        XCTAssertEqual(table["k"]?.value, .datetime("07:32"))
    }

    /// Messages and positions recorded from herdr-crew's reader.
    func testErrorsCarryHerdrCrewsMessageAndPosition() {
        let cases: [(String, String)] = [
            ("version = \n", "1:11 string values must be quoted, expected literal string"),
            ("version 1\n", "1:9 key with no value, expected `=`"),
            ("version = 1\nversion = 2\n", "2:1 duplicate key"),
            ("[a]\n[a]\n", "2:2 duplicate key"),
            ("[workspace\n", "1:11 unclosed table, expected `]`"),
            ("[[roles\n", "1:8 unclosed array table, expected `]]`"),
            ("version = 1\n[[roles]\nname = \"x\"\n", "2:9 unclosed array table, expected `]`"),
            ("x = \"abc\n", "1:9 invalid basic string, expected `\"`"),
            ("x = 'abc\n", "1:9 invalid literal string, expected `'`"),
            ("x = \"a\\qb\"\n", "1:8 missing escaped value, expected `b`, `e`, `f`, `n`, `r`, `\\`, `\"`, `x`, `u`, `U`"),
            ("x = \"a\\u12\"\n", "1:11 too few unicode value digits, expected unicode hexadecimal value"),
            ("x = \"a\\uD800\"\n", "1:9 invalid value, expected unicode hexadecimal value"),
            ("version == 1\n", "1:10 extra `=`, expected nothing"),
            ("x = [1, 2\n", "1:10 unclosed array, expected `]`"),
            ("x = [,1]\n", "1:6 extra comma in array, expected value"),
            ("x = {a = 1\n", "1:11 unclosed inline table, expected `}`"),
            ("x = {a = 1, a = 2}\n", "1:13 duplicate key"),
            ("version = 01\n", "1:11 unexpected leading zero, expected nothing"),
            ("version = 1__0\n", "1:12 `_` may only go between digits, expected nothing"),
            ("version = 0X1\n", "1:11 radix must be lowercase, expected `0x`"),
            ("version = 1.\n", "1:13 invalid fraction, expected digits"),
            ("x = tru\n", "1:5 invalid boolean, expected `true`"),
            ("x = 1979-13-01\n", "1:5 invalid date, expected month between 01 and 12"),
            ("a.b = 1\n[a]\n", "2:2 duplicate key"),
            ("[a]\nb.c = 1\n[a.b]\n", "3:4 duplicate key"),
            ("a = 1\n[[a]]\n", "2:3 duplicate key"),
            ("version = 1\r\n x = 1\r", "2:8 carriage return must be followed by newline, expected newline"),
            ("# a\u{1}b\n", "1:4 invalid comment character, expected printable characters"),
            ("'''a''' = 1\n", "1:1 keys cannot be multi-line literal strings, expected basic string, literal string"),
            ("= 1\n", "1:1 unquoted keys cannot be empty, expected letters, numbers, `-`, `_`"),
            ("[]\n", "1:2 unquoted keys cannot be empty, expected letters, numbers, `-`, `_`"),
            ("]\n", "1:1 missing table open, expected `[`"),
            ("{ = 1\n", "1:1 invalid key-value pair, expected key"),
            ("x = \"\"\"a\\zb\"\"\"\n", "1:10 missing escaped value, expected `b`, `e`, `f`, `n`, `r`, `\\`, `\"`, `x`, `u`, `U`"),
            ("p = \"ñandú\"\nversion = 1 x\n", "2:11 string values must be quoted, expected literal string"),
            ("x = ++1\n", "1:6 redundant numeric sign, expected nothing"),
            ("x = -0x1\n", "1:5 integers with a radix cannot be signed, expected nothing"),
            ("x = 0o8\n", "1:7 invalid octal number"),
            ("x = [=]\n", "1:6 unexpected `=` in array, expected value, `]`"),
            ("x = {a = 1}\nx.b = 2\n", "2:1 cannot extend value of type inline table with a dotted key"),
            ("[a] x\n", "1:5 unexpected key or value, expected newline, `#`"),
            ("x = {a = 1 b = 2}\n", "1:14 extra assignment between key-value pairs, expected `,`"),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(tomlError(text), expected, text)
        }
    }

    func testLineAndColumnCountUnicodeScalars() {
        XCTAssertEqual(CrewTOML.lineColumn(in: "ab\nñé x", offset: 8).line, 2)
        XCTAssertEqual(CrewTOML.lineColumn(in: "ab\nñé x", offset: 8).column, 4)
        XCTAssertEqual(CrewTOML.lineColumn(in: "", offset: 0).column, 1)
    }

    // MARK: Root resolution

    func testMainRootResolvesLinkedWorktreesAndSubmodules() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        try sandbox.repository("main")
        try sandbox.repository("library")
        try sandbox.sh("git worktree add -q ../linked -b feature && mkdir -p ../linked/src", in: "main")
        try sandbox.sh("git -c protocol.file.allow=always submodule add -q ../library vendor/library", in: "main")
        let main = sandbox.path("main")

        let fromMain = try await CrewManifest.mainRoot(of: main)
        XCTAssertEqual(fromMain, main)
        let fromLinked = try await CrewManifest.mainRoot(of: sandbox.path("linked/src"))
        XCTAssertEqual(fromLinked, main)
        let fromSubmodule = try await CrewManifest.mainRoot(of: main + "/vendor/library")
        XCTAssertEqual(fromSubmodule, main + "/vendor/library", "A submodule is its own checkout")
        do {
            _ = try await CrewManifest.mainRoot(of: sandbox.base)
            XCTFail("Outside a repository")
        } catch {
            XCTAssertTrue("\(error)".contains("not inside a git repository"), "\(error)")
        }
    }

    /// toml's limits, recorded from herdr-crew: arrays and inline tables nest at most 80 deep,
    /// and a key has at most 80 parts. Far deeper input is an error, not a stack overflow.
    func testNestingAndKeyLengthStopAtTomlsRecursionLimit() {
        func array(_ depth: Int) -> String { "x = " + String(repeating: "[", count: depth) + String(repeating: "]", count: depth) + "\n" }
        func inline(_ depth: Int) -> String {
            "x = " + String(repeating: "{ a = ", count: depth) + "1" + String(repeating: " }", count: depth) + "\n"
        }
        func key(_ parts: Int) -> String { String(repeating: "a.", count: parts - 1) + "b = 1\n" }
        let limit = "cannot recurse further; max recursion depth met"
        XCTAssertEqual(tomlError(array(80)), "accepted")
        XCTAssertEqual(tomlError(array(81)), "1:85 \(limit)")
        XCTAssertEqual(tomlError(inline(80)), "accepted")
        XCTAssertEqual(tomlError(inline(81)), "1:\(5 + 80 * 6) \(limit)")
        XCTAssertEqual(tomlError("x = " + String(repeating: "[", count: 100_000)), "1:85 \(limit)")
        XCTAssertEqual(tomlError("x = " + String(repeating: "{ a = ", count: 100_000)), "1:\(5 + 80 * 6) \(limit)")
        XCTAssertEqual(tomlError(key(80)), "accepted")
        XCTAssertEqual(tomlError(key(81)), "- recursion limit")
        XCTAssertEqual(tomlError(key(10_000)), "- recursion limit")
        XCTAssertEqual(tomlError("[" + String(repeating: "a.", count: 80) + "b]\n"), "- recursion limit")
        XCTAssertEqual(tomlError("x = { " + String(repeating: "a.", count: 80) + "b = 1 }\n"), "- recursion limit")
    }

    /// Rust compares these by bytes; a combining mark after `/` or `-` must not hide it.
    func testPathsAndLeadingCharactersAreCheckedByBytes() {
        XCTAssertEqual(CrewManifest.relativePathProblem("../\u{301}x"), "must be relative to the project, without ..")
        XCTAssertEqual(CrewManifest.relativePathProblem("/\u{301}x"), "must be relative to the project, without ..")
        XCTAssertEqual(CrewManifest.relativePathProblem("a/\u{301}/../b"), "must be relative to the project, without ..")
        XCTAssertEqual(CrewManifest.relativePathProblem("a/.GIT/b"), "must not point inside Git metadata (.git)")
        XCTAssertNil(CrewManifest.relativePathProblem("a/.g\u{130}t"), "Only ASCII case is folded, as eq_ignore_ascii_case")
        XCTAssertEqual(CrewManifest.relativePathProblem("./."), "must name a path inside the project")
        XCTAssertNotNil(CrewManifest.startMessageProblem("-\u{301}x"))
        XCTAssertFalse(CrewManifest.ClaudeOptions(model: "-\u{301}-dangerously-skip-permissions").problems.isEmpty)
        XCTAssertNil(CrewManifest.extraNumber("dev-\u{301}2", base: "dev"))
        XCTAssertNil(CrewManifest.extraNumber("dev\u{301}-2", base: "dev"))
        XCTAssertEqual(CrewManifest.extraNumber("dev-12", base: "dev"), 12)
        // As Rust's `{:?}` prints them (checked with rustc 1.100).
        XCTAssertEqual(CrewManifest.debugQuoted("a\u{301}b \u{a0}\u{3000}\u{200d}\u{feff}\u{ad}é😀\t\""),
                       "\"a\\u{301}b \\u{a0}\\u{3000}\\u{200d}\\u{feff}\\u{ad}é😀\\t\\\"\"")
    }

    /// herdr-crew's `load_config` refuses a symlinked `.herdr` or `crew.toml`, and anything but
    /// a regular file, before reading it.
    func testReadRefusesSymlinksAndNonRegularFiles() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let fileManager = FileManager.default
        try sandbox.write([".herdr/crew.toml": Self.min], in: "elsewhere")
        try sandbox.write(["README.md": "x\n"], in: "linked-dir")
        try fileManager.createSymbolicLink(atPath: sandbox.path("linked-dir") + "/.herdr", withDestinationPath: sandbox.path("elsewhere") + "/.herdr")
        try sandbox.write(["README.md": "x\n"], in: "linked-file")
        try fileManager.createDirectory(atPath: sandbox.path("linked-file") + "/.herdr", withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(atPath: sandbox.path("linked-file") + "/.herdr/crew.toml", withDestinationPath: sandbox.path("elsewhere") + "/.herdr/crew.toml")
        try sandbox.write(["README.md": "x\n"], in: "directory")
        try fileManager.createDirectory(atPath: sandbox.path("directory") + "/.herdr/crew.toml", withIntermediateDirectories: true)
        func message(_ root: String) async throws -> String? {
            guard case .failure(let errors)? = try await CrewManifest.read(root: sandbox.path(root)) else { return nil }
            XCTAssertNil(errors.errors.first?.line)
            return errors.errors.first?.message
        }
        let directory = try await message("linked-dir")
        XCTAssertTrue(directory?.hasSuffix("/linked-dir/.herdr must not be a symlink") == true, directory ?? "accepted")
        let file = try await message("linked-file")
        XCTAssertTrue(file?.hasSuffix("/linked-file/.herdr/crew.toml must not be a symlink") == true, file ?? "accepted")
        let notFile = try await message("directory")
        XCTAssertTrue(notFile?.hasSuffix("/directory/.herdr/crew.toml must be a regular file") == true, notFile ?? "accepted")
        let fine = try await CrewManifest.read(root: sandbox.path("elsewhere"))
        XCTAssertEqual(try fine?.get().roles.map(\.name), ["p-lead"])
    }

    func testReadReturnsNilWithoutAManifest() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        try sandbox.write(["README.md": "x\n"], in: "empty")
        let none = try await CrewManifest.read(root: sandbox.path("empty"))
        XCTAssertNil(none)
        try sandbox.write([".herdr/crew.toml": Self.min], in: "empty")
        let found = try await CrewManifest.read(root: sandbox.path("empty"))
        XCTAssertEqual(try found?.get().roles.map(\.name), ["p-lead"])
    }
}
