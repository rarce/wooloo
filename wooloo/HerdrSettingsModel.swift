import AppKit

/// The sound a preview button plays: a configured file, or the system sound Herdr falls back to.
struct HerdrSoundPreview: Equatable {
    let url: URL?
    let systemName: String

    /// A file that cannot be read falls back to the system sound.
    func sound() -> NSSound? {
        url.flatMap { NSSound(contentsOf: $0, byReference: true) } ?? NSSound(named: systemName)
    }
}

/// Effects of the settings form beyond config.toml, replaceable in tests.
struct HerdrSettingsEffects {
    var play: (NSSound) -> Void = { $0.play() }
    /// Runs after each change saved on its own.
    var saved: () -> Void = {}
}

/// One immutable destination owns the file and the session receiving reloads.
struct HerdrSettingsDestination: Sendable {
    let machine: HerdrMachineProfile?
    let socketPath: String?
    let session: String
    let localURL: URL

    init(machine: HerdrMachineProfile? = nil, socketPath: String? = nil, session: String = "default",
         localURL: URL = HerdrConfigFile.url) {
        self.machine = machine
        self.socketPath = socketPath
        self.session = session
        self.localURL = localURL
    }
}

enum HerdrSettingsOutcome: Equatable {
    case saved, reloaded, partial, reloadFailed, uncertain
}

/// The file changed since it was read.
struct HerdrSettingsConflict: Sendable {
    /// The file as it is now.
    let theirs: String
    let remote: HerdrRemoteConfig?
    /// wooloo's own save made the change, such as one from a This Mac page.
    var isOwnSave = false

    var title: String {
        isOwnSave ? "config.toml changed since you started editing" : "config.toml changed outside wooloo"
    }

    var overwriteWarning: String {
        isOwnSave ? "The changes saved since you started editing" : "The changes made outside wooloo"
    }
}

/// Why guided changes cannot be applied to a newer file without asking.
enum HerdrReplayBlocker: Equatable {
    case editedText
    case changedKey(String)
    case uneditableKey(String)

    var explanation: String {
        switch self {
        case .editedText:
            "Edits made to the whole text can’t be reapplied. Copy what you need from your version, then revert."
        case .changedKey(let path):
            "\(path) was also changed in the file, so your changes weren’t reapplied."
        case .uneditableKey(let path):
            "\(path) is now written in a form wooloo can’t edit, so your changes weren’t reapplied."
        }
    }
}

/// A save that Herdr or the disk refused.
struct HerdrSettingsRejection: Equatable {
    /// The guided changes that stay unsaved.
    let edits: Set<String>
    let issue: HerdrConfigIssue

    /// The key to point at: one Herdr names, else the only one changed.
    var field: String? {
        guard issue.isRejection else { return nil }
        return issue.paths.first(where: edits.contains) ?? issue.paths.first ?? (edits.count == 1 ? edits.first : nil)
    }
}

/// Where reading the config file stands.
enum HerdrFileState: Equatable {
    case ready, reading
    /// The read failed, with the reason.
    case failed(String)
}

/// A path chosen in a panel, as config.toml should hold it.
enum HerdrChosenPath {
    /// A sound file: relative to config.toml's folder when it is inside, where Herdr resolves
    /// relative paths, else as it is.
    static func sound(_ path: String, configPath: String) -> String {
        let folder = ((configPath as NSString).deletingLastPathComponent as NSString).standardizingPath
        guard !folder.isEmpty, folder != "/" else { return path }
        let prefix = folder + "/"
        let chosen = (path as NSString).standardizingPath
        return chosen.hasPrefix(prefix) ? String(chosen.dropFirst(prefix.count)) : path
    }
}

/// What the Save footer of a Herdr host page says.
enum HerdrSettingsFooterState: Equatable {
    case loading, unavailable, unsaved, saved

    var title: String {
        switch self {
        case .loading: "Loading…"
        case .unavailable: "Configuration unavailable"
        case .unsaved: "Unsaved changes"
        case .saved: "All changes saved"
        }
    }

    var icon: String {
        switch self {
        case .loading: "arrow.triangle.2.circlepath"
        case .unavailable: "exclamationmark.circle"
        case .unsaved: "circle.fill"
        case .saved: "checkmark.circle"
        }
    }
}

