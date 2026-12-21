import XCTest
@testable import wooloo

/// The editor's preview of what a draft starts each role with, made by the planner's own code.
final class CrewEffectiveLineTests: XCTestCase {
    private let root = "/x/repo"
    private static let base = """
    version = 1
    start_message = "Hello."

    [worktrees]
    dir = ".worktrees"
    base = "origin/main"

    [workspace]
    label = "fx"

    [board]
    tab = "fx-status"
    writer = "lead"

    [claude]
    effort = "high"

    [[roles]]
    name = "lead"
    prompt = "Lead {{NAME}}."

    [[roles]]
    name = "dev"
    prompt = "Dev {{NAME}}."
    """ + "\n"

    private func draft(_ edit: (inout CrewDraft) -> Void = { _ in }) throws -> CrewDraft {
        guard case .success(let manifest) = CrewManifest.parse(text: Self.base, root: root) else { throw CrewSaveError.changed }
        var draft = CrewDraft(reply: .native(root: root, manifest: manifest, exists: true, sibling: .missing))
        edit(&draft)
        return draft
    }

    private func preview(_ draft: CrewDraft, sibling: CrewManifestStore.Sibling = .missing,
                         skillInstalled: Bool = false) throws -> CrewOptionsPreview {
        try CrewOptionsPreview.make(draft, manifest: Self.base, sibling: sibling, root: root, skillInstalled: skillInstalled,
                                    canonical: { path in
            CrewClaudeOptions.Resolved(path: path, complete: true)
        })
    }

    func testNothingSetPassesTheCrewsModelOptionsAndWoolooDefaultMode() throws {
        let preview = try preview(try draft())
        XCTAssertEqual(preview.roles.map(\.name), ["lead", "dev"])
        XCTAssertNil(preview.problem)
        let lead = preview.roles[0]
        XCTAssertEqual(lead.options.map(\.key), ["effort", "permission_mode"])
        XCTAssertEqual(lead.options[0].origin, "project")
        XCTAssertEqual(lead.options[1].origin, "wooloo", "wooloo's own default when nothing is set")
        XCTAssertEqual(lead.options[1].values, ["auto"])
        XCTAssertNotNil(lead.options[1].sensitive, "It is confirmed before the start, as the plan says")
        XCTAssertTrue(lead.line.hasPrefix("claude --session-id "), lead.line)
        XCTAssertTrue(lead.line.contains("-n lead --append-system-prompt-file "), lead.line)
        XCTAssertTrue(lead.line.contains("--effort high --permission-mode auto"), lead.line)
        XCTAssertTrue(lead.line.hasSuffix(" Hello."), lead.line)
    }

