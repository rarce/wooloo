import SwiftUI
import XCTest
@testable import wooloo

/// The command catalog shared by the menu bar and the palette, the palette's ordering and
/// matching, and running a command from it.
@MainActor
final class CommandPaletteTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        suiteName = "CommandPaletteTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private let everything = WoolooCommandAvailability(isConnected: true, hasSpace: true, tabCount: 3,
                                                       hasPane: true, hasFiles: true)

    // MARK: Catalog

    func testEveryCommandIsAKnownActionAndUnique() {
        let actions = WoolooCommandItem.all.map(\.action)
        XCTAssertEqual(Set(actions).count, actions.count)
        for action in actions {
            XCTAssertNotNil(HerdrCommand(action: action), "\(action) must dispatch to a command")
        }
        // Editor, explorer and review commands act where the keyboard is, so each group is checked alone: ⌘F is the
        // terminal's, the editor's or the review's, whichever has the keyboard, and the key table of the review is
        // checked against the others in ReviewShortcutsTests.
        for group in [nil, "Editor", "Explorer", "Review"] {
            let shortcuts = WoolooCommandItem.all
                .filter { group == nil ? !["Editor", "Explorer", "Review"].contains($0.category) : $0.category == group }
                .compactMap(\.shortcutLabel)
            XCTAssertEqual(Set(shortcuts).count, shortcuts.count, "No two \(group ?? "menu") commands share a shortcut")
        }
    }

    func testShortcutLabelsUseMacNotation() {
        XCTAssertEqual(WoolooCommandItem.named("project_search")?.shortcutLabel, "⇧⌘F")
        XCTAssertEqual(WoolooCommandItem.named("zoom")?.shortcutLabel, "⇧⌘↩")
        XCTAssertEqual(WoolooCommandItem.named("focus_pane_left")?.shortcutLabel, "⌥⌘←")
        XCTAssertEqual(WoolooCommandItem.named("toggle_sidebar")?.shortcutLabel, "⌘B")
        XCTAssertEqual(WoolooCommandItem.named("toggle_files_sidebar")?.shortcutLabel, "⇧⌘B")
        XCTAssertNil(WoolooCommandItem.named("close_pane")?.shortcutLabel)
    }

    func testMoveSpaceCommandsFollowTheirNeighbours() {
        let up = WoolooCommandItem.named("move_workspace_up")!
        let down = WoolooCommandItem.named("move_workspace_down")!
        XCTAssertEqual(up.shortcutLabel, "⌃⌥⌘↑")
        XCTAssertEqual(down.shortcutLabel, "⌃⌥⌘↓")
        XCTAssertEqual([up.title, down.title, up.category], ["Move Space Up", "Move Space Down", "Space"])
        XCTAssertEqual(HerdrCommand(action: "move_workspace_up"), .moveWorkspace(-1))
        XCTAssertEqual(HerdrCommand(action: "move_workspace_down"), .moveWorkspace(1))
        XCTAssertFalse(up.isAvailable(everything))
        XCTAssertFalse(down.isAvailable(everything))
        var first = everything
        first.canMoveSpaceDown = true
        XCTAssertFalse(up.isAvailable(first))
        XCTAssertTrue(down.isAvailable(first))
        var last = everything
        last.canMoveSpaceUp = true
        XCTAssertTrue(up.isAvailable(last))
        XCTAssertFalse(down.isAvailable(last))
        var offline = last
        offline.isConnected = false
        XCTAssertFalse(up.isAvailable(offline))
    }

    func testTheCrewCommandsNeedACrewSpaceAndAddNoShortcut() {
        let items = ["manage_crew", "crew_board", "bring_crew_up"].compactMap(WoolooCommandItem.named)
        XCTAssertEqual(items.map(\.title), ["Manage Crew…", "Crew Board…", "Bring Crew Up…"])
        XCTAssertEqual(Set(items.map(\.category)), ["Crew"])
        XCTAssertEqual(HerdrCommand(action: "manage_crew"), .crew(.manage))
        XCTAssertEqual(HerdrCommand(action: "crew_board"), .crew(.board))
        XCTAssertEqual(HerdrCommand(action: "bring_crew_up"), .crew(.bringUp))
        for item in items {
            XCTAssertNil(item.shortcut, "\(item.action) adds no global shortcut")
            XCTAssertFalse(item.isAvailable(everything), "\(item.action): no crew Space")
            var crew = everything
            crew.hasCrew = true
            XCTAssertTrue(item.isAvailable(crew), item.action)
            crew.layoutLocked = true
            // Bring Crew Up opens a tab, which a layout wooloo can't read refuses; the sheets don't.
            XCTAssertEqual(item.isAvailable(crew), item.action != "bring_crew_up", "\(item.action) on a locked layout")
            crew.isConnected = false
            XCTAssertFalse(item.isAvailable(crew), "\(item.action): disconnected")
        }
    }

    func testTheCrewCommandsWaitForAnOpenCrewSheet() {
        func offers(applies: Bool = true, space: Bool = true, crew: Bool = false, board: Bool = false) -> Bool {
            CrewCommandGate.offers(applies: applies, hasCrewSpace: space, crewSheetOpen: crew, boardSheetOpen: board)
        }
        XCTAssertTrue(offers())
        XCTAssertFalse(offers(applies: false), "Not a local herdr-core connection")
        XCTAssertFalse(offers(space: false), "No crew Space")
        XCTAssertFalse(offers(crew: true), "A second sheet would queue behind the crew sheet")
        XCTAssertFalse(offers(board: true), "A second sheet would queue behind the board")
        var availability = everything
        availability.hasCrew = offers(crew: true)
        XCTAssertFalse(WoolooCommandItem.named("crew_board")!.isAvailable(availability))
    }

    func testALockedLayoutTurnsOffEveryChangeToSpacesAndTabs() {
        var locked = everything
        locked.hasCrew = true
        locked.canMoveSpaceUp = true
        locked.canMoveSpaceDown = true
        locked.tabCount = 3
        for action in WoolooCommandItem.changesLayout {
            XCTAssertTrue(WoolooCommandItem.named(action)!.isAvailable(locked), "\(action) is on while the layout is readable")
        }
        locked.layoutLocked = true
        for action in WoolooCommandItem.changesLayout {
            XCTAssertFalse(WoolooCommandItem.named(action)!.isAvailable(locked), "\(action) is off")
        }
        // Closing a pane, moving between tabs and the rest are not layout changes.
        for action in ["close_pane", "previous_tab", "next_tab", "zoom", "focus_pane_left", "settings"] {
            XCTAssertTrue(WoolooCommandItem.named(action)!.isAvailable(locked), "\(action) still works")
        }
    }

    func testFindInTerminalNeedsASearchableTerminal() {
        let command = WoolooCommandItem.named("find_in_terminal")
        XCTAssertEqual(command?.shortcutLabel, "⌘F")
        XCTAssertFalse(command!.isAvailable(everything), "A TUI terminal, or a document, keeps ⌘F")
        var core = everything
        core.findsInTerminal = true
        XCTAssertTrue(command!.isAvailable(core))
        XCTAssertEqual(HerdrCommand(action: "find_in_terminal"), .findInTerminal)
    }

    func testAvailabilityFollowsTheWindowState() {
        let offline = WoolooCommandAvailability()
        let available = Set(WoolooCommandItem.all.filter { $0.isAvailable(offline) }.map(\.action))
        XCTAssertTrue(available.isSuperset(of: ["settings", "help", "command_palette", "project_search"]))
        XCTAssertFalse(available.contains("new_tab"))
        XCTAssertFalse(available.contains("quick_open"), "Go to File needs the explorer's location")
        XCTAssertFalse(available.contains("new_untitled_file"), "An untitled file needs a location to save in")
        XCTAssertTrue(WoolooCommandItem.named("new_untitled_file")!.isAvailable(everything))
        XCTAssertEqual(WoolooCommandItem.named("new_untitled_file")?.shortcutLabel, "⌃⌘N")
        var oneTab = everything
        oneTab.tabCount = 1
        XCTAssertTrue(WoolooCommandItem.named("rename_tab")!.isAvailable(oneTab))
        XCTAssertFalse(WoolooCommandItem.named("next_tab")!.isAvailable(oneTab), "Cycling needs two tabs")
        XCTAssertTrue(WoolooCommandItem.named("close_tab")!.isAvailable(oneTab), "The last tab asks about closing its Space")
    }

    func testEditorCommandsNeedAnOpenFileAndCursorsItsSource() {
        var preview = everything
        preview.hasFileDocument = true
        let save = WoolooCommandItem.named("editor_save")!
        let cursor = WoolooCommandItem.named("editor_add_cursor_below")!
        XCTAssertFalse(save.isAvailable(everything), "No file is open")
        XCTAssertFalse(save.isAvailable(preview), "Nothing to save")
        preview.canSaveDocument = true
        XCTAssertTrue(save.isAvailable(preview))
        XCTAssertFalse(cursor.isAvailable(preview), "A Markdown preview takes no cursors")
        preview.showsSource = true
        XCTAssertTrue(cursor.isAvailable(preview))
        XCTAssertEqual(HerdrCommand(action: "editor_find"), .editor(.find))
        XCTAssertEqual(cursor.label, "Editor: Add Cursor Below")
        XCTAssertEqual(cursor.shortcutLabel, "⌥⌘↓")
    }

    /// A menu item that writes to disk says so: the editor gives Add Note… its title for a buffer with unsaved edits, and the
    /// menu and the palette show it (#481).
    func testAViewCanGiveACommandItsTitleForNow() throws {
        let item = try XCTUnwrap(WoolooCommandItem.named(ReviewCommand.addNote.rawValue))
        XCTAssertEqual(item.title, "Add Note…")
        let renamed = item.titled("Save and Add Note…")
        XCTAssertEqual(renamed.label, "Review: Save and Add Note…")
        XCTAssertEqual(renamed.action, item.action)
        XCTAssertEqual(renamed.shortcut, item.shortcut)
        XCTAssertEqual(item.titled(nil), item)
        let target = ReviewCommandTarget()
        let owner = UUID()
        target.register(owner, available: { _ in true }, titles: { $0 == .addNote ? "Save and Add Note…" : nil }) { _ in }
        XCTAssertEqual(target.title(for: .addNote), "Save and Add Note…")
        XCTAssertNil(target.title(for: .nextChange))
        target.unregister(owner)
        XCTAssertNil(target.title(for: .addNote), "a view that goes takes its titles with it")
    }

    func testGoToLineNeedsAShownSourceAndHasItsKeyToItself() {
        let command = WoolooCommandItem.named("editor_go_to_line")!
        XCTAssertEqual(HerdrCommand(action: "editor_go_to_line"), .editor(.goToLine))
        XCTAssertEqual(command.label, "Editor: Go to Line…")
        XCTAssertEqual(command.shortcutLabel, "⌘L")
        XCTAssertEqual(WoolooCommandItem.all.filter { $0.shortcutLabel == "⌘L" }.map(\.action), ["editor_go_to_line"],
                       "It is in the menu bar, so no other command may take its key")
        var preview = everything
        preview.hasFileDocument = true
        XCTAssertFalse(command.isAvailable(everything), "No file is open")
        XCTAssertFalse(command.isAvailable(preview), "A preview has no lines to go to")
        preview.showsSource = true
        XCTAssertTrue(command.isAvailable(preview))
    }

    func testExplorerCommandsFollowTheFocusedTree() {
        XCTAssertEqual(HerdrCommand(action: "explorer_rename"), .explorer(.rename))
        XCTAssertNil(ExplorerFileCommand(paletteAction: "explorer_selectNext"), "Moving through rows stays on the keys")
        let rename = WoolooCommandItem.named("explorer_rename")!
        XCTAssertEqual(rename.label, "Explorer: Rename…")
        XCTAssertEqual(rename.shortcutLabel, "↩")
        XCTAssertFalse(rename.isAvailable(everything))
        var focused = everything
        focused.explorerActions = ["explorer_rename"]
        XCTAssertTrue(rename.isAvailable(focused))
        XCTAssertFalse(WoolooCommandItem.named("explorer_trash")!.isAvailable(focused))
    }

    func testReviewCommandsAreListedButUnavailableUntilAReviewViewSaysSo() {
        let items = ReviewCommand.allCases.map { WoolooCommandItem.named($0.rawValue) }
        XCTAssertTrue(items.allSatisfy { $0 != nil }, "Every command of the epic is in the palette")
        XCTAssertTrue(items.compactMap { $0 }.allSatisfy { $0.category == "Review" })
        for command in ReviewCommand.allCases {
            XCTAssertEqual(WoolooCommandItem.named(command.rawValue)?.shortcut, command.shortcut.map { KeyboardShortcut($0) }, "\(command)")
        }
        XCTAssertEqual(HerdrCommand(action: "review_stage_next"), .review(.stageAndNext))
        for item in items.compactMap({ $0 }) { XCTAssertFalse(item.isAvailable(everything), item.action) }
        var reviewing = everything
        reviewing.reviewActions = [ReviewCommand.nextFile.rawValue]
        XCTAssertEqual(ReviewCommand.allCases.filter { WoolooCommandItem.named($0.rawValue)!.isAvailable(reviewing) }, [.nextFile])
        reviewing.canOpenReview = true
        XCTAssertEqual(Set(ReviewCommand.allCases.filter { WoolooCommandItem.named($0.rawValue)!.isAvailable(reviewing) }),
                       [.nextFile, .openReviewChanges, .reviewWorktree])
    }

    func testReviewTargetDispatchesOnlyToTheViewThatRegistered() {
        let target = ReviewCommandTarget()
        XCTAssertFalse(target.isAvailable(.refresh))
        let owner = UUID()
        var performed: [ReviewCommand] = []
        target.register(owner, available: { $0 == .refresh }) { performed.append($0) }
        XCTAssertTrue(target.isAvailable(.refresh))
        XCTAssertFalse(target.isAvailable(.toggleSplit))
        target.perform(.refresh)
        target.unregister(UUID())
        XCTAssertTrue(target.isAvailable(.refresh), "Another owner can't unregister it")
        target.unregister(owner)
        XCTAssertFalse(target.isAvailable(.refresh))
        XCTAssertEqual(performed, [.refresh])
    }

    func testPDFCommandsOfferFindWithoutSaveReplaceOrCursors() {
        var pdf = everything
        pdf.hasFileDocument = true
        pdf.hasReadOnlyDocument = true
        pdf.showsSource = false
        let available = Set(WoolooCommandItem.all.filter { $0.isAvailable(pdf) }.map(\.action))
        XCTAssertTrue(available.isSuperset(of: ["editor_find", "editor_find_next", "editor_find_previous"]))
        XCTAssertFalse(available.contains("editor_save"))
        XCTAssertFalse(available.contains("editor_find_replace"))
        XCTAssertFalse(available.contains("editor_add_cursor_below"))
        XCTAssertFalse(available.contains("editor_go_to_line"))
    }

    // MARK: Model

    private func presented(_ availability: WoolooCommandAvailability? = nil,
                           bindings: [String: String] = [:]) -> CommandPaletteModel {
        let model = CommandPaletteModel(defaults: defaults)
        let items = WoolooCommandItem.all.filter { $0.isAvailable(availability ?? everything) }
        model.present(items, bindings: bindings)
        return model
    }

    func testEmptyQueryListsRecentThenAlphabetical() {
        let model = CommandPaletteModel(defaults: defaults)
        model.record("zoom")
        model.record("new_tab")
        model.present(WoolooCommandItem.all, bindings: ["new_tab": "⌃B C"])
        let labels = model.results.map(\.item.label)
        XCTAssertEqual(Array(labels.prefix(2)), ["Space: New Tab", "Pane: Zoom Pane"])
        XCTAssertEqual(Array(labels.dropFirst(2)), labels.dropFirst(2).sorted())
        XCTAssertFalse(labels.contains("View: Command Palette…"), "The palette does not list itself")
        XCTAssertEqual(model.results.first?.binding, "⌃B C")
        XCTAssertTrue(model.results[0].isRecent)
    }

    func testQueryMatchesLabelsAndRecentFirst() {
        let model = presented()
        model.query = "split"
        XCTAssertEqual(Set(model.results.map(\.item.action)), ["split_vertical", "split_horizontal"])
        model.query = "pane split down"
        XCTAssertEqual(model.results.first?.item.action, "split_horizontal")
        XCTAssertEqual(model.results.first.map { Set($0.positions).isSuperset(of: [0, 1, 2, 3]) }, true)
        model.record("split_vertical")
        model.dismiss()
        let again = presented()
        again.query = "split"
        XCTAssertEqual(again.results.first?.item.action, "split_vertical", "Recently run commands come first")
        again.query = "zzz"
        XCTAssertTrue(again.results.isEmpty)
    }

    func testRecentListIsBounded() {
        let model = CommandPaletteModel(defaults: defaults)
        for index in 0..<30 { model.record("action\(index)") }
        model.record("action5")
        XCTAssertEqual(model.recentActions.count, CommandPaletteModel.maximumRecent)
        XCTAssertEqual(model.recentActions.first, "action5")
    }

    func testUnavailableCommandsAreNotListed() {
        let model = presented(WoolooCommandAvailability())
        model.query = "split"
        XCTAssertTrue(model.results.isEmpty)
    }

    // MARK: Running

    func testExplorerCommandsReachTheTreeWhileItHadFocus() throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo")
        let window = ContentWindowModel(defaults: defaults)
        let commands = ContentCommands(window: window, herdr: HerdrStore(), documents: WorkspaceDocumentStore(),
                                       search: WorkspaceSearchModel(), explorerLocation: repo)
        var focused = false
        var received: [ExplorerFileCommand] = []
        window.explorer.register(UUID(), available: { focused && [.newFile, .copyPath].contains($0) }) {
            received.append($0)
        }
        commands.perform(.commandPalette)
        XCTAssertFalse(window.commandPalette.results.contains { $0.item.category == "Explorer" }, "The tree lacks focus")
        window.commandPalette.dismiss()

        focused = true
        commands.perform(.commandPalette)
        XCTAssertEqual(Set(window.commandPalette.results.filter { $0.item.category == "Explorer" }.map(\.item.action)),
                       ["explorer_new_file", "explorer_copy_path"])
        window.commandPalette.query = "explorer new file"
        // Focus moves to the palette's field and back before the command runs.
        focused = false
        commands.runCommandPaletteSelection()
        XCTAssertEqual(received, [.newFile], "The command runs although the tree has not taken focus back yet")
    }

    func testEditorCommandsReachTheShownDocument() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.md": "# b\n"])
        let window = ContentWindowModel(defaults: defaults)
        let documents = WorkspaceDocumentStore()
        let commands = ContentCommands(window: window, herdr: HerdrStore(), documents: documents,
                                       search: WorkspaceSearchModel(), explorerLocation: repo)
        var received: [EditorCommand] = []
        let view = UUID()
        window.editor.register(view) { received.append($0) }

        commands.perform(.commandPalette)
        XCTAssertFalse(window.commandPalette.results.contains { $0.item.category == "Editor" }, "No file is open")
        window.commandPalette.dismiss()

        documents.open(.file, path: "a.txt", at: repo)
        await waitUntil("a.txt is read") { documents.documents.first?.isLoading == false }
        commands.perform(.commandPalette)
        window.commandPalette.query = "editor find"
        XCTAssertEqual(window.commandPalette.selectedMatch?.item.action, "editor_find")
        commands.runCommandPaletteSelection()
        XCTAssertEqual(received, [.find])
        XCTAssertTrue(WoolooCommandItem.named("editor_go_to_line")!.isAvailable(commands.availability))

        documents.open(.file, path: "b.md", at: repo)
        await waitUntil("b.md is read") { documents.document(documents.activeID!)?.isLoading == false }
        documents.documents[documents.documents.firstIndex { $0.id == documents.activeID }!].text += "edited\n"
        commands.perform(.commandPalette)
        let actions = Set(window.commandPalette.results.map(\.item.action))
        XCTAssertTrue(actions.contains("editor_find"), "A Markdown preview can be searched")
        XCTAssertFalse(actions.contains("editor_select_next"), "but takes no cursors")
        XCTAssertFalse(actions.contains("editor_go_to_line"), "and has no lines to go to")
        window.commandPalette.dismiss()

        window.editor.unregister(UUID())
        commands.perform(.editor(.save))
        XCTAssertEqual(received, [.find, .save], "Another view's unregistering leaves this one")
        window.editor.unregister(view)
        commands.perform(.editor(.save))
        XCTAssertEqual(received, [.find, .save])
    }

    func testCommandRunsTheSelectionAndClosesGoToFile() throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo")
        let window = ContentWindowModel(defaults: defaults)
        let commands = ContentCommands(window: window, herdr: HerdrStore(), documents: WorkspaceDocumentStore(),
                                       search: WorkspaceSearchModel(), explorerLocation: repo)
        commands.perform(.quickOpen)
        XCTAssertTrue(window.quickOpen.isPresented)
        commands.perform(.commandPalette)
        XCTAssertTrue(window.commandPalette.isPresented)
        XCTAssertFalse(window.quickOpen.isPresented, "Only one picker is open at a time")
        XCTAssertFalse(window.commandPalette.results.contains { $0.item.action == "new_tab" },
                       "Disconnected, Herdr commands are not offered")
        window.commandPalette.query = "toggle"
        XCTAssertEqual(window.commandPalette.results.count, 3, "the sidebars and line wrapping")
        commands.perform(.commandPalette)
        XCTAssertEqual(window.commandPalette.selection, 1, "⇧⌘P again selects the next command")
        window.commandPalette.query = "toggle sidebar"
        XCTAssertEqual(window.commandPalette.selectedMatch?.item.action, "toggle_sidebar")
        commands.runCommandPaletteSelection()
        XCTAssertFalse(window.commandPalette.isPresented)
        XCTAssertFalse(window.showsSidebar)
        XCTAssertEqual(window.commandPalette.recentActions.first, "toggle_sidebar")
    }
}