/// What the pages that edit a Herdr's config.toml say of it: whose file it is and when a change applies. herdr-core reads
/// no config.toml and wooloo gives it none of these settings, so from its window they are this Mac's Herdr TUI's, with no
/// session here to reload. Without a Herdr TUI on this Mac the file is wooloo's own, which no Herdr reads (#585).
struct HerdrSettingsScope: Equatable {
    var isCoreSession = false
    /// The SSH machine whose file it is; nil for this Mac.
    var host: String?
    var session = "default"
    /// The file is `HerdrConfigFile.woolooURL`, not Herdr's.
    var isWoolooFile = false

    var group: String {
        if isWoolooFile { return "wooloo’s file · this Mac" }
        if isCoreSession { return "Herdr TUI · this Mac" }
        return host.map { "Herdr · " + $0 } ?? "Herdr session · this Mac"
    }

    /// Whether saving asks a session to read the file again.
    var reloads: Bool { !isCoreSession && !isWoolooFile }
    var saveTitle: String { reloads ? "Save & Reload" : "Save" }

    /// The line under the page's title. Advanced TOML is the whole file, which wooloo reads too.
    func header(wholeFile: Bool) -> String {
        if isWoolooFile {
            return "wooloo’s own file on this Mac · " + (wholeFile ? "wooloo applies its part on Save" : "no effect without Herdr TUI")
        }
        guard isCoreSession else { return "Herdr on \(host ?? "this Mac") · session \(session) · \(saveTitle) to apply" }
        return "Herdr TUI on this Mac · not used by herdr-core · "
            + (wholeFile ? "wooloo applies its part on Save, Herdr TUI on reload" : "applies when Herdr TUI reloads or starts")
    }

    /// What "About these settings" says, a paragraph each.
    func explanation(wholeFile: Bool) -> [String] {
        if isWoolooFile {
            return ["Herdr TUI isn’t installed on this Mac, so these settings are in a config.toml of wooloo’s own. No Herdr reads it.",
                    wholeFile ? "wooloo reads its appearance, shortcuts and notifications from it and applies those when you save. What only Herdr TUI uses is kept and changes nothing."
                        : "Changes here are kept in it and change nothing. A Herdr TUI installed later uses its own file."]
        }
        guard isCoreSession else {
            return ["Shared by sessions in this account using this file. Only \(session) receives a reload request.",
                    "The editing destination stays fixed until you close Settings."]
        }
        var lines = ["These settings are in config.toml, which Herdr TUI reads on this Mac. herdr-core, the server of this window’s connection, doesn’t read it.",
                     "Saving reloads nothing: a Herdr TUI session applies the changes when it reloads its configuration or starts."]
        if wholeFile {
            lines.append("wooloo reads its appearance, shortcuts and notifications from the same file and applies those when you save.")
        }
        return lines
    }

    /// What it says on wooloo's own pages, which edit `url` on this Mac whatever the window shows.
    static func localExplanation(at url: URL) -> String {
        HerdrConfigFile.isWoolooOwned(url)
            ? "Changes save as you make them, in a config.toml of wooloo’s own, since Herdr TUI isn’t installed on this Mac."
            : "Changes save as you make them, in this Mac’s Herdr configuration. Other Herdr clients apply them on reload."
    }
}

extension HerdrSettingsScope {
    init(_ destination: HerdrSettingsDestination, isCoreSession: Bool) {
        self.init(isCoreSession: isCoreSession, host: destination.machine?.label, session: destination.session,
                  isWoolooFile: destination.machine == nil && HerdrConfigFile.isWoolooOwned(destination.localURL))
    }
}

/// When closing asks to discard: for unsaved Herdr host edits, or a This Mac value that could not
/// be saved. Moving between pages loses nothing, so it never asks.
enum HerdrSettingsDiscard {
    static func asksOnClose(hostHasChanges: Bool, localHasChanges: Bool) -> Bool {
        hostHasChanges || localHasChanges
    }

    /// Whether the close question offers to save first: only edits of the Herdr host's file that
    /// can be written now. A refused This Mac value, or a file that changed meanwhile, can only
    /// be kept or discarded.
    static func offersSave(hostCanSave: Bool) -> Bool { hostCanSave }
}

/// What holds Done, Esc, swipe-to-dismiss and Quit. Reading the Herdr host's file never does: a
/// slow or unreachable SSH host must not trap someone who came to change the theme.
enum HerdrSettingsClosing {
    static func isHeld(saving: Bool, authorizing: Bool) -> Bool { saving || authorizing }
}

