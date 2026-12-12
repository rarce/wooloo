import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import SwiftUI
import UniformTypeIdentifiers

struct HerdrSettingsView: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    private var sessionName: String { hostModel.destination.session }
    private var machine: HerdrMachineProfile? { hostModel.destination.machine }
    private var remoteHost: String? { machine?.label }
    let onSaved: () -> Void
    /// Tells the window which page was last open, to reopen on it.
    let onCategoryChange: (Category) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var category: Category = .terminal
    /// The host page last open in this sheet, where a failed save is looked at.
    @State private var lastHostCategory: Category?
    @StateObject private var localModel: HerdrSettingsModel
    @StateObject private var hostModel: HerdrSettingsModel
    private var model: HerdrSettingsModel { category.isLocal ? localModel : hostModel }
    private var hasUnsavedChanges: Bool { localModel.hasChanges || hostModel.hasChanges }
    private func closeIsHeld(saving: Bool) -> Bool {
        HerdrSettingsClosing.isHeld(saving: saving, authorizing: authorizingMobile)
    }
    @State private var confirmsDiscard = false
    @State private var discarding = Discard.close
    @State private var confirmsOverwrite = false
    @State private var comparison: HerdrConfigComparison?
    @State private var showsScope = false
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
    @State private var shortcutSearch = ""
    /// What is in the new-pane folder field while Custom folder is being used; nil follows the file.
    @State private var typedDirectory: String?
    @StateObject private var recorder = HerdrShortcutRecorder()
    @AppStorage(MarkdownPreviewStyle.storageKey) private var markdownPreviewStyle = MarkdownPreviewStyle.theme

    enum Category: String, CaseIterable, Identifiable {
        case terminal = "Terminal"
        case shortcuts = "Shortcuts"
        case worktrees = "Worktrees"
        case notifications = "Notifications"
        case appearance = "Appearance"
        case server = "Server"
        case core = "herdr-core"
        case remoteAccess = "Remote Access"
        case advanced = "Advanced TOML"

        var id: Self { self }
        var isLocal: Bool { [.shortcuts, .notifications, .appearance, .core].contains(self) }
        /// Pages that edit the Herdr host's file and save when asked.
        var savesExplicitly: Bool { !isLocal && self != .remoteAccess }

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
            case .server: ["server.headless_cols", "server.headless_rows"].contains(key)
            // A refused theme shows at the top: its cards are a section footer, which a Form
            // may not scroll to.
            case .appearance, .core, .remoteAccess, .advanced: false
            }
        }
        /// The page that owns a refused `section.key`. A theme has no field to outline (its cards
        /// are a section footer a Form may not scroll to), so Appearance owns it by name.
        static func owner(of key: String) -> Category? {
            key == "theme" || key.hasPrefix("theme.") ? .appearance : allCases.first { $0.shows(key) }
        }

        /// What a page says of `rejections`, which its group's model refused, besides what shows at
        /// the fields: a full note for what it owns or no page owns, and for a refusal another
        /// page owns, only a line that opens that page. Nothing on herdr-core, whose settings are
        /// not in the file.
        func topRefusals(_ rejections: [HerdrSettingsRejection])
            -> (notes: [HerdrSettingsRejection], pointers: [RefusalPointer]) {
            guard self != .core else { return ([], []) }
            var notes: [HerdrSettingsRejection] = []
            var counts: [Category: Int] = [:]
            for rejection in rejections {
                let key = rejection.field
                if let key, shows(key) { continue }
                // A key of the other group was refused by the other model: it is not this page's to point at.
                let owner = key.flatMap(Self.owner(of:)).flatMap { $0.isLocal == isLocal ? $0 : nil }
                if let owner, owner != self, self != .advanced { counts[owner, default: 0] += 1 } else { notes.append(rejection) }
            }
            return (notes, Category.allCases.compactMap { page in
                counts[page].map { RefusalPointer(page: page, count: $0) }
            })
        }

        /// Where to look after "Save & Reload" in the close alert fails while a page of This Mac
        /// is open, since only the host pages show what went wrong: the page of a refused host key,
        /// else Advanced TOML for a refusal no host page has a field for; for a conflict or a
        /// failed reload, the host page last visited in this sheet, else Terminal.
        static func pageAfterFailedCloseSave(rejections: [HerdrSettingsRejection], lastHostPage: Category?) -> Category {
            if let field = rejections.lazy.compactMap(\.field).first {
                return owner(of: field).flatMap { $0.savesExplicitly ? $0 : nil } ?? .advanced
            }
            return lastHostPage ?? .terminal
        }

        /// Whether the page edits a config.toml, which it shows nothing of until it is read.
        var needsFile: Bool { self != .core && self != .remoteAccess }

        /// Whether the sidebar can open the page. Loading or writing the Herdr host's file holds
        /// back only the pages that edit it; This Mac pages save in the background and never
        /// lock. While a phone's key is being authorized, its page stays.
        func isAvailable(on current: Category, hostBusy: Bool, authorizing: Bool) -> Bool {
            authorizing ? self == current : !(hostBusy && savesExplicitly)
        }

        var icon: String {
            switch self {
            case .terminal: "terminal"
            case .shortcuts: "keyboard"
            case .worktrees: "point.topleft.down.curvedto.point.bottomright.up"
            case .notifications: "bell.badge"
            case .appearance: "paintpalette"
            case .server: "server.rack"
            case .core: "network"
            case .remoteAccess: "antenna.radiowaves.left.and.right"
            case .advanced: "chevron.left.forwardslash.chevron.right"
            }
        }
    }

    /// "1 change on Shortcuts wasn’t saved", with the page that has the field.
    struct RefusalPointer: Equatable {
        let page: Category
        let count: Int

        var text: String {
            count == 1 ? "1 change on \(page.rawValue) wasn’t saved"
                : "\(count) changes on \(page.rawValue) weren’t saved"
        }
    }

    /// What the discard confirmation was asked for.
    private enum Discard: Equatable {
        case close, revert
    }

    init(socketPath: String, sessionName: String, machine: HerdrMachineProfile? = nil, showShortcuts: Bool = false,
         showRemoteAccess: Bool = false, initialCategory: Category? = nil, onCategoryChange: @escaping (Category) -> Void = { _ in },
         onSaved: @escaping () -> Void = {}) {
        // Two models even for one file: This Mac pages save as they change, host pages when asked.
        // A window on this Mac's Herdr can ask it to read what This Mac pages save.
        _localModel = StateObject(wrappedValue: HerdrSettingsModel(
            destination: HerdrSettingsDestination(socketPath: machine == nil ? socketPath : nil, session: sessionName),
            appliesOnChange: true, advancedEditsThisFile: machine == nil))
        _hostModel = StateObject(wrappedValue: HerdrSettingsModel(
            destination: HerdrSettingsDestination(machine: machine, socketPath: socketPath, session: sessionName)))
        self.onSaved = onSaved
        self.onCategoryChange = onCategoryChange
        _category = State(initialValue: initialCategory ?? (showShortcuts ? .shortcuts : showRemoteAccess ? .remoteAccess : .terminal))
    }

    /// Grows with the interface text size.
    private var sidebarWidth: CGFloat { typography.metric(14) * 11 }
    private var minimumSize: CGSize { CGSize(width: sidebarWidth + 560, height: 480) }

    private var columns: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar
                Divider()
                detail
            }
            Divider()
            bottomBar
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if category != .remoteAccess { problems }
            Group {
                if showsFilePlaceholder {
                    filePlaceholder
                } else if category == .advanced {
                    advancedEditor
                } else {
                    categoryPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.contentBackground)
    }

    private var window: some View {
        columns
        .frame(minWidth: minimumSize.width, idealWidth: 880, maxWidth: .infinity,
               minHeight: minimumSize.height, idealHeight: 620, maxHeight: .infinity)
        .background(ResizableSheet(minimumSize: minimumSize))
        .font(.system(size: typography.body))
        .foregroundStyle(theme.text)
        .tint(theme.accent)
        .preferredColorScheme(theme.colorScheme)
        // Like Done, which is disabled while the configuration is written. Reading the host's
        // file holds nothing: the read is dropped when Settings closes.
        .allowsQuitWhileShown(!closeIsHeld(saving: localModel.isSaving || hostModel.isSaving) && !hasUnsavedChanges)
        .interactiveDismissDisabled(closeIsHeld(saving: localModel.isSaving || hostModel.isSaving) || hasUnsavedChanges)
        .onAppear {
            localModel.effects.saved = onSaved
            localModel.load()
            loadHostIfNeeded()
            if category.savesExplicitly { lastHostCategory = category }
        }
        .onChange(of: category) { _, _ in
            recorder.stop()
            typedDirectory = nil
            localModel.commit()
            model.refresh()
            loadHostIfNeeded()
            if category.savesExplicitly { lastHostCategory = category }
            onCategoryChange(category)
        }
        .onChange(of: editedField) { _, field in
            localModel.editingPath = field
            localModel.commit()
        }
        .onChange(of: hostModel.revision) { _, _ in typedDirectory = nil }
        .onChange(of: hostModel.outcome) { _, outcome in
            if outcome == .reloaded && machine == nil { localModel.noteReloaded() }
        }
        .onDisappear {
            recorder.stop()
            hostModel.cancelLoad()
        }
        // Both may edit one file: what one wrote, the other reads before its next save.
        .onReceive(NotificationCenter.default.publisher(for: .woolooLocalConfigSaved)) { _ in
            localModel.refresh()
            hostModel.refresh()
        }
    }

    var body: some View {
        window
        .alert(offersSave ? "Save changes to the Herdr configuration?" : "Discard unsaved configuration changes?",
               isPresented: $confirmsDiscard) {
            if offersSave {
                Button("Save & Reload") { saveAndClose() }
                    .keyboardShortcut(.defaultAction)
                Button("Don’t Save", role: .destructive) { performDiscard() }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("Keep Editing", role: .cancel) {}
                Button("Discard Changes", role: .destructive) { performDiscard() }
            }
        } message: {
            Text(offersSave
                 ? "Your edits to \(hostModel.configPath) have not been saved."
                 : "Your edits to \(discarding == .close && !hostModel.hasChanges ? localModel.configPath : hostModel.configPath) have not been saved.")
        }
        .confirmationDialog("Overwrite config.toml?", isPresented: $confirmsOverwrite) {
            Button("Overwrite", role: .destructive) {
                model.overwrite(reload: category.savesExplicitly, onSaved: onSaved)
            }
        } message: {
            Text("\(model.conflict?.overwriteWarning ?? "Other changes") to \(model.configPath) will be lost.")
        }
        .sheet(item: $comparison) { comparison in
            HerdrConfigComparisonView(comparison: comparison)
                .environment(\.woolooTheme, theme)
                .environment(\.woolooTypography, typography)
        }
    }

    /// Why the page's config.toml could not be read; nil while it is read or fine.
    private var loadFailure: String? {
        guard category.needsFile, case .failed(let message) = model.fileState else { return nil }
        return message
    }

    /// Where the page's config.toml is: This Mac's for wooloo's pages, else the Herdr host's.
    private var fileSource: String { category.isLocal ? "this Mac" : remoteHost ?? "this Mac" }

    /// Until the Herdr host's file is read, its pages have nothing true to show: not defaults they
    /// could not change. This Mac's pages also hold settings of the app, so they always show.
    private var showsFilePlaceholder: Bool { !category.isLocal && category.needsFile && model.fileState != .ready }

    private var filePlaceholder: some View {
        VStack(spacing: 10) {
            if loadFailure != nil {
                Text("These settings are in config.toml, which couldn’t be read.")
                    .font(.system(size: typography.body))
                    .foregroundStyle(theme.subtext)
            } else {
                ProgressView("Reading config.toml from \(fileSource)…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var categoryPage: some View {
        ScrollViewReader { proxy in
            Form {
                categoryFields
                    .disabled(category.savesExplicitly && (model.isSaving || !model.canEditConfig))
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .onAppear { scrollToRejection(proxy) }
            .onChange(of: model.failures) { _, _ in scrollToRejection(proxy) }
        }
        .id(category)
    }

    private func scrollToRejection(_ proxy: ScrollViewProxy) {
        guard let key = model.rejections.compactMap(\.field).first(where: category.shows) else { return }
        // Per-agent sounds share one field, known by its first key.
        let anchor = Category.agentSoundKeys.contains(key) ? Category.agentSoundKeys[0] : key
        withAnimation { proxy.scrollTo(anchor, anchor: .center) }
    }

    /// A write conflict, refusals with no field here, and a This Mac file that cannot be read.
    @ViewBuilder
    private var problems: some View {
        let refusals = category.topRefusals(model.rejections)
        let rejections = refusals.notes
        let unreadable = loadFailure
        if model.conflict != nil || !rejections.isEmpty || !refusals.pointers.isEmpty || unreadable != nil {
            VStack(alignment: .leading, spacing: 10) {
                if model.conflict != nil { conflictNote }
                ForEach(Array(rejections.enumerated()), id: \.offset) { _, rejection in
                    rejectionNote(rejection)
                }
                ForEach(refusals.pointers, id: \.page) { pointer in
                    HStack(spacing: 6) {
                        Label(pointer.text, systemImage: "xmark.octagon.fill")
                            .font(.system(size: typography.body, weight: .semibold))
                            .foregroundStyle(theme.error)
                        Button("Show") { selectCategory(pointer.page) }
                            .buttonStyle(.link)
                            .disabled(!pointer.page.isAvailable(on: category, hostBusy: hostModel.isBusy,
                                                                authorizing: authorizingMobile))
                    }
                }
                if let unreadable {
                    errorTitle("Couldn’t load from \(fileSource)")
                    Text(unreadable)
                        .font(.system(size: typography.secondary))
                        .lineLimit(4)
                        .textSelection(.enabled)
                    Button("Retry") { model.load() }
                        .disabled(model.isBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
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
            errorTitle(model.conflict?.title ?? "")
            Text("Nothing was written, and your changes are still here.")
                .font(.system(size: typography.secondary))
            HStack(spacing: 8) {
                Button("Reapply My Changes") {
                    if let blocker = model.reapply(reload: category.savesExplicitly, onSaved: onSaved) {
                        compare(blocker.explanation)
                    }
                }
                .buttonStyle(.borderedProminent)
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
                Button("Copy My Version") { copy(model.document.text) }
            }
            if let file = rejection.issue.editFile {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)])
                }
            }
        }
    }

    private var sidebar: some View {
        let selection = Binding<Category?>(get: { category }, set: { if let item = $0 { selectCategory(item) } })
        return List(selection: selection) {
            sidebarGroup("wooloo · This Mac", items: [.appearance, .shortcuts, .notifications])
            sidebarGroup(remoteHost.map { "Herdr · " + $0 } ?? "Herdr session · this Mac",
                         items: [.terminal, .worktrees, .server, .advanced], marksUnsaved: hostModel.hasChanges)
            sidebarGroup("Connection", items: [.core, .remoteAccess])
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(theme.sidebarBackground)
        .frame(width: sidebarWidth)
    }

    private func loadHostIfNeeded() {
        if category.savesExplicitly && !hostModel.hasLoaded && !hostModel.isBusy {
            hostModel.load()
        }
    }

    private func selectCategory(_ item: Category) {
        endEditing()
        category = item
    }

    /// Ends text editing, so a field hands over its value before it is saved or left.
    private func endEditing() {
        // Only a text field gives up focus: the sidebar keeps it for the arrow keys.
        if NSApp.keyWindow?.firstResponder is NSText { NSApp.keyWindow?.makeFirstResponder(nil) }
        localModel.editingPath = nil
    }

    private func close() {
        recorder.stop()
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

    /// Closing asked what to do with edits that can still be written to the Herdr host's file.
    private var offersSave: Bool {
        discarding == .close && HerdrSettingsDiscard.offersSave(hostCanSave: hostModel.canSave)
    }

    /// Saves the host's edits, and closes once Herdr has taken them. A refusal, a conflict or a
    /// failed reload keeps Settings open with the error where it belongs.
    private func saveAndClose() {
        Task {
            await hostModel.save(onSaved: onSaved).value
            if hostModel.savedAndApplied {
                close()
            } else if !category.savesExplicitly {
                // This Mac pages show nothing of the host's file: go where the failure is told.
                selectCategory(Category.pageAfterFailedCloseSave(rejections: hostModel.rejections,
                                                                 lastHostPage: lastHostCategory))
            }
        }
    }

    private func performDiscard() {
        switch discarding {
        case .close:
            dismiss()
        case .revert:
            hostModel.load()
        }
    }

    private func sidebarGroup(_ title: String, items: [Category], marksUnsaved: Bool = false) -> some View {
        Section {
            ForEach(items) { item in
                let isAvailable = item.isAvailable(on: category, hostBusy: hostModel.isBusy,
                                                   authorizing: authorizingMobile)
                HerdrSettingsSidebarRow(item: item)
                    .tag(item)
                    .disabled(!isAvailable)
                    .selectionDisabled(!isAvailable)
                    .accessibilityIdentifier("preferences-" + item.rawValue)
            }
        } header: {
            HStack(spacing: 5) {
                Text(title)
                if marksUnsaved {
                    Circle().fill(theme.warning).frame(width: 5, height: 5)
                        .help("Unsaved changes")
                        .accessibilityLabel("Unsaved changes")
                }
            }
            .font(.system(size: typography.caption, weight: .semibold))
            .foregroundStyle(theme.subtext)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(category.rawValue)
                .font(.system(size: typography.title, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if category != .remoteAccess {
                HStack(spacing: 6) {
                    Text(category == .core ? "wooloo · This Mac · new connections"
                         : category.isLocal ? "wooloo · This Mac · all windows and connections"
                         : "Herdr on \(remoteHost ?? "this Mac") · session \(sessionName) · Save & Reload to apply")
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(theme.subtext)
                        .lineLimit(2)
                    Button { showsScope.toggle() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.borderless)
                        .help("About these settings")
                        .accessibilityLabel("About these settings")
                        .popover(isPresented: $showsScope, arrowEdge: .bottom) { scopeExplanation }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// Where the page's settings are written and who else reads them.
    private var scopeExplanation: some View {
        VStack(alignment: .leading, spacing: 8) {
            if category == .core {
                Text("These settings belong to this app and apply to connections opened from now on.")
            } else if category.isLocal {
                Text("Changes save as you make them, in this Mac’s Herdr configuration. Other Herdr clients apply them on reload.")
            } else {
                if let machine {
                    Text(hostModel.remoteConfig.map { "\($0.user)@\($0.host) · SSH: \(machine.target)" }
                         ?? "SSH: \(machine.target)")
                        .textSelection(.enabled)
                }
                Text("Shared by sessions in this account using this file. Only \(sessionName) receives a reload request.")
                Text("The editing destination stays fixed until you close Settings.")
                if machine != nil {
                    Text("SSH discovers the file path; Herdr’s API cannot verify that this session uses it.")
                        .foregroundStyle(theme.dimText)
                }
            }
        }
        .font(.system(size: typography.secondary))
        .foregroundStyle(theme.text)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: typography.metric(300), alignment: .leading)
        .padding(12)
        .background(theme.contentBackground)
    }

    /// While a tunnel start waits for confirmation on the page, Escape is its Cancel, not Done.
    private var tunnelCancelIsShown: Bool {
        guard category == .remoteAccess, machine == nil, case .needsConfirmation = remoteAccess.state else {
            return false
        }
        return true
    }

    /// Where a macOS sheet has its buttons: Done and the default action on the right, what only
    /// concerns the file on the left.
    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if category.savesExplicitly {
                // Refusals and conflicts show at the top or at their field.
                if let message = model.message, model.rejections.isEmpty, model.conflict == nil, loadFailure == nil {
                    status(message, of: model)
                }
                if model.outcome == .uncertain && model.hasChanges && !model.isBusy {
                    Button("Copy My Version") { copy(model.document.text) }
                }
            } else if category.isLocal, category != .core, localModel.hasLoaded, localModel.rejections.isEmpty,
                      localModel.conflict == nil,
                      let message = localModel.message
                          ?? (localModel.awaitsReload ? "Saved and applied in wooloo. Herdr picks it up on reload." : nil) {
                HStack(spacing: 10) {
                    status(message, of: localModel)
                    if localModel.awaitsReload || localModel.canRetryReload {
                        Button("Reload Herdr Now") { localModel.retryReload() }
                            .disabled(!localModel.canRetryReload)
                    }
                }
            }
            HStack(spacing: 10) {
                if category.savesExplicitly {
                    Label(model.footerState.title, systemImage: model.footerState.icon)
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(model.footerState == .unsaved ? theme.warning : theme.subtext)
                        .lineLimit(2)
                    if model.hasChanges {
                        Button("Revert…") {
                            discarding = .revert
                            confirmsDiscard = true
                        }
                        .disabled(model.isBusy)
                    } else if loadFailure == nil {
                        // A failed read has Retry in the top area, for the same load.
                        Button("Reload File") { model.load() }
                            .disabled(model.isBusy)
                    }
                    if model.canRetryReload {
                        Button("Reload Herdr Now") { model.retryReload() }
                    }
                }
                Spacer(minLength: 0)
                // Never squeezed or pushed off the sheet: the file's side gives way first.
                HStack(spacing: 10) {
                    // This Mac pages save as they change; Remote Access has nothing to save.
                    Button("Done") { close() }
                        .keyboardShortcut(tunnelCancelIsShown ? nil : KeyboardShortcut.cancelAction)
                        .disabled(closeIsHeld(saving: hostModel.isSaving))
                    if category.savesExplicitly {
                        Button("Save & Reload") {
                            model.save(onSaved: onSaved)
                        }
                        .keyboardShortcut("s", modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canSave)
                    }
                }
                .fixedSize()
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(theme.sidebarBackground)
    }

    /// What the last save or reload did.
    private func status(_ message: String, of model: HerdrSettingsModel) -> some View {
        Label(message, systemImage: model.isBusy ? "arrow.triangle.2.circlepath"
              : model.messageIsSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.system(size: typography.secondary))
            .foregroundStyle(model.isBusy ? theme.subtext : model.messageIsSuccess ? theme.success : theme.warning)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private var categoryFields: some View {
        switch category {
        case .terminal: terminalFields
        case .shortcuts: shortcutFields
        case .worktrees: worktreeFields
        case .notifications:
            appNotificationFields
            Group {
                soundFields
                popUpFields
            }
            .disabled(!model.canEditConfig)
        case .appearance: appearanceFields
        case .server: serverFields
        case .core: coreFields
        case .remoteAccess: remoteAccessFields
        case .advanced: EmptyView()
        }
    }

    @ViewBuilder
    private var terminalFields: some View {
        section("New panes", hint: "Executable name or path; blank uses $SHELL. Existing shells keep running with their current settings.") {
            field("Default shell", keys: ["terminal.default_shell"]) {
                textField("Default shell", prompt: "Use $SHELL",
                          text: string("terminal", "default_shell", default: ""))
            }
        }
        section(hint: "Auto starts login shells on macOS.") {
            field("Shell startup", keys: ["terminal.shell_mode"]) {
                Picker("Shell startup", selection: string("terminal", "shell_mode", default: "auto")) {
                    Text("Auto").tag("auto")
                    Text("Login").tag("login")
                    Text("Non-login").tag("non_login")
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        newPaneDirectory
    }

    @ViewBuilder
    private var newPaneDirectory: some View {
        let value = string("terminal", "new_cwd", default: "follow")
        let saved = HerdrNewPaneDirectory(value.wrappedValue)
        let choice = typedDirectory == nil ? saved : HerdrNewPaneDirectory.folder
        section(hint: "Follow uses the folder of the pane you start from, Home your home folder, Current the folder Herdr runs in.") {
            field("New pane directory", keys: ["terminal.new_cwd"]) {
                Picker("New pane directory", selection: Binding(get: { choice }, set: { picked in
                    if picked == .folder {
                        typedDirectory = saved == .folder ? value.wrappedValue : ""
                    } else {
                        typedDirectory = nil
                        value.wrappedValue = picked.rawValue
                    }
                })) {
                    Text("Follow").tag(HerdrNewPaneDirectory.follow)
                    Text("Home").tag(HerdrNewPaneDirectory.home)
                    Text("Current").tag(HerdrNewPaneDirectory.current)
                    Text("Custom folder…").tag(HerdrNewPaneDirectory.folder)
                }
                .labelsHidden()
                .fixedSize()
            }
            if choice == .folder {
                field("Folder") {
                    HStack(spacing: 6) {
                        textField("Folder", prompt: remoteHost.map { "A folder on \($0)" } ?? "~/Projects",
                                  text: folderPath(value))
                        // Only this Mac's folders can be browsed.
                        if machine == nil { Button("Choose…") { chooseFolder(value) } }
                    }
                }
            }
        }
    }

    /// The folder as typed: a path may pass through "home" or "current" on the way.
    private func folderPath(_ value: Binding<String>) -> Binding<String> {
        Binding(get: {
            typedDirectory ?? (HerdrNewPaneDirectory(value.wrappedValue) == .folder ? value.wrappedValue : "")
        }, set: { typed in
            // A focused field may write back what it shows.
            if typedDirectory == nil && typed.isEmpty { return }
            typedDirectory = typed
            value.wrappedValue = HerdrNewPaneDirectory.value(forFolder: typed)
        })
    }

    private func chooseFolder(_ value: Binding<String>) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        present(panel) { url in
            typedDirectory = nil
            value.wrappedValue = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }

    /// Picks an audio file for `ui.sound.<key>`, written relative to config.toml's folder when it
    /// is inside it, where Herdr resolves relative paths.
    private func chooseSound(_ key: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio]
        panel.prompt = "Choose"
        let model = localModel
        present(panel) { url in
            guard model.canEditConfig else { return }
            model.setOptionalString(HerdrChosenPath.sound(url.path, configPath: model.configPath), "ui.sound", key)
            model.submit("ui.sound.\(key)")
        }
    }

    /// A sheet on the settings sheet, whose window has the click.
    private func present(_ panel: NSOpenPanel, picked: @escaping (URL) -> Void) {
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            picked(url)
        }
    }

    @ViewBuilder
    private var shortcutFields: some View {
        let problems = model.shortcutProblems(previousContext: previousContextShortcut,
                                              menu: HerdrMenuShortcuts(menu: NSApp.mainMenu))
        let prefix = model.string("keys", "prefix", default: HerdrShortcutMap.defaultPrefix)
        let groups = HerdrShortcutGroup.allCases.map { group in
            (title: group.rawValue, rows: group.definitions.filter { isListed($0, prefix: prefix) })
        }.filter { !$0.rows.isEmpty }
        section("Prefix", hint: "Press the prefix, release it, then the action key; press a non-Command prefix twice to send it to the terminal.") {
            prefixRow(prefix, problem: problems["prefix"])
        }
        .disabled(!model.canEditConfig)
        section {
            TextField("Search shortcuts", text: $shortcutSearch, prompt: Text("Search shortcuts"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
        }
        ForEach(groups, id: \.title) { group in
            section(group.title, hint: group.title == groups.first?.title
                    ? "Separate alternatives with commas. Recording replaces them with the keys you press." : nil) {
                ForEach(group.rows) { shortcutRow($0, prefix: prefix, problem: problems[$0.key]) }
            }
        }
        if groups.isEmpty {
            section { description("No shortcuts match “\(shortcutSearch)”.") }
        }
    }

    private func isListed(_ definition: HerdrShortcutDefinition, prefix: String) -> Bool {
        let inApp = definition.key == HerdrShortcutDefinition.previousContext.key
        let path = inApp ? definition.key : "keys.\(definition.key)"
        let bindings = inApp ? previousContextShortcut : model.shortcutBindings(definition)
        // A row being typed in or refused stays, whatever the search says.
        return HerdrShortcutGroup.matches(shortcutSearch, definition, bindings: bindings, prefix: prefix)
            || editedField == path || (!inApp && model.rejection(at: [path]) != nil)
    }

    private func prefixRow(_ prefix: String, problem: String?) -> some View {
        let path = "keys.prefix"
        let model = localModel
        return marked([path], id: path) {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    bindingControls("Prefix", action: "prefix", path: path,
                                    text: string("keys", "prefix", default: HerdrShortcutMap.defaultPrefix),
                                    fallback: HerdrShortcutMap.defaultPrefix, prefix: prefix,
                                    recorded: {
                                        guard model.canEditConfig else { return }
                                        model.setString($0, "keys", "prefix", default: HerdrShortcutMap.defaultPrefix)
                                        model.submit(path)
                                    },
                                    reset: {
                                        model.reset("keys", "prefix")
                                        model.submit(path)
                                    })
                } label: {
                    Text("Prefix")
                    Text("wooloo default: ⌃⌘B (cmd+ctrl+b). A prefix set in config.toml is kept.")
                }
                bindingNote(path, problem: problem)
            }
        }
    }

    /// One action's row: its keys. Back to Previous Context belongs to this app, not the file.
    private func shortcutRow(_ definition: HerdrShortcutDefinition, prefix: String, problem: String?) -> some View {
        let inApp = definition.key == HerdrShortcutDefinition.previousContext.key
        let path = inApp ? definition.key : "keys.\(definition.key)"
        let fallback = definition.defaultBindings.joined(separator: ", ")
        let model = localModel
        let previous = $previousContextShortcut
        return marked(inApp ? [] : [path], id: path) {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    bindingControls(definition.title, action: definition.key, path: path,
                                    text: inApp ? previous : shortcutBindings(definition),
                                    fallback: fallback, prefix: prefix,
                                    recorded: {
                                        if inApp { previous.wrappedValue = $0; return }
                                        guard model.canEditConfig else { return }
                                        model.setShortcutBindings($0, definition)
                                        model.submit(path)
                                    },
                                    reset: {
                                        if inApp { previous.wrappedValue = fallback; return }
                                        model.reset("keys", definition.key)
                                        model.submit(path)
                                    })
                } label: {
                    Text(definition.title)
                    if inApp { Text("This app only") }
                }
                bindingNote(path, problem: problem)
            }
        }
        .disabled(!inApp && !model.canEditConfig)
    }

    /// The keys as symbols, as typed, and the buttons that record or reset them.
    private func bindingControls(_ title: String, action: String, path: String, text: Binding<String>,
                                 fallback: String, prefix: String, recorded: @escaping (String) -> Void,
                                 reset: @escaping () -> Void) -> some View {
        let symbols = text.wrappedValue.split(separator: ",")
            .map { HerdrShortcutMap.display($0.trimmingCharacters(in: .whitespaces), prefix: prefix) }
            .joined(separator: ", ")
        let isDefault = text.wrappedValue == fallback
        return HStack(spacing: 6) {
            Text(symbols)
                .font(.system(size: typography.secondary))
                .foregroundStyle(theme.subtext)
                .lineLimit(1)
                .frame(width: typography.metric(90), alignment: .trailing)
                .help(symbols)
            if action == HerdrShortcutDefinition.previousContext.key {
                textField(title, prompt: fallback, text: text)
                    .focused($editedField, equals: path)
            } else {
                textField(title, prompt: fallback, text: text)
                    .savesOnCommit(path, focus: $editedField, model: localModel)
            }
            let isRecording = recorder.isRecording(path)
            Button {
                // What is typed is handed over before the keys replace it.
                endEditing()
                let recording = HerdrShortcutRecording(action: action, prefix: prefix,
                                                       menu: HerdrMenuShortcuts(menu: NSApp.mainMenu))
                recorder.toggle(path, recording: recording, recorded: recorded)
            } label: {
                Image(systemName: isRecording ? "stop.circle.fill" : "record.circle")
            }
            .buttonStyle(.borderless)
            .help(isRecording ? "Stop Recording" : "Record keys")
            .accessibilityLabel(isRecording ? "Stop Recording \(title)" : "Record \(title)")
            .accessibilityValue(isRecording ? "Recording" : "")
            Button {
                endEditing()
                reset()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .buttonStyle(.borderless)
            .help("Reset to \(fallback)")
            .accessibilityLabel("Reset \(title)")
            .disabled(isDefault)
            .opacity(isDefault ? 0 : 1)
        }
    }

    @ViewBuilder
    private func bindingNote(_ path: String, problem: String?) -> some View {
        if recorder.target == path {
            Text(recorder.hint ?? "Press the keys. Esc cancels.")
                .font(.system(size: typography.secondary))
                .foregroundStyle(theme.accent)
        } else if let problem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.system(size: typography.secondary))
                .foregroundStyle(theme.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var worktreeFields: some View {
        section("Git worktrees", hint: "Where Herdr creates Git worktree checkouts from the sidebar: a path such as ~/Projects/herdr-worktrees.") {
            field("Worktree directory", keys: ["worktrees.directory"]) {
                HStack(spacing: 6) {
                    let directory = string("worktrees", "directory", default: "~/.herdr/worktrees")
                    textField("Worktree directory", prompt: "~/.herdr/worktrees", text: directory)
                    // Only this Mac's folders can be browsed.
                    if machine == nil { Button("Choose…") { chooseFolder(directory) } }
                }
            }
        }
    }

    @ViewBuilder
    private var appNotificationFields: some View {
        section("macOS permission", hint: "This app only. Needed for System delivery; Herdr does not use this permission.") {
            NotificationPermissionView()
        }
        section("Dock icon", hint: "This app only.") {
            Toggle("Show unread count on the Dock icon", isOn: $showsDockBadge)
            Toggle("Bounce the Dock icon when an agent needs input", isOn: $bouncesDock)
        }
    }

    @ViewBuilder
    private var soundFields: some View {
        section("Sounds", hint: "Alerts fire when an agent finishes (done) or needs input (request). Sounds play for agents outside the pane you are viewing, or when wooloo is in the background. Shared with local Herdr.") {
            marked(["ui.sound.enabled"]) {
                Toggle("Play sounds", isOn: applied(bool("ui.sound", "enabled", default: true)))
            }
        }
        section(hint: "An optional mp3 for all alerts; Done and Request override it for finished and needs-input alerts. Relative paths resolve from config.toml's folder. Blank uses the system sound.") {
            field("Sound file", keys: ["ui.sound.path"]) {
                soundField("path", title: "Sound file", placeholder: "sounds/notification.mp3", kind: nil)
            }
            field("Done sound", keys: ["ui.sound.done_path"]) {
                soundField("done_path", title: "Done sound", placeholder: "sounds/done.mp3", kind: .done)
            }
            field("Request sound", keys: ["ui.sound.request_path"]) {
                soundField("request_path", title: "Request sound", placeholder: "sounds/request.mp3",
                           kind: .request)
            }
        }
        section("Per-agent sounds", hint: "Default follows Play sounds; droid is muted by default.") {
            marked(Category.agentSoundKeys) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: typography.metric(170)), spacing: 12, alignment: .leading)],
                          alignment: .leading, spacing: 6) {
                    ForEach(HerdrNotificationSettings.knownAgents, id: \.self) { agent in
                        HStack(spacing: 6) {
                            Text(agent).font(.system(size: typography.body, design: .monospaced))
                                .frame(width: typography.metric(70), alignment: .leading)
                            Picker(agent, selection: applied(agentSound(agent))) {
                                Text("Default").tag("default")
                                Text("On").tag("on")
                                Text("Off").tag("off")
                            }
                            .labelsHidden()
                            .frame(width: typography.metric(90))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var popUpFields: some View {
        // Only In wooloo pop-ups have a corner; a refused one still shows.
        let placesPopUps = model.string("ui.toast", "delivery",
                                        default: HerdrNotificationSettings.defaultDelivery.rawValue) == "herdr"
            || model.rejection(at: ["ui.toast.herdr.position"]) != nil
        section("Pop-up notifications", hint: "Herdr's [ui.toast] delivery. Unset, wooloo uses System (Herdr itself defaults to Off). wooloo has no outer terminal, so Terminal uses system notifications. Shared with local Herdr.") {
            field("Delivery", keys: ["ui.toast.delivery"]) {
                Picker("Delivery", selection: applied(string("ui.toast", "delivery",
                                                             default: HerdrNotificationSettings.defaultDelivery.rawValue))) {
                    Text("Off").tag("off")
                    Text("In wooloo").tag("herdr")
                    Text("Terminal (as System)").tag("terminal")
                    Text("System").tag("system")
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        section(hint: "Delay is the number of seconds to wait before showing a pop-up; alerts you handle meanwhile are skipped."
                + (placesPopUps ? " The position is the corner for In wooloo pop-ups." : "")) {
            field("Delay", keys: ["ui.toast.delay_seconds"]) {
                numberField("Delay", .toastDelay) { localModel.submit(HerdrNumberSetting.toastDelay.path) }
            }
            if placesPopUps {
                field("In-app position", keys: ["ui.toast.herdr.position"]) {
                    Picker("In-app position", selection: applied(string("ui.toast.herdr", "position",
                                                                        default: "bottom-right"))) {
                        Text("Top left").tag("top-left")
                        Text("Top right").tag("top-right")
                        Text("Bottom left").tag("bottom-left")
                        Text("Bottom right").tag("bottom-right")
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
    }

    @ViewBuilder
    private var appearanceFields: some View {
        // The color theme comes first: it is what most people open Appearance for.
        ThemeSettingsView(name: applied(string("theme", "name", default: WoolooTheme.fallbackID)),
                          autoSwitch: applied(bool("theme", "auto_switch", default: false)),
                          lightName: applied(optionalString("theme", "light_name")),
                          darkName: applied(optionalString("theme", "dark_name")))
            .disabled(!model.canEditConfig)
        section("Window", hint: "This app only. Reduce the brightness of inactive windows when another window or app has focus.") {
            Toggle("Dim inactive windows", isOn: $dimsInactiveWindows)
                .accessibilityIdentifier("dim-inactive-windows")
        }
        section("Text size", hint: "Interface: sidebar, tabs, History, Files, and settings; default \(Int(WoolooTypography.defaultBase)) pt. Code: editor, diffs, commit messages, and search results; default \(Int(WoolooTypography.defaultCode)) pt. The terminal keeps Herdr's cell size.") {
            field("Interface text size") {
                textSizeControl($interfaceTextSize, range: WoolooTypography.baseRange,
                                default: WoolooTypography.defaultBase)
            }
            field("Code text size") {
                textSizeControl($codeTextSize, range: WoolooTypography.codeRange,
                                default: WoolooTypography.defaultCode)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Preview")
                    .font(.system(size: typography.caption, weight: .semibold))
                    .foregroundStyle(theme.subtext)
                Text("Update package-lock.json").font(.system(size: typography.body))
                Text("a2679a6 · Jane Doe · 3 days ago")
                    .font(.system(size: typography.caption))
                    .foregroundStyle(theme.subtext)
                Text("+  let total = items.count")
                    .font(typography.swiftUICodeFont)
                    .foregroundStyle(theme.diffAdded)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.contentBackground, in: RoundedRectangle(cornerRadius: 8))
        }
        section(hint: "Document shows a white page with GitHub's README typography whatever the theme. Also switchable from the preview's toolbar.") {
            field("Markdown preview") {
                Picker("Markdown preview", selection: $markdownPreviewStyle) {
                    ForEach(MarkdownPreviewStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: typography.metric(200))
            }
        }
    }

    @ViewBuilder
    private var coreFields: some View {
        section("herdr-core (preview)", hint: coreHint) {
            Toggle("Offer herdr-core sessions", isOn: $coreConnections)
                .accessibilityIdentifier("herdr-core-connections")
            DisclosureGroup("Advanced", isExpanded: $showsAdvancedCoreSettings) {
                field("herdr-core Spaces") {
                    Picker("herdr-core Spaces", selection: $coreLayoutStore) {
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
        }
    }

    @ViewBuilder
    private var serverFields: some View {
        section("Headless terminal", hint: "Headless size applies when no client is attached.") {
            field("Headless columns", detail: "Default: 120", keys: ["server.headless_cols"]) {
                numberField("Headless columns", .headlessColumns)
            }
            field("Headless rows", detail: "Default: 40", keys: ["server.headless_rows"]) {
                numberField("Headless rows", .headlessRows)
            }
        }
    }

    private var coreHint: String {
        let offer = "Offer sessions of herdr-core (hc), the server behind the official Herdr app, in the setup and Connections windows, on this Mac or over SSH. By default wooloo shares Spaces with the official Herdr app; the Herdr TUI keeps working as before. Applies to new connections."
        let spaces = " Share with Herdr app keeps Spaces, tabs and splits in sync with the official Herdr app (herdr-app). Separate wooloo Spaces keeps wooloo's own arrangement in wooloo and reads herdr-app read-only."
        return showsAdvancedCoreSettings ? offer + spaces : offer
    }

    @ViewBuilder
    private var remoteAccessFields: some View {
        if machine == nil { localTunnelFields }
        MobileSSHAccessView(machine: machine, session: sessionName, tunnelHostname: remoteAccess.runningHostname,
                            authorizing: $authorizingMobile)
            .id("\(machine?.id ?? "local")|\(sessionName)")
        if machine != nil && remoteAccess.isActive {
            Section {
                HStack {
                    description("This Mac also has a local tunnel active, separate from the selected remote server.")
                    Button("Stop Local Tunnel") { remoteAccess.stop() }
                }
            }
        }
    }

    @ViewBuilder
    private var localTunnelFields: some View {
        section("Local tunnel", hint: "wooloo only · applies immediately · stops when wooloo quits") {
            RemoteAccessStatusView(model: remoteAccess)
                .onAppear { remoteAccess.checkSSH() }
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
            if remoteAccess.cloudflaredPath == nil {
                warning("cloudflared is not installed. Run this in Terminal, then come back here.")
                HStack(spacing: 8) {
                    Text(Self.installCloudflared)
                        .font(typography.swiftUICodeFont)
                        .textSelection(.enabled)
                    Button("Copy") { copy(Self.installCloudflared) }
                        .accessibilityLabel("Copy the install command")
                }
            }
            if remoteAccess.acceptsSSH == false {
                HStack(spacing: 10) {
                    warning("Remote Login is off, so the tunnel has no SSH server to reach. Turn it on in System Settings → General → Sharing.")
                    Button("Open Sharing") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!)
                    }
                }
            }
            description("This puts your Mac’s SSH sign-in on the internet: allow only key authentication.")
            DisclosureGroup("Details") {
                VStack(alignment: .leading, spacing: 8) {
                    description("Publishes this Mac's SSH server (Remote Login, localhost:22) through a Cloudflare Tunnel. Anyone who reaches the tunnel's address can try to sign in to any account allowed to use SSH, not only Herdr. No port opens on your network, and clients still sign in with SSH, then run Herdr's own commands.")
                    description("Before starting, wooloo asks sshd which sign-in methods it offers and starts at once only when that is keys alone. It does not change sshd's sign-in methods, firewall or sharing settings.")
                    Link("Turn passwords off yourself, as the README explains",
                         destination: URL(string: "https://github.com/rarce/wooloo#remote-access")!)
                        .font(.system(size: typography.body))
                }
            }
        }
        section(hint: tunnelTypeHint) {
            field("Type") {
                Picker("Type", selection: $remoteAccess.mode) {
                    ForEach(RemoteAccessMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(remoteAccess.isActive)
            }
        }
        if remoteAccess.mode == .named {
            section(hint: "The hostname you added to the tunnel, with ssh://localhost:22 as its service.") {
                field("Public hostname") {
                    textField("Public hostname", prompt: "ssh.example.com", text: $remoteAccess.hostname)
                        .disabled(remoteAccess.isActive)
                }
            }
            section(hint: tunnelTokenHint) {
                field("Tunnel token") {
                    HStack(spacing: 6) {
                        SecureField("Tunnel token", text: $tunnelToken,
                                    prompt: Text(remoteAccess.hasToken ? "Saved" : "eyJ…"))
                            .labelsHidden()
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
        }
        section(hint: atLaunchHint) {
            Toggle("Start the tunnel when wooloo opens", isOn: $remoteAccess.startsAtLaunch)
        }
    }

    private static let installCloudflared = "brew install cloudflared"

    private var tunnelTypeHint: String {
        remoteAccess.mode == .quick
            ? "No Cloudflare account needed. The address changes every time the tunnel starts, so scan the new QR code each time. Anyone who learns it can reach your SSH login: use key authentication."
            : "A tunnel you created in Cloudflare, with a hostname of your own that stays the same. Protect it with Cloudflare Access to stop others from reaching your SSH login; wooloo cannot check whether Access is set up."
    }

    private var tunnelTokenHint: String {
        let source = remoteAccess.hasToken
            ? "Saved in this Mac's Keychain. Paste a new one to replace it."
            : "From Cloudflare Zero Trust → Networks → Tunnels: the token in the tunnel's install command. Saved in this Mac's Keychain."
        return source + " wooloo is signed ad hoc for now, so after an update macOS may ask again to let it read the token."
    }

    private var atLaunchHint: String {
        let condition = "Starts only if the check finds key-only SSH, since nobody is there to confirm anything else."
        guard remoteAccess.mode == .named else { return condition }
        return condition + " After a wooloo update, macOS may first ask for Keychain access to the token; until someone answers, an unattended Mac keeps the tunnel down."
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
                .foregroundStyle(theme.subtext)
            Text(model.configPath.isEmpty ? "Loading configuration path…" : model.configPath)
                .font(.system(size: typography.secondary, design: .monospaced))
                .foregroundStyle(theme.subtext)
                .textSelection(.enabled)
            HerdrConfigEditor(text: configText, isEditable: model.canEditConfig,
                              errorLine: model.rejections.first?.issue.line, failures: model.failures)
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

    /// A group of rows with its explanation underneath, as macOS Settings has it.
    private func section<Content: View>(_ title: String? = nil, hint: String? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        Section {
            content()
        } header: {
            if let title {
                Text(title).font(.system(size: typography.body, weight: .semibold))
            }
        } footer: {
            if let hint {
                Text(hint)
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(theme.subtext)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// A labeled row. A refusal of any of `keys` shows under it, and scrolling finds it by the
    /// first of them.
    private func field<Content: View>(_ title: String, detail: String? = nil, keys: [String] = [],
                                      @ViewBuilder content: () -> Content) -> some View {
        marked(keys, id: keys.first ?? title) {
            LabeledContent {
                content()
            } label: {
                Text(title)
                if let detail { Text(detail) }
            }
        }
    }

    private func textField(_ title: String, prompt: String, text: Binding<String>) -> some View {
        TextField(title, text: text, prompt: Text(prompt))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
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
            RoundedRectangle(cornerRadius: 4)
                .stroke(rejection == nil ? Color.clear : theme.error)
                .padding(-4)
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

    private func numberField(_ title: String, _ setting: HerdrNumberSetting,
                             submit: @escaping () -> Void = {}) -> some View {
        HerdrNumberField(title: title, setting: setting,
                         value: integer(setting.section, setting.key, default: setting.fallback),
                         focus: $editedField, submit: submit)
    }

    private func textSizeControl(_ value: Binding<Double>, range: ClosedRange<Double>,
                                 default fallback: Double) -> some View {
        HStack(spacing: 10) {
            Slider(value: value, in: range, step: 1)
                .frame(width: typography.metric(220), alignment: .leading)
            Text("\(Int(value.wrappedValue)) pt")
                .font(.system(size: typography.body, design: .monospaced))
                .fixedSize()
                .frame(width: typography.metric(60), alignment: .leading)
            Button("Default") { value.wrappedValue = fallback }
                .disabled(value.wrappedValue == fallback)
        }
    }

    private func soundField(_ key: String, title: String, placeholder: String, kind: HerdrAlertKind?) -> some View {
        HStack(spacing: 6) {
            textField(title, prompt: placeholder, text: optionalString("ui.sound", key))
                .savesOnCommit("ui.sound.\(key)", focus: $editedField, model: localModel)
            // Always this Mac's file: the Notifications page belongs to the app.
            Button("Choose…") { chooseSound(key) }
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
            .onSubmit { model.submit(key) }
    }
}

/// A whole number with a stepper. Only a number Herdr accepts reaches the model: while the text
/// is not one, the value from before the edit stays and the field says what it takes.
private struct HerdrNumberField: View {
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    let title: String
    let setting: HerdrNumberSetting
    @Binding var value: Int
    let focus: FocusState<String?>.Binding
    let submit: () -> Void
    /// What is typed; nil shows the value.
    @State private var typed: String?
    /// The value when typing began.
    @State private var before: Int?

    private var text: Binding<String> {
        Binding(get: { typed ?? String(value) }, set: { entered in
            let start = before ?? value
            before = start
            typed = entered
            value = setting.value(of: entered) ?? start
        })
    }

    private var isAccepted: Bool { setting.value(of: typed ?? String(value)) != nil }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 4) {
                TextField(title, text: text, prompt: Text(String(setting.fallback)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: typography.metric(80))
                    .focused(focus, equals: setting.path)
                    .onSubmit {
                        submit()
                        settle()
                    }
                Stepper(title, onIncrement: { step(1) }, onDecrement: { step(-1) })
                    .labelsHidden()
            }
            if !isAccepted {
                Text(typed == nil ? setting.requirement : "\(setting.requirement) Kept \(value).")
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: focus.wrappedValue) { _, field in
            if field != setting.path { settle() }
        }
        // A newly read file replaces what was left in the field.
        .onChange(of: value) { _, value in
            if focus.wrappedValue != setting.path, let typed, setting.value(of: typed) != value {
                self.typed = nil
                before = nil
            }
        }
    }

    /// An accepted entry is the value now; one that is not stays to be corrected.
    private func settle() {
        guard isAccepted else { return }
        typed = nil
        before = nil
    }

    private func step(_ amount: Int) {
        value = setting.stepped(value, by: amount)
        typed = nil
        before = nil
        submit()
    }
}

/// A local event monitor that can be removed from the closure it runs, and again later.
private final class OneShotMonitor: @unchecked Sendable {
    var token: Any?

    func remove() {
        guard let token else { return }
        NSEvent.removeMonitor(token)
        self.token = nil
    }
}

/// Listens for the keys of the one binding being recorded.
@MainActor
final class HerdrShortcutRecorder: ObservableObject {
    /// The field being recorded.
    @Published private(set) var target: String?
    @Published private(set) var hint: String? {
        didSet { if let hint, hint != oldValue { announce(hint) } }
    }
    /// What VoiceOver is told as recording starts and as its hint changes.
    var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    private var recording: HerdrShortcutRecording?
    private var recorded: ((String) -> Void)?
    nonisolated(unsafe) private var monitor: Any?
    /// The field a click just ended, until that click is over: the click may be on its own button.
    private var clickStopped: String?
    nonisolated(unsafe) private var releaseMonitor: OneShotMonitor?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        releaseMonitor?.remove()
    }

    func isRecording(_ target: String) -> Bool { self.target == target }

    func start(_ target: String, recording: HerdrShortcutRecording, recorded: @escaping (String) -> Void) {
        stop()
        self.target = target
        self.recording = recording
        self.recorded = recorded
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
        announce("Recording. Press the keys. Esc cancels.")
    }

    /// The record button: it starts the recording, and ends the one it is already making.
    func toggle(_ target: String, recording: HerdrShortcutRecording, recorded: @escaping (String) -> Void) {
        if self.target == target || clickStopped == target {
            stop()
            return
        }
        start(target, recording: recording, recorded: recorded)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        recorded = nil
        if target != nil { target = nil }
        if hint != nil { hint = nil }
    }

    /// A click anywhere ends the recording. On its own button the click then also reaches the
    /// button, which must not start it again: the click is remembered until its mouse-up.
    func stopForClick() {
        clickStopped = target
        stop()
        releaseMonitor?.remove()
        // The monitor removes itself at the mouse-up, with no need for `self`: a click that also
        // closes Settings must not leave it installed.
        let monitor = OneShotMonitor()
        monitor.token = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self, monitor] event in
            monitor.remove()
            Task { @MainActor in self?.forgetClick() }
            return event
        }
        releaseMonitor = monitor
    }

    func forgetClick() {
        clickStopped = nil
        releaseMonitor?.remove()
        releaseMonitor = nil
    }

    /// Whether the event was a key for the binding, which nothing else may act on. A click
    /// elsewhere ends the recording.
    private func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            stopForClick()
            return false
        }
        guard var recording else { return false }
        guard !event.isARepeat else { return true }
        let step = recording.take(event)
        self.recording = recording
        switch step {
        case .recorded(let binding):
            let recorded = recorded
            stop()
            recorded?(binding)
        case .prefixed: hint = "Now press the key. Esc cancels."
        case .cancelled: stop()
        case .refused(let reason): hint = reason
        }
        return true
    }
}

private struct HerdrSettingsSidebarRow: View {
    let item: HerdrSettingsView.Category

    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Label(item.rawValue, systemImage: item.icon)
            .font(.system(size: typography.body))
            // White over the selection's fill, as the system draws it; dim text would not read there.
            .foregroundStyle(prominence == .increased ? Color.white : isEnabled ? theme.text : theme.dimText)
    }
}

/// SwiftUI can leave a sheet's window at a fixed size; this lets it be dragged larger, and keeps
/// it no smaller than its content as the text size changes.
private struct ResizableSheet: NSViewRepresentable {
    let minimumSize: CGSize

    func makeNSView(context: Context) -> ResizableSheetView { ResizableSheetView() }

    func updateNSView(_ view: ResizableSheetView, context: Context) {
        view.minimumSize = minimumSize
    }
}

private final class ResizableSheetView: NSView {
    var minimumSize = CGSize.zero {
        didSet { if minimumSize != oldValue { applyLater() } }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.styleMask.insert(.resizable)
        applyLater()
    }

    /// After SwiftUI's own update, which a window resize must not interrupt.
    private func applyLater() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.contentMinSize = self.minimumSize
            // A new minimum does not grow a window that is already smaller.
            let size = window.contentRect(forFrameRect: window.frame).size
            let grown = CGSize(width: max(size.width, self.minimumSize.width),
                               height: max(size.height, self.minimumSize.height))
            if grown != size { window.setContentSize(grown) }
        }
    }
}

/// Attached sheets can ignore native edge drags. Give Compare its own resize control.
private struct CompareResizeGrip: NSViewRepresentable {
    let tint: Color
    let minimumSize: CGSize

    func makeNSView(context: Context) -> CompareResizeGripView {
        let view = CompareResizeGripView()
        view.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
        view.toolTip = "Drag to resize"
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: CompareResizeGripView, context: Context) {
        view.contentTintColor = NSColor(tint)
        view.minimumSize = minimumSize
    }
}

private final class CompareResizeGripView: NSImageView {
    var minimumSize = CGSize.zero
    private var dragStart: (pointer: NSPoint, size: NSSize, maximum: NSSize)?

    override func resetCursorRects() {
        if #available(macOS 15.0, *) {
            addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all))
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let frame = window.frame
        var maximum = window.contentMaxSize
        if let visible = window.screen?.visibleFrame {
            // Leave the grip reachable above the Dock as the attached sheet grows down.
            let available = NSRect(x: 0, y: 0, width: visible.width, height: max(0, frame.maxY - visible.minY))
            let content = window.contentRect(forFrameRect: available).size
            maximum = NSSize(width: min(maximum.width, content.width), height: min(maximum.height, content.height))
        }
        dragStart = (window.convertPoint(toScreen: event.locationInWindow),
                     window.contentRect(forFrameRect: frame).size, maximum)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let dragStart else { return }
        let pointer = window.convertPoint(toScreen: event.locationInWindow)
        let width = dragStart.size.width + pointer.x - dragStart.pointer.x
        let height = dragStart.size.height + dragStart.pointer.y - pointer.y
        let size = NSSize(width: max(minimumSize.width, min(dragStart.maximum.width, width)),
                          height: max(minimumSize.height, min(dragStart.maximum.height, height)))
        window.setContentSize(size)
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }
}

/// The whole config.toml in the code editor, with line numbers. Its text view substitutes no
/// quotes or dashes and corrects no spelling.
private struct HerdrConfigEditor: View {
    @Binding var text: String
    let isEditable: Bool
    /// The line Herdr refused: the cursor goes there.
    let errorLine: Int?
    /// Changes with each refusal, so a repeated error scrolls back to its line.
    let failures: Int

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
        .onChange(of: failures) { _, _ in show(errorLine) }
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
    @Environment(\.woolooTypography) private var typography
    @AppStorage(DiffDisplayMode.storageKey) private var mode = DiffDisplayMode.unified
    @State private var patch: String?
    @State private var failure: String?

    private var minimumSize: CGSize {
        CGSize(width: typography.metric(700), height: typography.metric(420))
    }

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
                    Text("Compare config.toml").font(.system(size: typography.heading, weight: .semibold))
                    Text("File now → Your version · Read-only")
                        .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                    if let note = comparison.note {
                        Text(note).font(.system(size: typography.caption)).foregroundStyle(theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Picker("Display", selection: $mode) {
                    ForEach(DiffDisplayMode.allCases) { Text($0.rawValue).tag($0) }
                }.frame(width: typography.metric(170))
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
                Text("No differences.").font(.system(size: typography.body)).foregroundStyle(theme.subtext)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                Text(failure).font(.system(size: typography.body)).foregroundStyle(theme.error).padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            CompareResizeGrip(tint: theme.subtext, minimumSize: minimumSize)
                .frame(width: 24, height: 22)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        // Keep the header and diff readable, including at larger text sizes.
        .frame(minWidth: minimumSize.width, idealWidth: typography.metric(820), maxWidth: .infinity,
               minHeight: minimumSize.height, idealHeight: typography.metric(560), maxHeight: .infinity)
        .background(ResizableSheet(minimumSize: minimumSize))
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
