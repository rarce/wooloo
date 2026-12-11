import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import SwiftUI

struct HerdrSettingsView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    private var sessionName: String { hostModel.destination.session }
    private var machine: HerdrMachineProfile? { hostModel.destination.machine }
    private var remoteHost: String? { machine?.label }
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var category: Category = .terminal
    @StateObject private var localModel: HerdrSettingsModel
    @StateObject private var hostModel: HerdrSettingsModel
    private var model: HerdrSettingsModel { category.isLocal ? localModel : hostModel }
    private var hasUnsavedChanges: Bool { localModel.hasChanges || hostModel.hasChanges }
    private var isBusy: Bool { localModel.isBusy || hostModel.isBusy }
    @State private var confirmsDiscard = false
    @State private var discarding = Discard.close
    @State private var confirmsOverwrite = false
    @State private var comparison: HerdrConfigComparison?
    /// The This Mac text field being edited: leaving it saves it.
    @FocusState private var editedField: String?
    @ObservedObject private var remoteAccess = RemoteAccessModel.shared
    @State private var tunnelToken = ""
    @State private var authorizingMobile = false
    @AppStorage(HerdrNotifier.dockBadgeKey) private var showsDockBadge = true
    @AppStorage(HerdrNotifier.bounceDockKey) private var bouncesDock = true
    @AppStorage(WoolooTypography.baseKey) private var interfaceTextSize = WoolooTypography.defaultBase
    @AppStorage(WoolooTypography.codeKey) private var codeTextSize = WoolooTypography.defaultCode
    @AppStorage(HerdrShortcutMap.previousContextKey) private var previousContextShortcut = "prefix+backspace"
    @AppStorage("DimInactiveWindows") private var dimsInactiveWindows = true
    @AppStorage(HerdrCoreSupport.settingKey) private var coreConnections = false
    @AppStorage(HerdrCoreSupport.layoutStoreKey) private var coreLayoutStore = CoreLayoutStore.shared.rawValue
    @State private var showsAdvancedCoreSettings = false
    @AppStorage(MarkdownPreviewStyle.storageKey) private var markdownPreviewStyle = MarkdownPreviewStyle.theme

    enum Category: String, CaseIterable, Identifiable {
        case terminal = "Terminal"
        case shortcuts = "Shortcuts"
        case worktrees = "Worktrees"
        case notifications = "Notifications"
        case appearance = "Appearance"
        case server = "Server"
        case remoteAccess = "Remote Access"
        case advanced = "Advanced TOML"

        var id: Self { self }
        var isLocal: Bool { [.shortcuts, .notifications, .appearance].contains(self) }
        /// Pages that edit the Herdr host's file and save when asked.
        var savesExplicitly: Bool { !isLocal && self != .remoteAccess }

        static let themeKeys = ["theme.name", "theme.auto_switch", "theme.light_name", "theme.dark_name"]
        static let agentSoundKeys = HerdrNotificationSettings.knownAgents.map { "ui.sound.agents.\($0)" }

        /// Whether the page has a field for a `section.key`, so a refusal can show there.
        func shows(_ key: String) -> Bool {
            switch self {
            case .terminal: ["terminal.default_shell", "terminal.shell_mode", "terminal.new_cwd"].contains(key)
            case .shortcuts: key == "keys.prefix" || HerdrShortcutDefinition.supported.contains { "keys.\($0.key)" == key }
            case .worktrees: key == "worktrees.directory"
            case .notifications:
                ["ui.sound.enabled", "ui.sound.path", "ui.sound.done_path", "ui.sound.request_path", "ui.toast.delivery",
                 "ui.toast.delay_seconds", "ui.toast.herdr.position"].contains(key) || Self.agentSoundKeys.contains(key)
            case .appearance: Self.themeKeys.contains(key)
            case .server: ["server.headless_cols", "server.headless_rows"].contains(key)
            case .remoteAccess, .advanced: false
            }
        }
        var subtitle: String {
            switch self {
            case .terminal: "Shell and working directory for new panes"
            case .shortcuts: "Keyboard bindings for your terminal workflow"
            case .worktrees: "Choose where new Git checkouts live"
            case .notifications: "Sounds, alerts, and Dock activity"
            case .appearance: "Text sizes, previews, and color themes"
            case .server: "Terminal dimensions when no client is attached"
            case .remoteAccess: "Connect your phone and authorize its SSH public key"
            case .advanced: "Edit the complete Herdr configuration"
            }
        }

        var icon: String {
            switch self {
            case .terminal: "terminal"
            case .shortcuts: "keyboard"
            case .worktrees: "point.topleft.down.curvedto.point.bottomright.up"
            case .notifications: "bell.badge"
            case .appearance: "paintpalette"
            case .server: "server.rack"
            case .remoteAccess: "antenna.radiowaves.left.and.right"
            case .advanced: "chevron.left.forwardslash.chevron.right"
            }
        }
    }

    /// What the discard confirmation was asked for.
    private enum Discard: Equatable {
        case page(Category), close, revert
    }

    init(socketPath: String, sessionName: String, machine: HerdrMachineProfile? = nil, showShortcuts: Bool = false,
         showRemoteAccess: Bool = false, initialCategory: Category? = nil, onSaved: @escaping () -> Void = {}) {
        // Two models even for one file: This Mac pages save as they change, host pages when asked.
        _localModel = StateObject(wrappedValue: HerdrSettingsModel(
            destination: HerdrSettingsDestination(session: sessionName), appliesOnChange: true))
        _hostModel = StateObject(wrappedValue: HerdrSettingsModel(
            destination: HerdrSettingsDestination(machine: machine, socketPath: socketPath, session: sessionName)))
        self.onSaved = onSaved
        _category = State(initialValue: initialCategory ?? (showShortcuts ? .shortcuts : showRemoteAccess ? .remoteAccess : .terminal))
    }

    private var columns: some View {
        HStack(spacing: 0) {
            sidebar
                .disabled(authorizingMobile || hostModel.isBusy)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                if category != .remoteAccess {
                    scopeSummary
                    problems
                }
                Group {
                    if category == .advanced {
                        advancedEditor
                    } else {
                        categoryPage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // This Mac pages save as they change; Remote Access has nothing to save.
                if category.savesExplicitly {
                    Divider()
                    footer
                }
            }
            .background(theme.contentBackground)
        }
    }

    private var window: some View {
        columns
        .frame(width: 880, height: 620)
        .font(.system(size: typography.body))
        .foregroundStyle(theme.text)
        .tint(theme.accent)
        .preferredColorScheme(theme.colorScheme)
        // Like Done, which is disabled while the configuration is written.
        .allowsQuitWhileShown(!isBusy && !hasUnsavedChanges && !authorizingMobile)
        .interactiveDismissDisabled(isBusy || hasUnsavedChanges || authorizingMobile)
        .onAppear {
            localModel.effects.saved = onSaved
            localModel.load()
            loadHostIfNeeded()
        }
        .onChange(of: category) { _, _ in
            localModel.commit()
            model.refresh()
            loadHostIfNeeded()
        }
        .onChange(of: editedField) { _, _ in localModel.commit() }
        // Both may edit one file: what one wrote, the other reads before its next save.
        .onReceive(NotificationCenter.default.publisher(for: .woolooLocalConfigSaved)) { _ in
            localModel.refresh()
            hostModel.refresh()
        }
    }

    var body: some View {
        window
        .alert("Discard unsaved configuration changes?", isPresented: $confirmsDiscard) {
            Button("Keep editing", role: .cancel) {}
            Button("Discard changes", role: .destructive) { performDiscard() }
        } message: {
            Text("Your edits to \(discarding == .close && !hostModel.hasChanges ? localModel.configPath : hostModel.configPath) have not been saved.")
        }
        .confirmationDialog("Overwrite config.toml?", isPresented: $confirmsOverwrite) {
            Button("Overwrite", role: .destructive) {
                model.overwrite(reload: category.savesExplicitly, onSaved: onSaved)
            }
        } message: {
            Text("The changes made outside wooloo to \(model.configPath) will be lost.")
        }
        .sheet(item: $comparison) { comparison in
            HerdrConfigComparisonView(comparison: comparison)
                .environment(\.woolooTheme, theme)
                .environment(\.woolooTypography, typography)
        }
    }

    private var categoryPage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    categoryFields
                        .disabled(category.savesExplicitly && (model.isSaving || !model.canEditConfig))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .onAppear { scrollToRejection(proxy) }
            .onChange(of: model.rejections) { _, _ in scrollToRejection(proxy) }
        }
        .id(category)
    }

    private func scrollToRejection(_ proxy: ScrollViewProxy) {
        guard let key = model.rejections.compactMap(\.field).first(where: category.shows) else { return }
        // Theme cards and per-agent sounds share one field each, known by its first key.
        let anchor = Category.themeKeys.contains(key) ? Category.themeKeys[0]
            : Category.agentSoundKeys.contains(key) ? Category.agentSoundKeys[0] : key
        withAnimation { proxy.scrollTo(anchor, anchor: .center) }
    }

    /// A write conflict, refusals with no field here, and a This Mac file that cannot be read.
    @ViewBuilder
    private var problems: some View {
        let rejections = model.pageRejections(where: category.shows)
        let unreadable = category.isLocal && !model.hasLoaded ? model.message : nil
        if model.conflict != nil || !rejections.isEmpty || unreadable != nil {
            VStack(alignment: .leading, spacing: 10) {
                if model.conflict != nil { conflictNote }
                ForEach(Array(rejections.enumerated()), id: \.offset) { _, rejection in
                    rejectionNote(rejection)
                }
                if let unreadable {
                    errorTitle(unreadable)
                    Button("Reload file") { localModel.load() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(theme.error.opacity(0.08))
        }
    }

    private func errorTitle(_ title: String) -> some View {
        Label(title, systemImage: "xmark.octagon.fill")
            .font(.system(size: typography.body, weight: .semibold))
            .foregroundStyle(theme.error)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var conflictNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            errorTitle("config.toml changed outside wooloo")
            Text("Nothing was written, and your changes are still here.")
                .font(.system(size: typography.secondary))
            HStack(spacing: 8) {
                Button("Reapply My Changes") {
                    if let blocker = model.reapply(reload: category.savesExplicitly, onSaved: onSaved) {
                        compare(blocker.explanation)
                    }
                }
                Button("Compare…") { compare(nil) }
                Button("Copy My Version") { copy(model.document.text) }
                Button("Overwrite…") { confirmsOverwrite = true }
            }
            .disabled(model.isBusy)
        }
    }

    private func compare(_ note: String?) {
        guard let conflict = model.conflict else { return }
        comparison = HerdrConfigComparison(theirs: conflict.theirs, mine: model.document.text, note: note)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func rejectionNote(_ rejection: HerdrSettingsRejection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            errorTitle(rejection.issue.isUneditable ? "Not changed"
                       : rejection.issue.isRejection ? "Herdr rejected this change" : "Couldn’t save config.toml")
            if category == .advanced, let line = rejection.issue.line {
                Text("Line \(line)").font(.system(size: typography.secondary, weight: .semibold))
            }
            Text(rejection.issue.summary)
                .font(.system(size: typography.secondary))
                .lineLimit(4)
                .textSelection(.enabled)
            if !rejection.issue.isUneditable {
                DisclosureGroup("Details") {
                    ScrollView {
                        Text(rejection.issue.details)
                            .font(typography.swiftUICodeFont)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 100)
                }
                .font(.system(size: typography.secondary))
                Button("Copy Edits") { copy(model.document.text) }
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: typography.title))
                    .foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Settings")
                        .font(.system(size: typography.heading, weight: .semibold))
                    Text("wooloo & Herdr")
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(theme.subtext)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)

            VStack(alignment: .leading, spacing: 5) {
                sidebarGroup("wooloo · This Mac", items: [.appearance, .shortcuts, .notifications])
                sidebarGroup("Herdr · " + (remoteHost ?? "This Mac"), items: [.terminal, .worktrees, .server, .advanced])
                sidebarGroup("Connection", items: [.remoteAccess])
            }
            Spacer(minLength: 0)
            Text("The editing destination stays fixed until you close Settings.")
                .font(.system(size: typography.caption))
                .foregroundStyle(theme.subtext)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
        }
        .padding(12)
        .frame(width: 196)
        .background(theme.sidebarBackground)
    }

    private func loadHostIfNeeded() {
        if category.savesExplicitly && !hostModel.hasLoaded && !hostModel.isBusy {
            hostModel.load()
        }
    }

    private func selectCategory(_ item: Category) {
        endEditing()
        if HerdrSettingsDiscard.asks(entersLocalPage: item.isLocal, hostHasChanges: hostModel.hasChanges) {
            discarding = .page(item)
            confirmsDiscard = true
        } else { category = item }
    }

    /// Ends text editing, so a field hands over its value before it is saved or left.
    private func endEditing() {
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func close() {
        endEditing()
        Task {
            await localModel.flush()
            if HerdrSettingsDiscard.asksOnClose(hostHasChanges: hostModel.hasChanges,
                                                localHasChanges: localModel.hasChanges) {
                discarding = .close
                confirmsDiscard = true
            } else { dismiss() }
        }
    }

    private func performDiscard() {
        switch discarding {
        case .page(let item):
            hostModel.load()
            category = item
        case .close:
            dismiss()
        case .revert:
            hostModel.load()
        }
    }

    private func sidebarGroup(_ title: String, items: [Category]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: typography.caption, weight: .semibold))
                .foregroundStyle(theme.subtext)
                .lineLimit(2)
                .padding(.top, 8)
                .padding(.horizontal, 8)
            ForEach(items) { item in
                Button { selectCategory(item) } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.system(size: typography.body, weight: category == item ? .semibold : .regular))
                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                        .padding(.horizontal, 10)
                        .background(category == item ? theme.accent.opacity(0.14) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("preferences-" + item.rawValue)
                .accessibilityAddTraits(category == item ? [.isSelected] : [])
            }
        }
    }

    private var scopeSummary: some View {
        VStack(alignment: .leading, spacing: 3) {
            if category.isLocal {
                Text("wooloo · This Mac · All windows and connections")
                    .fontWeight(.semibold)
                Text("Changes save as you make them, in this Mac’s Herdr configuration. Other Herdr clients apply them on reload.")
            } else {
                Text("Herdr · \(remoteHost ?? "This Mac") · Session: \(sessionName)")
                    .fontWeight(.semibold)
                if let machine {
                    Text(model.remoteConfig.map { "\($0.user)@\($0.host) · SSH: \(machine.target)" } ?? "SSH: \(machine.target)")
                }
                Text("Shared by sessions in this account using this file. Only \(sessionName) receives a reload request.")
                if machine != nil {
                    Text("SSH discovers the file path; Herdr’s API cannot verify that this session uses it.")
                        .foregroundStyle(theme.warning)
                }
            }
            Text(model.configPath.isEmpty ? "Loading configuration path…" : model.configPath)
                .font(.system(size: typography.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
        }
        .font(.system(size: typography.caption))
        .foregroundStyle(theme.subtext)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(theme.sidebarBackground.opacity(0.5))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(category.rawValue)
                    .font(.system(size: typography.title, weight: .semibold))
                Text(category.subtitle)
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(theme.subtext)
            }
            Spacer(minLength: 0)
            Button("Done") { close() }
                .keyboardShortcut(.cancelAction)
                .disabled(hostModel.isBusy || authorizingMobile)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Refusals and conflicts show at the top or at their field.
            if let message = model.message, model.rejections.isEmpty, model.conflict == nil {
                Label(message, systemImage: model.isBusy ? "arrow.triangle.2.circlepath"
                      : model.messageIsSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(model.isBusy ? theme.subtext
                                     : model.messageIsSuccess ? theme.success : theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if model.outcome == .uncertain && model.hasChanges && !model.isBusy {
                Button("Copy Edits") { copy(model.document.text) }
            }
            HStack(spacing: 10) {
                Label(model.footerState.title, systemImage: model.footerState.icon)
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(model.footerState == .unsaved ? theme.warning : theme.subtext)
                Spacer(minLength: 0)
                if model.hasChanges {
                    Button("Revert…") {
                        discarding = .revert
                        confirmsDiscard = true
                    }
                    .disabled(model.isBusy)
                } else {
                    Button("Reload file") { model.load() }
                        .disabled(model.isBusy)
                }
                if model.canRetryReload {
                    Button("Retry session reload") { model.retryReload() }
                }
                Button("Save & reload") {
                    model.save(onSaved: onSaved)
                }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSave)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(theme.sidebarBackground)
    }

    @ViewBuilder
    private var categoryFields: some View {
        switch category {
        case .terminal:
            description("Defaults for new panes. Existing shells keep running with their current settings.")
            settingsGroup("New panes") {
                field("Default shell", hint: "Executable name or path; blank uses $SHELL",
                      keys: ["terminal.default_shell"]) {
                    TextField("Use $SHELL", text: string("terminal", "default_shell", default: ""))
                        .textFieldStyle(.roundedBorder)
                }
                field("Shell startup", hint: "Auto starts login shells on macOS", keys: ["terminal.shell_mode"]) {
                    Picker("", selection: string("terminal", "shell_mode", default: "auto")) {
                        Text("Auto").tag("auto")
                        Text("Login").tag("login")
                        Text("Non-login").tag("non_login")
                    }
                    .labelsHidden()
                    .frame(width: 220, alignment: .leading)
                }
                field("New pane directory", hint: "Follow, home, current, or an explicit path", keys: ["terminal.new_cwd"]) {
                    TextField("follow", text: string("terminal", "new_cwd", default: "follow"))
                        .textFieldStyle(.roundedBorder)
                }
            }
        case .shortcuts:
            description("Press the prefix, release it, then press the action key. These bindings follow Herdr's [keys] format and apply in the wooloo terminal. Separate alternatives with commas. wooloo defaults to ⌃⌘B to leave agent Control shortcuts available. Press a non-Command prefix twice to send it to the terminal.")
            settingsGroup("Key bindings") {
                field("Prefix", hint: "wooloo default: cmd+ctrl+b. Explicit Herdr prefixes are preserved.",
                      keys: ["keys.prefix"]) {
                    TextField(HerdrShortcutMap.defaultPrefix,
                              text: string("keys", "prefix", default: HerdrShortcutMap.defaultPrefix))
                        .textFieldStyle(.roundedBorder)
                        .savesOnCommit("keys.prefix", focus: $editedField, model: localModel)
                }
                ForEach(HerdrShortcutDefinition.supported) { definition in
                    field(definition.title, hint: "Default: \(definition.defaultBindings.joined(separator: ", "))",
                          keys: ["keys.\(definition.key)"]) {
                        TextField(definition.defaultBindings.joined(separator: ", "),
                                  text: shortcutBindings(definition))
                            .textFieldStyle(.roundedBorder)
                            .savesOnCommit("keys.\(definition.key)", focus: $editedField, model: localModel)
                    }
                }
            }
            .disabled(!model.canEditConfig)
            settingsGroup("wooloo", subtitle: "This app only · applies immediately") {
                field("Back to Previous Context", hint: "Default: prefix+backspace. Separate alternatives with commas.") {
                    TextField("prefix+backspace", text: $previousContextShortcut).textFieldStyle(.roundedBorder)
                }
            }
        case .worktrees:
            description("Where Herdr creates Git worktree checkouts from the sidebar.")
            settingsGroup("Git worktrees") {
                field("Worktree directory", hint: "A path such as ~/Projects/herdr-worktrees",
                      keys: ["worktrees.directory"]) {
                    TextField("~/.herdr/worktrees", text: string("worktrees", "directory", default: "~/.herdr/worktrees"))
                        .textFieldStyle(.roundedBorder)
                }
            }
        case .notifications:
            description("Alerts fire when an agent finishes (done) or needs input (request). Unread marks stay on agents, Spaces, and tabs until you open the pane.")
            settingsGroup("wooloo", subtitle: "This app only · applies immediately") {
                field("macOS permission", hint: "Needed for System delivery. Herdr does not use this permission.") {
                    NotificationPermissionView()
                }
                field("Dock", hint: "wooloo's Dock icon") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Show unread count on the Dock icon", isOn: $showsDockBadge)
                        Toggle("Bounce the Dock icon when an agent needs input", isOn: $bouncesDock)
                    }
                }
            }
            settingsGroup("Sounds", subtitle: "This Mac · shared with local Herdr · applies immediately") {
                description("Sounds play for agents outside the pane you are viewing, or when wooloo is in the background.")
                marked(["ui.sound.enabled"]) {
                    Toggle("Play sounds", isOn: applied(bool("ui.sound", "enabled", default: true)))
                }
                field("Sound file", hint: "Optional mp3 for all alerts. Relative paths resolve from config.toml's folder. Blank uses the system sound.",
                      keys: ["ui.sound.path"]) {
                    soundField("path", placeholder: "sounds/notification.mp3", kind: nil)
                }
                field("Done sound", hint: "Overrides only finished alerts", keys: ["ui.sound.done_path"]) {
                    soundField("done_path", placeholder: "sounds/done.mp3", kind: .done)
                }
                field("Request sound", hint: "Overrides only needs-input alerts", keys: ["ui.sound.request_path"]) {
                    soundField("request_path", placeholder: "sounds/request.mp3", kind: .request)
                }
                field("Per-agent sounds", hint: "Default follows Play sounds; droid is muted by default.",
                      keys: Category.agentSoundKeys) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12, alignment: .leading)],
                              alignment: .leading, spacing: 6) {
                        ForEach(HerdrNotificationSettings.knownAgents, id: \.self) { agent in
                            HStack(spacing: 6) {
                                Text(agent).font(.system(size: typography.body, design: .monospaced))
                                    .frame(width: 70, alignment: .leading)
                                Picker("", selection: applied(agentSound(agent))) {
                                    Text("Default").tag("default")
                                    Text("On").tag("on")
                                    Text("Off").tag("off")
                                }
                                .labelsHidden()
                                .frame(width: 90)
                            }
                        }
                    }
                }
            }
            .disabled(!model.canEditConfig)
            settingsGroup("Pop-up notifications", subtitle: "This Mac · shared with local Herdr · applies immediately") {
                field("Delivery", hint: "Herdr's [ui.toast] delivery. Unset, wooloo uses System (Herdr itself defaults to Off). wooloo has no outer terminal, so Terminal uses system notifications.",
                      keys: ["ui.toast.delivery"]) {
                    Picker("", selection: applied(string("ui.toast", "delivery",
                                                         default: HerdrNotificationSettings.defaultDelivery.rawValue))) {
                        Text("Off").tag("off")
                        Text("In wooloo").tag("herdr")
                        Text("Terminal").tag("terminal")
                        Text("System").tag("system")
                    }
                    .labelsHidden()
                    .frame(width: 220, alignment: .leading)
                }
                field("Delay", hint: "Seconds to wait before showing a pop-up; alerts you handle meanwhile are skipped",
                      keys: ["ui.toast.delay_seconds"]) {
                    // A number field hands over its value on Return or when left.
                    TextField("1", value: applied(integer("ui.toast", "delay_seconds", default: 1)), format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                }
                field("In-app position", hint: "Corner for In wooloo pop-ups", keys: ["ui.toast.herdr.position"]) {
                    Picker("", selection: applied(string("ui.toast.herdr", "position", default: "bottom-right"))) {
                        Text("Top left").tag("top-left")
                        Text("Top right").tag("top-right")
                        Text("Bottom left").tag("bottom-left")
                        Text("Bottom right").tag("bottom-right")
                    }
                    .labelsHidden()
                    .frame(width: 220, alignment: .leading)
                }
            }
            .disabled(!model.canEditConfig)
        case .appearance:
            settingsGroup("wooloo", subtitle: "This app only · applies immediately") {
                field("Window focus", hint: "Reduce the brightness of inactive windows when another window or app has focus.") {
                    Toggle("Dim inactive windows", isOn: $dimsInactiveWindows)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("dim-inactive-windows")
                }
                field("herdr-core (preview)", hint: "Offer sessions of herdr-core (hc), the server behind the official Herdr app, in the setup and Connections windows, on this Mac or over SSH. By default wooloo shares Spaces with the official Herdr app; the Herdr TUI keeps working as before. Applies to new connections.") {
                    Toggle("Offer herdr-core sessions", isOn: $coreConnections)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("herdr-core-connections")
                }
                DisclosureGroup("Advanced", isExpanded: $showsAdvancedCoreSettings) {
                    VStack(alignment: .leading, spacing: 12) {
                        field("herdr-core Spaces", hint: "Share with Herdr app keeps Spaces, tabs and splits in sync with the official Herdr app (herdr-app). Separate wooloo Spaces keeps wooloo's own arrangement in wooloo and reads herdr-app read-only.") {
                            Picker("", selection: $coreLayoutStore) {
                                Text("Share with Herdr app").tag(CoreLayoutStore.shared.rawValue)
                                Text("Separate wooloo Spaces").tag(CoreLayoutStore.wooloo.rawValue)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            .accessibilityIdentifier("herdr-core-layout-store")
                            .onChange(of: coreLayoutStore) { _, _ in
                                NotificationCenter.default.post(name: HerdrCoreSupport.layoutStoreDidChangeNotification, object: nil)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                field("Interface text size", hint: "Sidebar, tabs, History, Files, and settings. Default: \(Int(WoolooTypography.defaultBase)) pt") {
                    textSizeControl($interfaceTextSize, range: WoolooTypography.baseRange,
                                    default: WoolooTypography.defaultBase)
                }
                field("Code text size", hint: "Editor, diffs, commit messages, and search results. Default: \(Int(WoolooTypography.defaultCode)) pt. The terminal keeps Herdr's cell size.") {
                    textSizeControl($codeTextSize, range: WoolooTypography.codeRange,
                                    default: WoolooTypography.defaultCode)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Update package-lock.json").font(.system(size: typography.body))
                    Text("a2679a6 · Jane Doe · 3 days ago")
                        .font(.system(size: typography.caption))
                        .foregroundStyle(.secondary)
                    Text("+  let total = items.count")
                        .font(.system(size: typography.code, design: .monospaced))
                        .foregroundStyle(theme.diffAdded)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.contentBackground, in: RoundedRectangle(cornerRadius: 8))
                field("Markdown preview", hint: "Document shows a white page with GitHub's README typography whatever the theme. Also switchable from the preview's toolbar.") {
                    Picker("", selection: $markdownPreviewStyle) {
                        ForEach(MarkdownPreviewStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 200)
                }
            }
            settingsGroup("Color theme", subtitle: "This Mac · shared with local Herdr · applies immediately") {
                marked(Category.themeKeys) {
                    ThemeSettingsView(name: applied(string("theme", "name", default: WoolooTheme.fallbackID)),
                                      autoSwitch: applied(bool("theme", "auto_switch", default: false)),
                                      lightName: applied(optionalString("theme", "light_name")),
                                      darkName: applied(optionalString("theme", "dark_name")))
                }
            }
            .disabled(!model.canEditConfig)
        case .server:
            description("Headless size applies when no client is attached. These values must be positive.")
            settingsGroup("Headless terminal") {
                field("Headless columns", hint: "Default: 120", keys: ["server.headless_cols"]) {
                    TextField("120", value: integer("server", "headless_cols", default: 120), format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                }
                field("Headless rows", hint: "Default: 40", keys: ["server.headless_rows"]) {
                    TextField("40", value: integer("server", "headless_rows", default: 40), format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                }
            }
        case .remoteAccess:
            remoteAccessFields
        case .advanced:
            EmptyView()
        }
    }

    @ViewBuilder
    private var remoteAccessFields: some View {
        if machine == nil { localTunnelFields }
        MobileSSHAccessView(machine: machine, session: sessionName, tunnelHostname: remoteAccess.runningHostname,
                            authorizing: $authorizingMobile)
            .id("\(machine?.id ?? "local")|\(sessionName)")
        if machine != nil && remoteAccess.isActive {
            HStack {
                description("This Mac also has a local tunnel active, separate from the selected remote server.")
                Button("Stop Local Tunnel") { remoteAccess.stop() }
            }
        }
    }

    @ViewBuilder
    private var localTunnelFields: some View {
        description("Publishes this Mac's SSH server (Remote Login, localhost:22) through a Cloudflare Tunnel. Anyone who reaches the tunnel's address can try to sign in to any account allowed to use SSH, not only Herdr. No port opens on your network, and clients still sign in with SSH, then run Herdr's own commands.")
        description("Before starting, wooloo asks sshd which sign-in methods it offers and starts at once only when that is keys alone. It does not change sshd's sign-in methods, firewall or sharing settings. Turn passwords off yourself, as the README explains.")
        if remoteAccess.cloudflaredPath == nil {
            warning("cloudflared is not installed. Install it with `brew install cloudflared`, then come back here.")
        }
        if remoteAccess.acceptsSSH == false {
            HStack(spacing: 10) {
                warning("Remote Login is off, so the tunnel has no SSH server to reach. Turn it on in System Settings → General → Sharing.")
                Button("Open Sharing") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!)
                }
            }
        }
        if remoteAccess.acceptsSSH == true, let check = remoteAccess.sshCheck {
            if check.isVerifiedKeysOnly {
                Label(check.summary, systemImage: "checkmark.shield")
                    .font(.system(size: typography.body))
                    .foregroundStyle(theme.subtext)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                warning(check.summary)
            }
        }
        settingsGroup("Tunnel", subtitle: "wooloo only · applies immediately · stops when wooloo quits") {
            RemoteAccessStatusView(model: remoteAccess)
            field("Type", hint: remoteAccess.mode == .quick
                  ? "No Cloudflare account needed. The address changes every time the tunnel starts, so scan the new QR code each time. Anyone who learns it can reach your SSH login: use key authentication."
                  : "A tunnel you created in Cloudflare, with a hostname of your own that stays the same. Protect it with Cloudflare Access to stop others from reaching your SSH login; wooloo cannot check whether Access is set up.") {
                Picker("", selection: $remoteAccess.mode) {
                    ForEach(RemoteAccessMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(remoteAccess.isActive)
            }
            if remoteAccess.mode == .named {
                field("Public hostname", hint: "The hostname you added to the tunnel, with ssh://localhost:22 as its service") {
                    TextField("ssh.example.com", text: $remoteAccess.hostname)
                        .textFieldStyle(.roundedBorder)
                        .disabled(remoteAccess.isActive)
                }
                field("Tunnel token", hint: (remoteAccess.hasToken
                      ? "Saved in this Mac's Keychain. Paste a new one to replace it."
                      : "From Cloudflare Zero Trust → Networks → Tunnels: the token in the tunnel's install command. Saved in this Mac's Keychain.")
                      + " wooloo is signed ad hoc for now, so after an update macOS may ask again to let it read the token.") {
                    HStack(spacing: 6) {
                        SecureField(remoteAccess.hasToken ? "Saved" : "eyJ…", text: $tunnelToken)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") {
                            remoteAccess.setToken(tunnelToken)
                            tunnelToken = ""
                        }
                        .disabled(tunnelToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if remoteAccess.hasToken {
                            Button("Remove") { remoteAccess.setToken("") }
                        }
                    }
                    .disabled(remoteAccess.isActive)
                }
            }
            field("At launch", hint: "Starts only if the check finds key-only SSH, since nobody is there to confirm anything else."
                  + (remoteAccess.mode == .named
                     ? " After a wooloo update, macOS may first ask for Keychain access to the token; until someone answers, an unattended Mac keeps the tunnel down."
                     : "")) {
                Toggle("Start the tunnel when wooloo opens", isOn: $remoteAccess.startsAtLaunch)
            }
        }
        .onAppear { remoteAccess.checkSSH() }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: typography.body))
            .foregroundStyle(theme.warning)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var advancedEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Full Herdr config.toml for this destination. Guided fields preserve other settings and comments.")
                .font(.system(size: typography.body))
                .foregroundStyle(.secondary)
            Text(model.configPath.isEmpty ? "Loading configuration path…" : model.configPath)
                .font(.system(size: typography.secondary, design: .monospaced))
                .foregroundStyle(theme.subtext)
                .textSelection(.enabled)
            HerdrConfigEditor(text: configText, isEditable: model.canEditConfig,
                              errorLine: model.rejections.first?.issue.line)
                // The editor keeps its own copy of the text: a newly read file needs a new one.
                .id(model.revision)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.text.opacity(0.1)))
                .accessibilityLabel("config.toml")
            Link("Herdr configuration reference", destination: URL(string: "https://herdr.dev/docs/config-reference/")!)
                .font(.system(size: typography.body))
        }
        .padding(24)
    }

    private func description(_ text: String) -> some View {
        Text(text)
            .font(.system(size: typography.body))
            .foregroundStyle(theme.subtext)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func field<Content: View>(_ title: String, hint: String, keys: [String] = [],
                                      @ViewBuilder content: () -> Content) -> some View {
        marked(keys, id: keys.first ?? title) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(size: typography.body, weight: .medium))
                content()
                Text(hint)
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(theme.subtext)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Outlines a control Herdr refused and says why under it. The outline is always there, so
    /// that showing it never rebuilds a field being typed in.
    private func marked<Content: View>(_ keys: [String], id: String? = nil,
                                       @ViewBuilder content: () -> Content) -> some View {
        let rejection = model.rejection(at: keys)
        return VStack(alignment: .leading, spacing: 8) {
            content()
            if let rejection { rejectionNote(rejection) }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(rejection == nil ? Color.clear : theme.error)
                .padding(-8)
                .allowsHitTesting(false)
        }
        .id(id ?? keys.first ?? "")
    }

    /// Saves a toggle or picker as soon as it changes.
    private func applied<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        let model = model
        return Binding(get: { binding.wrappedValue }, set: {
            binding.wrappedValue = $0
            model.commit()
        })
    }

    private var configText: Binding<String> {
        let model = model
        return Binding(get: { model.document.text }, set: { if model.canEditConfig { model.document.text = $0 } })
    }

    private func string(_ section: String, _ key: String, default fallback: String) -> Binding<String> {
        let model = model
        return Binding(get: { model.string(section, key, default: fallback) },
                set: { if model.canEditConfig { model.setString($0, section, key, default: fallback) } })
    }

    private func optionalString(_ section: String, _ key: String) -> Binding<String> {
        let model = model
        return Binding(get: { model.string(section, key, default: "") },
                set: { if model.canEditConfig { model.setOptionalString($0, section, key) } })
    }

    private func bool(_ section: String, _ key: String, default fallback: Bool) -> Binding<Bool> {
        let model = model
        return Binding(get: { model.bool(section, key, default: fallback) },
                set: { if model.canEditConfig { model.setBool($0, section, key, default: fallback) } })
    }

    private func integer(_ section: String, _ key: String, default fallback: Int) -> Binding<Int> {
        let model = model
        return Binding(get: { model.integer(section, key, default: fallback) },
                set: { if model.canEditConfig { model.setInteger($0, section, key, default: fallback) } })
    }

    private func groupHeader(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: typography.heading, weight: .semibold))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(theme.subtext)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Shared visual grouping for app preferences and Herdr configuration.
    private func settingsGroup<Content: View>(_ title: String, subtitle: String? = nil,
                                              @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            groupHeader(title, subtitle: subtitle)
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.sidebarBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.text.opacity(0.1)))
    }

    private func textSizeControl(_ value: Binding<Double>, range: ClosedRange<Double>,
                                 default fallback: Double) -> some View {
        HStack(spacing: 10) {
            Slider(value: value, in: range, step: 1)
                .frame(width: 220, alignment: .leading)
            Text("\(Int(value.wrappedValue)) pt")
                .font(.system(size: typography.body, design: .monospaced))
                .fixedSize()
                .frame(width: 60, alignment: .leading)
            Button("Default") { value.wrappedValue = fallback }
                .disabled(value.wrappedValue == fallback)
        }
    }

    private func soundField(_ key: String, placeholder: String, kind: HerdrAlertKind?) -> some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: optionalString("ui.sound", key))
                .textFieldStyle(.roundedBorder)
                .savesOnCommit("ui.sound.\(key)", focus: $editedField, model: localModel)
            Button {
                model.playPreview(key: key, kind: kind ?? .done)
            } label: {
                Image(systemName: "play.fill")
            }
            .accessibilityLabel("Preview sound")
            .help("Preview")
        }
    }

    private func agentSound(_ agent: String) -> Binding<String> {
        let model = model
        return Binding(get: { model.agentSound(agent) }, set: { if model.canEditConfig { model.setAgentSound($0, agent) } })
    }

    private func shortcutBindings(_ definition: HerdrShortcutDefinition) -> Binding<String> {
        let model = model
        return Binding(get: { model.shortcutBindings(definition) },
                set: { if model.canEditConfig { model.setShortcutBindings($0, definition) } })
    }
}

