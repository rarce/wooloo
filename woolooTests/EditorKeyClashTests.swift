import XCTest
import AppKit
import Carbon.HIToolbox
import SwiftUI
@testable import wooloo

/// No two commands that can apply together share a key (`change-review`), including the keys the text view's own handler takes
/// as aliases (`EditorKeyTable`) and the keys macOS keeps for itself (#481, N18).
final class EditorKeyClashTests: XCTestCase {
    /// A key spelled the same in every table: the modifiers as ⌃⌥⇧⌘ and the key's name, lowercased.
    private struct Chord: Hashable, CustomStringConvertible {
        let text: String
        var description: String { text }

        init(control: Bool, option: Bool, shift: Bool, command: Bool, key: String) {
            text = (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
        }
    }

    private struct Entry {
        let chord: Chord
        /// What the key does: two entries of one command are no clash (⌃⌘G is both the key and an alias of Add Previous Occurrence).
        let owner: String
    }

    private func name(of key: KeyEquivalent) -> String {
        let named: [KeyEquivalent: String] = [.upArrow: "up", .downArrow: "down", .leftArrow: "left", .rightArrow: "right",
                                              .delete: "delete", .space: "space", .escape: "esc", .return: "return"]
        return named[key] ?? String(key.character).lowercased()
    }

    private func chord(_ shortcut: KeyboardShortcut) -> Chord {
        Chord(control: shortcut.modifiers.contains(.control), option: shortcut.modifiers.contains(.option),
              shift: shortcut.modifiers.contains(.shift), command: shortcut.modifiers.contains(.command),
              key: name(of: shortcut.key))
    }

    private func chord(_ key: ReviewKey) -> Chord {
        let name: String
        switch key.key {
        case .character(let character): name = String(character).lowercased()
        case .up: name = "up"
        case .down: name = "down"
        case .left: name = "left"
        case .right: name = "right"
        case .delete: name = "delete"
        }
        return Chord(control: key.modifiers.contains(.control), option: key.modifiers.contains(.option),
                     shift: key.modifiers.contains(.shift), command: key.modifiers.contains(.command), key: name)
    }

    private func chord(_ row: EditorKeyTable.Row) -> Chord? {
        let codes = [kVK_UpArrow: "up", kVK_DownArrow: "down", kVK_F2: "f2", kVK_Escape: "esc"]
        let name = row.character ?? row.keyCode.flatMap { codes[$0] }
        guard let name else { return nil }
        return Chord(control: row.flags.contains(.control), option: row.flags.contains(.option),
                     shift: row.flags.contains(.shift), command: row.flags.contains(.command), key: name)
    }

    /// Every key of every table. The second chord after ⌘K is a chord of its own: it is spelled with the prefix.
    private var entries: [Entry] {
        var all: [Entry] = []
        for command in EditorCommand.allCases {
            if let shortcut = command.shortcut { all.append(Entry(chord: chord(shortcut), owner: "editor:\(command.rawValue)")) }
        }
        for command in ReviewCommand.allCases {
            if let shortcut = command.shortcut { all.append(Entry(chord: chord(shortcut), owner: "review:\(command.rawValue)")) }
        }
        // The app's own menus (Pane, Space, File, View…), which the editor's keys must not take: ⌃⌘N is New Untitled File.
        let others = Set(EditorCommand.allCases.map(\.rawValue)).union(ReviewCommand.allCases.map(\.rawValue))
            .union(ExplorerFileCommand.paletteCommands.map(\.paletteAction))
        for item in WoolooCommandItem.all where !others.contains(item.action) {
            if let shortcut = item.shortcut { all.append(Entry(chord: chord(shortcut), owner: "app:\(item.action)")) }
        }
        for row in EditorKeyTable.aliases {
            guard let key = chord(row) else { continue }
            let owner: String
            switch row.action {
            case .command(let command): owner = "editor:\(command.rawValue)"
            case .awaitsChord: owner = "text:prefix"
            case .collapse: owner = "text:collapse"
            }
            let spelled = row.afterPrefix ? Chord(control: false, option: false, shift: false, command: true, key: "k then \(key)") : key
            all.append(Entry(chord: spelled, owner: owner))
        }
        return all
    }

    /// The overlaps that are known and decided: the keys' owners never have the keyboard together, because the view that has
    /// it decides. Anything not listed is a clash. Disabling a menu item is not enough for two items to share a key (#573):
    /// only one may be in the menu bar with it, or declare it at a time (`WoolooCommandItem.menuShortcut`).
    private let neverTogether: Set<Set<String>> = [
        // ⌘F: the editor's Find, a review tab's Find in Review, and the terminal's find belong to the view that has the keyboard.
        // All three are menu items, so the menu declares the key on one at a time (`FindMenuKeyTests`).
        ["editor:editor_find", "review:review_find", "app:find_in_terminal"],
        // ⌘D: Split Right in a terminal, Add Next Occurrence in the editor's text.
        ["app:split_vertical", "editor:editor_select_next"],
        // ⌥⌘↑ and ⌥⌘↓: Focus Pane Up and Down, or Add Cursor Above and Below while the editor's text has the keyboard.
        ["app:focus_pane_up", "editor:editor_add_cursor_above"],
        ["app:focus_pane_down", "editor:editor_add_cursor_below"]
    ]

