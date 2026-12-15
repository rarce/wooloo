import XCTest
@testable import wooloo

/// The writer of `.herdr/wooloo-crew.toml`: what it keeps, what it changes, and that the phase 9
/// parser reads back exactly what the draft meant.
final class CrewClaudeOptionsEditorTests: XCTestCase {
    private let root = "/x/repo"
    private static let base = """
    version = 1

    [workspace]
    label = "fx"

    [board]
    tab = "fx-status"
    writer = "lead"

    [[roles]]
    name = "lead"
    prompt = "Lead {{NAME}}."

    [[roles]]
    name = "dev"
    prompt = "Dev {{NAME}}."

    [[roles]]
    name = "qa"
    prompt = "Odd {{NAME}}."
    """ + "\n"

    private func manifest(_ text: String = CrewClaudeOptionsEditorTests.base) throws -> CrewManifest {
        switch CrewManifest.parse(text: text, root: root) {
        case .success(let manifest): return manifest
        case .failure(let errors): throw errors
        }
    }

    /// A draft of the base crew, its roles as `names` (an `original:name` pair renames one).
    private func draft(_ names: [String] = ["lead", "dev", "qa"], over text: String = CrewClaudeOptionsEditorTests.base,
                       _ edit: (inout CrewDraft) -> Void = { _ in }) throws -> CrewDraft {
        var draft = try CrewManifestEditorTests.draft(try manifest(text).roles.map {
            CrewDraft.Role(original: $0.name, name: $0.name, prompt: $0.prompt)
        }, writer: "lead")
        draft.roles = names.map { name in
            let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
            let original = parts.count == 2 ? parts[0] : name
            let known = draft.roles.first { $0.name == original }
            return CrewDraft.Role(original: known == nil ? nil : original, name: parts.last ?? name,
                                  prompt: known?.prompt ?? "New {{NAME}}.")
        }
        draft.writer = draft.roles.first { $0.name == "lead" }?.id ?? draft.roles.first?.id
        draft.editsFields = true
        edit(&draft)
        return draft
    }

    private func draft(_ edit: (inout CrewDraft) -> Void) throws -> CrewDraft { try draft(["lead", "dev", "qa"], edit) }

    /// The options file after saving `draft` over `sibling`, through the same render the store uses.
    private func render(_ draft: CrewDraft, over sibling: String?, manifest text: String = CrewClaudeOptionsEditorTests.base) throws -> String? {
        let rendering = try CrewManifestEditor.render(draft, over: text, root: root)
        return try CrewClaudeOptionsEditor.render(draft, over: sibling.map { .text($0) } ?? .missing,
                                                  old: rendering.previous, new: rendering.manifest)
    }

    private func source(_ text: String, roles: [String] = ["lead", "dev", "qa"]) -> CrewClaudeOptions.Source {
        let read = CrewClaudeOptions.parse(text, roleNames: Set(roles))
        XCTAssertEqual(read.problems, [])
        return read.source
    }

    // MARK: Creating the file

    func testNothingSetCreatesNothing() throws {
        XCTAssertNil(try render(try draft(), over: nil))
    }

    func testTheFileIsCreatedWhenAnOptionIsSet() throws {
        let text = try XCTUnwrap(try render(try draft { $0.defaults.permissionMode = "plan" }, over: nil))
        XCTAssertTrue(text.hasPrefix("# Claude Code options for the crews wooloo starts."), text)
        XCTAssertTrue(text.contains("herdr-crew does not read this file"), text)
        XCTAssertTrue(text.contains("\n\n[claude]\npermission_mode = \"plan\"\n"), text)
        var expected = CrewClaudeOptions.Source()
        expected.project.permissionMode = .plan
        XCTAssertEqual(source(text), expected)
    }