private extension View {
    /// A This Mac text field: saved on Return or when left, not at each keystroke.
    @MainActor
    func savesOnCommit(_ key: String, focus: FocusState<String?>.Binding, model: HerdrSettingsModel) -> some View {
        focused(focus, equals: key)
            .onSubmit { model.commit(retrying: true) }
    }
}

/// The whole config.toml in the code editor, with line numbers. Its text view substitutes no
/// quotes or dashes and corrects no spelling.
private struct HerdrConfigEditor: View {
    @Binding var text: String
    let isEditable: Bool
    /// The line Herdr refused: the cursor goes there, and the editor highlights it.
    let errorLine: Int?

    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @State private var cursor = [CursorPosition(line: 1, column: 1)]
    /// One per editor: a replaced editor's teardown must not detach its successor.
    @State private var reveal = EditorRevealCoordinator()

    var body: some View {
        CodeEditSourceEditor(
            $text,
            language: .default,
            theme: theme.sourceEditorTheme,
            font: typography.codeFont,
            tabWidth: 4,
            lineHeight: 1.15,
            wrapLines: true,
            cursorPositions: $cursor,
            highlightProviders: [ConfigurationHighlightProvider()],
            highlightingID: "configuration",
            isEditable: isEditable,
            coordinators: [reveal]
        )
        .onAppear { show(errorLine) }
        .onChange(of: errorLine) { _, line in show(line) }
    }