/// The groups of the shortcut table.
enum HerdrShortcutGroup: String, CaseIterable {
    case tabs = "Tabs"
    case panes = "Panes"
    case app = "App"

    private var keys: [String] {
        switch self {
        case .tabs: ["new_tab", "previous_tab", "next_tab", "switch_tab"]
        case .panes: ["focus_pane_left", "focus_pane_down", "focus_pane_up", "focus_pane_right",
                      "split_vertical", "split_horizontal", "zoom"]
        case .app: ["help", "settings", "new_workspace", "toggle_sidebar", "reload_config", "previous_context"]
        }
    }

    var definitions: [HerdrShortcutDefinition] {
        let all = HerdrShortcutDefinition.supported + [.previousContext]
        return keys.compactMap { key in all.first { $0.key == key } }
    }

    /// Whether a search finds an action: by its name or its keys, as typed or as symbols.
    static func matches(_ query: String, _ definition: HerdrShortcutDefinition, bindings: String,
                        prefix: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        let symbols = bindings.split(separator: ",")
            .map { HerdrShortcutMap.display($0.trimmingCharacters(in: .whitespaces), prefix: prefix) }
        return ([definition.title, bindings] + symbols).contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

/// A whole-number setting and the values Herdr accepts for it (`herdr config check`).
enum HerdrNumberSetting {
    case headlessColumns, headlessRows, toastDelay

    var section: String { self == .toastDelay ? "ui.toast" : "server" }

    var key: String {
        switch self {
        case .headlessColumns: "headless_cols"
        case .headlessRows: "headless_rows"
        case .toastDelay: "delay_seconds"
        }
    }

    var path: String { "\(section).\(key)" }

    var fallback: Int {
        switch self {
        case .headlessColumns: 120
        case .headlessRows: 40
        case .toastDelay: 1
        }
    }

    var range: ClosedRange<Int> { self == .toastDelay ? 0...3600 : 1...65535 }

    var requirement: String { "Enter a whole number from \(range.lowerBound) to \(range.upperBound)." }

    /// The typed number, if it is one Herdr accepts.
    func value(of text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespaces)).flatMap { range.contains($0) ? $0 : nil }
    }

    /// One step up or down, from a value outside the range to its nearest end.
    func stepped(_ value: Int, by step: Int) -> Int {
        guard range.contains(value) else { return min(max(value, range.lowerBound), range.upperBound) }
        return min(max(value + step, range.lowerBound), range.upperBound)
    }
}

/// Herdr's `terminal.new_cwd`: one of its words, or a folder.
enum HerdrNewPaneDirectory: String, CaseIterable {
    case follow, home, current, folder

    init(_ value: String) {
        self = Self(rawValue: value).flatMap { $0 == .folder ? nil : $0 } ?? .folder
    }

    /// What to write for a typed folder. One named like one of Herdr's words is written as a
    /// relative path, which Herdr reads as a folder; no folder at all means Follow.
    static func value(forFolder path: String) -> String {
        if path.isEmpty { return follow.rawValue }
        return Self(path) == .folder ? path : "./" + path
    }
}

extension Notification.Name {
    /// Only local file saves post this: SSH edits must never change local preferences.
    static let woolooLocalConfigSaved = Notification.Name("woolooLocalConfigSaved")
}

/// The config.toml being edited in settings: the guided fields' reads and writes, loading,
/// saving with Herdr's validation and reload, and sound previews. `HerdrSettingsView` renders it.
@MainActor
final class HerdrSettingsModel: ObservableObject {
    @Published var document = HerdrConfigDocument(text: "") {
        didSet {
            // Anything but a guided field writing is an edit of the whole text.
            guard !isApplyingEdit, document.text != oldValue.text else { return }
            editsText = document.text != original
            if !editsText { clearPending() }
        }
    }
    /// The file as last loaded or saved, to detect edits and changes made on disk meanwhile.
    @Published private(set) var original = ""
    @Published var message: String?
    @Published private(set) var isSaving = false
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var configPath: String
    @Published private(set) var remoteConfig: HerdrRemoteConfig?
    @Published private(set) var outcome: HerdrSettingsOutcome?
    @Published private(set) var rejections: [HerdrSettingsRejection] = []
    /// A change saved as it was made, which the running Herdr has not been asked to read.
    @Published private(set) var awaitsReload = false
    @Published private(set) var conflict: HerdrSettingsConflict?
    /// Bumped when the whole text is replaced, for an editor that keeps its own copy.
    @Published private(set) var revision = 0
    let destination: HerdrSettingsDestination
    /// Whether each change is saved as it is made, as on the "This Mac" pages.
    let appliesOnChange: Bool
    /// Guided changes not yet saved, the latest per key.
    private var edits: [HerdrConfigEdit] = []
    private var editsText = false
    private var isApplyingEdit = false
    private var commitsAgain = false
    /// The text field being typed in: its value is not saved until it is submitted or left.
    var editingPath: String? {
        didSet { submittedPath = nil }
    }
    /// The field Return was pressed on, while nothing more is typed in it.
    private var submittedPath: String?
    /// Counts refused changes, so that the same error can be scrolled to again.
    @Published private(set) var failures = 0
    private(set) var lastLoad: Task<Void, Never>?
    /// The last save started, for tests to wait on.
    private(set) var lastSave: Task<Void, Never>?
    private var previewSound: NSSound?
    var effects = HerdrSettingsEffects()

