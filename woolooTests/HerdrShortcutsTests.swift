import AppKit
import XCTest
@testable import wooloo

/// Herdr's `[keys]` bindings applied to key events in the terminal.
final class HerdrShortcutsTests: XCTestCase {
    private let defaults = HerdrShortcutMap(document: HerdrConfigDocument(text: ""))

    private func key(_ characters: String, ignoringModifiers: String? = nil, code: UInt16 = 0,
                     _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: characters,
                         charactersIgnoringModifiers: ignoringModifiers ?? characters,
                         isARepeat: false, keyCode: code)!
    }

    private func action(_ match: HerdrShortcutMap.Match) -> String? {
        if case .action(let name) = match { return name }
        return nil
    }

    func testPreviousContextShortcutUsesAppSettingsWithoutAddingAnUnknownHerdrKey() {
        let map = HerdrShortcutMap(document: HerdrConfigDocument(text: ""), previousContextBindings: "ctrl+option+backspace")
        XCTAssertEqual(map.labels["previous_context"], ["ctrl+option+backspace"])
        XCTAssertFalse(HerdrShortcutDefinition.supported.contains { $0.key == "previous_context" })
        let disabled = HerdrShortcutMap(document: HerdrConfigDocument(text: ""), previousContextBindings: "")
        XCTAssertEqual(disabled.labels["previous_context"], [""])
    }

    func testDefaultPrefixThenKeyRunsTheAction() {
        guard case .prefix = defaults.match(key("\u{2}", ignoringModifiers: "b", code: 11, [.control, .command]), prefixPending: false) else {
            return XCTFail("ctrl+cmd+b should start the prefix")
        }
        XCTAssertEqual(action(defaults.match(key("c"), prefixPending: true)), "new_tab")
        XCTAssertEqual(action(defaults.match(key("-"), prefixPending: true)), "split_horizontal")
        XCTAssertEqual(action(defaults.match(key("N", ignoringModifiers: "N", .shift), prefixPending: true)), "new_workspace")
    }

    func testAgentControlAndOptionShortcutsPassWithoutPrefix() {
        for letter in ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z"] {
            for flags: NSEvent.ModifierFlags in [.control, .option] {
                guard case .pass = defaults.match(key(letter, flags), prefixPending: false) else {
                    return XCTFail("Agent shortcut intercepted: \(flags) + \(letter)")
                }
            }
        }
        for event in [key("\t", code: 48, .shift), key("\r", code: 36, .shift), key("\u{1b}", code: 53)] {
            guard case .pass = defaults.match(event, prefixPending: false) else {
                return XCTFail("Agent navigation key intercepted")
            }
        }
    }

    func testRepeatingConfiguredPrefixPassesItToTerminal() {
        let map = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nprefix = \"ctrl+b\""))
        guard case .pass = map.match(key("\u{2}", ignoringModifiers: "b", .control), prefixPending: true) else {
            return XCTFail("A repeated prefix belongs to the program")
        }
    }

    func testRepeatingCommandPrefixCancelsWithoutRoutingItThroughAppKitAgain() {
        guard case .consumed = defaults.match(key("b", [.control, .command]), prefixPending: true) else {
            return XCTFail("Repeating a native Command prefix should cancel it")
        }
    }

    func testTabNumbersSwitchTabs() {
        XCTAssertEqual(action(defaults.match(key("3"), prefixPending: true)), "switch_tab_3")
        XCTAssertEqual(action(defaults.match(key("9"), prefixPending: true)), "switch_tab_9")
    }

    /// Shift+/ arrives as "?" with "/" ignoring modifiers; the "?" binding must match.
    func testShiftedPunctuationMatchesItsSymbol() {
        XCTAssertEqual(action(defaults.match(key("?", ignoringModifiers: "/", .shift), prefixPending: true)), "help")
    }

    /// macOS applies Shift to charactersIgnoringModifiers too.
    func testShiftedSymbolMatchesWhenShiftStaysInTheCharacters() {
        XCTAssertEqual(action(defaults.match(key("?", .shift), prefixPending: true)), "help")
    }

    // MARK: Recording

    private func record(_ events: NSEvent..., for name: String = "zoom",
                        prefix: String = "ctrl+a") -> HerdrShortcutRecording.Step {
        var recording = HerdrShortcutRecording(action: name, prefix: prefix)
        var step = HerdrShortcutRecording.Step.cancelled
        for event in events { step = recording.take(event) }
        return step
    }

    private var prefixKey: NSEvent { key("\u{1}", ignoringModifiers: "a", .control) }

    func testRecordingWritesHerdrSyntax() {
        XCTAssertEqual(record(key("x")), .recorded("prefix+x"))
        XCTAssertEqual(record(key("-")), .recorded("prefix+minus"))
        XCTAssertEqual(record(key("N", .shift)), .recorded("prefix+shift+n"))
        XCTAssertEqual(record(key("?", .shift)), .recorded("prefix+?"))
        XCTAssertEqual(record(key("?", ignoringModifiers: "/", .shift)), .recorded("prefix+?"))
        XCTAssertEqual(record(key("\u{7f}", code: 51)), .recorded("prefix+backspace"))
        XCTAssertEqual(record(key("k", .command)), .recorded("cmd+k"))
        XCTAssertEqual(record(key("\u{18}", ignoringModifiers: "x", [.control, .option])), .recorded("ctrl+alt+x"))
        XCTAssertEqual(record(prefixKey), .prefixed)
        XCTAssertEqual(record(prefixKey, key("z")), .recorded("prefix+z"))
        XCTAssertEqual(record(prefixKey, key("k", .command)), .recorded("prefix+cmd+k"))
        XCTAssertEqual(record(key("\u{1b}", code: 53)), .cancelled)
        XCTAssertEqual(record(prefixKey, key("\u{1b}", code: 53)), .cancelled)
    }

    /// #581: under Control macOS gives a control code, or nothing, as the text of these keys, and the recorder took it for
    /// the key. What it records must match the same press.
    func testRecordingControlShiftWhoseTextIsAControlCode() {
        let events = [(key("\u{1f}", ignoringModifiers: "_", [.control, .shift]), "ctrl+_"),
                      (key("", ignoringModifiers: "_", [.control, .shift]), "ctrl+_"),
                      (key("\u{1b}", ignoringModifiers: "{", code: 33, [.control, .shift]), "ctrl+{"),
                      (key("\u{3}", ignoringModifiers: "C", [.control, .shift]), "ctrl+shift+c")]
        for (event, binding) in events {
            XCTAssertEqual(record(event), .recorded(binding))
            let map = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nzoom = \"\(binding)\"\n"))
            XCTAssertEqual(action(map.match(event, prefixPending: false)), "zoom", binding)
        }
    }

    /// #581: under Control macOS gives the symbol without Shift as the text ("," for ⌃⇧, on a US keyboard), and the
    /// recorder wrote that, the chord of ⌃, alone. It is ⌃<, which Herdr reads the same way.
    func testControlShiftAndASymbolIsTheShiftedSymbol() {
        let keys = [(",", "<", "ctrl+<"), (".", ">", "ctrl+>"), (";", ":", "ctrl+:"), ("/", "?", "ctrl+?"), ("=", "+", "ctrl+plus"),
                    ("'", "\"", "ctrl+\""), ("`", "~", "ctrl+~"), ("1", "!", "ctrl+!"), ("3", "#", "ctrl+#"),
                    ("\0", "@", "ctrl+@"), ("\u{1e}", "^", "ctrl+^")]
        for (text, symbol, binding) in keys {
            let event = key(text, ignoringModifiers: symbol, [.control, .shift])
            XCTAssertEqual(record(event), .recorded(binding))
            var document = HerdrConfigDocument(text: "")
            document.setBindings([binding], key: "zoom")
            let map = HerdrShortcutMap(document: document)
            XCTAssertEqual(action(map.match(event, prefixPending: false)), "zoom", binding)
            if text != "\0", text != "\u{1e}" {
                XCTAssertNil(action(map.match(key(text, .control), prefixPending: false)), "\(binding) without Shift")
            }
        }
        XCTAssertEqual(record(key("«", ignoringModifiers: "<", [.control, .option, .shift])), .recorded("ctrl+alt+<"))
        XCTAssertEqual(record(key(",", .control)), .recorded("ctrl+comma"))
    }

    /// #581: a binding recorded the old way still answers to the keys it was recorded with, but not in place of another
    /// binding that names them.
    func testShortcutsRecordedAsTheUnshiftedSymbolKeepTheirKeys() {
        func map(_ keys: String) -> HerdrShortcutMap { HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\n" + keys)) }
        let comma = key(",", .control), shiftComma = key(",", ignoringModifiers: "<", [.control, .shift])
        let old = map("zoom = \"ctrl+comma\"\nhelp = \"ctrl+slash\"\nsettings = \"prefix+ctrl+period\"\n")
        XCTAssertEqual(action(old.match(comma, prefixPending: false)), "zoom")
        XCTAssertEqual(action(old.match(shiftComma, prefixPending: false)), "zoom")
        XCTAssertEqual(action(old.match(key("/", ignoringModifiers: "?", [.control, .shift]), prefixPending: false)), "help")
        XCTAssertEqual(action(old.match(key(".", ignoringModifiers: ">", [.control, .shift]), prefixPending: true)), "settings")

        let both = map("zoom = \"ctrl+comma\"\nhelp = \"ctrl+<\"\n")
        XCTAssertEqual(action(both.match(comma, prefixPending: false)), "zoom")
        XCTAssertEqual(action(both.match(shiftComma, prefixPending: false)), "help")

        let prefix = map("prefix = \"ctrl+comma\"\nhelp = \"ctrl+<\"\n")
        XCTAssertEqual(action(prefix.match(shiftComma, prefixPending: false)), "help")
        guard case .prefix = map("prefix = \"ctrl+comma\"\n").match(shiftComma, prefixPending: false) else {
            return XCTFail("a prefix recorded the old way")
        }
        XCTAssertEqual(record(shiftComma, key("z"), prefix: "ctrl+comma"), .recorded("prefix+z"))
        // The binding that names the press as it is comes before the old recording.
        let exact = map("zoom = \"ctrl+comma\"\nhelp = \"ctrl+shift+comma\"\n")
        XCTAssertEqual(action(exact.match(comma, prefixPending: false)), "zoom")
        XCTAssertEqual(action(exact.match(shiftComma, prefixPending: false)), "help")
        // Tab numbers were always recorded with their Shift, so ⌃⇧1 is not ⌃1; another action was not.
        let one = key("1", .control), shiftOne = key("1", ignoringModifiers: "!", [.control, .shift])
        let tabs = map("switch_tab = \"ctrl+1..9\"\n")
        XCTAssertEqual(action(tabs.match(one, prefixPending: false)), "switch_tab_1")
        XCTAssertNil(action(tabs.match(shiftOne, prefixPending: false)))
        XCTAssertEqual(action(map("switch_tab = \"ctrl+shift+1..9\"\n").match(shiftOne, prefixPending: false)), "switch_tab_1")
        XCTAssertEqual(action(map("zoom = \"ctrl+1\"\n").match(shiftOne, prefixPending: false)), "zoom")
        // Without Control nothing changed, and an unbound chord still goes to the terminal.
        guard case .pass = old.match(key(";", ignoringModifiers: ":", [.control, .shift]), prefixPending: false) else {
            return XCTFail("⌃⇧; is not bound")
        }
    }

    /// Go Back and Go Forward in Editor stay the editor's keys, on a US keyboard and on Latin American.
    func testControlMinusStaysTheEditorsKey() {
        for event in [key("\u{1f}", ignoringModifiers: "-", code: 27, .control), key("", ignoringModifiers: "-", code: 44, .control),
                      key("\u{1f}", ignoringModifiers: "_", code: 27, [.control, .shift])] {
            XCTAssertTrue(HerdrShortcutMap.isEditorOwned(event))
        }
        XCTAssertFalse(HerdrShortcutMap.isEditorOwned(key(",", ignoringModifiers: "<", [.control, .shift])))
    }

    func testRecordingRefusesKeysThatCannotBeBound() {
        let refused = HerdrShortcutRecording.Step.refused("That key can’t be bound.")
        let keys: [(String, UInt16, String)] = [("\u{F728}", 117, "Forward delete"), ("\u{F729}", 115, "Home"),
                                               ("\u{F72B}", 119, "End"), ("\u{F72C}", 116, "Page Up"),
                                               ("\u{F72D}", 121, "Page Down")]
        for (characters, code, name) in keys {
            XCTAssertEqual(record(key(characters, code: code, .function)), refused, name)
            XCTAssertEqual(record(key(characters, code: code, [.command, .function]), for: "prefix"), refused, name)
        }
        XCTAssertEqual(record(key("\u{F71C}", .function)), refused, "F25")
    }

    func testRecordingFunctionKeys() {
        let f5 = key("\u{F708}", code: 96, .function)
        let f12 = key("\u{F70F}", code: 111, .function)
        XCTAssertEqual(record(key("\u{F704}", code: 122, .function)), .recorded("f1"))
        XCTAssertEqual(record(key("\u{F71B}", .function)), .recorded("f24"))
        XCTAssertEqual(record(f5), .recorded("f5"))
        XCTAssertEqual(record(key("\u{F708}", code: 96, [.shift, .function])), .recorded("shift+f5"))
        XCTAssertEqual(record(key("\u{F708}", code: 96, [.command, .function])), .recorded("cmd+f5"))
        XCTAssertEqual(record(prefixKey, f5), .recorded("prefix+f5"))

        XCTAssertEqual(record(f12, for: "prefix"), .recorded("f12"))
        XCTAssertEqual(record(key("\u{F70F}", code: 111, [.control, .function]), for: "prefix"), .recorded("ctrl+f12"))
        XCTAssertEqual(record(f12, prefix: "f12"), .prefixed)
        XCTAssertEqual(record(f12, key("x"), prefix: "f12"), .recorded("prefix+x"))
        XCTAssertEqual(record(f12, f5, prefix: "f12"), .recorded("prefix+f5"))
        XCTAssertEqual(record(f12, key("3"), for: "switch_tab", prefix: "f12"), .recorded("prefix+1..9"))
        XCTAssertEqual(record(f5, for: "switch_tab"), .refused("Press a digit from 1 to 9."))
    }

    func testRecordingTabNumbersAndThePrefix() {
        XCTAssertEqual(record(key("3"), for: "switch_tab"), .recorded("prefix+1..9"))
        XCTAssertEqual(record(key("3", [.command, .control]), for: "switch_tab"), .recorded("cmd+ctrl+1..9"))
        XCTAssertEqual(record(key("x"), for: "switch_tab"), .refused("Press a digit from 1 to 9."))
        XCTAssertEqual(record(prefixKey, for: "prefix"), .recorded("ctrl+a"))
        XCTAssertEqual(record(key("x"), for: "prefix"), .refused("The prefix needs ⌃, ⌥ or ⌘, or a function key."))
    }

    func testRecordedKeysRunTheirAction() {
        for event in [key("x"), key("?", .shift), key("-"), key("N", .shift), key("k", .command),
                      key("\u{F708}", code: 96, .function), key("\u{F708}", code: 96, [.shift, .function])] {
            guard case .recorded(let binding) = record(event) else { return XCTFail("Nothing recorded") }
            let map = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nzoom = \"\(binding)\"\n"))
            XCTAssertEqual(action(map.match(event, prefixPending: binding.hasPrefix("prefix+"))), "zoom", binding)
        }
    }

    // MARK: Menu keys

    /// A menu bar with the shapes AppKit and SwiftUI use for shortcuts.
    @MainActor
    private func menuShortcuts() -> HerdrMenuShortcuts {
        let submenu = NSMenu(title: "App")
        let add = { (title: String, key: String, mask: NSEvent.ModifierFlags) in
            submenu.addItem(withTitle: title, action: nil, keyEquivalent: key).keyEquivalentModifierMask = mask
        }
        add("Quit wooloo", "q", .command)
        add("Close Window", "w", [.command, .shift])
        add("Redo", "Z", .command)
        add("Help", "/", [.command, .shift])
        add("Delete", "\u{8}", .command)
        add("First Tab", "1", .command)
        add("Dictation", "d", .function)
        let bar = NSMenu()
        let parent = NSMenuItem(title: "App", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        bar.addItem(parent)
        return HerdrMenuShortcuts(menu: bar)
    }

    private func record(_ events: NSEvent..., for name: String = "zoom",
                        menu: HerdrMenuShortcuts) -> HerdrShortcutRecording.Step {
        var recording = HerdrShortcutRecording(action: name, prefix: "ctrl+a", menu: menu)
        var step = HerdrShortcutRecording.Step.cancelled
        for event in events { step = recording.take(event) }
        return step
    }

    @MainActor
    func testRecordingRefusesTheMenusKeys() {
        let menu = menuShortcuts()
        let quit = HerdrShortcutRecording.Step.refused("⌘Q is “Quit wooloo” in wooloo’s menu.")
        XCTAssertEqual(record(key("q", .command), menu: menu), quit)
        XCTAssertEqual(record(key("q", .command), for: "prefix", menu: menu), quit)
        XCTAssertEqual(record(prefixKey, key("q", .command), menu: menu), .recorded("prefix+cmd+q"))
        XCTAssertEqual(record(key("W", [.command, .shift]), menu: menu),
                       .refused("⇧⌘W is “Close Window” in wooloo’s menu."))
        XCTAssertEqual(record(key("Z", [.command, .shift]), menu: menu),
                       .refused("⇧⌘Z is “Redo” in wooloo’s menu."))
        XCTAssertEqual(record(key("?", [.command, .shift]), menu: menu),
                       .refused("⌘? is “Help” in wooloo’s menu."))
        XCTAssertEqual(record(key("\u{7f}", code: 51, .command), menu: menu),
                       .refused("⌘⌫ is “Delete” in wooloo’s menu."))
        XCTAssertEqual(record(key("3", .command), for: "switch_tab", menu: menu),
                       .refused("⌘1 is “First Tab” in wooloo’s menu."))
        XCTAssertEqual(record(prefixKey, key("3", .command), for: "switch_tab", menu: menu),
                       .recorded("prefix+cmd+1..9"))
        XCTAssertEqual(record(key("k", .command), menu: menu), .recorded("cmd+k"))
        XCTAssertEqual(record(key("q"), menu: menu), .recorded("prefix+q"))
        // AppKit may or may not keep the Globe flag on the fixture's Dictation item.
        XCTAssertEqual(record(key("d"), menu: menu), .recorded("prefix+d"), "A Globe-key shortcut is not d")
        XCTAssertEqual(record(key("d", .command), menu: menu), .recorded("cmd+d"))
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: ["zoom": ["d"]], menu: menu)["zoom"],
                       "“d” would take over typing. Start it with prefix+.")
    }

    /// The menus the running app actually has, which the settings screen reads.
    @MainActor
    func testTheAppsMenuKeysAreFound() {
        let menu = HerdrMenuShortcuts(menu: NSApp.mainMenu)
        for event in [key("q", .command), key("W", [.command, .shift])] {
            guard case .refused = record(event, menu: menu) else {
                XCTFail("\(event.charactersIgnoringModifiers ?? "") is a menu shortcut")
                continue
            }
        }
    }

    @MainActor
    func testBindingsOnTheMenusKeysAreFlagged() {
        let menu = menuShortcuts()
        let problems = HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: [
            "zoom": ["cmd+q"], "help": ["cmd+shift+/"], "switch_tab": ["cmd+1..9"], "new_tab": ["prefix+cmd+q"]
        ], menu: menu)
        XCTAssertEqual(problems["zoom"], "“cmd+q” would take the keys of “Quit wooloo” in wooloo’s menu.")
        XCTAssertEqual(problems["help"], "“cmd+shift+/” would take the keys of “Help” in wooloo’s menu.")
        XCTAssertEqual(problems["switch_tab"], "“cmd+1..9” would take the keys of “First Tab” in wooloo’s menu.")
        XCTAssertNil(problems["new_tab"], "After the prefix, the menu keeps its keys")
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "cmd+q", bindings: [:], menu: menu)["prefix"],
                       "“cmd+q” would take the keys of “Quit wooloo” in wooloo’s menu.")
    }

    // MARK: Conflicts

    func testNamedKeysThatTypeAreFlagged() {
        let problems = HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: [
            "zoom": ["enter"], "help": ["tab"], "settings": ["backspace"], "new_tab": ["shift+enter"],
            "next_tab": ["ctrl+tab"]
        ])
        for (key, binding) in [("zoom", "enter"), ("help", "tab"), ("settings", "backspace"), ("new_tab", "shift+enter")] {
            XCTAssertEqual(problems[key], "“\(binding)” would take over typing. Start it with prefix+.", binding)
        }
        XCTAssertNil(problems["next_tab"])
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "tab", bindings: [:])["prefix"],
                       "“tab” would take over typing. Add ⌃, ⌥ or ⌘.")
    }

    func testBindingsThatCannotRunAsWrittenSayWhy() {
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: [:]), [:])
        let problems = HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: [
            "zoom": ["prefix+c"], "help": ["ctrl+a"], "settings": ["x"], "toggle_sidebar": ["prefix+esc"],
            "reload_config": ["hyper+r"], "switch_tab": ["prefix+t"]
        ])
        XCTAssertEqual(problems["zoom"], "Same keys as New Tab.")
        XCTAssertEqual(problems["new_tab"], "Same keys as Zoom Pane.")
        XCTAssertEqual(problems["help"], "“ctrl+a” is the prefix’s own keys, so it never runs.")
        XCTAssertEqual(problems["settings"], "“x” would take over typing. Start it with prefix+.")
        XCTAssertEqual(problems["toggle_sidebar"], "Esc cancels the prefix, so “prefix+esc” never runs.")
        XCTAssertEqual(problems["reload_config"], "wooloo can’t read “hyper+r”.")
        XCTAssertEqual(problems["switch_tab"], "“prefix+t” needs the 1..9 form, such as prefix+1..9.")
        XCTAssertEqual(problems.count, 7)
    }

    func testTabNumbersConflictAndThePrefixIsChecked() {
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: ["zoom": ["prefix+3"]])["zoom"],
                       "Same keys as Switch to Tab 1–9.")
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "x", bindings: [:])["prefix"],
                       "“x” would take over typing. Add ⌃, ⌥ or ⌘.")
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "hyper+x", bindings: [:])["prefix"],
                       "wooloo can’t read “hyper+x”, so it uses cmd+ctrl+b.")
        XCTAssertEqual(HerdrShortcutMap.display("prefix+shift+n", prefix: "cmd+ctrl+b"), "⌃⌘B ⇧N")
    }

    func testPendingPrefixConsumesEscapeAndUnboundKeys() {
        guard case .consumed = defaults.match(key("\u{1b}", code: 53), prefixPending: true) else {
            return XCTFail("Escape should cancel the prefix")
        }
        guard case .consumed = defaults.match(key("q"), prefixPending: true) else {
            return XCTFail("An unbound key should cancel the prefix")
        }
    }

    func testKeysWithoutPrefixPassToTheTerminal() {
        guard case .pass = defaults.match(key("c"), prefixPending: false) else {
            return XCTFail("Plain keys belong to the pane")
        }
    }

    func testConfiguredPrefixAndDirectBindings() {
        let map = HerdrShortcutMap(document: HerdrConfigDocument(text: """
        [keys]
        prefix = "ctrl+a"
        zoom = ["cmd+shift+z", "prefix+z"]
        new_tab = "prefix+N"
        """))
        guard case .prefix = map.match(key("\u{1}", ignoringModifiers: "a", code: 0, .control), prefixPending: false) else {
            return XCTFail("ctrl+a should be the prefix")
        }
        guard case .pass = map.match(key("\u{2}", ignoringModifiers: "b", code: 11, .control), prefixPending: false) else {
            return XCTFail("ctrl+b is no longer the prefix")
        }
        XCTAssertEqual(action(map.match(key("z", ignoringModifiers: "Z", [.command, .shift]), prefixPending: false)), "zoom")
        XCTAssertEqual(action(map.match(key("z"), prefixPending: true)), "zoom")
        // An uppercase letter means Shift.
        XCTAssertEqual(action(map.match(key("N", ignoringModifiers: "N", .shift), prefixPending: true)), "new_tab")
        XCTAssertNil(action(map.match(key("c"), prefixPending: true)))
    }

    func testInvalidPrefixFallsBackToCommandControlB() {
        let map = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nprefix = \"hyper+x\"\n"))
        guard case .prefix = map.match(key("\u{2}", ignoringModifiers: "b", code: 11, [.control, .command]), prefixPending: false) else {
            return XCTFail("An unreadable prefix should fall back to ctrl+cmd+b")
        }
    }

    func testFunctionKeyBindingsRun() {
        let map = HerdrShortcutMap(document: HerdrConfigDocument(text: """
        [keys]
        prefix = "f12"
        zoom = ["f5", "prefix+F3"]
        new_tab = "ctrl+shift+f24"
        """))
        guard case .prefix = map.match(key("\u{f70f}", code: 111, .function), prefixPending: false) else {
            return XCTFail("F12 should be the prefix")
        }
        XCTAssertEqual(action(map.match(key("\u{f708}", code: 96, .function), prefixPending: false)), "zoom")
        XCTAssertEqual(action(map.match(key("\u{f706}", code: 99, .function), prefixPending: true)), "zoom")
        XCTAssertEqual(action(map.match(key("\u{f71b}", [.control, .shift, .function]), prefixPending: false)), "new_tab")
        guard case .pass = map.match(key("\u{f709}", code: 97, .function), prefixPending: false) else {
            return XCTFail("An unbound function key belongs to the pane")
        }
    }

    func testDirectFunctionKeysWarnThatTerminalProgramsLoseThem() {
        let problems = HerdrShortcutMap.problems(prefix: "f12", bindings: [
            "zoom": ["shift+f5"], "new_tab": ["prefix+f6"], "close_pane": ["cmd+f7"],
        ])
        XCTAssertEqual(problems["zoom"], "“shift+f5” won’t reach terminal programs. Start it with prefix+ to leave it to them.")
        XCTAssertNil(problems["new_tab"])
        XCTAssertNil(problems["close_pane"], "⌘ keys never reach the terminal")
        XCTAssertNil(problems["prefix"], "Pressing the prefix twice sends it")
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: ["zoom": ["nonsense", "f5"]])["zoom"],
                       "wooloo can’t read “nonsense”.")
    }

    @MainActor
    func testFunctionKeyMenuShortcutsAreRefused() {
        let bar = NSMenu()
        let parent = NSMenuItem(title: "App", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "App")
        submenu.addItem(withTitle: "Reload", action: nil, keyEquivalent: "\u{f708}").keyEquivalentModifierMask = []
        submenu.addItem(withTitle: "Zoom All", action: nil, keyEquivalent: "\u{f709}").keyEquivalentModifierMask = .command
        submenu.addItem(withTitle: "Run", action: nil, keyEquivalent: "\u{f70a}")
            .keyEquivalentModifierMask = [.command, .function]
        parent.submenu = submenu
        bar.addItem(parent)
        let menu = HerdrMenuShortcuts(menu: bar)
        XCTAssertEqual(record(key("\u{F708}", code: 96, .function), menu: menu),
                       .refused("F5 is “Reload” in wooloo’s menu."))
        XCTAssertEqual(record(key("\u{F709}", code: 97, [.command, .function]), menu: menu),
                       .refused("⌘F6 is “Zoom All” in wooloo’s menu."))
        XCTAssertEqual(record(key("\u{F70A}", code: 98, [.command, .function]), menu: menu),
                       .refused("⌘F7 is “Run” in wooloo’s menu."))
    }

    /// ⌃− is Go Back in Editor, which applies only with the editor focused; a direct `ctrl+minus` runs in the terminal
    /// (which takes ⌃ keys before any menu item), so Settings reports nothing against it (#453).
    @MainActor
    func testAControlKeyMenuItemIsNotAConflictForADirectBinding() {
        let bar = NSMenu()
        let parent = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "File")
        submenu.addItem(withTitle: "Go Back in Editor", action: nil, keyEquivalent: "-").keyEquivalentModifierMask = .control
        submenu.addItem(withTitle: "Go to Line…", action: nil, keyEquivalent: "l").keyEquivalentModifierMask = .command
        submenu.addItem(withTitle: "Show Next Tab", action: nil, keyEquivalent: "\t").keyEquivalentModifierMask = .control
        parent.submenu = submenu
        bar.addItem(parent)
        let menu = HerdrMenuShortcuts(menu: bar)
        XCTAssertNil(HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: ["zoom": ["ctrl+minus"]], menu: menu)["zoom"])
        XCTAssertEqual(record(key("-", .control), menu: menu), .recorded("ctrl+minus"), "recording it in Settings is accepted too")
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: ["zoom": ["cmd+l"]], menu: menu)["zoom"],
                       "“cmd+l” would take the keys of “Go to Line…” in wooloo’s menu.", "a ⌘ item still collides")
        XCTAssertEqual(HerdrShortcutMap.problems(prefix: "ctrl+a", bindings: ["zoom": ["ctrl+tab"]], menu: menu)["zoom"],
                       "“ctrl+tab” would take the keys of “Show Next Tab” in wooloo’s menu.", "another ⌃ item still collides")
    }

    func testDisplayLabelsUseMacSymbols() {
        XCTAssertEqual(defaults.displayLabel(for: "split_horizontal"), "⌃⌘B -")
        XCTAssertEqual(defaults.displayLabel(for: "new_workspace"), "⌃⌘B ⇧N")
        let map = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nzoom = \"cmd+option+enter\"\n"))
        XCTAssertEqual(map.displayLabel(for: "zoom"), "⌥⌘↩")
        XCTAssertNil(map.displayLabel(for: "unknown"))
    }
}