    func testEveryKeyIsWrittenAndReadBack() throws {
        let text = try XCTUnwrap(try render(try draft {
            $0.defaults.permissionMode = "acceptEdits"
            $0.defaults.allowedTools = ["Bash(git *)", "Read"]
            $0.defaults.disallowedTools = []
            $0.defaults.tools = ["Bash", "Edit"]
            $0.defaults.addDir = ["../shared"]
            $0.defaults.agent = "reviewer"
            $0.roles[1].claude.permissionMode = "default"
            $0.roles[1].claude.agent = "dev-agent"
            $0.roles[2].claude.addDir = ["/tmp/x y"]
        }, over: nil))
        let read = source(text)
        XCTAssertEqual(read.project.permissionMode, .acceptEdits)
        XCTAssertEqual(read.project.allowedTools, ["Bash(git *)", "Read"])
        XCTAssertEqual(read.project.disallowedTools, [], "An empty list is a value, not an absent one")
        XCTAssertEqual(read.project.tools, ["Bash", "Edit"])
        XCTAssertEqual(read.project.addDir, ["../shared"])
        XCTAssertEqual(read.project.agent, "reviewer")
        XCTAssertEqual(read.roles["dev"]?.permissionMode, .default)
        XCTAssertEqual(read.roles["dev"]?.agent, "dev-agent")
        XCTAssertEqual(read.roles["qa"]?.addDir, ["/tmp/x y"])
        XCTAssertNil(read.roles["lead"])
        XCTAssertTrue(text.contains("[roles.dev]"), text)
        XCTAssertTrue(text.contains("[roles.qa]"), text)
        // The project's table comes before the roles'.
        XCTAssertLessThan(try XCTUnwrap(text.range(of: "[claude]")).lowerBound, try XCTUnwrap(text.range(of: "[roles.dev]")).lowerBound)
    }

    func testSavingTheSameDraftAgainChangesNothing() throws {
        let edit: (inout CrewDraft) -> Void = {
            $0.defaults.permissionMode = "plan"
            $0.roles[1].claude.allowedTools = ["Read"]
        }
        let text = try XCTUnwrap(try render(try draft(edit), over: nil))
        XCTAssertNil(try render(try draft(edit), over: text))
    }

    // MARK: Keeping what is there

    private let existing = """
    # Mine: keep this.
    [claude]
    # The usual mode.
    permission_mode = "plan"   # trailing

    # The developer.
    [roles.dev]
    allowed_tools = [
      "Read",   # a comment inside
      "Grep",
    ]
    agent = "builder"

    [roles.lead]
    tools = ["Bash"]
    """ + "\n"

    func testAChangedValueKeepsEverythingElse() throws {
        let text = try XCTUnwrap(try render(try draft {
            $0.defaults.permissionMode = "plan"
            $0.roles[1].claude.allowedTools = ["Read", "Grep"]
            $0.roles[1].claude.agent = "builder"
            $0.roles[1].claude.permissionMode = "auto"
            $0.roles[0].claude.tools = ["Bash"]
        }, over: existing))
        XCTAssertEqual(text, existing.replacingOccurrences(of: "agent = \"builder\"\n", with: "agent = \"builder\"\npermission_mode = \"auto\"\n"),
                       "Only the new key is added, after the last value of its table")
    }

    func testAClearedKeyLosesItsLineAndNothingElse() throws {
        let text = try XCTUnwrap(try render(try draft {
            $0.defaults.permissionMode = "plan"
            $0.roles[1].claude.allowedTools = ["Read", "Grep"]
            $0.roles[0].claude.tools = ["Bash"]
        }, over: existing))
        XCTAssertEqual(text, existing.replacingOccurrences(of: "agent = \"builder\"\n", with: ""))
    }

    func testATableLeftWithNothingGoesWithItsBlankLine() throws {
        let text = try XCTUnwrap(try render(try draft {
            $0.defaults.permissionMode = "plan"
            $0.roles[1].claude.allowedTools = ["Read", "Grep"]
            $0.roles[1].claude.agent = "builder"
        }, over: existing))
        XCTAssertEqual(text, existing.replacingOccurrences(of: "\n[roles.lead]\ntools = [\"Bash\"]\n", with: ""))
        var kept = CrewClaudeOptions.Source()
        kept.project.permissionMode = .plan
        kept.roles["dev"] = CrewClaudeOptions.Source.Values(allowedTools: ["Read", "Grep"], agent: "builder")
        XCTAssertEqual(source(text), kept)
    }

    func testATableWithACommentIsKeptWhenItsKeysGo() throws {
        let text = try XCTUnwrap(try render(try draft { $0.defaults.permissionMode = nil
            $0.roles[1].claude.allowedTools = ["Read", "Grep"]
            $0.roles[1].claude.agent = "builder"
            $0.roles[0].claude.tools = ["Bash"] }, over: existing))
        XCTAssertTrue(text.contains("# The usual mode.\n[claude]") == false)
        XCTAssertTrue(text.contains("[claude]\n# The usual mode.\n"), "The table with a comment keeps its header: \(text)")
        XCTAssertFalse(text.contains("permission_mode = \"plan\""))
        XCTAssertTrue(text.contains("# Mine: keep this."))
    }