    /// Whether the Advanced TOML page edits this model's file. On a window for another machine it
    /// edits that machine's file, so a This Mac model must point at its own.
    let advancedEditsThisFile: Bool

    init(destination: HerdrSettingsDestination = HerdrSettingsDestination(), appliesOnChange: Bool = false,
         advancedEditsThisFile: Bool = true) {
        self.destination = destination
        self.appliesOnChange = appliesOnChange
        self.advancedEditsThisFile = advancedEditsThisFile
        configPath = destination.machine == nil ? destination.localURL.path : ""
    }

    var isBusy: Bool { isLoading || isSaving }
    /// Fields that save on their own stay editable while they do.
    var canEditConfig: Bool { hasLoaded && !isLoading && outcome != .uncertain && (appliesOnChange || !isSaving) }
    var canSave: Bool { canEditConfig && !isSaving && hasChanges && conflict == nil }
    var canRetryReload: Bool {
        !isBusy && !hasChanges && (awaitsReload || outcome == .partial || outcome == .reloadFailed)
    }
    var hasChanges: Bool { document.text != original }
    /// After a save: the file was written and Herdr took it, so closing loses nothing and hides
    /// no error. A save that was refused, conflicted, or could not be reloaded says so on the page.
    var savedAndApplied: Bool {
        hasLoaded && !isBusy && !hasChanges && conflict == nil && rejections.isEmpty
            && outcome != .uncertain && outcome != .partial && outcome != .reloadFailed
    }
    var messageIsSuccess: Bool { outcome == .saved || outcome == .reloaded }
    /// Whether the file the pages edit has been read, is being read, or could not be. Until it is
    /// read, a page shows that rather than defaults it could not change.
    var fileState: HerdrFileState {
        hasLoaded ? .ready : isLoading ? .reading : message.map(HerdrFileState.failed) ?? .reading
    }
    var footerState: HerdrSettingsFooterState {
        isLoading ? .loading : !hasLoaded ? .unavailable : hasChanges ? .unsaved : .saved
    }

    /// The refusal to show at the field for any of `paths`.
    func rejection(at paths: [String]) -> HerdrSettingsRejection? {
        rejections.first { $0.field.map(paths.contains) ?? false }
    }

    // MARK: Fields

    func string(_ section: String, _ key: String, default fallback: String) -> String {
        document.string(section: section, key: key, default: fallback)
    }

    /// Writes only a changed value, so viewing a field never edits the file.
    func setString(_ value: String, _ section: String, _ key: String, default fallback: String) {
        guard value != string(section, key, default: fallback) else { return }
        record(.string(value), section, key)
    }

    /// Empty removes the key, so Herdr falls back to its own default instead of an unknown value.
    func setOptionalString(_ value: String, _ section: String, _ key: String) {
        guard value != string(section, key, default: "") else { return }
        record(value.isEmpty ? .removed : .string(value), section, key)
    }

    func bool(_ section: String, _ key: String, default fallback: Bool) -> Bool {
        document.bool(section: section, key: key, default: fallback)
    }

    func setBool(_ value: Bool, _ section: String, _ key: String, default fallback: Bool) {
        guard value != bool(section, key, default: fallback) else { return }
        record(.bool(value), section, key)
    }

    func integer(_ section: String, _ key: String, default fallback: Int) -> Int {
        document.integer(section: section, key: key, default: fallback)
    }