    func testNoTwoCommandsShareAKey() {
        var owners: [Chord: Set<String>] = [:]
        for entry in entries { owners[entry.chord, default: []].insert(entry.owner) }
        for (chord, set) in owners where set.count > 1 && !neverTogether.contains(set) {
            XCTFail("\(chord) is the key of \(set.sorted().joined(separator: " and "))")
        }
    }

    /// `HerdrKeyChord.editorOwned` is the ⌃ chords without ⌘ that the editor takes in a terminal's place: Go Back and Go
    /// Forward, and no key of another table is one.
    func testTheEditorOwnedControlChordsAreOnlyTheJumpHistoryKeys() {
        let bare = entries.filter { $0.chord.text.hasPrefix("⌃") && !$0.chord.text.contains("⌘") }
        XCTAssertEqual(Set(bare.map(\.owner)), ["editor:\(EditorCommand.goBack.rawValue)", "editor:\(EditorCommand.goForward.rawValue)"])
        XCTAssertEqual(HerdrShortcutsTesting.editorOwnedChordCount, bare.count)
    }

    func testEveryKeyTheTextViewTakesIsInTheTableAndTheTableIsRead() {
        // Spot checks of the aliases that used to live only in the handler.
        let aliases = Set(EditorKeyTable.aliases.compactMap { chord($0)?.text })
        for expected in ["⌃⌘p", "⌃⌘d", "⌃⌘g", "⌘f2", "⌘k", "⌘d", "⇧⌘l", "⌘u", "⇧⌘u", "esc"] {
            XCTAssertTrue(aliases.contains(expected), "\(expected) is not in the table")
        }
        for row in EditorKeyTable.aliases {
            XCTAssertNotNil(chord(row), "a row has no key to compare")
            XCTAssertTrue((row.character == nil) != (row.keyCode == nil), "a row is by character or by key code")
        }
    }

    func testTheNewKeysAreWhatTheDesignSays() {
        XCTAssertEqual(EditorCommand.showChange.shortcut.map(chord)?.text, "⌥⌘p")
        XCTAssertEqual(EditorCommand.revertChange.shortcut.map(chord)?.text, "⌃⌘delete")
        XCTAssertEqual(WoolooCommandItem.named(EditorCommand.showChange.rawValue)?.shortcutLabel, "⌥⌘P")
        XCTAssertEqual(WoolooCommandItem.named(EditorCommand.revertChange.rawValue)?.shortcutLabel, "⌃⌘⌫")
        // ⌃⌘P is the text view's alias of Add Cursor Above: the reason Show Change is not on it.
        XCTAssertEqual(EditorKeyTable.aliases.first { chord($0)?.text == "⌃⌘p" }?.action, .command(.addCursorAbove))
        // No command of the menu bar, the explorer or Review has them either.
        for command in [EditorCommand.showChange, .revertChange] {
            let label = WoolooCommandItem.named(command.rawValue)?.shortcutLabel
            let holders = WoolooCommandItem.all.filter { $0.shortcutLabel == label }.map(\.action)
            XCTAssertEqual(holders, [command.rawValue], "\(label ?? "") is only \(command.title)'s")
        }
        for command in [EditorCommand.showChange, .revertChange] {
            XCTAssertTrue(command.editorDecides)
            XCTAssertTrue(command.needsSource)
            // `HerdrKeyChord.editorOwned` is the ⌃ chords without ⌘; these have ⌘, so they never meet it.
            XCTAssertTrue(command.shortcut?.modifiers.contains(.command) == true)
        }
    }

    /// Keys macOS keeps for itself, which the app's commands do not take (the alias ⌃⌘D is the one exception, below).
    private let systemKeys: Set<String> = ["⌃⌘q", "⌃⌘f", "⌃⌘d", "⌃⌘space", "⌘space", "⌥⌘d", "⌘h", "⌘m"]