    private func show(_ line: Int?) {
        guard let line else { return }
        cursor = [CursorPosition(line: line, column: 1)]
        DispatchQueue.main.async { reveal.scrollSelectionToVisible() }
    }
}

/// The file as it is now and as this window has it.
struct HerdrConfigComparison: Identifiable {
    let id = UUID()
    let theirs: String
    let mine: String
    var note: String?
}

/// Read-only view of what a write conflict is about.
private struct HerdrConfigComparisonView: View {
    let comparison: HerdrConfigComparison

    @Environment(\.dismiss) private var dismiss
    @Environment(\.woolooTheme) private var theme
    @AppStorage(DiffDisplayMode.storageKey) private var mode = DiffDisplayMode.unified
    @State private var patch: String?
    @State private var failure: String?

    private var source: DiffSource {
        DiffSource(location: WorkspaceFileLocation(machine: nil, session: "", workspaceID: "", workspaceLabel: "",
                                                   root: "/"),
                   path: "config.toml", originalPath: nil, commit: nil, scope: .all,
                   snapshots: DiffSnapshotSides(old: comparison.theirs, new: comparison.mine))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Compare config.toml").font(.headline)
                    Text("File now → Your version · Read-only")
                        .font(.caption).foregroundStyle(.secondary)
                    if let note = comparison.note {
                        Text(note).font(.caption).foregroundStyle(theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Picker("Display", selection: $mode) {
                    ForEach(DiffDisplayMode.allCases) { Text($0.rawValue).tag($0) }
                }.frame(width: 170)
                Button("Copy My Version") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(comparison.mine, forType: .string)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            if let patch, !patch.isEmpty {
                WorkspaceDiffView(text: patch, source: source, mode: mode)
            } else if let patch, patch.isEmpty {
                Text("No differences.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                Text(failure).foregroundStyle(theme.error).padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 820, height: 560)
        .background(theme.contentBackground)
        .task {
            let theirs = comparison.theirs
            let mine = comparison.mine
            do {
                patch = try await WorkspaceFiles.blocking(on: nil, priority: .userInitiated) {
                    try WorkspaceFiles.comparisonPatch(disk: theirs, buffer: mine, path: "config.toml")
                }
            } catch { failure = error.localizedDescription }
        }
    }
}
