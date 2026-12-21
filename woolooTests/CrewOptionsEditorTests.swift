import XCTest
@testable import wooloo

/// The words and conversions behind the options editor's views.
final class CrewOptionsEditorTests: XCTestCase {
    func testAListIsOneEntryALine() {
        XCTAssertEqual(CrewOptionsText.lines(nil), "")
        XCTAssertEqual(CrewOptionsText.lines(["Read", "Bash(git *)"]), "Read\nBash(git *)")
        XCTAssertEqual(CrewOptionsText.list(from: "Read\n  Bash(git *)  \n\n\nGrep\n"), ["Read", "Bash(git *)", "Grep"])
        XCTAssertEqual(CrewOptionsText.list(from: ""), [])
        XCTAssertEqual(CrewOptionsText.list(from: "a\r\nb"), ["a", "b"])
        let entries = ["Bash(git *)", "Edit"]
        XCTAssertEqual(CrewOptionsText.list(from: CrewOptionsText.lines(entries)), entries)
    }

    func testTheCrewToolsWarningNamesWhatIsMissing() {
        XCTAssertNil(CrewOptionsText.crewToolsWarning(tools: nil, disallowed: nil), "Nothing set: Claude has them")
        XCTAssertNil(CrewOptionsText.crewToolsWarning(tools: ["Bash", "SendMessage", "ListAgents"], disallowed: ["WebFetch"]))
        XCTAssertNil(CrewOptionsText.crewToolsWarning(tools: ["default"], disallowed: nil), "default is every built-in tool")
        let none = CrewOptionsText.crewToolsWarning(tools: [], disallowed: nil)
        XCTAssertEqual(none, "SendMessage and ListAgents are not available with these options, which cuts a role off from the "
                       + "crew’s messaging. It can still run wooloo-crew send, only if Bash is allowed.")
        let one = CrewOptionsText.crewToolsWarning(tools: ["Read", "SendMessage"], disallowed: nil)
        XCTAssertTrue(one?.hasPrefix("ListAgents is not available") == true, one ?? "nil")
        let blocked = CrewOptionsText.crewToolsWarning(tools: nil, disallowed: ["WebFetch", "SendMessage"])
        XCTAssertTrue(blocked?.hasPrefix("SendMessage is not available") == true, blocked ?? "nil")
        // Both ways of losing the same tool name it once.
        let both = CrewOptionsText.crewToolsWarning(tools: ["Read"], disallowed: ["ListAgents"])
        XCTAssertTrue(both?.hasPrefix("SendMessage and ListAgents are not available") == true, both ?? "nil")
    }

    func testThePlanWarnsFromTheOptionsARoleStartsWith() {
        func role(_ options: [(String, [String])]) -> CrewClaudeSummary.Role {
            CrewClaudeSummary.Role(name: "dev", options: options.map {
                CrewClaudeSummary.Option(key: $0.0, values: $0.1, origin: "role", sensitive: nil)
            })
        }
        XCTAssertNil(CrewOptionsText.crewToolsWarning(role([("permission_mode", ["default"])])))
        XCTAssertNotNil(CrewOptionsText.crewToolsWarning(role([("tools", [])])), "An empty list is no tools")
        XCTAssertNotNil(CrewOptionsText.crewToolsWarning(role([("tools", ["Bash"])])))
        XCTAssertNotNil(CrewOptionsText.crewToolsWarning(role([("disallowed_tools", ["ListAgents"])])))
    }

    func testAcceptEditsSaysItAsksAboutWoolooCrew() {
        XCTAssertNotNil(CrewOptionsText.modeNote("acceptEdits"))
        XCTAssertNil(CrewOptionsText.modeNote("auto"))
        XCTAssertNil(CrewOptionsText.modeNote(nil))
    }

    func testTheOptionsProblemIsTheRefusalOrTheFilesOwn() {
        let file = CrewOptionsPreview(roles: [], problem: ".herdr/wooloo-crew.toml:3:1: unknown key")
        XCTAssertEqual(CrewOptionsText.previewProblem(preview: file, problem: nil), file.problem)
        XCTAssertEqual(CrewOptionsText.previewProblem(preview: file, problem: "refused"), "refused")
        XCTAssertNil(CrewOptionsText.previewProblem(preview: CrewOptionsPreview(roles: [], problem: nil), problem: nil))
        XCTAssertNil(CrewOptionsText.previewProblem(preview: nil, problem: nil))
    }

