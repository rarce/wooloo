import XCTest
@testable import wooloo

/// The fields of `.herdr/crew.toml` the editor writes besides names and prompts.
final class CrewManifestFieldsTests: XCTestCase {
    private let root = "/x/repo"
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Crew/manifests")

    private func fixture(_ name: String) throws -> String {
        try String(contentsOf: Self.fixtures.appendingPathComponent(name + ".toml"), encoding: .utf8)
    }

    private func manifest(_ text: String) throws -> CrewManifest {
        switch CrewManifest.parse(text: text, root: root) {
        case .success(let manifest): return manifest
        case .failure(let errors): throw errors
        }
    }

    /// The draft the editor opens for `text`.
    private func draft(_ text: String) throws -> CrewDraft {
        CrewDraft(reply: .native(root: root, manifest: try manifest(text), exists: true, sibling: .missing))
    }

    private func render(_ text: String, _ edit: (inout CrewDraft) -> Void) throws -> String {
        var draft = try draft(text)
        edit(&draft)
        return try CrewManifestEditor.render(draft, over: text, root: root).text
    }

    private let allFixtures = ["base", "inline-roles", "worktrees", "claude-options", "toml-forms", "agy-tree",
                               "kind-empty-array", "kind-empty-table", "wiki-memory"]

    // MARK: Nothing changed

    func testADraftOfTheFileLeavesEveryByte() throws {
        for name in allFixtures {
            let text = try fixture(name)
            guard case .success = CrewManifest.parse(text: text, root: root), (try? manifest(text).isEditable) == true else { continue }
            XCTAssertEqual(try render(text) { _ in }, text, name)
        }
    }

    func testTheDraftOfAReplyCarriesTheFieldsOfTheFile() throws {
        let draft = try draft(try fixture("claude-options"))
        XCTAssertTrue(draft.editsFields)
        XCTAssertEqual(draft.defaults.model, "opus")
        XCTAssertEqual(draft.defaults.effort, "xhigh")
        XCTAssertEqual(draft.defaults.fallbackModel, "sonnet, haiku")
        XCTAssertEqual(draft.roles[1].extra, true)
        XCTAssertEqual(draft.roles[1].claude.model, "sonnet")
        XCTAssertNil(draft.roles[0].claude.model, "A role's own values only, not the ones it inherits")
        XCTAssertEqual(draft.roles[2].startMessage, "Hola, ¿listo?")
        XCTAssertTrue(draft.commonPrompt?.contains("{{STATUS}}") == true)
        let worktrees = try self.draft(try fixture("worktrees"))
        XCTAssertEqual(worktrees.roles.map(\.worktree), [false, true])
    }

    func testADraftWithoutTheFieldsLeavesThemAlone() throws {
        let text = try fixture("claude-options")
        var draft = try draft(text)
        draft.editsFields = false
        draft.defaults = CrewClaudeSettings()
        draft.roles[1].claude = CrewClaudeSettings()
        draft.commonPrompt = nil
        draft.roles[1].prompt = "Changed."
        let rendered = try CrewManifestEditor.render(draft, over: text, root: root).text
        XCTAssertEqual(rendered, text.replacingOccurrences(of: "'''You are {{NAME}}, a developer.'''", with: "\"Changed.\""))
    }

    // MARK: Role fields

    func testWorktreeAndExtraAreWrittenAfterTheRoleValues() throws {
        let text = try fixture("worktrees")
        let edited = try render(text) {
            $0.roles[0].worktree = true
            $0.roles[0].extra = true
            $0.roles[1].worktree = false
        }
        XCTAssertEqual(edited, text
            .replacingOccurrences(of: "prompt = \"Lead {{NAME}}.\"\n", with: "prompt = \"Lead {{NAME}}.\"\nworktree = true\nextra = true\n")
            .replacingOccurrences(of: "worktree = true\n\n", with: "\n").replacingOccurrences(of: "in its worktree.\"\nworktree = true\n", with: "in its worktree.\"\n"))
        let read = try manifest(edited)
        XCTAssertEqual(read.roles.map(\.worktree), [true, false])
        XCTAssertEqual(read.roles.map(\.extra), [true, false])
    }

    func testAWorktreeNeedsTheProjectsWorktreesTable() throws {
        XCTAssertThrowsError(try render(try fixture("base")) { $0.roles[0].worktree = true }) { error in
            XCTAssertTrue(error.localizedDescription.contains("asks for a worktree but [worktrees] is missing"), error.localizedDescription)
        }
    }