    func setInteger(_ value: Int, _ section: String, _ key: String, default fallback: Int) {
        guard value != integer(section, key, default: fallback) else { return }
        record(.integer(value), section, key)
    }

    func agentSound(_ agent: String) -> String {
        string("ui.sound.agents", agent, default: "default")
    }

    /// "Default" removes the override so Herdr's own default applies.
    func setAgentSound(_ value: String, _ agent: String) {
        guard value != agentSound(agent) else { return }
        record(value == "default" ? .removed : .string(value), "ui.sound.agents", agent)
    }

    func shortcutBindings(_ definition: HerdrShortcutDefinition) -> String {
        document.bindings(definition.key, default: definition.defaultBindings).joined(separator: ", ")
    }

    /// Alternatives are separated by commas; one binding is written as a string, several as an array.
    func setShortcutBindings(_ value: String, _ definition: HerdrShortcutDefinition) {
        guard value != shortcutBindings(definition) else { return }
        let values = value.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        record(.bindings(values), "keys", definition.key)
    }

    /// Removes a key from the file, so that its default applies again.
    func reset(_ section: String, _ key: String) {
        guard document.rawValue(section: section, key: key) != nil else { return }
        record(.removed, section, key)
    }

    /// Why a binding would not do its action, counting this app's Back to Previous Context.
    func shortcutProblems(previousContext: String,
                          menu: HerdrMenuShortcuts = HerdrMenuShortcuts()) -> [String: String] {
        var bindings: [String: [String]] = [:]
        for definition in HerdrShortcutDefinition.supported {
            bindings[definition.key] = document.bindings(definition.key, default: definition.defaultBindings)
        }
        bindings[HerdrShortcutDefinition.previousContext.key] = previousContext
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return HerdrShortcutMap.problems(prefix: string("keys", "prefix", default: HerdrShortcutMap.defaultPrefix),
                                         bindings: bindings, menu: menu)
    }

    private func record(_ value: HerdrConfigEdit.Value, _ section: String, _ key: String) {
        let edit = HerdrConfigEdit(section: section, key: key, value: value)
        guard document.canEdit(section: section, key: key, removing: value == .removed) else {
            leaveToAdvanced(edit.path)
            return
        }
        isApplyingEdit = true
        edit.apply(to: &document)
        isApplyingEdit = false
        edits.removeAll { $0.path == edit.path }
        edits.append(edit)
        if submittedPath == edit.path { submittedPath = nil }
        rejections.removeAll { $0.edits.contains(edit.path) || $0.field == edit.path }
        // While a save runs, "back to the old value" is still a change to what is being written.
        if !hasChanges && !isSaving { clearPending() }
    }

    /// Says at the control that nothing was written, and where the change can be made.
    private func leaveToAdvanced(_ path: String) {
        let issue = HerdrConfigIssue(uneditable: path, line: document.line(of: path),
                                     editedIn: advancedEditsThisFile ? nil : configPath)
        rejections.removeAll { $0.field == path }
        rejections.append(HerdrSettingsRejection(edits: [], issue: issue))
        failures += 1
    }

    // MARK: Sound preview

    /// What the preview button next to `key` plays: the general sound file previews on its own,
    /// the done and request fields preview with their override applied.
    func soundPreview(key: String, kind: HerdrAlertKind) -> HerdrSoundPreview {
        var settings = HerdrNotificationSettings()
        settings.soundPath = document.string(section: "ui.sound", key: "path", default: "")
        settings.donePath = key == "path" ? nil : document.string(section: "ui.sound", key: "done_path", default: "")
        settings.requestPath = key == "path" ? nil : document.string(section: "ui.sound", key: "request_path", default: "")
        return HerdrSoundPreview(url: settings.soundURL(for: kind), systemName: kind == .done ? "Glass" : "Ping")
    }

    /// Stops the previous preview and plays the one for `key`.
    func playPreview(key: String, kind: HerdrAlertKind) {
        previewSound?.stop()
        previewSound = soundPreview(key: key, kind: kind).sound()
        if let previewSound { effects.play(previewSound) }
    }

    // MARK: File