    func testTheOptionsFilesReasonSaysTheFileOnce() {
        for root in ["/work/repo", "/Users/me/My Projects/repo"] {
            let path = "\(root)/.herdr/wooloo-crew.toml"
            XCTAssertEqual(CrewManifestStore.reason(of: "\(path) must not be a symlink", root: root), "must not be a symlink", root)
            XCTAssertEqual(CrewManifestStore.reason(of: "\(path) must be a regular file", root: root), "must be a regular file", root)
            XCTAssertEqual(CrewManifestStore.reason(of: "could not open \(path): Permission denied", root: root),
                           "could not open .herdr/wooloo-crew.toml: Permission denied", root)
            // A directory above it is not the file: its own message stands.
            XCTAssertEqual(CrewManifestStore.reason(of: "\(root)/.herdr must not be a symlink", root: root),
                           "\(root)/.herdr must not be a symlink")
        }
        XCTAssertEqual(CrewManifestStore.reason(of: "stream did not contain valid UTF-8", root: "/work/repo"),
                       "stream did not contain valid UTF-8")
        // The message holds the resolved path, of which the given one can be the tail (/var is /private/var).
        let real = "/private/var/x/.herdr/wooloo-crew.toml"
        XCTAssertEqual(CrewManifestStore.reason(of: "\(real) must not be a symlink", root: "/var/x"), "must not be a symlink")
        XCTAssertEqual(CrewManifestStore.reason(of: "could not open \(real): Permission denied", root: "/var/x"),
                       "could not open .herdr/wooloo-crew.toml: Permission denied")
        let spaced = "/private/var/My Projects/x/.herdr/wooloo-crew.toml"
        XCTAssertEqual(CrewManifestStore.reason(of: "\(spaced) must be a regular file", root: "/var/My Projects/x"), "must be a regular file")
        XCTAssertEqual(CrewManifestStore.reason(of: "could not read \(spaced): Input/output error", root: "/var/My Projects/x"),
                       "could not read .herdr/wooloo-crew.toml: Input/output error")
    }

    func testASymlinkedOptionsFileIsReportedOnce() throws {
        // A name with a space, as a project under "My Projects" has.
        let parent = NSTemporaryDirectory() + "wooloo reason \(UUID().uuidString)"
        let root = parent + "/My Projects/repo"
        defer { try? FileManager.default.removeItem(atPath: parent) }
        try FileManager.default.createDirectory(atPath: root + "/.herdr", withIntermediateDirectories: true)
        try "x = 1\n".write(toFile: root + "/elsewhere.toml", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: root + "/.herdr/wooloo-crew.toml", withDestinationPath: root + "/elsewhere.toml")
        guard case .unreadable(let reason) = CrewManifestStore.readSibling(root: root) else { return XCTFail("followed the link") }
        XCTAssertEqual(reason, "must not be a symlink")
        let shown = CrewReply.Editable.parse(.unreadable(reason), roleNames: []).problem
        XCTAssertEqual(shown, ".herdr/wooloo-crew.toml: must not be a symlink")
    }

    func testAProblemTheSheetAlreadySaysIsNotSaidTwice() {
        let file = CrewOptionsPreview(roles: [], problem: ".herdr/wooloo-crew.toml:3:1: unknown key")
        XCTAssertNil(CrewOptionsText.previewProblem(preview: file, problem: nil, shown: file.problem))
        XCTAssertEqual(CrewOptionsText.previewProblem(preview: file, problem: nil, shown: "another"), file.problem)
        XCTAssertEqual(CrewOptionsText.previewProblem(preview: file, problem: "refused", shown: file.problem), "refused")
    }

    func testToolsAreMatchedWhereverTheyAreWrittenInAnEntry() {
        // Claude takes several names, comma or space separated, in one argument.
        XCTAssertNil(CrewOptionsText.crewToolsWarning(tools: ["Read,SendMessage,ListAgents"], disallowed: nil))
        XCTAssertNil(CrewOptionsText.crewToolsWarning(tools: ["Bash SendMessage ListAgents"], disallowed: nil))
        XCTAssertNil(CrewOptionsText.crewToolsWarning(tools: ["Read, default"], disallowed: nil))
        XCTAssertTrue(CrewOptionsText.crewToolsWarning(tools: ["Bash SendMessage"], disallowed: nil)?
            .hasPrefix("ListAgents is not available") == true)
        XCTAssertTrue(CrewOptionsText.crewToolsWarning(tools: nil, disallowed: ["WebFetch,SendMessage"])?
            .hasPrefix("SendMessage is not available") == true)
    }

    func testEveryModeHasAName() {
        for mode in CrewClaudeOptions.PermissionMode.allCases {
            XCTAssertNotEqual(CrewOptionsText.modeTitle(mode.rawValue), mode.rawValue.isEmpty ? "" : "\u{0}")
        }
        XCTAssertEqual(CrewOptionsText.modeTitle("acceptEdits"), "Accept edits")
        XCTAssertEqual(CrewOptionsText.modeTitle("future-mode"), "future-mode", "A mode wooloo does not know is shown as it is")
    }