    func testANewRoleTableIsAddedAtTheEnd() throws {
        let text = try XCTUnwrap(try render(try draft {
            $0.defaults.permissionMode = "plan"
            $0.roles[1].claude.allowedTools = ["Read", "Grep"]
            $0.roles[1].claude.agent = "builder"
            $0.roles[0].claude.tools = ["Bash"]
            $0.roles[2].claude.agent = "odd"
        }, over: existing))
        XCTAssertEqual(text, existing + "\n[roles.qa]\nagent = \"odd\"\n")
    }

    func testAMissingProjectTableComesBeforeTheFirstRoleAndKeepsItsComment() throws {
        let file = "# Top.\n\n# The developer.\n[roles.dev]\nagent = \"b\"\n"
        let text = try XCTUnwrap(try render(try draft {
            $0.defaults.tools = ["Read"]
            $0.roles[1].claude.agent = "b"
        }, over: file))
        XCTAssertEqual(text, "# Top.\n\n[claude]\ntools = [\"Read\"]\n\n# The developer.\n[roles.dev]\nagent = \"b\"\n")
    }

    func testAFileWithoutATrailingNewlineIsExtended() throws {
        let file = "[roles.dev]\nagent = \"b\""
        let text = try XCTUnwrap(try render(try draft {
            $0.roles[1].claude.agent = "b"
            $0.roles[1].claude.tools = ["Read"]
            $0.roles[0].claude.agent = "a"
        }, over: file))
        XCTAssertEqual(text, "[roles.dev]\nagent = \"b\"\ntools = [\"Read\"]\n\n[roles.lead]\nagent = \"a\"\n")
    }

    func testCRLFIsKept() throws {
        let file = "[roles.dev]\r\nagent = \"b\"\r\n"
        let text = try XCTUnwrap(try render(try draft {
            $0.roles[1].claude.agent = "b"
            $0.roles[1].claude.tools = ["Read"]
            $0.roles[0].claude.agent = "a"
        }, over: file))
        XCTAssertEqual(text, "[roles.dev]\r\nagent = \"b\"\r\ntools = [\"Read\"]\r\n\r\n[roles.lead]\r\nagent = \"a\"\r\n")
    }

    func testInlineAndDottedFormsAreEdited() throws {
        let file = "claude = { permission_mode = \"plan\", agent = \"a\" }\n[roles]\ndev = { tools = [\"Read\"] }\n"
        let text = try XCTUnwrap(try render(try draft {
            $0.defaults.permissionMode = "plan"
            $0.defaults.addDir = ["../x"]
            $0.roles[1].claude.tools = ["Read", "Edit"]
        }, over: file))
        XCTAssertEqual(text, "claude = { permission_mode = \"plan\", add_dir = [\"../x\"] }\n[roles]\ndev = { tools = [\"Read\", \"Edit\"] }\n")
        let dotted = try XCTUnwrap(try render(try draft { $0.roles[1].claude.agent = "b" }, over: "[roles]\ndev.agent = \"a\"\n"))
        XCTAssertEqual(dotted, "[roles]\ndev.agent = \"b\"\n")
        XCTAssertThrowsError(try render(try draft { $0.roles[1].claude.agent = "b"
            $0.roles[1].claude.tools = ["x"] }, over: "[roles]\ndev.agent = \"a\"\n"), "A key added to dotted keys is refused rather than guessed")
    }

    // MARK: Renaming and removing roles

    func testRenamingARoleRenamesItsTable() throws {
        let draft = try draft(["lead", "dev:builder", "qa"]) {
            $0.defaults.permissionMode = "plan"
            $0.roles[1].claude.allowedTools = ["Read", "Grep"]
            $0.roles[1].claude.agent = "builder"
            $0.roles[0].claude.tools = ["Bash"]
        }
        let text = try XCTUnwrap(try render(draft, over: existing))
        XCTAssertEqual(text, existing.replacingOccurrences(of: "[roles.dev]", with: "[roles.builder]"))
        XCTAssertEqual(source(text, roles: ["lead", "builder", "qa"]).roles["builder"]?.agent, "builder")
    }

