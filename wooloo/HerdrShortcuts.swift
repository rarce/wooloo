import AppKit
import Combine
import Foundation
import SwiftUI

struct HerdrShortcutDefinition: Identifiable {
    let key: String
    let title: String
    let defaultBindings: [String]
    var id: String { key }

    static let previousContext = Self(key: "previous_context", title: "Back to Previous Context", defaultBindings: ["prefix+backspace"])

    static let supported: [Self] = [
        .init(key: "help", title: "Shortcut help", defaultBindings: ["prefix+?"]),
        .init(key: "settings", title: "Settings", defaultBindings: ["prefix+s"]),
        .init(key: "new_workspace", title: "New Space", defaultBindings: ["prefix+shift+n"]),
        .init(key: "new_tab", title: "New Tab", defaultBindings: ["prefix+c"]),
        .init(key: "previous_tab", title: "Previous Tab", defaultBindings: ["prefix+p"]),
        .init(key: "next_tab", title: "Next Tab", defaultBindings: ["prefix+n"]),
        .init(key: "switch_tab", title: "Switch to Tab 1–9", defaultBindings: ["prefix+1..9"]),
        .init(key: "toggle_sidebar", title: "Toggle Sidebar", defaultBindings: ["prefix+b"]),
        .init(key: "focus_pane_left", title: "Focus Pane Left", defaultBindings: ["prefix+h"]),
        .init(key: "focus_pane_down", title: "Focus Pane Down", defaultBindings: ["prefix+j"]),
        .init(key: "focus_pane_up", title: "Focus Pane Up", defaultBindings: ["prefix+k"]),
        .init(key: "focus_pane_right", title: "Focus Pane Right", defaultBindings: ["prefix+l"]),
        .init(key: "split_vertical", title: "Split Right", defaultBindings: ["prefix+v"]),
        .init(key: "split_horizontal", title: "Split Down", defaultBindings: ["prefix+minus"]),
        .init(key: "zoom", title: "Zoom Pane", defaultBindings: ["prefix+z"]),
        .init(key: "reload_config", title: "Reload Herdr Config", defaultBindings: ["prefix+shift+r"])
    ]
}

/// What a shortcut or menu item asks wooloo to do, from Herdr's action names plus wooloo's own.
enum HerdrCommand: Equatable {
    case help, settings, reloadConfig, switchSession, previousContext
    /// The in-app help for the editor's changes on disk, Keep Mine, viewed marks and keys (#482).
    case editorHelp
    /// The first-run setup again, to choose or repair this Mac's Herdr.
    case setUpHerdr
    /// The Remote Access settings, which publish this Mac's SSH through a Cloudflare Tunnel.
    case remoteAccess
    /// Asks Sparkle for a newer wooloo release.
    case checkForUpdates
    case newWorkspace, renameWorkspace, closeWorkspace
    /// Shifts the selected Space one place: −1 up, +1 down.
    case moveWorkspace(Int)
    case newTab, renameTab, closeTab
    /// A new empty editor tab, "Untitled-N", saved later wherever the user chooses.
    case newUntitledFile
    /// The tab `delta` places away within the Space, wrapping around.
    case cycleTab(Int)
    /// The Space's tab at a 1-based position.
    case switchTab(Int)
    /// Closes whatever the main panel shows: search, a document, or else the terminal tab.
    case closeCurrentTab
    case focusPane(String), splitPane(String), zoom, closePane
    case toggleSidebar, toggleFilesSidebar, refreshFiles
    /// Wraps lines in document editors, or stops wrapping them; see `EditorLineWrapping`.
    case toggleWrapLines
    case projectSearch(replace: Bool)
    /// Go to File; while it is open, selects the next file.
    case quickOpen
    /// Go to File on the symbols of the focused file (`@`); while it is open, the next symbol.
    case goToSymbol
    /// Go to File on the symbols across the Space (`#`); while it is open, the next symbol.
    case goToWorkspaceSymbol
    /// The command palette; while it is open, selects the next command.
    case commandPalette
    /// An action of the open file's editor, from the command palette.
    case editor(EditorCommand)
    /// A file command of the focused explorer tree, from the command palette.
    case explorer(ExplorerFileCommand)
    /// A command of the review view, from its menu or the command palette.
    case review(ReviewCommand)
    case copyPaneDirectory, revealPaneDirectory
    /// Find in the selected terminal's screen and scrollback (herdr-core connections).
    case findInTerminal
    /// Opens the pane of the next agent waiting on a person, wrapping around.
    case nextWaitingAgent
    /// Opens the pane of the next agent that finished and has not been seen, wrapping around.
    case nextFinishedAgent
    /// Manage the selected Space's crew, show its board, or bring it up in a terminal.
    case crew(CrewCommand)