    func load() {
        guard !isBusy else { return }
        outcome = nil
        if let machine = destination.machine {
            isLoading = true
            hasLoaded = false
            message = "Loading configuration from \(machine.label)…"
            lastLoad = Task {
                defer { if !Task.isCancelled { isLoading = false } }
                do {
                    let config = try await WorkspaceFiles.blocking(on: machine, priority: .userInitiated) {
                        try HerdrRemoteConfig.read(on: machine)
                    }
                    // Closed meanwhile: the read finishes on its own, and nothing waits for it.
                    guard !Task.isCancelled else { return }
                    remoteConfig = config
                    configPath = config.path
                    didLoad(config.text)
                } catch { if !Task.isCancelled { message = error.localizedDescription } }
            }
        } else {
            let url = destination.localURL
            Task {
                _ = try? await WorkspaceFiles.blocking(on: nil, priority: .utility) {
                    HerdrConfigFile.removeStaleCheckCopies(beside: url)
                }
            }
            do { didLoad(try HerdrConfigFile.read(at: destination.localURL)) }
            catch { hasLoaded = false; message = error.localizedDescription }
        }
    }

    /// Stops waiting for the file being read, as when Settings closes. What the read returns is
    /// dropped.
    func cancelLoad() {
        guard isLoading else { return }
        lastLoad?.cancel()
        isLoading = false
        message = nil
    }

    private func didLoad(_ text: String) {
        original = text
        replaceText(text)
        clearPending()
        hasLoaded = true
        message = nil
    }

    private func replaceText(_ text: String) {
        isApplyingEdit = true
        document = HerdrConfigDocument(text: text)
        isApplyingEdit = false
        revision += 1
    }

    private func clearPending() {
        edits = []
        editsText = false
        commitsAgain = false
        if !rejections.isEmpty { rejections = [] }
        if conflict != nil { conflict = nil }
    }

    /// Picks up a local file written since it was read, by wooloo's other pages or an editor,
    /// keeping guided changes that still apply.
    @discardableResult
    func refresh() -> Task<Void, Never> {
        guard destination.machine == nil, hasLoaded, !isBusy, conflict == nil else { return Task {} }
        let url = destination.localURL
        let known = original
        return Task {
            let read = await WorkspaceFiles.blocking(on: nil, priority: .userInitiated) {
                Result { try HerdrConfigFile.read(at: url) }
            }
            // A save or another read may have happened meanwhile.
            guard !isBusy, conflict == nil, original == known,
                  case .success(let text) = read, text != known else { return }
            if !hasChanges { didLoad(text) }
            else if replayBlocker(onto: text) == nil { replay(onto: text) }
        }
    }

    // MARK: Conflicts

    func replayBlocker(onto theirs: String) -> HerdrReplayBlocker? {
        if editsText { return .editedText }
        let before = HerdrConfigDocument(text: original)
        let now = HerdrConfigDocument(text: theirs)
        for edit in edits {
            guard now.canEdit(section: edit.section, key: edit.key, removing: edit.value == .removed) else {
                return .uneditableKey(edit.path)
            }
            let current = now.rawValue(section: edit.section, key: edit.key)
            var mine = now
            edit.apply(to: &mine)
            // The same value written by someone else is no conflict.
            if current != before.rawValue(section: edit.section, key: edit.key),
               mine.rawValue(section: edit.section, key: edit.key) != current {
                return .changedKey(edit.path)
            }
        }
        return nil
    }

    private func replay(onto theirs: String) {
        original = theirs
        replaceText(HerdrConfigEdit.applying(edits, to: theirs))
        if !hasChanges { clearPending() }
    }

    /// Applies the guided changes to the file as it is now and saves. Returns why it cannot, so
    /// the two versions can be compared instead.
    @discardableResult
    func reapply(reload: Bool = true, onSaved: @escaping () -> Void = {}) -> HerdrReplayBlocker? {
        guard let conflict, !isBusy else { return nil }
        if let blocker = replayBlocker(onto: conflict.theirs) { return blocker }
        take(conflict)
        replay(onto: conflict.theirs)
        if appliesOnChange { commit(retrying: true) }
        else { save(reload: reload, onSaved: onSaved) }
        return nil
    }

    /// Writes this version over the newer one.
    func overwrite(reload: Bool = true, onSaved: @escaping () -> Void = {}) {
        guard let conflict, !isBusy else { return }
        take(conflict)
        original = conflict.theirs
        editsText = hasChanges
        if !hasChanges { clearPending() }
        if appliesOnChange { commit(retrying: true) }
        else { save(reload: reload, onSaved: onSaved) }
    }

    /// The newer file becomes what the next save replaces.
    private func take(_ conflict: HerdrSettingsConflict) {
        remoteConfig = conflict.remote ?? remoteConfig
        self.conflict = nil
        rejections = []
    }

