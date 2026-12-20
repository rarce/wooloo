import XCTest
import CodeEditSourceEditor
@testable import wooloo

/// The jump history of the document store (#453): what records, where Back goes, and one history per Space.
@MainActor
final class EditorJumpHistoryStoreTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var store: WorkspaceDocumentStore!
    private let lines = (1...50).map { "line \($0)\n" }.joined()

    override func setUp() async throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": lines, "b.txt": lines, "c.txt": lines])
        store = WorkspaceDocumentStore()
    }

    override func tearDown() async throws {
        store = nil
        sandbox.tearDown()
    }

    private func settle() async {
        for _ in 0..<500 where store.documents.contains(where: { $0.isLoading }) { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(store.documents.contains { $0.isLoading })
    }

    private func id(_ path: String) -> String { store.documents.first { $0.path == path }!.id }

    /// Puts the cursor of a tab at the start of a 1-based line, as the editor would report it.
    private func place(_ path: String, line: Int) {
        let index = store.documents.firstIndex { $0.path == path }!
        let offset = store.documents[index].metadata.lineStarts[line - 1]
        store.documents[index].cursorPositions = [CursorPosition(range: NSRange(location: offset, length: 0))]
    }

    private func open(_ path: String, reveal: Int? = nil, focus: Bool = false) async {
        store.open(.file, path: path, at: repo, reveal: reveal.map { WorkspaceDocumentReveal(line: $0, range: nil) }, focus: focus)
        await settle()
    }

    private var here: (String, Int)? { store.currentPlace().map { ($0.documentID, $0.line) } }

    func testAJumpThatOpensAFileRecordsTheOriginAndBackReturnsToIt() async throws {
        await open("a.txt")
        place("a.txt", line: 40)
        await open("b.txt", reveal: 7)
        place("b.txt", line: 7)
        XCTAssertTrue(store.canGoBackInHistory)
        XCTAssertTrue(store.goBackInHistory())
        XCTAssertEqual(store.activeID, id("a.txt"), "the tab of the place is shown")
        let reveal = try XCTUnwrap(store.document(id("a.txt"))?.reveal)
        XCTAssertEqual(reveal.line, 40)
        place("a.txt", line: 40)
        XCTAssertTrue(store.canGoForwardInHistory)
        XCTAssertTrue(store.goForwardInHistory())
        XCTAssertEqual(store.activeID, id("b.txt"))
        XCTAssertEqual(store.document(id("b.txt"))?.reveal?.line, 7)
    }

    func testOpeningFromTheExplorerRecordsNothing() async throws {
        await open("a.txt")
        place("a.txt", line: 10)
        await open("b.txt")
        XCTAssertFalse(store.canGoBackInHistory, "a plain open has neither a focus nor a reveal")
    }

    func testAFocusedOpenRecordsAndATabClosedIsSkipped() async throws {
        await open("a.txt")
        place("a.txt", line: 3)
        await open("b.txt", focus: true)
        place("b.txt", line: 8)
        await open("c.txt", focus: true)
        place("c.txt", line: 20)
        XCTAssertTrue(store.close(id("b.txt")))
        XCTAssertTrue(store.goBackInHistory())
        XCTAssertEqual(store.activeID, id("a.txt"), "b.txt is closed: skipped")
        XCTAssertEqual(store.document(id("a.txt"))?.reveal?.line, 3)
    }

    func testAJumpAfterGoingBackDropsWhatWasAhead() async throws {
        await open("a.txt")
        place("a.txt", line: 1)
        await open("b.txt", reveal: 5, focus: true)
        place("b.txt", line: 5)
        XCTAssertTrue(store.goBackInHistory())
        place("a.txt", line: 1)
        await open("c.txt", reveal: 9)
        place("c.txt", line: 9)
        XCTAssertFalse(store.canGoForwardInHistory)
        XCTAssertTrue(store.canGoBackInHistory)
    }

    func testTheTerminalShownIsTheEditorsLastPlace() async throws {
        await open("a.txt")
        place("a.txt", line: 12)
        store.activeID = nil // a terminal is shown
        XCTAssertEqual(here?.1, 12, "the place left behind in the editor")
        await open("b.txt", reveal: 4, focus: true) // a ⌘-click in the terminal
        place("b.txt", line: 4)
        XCTAssertTrue(store.goBackInHistory())
        XCTAssertEqual(store.activeID, id("a.txt"))
        XCTAssertEqual(store.document(id("a.txt"))?.reveal?.line, 12)
    }

    func testEachSpaceHasItsOwnHistory() async throws {
        store.showSpace("one")
        await open("a.txt")
        place("a.txt", line: 2)
        await open("b.txt", reveal: 3)
        place("b.txt", line: 3)
        XCTAssertTrue(store.canGoBackInHistory)
        store.showSpace("two")
        XCTAssertFalse(store.canGoBackInHistory, "another Space starts with nothing")
        XCTAssertFalse(store.goBackInHistory())
        store.showSpace("one")
        XCTAssertTrue(store.canGoBackInHistory)
    }
}

/// The two commands in the palette and the menus (#453).
final class EditorJumpCommandTests: XCTestCase {
    func testBothAreListedOnceWithTheirKeysAndNobodyElseHasThem() throws {
        let back = try XCTUnwrap(WoolooCommandItem.named("editor_go_back"))
        let forward = try XCTUnwrap(WoolooCommandItem.named("editor_go_forward"))
        XCTAssertEqual(back.label, "Editor: Go Back in Editor")
        XCTAssertEqual(forward.label, "Editor: Go Forward in Editor")
        XCTAssertEqual(back.shortcutLabel, "⌃-")
        XCTAssertEqual(forward.shortcutLabel, "⌃⇧-")
        XCTAssertEqual(WoolooCommandItem.all.filter { $0.shortcutLabel == "⌃-" }.map(\.action), ["editor_go_back"])
        XCTAssertEqual(WoolooCommandItem.all.filter { $0.shortcutLabel == "⌃⇧-" }.map(\.action), ["editor_go_forward"])
        XCTAssertNotEqual(back.title, "Back to Previous Context", "not Herdr's")
    }

    func testTheEditorDecidesWhetherTheyApply() throws {
        let back = try XCTUnwrap(WoolooCommandItem.named("editor_go_back"))
        var state = WoolooCommandAvailability(isConnected: true, hasSpace: true, tabCount: 1, hasPane: true, hasFiles: true)
        state.hasFileDocument = true
        state.showsSource = true
        XCTAssertFalse(back.isAvailable(state), "the editor says there is nowhere to go, or the keyboard is elsewhere")
        state.editorActions = [back.action]
        XCTAssertTrue(back.isAvailable(state))
        state.hasFileDocument = false
        XCTAssertFalse(back.isAvailable(state), "a terminal is shown: ⌃− is the terminal's C-_")
    }
}