    func testNoCommandTakesAKeyMacOSKeepsExceptTheDocumentedAlias() {
        for entry in entries where systemKeys.contains(entry.chord.text) {
            // ⌃⌘D is Look Up, which takes it first unless that shortcut is off: it is an alias of Add Previous Occurrence, whose
            // own key is ⌃⌘G, kept so that the command works with Look Up on (EditorMultiCursorTests).
            let exempt = entry.chord.text == "⌃⌘d" && entry.owner == "editor:\(EditorCommand.selectPreviousOccurrence.rawValue)"
            XCTAssertTrue(exempt, "\(entry.chord) of \(entry.owner) is a key macOS keeps")
        }
    }
}

/// ⌘F in the menu bar the app really builds (#573). Editor Find, Find in Review and Find in Terminal never apply together,
/// but that does not let them share a key: of two menu items that declare one, SwiftUI takes it from one as it refreshes
/// them, enabled or not. So one item declares ⌘F at a time, and none does while there is nothing to find in.
///
/// SwiftUI changes a menu only when AppKit asks its delegate, which AppKit does as the menu opens and as a command key is
/// pressed. These tests press the keys without asking first, as a person who has not opened a menu does.
@MainActor
final class FindMenuKeyTests: XCTestCase {
    private var performed: [String] = []

    override func tearDown() async throws {
        TestHostCommands.shared.context = nil
        try await Task.sleep(nanoseconds: 300_000_000)
        refresh()
    }

    private typealias State = (name: String, make: ((inout WoolooCommandAvailability) -> Void)?, find: String?, action: String?)

    private let states: [State] = [
        // At launch, or with a window in front that is not wooloo's main one.
        ("no window", nil, nil, nil),
        // A terminal wooloo cannot search, say.
        ("nothing to find in", { $0.hasSpace = true }, nil, nil),
        ("a terminal", { FindMenuKeyTests.terminal(&$0) }, "Find in Terminal…", "find_in_terminal"),
        ("a sheet over a terminal", { FindMenuKeyTests.terminal(&$0); $0.hasSheet = true }, nil, nil),
        ("a file", { FindMenuKeyTests.file(&$0) }, "Find…", EditorCommand.find.rawValue),
        ("a review", { $0.hasSpace = true; $0.reviewActions = Set(ReviewCommand.allCases.map(\.rawValue)) },
         "Find in Review…", ReviewCommand.find.rawValue)
    ]

    private static func terminal(_ availability: inout WoolooCommandAvailability) {
        availability.findsInTerminal = true
        availability.hasSpace = true
        availability.hasPane = true
        availability.tabCount = 1
    }

    private static func file(_ availability: inout WoolooCommandAvailability) {
        availability.hasSpace = true
        availability.hasFileDocument = true
        availability.hasFocusedDocument = true
        availability.canSaveDocument = true
        availability.editorActions = Set(EditorCommand.allCases.map(\.rawValue))
    }

    private func show(_ make: ((inout WoolooCommandAvailability) -> Void)?, wait: UInt64 = 100) async throws {
        TestHostCommands.shared.context = make.map { make in
            var availability = WoolooCommandAvailability(isConnected: true)
            make(&availability)
            return WoolooCommandContext(availability: availability, showsSidebar: true, showsFilesSidebar: true,
                                        perform: { [weak self] in self?.performed.append($0) })
        }
        try await Task.sleep(nanoseconds: wait * 1_000_000)
    }

    /// What one press of the key does in `now`, with a menu bar that is up to date with `before`. A busy machine takes longer
    /// to tell the menu bar: then all of it is done again, and never only the press, which could work the second time.
    private func pressed(_ key: Int, in now: ((inout WoolooCommandAvailability) -> Void)?, after before: ((inout WoolooCommandAvailability) -> Void)?,
                         expecting expected: [String]) async throws -> [String] {
        for wait: UInt64 in [20, 300, 1000] {
            try await show(before, wait: wait)
            refresh()
            try await show(now, wait: wait)
            performed = []
            _ = try press(key)
            if performed == expected { break }
        }
        return performed
    }

    /// Every change of what ⌘F applies to, from a menu bar that is up to date with the state before it. ⌘F worked only once
    /// the Edit menu had been opened when nothing applied before: AppKit went on refusing the key for the disabled item that
    /// had it, though another had it by then.
    func testCommandFIsTheKeyOfTheFindThatApplies() async throws {
        let menu = try XCTUnwrap(NSApp.mainMenu)
        for before in states {
            for now in states where now.name != before.name {
                let name = "\(now.name) after \(before.name)", expected = now.action.map { [$0] } ?? []
                let first = try await pressed(kVK_ANSI_F, in: now.make, after: before.make, expecting: expected)
                XCTAssertEqual(first, expected, name)
                performed = []
                XCTAssertEqual(try press(kVK_ANSI_F), now.action != nil, "\(name), again")
                XCTAssertEqual(performed, expected, "\(name), again")
                let holders = items(in: menu).filter { $0.keyEquivalent == "f" && $0.keyEquivalentModifierMask == .command }
                XCTAssertEqual(holders.map(\.title), now.find.map { [$0] } ?? [], name)
                for findable in ["Find…", "Find in Review…", "Find in Terminal…"] {
                    XCTAssertTrue(items(in: menu).contains { $0.title == findable }, "\(name): \(findable)")
                }
            }
        }
    }

