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

    private func record(_ events: NSEvent..., for name: String = "zoom") -> HerdrShortcutRecording.Step {
        var recording = HerdrShortcutRecording(action: name, prefix: "ctrl+a")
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

    func testRecordingRefusesKeysThatCannotBeBound() {
        let refused = HerdrShortcutRecording.Step.refused("That key can’t be bound.")
        XCTAssertEqual(record(key("\u{F708}", code: 96)), refused, "F5")
        XCTAssertEqual(record(key("\u{F728}", code: 117)), refused, "Forward delete")
        XCTAssertEqual(record(key("\u{F729}", code: 115)), refused, "Home")
    }

    func testRecordingTabNumbersAndThePrefix() {
        XCTAssertEqual(record(key("3"), for: "switch_tab"), .recorded("prefix+1..9"))
        XCTAssertEqual(record(key("3", [.command, .control]), for: "switch_tab"), .recorded("cmd+ctrl+1..9"))
        XCTAssertEqual(record(key("x"), for: "switch_tab"), .refused("Press a digit from 1 to 9."))
        XCTAssertEqual(record(prefixKey, for: "prefix"), .recorded("ctrl+a"))
        XCTAssertEqual(record(key("x"), for: "prefix"), .refused("The prefix needs ⌃, ⌥ or ⌘."))
    }

    func testRecordedKeysRunTheirAction() {
        for event in [key("x"), key("?", .shift), key("-"), key("N", .shift), key("k", .command)] {
            guard case .recorded(let binding) = record(event) else { return XCTFail("Nothing recorded") }
            let map = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nzoom = \"\(binding)\"\n"))
            XCTAssertEqual(action(map.match(event, prefixPending: binding.hasPrefix("prefix+"))), "zoom", binding)
        }
    }

    // MARK: Conflicts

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