    func testARoleStartMessage() throws {
        let text = try fixture("claude-options")
        let edited = try render(text) {
            $0.roles[2].startMessage = nil
            $0.roles[0].startMessage = ""
            $0.roles[1].startMessage = "Dev, report."
        }
        XCTAssertEqual(edited, text
            .replacingOccurrences(of: "start_message = \"Hola, ¿listo?\"\n", with: "")
            .replacingOccurrences(of: "prompt = '''You are {{NAME}}, the lead, in {{REPO}}.'''\n", with: "prompt = '''You are {{NAME}}, the lead, in {{REPO}}.'''\nstart_message = \"\"\n")
            .replacingOccurrences(of: "extra = true\n", with: "extra = true\nstart_message = \"Dev, report.\"\n"))
        XCTAssertEqual(try manifest(edited).roles.map(\.startMessage), ["", "Dev, report.", nil])
        XCTAssertThrowsError(try render(text) { $0.roles[0].startMessage = "two\nlines" })
        XCTAssertThrowsError(try render(text) { $0.roles[0].startMessage = "-flag" })
    }

    // MARK: Project fields

    func testCommonPromptAndStartMessage() throws {
        let text = try fixture("base")
        let edited = try render(text) {
            $0.commonPrompt = "Be brief.\nThanks."
            $0.startMessage = nil
        }
        XCTAssertTrue(edited.contains("# Kept by every edit.\ncommon_prompt = \"\"\"\nBe brief.\nThanks.\"\"\"\n\n[workspace]"), edited)
        XCTAssertFalse(edited.contains("start_message"))
        let read = try manifest(edited)
        XCTAssertEqual(read.commonPrompt, "Be brief.\nThanks.")
        XCTAssertNil(read.startMessage)
        let added = try render(try fixture("worktrees")) {
            $0.commonPrompt = "Hello."
            $0.startMessage = "Go."
        }
        XCTAssertTrue(added.hasPrefix("version = 1\ncommon_prompt = \"Hello.\"\nstart_message = \"Go.\"\n\n[workspace]"), added)
    }

    func testTheCrewsModelOptions() throws {
        let base = try fixture("base")
        let edited = try render(base) {
            $0.defaults.model = "opus"
            $0.defaults.fallbackModel = "sonnet,haiku"
        }
        XCTAssertEqual(edited, base.replacingOccurrences(of: "[claude]\neffort = \"high\"\n", with: "[claude]\neffort = \"high\"\nmodel = \"opus\"\nfallback_model = \"sonnet,haiku\"\n"))
        let cleared = try render(base) { $0.defaults.effort = nil }
        XCTAssertEqual(cleared, base.replacingOccurrences(of: "[claude]\neffort = \"high\"\n\n", with: ""), "A table left with nothing goes")
        let created = try render(try fixture("worktrees")) { $0.defaults.effort = "low" }
        XCTAssertEqual(created, try fixture("worktrees") + "\n[claude]\neffort = \"low\"\n")
        XCTAssertThrowsError(try render(base) { $0.defaults.effort = "turbo" })
        XCTAssertThrowsError(try render(base) { $0.defaults.model = "-x" })
        XCTAssertThrowsError(try render(base) { $0.defaults.model = "" })
    }

    func testARolesOwnModelOptions() throws {
        let text = try fixture("claude-options")
        let edited = try render(text) {
            $0.roles[1].claude.model = "haiku"
            $0.roles[1].claude.fallbackModel = nil
            $0.roles[0].claude.effort = "low"
            $0.roles[2].claude.effort = nil
        }
        XCTAssertEqual(edited, text
            .replacingOccurrences(of: "model = \"sonnet\"\nfallback_model = \"haiku\"\n", with: "model = \"haiku\"\n")
            .replacingOccurrences(of: "\n[roles.claude]\neffort = \"max\"\n", with: "")
            .replacingOccurrences(of: "{{REPO}}.'''\n", with: "{{REPO}}.'''\n\n[roles.claude]\neffort = \"low\"\n"))
        let read = try manifest(edited)
        XCTAssertEqual(read.roles.map(\.claudeOverrides.effort), ["low", nil, nil])
        XCTAssertEqual(read.roles.map(\.claude.effort), ["low", "xhigh", "xhigh"], "The crew's default still reaches a role without its own")
    }

    func testInlineRolesTakeInlineTables() throws {
        let text = try fixture("inline-roles")
        let edited = try render(text) {
            $0.roles[0].claude.model = "opus"
            $0.roles[1].claude.effort = "low"
            $0.roles[0].extra = true
        }
        XCTAssertTrue(edited.contains("{ name = \"inl-a\", prompt = \"A {{NAME}}.\", extra = true, claude = { model = \"opus\" } }"), edited)
        XCTAssertTrue(edited.contains("claude = { model = \"haiku\", effort = \"low\" }"), edited)
        let cleared = try render(edited) { $0.roles[1].claude.model = nil }
        XCTAssertTrue(cleared.contains("claude = { effort = \"low\" }"), cleared)
        XCTAssertEqual(try manifest(cleared).roles.map(\.claudeOverrides.model), ["opus", nil])
    }