/// Action names from Herdr's key bindings and wooloo's menus, as commands.
final class HerdrCommandTests: XCTestCase {
    /// Every action a binding can produce is handled; `switch_tab` expands to one action per tab.
    func testEveryBindableActionIsACommand() {
        for definition in HerdrShortcutDefinition.supported where definition.key != "switch_tab" {
            XCTAssertNotNil(HerdrCommand(action: definition.key), definition.key)
        }
        XCTAssertEqual((1...9).compactMap { HerdrCommand(action: "switch_tab_\($0)") }, (1...9).map { .switchTab($0) })
    }

    func testMenuActionsAreCommands() {
        let menu = ["close_current_tab", "switch_session", "setup_herdr", "toggle_files_sidebar", "refresh_files",
                    "rename_workspace", "close_workspace", "rename_tab", "close_tab", "close_pane",
                    "project_search", "project_replace", "copy_pane_cwd", "reveal_pane_cwd", "toggle_wrap_lines"]
        for action in menu { XCTAssertNotNil(HerdrCommand(action: action), action) }
        XCTAssertEqual(HerdrCommand(action: "project_replace"), .projectSearch(replace: true))
        XCTAssertEqual(HerdrCommand(action: "split_vertical"), .splitPane("right"))
        XCTAssertEqual(HerdrCommand(action: "split_horizontal"), .splitPane("down"))
        XCTAssertEqual(HerdrCommand(action: "previous_tab"), .cycleTab(-1))
    }

    func testUnknownActionsAreIgnored() {
        for action in ["", "unknown", "switch_tab_", "switch_tab_0", "switch_tab_x", "switch_tab_-1"] {
            XCTAssertNil(HerdrCommand(action: action), action)
        }
    }

    func testTabCyclingWrapsAround() {
        let tabs = ["t1", "t2", "t3"]
        XCTAssertEqual(HerdrCommand.tab(1, from: "t1", in: tabs), "t2")
        XCTAssertEqual(HerdrCommand.tab(1, from: "t3", in: tabs), "t1")
        XCTAssertEqual(HerdrCommand.tab(-1, from: "t1", in: tabs), "t3")
        XCTAssertEqual(HerdrCommand.tab(-4, from: "t1", in: tabs), "t3")
        XCTAssertEqual(HerdrCommand.tab(1, from: "t1", in: ["t1"]), "t1")
        XCTAssertNil(HerdrCommand.tab(1, from: nil, in: tabs))
        XCTAssertNil(HerdrCommand.tab(1, from: "gone", in: tabs))
        XCTAssertNil(HerdrCommand.tab(1, from: "t1", in: []))
    }
}