    func testRenamingARoleThatHasNoEntryChangesNothing() throws {
        XCTAssertNil(try render(try draft(["lead", "dev:builder", "qa"]) { $0.defaults.agent = "a" }, over: "[claude]\nagent = \"a\"\n"))
        XCTAssertNil(try render(try draft(["lead", "dev:builder", "qa"]), over: nil))
    }

    func testRenamingAndEditingTogether() throws {
        let text = try XCTUnwrap(try render(try draft(["lead", "dev:builder", "qa"]) {
            $0.defaults.permissionMode = "plan"
            $0.roles[1].claude.allowedTools = ["Read"]
            $0.roles[1].claude.agent = "builder"
            $0.roles[0].claude.tools = ["Bash"]
        }, over: existing))
        let read = source(text, roles: ["lead", "builder", "qa"])
        XCTAssertEqual(read.roles["builder"], CrewClaudeOptions.Source.Values(allowedTools: ["Read"], agent: "builder"))
        XCTAssertTrue(text.contains("[roles.builder]"))
    }

    func testRolesSwappingNamesSwapTheirTables() throws {
        let file = "[roles.lead]\nagent = \"l\"\n\n[roles.dev]\nagent = \"d\"\n"
        let draft = try draft(["lead:dev", "dev:lead", "qa"]) {
            $0.roles[0].claude.agent = "l"
            $0.roles[1].claude.agent = "d"
        }
        let text = try XCTUnwrap(try render(draft, over: file))
        XCTAssertEqual(text, "[roles.dev]\nagent = \"l\"\n\n[roles.lead]\nagent = \"d\"\n")
    }

    func testRemovingARoleRemovesItsTable() throws {
        let text = try XCTUnwrap(try render(try draft(["lead", "qa"]) {
            $0.defaults.permissionMode = "plan"
            $0.roles[0].claude.tools = ["Bash"]
        }, over: existing))
        XCTAssertEqual(text, existing.replacingOccurrences(of: "\n# The developer.\n[roles.dev]\nallowed_tools = [\n  \"Read\",   # a comment inside\n  \"Grep\",\n]\nagent = \"builder\"\n", with: ""))
        XCTAssertNil(source(text, roles: ["lead", "qa"]).roles["dev"])
    }

    func testRemovingARoleAndAddingAnotherOfItsNameDoesNotInheritItsOptions() throws {
        let file = "[roles.dev]\nagent = \"old\"\n"
        let draft = try draft(["lead", "dev", "qa"]) { $0.roles[1] = CrewDraft.Role(original: nil, name: "dev", prompt: "New.") }
        let text = try XCTUnwrap(try render(draft, over: file))
        XCTAssertFalse(text.contains("old"), "Replacing dev by a new dev is not a rename: \(text)")
        XCTAssertNil(source(text).roles["dev"])
    }

    func testKeysAreQuotedOnlyWhenTheyMustBe() {
        XCTAssertEqual(CrewTOMLEdit.key("dev-1_a"), "dev-1_a")
        XCTAssertEqual(CrewTOMLEdit.key("my role"), "\"my role\"")
        XCTAssertEqual(CrewTOMLEdit.key(""), "\"\"")
        XCTAssertEqual(CrewTOMLEdit.key("a.b"), "\"a.b\"")
    }

    // MARK: Refusals

    func testAFileWithProblemsCannotBeEdited() throws {
        let broken = "[claude]\nallowed-tools = [\"Read\"]\n"
        XCTAssertThrowsError(try render(try draft { $0.defaults.permissionMode = "plan" }, over: broken)) { error in
            XCTAssertTrue(error.localizedDescription.contains(".herdr/wooloo-crew.toml:2:1"), error.localizedDescription)
        }
        XCTAssertThrowsError(try render(try draft(["lead", "dev:x", "qa"]), over: broken), "A rename needs the file too")
        XCTAssertNil(try render(try draft(), over: broken), "A save that leaves the options alone goes through")
        XCTAssertThrowsError(try render(try draft(["lead", "dev:x", "qa"]), over: "not toml ["))
        XCTAssertThrowsError(try CrewClaudeOptionsEditor.render(try draft { $0.defaults.permissionMode = "plan" },
                                                                over: .unreadable("must be a regular file"), old: try manifest(),
                                                                new: try manifest()))
    }