    /// Whether the command changes the Spaces, tabs or splits a herdr-core layout holds, which
    /// a layout wooloo can't read refuses. Closing a pane and renaming an agent are not here.
    var changesLayout: Bool {
        switch self {
        case .newWorkspace, .newTab, .renameWorkspace, .closeWorkspace, .renameTab, .closeTab, .splitPane,
             .moveWorkspace: true
        // Bring Crew Up starts a crew, which files its tabs; Manage and Board only open sheets.
        case .crew(.bringUp): true
        default: false
        }
    }

    init?(action: String) {
        switch action {
        case "help": self = .help
        case "editor_help": self = .editorHelp
        case "settings": self = .settings
        case "reload_config": self = .reloadConfig
        case "switch_session": self = .switchSession
        case "setup_herdr": self = .setUpHerdr
        case "previous_context": self = .previousContext
        case "remote_access": self = .remoteAccess
        case "check_for_updates": self = .checkForUpdates
        case "new_workspace": self = .newWorkspace
        case "rename_workspace": self = .renameWorkspace
        case "close_workspace": self = .closeWorkspace
        case "move_workspace_up": self = .moveWorkspace(-1)
        case "move_workspace_down": self = .moveWorkspace(1)
        case "new_tab": self = .newTab
        case "new_untitled_file": self = .newUntitledFile
        case "rename_tab": self = .renameTab
        case "close_tab": self = .closeTab
        case "previous_tab": self = .cycleTab(-1)
        case "next_tab": self = .cycleTab(1)
        case "close_current_tab": self = .closeCurrentTab
        case "focus_pane_left": self = .focusPane("left")
        case "focus_pane_down": self = .focusPane("down")
        case "focus_pane_up": self = .focusPane("up")
        case "focus_pane_right": self = .focusPane("right")
        case "split_vertical": self = .splitPane("right")
        case "split_horizontal": self = .splitPane("down")
        case "zoom": self = .zoom
        case "close_pane": self = .closePane
        case "toggle_sidebar": self = .toggleSidebar
        case "toggle_files_sidebar": self = .toggleFilesSidebar
        case "refresh_files": self = .refreshFiles
        case "toggle_wrap_lines": self = .toggleWrapLines
        case "project_search": self = .projectSearch(replace: false)
        case "project_replace": self = .projectSearch(replace: true)
        case "quick_open": self = .quickOpen
        case "go_to_symbol": self = .goToSymbol
        case "go_to_workspace_symbol": self = .goToWorkspaceSymbol
        case "command_palette": self = .commandPalette
        case "copy_pane_cwd": self = .copyPaneDirectory
        case "reveal_pane_cwd": self = .revealPaneDirectory
        case "find_in_terminal": self = .findInTerminal
        case "next_waiting_agent": self = .nextWaitingAgent
        case "next_finished_agent": self = .nextFinishedAgent
        case "manage_crew": self = .crew(.manage)
        case "crew_board": self = .crew(.board)
        case "bring_crew_up": self = .crew(.bringUp)
        default:
            if let command = EditorCommand(rawValue: action) {
                self = .editor(command)
                return
            }
            if let command = ExplorerFileCommand(paletteAction: action) {
                self = .explorer(command)
                return
            }
            if let command = ReviewCommand(action: action) {
                self = .review(command)
                return
            }
            guard action.hasPrefix("switch_tab_"), let number = Int(action.dropFirst("switch_tab_".count)),
                  number >= 1 else { return nil }
            self = .switchTab(number)
        }
    }

    /// The tab `delta` places from `current` in `tabs`, wrapping around; nil when `current`
    /// is not one of them.
    static func tab(_ delta: Int, from current: String?, in tabs: [String]) -> String? {
        guard let index = tabs.firstIndex(where: { $0 == current }) else { return nil }
        let count = tabs.count
        return tabs[((index + delta) % count + count) % count]
    }
}

/// What tests may read of the private `HerdrKeyChord`, without opening the type up.
enum HerdrShortcutsTesting {
    /// How many ⌃ chords without ⌘ the editor takes in a terminal's place (`HerdrKeyChord.editorOwned`).
    static var editorOwnedChordCount: Int { HerdrKeyChord.editorOwned.count }
}

private struct HerdrKeyChord: Hashable {
    let key: String
    let modifiers: Int