    /// The same without the menu bar ever being asked in between: one state follows another.
    func testCommandFFollowsTheKeyboardWithNoMenuOpened() async throws {
        try await show(nil)
        refresh()
        for index in [2, 4, 2, 5, 2, 3, 2, 1, 5, 4, 5, 0, 2] {
            let now = states[index]
            try await show(now.make)
            performed = []
            _ = try press(kVK_ANSI_F)
            XCTAssertEqual(performed, now.action.map { [$0] } ?? [], now.name)
        }
    }

    /// The keys whose item stays the same while it comes to apply or stops: ⌘S, ⌘W and ⌘G.
    func testTheOtherKeysOfWhatIsOpenFollowIt() async throws {
        func untitled(_ availability: inout WoolooCommandAvailability) {
            Self.file(&availability)
            availability.hasUntitledDocument = true
            availability.titles["editor_save"] = "Save…"
        }
        let save = EditorCommand.save.rawValue, next = EditorCommand.findNext.rawValue, close = "close_current_tab"
        let open: [(name: String, make: ((inout WoolooCommandAvailability) -> Void)?, actions: [String])] = [
            ("no window", nil, []),
            ("a terminal", { FindMenuKeyTests.terminal(&$0) }, [close]),
            ("a file", { FindMenuKeyTests.file(&$0) }, [save, next, close]),
            ("an untitled file", untitled, [save, next, close]),
            ("a sheet over a file", { FindMenuKeyTests.file(&$0); $0.hasSheet = true }, [])
        ]
        for before in open {
            for now in open where now.name != before.name {
                for (action, key) in [(save, kVK_ANSI_S), (next, kVK_ANSI_G), (close, kVK_ANSI_W)] {
                    let expected = now.actions.contains(action) ? [action] : []
                    let performed = try await pressed(key, in: now.make, after: before.make, expecting: expected)
                    XCTAssertEqual(performed, expected, "\(action) for \(now.name) after \(before.name)")
                }
            }
        }
    }

    /// The File menu saves (#585): ⌘S is Save's alone there, and a sheet over the window takes both items out.
    func testTheFileMenuOffersSaveWhileItApplies() async throws {
        func shown(_ make: (inout WoolooCommandAvailability) -> Void) async throws -> [String: Bool] {
            var availability = WoolooCommandAvailability(isConnected: true)
            make(&availability)
            TestHostCommands.shared.context = WoolooCommandContext(
                availability: availability, showsSidebar: true, showsFilesSidebar: true, perform: { _ in })
            try await Task.sleep(nanoseconds: 300_000_000)
            refresh()
            let menu = try XCTUnwrap(NSApp.mainMenu)
            let file = try XCTUnwrap(menu.items.first { $0.title == "File" }?.submenu)
            let holders = items(in: menu).filter { $0.keyEquivalent == "s" && $0.keyEquivalentModifierMask == .command }
            XCTAssertEqual(holders.count, 1)
            XCTAssertTrue(holders[0].title.hasPrefix("Save"))
            return Dictionary(uniqueKeysWithValues: items(in: file).filter { $0.title.hasPrefix("Save") }.map { ($0.title, $0.isEnabled) })
        }
        let nothing = try await shown { _ in }
        XCTAssertEqual(nothing, ["Save": false, "Save As…": false])
        let edited = try await shown { $0.hasFileDocument = true; $0.canSaveDocument = true }
        XCTAssertEqual(edited, ["Save": true, "Save As…": false])
        func untitled(_ availability: inout WoolooCommandAvailability) {
            availability.hasFileDocument = true
            availability.canSaveDocument = true
            availability.hasUntitledDocument = true
            availability.titles["editor_save"] = "Save…"
        }
        let new = try await shown(untitled)
        XCTAssertEqual(new, ["Save…": true, "Save As…": true])
        let covered = try await shown { untitled(&$0); $0.hasSheet = true }
        XCTAssertEqual(covered, ["Save…": false, "Save As…": false])
    }

    private func press(_ code: Int) throws -> Bool {
        let key = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true))
        key.flags = .maskCommand
        return try XCTUnwrap(NSApp.mainMenu).performKeyEquivalent(with: try XCTUnwrap(NSEvent(cgEvent: key)))
    }

    /// SwiftUI brings a menu up to date when AppKit asks its delegate, as opening it does.
    private func refresh(_ menu: NSMenu? = NSApp.mainMenu) {
        guard let menu else { return }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        for item in menu.items { refresh(item.submenu) }
    }

    private func items(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }
    }
}