    func testRenamingAndEditingTogether() throws {
        let text = try fixture("claude-options")
        let edited = try render(text) {
            $0.roles[1].name = "builder"
            $0.roles[1].claude.model = "opus"
            $0.writer = $0.roles[0].id
        }
        let read = try manifest(edited)
        XCTAssertEqual(read.roles.map(\.name), ["fx-lead", "builder", "fx-reviewer"])
        XCTAssertEqual(read.roles[1].claudeOverrides.model, "opus")
        XCTAssertTrue(edited.contains("[roles.codex]\nmodel = \"kept-for-later\""), "Other subtables stay")
    }

    func testANewCrewTakesItsFieldsToo() throws {
        let reply = CrewReply.native(root: root, exists: false)
        var draft = CrewDraft(reply: reply)
        XCTAssertTrue(draft.editsFields)
        draft.defaults.model = "opus"
        draft.commonPrompt = "Be brief."
        draft.roles[0].claude.effort = "low"
        draft.roles[0].extra = true
        let rendering = try CrewManifestEditor.render(draft, over: nil, root: root)
        XCTAssertEqual(rendering.manifest.claude.model, "opus")
        XCTAssertEqual(rendering.manifest.commonPrompt, "Be brief.")
        XCTAssertEqual(rendering.manifest.roles[0].claudeOverrides.effort, "low")
        XCTAssertTrue(rendering.manifest.roles[0].extra)
        XCTAssertNil(rendering.previous)
    }

    // MARK: Reading back

    func testRandomFieldsReadBackExactly() throws {
        var generator = SplitMix(seed: 7_121_215)
        let models = ["opus", "sonnet", "claude-opus-5-5", "fable[1m]"]
        func pick<Value>(_ values: [Value], _ generator: inout SplitMix) -> Value? {
            generator.next() % 3 == 0 ? nil : values[Int(generator.next() % UInt64(values.count))]
        }
        func options(_ generator: inout SplitMix) -> CrewClaudeSettings {
            var settings = CrewClaudeSettings()
            settings.model = pick(models, &generator)
            settings.effort = pick(CrewManifest.ClaudeOptions.efforts, &generator)
            settings.fallbackModel = pick(["haiku", "sonnet, haiku"], &generator)
            return settings
        }
        for round in 0..<200 {
            let name = ["base", "inline-roles", "worktrees", "claude-options", "toml-forms"][round % 5]
            let text = try fixture(name)
            var draft = try draft(text)
            draft.commonPrompt = pick(["Be brief.", "Two\nlines {{STATUS}}.", ""], &generator)
            draft.startMessage = pick(["Go.", "Report."], &generator)
            draft.defaults = options(&generator)
            for index in draft.roles.indices {
                draft.roles[index].claude = options(&generator)
                draft.roles[index].extra = generator.next() % 2 == 0
                draft.roles[index].startMessage = pick(["", "Hi.", "Ready?"], &generator)
                if name == "worktrees" { draft.roles[index].worktree = generator.next() % 2 == 0 }
            }
            let rendering: CrewManifestEditor.Rendering
            do {
                rendering = try CrewManifestEditor.render(draft, over: text, root: root)
            } catch let error as CrewSaveError where error.localizedDescription.contains("Edit the file by hand") {
                // A key that cannot be added to, or removed from, dotted keys is refused whole.
                continue
            }
            let read = rendering.manifest
            XCTAssertEqual(read.commonPrompt, draft.commonPrompt, "\(name) round \(round)")
            XCTAssertEqual(read.startMessage, draft.startMessage, "\(name) round \(round)")
            XCTAssertEqual(read.claude, draft.defaults.manifestOptions, "\(name) round \(round)")
            for (role, drafted) in zip(read.roles, draft.roles) {
                XCTAssertEqual(role.worktree, drafted.worktree, "\(name) \(role.name) round \(round)")
                XCTAssertEqual(role.extra, drafted.extra, "\(name) \(role.name) round \(round)")
                XCTAssertEqual(role.startMessage, drafted.startMessage, "\(name) \(role.name) round \(round)")
                XCTAssertEqual(role.claudeOverrides, drafted.claude.manifestOptions, "\(name) \(role.name) round \(round)")
            }
            let again = try CrewManifestEditor.render(draft, over: rendering.text, root: root)
            XCTAssertEqual(again.text, rendering.text, "Saving it again changes nothing: \(name) round \(round)")
        }
    }
}