    init?(_ raw: String) {
        let parts = raw.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !last.isEmpty else { return nil }
        var flags = 0
        for part in parts.dropLast() {
            switch part {
            case "ctrl", "control": flags |= 1
            case "alt", "option", "meta": flags |= 2
            case "shift": flags |= 4
            case "cmd", "command", "super": flags |= 8
            default: return nil
            }
        }
        let aliases = ["minus": "-", "comma": ",", "period": ".", "slash": "/",
                       "backslash": "\\", "semicolon": ";", "quote": "'", "space": " ",
                       "backtick": "`", "plus": "+", "return": "enter", "escape": "esc"]
        let normalized = aliases[last] ?? last
        guard normalized.count == 1 || ["enter", "esc", "tab", "backspace", "delete", "left", "right",
                                           "up", "down", "home", "end", "pageup", "pagedown"].contains(normalized)
              || normalized.range(of: Self.functionKeyName, options: .regularExpression) != nil else { return nil }
        if last.count == 1, let first = raw.split(separator: "+").last?.first,
           first.isASCII && first.isUppercase { flags |= 4 }
        key = normalized
        modifiers = flags
    }

    init(key: String, modifiers: Int) {
        self.key = key
        self.modifiers = modifiers
    }

    private static let namedKeys = ["-": "minus", ",": "comma", ".": "period", "/": "slash", "\\": "backslash",
                                    ";": "semicolon", "'": "quote", " ": "space", "`": "backtick", "+": "plus"]
    /// The keys with names of their own that Herdr binds; it refuses delete, home, end and paging.
    private static let herdrSpecials: Set<String> = ["enter", "esc", "tab", "backspace", "left", "right", "up", "down"]

    var hasCommandModifier: Bool { modifiers & ~4 != 0 }

    /// The ⌃ chords without ⌘ that a menu item takes only while the editor has the keyboard (`EditorCommand.editorDecides`
    /// with such a shortcut: Go Back and Go Forward in Editor, #453), from the commands themselves. A focused terminal keeps
    /// every other ⌃ chord to AppKit (⌃Tab of window tabs) and takes these itself, and these are no conflict for a direct
    /// binding, because the terminal and the editor never have the keyboard together.
    static let editorOwned: Set<HerdrKeyChord> = Set(EditorCommand.allCases.compactMap { command -> HerdrKeyChord? in
        guard command.editorDecides, let shortcut = command.shortcut,
              shortcut.modifiers.contains(.control), !shortcut.modifiers.contains(.command) else { return nil }
        let modifiers = 1 | (shortcut.modifiers.contains(.option) ? 2 : 0) | (shortcut.modifiers.contains(.shift) ? 4 : 0)
        return HerdrKeyChord(key: String(shortcut.key.character).lowercased(), modifiers: modifiers).canonical
    })

    /// Whether `event` is one of those chords.
    static func isEditorOwned(_ event: NSEvent) -> Bool {
        candidates(for: event).contains { editorOwned.contains($0.canonical) }
    }

    private static let functionKeyName = "^f([1-9]|1[0-9]|2[0-4])$"
    var isFunctionKey: Bool { key.range(of: Self.functionKeyName, options: .regularExpression) != nil }

    /// Whether the keys on their own are part of typing in a terminal.
    var takesOverTyping: Bool {
        !hasCommandModifier && (key.count == 1 || ["enter", "tab", "backspace"].contains(key))
    }

    /// The characters AppKit gives menu items for the keys that have names.
    private static let menuKeys = ["\r": "enter", "\u{3}": "enter", "\t": "tab", "\u{19}": "tab", "\u{1b}": "esc",
                                   "\u{8}": "backspace", "\u{7f}": "backspace", "\u{f728}": "delete",
                                   "\u{f700}": "up", "\u{f701}": "down", "\u{f702}": "left", "\u{f703}": "right",
                                   "\u{f729}": "home", "\u{f72b}": "end", "\u{f72c}": "pageup",
                                   "\u{f72d}": "pagedown"]
    private static let shiftedSymbols = ["1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&",
                                         "8": "*", "9": "(", "0": ")", "-": "_", "=": "+", "[": "{", "]": "}",
                                         "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?", "`": "~"]