    func testTheLineIsTheLaunchersWithTheSavedOptions() throws {
        let draft = try draft {
            $0.defaults.model = "opus"
            $0.defaults.permissionMode = "plan"
            $0.roles[0].claude.fallbackModel = "sonnet"
            $0.roles[1].claude.permissionMode = "acceptEdits"
            $0.roles[1].claude.allowedTools = ["Bash(git *)", "Read"]
            $0.roles[1].claude.addDir = ["/tmp/shared"]
            $0.roles[1].claude.agent = "builder"
        }
        let preview = try preview(draft)
        // What a save writes is what the preview was made from.
        let rendering = try CrewManifestEditor.render(draft, over: Self.base, root: root)
        let siblingText = try XCTUnwrap(try CrewClaudeOptionsEditor.render(draft, over: .missing, old: rendering.previous, new: rendering.manifest))
        let options = CrewClaudeOptions.make(CrewClaudeOptions.parse(siblingText, roleNames: ["lead", "dev"]).source,
                                             manifest: rendering.manifest,
                                             canonical: { CrewClaudeOptions.Resolved(path: $0, complete: true) })
        var environment = CrewPlanner.Environment()
        environment.claude = options
        for role in preview.roles {
            let expected = CrewLauncher.Run.launchLine(
                conversationName: role.name, prompt: CrewPlanner.promptPath(rendering.manifest, role.name),
                args: CrewPlanner.agentArguments(rendering.manifest, environment, role.name),
                session: CrewOptionsPreview.sessionPlaceholder, resume: false,
                message: rendering.manifest.startMessage(for: role.name))
            XCTAssertEqual(role.line, expected)
        }
        let lead = preview.roles[0]
        XCTAssertTrue(lead.line.contains("--model opus --effort high --fallback-model sonnet --permission-mode plan"), lead.line)
        let dev = preview.roles[1]
        XCTAssertTrue(dev.line.contains("--permission-mode acceptEdits --allowed-tools 'Bash(git *)' Read --add-dir /tmp/shared --agent builder -- Hello."), dev.line)
        // Where each option came from, and why it needs confirming.
        func option(_ role: CrewOptionsPreview.Role, _ key: String) -> CrewClaudeSummary.Option? { role.options.first { $0.key == key } }
        XCTAssertEqual(option(lead, "model")?.origin, "project")
        XCTAssertEqual(option(lead, "fallback_model")?.origin, "role")
        XCTAssertEqual(option(lead, "permission_mode")?.origin, "project")
        XCTAssertEqual(option(dev, "permission_mode")?.origin, "role")
        XCTAssertEqual(option(dev, "permission_mode")?.sensitive, "edits files without asking")
        XCTAssertEqual(option(dev, "allowed_tools")?.sensitive, "runs these tools without asking")
        XCTAssertNotNil(option(dev, "agent")?.sensitive)
        XCTAssertNil(option(lead, "permission_mode")?.sensitive)
        XCTAssertEqual(option(dev, "model")?.displayTitle, "Model")
        XCTAssertEqual(option(dev, "allowed_tools")?.displayTitle, "Allowed tools")
    }

    func testARenamedRoleIsShownUnderItsNewName() throws {
        let preview = try preview(try draft {
            $0.roles[1].name = "builder"
            $0.roles[1].claude.agent = "x"
        })
        XCTAssertEqual(preview.roles.map(\.name), ["lead", "builder"])
        XCTAssertTrue(preview.roles[1].line.contains("-n builder "), preview.roles[1].line)
    }

    func testAnOptionsFileWithProblemsIsReportedNotHidden() throws {
        let preview = try preview(try draft(), sibling: .text("[claude]\nallowed-tools = [\"Read\"]\n"))
        XCTAssertTrue(preview.problem?.contains("wooloo-crew.toml:2:1") == true, preview.problem ?? "nil")
        XCTAssertEqual(try self.preview(try draft(), sibling: .unreadable("must be a regular file")).problem,
                       ".herdr/wooloo-crew.toml: must be a regular file")
    }

    func testADraftThatCannotBeSavedHasNoPreview() throws {
        XCTAssertThrowsError(try preview(try draft { $0.defaults.permissionMode = "bypassPermissions" }))
    }

    func testAWorktreeRoleWithTheSkillInstalledGetsTheCheckoutAndTheSeparator() throws {
        let draft = try draft { $0.roles[1].worktree = true }
        let without = try preview(draft)
        XCTAssertFalse(without.roles[1].line.contains("--add-dir"), without.roles[1].line)
        let with = try preview(draft, skillInstalled: true)
        let rendering = try CrewManifestEditor.render(draft, over: Self.base, root: root)
        var environment = CrewPlanner.Environment()
        environment.skillInstalled = true
        environment.claude = CrewClaudeOptions.make(CrewClaudeOptions.Source(), manifest: rendering.manifest,
                                                    canonical: { CrewClaudeOptions.Resolved(path: $0, complete: true) })
        for role in with.roles {
            let expected = CrewLauncher.Run.launchLine(
                conversationName: role.name, prompt: CrewPlanner.promptPath(rendering.manifest, role.name),
                args: CrewPlanner.agentArguments(rendering.manifest, environment, role.name),
                session: CrewOptionsPreview.sessionPlaceholder, resume: false,
                message: rendering.manifest.startMessage(for: role.name))
            XCTAssertEqual(role.line, expected)
        }
        XCTAssertTrue(with.roles[1].line.contains("--add-dir \(root) -- Hello."), with.roles[1].line)
        XCTAssertFalse(with.roles[0].line.contains("--add-dir"), "Only a role in a worktree gets the checkout")
    }
}
