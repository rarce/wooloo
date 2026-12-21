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
    /// it decides (the menu item of the other view is disabled or its key is never sent to it). Anything not listed is a clash.
    private let neverTogether: Set<Set<String>> = [
        // ⌘F: the editor's Find, a review tab's Find in Review, and the terminal's find belong to the view that has the keyboard.
        ["editor:editor_find", "review:review_find", "app:find_in_terminal"],
        ["editor:editor_find", "review:review_find"],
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
        XCTAssertEqual(HerdrKeyChord.editorOwned.count, bare.count)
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