    /// A menu item's key equivalent, where an upper-case letter implies Shift. Nil for one with
    /// the Globe key, which no binding can name; on a function key the same flag means nothing.
    init?(menuKey: String, mask: NSEvent.ModifierFlags) {
        guard let first = menuKey.first, menuKey.count == 1,
              !mask.contains(.function) || TerminalKeyInput.functionKey(menuKey) != nil else { return nil }
        modifiers = (mask.contains(.control) ? 1 : 0)
            | (mask.contains(.option) ? 2 : 0)
            | (mask.contains(.shift) || first.isUppercase ? 4 : 0)
            | (mask.contains(.command) ? 8 : 0)
        key = Self.menuKeys[menuKey] ?? TerminalKeyInput.functionKey(menuKey) ?? menuKey.lowercased()
    }

    /// One form for a shifted symbol however it is written: on a US keyboard, shift with "/"
    /// and "?" are the same press.
    var canonical: Self {
        var key = key
        var modifiers = modifiers
        if modifiers & 4 != 0, let shifted = Self.shiftedSymbols[key] { key = shifted }
        if key.count == 1, let symbol = key.first, symbol.isPunctuation || symbol.isSymbol { modifiers &= ~4 }
        return Self(key: key, modifiers: modifiers)
    }

    /// In Herdr's syntax; nil for a key Herdr or wooloo cannot bind, such as forward delete or
    /// Home.
    var binding: String? {
        if !Self.herdrSpecials.contains(key), !isFunctionKey {
            guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first?.value,
                  scalar >= 0x20, scalar != 0x7f, !(0xf700...0xf8ff).contains(scalar) else { return nil }
        }
        let names = [(8, "cmd"), (1, "ctrl"), (2, "alt"), (4, "shift")].filter { modifiers & $0.0 != 0 }.map { $0.1 }
        return (names + [Self.namedKeys[key] ?? key]).joined(separator: "+")
    }

    private static func modifiers(of flags: NSEvent.ModifierFlags) -> Int {
        (flags.contains(.control) ? 1 : 0)
            | (flags.contains(.option) ? 2 : 0)
            | (flags.contains(.shift) ? 4 : 0)
            | (flags.contains(.command) ? 8 : 0)
    }

    static func candidates(for event: NSEvent, layout: () -> Data? = TerminalKeyboardLayout.current) -> [Self] {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let modifiers = modifiers(of: flags)
        let specials: [UInt16: String] = [
            36: "enter", 76: "enter", 48: "tab", 53: "esc", 51: "backspace", 117: "delete",
            123: "left", 124: "right", 125: "down", 126: "up", 115: "home", 119: "end",
            116: "pageup", 121: "pagedown"
        ]
        if let special = specials[event.keyCode] {
            return [Self(key: special, modifiers: modifiers)]
        }
        if let function = TerminalKeyInput.functionKey(event.charactersIgnoringModifiers) {
            return [Self(key: function, modifiers: modifiers)]
        }
        // ⌃И on Russian is ⌃B, for a binding as for a program; on Arabic PC that key types two characters.
        guard var base = TerminalKeyInput.latinKey(for: event, layout: layout) ?? event.charactersIgnoringModifiers?.lowercased(),
              base.count == 1 else { return [] }
        if flags.contains(.control), let scalar = base.unicodeScalars.first?.value,
           scalar >= 1, scalar <= 26 {
            base = String(UnicodeScalar(scalar + 96)!)
        }
        var candidates = [Self(key: base, modifiers: modifiers)]
        // macOS keeps Shift in charactersIgnoringModifiers, so "?" is both: a "?" binding must match it.
        // Under Control the event's text does not name the key: it is a control code (^_ for ⌃⇧-), nothing, or the
        // symbol without Shift ("," for ⌃⇧, on a US keyboard), so the symbol is the one above (#581).
        let text = event.characters?.lowercased() ?? ""
        let shifted = flags.contains(.control) || text.isEmpty ? base : text
        if flags.contains(.shift), let symbol = shifted.first,
           shifted.count == 1, !symbol.isLetter,
           shifted != base || symbol.isPunctuation || symbol.isSymbol {
            candidates.append(Self(key: shifted, modifiers: modifiers & ~4))
        }
        return candidates
    }

