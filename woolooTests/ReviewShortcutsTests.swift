import SwiftUI
import XCTest
@testable import wooloo

/// The review's keys against everything else that has a key (design 1 and 2 of #394).
@MainActor
final class ReviewShortcutsTests: XCTestCase {
    private func state(_ configure: (inout WoolooCommandAvailability) -> Void) -> WoolooCommandAvailability {
        var availability = WoolooCommandAvailability()
        availability.isConnected = true
        availability.hasSpace = true
        availability.tabCount = 3
        availability.hasPane = true
        availability.hasFiles = true
        availability.canOpenReview = true
        configure(&availability)
        return availability
    }

    /// The focus states that decide which keys apply: who has the keyboard.
    private var states: [(name: String, availability: WoolooCommandAvailability)] {
        let allKeyed = Set(ReviewCommand.allCases.filter { $0.shortcut != nil && $0.requirement == .reviewView }.map(\.rawValue))
        return [
            ("a terminal", state { $0.findsInTerminal = true }),
            ("an editor", state { $0.hasFileDocument = true; $0.showsSource = true; $0.hasFocusedDocument = true }),
            // An editor with the keyboard, notes it can take and changes to walk: it serves these three on the review's target (#448, #445).
            ("an editor with the keyboard and changes", state {
                $0.hasFileDocument = true; $0.showsSource = true; $0.hasFocusedDocument = true
                $0.reviewActions = [ReviewCommand.addNote, .nextChange, .previousChange].map(\.rawValue).reduce(into: Set<String>()) { $0.insert($1) }
            }),
            // The editor is the focused panel, but the explorer or a field has the keyboard: it serves nothing.
            ("an editor panel without the keyboard", state { $0.hasFileDocument = true; $0.showsSource = true; $0.hasFocusedDocument = true }),
            ("the explorer tree", state { $0.explorerActions = Set(ExplorerFileCommand.paletteCommands.map(\.paletteAction)) }),
            ("the review's table", state { $0.hasFocusedDocument = true; $0.reviewActions = allKeyed }),
            ("the review's find bar", state { $0.hasFocusedDocument = true; $0.reviewActions = [ReviewCommand.find.rawValue] }),
            // The palette lists what applied when it opened, so it is the state of the place it opened from.
            ("the palette opened from the table", state { $0.hasFocusedDocument = true; $0.reviewActions = allKeyed })
        ]
    }

    /// Whatever has a key, in a state where a review command is available, shares it with no other available command:
    /// ⌘⌫ and ⌥⌘N are never enabled twice at once.
    func testNoReviewKeyIsEnabledTwiceAtOnce() {
        for (name, availability) in states {
            let available = WoolooCommandItem.all.filter { $0.isAvailable(availability) && $0.shortcutLabel != nil }
            let byKey = Dictionary(grouping: available, by: { $0.shortcutLabel! })
            for (key, items) in byKey where items.contains(where: { ReviewCommand(action: $0.action) != nil }) {
                XCTAssertEqual(items.map(\.action).count, 1, "\(key) in \(name): \(items.map(\.action))")
            }
        }
    }

    func testKeyedReviewCommandsAreOffWhereAnotherViewHasTheKeyboard() {
        let served: Set<ReviewCommand> = [.addNote, .nextChange, .previousChange]
        for (name, availability) in states where !name.contains("review") && !name.contains("palette opened from the table") {
            for command in ReviewCommand.allCases where command.shortcut != nil && command.requirement == .reviewView {
                // The one exception: an editor with the keyboard serves its notes and walks its changes with the review's keys.
                let serves = name == "an editor with the keyboard and changes" && served.contains(command)
                XCTAssertEqual(WoolooCommandItem.named(command.rawValue)?.isAvailable(availability) == true, serves, "\(command) in \(name)")
            }
        }
    }

    /// ⌥⌘N and ⌃⌘↓ are available together in an editor with the keyboard and changes, each once, and no other command shares their keys.
    func testAddNoteAndNextChangeAreBothAvailableInAnEditorWithTheKeyboard() throws {
        let (_, editor) = try XCTUnwrap(states.first { $0.name == "an editor with the keyboard and changes" })
        let notes = try XCTUnwrap(WoolooCommandItem.named(ReviewCommand.addNote.rawValue))
        let next = try XCTUnwrap(WoolooCommandItem.named(ReviewCommand.nextChange.rawValue))
        let previous = try XCTUnwrap(WoolooCommandItem.named(ReviewCommand.previousChange.rawValue))
        XCTAssertTrue(notes.isAvailable(editor) && next.isAvailable(editor) && previous.isAvailable(editor))
        for item in [notes, next, previous] {
            let sharing = WoolooCommandItem.all.filter { $0.isAvailable(editor) && $0.shortcutLabel == item.shortcutLabel }
            XCTAssertEqual(sharing.map(\.action), [item.action], item.shortcutLabel ?? "")
        }
        // The panel is the editor's but the explorer or a field has the keyboard: neither is available.
        let (_, withoutKeyboard) = try XCTUnwrap(states.first { $0.name == "an editor panel without the keyboard" })
        XCTAssertFalse(next.isAvailable(withoutKeyboard))
        XCTAssertFalse(notes.isAvailable(withoutKeyboard))
    }