    /// Persistence and reload are separate: a saved file stays saved even if reload fails.
    @discardableResult
    func save(reload: Bool = true, onSaved: @escaping () -> Void = {}) -> Task<Void, Never> {
        guard canEditConfig, !isSaving else { return Task {} }
        let text = document.text
        let pending = edits
        isSaving = true
        outcome = nil
        conflict = nil
        rejections = []
        message = destination.machine.map { "Validating with Herdr on \($0.label)…" } ?? "Validating with Herdr…"
        let task = Task {
            defer { isSaving = false }
            switch await write(text) {
            case .success(let remote):
                didSave(text, remote: remote, saved: pending)
                outcome = .saved
                message = "Saved config.toml."
                onSaved()
                if reload { await performReload() }
            case .failure(let error):
                didFail(error, text: text, sent: pending)
            }
        }
        lastSave = task
        return task
    }

    // MARK: Saving as changes are made

    /// Saves what is pending on pages that apply changes as they are made. `retrying` sends a
    /// refused value again, as when Return is pressed on it.
    func commit(retrying: Bool = false) {
        guard appliesOnChange, hasLoaded, !isLoading, outcome != .uncertain, conflict == nil else { return }
        if isSaving {
            commitsAgain = true
            return
        }
        let refused = rejections.reduce(into: Set<String>()) { $0.formUnion($1.edits) }
        let held = editingPath == submittedPath ? nil : editingPath
        let ready = edits.filter { $0.path != held }
        let fresh = ready.filter { !refused.contains($0.path) }
        guard hasChanges, editsText || (retrying && !ready.isEmpty) || !fresh.isEmpty else { return }
        isSaving = true
        outcome = nil
        message = nil
        lastSave = Task {
            await saveChanges(ready, refused: refused)
            isSaving = false
            if commitsAgain {
                commitsAgain = false
                commit()
            }
        }
    }

    /// Return in a text field: saves it, and sends a refused value again.
    func submit(_ path: String) {
        submittedPath = path
        commit(retrying: true)
    }

    /// Saves what is pending and waits for it.
    func flush() async {
        commit()
        while isSaving, let task = lastSave { await task.value }
    }

    private func saveChanges(_ pending: [HerdrConfigEdit], refused: Set<String>) async {
        var batch = pending
        let fresh = batch.filter { !refused.contains($0.path) }
        var text = editsText ? document.text : HerdrConfigEdit.applying(batch, to: original)
        var result = await write(text)
        // A value refused earlier may be what fails: save the new changes without it.
        if case .failure(let error) = result, !(error is ChangedOnDisk), !editsText,
           !fresh.isEmpty, fresh.count < batch.count {
            batch = fresh
            text = HerdrConfigEdit.applying(batch, to: original)
            result = await write(text)
        }
        switch result {
        case .success(let remote):
            didSave(text, remote: remote, saved: batch)
            outcome = .saved
            awaitsReload = destination.socketPath?.isEmpty == false
            effects.saved()
        case .failure(let error):
            didFail(error, text: text, sent: batch)
        }
    }

    // MARK: Writing

    /// Writes `text` over the file as last read.
    private func write(_ text: String) async -> Result<HerdrRemoteConfig?, Error> {
        let old = original
        let destination = destination
        let remote = remoteConfig
        return await WorkspaceFiles.blocking(on: destination.machine, priority: .userInitiated) {
            Result<HerdrRemoteConfig?, Error> {
                if let machine = destination.machine {
                    guard let remote else { throw HerdrConfigError.validation("Load the remote file before saving.") }
                    do {
                        try remote.save(text, on: machine)
                        return remote.replacingText(text)
                    } catch {
                        // A connection can drop after replacement but before its acknowledgement.
                        // Re-read before treating it as a failed write or permitting another save.
                        let current: HerdrRemoteConfig
                        do { current = try HerdrRemoteConfig.read(on: machine) }
                        catch { throw RemoteSaveUncertain() }
                        if current.path == remote.path, current.resolvedPath == remote.resolvedPath,
                           current.user == remote.user, current.host == remote.host {
                            if current.exists, current.text == text { return current }
                            if current.exists != remote.exists || current.text != remote.text {
                                throw ChangedOnDisk(conflict: HerdrSettingsConflict(theirs: current.text, remote: current))
                            }
                        }
                        throw error
                    }
                }
                do {
                    try HerdrConfigFile.save(text, original: old, at: destination.localURL)
                } catch HerdrConfigError.changedOnDisk {
                    let theirs = try HerdrConfigFile.read(at: destination.localURL)
                    let isOwnSave = HerdrConfigFile.isOwnWrite(theirs, at: destination.localURL)
                    throw ChangedOnDisk(conflict: HerdrSettingsConflict(theirs: theirs, remote: nil,
                                                                        isOwnSave: isOwnSave))
                }
                return nil
            }
        }
    }