    /// The other chords of a press, for when no binding has the ones above: they are tried one after the other.
    static func fallbacks(for event: NSEvent, prefixPending: Bool, layout: () -> Data? = TerminalKeyboardLayout.current) -> [Fallback] {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.control) else {
            // The key after the prefix, on a layout without Latin letters: М on Russian is V.
            guard prefixPending, let latin = TerminalKeyInput.latinKeyWithoutControl(for: event, layout: layout) else { return [] }
            return [Fallback(chord: Self(key: latin, modifiers: modifiers(of: flags)), isOldRecording: false)]
        }
        guard let chord = candidates(for: event, layout: layout).first, chord.key.count == 1 else { return [] }
        // Until #581 wooloo recorded ⌃И as such, and ⌃⇧, as the chord of ⌃, (`ctrl+comma`): a binding recorded that way
        // still answers to the keys it was recorded with.
        if let typed = event.charactersIgnoringModifiers?.lowercased(), typed.count == 1, typed != chord.key,
           typed.unicodeScalars.first.map({ $0.value >= 0x20 }) == true {
            return [Fallback(chord: Self(key: typed, modifiers: chord.modifiers), isOldRecording: true)]
        }
        guard flags.contains(.shift) else { return [] }
        var fallbacks: [Fallback] = []
        // `ctrl+shift+comma` names the press by its key without Shift. Only the layout has it: the event's text for ⌃⇧- on
        // Spanish is "/", and for ⌃⇧2 a control code.
        if let key = layout().map({ TerminalKeyboardLayout.translate(event.keyCode, modifiers: 0, in: $0, deadKeys: false).text.lowercased() }),
           key.count == 1, key != chord.key {
            fallbacks.append(Fallback(chord: Self(key: key, modifiers: chord.modifiers), isOldRecording: false))
        }
        // The old recorder wrote the event's text.
        if let text = event.characters?.lowercased(), text.count == 1, let symbol = text.first, !symbol.isLetter,
           !text.unicodeScalars.allSatisfy(CharacterSet.controlCharacters.contains), text != chord.key {
            fallbacks.append(Fallback(chord: Self(key: text, modifiers: chord.modifiers & ~4), isOldRecording: true))
        }
        return fallbacks
    }

    struct Fallback {
        let chord: HerdrKeyChord
        /// Whether only a recording explains it: the tab numbers were never recorded without their Shift.
        let isOldRecording: Bool
    }
}

/// The key equivalents of the app's menus. A binding on one takes it from the menu, because a
/// terminal runs its shortcuts before AppKit looks there.
struct HerdrMenuShortcuts {
    private var titles: [HerdrKeyChord: String] = [:]

    init() {}

    @MainActor
    init(menu: NSMenu?) {
        guard let menu else { return }
        add(menu)
        // No item declares ⌘F while there is nothing to find in, as under the Settings sheet (#573): it is the menu's all the same.
        if let find = WoolooCommandItem.named(EditorCommand.find.rawValue),
           let chord = find.shortcut.flatMap({ HerdrKeyChord(menuKey: String($0.key.character), mask: .command) }),
           titles[chord] == nil {
            titles[chord] = find.title
        }
    }

    /// Items without ⌘, ⌃ or ⌥ are skipped, except function keys: wooloo binds other such keys
    /// only after the prefix. AppKit can also drop the Globe flag from an item, as with
    /// Dictation, leaving a bare letter. The editor's own ⌃ items (`HerdrKeyChord.editorOwned`: Go Back and Go Forward in Editor) are skipped
    /// too: they apply only with the editor focused and the focused terminal takes their keys first, so a direct binding on
    /// the same keys does not collide with them. Other ⌃ items (⌃Tab) still do (#453).
    @MainActor
    private mutating func add(_ menu: NSMenu) {
        for item in menu.items {
            if let submenu = item.submenu {
                add(submenu)
            } else if !item.isHidden || item.allowsKeyEquivalentWhenHidden,
                      let chord = HerdrKeyChord(menuKey: item.keyEquivalent, mask: item.keyEquivalentModifierMask)?.canonical,
                      chord.hasCommandModifier || chord.isFunctionKey, !HerdrKeyChord.editorOwned.contains(chord),
                      titles[chord] == nil {
                titles[chord] = item.title
            }
        }
    }

    /// The title of the menu item that one of these key presses would run.
    fileprivate func title(for chords: [HerdrKeyChord]) -> String? {
        chords.lazy.compactMap { titles[$0.canonical] }.first
    }
}

struct HerdrShortcutMap {
    /// Whether `event` is a ⌃ chord that only the editor's own commands take (Go Back and Go Forward in Editor, #453): a focused
    /// terminal takes it itself. `HerdrKeyChord` is private to this file, so the terminal and the tests ask here.
    static func isEditorOwned(_ event: NSEvent) -> Bool { HerdrKeyChord.isEditorOwned(event) }

    enum Match {
        case pass
        case prefix
        case action(String)
        case consumed
    }

    static let defaultPrefix = "cmd+ctrl+b"
    static let previousContextKey = "PreviousContextShortcut"