    func testTheModeWarningsAreThePlansReasons() {
        // The same words the start's confirmation uses, so the editor never promises less.
        let source = CrewClaudeOptions.Source(project: .init(permissionMode: .acceptEdits))
        guard case .success(let manifest) = CrewManifest.parse(text: """
        version = 1
        [workspace]
        label = "x"
        [board]
        tab = "t"
        writer = "a"
        [[roles]]
        name = "a"
        prompt = "p"
        """, root: "/x/r") else { return XCTFail() }
        let options = CrewClaudeOptions.make(source, manifest: manifest, canonical: { .init(path: $0, complete: true) })
        XCTAssertEqual(options.roles[0].options.first { $0.key == .permissionMode }?.sensitive, CrewOptionsText.modeWarning("acceptEdits"))
        var auto = source
        auto.project.permissionMode = .auto
        let second = CrewClaudeOptions.make(auto, manifest: manifest, canonical: { .init(path: $0, complete: true) })
        XCTAssertEqual(second.roles[0].options.first { $0.key == .permissionMode }?.sensitive, CrewOptionsText.modeWarning("auto"))
        XCTAssertNil(CrewOptionsText.modeWarning("plan"))
        XCTAssertNil(CrewOptionsText.modeWarning(nil))
        // Nothing set is Auto, with the same warning in the plan as in the editor.
        let unset = CrewClaudeOptions.make(CrewClaudeOptions.Source(), manifest: manifest, canonical: { .init(path: $0, complete: true) })
        XCTAssertEqual(unset.roles[0].options.first { $0.key == .permissionMode }?.sensitive,
                       CrewOptionsText.modeWarning(CrewOptionsText.effectiveMode(own: nil, inherited: nil), defaulted: true))
    }

    func testAModeThatIsNotSetReadsAsWoolooDefaultAndNotAsClaudes() {
        XCTAssertEqual(CrewOptionsText.modeOrigin(inherited: nil), "wooloo default (Auto)")
        XCTAssertEqual(CrewOptionsText.modeOrigin(inherited: "Plan"), "crew default: Plan")
        XCTAssertEqual(CrewOptionsText.effectiveMode(own: nil, inherited: nil), "auto")
        XCTAssertEqual(CrewOptionsText.effectiveMode(own: nil, inherited: "plan"), "plan")
        XCTAssertEqual(CrewOptionsText.effectiveMode(own: "default", inherited: "plan"), "default")
        // The model rows still say Claude's: nothing of wooloo's stands behind an unset model.
        XCTAssertEqual(CrewOptionsText.origin(own: false, inherited: nil), "Claude’s configured default")
    }

    func testWhereAValueComesFrom() {
        XCTAssertEqual(CrewOptionsText.origin(own: true, inherited: "opus"), "set here")
        XCTAssertEqual(CrewOptionsText.origin(own: false, inherited: "opus"), "crew default: opus")
        XCTAssertEqual(CrewOptionsText.origin(own: false, inherited: nil), "Claude’s configured default")
    }

    func testTheOptionsFileWarningAppliesOnlyWhenSomethingIsSetThere() throws {
        let reply = CrewReply.native(root: "/x/r", exists: false)
        var draft = CrewDraft(reply: reply)
        XCTAssertFalse(CrewOptionsText.setsSiblingOptions(draft))
        draft.defaults.model = "opus"
        XCTAssertFalse(CrewOptionsText.setsSiblingOptions(draft), "A model goes to crew.toml, which herdr-crew reads")
        draft.roles[0].claude.tools = []
        XCTAssertTrue(CrewOptionsText.setsSiblingOptions(draft))
        XCTAssertTrue(CrewOptionsText.ignoredByHelper.contains("herdr-crew ignores .herdr/wooloo-crew.toml"))
    }

    func testTheSaveBlockerNamesWhatIsWrongWithAField() throws {
        var draft = CrewDraft(reply: .native(root: "/x/r", exists: false))
        XCTAssertNil(draft.saveBlocker)
        draft.defaults.effort = "turbo"
        XCTAssertTrue(draft.saveBlocker?.hasPrefix("Crew defaults: effort") == true, draft.saveBlocker ?? "nil")
        draft.defaults.effort = nil
        draft.roles[0].claude.allowedTools = ["--settings"]
        XCTAssertTrue(draft.saveBlocker?.contains("lead: allowed_tools") == true, draft.saveBlocker ?? "nil")
        draft.roles[0].claude.allowedTools = nil
        draft.roles[0].startMessage = "a\nb"
        XCTAssertTrue(draft.saveBlocker?.contains("start message") == true, draft.saveBlocker ?? "nil")
        draft.roles[0].startMessage = nil
        XCTAssertNil(draft.saveBlocker)
    }
}