    private func didSave(_ text: String, remote: HerdrRemoteConfig?, saved: [HerdrConfigEdit]) {
        // Fields may have changed while it was written: only what was written is done with.
        let remaining = edits.filter { !saved.contains($0) }
        let paths = Set(saved.map(\.path))
        original = text
        remoteConfig = remote
        edits = remaining
        editsText = false
        isApplyingEdit = true
        document = HerdrConfigDocument(text: HerdrConfigEdit.applying(remaining, to: text))
        isApplyingEdit = false
        rejections.removeAll { $0.edits.isSubset(of: paths) }
        if destination.machine == nil {
            NotificationCenter.default.post(name: .woolooLocalConfigSaved, object: nil)
        }
    }

    private func didFail(_ error: Error, text: String, sent: [HerdrConfigEdit]) {
        if error is RemoteSaveUncertain {
            outcome = .uncertain
            message = "The SSH connection failed and the save outcome is unknown. Reload the file before saving again; copy your edits first if needed."
            return
        }
        if let changed = error as? ChangedOnDisk {
            conflict = changed.conflict
            message = HerdrConfigError.changedOnDisk.localizedDescription
            return
        }
        // A value changed while it was being written gets its own try.
        let current = sent.filter(edits.contains)
        if !sent.isEmpty && current.isEmpty { return }
        let paths = Set(current.map(\.path))
        message = error.localizedDescription
        // Only a local `config check` reports as `.validation`; Herdr's own words mark a remote one.
        var rejected = false
        if destination.machine == nil, let failure = error as? HerdrConfigError, case .validation = failure {
            rejected = true
        }
        let issue = HerdrConfigIssue(output: error.localizedDescription, text: text, isRejection: rejected)
        rejections.removeAll { $0.edits.isEmpty || !$0.edits.isDisjoint(with: paths) }
        rejections.append(HerdrSettingsRejection(edits: paths, issue: issue))
        failures += 1
    }

    @discardableResult
    func retryReload() -> Task<Void, Never> {
        guard canRetryReload else { return Task {} }
        isSaving = true
        message = "Reloading Herdr…"
        let task = Task {
            await performReload()
            isSaving = false
            // A change made while Herdr reloaded still waits to be saved.
            if commitsAgain {
                commitsAgain = false
                commit()
            }
        }
        lastSave = task
        return task
    }

    /// Herdr read the file after all, as when another page's save reloaded it.
    func noteReloaded() {
        awaitsReload = false
    }

    private func performReload() async {
        awaitsReload = false
        guard let path = destination.socketPath, !path.isEmpty else {
            outcome = .reloadFailed
            message = "Saved config.toml, but Herdr was not reloaded: no session was captured to reload."
            return
        }
        let result = await WorkspaceFiles.blocking(on: destination.machine, priority: .userInitiated) {
            Result { try HerdrConfigFile.reloadResult(socketPath: path) }
        }
        let label = destination.machine.map { "\($0.label) / \(destination.session)" } ?? destination.session
        switch result {
        case .success(let result):
            let details = result.diagnostics.joined(separator: "\n")
            switch result.status {
            case .applied:
                outcome = .reloaded
                // That SSH cannot verify which file the session uses is said under "About these settings".
                message = destination.machine == nil ? "Saved and reloaded the selected Herdr session."
                    : "Saved config.toml and reloaded \(label)."
            case .partial:
                outcome = .partial
                message = "Saved config.toml. \(label) reloaded only part of its configuration; some settings need a restart. \(details)"
            case .failed:
                outcome = .reloadFailed
                message = "Saved config.toml, but \(label) could not apply its configuration. \(details)"
            }
        case .failure(let error):
            outcome = .reloadFailed
            message = "Saved config.toml, but \(label) could not reload: \(error.localizedDescription)"
        }
    }
}

private struct RemoteSaveUncertain: Error {}
private struct ChangedOnDisk: Error { let conflict: HerdrSettingsConflict }