    let prefixLabel: String
    let labels: [String: [String]]
    private let prefix: HerdrKeyChord
    private let direct: [HerdrKeyChord: String]
    private let prefixed: [HerdrKeyChord: String]

    init(document: HerdrConfigDocument, previousContextBindings: String? = nil) {
        let requestedPrefix = document.string(section: "keys", key: "prefix", default: Self.defaultPrefix)
        let resolvedPrefix = HerdrKeyChord(requestedPrefix)
        prefixLabel = resolvedPrefix == nil ? Self.defaultPrefix : requestedPrefix
        prefix = resolvedPrefix ?? HerdrKeyChord(Self.defaultPrefix)!
        var direct: [HerdrKeyChord: String] = [:]
        var prefixed: [HerdrKeyChord: String] = [:]
        var labels: [String: [String]] = [:]
        for definition in HerdrShortcutDefinition.supported + [.previousContext] {
            let bindings: [String]
            if definition.key == "previous_context" {
                bindings = previousContextBindings.map {
                    $0.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                } ?? definition.defaultBindings
            } else {
                bindings = document.bindings(definition.key, default: definition.defaultBindings)
            }
            labels[definition.key] = bindings
            for raw in bindings where !raw.isEmpty {
                let isPrefix = raw.lowercased().hasPrefix("prefix+")
                let body = isPrefix ? String(raw.dropFirst(7)) : raw
                let target = isPrefix ? "prefix" : "direct"
                if definition.key == "switch_tab", body.hasSuffix("1..9") {
                    let stem = String(body.dropLast(4))
                    for number in 1...9 {
                        guard let chord = HerdrKeyChord(stem + String(number)) else { continue }
                        if target == "prefix" { prefixed[chord] = "switch_tab_\(number)" }
                        else { direct[chord] = "switch_tab_\(number)" }
                    }
                } else if let chord = HerdrKeyChord(body) {
                    if target == "prefix" { prefixed[chord] = definition.key }
                    else { direct[chord] = definition.key }
                }
            }
        }
        self.labels = labels
        self.direct = direct
        self.prefixed = prefixed
    }

    static func load() -> Self {
        let content = (try? HerdrConfigFile.read(at: HerdrConfigFile.url)) ?? ""
        return Self(document: HerdrConfigDocument(text: content),
                    previousContextBindings: UserDefaults.standard.string(forKey: previousContextKey))
    }

    /// The first binding for an action in Mac notation, for example "⌃B V" for prefix+v.
    func displayLabel(for action: String) -> String? {
        guard let raw = labels[action]?.first(where: { !$0.isEmpty }) else { return nil }
        return Self.display(raw, prefix: prefixLabel)
    }

    /// A binding in Mac notation, with the prefix written out.
    static func display(_ binding: String, prefix: String) -> String {
        if binding.lowercased().hasPrefix("prefix+") {
            return displayChord(prefix) + " " + displayChord(String(binding.dropFirst(7)))
        }
        return displayChord(binding)
    }

    private struct Use: Hashable {
        let prefixed: Bool
        let chord: HerdrKeyChord
    }

    /// The key presses a binding answers to; nil when wooloo cannot read it.
    private static func uses(of raw: String, for action: String) -> [Use]? {
        let prefixed = raw.lowercased().hasPrefix("prefix+")
        let body = prefixed ? String(raw.dropFirst(7)) : raw
        if action == "switch_tab" {
            guard body.hasSuffix("1..9") else { return nil }
            let chords = (1...9).compactMap { HerdrKeyChord(String(body.dropLast(4)) + String($0)) }
            return chords.count == 9 ? chords.map { Use(prefixed: prefixed, chord: $0) } : nil
        }
        return HerdrKeyChord(body).map { [Use(prefixed: prefixed, chord: $0)] }
    }