    func testOptionsThatCannotBeEnteredAreRefused() throws {
        for (name, change) in [
            ("bypass", { (d: inout CrewDraft) in d.defaults.permissionMode = "bypassPermissions" }),
            ("unknown mode", { $0.roles[0].claude.permissionMode = "yolo" }),
            ("flag", { $0.defaults.allowedTools = ["--settings"] }),
            ("empty", { $0.defaults.tools = [""] }),
            ("home", { $0.defaults.addDir = ["~/x"] }),
            ("agent", { $0.roles[1].claude.agent = "../x" }),
            ("too many", { $0.defaults.disallowedTools = (0..<65).map { "T\($0)" } }),
            ("control", { $0.defaults.allowedTools = ["a\nb"] }),
        ] as [(String, (inout CrewDraft) -> Void)] {
            XCTAssertThrowsError(try render(try draft(change), over: nil), name)
        }
        XCTAssertNil(CrewClaudeOptionsEditor.problem(of: CrewClaudeSettings()))
    }

    // MARK: Reading back

    /// Every combination of what a file can hold and what a draft can ask for reads back as asked.
    func testRandomDraftsReadBackExactly() throws {
        var generator = SplitMix(seed: 20_261_215)
        let modes = ["default", "manual", "acceptEdits", "auto", "plan", "dontAsk"]
        let layouts = [
            "", "# only a comment\n", "[claude]\n", "[roles.dev]\n",
            "[claude]\npermission_mode = \"plan\"\n\n[roles.lead]\nagent = \"x\"\ntools = [\"A\"]\n\n[roles.dev]\n",
            "# top\n[roles.qa]\nadd_dir = [\"a\"]  # c\n\n# end\n",
            "claude = { agent = \"a\" }\n[roles]\nlead = { tools = [] }\ndev.agent = \"d\"\n",
        ]
        func settings(_ generator: inout SplitMix) -> CrewClaudeSettings {
            var s = CrewClaudeSettings()
            func list(_ generator: inout SplitMix) -> [String]? {
                generator.next() % 3 == 0 ? nil : (0..<Int(generator.next() % 3)).map { _ in "T\(generator.next() % 9)(x *)" }
            }
            if generator.next() % 2 == 0 { s.permissionMode = modes[Int(generator.next() % UInt64(modes.count))] }
            s.allowedTools = list(&generator)
            s.disallowedTools = list(&generator)
            s.tools = list(&generator)
            s.addDir = list(&generator)
            if generator.next() % 3 == 0 { s.agent = "agent\(generator.next() % 4)" }
            return s
        }
        for round in 0..<300 {
            let layout = layouts[round % layouts.count]
            let current = CrewClaudeOptions.parse(layout, roleNames: ["lead", "dev", "qa"])
            guard current.problems.isEmpty else { continue }
            let names = [["lead", "dev", "qa"], ["lead", "dev:d2", "qa"], ["dev", "lead:l2"], ["lead", "qa:z"], ["lead", "new"]][Int(generator.next() % 5)]
            var draft = try self.draft(names)
            draft.defaults = settings(&generator)
            for index in draft.roles.indices { draft.roles[index].claude = settings(&generator) }
            let result: String?
            do {
                result = try render(draft, over: layout.isEmpty ? nil : layout)
            } catch let error as CrewSaveError where round % layouts.count == 6 && error.localizedDescription.contains("Edit the file by hand") {
                // Dotted keys cannot take another key or be removed; nothing is written.
                continue
            } catch {
                XCTFail("round \(round), names \(names), \(error)\nfrom:\n\(layout)\nproject \(draft.defaults)\nroles \(draft.roles.map(\.claude))")
                continue
            }
            let text = result ?? layout
            var expected = CrewClaudeOptions.Source(project: draft.defaults.siblingValues)
            for role in draft.roles where !role.claude.siblingValues.isEmpty { expected.roles[role.name] = role.claude.siblingValues }
            let read = CrewClaudeOptions.parse(text, roleNames: Set(draft.roles.map(\.name)))
            XCTAssertEqual(read.problems, [], "round \(round)\n\(text)")
            var got = read.source
            got.roles = got.roles.filter { !$0.value.isEmpty }
            XCTAssertEqual(got, expected, "round \(round), names \(names)\nfrom:\n\(layout)\nto:\n\(text)")
            if result != nil, !text.isEmpty, draft.roles.allSatisfy({ $0.original == $0.name }) {
                XCTAssertNil(try render(draft, over: text), "Saving it again changes nothing, round \(round)")
            }
        }
    }
}

/// A deterministic generator, so a failing round can be replayed.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
