import XCTest
import CodeEditTextView
@testable import wooloo

/// The polish list's behaviours that need AppKit (#454): Return in a CRLF file, the new commands, Find in a diff, the brackets.
@MainActor
final class EditorCrlfTests: XCTestCase {
    private func textView(_ text: String, caret: Int) -> TextView {
        let view = TextView(string: text)
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        view.selectionManager.setSelectedRange(NSRange(location: caret, length: 0))
        return view
    }

    func testReturnInACRLFFileInsertsCRLF() {
        let view = textView("one\r\ntwo\r\nthree\r\n", caret: 3)
        view.insertNewline(nil)
        XCTAssertEqual(view.textStorage.string, "one\r\n\r\ntwo\r\nthree\r\n")
        let bare = view.textStorage.string.replacingOccurrences(of: "\r\n", with: "")
        XCTAssertFalse(bare.contains("\n") || bare.contains("\r"), "no bare LF or CR")
    }

    func testReturnInALFFileInsertsLF() {
        let view = textView("one\ntwo\n", caret: 3)
        view.insertNewline(nil)
        XCTAssertEqual(view.textStorage.string, "one\n\ntwo\n")
    }
}

@MainActor
final class EditorPolishCommandTests: XCTestCase {
    func testTheNewCommandsAreListedOnceWithTheirKeys() throws {
        let expected: [(String, String?)] = [
            ("editor_toggle_outline", nil), ("editor_toggle_blame", nil),
            ("editor_toggle_comment", "⌘/"), ("editor_indent", "⌘]"), ("editor_outdent", "⌘["),
        ]
        for (action, label) in expected {
            let matching = WoolooCommandItem.all.filter { $0.action == action }
            XCTAssertEqual(matching.count, 1, action)
            XCTAssertEqual(matching.first?.shortcutLabel, label, action)
            if let label {
                XCTAssertEqual(WoolooCommandItem.all.filter { $0.shortcutLabel == label }.map(\.action), [action],
                               "\(label) belongs to one command")
            }
        }
    }

    func testTheTextCommandsAreDecidedByTheEditor() throws {
        XCTAssertTrue(EditorCommand.toggleLineComment.editorDecides)
        XCTAssertTrue(EditorCommand.indentLines.editorDecides)
        XCTAssertTrue(EditorCommand.outdentLines.editorDecides)
        XCTAssertFalse(EditorCommand.toggleOutline.editorDecides, "the View toggles stay as they are")
        XCTAssertFalse(EditorCommand.toggleBlame.editorDecides)
        // The editor says no (the keyboard is elsewhere): the palette and the menu do not offer them.
        var state = WoolooCommandAvailability(isConnected: true, hasSpace: true, tabCount: 1, hasPane: true, hasFiles: true)
        state.hasFileDocument = true
        state.showsSource = true
        for command in [EditorCommand.toggleLineComment, .indentLines, .outdentLines] {
            let item = try XCTUnwrap(WoolooCommandItem.named(command.rawValue))
            XCTAssertFalse(item.isAvailable(state), "\(command): the editor has not said yes")
            state.editorActions = [command.rawValue]
            XCTAssertTrue(item.isAvailable(state), "\(command)")
            state.editorActions = []
        }
    }

    func testTheTextCommandsAreDecidedByTheEditor() throws {
        XCTAssertTrue(EditorCommand.toggleLineComment.editorDecides)
        XCTAssertTrue(EditorCommand.indentLines.editorDecides)
        XCTAssertTrue(EditorCommand.outdentLines.editorDecides)
        XCTAssertFalse(EditorCommand.toggleOutline.editorDecides, "the View toggles stay as they are")
        XCTAssertFalse(EditorCommand.toggleBlame.editorDecides)
        // The editor says no (the keyboard is elsewhere): the palette and the menu do not offer them.
        var state = WoolooCommandAvailability(isConnected: true, hasSpace: true, tabCount: 1, hasPane: true, hasFiles: true)
        state.hasFileDocument = true
        state.showsSource = true
        for command in [EditorCommand.toggleLineComment, .indentLines, .outdentLines] {
            let item = try XCTUnwrap(WoolooCommandItem.named(command.rawValue))
            XCTAssertFalse(item.isAvailable(state), "\(command): the editor has not said yes")
            state.editorActions = [command.rawValue]
            XCTAssertTrue(item.isAvailable(state), "\(command)")
            state.editorActions = []
        }
    }

    func testTheyApplyOnlyToASourceEditor() throws {
        var state = WoolooCommandAvailability(isConnected: true, hasSpace: true, tabCount: 1, hasPane: true, hasFiles: true)
        for action in ["editor_toggle_outline", "editor_toggle_blame", "editor_toggle_comment", "editor_indent", "editor_outdent"] {
            let item = try XCTUnwrap(WoolooCommandItem.named(action))
            XCTAssertFalse(item.isAvailable(state), "\(action): nothing shown")
            state.hasFileDocument = true
            XCTAssertFalse(item.isAvailable(state), "\(action): a preview or a read-only file")
            state.showsSource = true
            state.editorActions = [action]
            XCTAssertTrue(item.isAvailable(state), action)
            state.editorActions = []
            state.hasFileDocument = false
            state.showsSource = false
        }
    }

    func testFindStaysAvailableInADiffAndOnlyThere() throws {
        var state = WoolooCommandAvailability(isConnected: true, hasSpace: true, tabCount: 1, hasPane: true, hasFiles: true)
        for command in [EditorCommand.find, .findAndReplace, .findNext, .findPrevious] {
            let item = try XCTUnwrap(WoolooCommandItem.named(command.rawValue))
            XCTAssertFalse(item.isAvailable(state), "\(command)")
            state.hasDiffDocument = true
            XCTAssertTrue(item.isAvailable(state), "\(command) in a diff")
            state.hasDiffDocument = false
        }
        let goToLine = try XCTUnwrap(WoolooCommandItem.named(EditorCommand.goToLine.rawValue))
        state.hasDiffDocument = true
        XCTAssertFalse(goToLine.isAvailable(state), "other editor commands do not apply to a diff")
    }

    func testAFindNoticeIsSetOnTheDiffTabAndExpires() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        let store = WorkspaceDocumentStore()
        store.open(.change, path: "a.txt", at: repo)
        let id = try XCTUnwrap(store.documents.first).id
        XCTAssertNil(store.document(id)?.findNoticeAt)
        store.showFindNotice(id)
        let shown = try XCTUnwrap(store.document(id)?.findNoticeAt)
        XCTAssertTrue(EditorFindNotice.isVisible(shownAt: shown, now: shown.addingTimeInterval(4.9)))
        XCTAssertFalse(EditorFindNotice.isVisible(shownAt: shown, now: shown.addingTimeInterval(5)))
    }

    func testTheBracketOutlineIsTheThemesAccentAtItsOpacity() throws {
        let accent = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        let value = try XCTUnwrap(EditorBracketHighlight.value(selectionCount: 1, accent: accent))
        XCTAssertEqual(value, .bordered(color: accent.withAlphaComponent(EditorBracketHighlight.accentOpacity)))
        XCTAssertNil(EditorBracketHighlight.value(selectionCount: 9, accent: accent))
        XCTAssertNotNil(EditorBracketHighlight.value(selectionCount: 8, accent: accent))
    }
}