    /// Why a binding would not do its action as written, by action key, and "prefix" for the
    /// prefix: unreadable, the same keys as the prefix, another action or a menu item, or in the
    /// way of typing. Also warns of a function key a binding takes from terminal programs.
    static func problems(prefix: String, bindings: [String: [String]],
                         menu: HerdrMenuShortcuts = HerdrMenuShortcuts()) -> [String: String] {
        var problems: [String: String] = [:]
        let readPrefix = HerdrKeyChord(prefix)
        if readPrefix == nil {
            problems["prefix"] = "wooloo can’t read “\(prefix)”, so it uses \(defaultPrefix)."
        } else if let readPrefix, readPrefix.takesOverTyping {
            problems["prefix"] = "“\(prefix)” would take over typing. Add ⌃, ⌥ or ⌘."
        } else if let readPrefix, let item = menu.title(for: [readPrefix]) {
            problems["prefix"] = "“\(prefix)” would take the keys of “\(item)” in wooloo’s menu."
        }
        let prefixChord = readPrefix ?? HerdrKeyChord(defaultPrefix)!
        let definitions = HerdrShortcutDefinition.supported + [.previousContext]
        var used: [String: Set<Use>] = [:]
        for definition in definitions {
            for raw in bindings[definition.key] ?? definition.defaultBindings where !raw.isEmpty {
                guard let pressed = uses(of: raw, for: definition.key) else {
                    problems[definition.key] = definition.key == "switch_tab"
                        ? "“\(raw)” needs the 1..9 form, such as prefix+1..9."
                        : "wooloo can’t read “\(raw)”."
                    continue
                }
                used[definition.key, default: []].formUnion(pressed)
                if pressed.contains(where: { $0.chord == prefixChord }) {
                    problems[definition.key] = "“\(raw)” is the prefix’s own keys, so it never runs."
                } else if let item = menu.title(for: pressed.filter { !$0.prefixed }.map(\.chord)) {
                    problems[definition.key] = "“\(raw)” would take the keys of “\(item)” in wooloo’s menu."
                } else if pressed.contains(where: { !$0.prefixed && $0.chord.takesOverTyping }) {
                    problems[definition.key] = "“\(raw)” would take over typing. Start it with prefix+."
                } else if pressed.contains(where: { $0.prefixed && $0.chord.key == "esc" && $0.chord.modifiers == 0 }) {
                    problems[definition.key] = "Esc cancels the prefix, so “\(raw)” never runs."
                } else if pressed.contains(where: { !$0.prefixed && $0.chord.isFunctionKey && $0.chord.modifiers & 8 == 0 }) {
                    // ⌘ keys never go to the terminal. This does not replace a worse problem.
                    problems[definition.key] = problems[definition.key]
                        ?? "“\(raw)” won’t reach terminal programs. Start it with prefix+ to leave it to them."
                }
            }
        }
        for definition in definitions {
            let mine = used[definition.key] ?? []
            let others = definitions.filter { $0.key != definition.key && !mine.isDisjoint(with: used[$0.key] ?? []) }
            if !others.isEmpty {
                problems[definition.key] = "Same keys as \(others.map(\.title).joined(separator: ", "))."
            }
        }
        return problems
    }

    private static func displayChord(_ raw: String) -> String {
        var parts = raw.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if raw.hasSuffix("++") { parts = parts.dropLast(2) + ["+"] }
        guard let key = parts.last, !key.isEmpty else { return raw }
        let modifiers = Set(parts.dropLast().map { $0.lowercased() })
        var symbols = ""
        if modifiers.contains("ctrl") || modifiers.contains("control") { symbols += "⌃" }
        if modifiers.contains("alt") || modifiers.contains("option") || modifiers.contains("meta") { symbols += "⌥" }
        if modifiers.contains("shift") || (key.count == 1 && key.first!.isUppercase) { symbols += "⇧" }
        if modifiers.contains("cmd") || modifiers.contains("command") || modifiers.contains("super") { symbols += "⌘" }
        let names = ["minus": "-", "plus": "+", "comma": ",", "period": ".", "slash": "/", "backslash": "\\",
                     "semicolon": ";", "quote": "'", "backtick": "`", "space": "Space", "enter": "↩",
                     "return": "↩", "esc": "⎋", "escape": "⎋", "tab": "⇥", "backspace": "⌫", "delete": "⌦",
                     "left": "←", "right": "→", "up": "↑", "down": "↓", "home": "↖", "end": "↘",
                     "pageup": "⇞", "pagedown": "⇟"]
        return symbols + (names[key.lowercased()] ?? key.uppercased())
    }

    func match(_ event: NSEvent, prefixPending: Bool, layout: () -> Data? = TerminalKeyboardLayout.current) -> Match {
        if let match = match(HerdrKeyChord.candidates(for: event, layout: layout), prefixPending: prefixPending) { return match }
        for fallback in HerdrKeyChord.fallbacks(for: event, prefixPending: prefixPending, layout: layout) {
            guard let match = match([fallback.chord], prefixPending: prefixPending) else { continue }
            if fallback.isOldRecording, case .action(let action) = match, action.hasPrefix("switch_tab") { continue }
            return match
        }
        return prefixPending ? .consumed : .pass
    }

