import XCTest
@testable import wooloo

/// Which terminal acts on a ⌘ chord (design 2b of #394): only the one that has the keyboard.
@MainActor
final class TerminalShortcutRoutingTests: XCTestCase {
    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags, window: NSWindow, keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
    }

    private func terminal(_ binding: String, fired: @escaping (String) -> Void) -> HerdrTerminalTextView {
        let view = HerdrTerminalTextView(usingTextLayoutManager: false)
        view.shortcutMap = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nzoom = \"\(binding)\"\n"))
        view.onShortcut = fired
        return view
    }

    private func window(with views: [NSView]) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        for (index, view) in views.enumerated() {
            view.frame = NSRect(x: CGFloat(index) * 200, y: 0, width: 200, height: 200)
            window.contentView?.addSubview(view)
        }
        return window
    }

    func testADirectBindingStillFiresWhenTheTerminalHasTheKeyboard() {
        var fired: [String] = []
        let view = terminal("cmd+shift+x", fired: { fired.append($0) })
        let window = window(with: [view])
        XCTAssertTrue(window.makeFirstResponder(view))
        XCTAssertTrue(view.performKeyEquivalent(with: key("x", [.command, .shift], window: window)))
        XCTAssertEqual(fired, ["zoom"])
    }

    /// ⌘F when the menu takes it for no find (#573), in a terminal wooloo cannot search: the shell gets nothing.
    func testAnUnclaimedCommandFTypesNothingIntoTheShell() {
        var sent: [String] = []
        let view = terminal("cmd+shift+x", fired: { sent.append($0) })
        view.sendText = { text, _ in sent.append(text) }
        view.sendKey = { key, _ in sent.append(key) }
        view.sendPaste = { text, _ in sent.append(text) }
        let window = window(with: [view])
        XCTAssertTrue(window.makeFirstResponder(view))
        let event = key("f", .command, window: window, keyCode: 3)
        XCTAssertFalse(view.performKeyEquivalent(with: event))
        view.keyDown(with: event)
        XCTAssertEqual(sent, [])
    }

    /// ⇧⌘R opens the review (#415): a terminal that has the keyboard leaves it to the menu unless Herdr binds it.
    func testOpenReviewChangesReachesTheMenuUnlessHerdrBindsItsKey() {
        var fired: [String] = []
        let unbound = terminal("cmd+shift+x", fired: { fired.append($0) })
        let window = window(with: [unbound])
        XCTAssertTrue(window.makeFirstResponder(unbound))
        _ = unbound.performKeyEquivalent(with: key("r", [.command, .shift], window: window))
        XCTAssertEqual(fired, [], "no Herdr binding: the terminal does not take it, so the menu does")

        let bound = terminal("cmd+shift+r", fired: { fired.append($0) })
        let other = self.window(with: [bound])
        XCTAssertTrue(other.makeFirstResponder(bound))
        XCTAssertTrue(bound.performKeyEquivalent(with: key("r", [.command, .shift], window: other)))
        XCTAssertEqual(fired, ["zoom"], "the person's own binding wins in the terminal")
    }

    /// ⌃− is Go Back in Editor (#453), enabled when another pane's editor has history; with the terminal focused the
    /// key is still the terminal's (C-_, readline's undo), and nothing in the menu takes it first.
    func testAControlKeyIsTheFocusedTerminalsNotAMenuItems() {
        var fired: [String] = []
        let view = terminal("ctrl+minus", fired: { fired.append($0) })
        let window = window(with: [view])
        XCTAssertTrue(window.makeFirstResponder(view))
        XCTAssertTrue(view.performKeyEquivalent(with: key("-", .control, window: window)), "taken here, before any menu item")
        XCTAssertEqual(fired, ["zoom"], "a Herdr direct binding on it runs in the terminal")
        XCTAssertTrue(view.performKeyEquivalent(with: key("_", [.control, .shift], window: window)),
                      "⌃⇧− is Go Forward in Editor's key, and the terminal's while it has the keyboard")
    }

    /// Only the chords of the editor's own commands are taken: ⌃Tab and ⌃⇧Tab are AppKit's, for tabs of merged windows, and
    /// C-a and the like reach the terminal through `keyDown` as before.
    func testOtherControlChordsAreLeftToAppKit() {
        var fired: [String] = []
        let view = terminal("cmd+shift+x", fired: { fired.append($0) })
        let window = window(with: [view])
        XCTAssertTrue(window.makeFirstResponder(view))
        XCTAssertFalse(view.performKeyEquivalent(with: key("\t", .control, window: window, keyCode: 48)), "⌃Tab")
        XCTAssertFalse(view.performKeyEquivalent(with: key("\t", [.control, .shift], window: window, keyCode: 48)), "⌃⇧Tab")
        XCTAssertFalse(view.performKeyEquivalent(with: key("a", .control, window: window)), "C-a is not a menu key")
        XCTAssertEqual(fired, [])
    }

    /// Which chords are the editor's comes from its commands, not from a list: ⌃− and ⌃⇧− today.
    func testTheEditorsControlChordsComeFromItsCommands() {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        XCTAssertTrue(HerdrShortcutMap.isEditorOwned(key("-", .control, window: window)))
        XCTAssertTrue(HerdrShortcutMap.isEditorOwned(key("_", [.control, .shift], window: window)))
        XCTAssertFalse(HerdrShortcutMap.isEditorOwned(key("\t", .control, window: window, keyCode: 48)))
        XCTAssertFalse(HerdrShortcutMap.isEditorOwned(key("a", .control, window: window)))
        XCTAssertFalse(HerdrShortcutMap.isEditorOwned(key("-", .command, window: window)), "⌘− is not a ⌃ chord")
    }

    func testAControlKeyOfATerminalWithoutTheKeyboardIsNotTaken() {
        var fired: [String] = []
        let terminalView = terminal("ctrl+minus", fired: { fired.append($0) })
        let editor = NSView()
        let window = window(with: [terminalView, editor])
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(terminalView.performKeyEquivalent(with: key("-", .control, window: window)))
        XCTAssertEqual(fired, [], "the editor's Go Back is the menu's, not the unfocused terminal's binding")
    }

    func testCopyAndSelectAllStillReachSuper() {
        var fired: [String] = []
        let view = terminal("cmd+shift+x", fired: { fired.append($0) })
        let window = window(with: [view])
        XCTAssertTrue(window.makeFirstResponder(view))
        // Not Herdr's: the terminal does not take them as shortcuts, so AppKit goes on with its own meaning.
        _ = view.performKeyEquivalent(with: key("c", .command, window: window))
        _ = view.performKeyEquivalent(with: key("a", .command, window: window))
        XCTAssertEqual(fired, [])
    }

    func testATerminalWithoutTheKeyboardDoesNotActOnAChord() {
        var fired: [String] = []
        let terminalView = terminal("cmd+shift+x", fired: { fired.append($0) })
        let other = NSView()
        let window = window(with: [terminalView, other])
        XCTAssertTrue(window.makeFirstResponder(other), "a review, an editor or the sidebar has the keyboard")
        XCTAssertFalse(terminalView.performKeyEquivalent(with: key("x", [.command, .shift], window: window)))
        XCTAssertEqual(fired, [])
    }

    func testOnlyTheFocusedOfTwoTerminalsHandlesTheChord() {
        var first: [String] = []
        var second: [String] = []
        let a = terminal("cmd+shift+x", fired: { first.append($0) })
        let b = terminal("cmd+shift+x", fired: { second.append($0) })
        let window = window(with: [a, b])
        XCTAssertTrue(window.makeFirstResponder(b))
        let event = key("x", [.command, .shift], window: window)
        _ = a.performKeyEquivalent(with: event)
        _ = b.performKeyEquivalent(with: event)
        XCTAssertEqual(first, [])
        XCTAssertEqual(second, ["zoom"])
    }

    func testAPendingPrefixDoesNotSurviveTheKeyboardMovingAway() {
        var prefix: [Bool] = []
        let view = terminal("cmd+shift+x", fired: { _ in })
        view.onPrefixChanged = { prefix.append($0) }
        let other = NSView()
        let window = window(with: [view, other])
        XCTAssertTrue(window.makeFirstResponder(view))
        // The default prefix is ⌃⌘B.
        view.keyDown(with: key("b", [.control, .command], window: window))
        XCTAssertEqual(prefix, [true])
        XCTAssertTrue(window.makeFirstResponder(other))
        XCTAssertEqual(prefix, [true, false], "the next key in the terminal is not a prefixed one")
    }
}