    /// Open Review Changes (#415) is the one keyed command that works wherever the keyboard is, and its key is nobody else's:
    /// not in the menu, the palette, the editor or the explorer, whichever group, and not in a state where it is off.
    func testOpenReviewChangesHasAKeyEveryStateOffersAndNoOtherCommandHas() {
        let item = WoolooCommandItem.named(ReviewCommand.openReviewChanges.rawValue)
        XCTAssertEqual(item?.shortcutLabel, "⇧⌘R")
        XCTAssertEqual(WoolooCommandItem.all.filter { $0.shortcutLabel == "⇧⌘R" }.map(\.action), [ReviewCommand.openReviewChanges.rawValue])
        for (name, availability) in states {
            XCTAssertTrue(item?.isAvailable(availability) == true, "available in \(name)")
        }
        XCTAssertFalse(item?.isAvailable(WoolooCommandAvailability()) == true, "nowhere to open a review")
    }

    /// The explorer's key monitor does not take a review key unless the tree has the keyboard.
    func testTheExplorerMonitorLetsEveryReviewKeyThroughWithTheTreeNotFocused() throws {
        for command in ReviewCommand.allCases {
            guard let key = command.shortcut, let event = event(for: key) else { continue }
            XCTAssertNil(ExplorerFileCommand.matching(event, treeFocused: false), "\(command)")
        }
        // With the tree focused it takes its own: ⌘⌫ moves to the Trash.
        let delete = try XCTUnwrap(event(for: ReviewKey(.delete, .command)))
        XCTAssertEqual(ExplorerFileCommand.matching(delete, treeFocused: true), .trash)
    }

    /// ⏎ on a file of Changes opens the review at it (#435): Rename, which ⏎ means in Files, does not apply there.
    func testReturnOpensInChangesAndRenamesInFiles() throws {
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags = [], code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: 0, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        let enter = try key("\r", code: 36)
        XCTAssertEqual(ExplorerFileCommand.matching(enter, treeFocused: true), .rename)
        XCTAssertEqual(ExplorerFileCommand.matching(enter, treeFocused: true, inChanges: true), .open)
        XCTAssertEqual(ExplorerFileCommand.matching(try key("\r", code: 76), treeFocused: true, inChanges: true), .open)
        XCTAssertNil(ExplorerFileCommand.matching(enter, treeFocused: false, inChanges: true))
        let down = try key(String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .function], code: 125)
        XCTAssertEqual(ExplorerFileCommand.matching(down, treeFocused: true, inChanges: true), .open)
        // A command Changes does not offer is not taken there, so its key reaches the window.
        let copy = try key("c", .command, code: 8)
        XCTAssertEqual(ExplorerFileCommand.matching(copy, treeFocused: true), .copy)
        XCTAssertNil(ExplorerFileCommand.matching(copy, treeFocused: true, inChanges: true))
    }

    func testNoReviewKeyIsADirectBindingOrADefaultOfHerdr() {
        let defaults = HerdrShortcutMap(document: HerdrConfigDocument(text: ""))
        for command in ReviewCommand.allCases {
            guard let key = command.shortcut, let event = event(for: key) else { continue }
            if case .action(let action) = defaults.match(event, prefixPending: false) {
                XCTFail("\(command) is Herdr's \(action)")
            }
        }
    }

    private func event(for key: ReviewKey) -> NSEvent? {
        var flags: NSEvent.ModifierFlags = []
        if key.modifiers.contains(.command) { flags.insert(.command) }
        if key.modifiers.contains(.option) { flags.insert(.option) }
        if key.modifiers.contains(.control) { flags.insert(.control) }
        if key.modifiers.contains(.shift) { flags.insert(.shift) }
        let (characters, code): (String, UInt16)
        switch key.key {
        case .character(let character): (characters, code) = (String(character), 0)
        case .up: (characters, code) = (String(UnicodeScalar(NSUpArrowFunctionKey)!), 126)
        case .down: (characters, code) = (String(UnicodeScalar(NSDownArrowFunctionKey)!), 125)
        case .left: (characters, code) = (String(UnicodeScalar(NSLeftArrowFunctionKey)!), 123)
        case .right: (characters, code) = (String(UnicodeScalar(NSRightArrowFunctionKey)!), 124)
        case .delete: (characters, code) = ("\u{7F}", 51)
        }
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }
}