    /// Nil when nothing is bound to these keys.
    private func match(_ candidates: [HerdrKeyChord], prefixPending: Bool) -> Match? {
        if prefixPending {
            // Like tmux: repeat a terminal prefix to send it. Command prefixes only cancel;
            // passing them through AppKit would match the prefix again in keyDown.
            if candidates.contains(prefix) { return prefix.modifiers & 8 == 0 ? .pass : .consumed }
            if candidates.contains(where: { $0.key == "esc" }) { return .consumed }
            for chord in candidates {
                if let action = prefixed[chord] { return .action(action) }
            }
            return nil
        }
        if candidates.contains(prefix) { return .prefix }
        for chord in candidates {
            if let action = direct[chord] { return .action(action) }
        }
        return nil
    }
}

/// Turns the keys pressed for one binding into Herdr's syntax: the prefix and then a key, a
/// function key or a shortcut with ⌃, ⌥ or ⌘ on its own, or a plain key, which goes after the
/// prefix.
struct HerdrShortcutRecording {
    enum Step: Equatable {
        case recorded(String)
        /// The prefix was pressed: the next key completes the binding.
        case prefixed
        case cancelled
        case refused(String)
    }

    /// The action's key, or "prefix" for the prefix itself.
    let action: String
    let prefix: String
    private let menu: HerdrMenuShortcuts
    private var awaitsPrefixedKey = false

    init(action: String, prefix: String, menu: HerdrMenuShortcuts = HerdrMenuShortcuts()) {
        self.action = action
        self.prefix = prefix
        self.menu = menu
    }

    private func refusal(_ chords: [HerdrKeyChord], _ keys: String) -> Step? {
        menu.title(for: chords).map {
            Step.refused("\(HerdrShortcutMap.display(keys, prefix: prefix)) is “\($0)” in wooloo’s menu.")
        }
    }

    mutating func take(_ event: NSEvent) -> Step {
        let candidates = HerdrKeyChord.candidates(for: event)
        if candidates.contains(HerdrKeyChord(key: "esc", modifiers: 0)) { return .cancelled }
        // Shifted punctuation is written as itself, as in "prefix+?"; tab numbers keep their digit.
        guard var chord = action == "switch_tab" ? candidates.first : candidates.last else {
            return .refused("That key can’t be bound.")
        }
        if chord.key.count == 1, let symbol = chord.key.first, symbol.isPunctuation || symbol.isSymbol {
            chord = HerdrKeyChord(key: chord.key, modifiers: chord.modifiers & ~4)
        }
        guard let keys = chord.binding else { return .refused("That key can’t be bound.") }
        if action == "prefix" {
            guard chord.hasCommandModifier || chord.isFunctionKey else {
                return .refused("The prefix needs ⌃, ⌥ or ⌘, or a function key.")
            }
            return refusal(candidates, keys) ?? .recorded(keys)
        }
        if !awaitsPrefixedKey, let prefixChord = HerdrKeyChord(prefix),
           (candidates + HerdrKeyChord.fallbacks(for: event, prefixPending: false).map(\.chord)).contains(prefixChord) {
            awaitsPrefixedKey = true
            return .prefixed
        }
        // After the prefix the menus never see the key, so only a binding on its own can clash.
        let prefixed = awaitsPrefixedKey || !(chord.hasCommandModifier || chord.isFunctionKey)
        if !prefixed, let refused = refusal(candidates, keys) { return refused }
        let binding = (prefixed ? "prefix+" : "") + keys
        guard action == "switch_tab" else { return .recorded(binding) }
        guard chord.key.count == 1, "123456789".contains(chord.key) else { return .refused("Press a digit from 1 to 9.") }
        // On its own, the shortcut takes all nine digits.
        if !prefixed {
            for number in 1...9 {
                let digit = HerdrKeyChord(key: String(number), modifiers: chord.modifiers)
                if let refused = refusal([digit], String(keys.dropLast()) + String(number)) { return refused }
            }
        }
        return .recorded(String(binding.dropLast()) + "1..9")
    }
}

/// Every window observes local TOML saves, including windows viewing SSH machines.
@MainActor
final class HerdrShortcutStore: ObservableObject {
    @Published private(set) var map = HerdrShortcutMap.load()
    private var configObserver: AnyCancellable?

    init() {
        configObserver = NotificationCenter.default.publisher(for: .woolooLocalConfigSaved)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            }
    }

    func reload() { map = HerdrShortcutMap.load() }
}
