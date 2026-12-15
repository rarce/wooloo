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

    // MARK: Bring Crew Up follows the engine

    func testBringUpOpensTheNativePlanUnderTheNativeEngine() {
        XCTAssertEqual(CrewEngine.native.bringUpRoute(crewExists: true, supported: true), .nativePlan)
    }

    func testBringUpKeepsTheHelperUnderTheHelperEngine() {
        XCTAssertEqual(CrewEngine.helper.bringUpRoute(crewExists: true, supported: true), .helperTerminal)
        XCTAssertEqual(CrewEngine.helper.bringUpRoute(crewExists: true, supported: false), .helperTerminal)
    }

    func testACrewTheNativeEngineCannotEditStillComesUpInATerminal() {
        XCTAssertEqual(CrewEngine.native.bringUpRoute(crewExists: true, supported: false), .helperTerminal)
    }

    func testACrewWithoutAManifestIsSetUpByTheEnginesOwnAssistant() {
        for (crewExists, supported) in [(false, true), (nil, false), (false, false)] {
            XCTAssertEqual(CrewEngine.helper.bringUpRoute(crewExists: crewExists, supported: supported), .setupAssistant)
            XCTAssertEqual(CrewEngine.native.bringUpRoute(crewExists: crewExists, supported: supported), .nativeAssistant)
        }
    }
}
