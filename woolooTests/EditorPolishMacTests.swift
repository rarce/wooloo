import XCTest
import CodeEditTextView
import CodeEditSourceEditor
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

/// The final critique's polish of the editor (#480).
@MainActor
final class EditorCritiquePolishTests: XCTestCase {
    private func source(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("wooloo/\(name)"), encoding: .utf8)
    }

    /// N8: a note mark is drawn with the theme's accent and the type scale, in a weight no higher than semibold.
    func testANoteMarkUsesTheThemeAndTheScale() {
        for theme in WoolooTheme.all {
            for base in [11.0, 13.0, 17.0] {
                var typography = WoolooTypography()
                typography.base = base
                let style = EditorNoteMarkStyle(theme: theme, typography: typography)
                XCTAssertEqual(style.accent, NSColor(theme.accent), theme.id)
                XCTAssertEqual(style.symbolSize, typography.caption)
                XCTAssertEqual(style.digitSize, typography.tiny)
            }
        }
        XCTAssertLessThanOrEqual(EditorNoteMarkStyle.digitWeight.rawValue, NSFont.Weight.semibold.rawValue)
    }

    /// N8 and N9: nothing in the marks or the peek goes back to a system accent, a system text style or a bold weight.
    func testTheMarksAndThePeekUseNoSystemStylesOrBold() throws {
        let banned = ["controlAccentColor", ".headline", ".callout", ".caption", ".bold", ".heavy", ".black", "weight: .bold"]
        for file in ["EditorNoteMarksView.swift", "EditorHunkPeekView.swift", "EditorNotesPopover.swift", "EditorSyntaxPicker.swift"] {
            let lines = try source(file).split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            for token in banned {
                // `typography.caption` is the scale; the system's `.caption` style is what is banned.
                let hits = lines.filter { $0.contains(token) && !$0.contains("typography\(token)") }
                XCTAssertTrue(hits.isEmpty, "\(file) uses \(token): \(hits.first ?? "")")
            }
        }
    }

    /// N14: the current find match leaves every token colour at the contrast it has on the plain ground.
    func testTheCurrentFindMatchReadsInEveryTheme() {
        for theme in WoolooTheme.all {
            let editor = theme.sourceEditorTheme
            let fill = theme.activeMatchFill
            let tokens: [(String, NSColor)] = [("text", editor.text), ("comments", editor.comments), ("keywords", editor.keywords),
                                               ("commands", editor.commands), ("types", editor.types), ("attributes", editor.attributes),
                                               ("variables", editor.variables), ("values", editor.values), ("numbers", editor.numbers),
                                               ("strings", editor.strings), ("characters", editor.characters)]
            for (name, color) in tokens {
                let onGround = WoolooTheme.contrastRatio(color, editor.background)
                let onMatch = WoolooTheme.contrastRatio(color, fill)
                XCTAssertGreaterThanOrEqual(onMatch, min(4.5, onGround) - 0.001, "\(name) on the current match, \(theme.id)")
            }
            XCTAssertGreaterThanOrEqual(WoolooTheme.contrastRatio(editor.text, fill), 4.5, "text, \(theme.id)")
            XCTAssertGreaterThanOrEqual(WoolooTheme.contrastRatio(editor.comments, fill), 4.5, "comments, \(theme.id)")
            XCTAssertNotEqual(fill, editor.background, "the match is told apart from the ground, \(theme.id)")
            XCTAssertGreaterThanOrEqual(WoolooTheme.contrastRatio(NSColor(theme.activeMatchOutline), editor.background), 3,
                                        "the outline reads against the ground (non-text 3:1), \(theme.id)")
        }
    }

    /// N7: Compare's label reads on the accent fill in every theme.
    func testTheProminentButtonReadsInEveryTheme() {
        for theme in WoolooTheme.all {
            let accent = NSColor(theme.accent)
            let text = DocumentProminentButtonStyle.foreground(on: accent)
            XCTAssertGreaterThanOrEqual(WoolooTheme.contrastRatio(text, accent), 4.5, theme.id)
        }
    }

    /// N15: the replace chevron's spoken name is its help without the shortcut.
    func testTheReplaceChevronHasASpokenName() {
        XCTAssertEqual(SpokenName.fromHelp("Show or hide replace (⌥⌘F)"), "Show or hide replace")
    }
}

/// The editor's scroll view leaves no gray square where its two legacy scrollers meet (#480 N6). The per-version snapshots
/// would not notice a future macOS bringing it back; this does, with no window.
@MainActor
final class CornerlessScrollViewTests: XCTestCase {
    func testNoCornerSquareIsLeftWithBothLegacyScrollers() {
        let scrollView = CornerlessScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scrollView.scrollerStyle = .legacy
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 2000, height: 2000))
        scrollView.tile()
        scrollView.layoutSubtreeIfNeeded()
        XCTAssertFalse(scrollView.verticalScroller?.isHidden ?? true)
        XCTAssertFalse(scrollView.horizontalScroller?.isHidden ?? true)
        for subview in scrollView.subviews where !(subview is NSScroller) && !(subview is NSClipView) && !(subview is NSRulerView) {
            let isSquare = abs(subview.frame.width - subview.frame.height) < 0.5 && (8...24).contains(subview.frame.width)
            XCTAssertFalse(isSquare && !subview.isHidden, "a visible square is left in the corner: \(type(of: subview)) \(subview.frame)")
        }
    }

    func testTheCornerIsRecognisedWhateverTheFlip() {
        for flipped in [false, true] {
            final class Flipped: NSScrollView { var flip = false; override var isFlipped: Bool { flip } }
            let scrollView = Flipped(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            scrollView.flip = flipped
            let corner = NSView(frame: NSRect(x: 283, y: flipped ? 183 : 0, width: 17, height: 17))
            let other = NSView(frame: NSRect(x: 283, y: flipped ? 0 : 183, width: 17, height: 17))
            XCTAssertTrue(CornerlessScrollView.isCorner(corner, in: scrollView), "flipped \(flipped)")
            XCTAssertFalse(CornerlessScrollView.isCorner(other, in: scrollView), "the top right is not the corner, flipped \(flipped)")
            XCTAssertFalse(CornerlessScrollView.isCorner(NSScroller(frame: corner.frame), in: scrollView))
        }
    }
}
