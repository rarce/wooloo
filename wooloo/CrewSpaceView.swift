import SwiftUI

struct CrewSpace: Identifiable {
    let id: String
    let label: String
    let root: String
    let context: String
    let backend: CoreSessionBackend
    var identity: [String] { [context, id, root] }

    func liveTerminals(crew: String) async throws -> [CoreTerminal] {
        try await BlockingWork.run {
            let records = try backend.connectedCrewSession().call("terminal.list",
                [:], as: CoreListResult.self).terminals
            return records.filter { terminal in
                terminal.crewID == crew
                    && !terminal.address.contains("/") && terminal.state == "live" && terminal.labels["crew.tab"] != nil
            }
        }
    }

    func read(_ operation: CrewOperation) async throws -> CrewReply {
        try await backend.crew(operation, root: root, space: id)
    }
}

/// The Space a crew runs in, by name, for the sheet to say and offer.
struct CrewOwner: Equatable {
    let id: String
    let label: String
}

/// A line under the sheet's body: an error is red with a mark, anything else is plain guidance.
struct CrewMessage: Equatable {
    let text: String
    var isError = false
}

struct CrewSpaceView: View {
    let space: CrewSpace
    var connected = true
    @State private var connectionGeneration = 0
    var previewOnOpen = false
    /// Does what the Bring Crew Up command does once the sheet has read the crew: shows its startup plan,
    /// or, with no crew yet, the setup assistant, which is the sheet's own page.
    var bringUpOnOpen = false
    var initialRole: String?
    let request: (CrewOperation, CrewDraft?, String?, String?) async throws -> CrewReply
    let focus: (String) -> Bool
    /// What the draft would start each role with; nil when it cannot say.
    var optionsPreview: (CrewDraft) async throws -> CrewOptionsPreview? = { _ in nil }
    /// The Space that holds a crew's claim, by the crew's id; nil when none does.
    var findOwner: (String) async -> CrewOwner? = { _ in nil }
    var goToSpace: (String) -> Void = { _ in }
    /// Starts the planned crew outside the sheet, which then closes.
    /// The second value is the fingerprint of the Claude options the person confirmed, if any.
    /// The third value is the roles the person chose to start a new conversation for.
    var startCrew: (CrewReply, String?, Set<String>) -> Void = { _, _, _ in }
    /// The plan with some roles started on a new conversation, over their recorded one: the manifest's
    /// revision and those roles. Nil when it cannot, and then the plan offers no choice.
    var requestFresh: ((String?, Set<String>) async throws -> CrewReply)?
    /// Another start in this window is still running.
    var startBusy = false
    /// Shows the window's Connections, for a Space that is not connected.
    var showConnections: () -> Void = {}
    /// What the setup assistant reads and writes; tests replace it.
    var setupServices: CrewSetupServices = .live

    @Environment(\.dismiss) private var dismiss
    @State private var manifest: CrewReply?
    @State private var saved: CrewDraft?
    @State private var draft: CrewDraft?
    @FocusState private var nameFocused: Bool
    @State private var selected: UUID?
    @State private var rolePage: RolePage = .instructions
    @State private var draftPreview: CrewOptionsPreview?
    @State private var draftPreviewProblem: String?
    @State private var preview: CrewReply?
    /// The person ticked the confirmation of this plan's Claude options.
    @State private var confirmedOptions = false
    /// The roles the person chose to start a new conversation for: this plan's, never kept.
    @State private var freshRoles: Set<String> = []
    @State private var manualSetup = false
    @State private var skill: CrewReply.Skill?
    @State private var skillInstalls = 0
    @State private var busy = false
    @State private var message: CrewMessage?
    @State private var owner: CrewOwner?
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @State private var confirmation: DiscardAction?
    @State private var removedRole: (role: CrewDraft.Role, index: Int, wasWriter: Bool)?

    private enum DiscardAction { case reload, close, connections }
    private enum RolePage: Hashable { case instructions, options }
    /// The selection of the crew's own page, which is no role.
    private static let defaultsID = UUID(uuidString: "00000000-0000-0000-0000-00000000C0DE")!
    private var showsDefaults: Bool { selected == Self.defaultsID }
    private var showsSetupAssistant: Bool { manifest?.exists == false && !manualSetup && connected }
    /// The options file cannot be edited while it has errors; its options are then shown, not changed.
    private var siblingEditable: Bool { manifest?.editable?.siblingProblem == nil }
    /// What the preview of the draft depends on, so that it is made again only when that changes.
    private struct PreviewKey: Equatable {
        let draft: CrewDraft?
        let wanted: Bool
        /// Counts the installs of the skill, which a role in a worktree is given the checkout for.
        let skillInstalls: Int
    }
    private var previewKey: PreviewKey {
        PreviewKey(draft: draft, wanted: editable && draft?.editsFields == true
                   && (showsDefaults || (roleIndex != nil && rolePage == .options)), skillInstalls: skillInstalls)
    }
    private var dirty: Bool { draft != saved }
    /// Whether the footer offers Save: changes to keep, or a crew still to create.
    private var offersSave: Bool { dirty || (manifest?.exists == false && manualSetup) || manifest?.editable?.unfinished == true }
    private var editable: Bool { manifest?.supported == true }
    /// What the footer says above Save, one thing at a time: what stops the save, a save left unfinished, or,
    /// for an existing crew and a change its save checks, the limit of that check
    /// (it sees only the sessions in wooloo's state directory).
    private var footerNote: (text: String, style: NoteStyle)? {
        guard connected, editable, offersSave else { return nil }
        if let blocker = draft?.saveBlocker { return (blocker, .error) }
        if !dirty, manifest?.editable?.unfinished == true {
            return ("A save was left unfinished: check crew.toml and wooloo-crew.toml, then save to clear it.", .warning)
        }
        if CrewManifestTransition.showsStateLimit(exists: manifest?.exists == true, draft: draft, saved: saved) {
            return (CrewManifestTransition.stateLimit, .secondary)
        }
        return nil
    }
    private enum NoteStyle { case error, warning, secondary }
    /// Whether ⌘S saves now: the same conditions as the footer's Save.
    private var canSave: Bool { connected && editable && offersSave && draft?.saveBlocker == nil && !busy }
    /// The crew runs in another Space: starting it from here would be refused.
    private var ownedElsewhere: CrewOwner? { owner.flatMap { $0.id == space.id ? nil : $0 } }
    private var roleIndex: Int? { draft?.roles.firstIndex(where: { $0.id == selected }) }
    private let minimumSize = CGSize(width: 700, height: 480)
    /// Large enough for a role's options and their preview without scrolling much.
    private let idealSize = CGSize(width: 860, height: 600)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text(preview != nil ? "Startup Plan" : manifest?.exists == false ? "Set Up Crew" : "Manage Crew")
                        .font(.system(size: typography.title, weight: .semibold))
                    Text(space.label).foregroundStyle(theme.subtext).lineLimit(1)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if preview == nil {
                    Button("Reload", systemImage: "arrow.clockwise") { discard(.reload) }
                        .labelStyle(.iconOnly)
                        .keyboardShortcut("r", modifiers: .command)
                        .help("Reload manifest (⌘R)")
                }
            }.padding()
            Divider()
            if let manifest, let draft {
                if let preview {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if let summary = CrewPlanWords.summary(preview.actions, roles: preview.roles.map(\.name)) {
                                Text(summary).textSelection(.enabled)
                            } else if preview.actions.isEmpty {
                                Text(CrewPlanWords.emptyPlan).foregroundStyle(theme.subtext)
                            }
                            if !preview.actions.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    groupHeading("Role actions")
                                    ForEach(preview.actions, id: \.role) { action in
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack {
                                                Text(CrewPlanWords.isBoard(action, roles: preview.roles.map(\.name)) ? "Board" : action.role)
                                                Spacer()
                                                Text(CrewPlanWords.verb(action.action)).foregroundStyle(theme.subtext)
                                            }
                                            .accessibilityElement(children: .combine)
                                            if requestFresh != nil,
                                               CrewPlanWords.canStartFresh(action, roles: preview.roles.map(\.name), chosen: freshRoles) {
                                                Toggle("Start a new conversation", isOn: freshBinding(action.role))
                                                    .toggleStyle(.checkbox)
                                                    .font(.system(size: typography.secondary))
                                                    .disabled(busy)
                                                if freshRoles.contains(action.role) {
                                                    Text(CrewPlanWords.freshNote)
                                                        .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            if preview.steps?.isEmpty == false {
                                Divider()
                                VStack(alignment: .leading, spacing: 8) {
                                    groupHeading("Checkout steps")
                                    ForEach(preview.steps ?? [], id: \.self) {
                                        Text($0).font(.system(size: typography.caption)).textSelection(.enabled)
                                    }
                                    Label(CrewSetupWords.trustNote, systemImage: "lock.shield")
                                        .font(.system(size: typography.secondary)).foregroundStyle(theme.subtext)
                                }
                            }
                            if !preview.warnings.isEmpty {
                                Divider()
                                VStack(alignment: .leading, spacing: 8) {
                                    groupHeading("Warnings")
                                    ForEach(preview.warnings, id: \.self) {
                                        Label($0, systemImage: "exclamationmark.triangle")
                                            .foregroundStyle(theme.warningText)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                            if let claude = preview.claude {
                                Divider()
                                VStack(alignment: .leading, spacing: 8) {
                                    claudeOptions(claude)
                                }
                            }
                            if !preview.instances.isEmpty {
                                Divider()
                                VStack(alignment: .leading, spacing: 8) {
                                    groupHeading("Terminals")
                                    let openTitles = CrewTerminalNames.openTitles(roles: preview.instances.map(\.role))
                                    ForEach(Array(zip(preview.instances, openTitles)), id: \.0.address) { instance, title in
                                        Button(title, systemImage: "terminal") {
                                            if focus(instance.address) { dismiss() } else { message = CrewMessage(text: "Terminal is unavailable. Preview again.", isError: true) }
                                        }
                                    }
                                }
                            }
                        }.padding().frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if manifest.exists == false && !manualSetup && connected {
                    CrewSetupAssistantView(root: manifest.root, services: setupServices,
                                           created: { created($0, preview: $1) },
                                           appeared: { Task { @MainActor in await run(.inspect) } },
                                           defineManually: { manualSetup = true },
                                           onClose: { discard(.close) },
                                           minimumSheetSize: minimumSize)
                } else if manifest.exists == false && !manualSetup {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Configure and start a crew", systemImage: "person.3")
                            .font(.system(size: typography.heading, weight: .semibold))
                        // The assistant is on this page when the Space is connected.
                        Text("Reconnect to this Space to set up a crew here: choose a workflow, review the roles and checkout settings, then create it. Or define the roles by hand.")
                        // Information, not a choice: the assistant itself asks which one.
                        Text("The assistant offers:").foregroundStyle(theme.subtext)
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach([("Solo", ["dev"]), ("Review", ["lead", "dev", "reviewer"]),
                                     ("Parallel", ["lead", "dev-a", "dev-b", "reviewer"]),
                                     ("Research", ["lead", "research-a", "research-b"])], id: \.0) { workflow, roles in
                                Text("• \(workflow): \(roles.joined(separator: ", "))")
                                    .font(.system(size: typography.secondary))
                                    .dimForeground()
                            }
                        }
                        .padding(.leading, 12)
                        Spacer()
                        Button("Define Roles Manually…") { manualSetup = true }
                    }.padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            List(selection: $selected) {
                                if editable && draft.editsFields {
                                    Section("Crew") {
                                        Label("Crew defaults", systemImage: "slider.horizontal.3").tag(Self.defaultsID)
                                    }
                                }
                                Section {
                                    ForEach(draft.roles) { role in
                                        HStack {
                                            Image(systemName: CrewRoleSymbol.name(for: role.name)).accessibilityHidden(true)
                                            Text(role.name.isEmpty ? "Unnamed role" : role.name)
                                            Spacer()
                                            if draft.nameProblem(for: role.id) != nil {
                                                Image(systemName: "exclamationmark.triangle")
                                                    .foregroundStyle(theme.errorText)
                                                    .help(draft.nameProblem(for: role.id) ?? "")
                                                    .accessibilityLabel(draft.nameProblem(for: role.id) ?? "Needs a name")
                                            }
                                            if draft.writer == role.id {
                                                Text("Board writer").font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                                            }
                                        }.tag(role.id)
                                    }
                                    .onMove(perform: editable ? { self.draft?.moveRoles(fromOffsets: $0, toOffset: $1) } : nil)
                                } header: {
                                    HStack {
                                        Text("Roles")
                                        Spacer()
                                        Text(draft.roles.count.formatted()).monospacedDigit()
                                    }
                                }
                            }.listStyle(.sidebar)
                            if editable {
                                Divider()
                                HStack(spacing: 4) {
                                    Button("Add Role", systemImage: "plus") { addRole() }.help("Add role")
                                        .frame(minWidth: 22, minHeight: 22).contentShape(Rectangle())
                                    Button("Remove Definition", systemImage: "minus") { removeRole() }.disabled(roleIndex == nil)
                                        .help("Remove this role from the crew definition")
                                        .frame(minWidth: 22, minHeight: 22).contentShape(Rectangle())
                                    Spacer()
                                    Button("Move Up", systemImage: "chevron.up") { move(-1) }.disabled((roleIndex ?? 0) == 0).help("Move role up")
                                        .frame(minWidth: 22, minHeight: 22).contentShape(Rectangle())
                                    Button("Move Down", systemImage: "chevron.down") { move(1) }
                                        .disabled(roleIndex == nil || roleIndex == draft.roles.count - 1).help("Move role down")
                                        .frame(minWidth: 22, minHeight: 22).contentShape(Rectangle())
                                }.labelStyle(.iconOnly).buttonStyle(.borderless).padding(.horizontal, 10).padding(.vertical, 8)
                            }
                        }.frame(width: typography.metric(200))
                        Divider()
                        // The editor fills what the sheet has; a read-only role scrolls.
                        if editable && roleIndex != nil && (rolePage == .instructions || !draft.editsFields) {
                            detail(manifest: manifest, draft: draft)
                                .padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        } else {
                            ScrollView {
                                detail(manifest: manifest, draft: draft)
                                    .padding().frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            } else {
                Spacer()
                if busy { ProgressView("Reading crew…") }
                Spacer()
            }
            if !connected {
                SidebarNoticeView(message: "Reconnect to this Space to save or start. Your role edits are preserved.",
                                  actionTitle: "Connections…", action: { discard(.connections) }, inset: 16)
            }
            if let ownedElsewhere {
                HStack {
                    Label("This crew runs in Space “\(ownedElsewhere.label)”.", systemImage: "info.circle")
                    Button("Go to Space") {
                        goToSpace(ownedElsewhere.id)
                        dismiss()
                    }
                }
                .font(.system(size: typography.secondary)).padding(.horizontal)
            }
            if let message {
                Label(message.text, systemImage: message.isError ? "exclamationmark.triangle" : "info.circle")
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(message.isError ? theme.errorText : theme.subtext)
                    .textSelection(.enabled).padding(.horizontal)
            }
            if let removedRole, preview == nil, !showsSetupAssistant {
                HStack(spacing: 8) {
                    Label("Removed role “\(removedRole.role.name.isEmpty ? "Unnamed role" : removedRole.role.name)”",
                          systemImage: "arrow.uturn.backward")
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(theme.subtext)
                    Button("Undo") { undoRemoveRole() }
                        .buttonStyle(.link)
                        .font(.system(size: typography.secondary))
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 4)
            }
            if let note = footerNote {
                // The whole width, wrapped: beside the buttons it was cut short at the sheet's default width.
                Text(note.text)
                    .font(.system(size: typography.caption))
                    .foregroundStyle(note.style == .error ? theme.errorText : note.style == .warning ? theme.warningText : theme.subtext)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.horizontal).padding(.vertical, 4)
            }
            if !showsSetupAssistant {
                Divider()
                HStack {
                    if preview != nil {
                        Button("Back to Roles", systemImage: "chevron.left") { preview = nil }
                    } else if dirty {
                        HStack(spacing: 5) {
                            Circle().fill(theme.warning).frame(width: 5, height: 5).accessibilityHidden(true)
                            Text("Unsaved changes")
                        }
                        .font(.system(size: typography.caption))
                        .accessibilityElement(children: .combine)
                    }
                    let rootPath = manifest?.root ?? space.root
                    HStack(spacing: 4) {
                        Text(rootPath).textSelection(.enabled).font(.system(size: typography.caption)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(theme.subtext).help(rootPath)
                        Button {
                            AppActions.copy(rootPath)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: typography.caption))
                                .foregroundStyle(theme.subtext)
                        }
                        .buttonStyle(.borderless)
                        .help("Copy project path")
                        .accessibilityLabel("Copy project path")
                    }
                    Spacer()
                    Button("Done") { discard(.close) }.keyboardShortcut(.cancelAction)
                    if connected && editable {
                        if offersSave {
                            let blocker = draft?.saveBlocker
                            Button(manifest?.exists == false ? "Create Crew" : "Save Changes") { perform(.save) }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                                .disabled(blocker != nil)
                                .help(blocker ?? "")
                        } else if let plan = preview {
                            Button("Refresh Plan") { perform(.plan) }
                                .disabled(ownedElsewhere != nil)
                                .keyboardShortcut("r", modifiers: .command)
                                .help("Refresh plan (⌘R)")
                            if plan.preview != nil {
                                if let title = CrewPlanWords.startTitle(plan.actions, roles: plan.roles.map(\.name)) {
                                    Button(title) {
                                        startCrew(plan, confirmedOptions ? plan.claude?.fingerprint : nil, freshRoles)
                                        dismiss()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .keyboardShortcut(.defaultAction)
                                    .disabled(ownedElsewhere != nil || startBusy || (plan.claude?.needsConfirmation == true && !confirmedOptions))
                                    .help(plan.claude?.needsConfirmation == true && !confirmedOptions
                                          ? "Confirm the Claude options first." : startHelp)
                                } else {
                                    Text(CrewPlanWords.idleNote(plan.actions)).foregroundStyle(theme.subtext)
                                }
                            }
                        } else if manifest?.exists == true {
                            Button("Crew Skill…") { perform(.skill) }
                            Button("Start Crew…") { perform(.plan) }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                                .disabled(ownedElsewhere != nil || startBusy)
                                .help(startHelp)
                        }
                    }
                }
                .padding()
                .padding(.trailing, 10)
                .overlay(alignment: .bottomTrailing) {
                    SheetResizeGrip(tint: theme.subtext, minimumSize: minimumSize)
                        .frame(width: 24, height: 22)
                }
            }
        }
        .font(.system(size: typography.body))
        .foregroundStyle(theme.text)
        .tint(theme.accent)
        .frame(minWidth: minimumSize.width, idealWidth: idealSize.width, maxWidth: .infinity,
               minHeight: minimumSize.height, idealHeight: idealSize.height, maxHeight: .infinity)
        .background(theme.contentBackground)
        .background(ResizableSheet(minimumSize: minimumSize, initialSize: idealSize))
        .preferredColorScheme(theme.colorScheme)
        .disabled(busy)
        // After `.disabled(busy)`, which would otherwise turn the key off while the sheet reads or
        // saves, and outside the footer, which exists only when the crew can be edited.
        // `connected` is a plain property, not state: the key's closure reads the copy of the
        // view it was made with, so it is made again when the connection changes.
        .background { saveKey(saves: { canSave }).id(connected) }
        .interactiveDismissDisabled(dirty || busy)
        .task {
            await run(.inspect)
            if let initialRole { selected = draft?.roles.first { $0.name == initialRole }?.id ?? selected }
            if previewOnOpen && editable && manifest?.exists == true && ownedElsewhere == nil { await run(.plan) }
            // Bring Crew Up is Start Crew…; with no crew the assistant is already the sheet's page, and a crew
            // wooloo can't edit shows why.
            else if bringUpOnOpen && editable && manifest?.exists == true && ownedElsewhere == nil { await run(.plan) }
        }
        .sheet(isPresented: Binding(get: { skill != nil }, set: { if !$0 { skill = nil } })) {
            if let skill {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Install the /wooloo-crew Skill").font(.system(size: typography.title, weight: .semibold))
                    Text("Installs in the main checkout. On launch, Claude roles in linked worktrees receive the main checkout as an additional working directory.")
                    if skill.existing == skill.template {
                        Label("Installed and up to date", systemImage: "checkmark.circle")
                    } else {
                        groupHeading(skill.existing == nil ? "New skill" : "Changes to the installed skill")
                        ScrollView([.horizontal, .vertical]) {
                            // One Text, so the whole diff selects and copies as one.
                            Text(diffText(Self.skillDiffLines(skill)))
                            .font(.system(size: typography.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Close") { self.skill = nil }.keyboardShortcut(.cancelAction)
                        if skill.existing != skill.template {
                            if skill.existing == nil {
                                Button("Install") { perform(.installSkill) }.keyboardShortcut(.defaultAction)
                            } else {
                                // It overwrites the project's own copy.
                                Button("Replace Installed Skill", role: .destructive) { perform(.installSkill) }
                                    .keyboardShortcut(.defaultAction)
                            }
                        }
                    }
                }.padding().frame(width: 640, height: 420)
                    .font(.system(size: typography.body))
                    .foregroundStyle(theme.text)
                    .tint(theme.accent)
                    .background(theme.contentBackground)
                    .preferredColorScheme(theme.colorScheme)
                    .disabled(busy)
                    // A sheet of its own, so it takes ⌘S itself: it has nothing to save.
                    .background { saveKey(saves: { false }) }
            }
        }
        .task(id: previewKey) { await refreshPreview() }
        .onChange(of: preview?.preview) { confirmedOptions = false }
        .onChange(of: preview == nil) { _, none in if none { freshRoles = [] } }
        .onChange(of: connected) { _, online in
            connectionGeneration += 1
            preview = nil
            skill = nil
            if online && manifest == nil && !busy { perform(.inspect) }
        }
        .alert("Discard unsaved role changes?", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { action in
            Button("Cancel", role: .cancel) {}
            Button("Discard Changes", role: .destructive) {
                proceed(action)
            }
        }
    }

    private var startHelp: String {
        if let ownedElsewhere { return "This crew runs in Space “\(ownedElsewhere.label)”." }
        return startBusy ? "Another crew is starting." : ""
    }

    /// A role's page: name, facts, workers and instructions. Editable, its instructions fill the page.
    @ViewBuilder private func detail(manifest: CrewReply, draft: CrewDraft) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let topology = manifest.topology {
                Text([topology, manifest.memory.map { $0 + " memory" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: typography.secondary, weight: .medium))
            }
            if let reason = manifest.readOnlyReason {
                Label(reason, systemImage: "eye").foregroundStyle(theme.subtext)
            }
            if let roleIndex {
                let role = draft.roles[roleIndex]
                fieldTitle("Role name")
                if editable {
                    TextField("Role name", text: field(\.name, id: role.id))
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                    if let problem = draft.nameProblem(for: role.id) {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.system(size: typography.secondary))
                            .foregroundStyle(theme.errorText)
                    }
                } else { Label(role.name, systemImage: CrewRoleSymbol.name(for: role.name)).textSelection(.enabled) }
                if let facts = manifest.roles.first(where: { $0.name == role.original }) {
                    Text([facts.agent, facts.model, facts.effort, facts.checkout].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: typography.secondary)).foregroundStyle(theme.subtext).textSelection(.enabled)
                }
                if manifest.topology == "Tree" {
                    let workers = manifest.workerNames(for: role.prompt)
                    if !workers.isEmpty {
                        fieldTitle("Native workers")
                        let list = VStack(alignment: .leading, spacing: 2) {
                            ForEach(workers, id: \.self) { name in
                                Label(name, systemImage: CrewRoleSymbol.name(for: name))
                            }
                        }
                        if editable {
                            ScrollView { list.frame(maxWidth: .infinity, alignment: .leading) }
                                .frame(maxHeight: min(88, CGFloat(workers.count) * typography.metric(18)))
                        } else { list }
                    }
                }
                if editable && draft.editsFields {
                    Picker("Page", selection: $rolePage) {
                        Text("Instructions").tag(RolePage.instructions)
                        Text("Options").tag(RolePage.options)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260, alignment: .leading)
                }
                if editable && draft.editsFields && rolePage == .options {
                    siblingNotice
                    CrewRoleOptionsPage(role: roleBinding(role), defaults: draft.defaults, crewStartMessage: draft.startMessage,
                                        modelConflict: draft.modelConflict(for: role),
                                        siblingEditable: siblingEditable, siblingProblem: manifest.editable?.siblingProblem,
                                        preview: draftPreview, previewProblem: draftPreviewProblem)
                        .id(role.id)
                } else {
                    fieldTitle("Instructions")
                    if editable {
                        Text("Variables: {{NAME}}, {{REPO}}, {{STATUS}}, {{SCHEMA}}")
                            .font(.system(size: typography.caption))
                            .foregroundStyle(theme.subtext)
                        TextEditor(text: field(\.prompt, id: role.id))
                            .font(.system(size: typography.body))
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .frame(minHeight: 84, maxHeight: .infinity)
                            .background(theme.fieldBackground, in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(theme.text.opacity(0.14)))
                    } else { Text(role.prompt).textSelection(.enabled) }
                    if draft.writer == role.id {
                        Label("Updates the shared board", systemImage: "list.clipboard")
                    } else if editable {
                        Button("Make Board Writer") { self.draft?.writer = role.id }
                    }
                }
            } else if showsDefaults, let binding = Binding($draft) {
                siblingNotice
                CrewDefaultsPage(draft: binding, siblingEditable: siblingEditable,
                                 siblingProblem: manifest.editable?.siblingProblem, preview: draftPreview,
                                 previewProblem: draftPreviewProblem)
            } else {
                Text(draft.roles.isEmpty ? "Add a role to configure this crew." : "Select a role to view its instructions.")
                    .foregroundStyle(theme.subtext)
            }
        }
    }

    /// The Claude options each role starts with and where they come from; those that relax what
    /// Claude may do are marked, and a start waits for the person to confirm them.
    @ViewBuilder
    private func claudeOptions(_ claude: CrewClaudeSummary) -> some View {
        groupHeading("Claude options")
        ForEach(claude.roles, id: \.name) { role in
            VStack(alignment: .leading, spacing: 2) {
                Text(role.name).font(.system(size: typography.emphasis, weight: .semibold))
                ForEach(role.options, id: \.key) { option in
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if option.sensitive != nil {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warningText)
                                    .accessibilityLabel("Needs confirmation")
                            }
                            Text("\(option.title): \(option.valueText)").textSelection(.enabled)
                            Text("(\(option.originText))").foregroundStyle(theme.subtext)
                        }
                        if let reason = option.sensitive {
                            Text(reason).font(.system(size: typography.caption)).foregroundStyle(theme.warningText)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if let cutOff = CrewOptionsText.crewToolsWarning(role) {
                    Label(cutOff, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: typography.caption)).foregroundStyle(theme.warningText)
                }
            }
        }
        if claude.needsConfirmation {
            Toggle("I reviewed these options and allow this crew to start with them", isOn: $confirmedOptions)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.warningText.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.warningText.opacity(0.3)))
        } else if claude.hasSensitive {
            Text("You confirmed these options on this Mac.").foregroundStyle(theme.subtext)
        }
    }

    /// Why the options file cannot be edited, when it cannot.
    @ViewBuilder private var siblingNotice: some View {
        if let problem = manifest?.editable?.siblingProblem {
            Label("\(problem). Fix it by hand to edit these options; their values are shown as the file has them.",
                  systemImage: "exclamationmark.triangle")
                .font(.system(size: typography.secondary)).foregroundStyle(theme.errorText)
        }
    }

    private func roleBinding(_ role: CrewDraft.Role) -> Binding<CrewDraft.Role> {
        Binding(get: { draft?.roles.first(where: { $0.id == role.id }) ?? role }, set: { value in
            guard let i = draft?.roles.firstIndex(where: { $0.id == role.id }) else { return }
            draft?.roles[i] = value
        })
    }

    @MainActor private func refreshPreview() async {
        guard previewKey.wanted, let draft else {
            draftPreview = nil
            draftPreviewProblem = nil
            return
        }
        // Typing is not a request each key.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            let result = try await optionsPreview(draft)
            guard !Task.isCancelled else { return }
            draftPreview = result
            draftPreviewProblem = nil
        } catch is CancellationError {
            return
        } catch {
            draftPreview = nil
            draftPreviewProblem = error.localizedDescription
        }
    }

    private func groupHeading(_ title: String) -> some View {
        Text(title).font(.system(size: typography.heading, weight: .semibold))
    }

    private func fieldTitle(_ title: String) -> some View {
        Text(title).font(.system(size: typography.emphasis, weight: .semibold))
    }

    /// The diff's lines as coloured runs of one string: added, removed, and the rest as the text is.
    private func diffText(_ lines: [SkillDiffLine]) -> AttributedString {
        var result = AttributedString()
        for (index, line) in lines.enumerated() {
            var piece = AttributedString(line.text + (index < lines.count - 1 ? "\n" : ""))
            switch line.kind {
            case .added: piece.foregroundColor = theme.diffAdded
            case .removed: piece.foregroundColor = theme.diffRemoved
            case .unchanged: break
            }
            result += piece
        }
        return result
    }

    struct SkillDiffLine: Equatable {
        enum Kind: Equatable { case added, removed, unchanged }
        let kind: Kind
        let text: String
    }

    static func skillDiff(_ skill: CrewReply.Skill) -> String {
        skillDiffLines(skill).map(\.text).joined(separator: "\n")
    }

    /// The installed skill against the one wooloo ships, a line each, marked "+"/"-" so the colour is not the only cue.
    static func skillDiffLines(_ skill: CrewReply.Skill) -> [SkillDiffLine] {
        let before = (skill.existing ?? "").components(separatedBy: "\n")
        let after = skill.template.components(separatedBy: "\n")
        guard skill.existing != nil else {
            return after.map { SkillDiffLine(kind: .unchanged, text: $0) }
        }
        let diff = after.difference(from: before)
        var removed = Set<Int>(), added = Set<Int>()
        for change in diff {
            switch change {
            case let .remove(index, _, _): removed.insert(index)
            case let .insert(index, _, _): added.insert(index)
            }
        }
        var i = 0, j = 0, lines = [SkillDiffLine]()
        while i < before.count || j < after.count {
            if removed.contains(i) { lines.append(SkillDiffLine(kind: .removed, text: "- " + before[i])); i += 1 }
            else if added.contains(j) { lines.append(SkillDiffLine(kind: .added, text: "+ " + after[j])); j += 1 }
            else { lines.append(SkillDiffLine(kind: .unchanged, text: "  " + after[j])); i += 1; j += 1 }
        }
        return lines
    }

    private func discard(_ action: DiscardAction) {
        if dirty { confirmation = action } else { proceed(action) }
    }

    private func proceed(_ action: DiscardAction) {
        switch action {
        case .reload: perform(.inspect)
        case .close: dismiss()
        case .connections:
            showConnections()
            dismiss()
        }
    }

    private func field(_ key: WritableKeyPath<CrewDraft.Role, String>, id: UUID) -> Binding<String> {
        Binding(get: { draft?.roles.first(where: { $0.id == id })?[keyPath: key] ?? "" }, set: { value in
            guard let i = draft?.roles.firstIndex(where: { $0.id == id }) else { return }
            draft?.roles[i][keyPath: key] = value
        })
    }

    private func addRole() {
        removedRole = nil
        let role = CrewDraft.Role(name: "", prompt: "")
        draft?.roles.append(role)
        selected = role.id
        nameFocused = true
        if draft?.writer == nil { draft?.writer = role.id }
    }

    private func removeRole() {
        guard let i = roleIndex, let removed = draft?.roles.remove(at: i) else { return }
        let wasWriter = draft?.writer == removed.id
        removedRole = (role: removed, index: i, wasWriter: wasWriter)
        if wasWriter { let next = draft?.roles.first?.id; draft?.writer = next }
        if let roles = draft?.roles { selected = roles.isEmpty ? nil : roles[min(i, roles.count - 1)].id }
    }

    private func undoRemoveRole() {
        guard let snapshot = removedRole else { return }
        let insertionIndex = min(snapshot.index, draft?.roles.count ?? 0)
        draft?.roles.insert(snapshot.role, at: insertionIndex)
        if snapshot.wasWriter || draft?.writer == nil {
            draft?.writer = snapshot.role.id
        }
        selected = snapshot.role.id
        removedRole = nil
    }

    private func move(_ delta: Int) {
        guard let i = roleIndex, draft?.roles.indices.contains(i + delta) == true else { return }
        draft?.roles.swapAt(i, i + delta)
    }

    /// The crew exists: read it again, and go on to its plan when asked. What the assistant could not do
    /// beside creating it (the `.gitignore`) is said after, since reading clears the message.
    private func created(_ result: CrewSetupWriter.Created, preview wantsPlan: Bool) {
        Task { @MainActor in
            await run(.inspect)
            if wantsPlan, manifest?.exists == true, manifest?.supported == true { await run(.plan) }
            let note = CrewSetupWords.outcome(of: result, after: message.map { ($0.text, $0.isError) })
            message = CrewMessage(text: note.text, isError: note.isError)
        }
    }

    /// ⌘S belongs to this sheet in every state: a missing or disabled shortcut lets the key fall
    /// through to the menu's Save, which saves the document behind the sheet. It saves when there
    /// is something to save, else it only beeps. `saves` is asked at the key press: a value taken
    /// when the view was built can be stale, since the hidden button keeps its first action.
    private func saveKey(saves: @escaping () -> Bool) -> some View {
        Button("Save") { if saves() { perform(.save) } else { NSSound.beep() } }
            .keyboardShortcut("s", modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }

    private func perform(_ operation: CrewOperation) { Task { await run(operation) } }

    /// Ticking a role's choice asks for the plan again with it: nothing changes until Start.
    private func freshBinding(_ role: String) -> Binding<Bool> {
        Binding(get: { freshRoles.contains(role) }, set: { on in
            if on { freshRoles.insert(role) } else { freshRoles.remove(role) }
            perform(.plan)
        })
    }

    @MainActor private func run(_ operation: CrewOperation) async {
        guard connected, !busy else { return }
        let generation = connectionGeneration
        busy = true
        message = nil
        defer { busy = false }
        do {
            let result: CrewReply
            if operation == .plan, !freshRoles.isEmpty, let requestFresh {
                result = try await requestFresh(manifest?.revision, freshRoles)
            } else {
                result = try await request(operation, operation == .save ? draft : nil, operation == .installSkill ? skill?.revision : manifest?.revision, preview?.preview)
            }
            try Task.checkCancellation()
            guard generation == connectionGeneration else { return }
            if operation == .skill || operation == .installSkill {
                if operation == .installSkill { skillInstalls += 1 }
                skill = result.skill
                preview = nil
            } else if operation == .inspect || operation == .save {
                removedRole = nil
                let selectedName = roleIndex.flatMap { draft?.roles[$0].name }
                let newDraft = CrewDraft(reply: result)
                draft = newDraft
                saved = newDraft
                manifest = result
                let onDefaults = showsDefaults && newDraft.editsFields
                selected = onDefaults ? Self.defaultsID : (newDraft.roles.first { $0.name == selectedName }?.id ?? newDraft.roles.first?.id)
                preview = nil
                let found = result.exists == true ? await findOwner(result.crew) : nil
                guard generation == connectionGeneration else { return }
                owner = found
                if operation == .save, !result.warnings.isEmpty { message = CrewMessage(text: result.warnings.joined(separator: "\n")) }
            } else if result.revision != manifest?.revision {
                preview = nil
                message = CrewMessage(text: "The manifest changed. Reload to see the current roles.")
            } else {
                preview = result
                // Only a role that still resumes, or is started fresh, keeps its choice.
                let names = result.roles.map(\.name)
                freshRoles = freshRoles.filter { role in
                    result.actions.contains { $0.role == role && CrewPlanWords.canStartFresh($0, roles: names, chosen: freshRoles) }
                }
            }
        } catch {
            skill = nil
            preview = nil
            message = CrewMessage(text: error.localizedDescription, isError: true)
        }
    }
}

struct CrewRosterPanel: View {
    let space: CrewSpace?
    let unavailable: String
    let editing: Bool
    var showsBoardTab = false
    @ObservedObject var boardModel: CrewBoardModel
    @ObservedObject var start: CrewStartModel
    /// Restarts of roles to apply a Claude update (#504); `restartRoles` asks for one.
    @ObservedObject var restart: CrewRestartModel
    var restartRoles: ([String]) -> Void = { _ in }
    let manage: (Bool, String?) -> Void
    let focus: (String) -> Bool
    /// Opens the crew board (switches to inline Board tab when active, or opens the sheet).
    var board: () -> Void = {}
    /// Always opens the full Crew Board sheet (used by the `⋯` menu).
    var fullBoard: (() -> Void)? = nil
    /// Agent states by terminal address, which follow Herdr's events; a pane id is the address on Core.
    var agentStates: [String: AgentState] = [:]
    var activePaneID: String? = nil
    @State private var missingTerminal: String?
    @State private var manifest: CrewReply?
    @State private var terminals: [CoreTerminal] = []
    @State private var problem: String?
    @State private var retry = 0
    /// The installed Claude, read again at most every five minutes.
    @State private var installedClaude: CrewClaudeAvailability.Version?
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        let current = space != nil && boardModel.identity == space?.identity
        return VStack(alignment: .leading, spacing: 3) {
            if let space {
                HStack(spacing: 4) {
                    Text(space.label)
                        .font(.system(size: typography.secondary, weight: .semibold))
                        .foregroundStyle(theme.subtext)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    // With no crew yet, the link below is the one thing to do.
                    if let manifest, manifest.exists != false { actionsMenu(manifest) }
                }
                .padding(.leading, 8)
                if let run = start.run, run.identity == space.identity {
                    startProgress(run)
                } else if let outcome = start.outcome, outcome.identity == space.identity {
                    startOutcome(outcome)
                }
                if let run = restart.run, run.identity == space.identity {
                    restartProgress(run)
                } else if let outcome = restart.outcome, outcome.identity == space.identity {
                    restartOutcome(outcome)
                }
                if let manifest {
                    if manifest.exists == false {
                        note("Create a crew to define roles for this Space.")
                        Button(CrewRosterAction.setUp.title) { manage(false, nil) }
                            .buttonStyle(.link)
                            .font(.system(size: typography.secondary))
                            .padding(.horizontal, 8)
                    } else {
                        let content = current ? boardModel.board?.content : nil
                        let decisions = CrewRoster.decisions(content)
                        if current, let notice = CrewBoardNotice.make(
                            message: boardModel.message, state: boardModel.board?.state,
                            lastRead: boardModel.lastRead, hasContent: content != nil) {
                            boardNotice(notice)
                        }
                        if !decisions.isEmpty {
                            if showsBoardTab {
                                urgentDecisionsSummary(count: decisions.count)
                            } else {
                                urgentDecisions(decisions, manifest: manifest)
                            }
                        }
                        let rows = CrewRoster.rows(roles: manifest.roles.map(\.name), writer: manifest.writer,
                                                   terminals: terminals, states: agentStates, board: content,
                                                   installed: installedClaude)
                        ForEach(rows) { row in
                            roleRow(row)
                        }
                        let idle = CrewRestart.idleRoles(rows, role: \.name, offer: { $0.restart })
                        if !idle.isEmpty, restart.run == nil, start.run == nil {
                            Button("Restart Idle Roles (\(idle.count))") { restartRoles(idle) }
                                .buttonStyle(.link)
                                .font(.system(size: typography.secondary))
                                .padding(.horizontal, 8)
                                .help("Restart the roles that run an older Claude and are idle, to apply the update. "
                                      + "Each resumes its conversation.")
                        }
                        let showStart = terminals.isEmpty && manifest.supported && start.run == nil
                        let showBoard = current && boardModel.board?.state == .ready
                        if showStart || showBoard {
                            HStack(spacing: 6) {
                                if showStart {
                                    Button(CrewRosterAction.preview.title) { manage(true, nil) }
                                }
                                if showStart && showBoard {
                                    Text("·").foregroundStyle(theme.subtext).accessibilityHidden(true)
                                }
                                if showBoard {
                                    Button("Open Board…", action: board)
                                }
                            }
                            .buttonStyle(.link)
                            .font(.system(size: typography.secondary))
                            .padding(.horizontal, 8)
                            .padding(.top, 4)
                        }
                    }
                } else if problem == nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Loading crew…")
                            .font(.system(size: typography.secondary))
                            .dimForeground()
                    }
                    .padding(.horizontal, 8)
                }
                if let problem {
                    note(problem)
                    HStack(spacing: 6) {
                        Button("Retry") { retry += 1 }
                        Text("·").foregroundStyle(theme.subtext).accessibilityHidden(true)
                        Button(CrewRosterAction.manage.title) { manage(false, nil) }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: typography.secondary))
                    .padding(.horizontal, 8)
                }
            } else { note(unavailable) }
        }
        .alert("Terminal unavailable", isPresented: Binding(get: { missingTerminal != nil }, set: { if !$0 { missingTerminal = nil } })) {
            Button("OK") { missingTerminal = nil }
        } message: {
            Text("The terminal for " + (missingTerminal ?? "this role") + " is no longer available. The roster has been refreshed.")
        }
        .task(id: [retry, boardModel.manifestVersion, editing ? 1 : 0]) {
            // Also while the editor is open: a save changes the roles, and the roster follows it.
            guard let space else { return }
            do {
                let incoming = try await boardModel.inspect(identity: space.identity) { try await space.read(.inspect) }
                try Task.checkCancellation()
                manifest = incoming
                terminals = []
                problem = nil
                guard incoming.exists == true else { return }
                while !Task.isCancelled {
                    do {
                        let live = try await space.liveTerminals(crew: incoming.crew)
                        try Task.checkCancellation()
                        // Cached for five minutes: only a role that is running can be behind.
                        if live.contains(where: { $0.labels[CrewRestart.versionLabel] != nil }) {
                            installedClaude = await CrewClaudeAvailability.installedVersion()
                        }
                        terminals = live
                        problem = nil
                    } catch {
                        guard !Task.isCancelled else { return }
                        terminals = []
                        problem = error.localizedDescription
                    }
                    try await Task.sleep(for: .seconds(5))
                }
            } catch {
                guard !Task.isCancelled else { return }
                manifest = nil
                terminals = []
                problem = error.localizedDescription
            }
        }
    }

    /// The start under way: what it is starting, how many roles are up, and a way to stop it.
    private func startProgress(_ run: CrewStartModel.Run) -> some View {
        let title = run.cancelling ? "Stopping…" : "Starting \(run.roles.isEmpty && run.board == nil ? "the crew" : (run.roles + (run.board == nil ? [] : ["the board"])).joined(separator: ", "))…"
        let count = run.started > 0 && !run.cancelling ? "\(run.started) started" : nil
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(2)
                    if let count { Text(count).font(.system(size: typography.caption)).dimForeground() }
                }
                .font(.system(size: typography.secondary))
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel([title, count].compactMap { $0 }.joined(separator: ", "))
            Spacer(minLength: 0)
            Button("Cancel") { start.cancel() }
                .buttonStyle(.link)
                .font(.system(size: typography.secondary))
                .disabled(run.cancelling)
        }
        .padding(.horizontal, 8)
    }

    /// The restart under way: which roles, and a way to stop it after the one being restarted.
    private func restartProgress(_ run: CrewRestartModel.Run) -> some View {
        let title = run.cancelling ? "Stopping…" : "Restarting \(run.roles.joined(separator: ", "))…"
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ProgressView().controlSize(.small)
                Text(title).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button("Cancel") { restart.cancel() }
                .buttonStyle(.link)
                .font(.system(size: typography.secondary))
                .disabled(run.cancelling)
                .help("Stops after the role being restarted; the others are left as they are.")
        }
        .font(.system(size: typography.secondary))
        .padding(.horizontal, 8)
    }

    /// What the last restart said of each role.
    private func restartOutcome(_ outcome: CrewRestartModel.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: outcome.failed ? "exclamationmark.triangle" : "checkmark.circle").accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(outcome.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button { restart.dismissOutcome() } label: {
                    Image(systemName: "xmark")
                        .frame(width: typography.metric(20), height: typography.metric(20))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            .font(.system(size: typography.secondary))
            .foregroundStyle(outcome.failed ? theme.errorText : theme.subtext)
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
    }

    /// What the last start came to: plain for a success or a stop, in the error colour for a failure.
    private func startOutcome(_ outcome: CrewStartModel.Outcome) -> some View {
        let failed = outcome.kind == .failed
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: failed ? "exclamationmark.triangle" : outcome.kind == .started ? "checkmark.circle" : "info.circle")
                    .accessibilityHidden(true)
                Text(outcome.message).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { start.dismissOutcome() } label: {
                    Image(systemName: "xmark")
                        .frame(width: typography.metric(20), height: typography.metric(20))
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
            }
            .font(.system(size: typography.secondary))
            .foregroundStyle(failed ? theme.errorText : theme.subtext)
            if outcome.kind != .started {
                Button(CrewRosterAction.preview.title) { manage(true, nil) }
                    .buttonStyle(.link)
                    .font(.system(size: typography.secondary))
            }
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: typography.secondary))
            .dimForeground()
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
    }

    private func actionsMenu(_ manifest: CrewReply) -> some View {
        Menu {
            ForEach(CrewRosterAction.actions(exists: manifest.exists, supported: manifest.supported), id: \.self) { action in
                Button(action.title) {
                    if action == .board { (fullBoard ?? board)() } else { manage(action == .preview, nil) }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: typography.body, weight: .semibold))
                .foregroundStyle(theme.subtext)
                .frame(width: typography.metric(19), height: typography.metric(20))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Crew actions")
        .accessibilityLabel("Crew Actions")
    }

    /// Why the board's lines may be missing or old, with the way to try again.
    private func boardNotice(_ notice: CrewBoardNotice) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                Text(notice.title).fixedSize(horizontal: false, vertical: true)
                if notice.offersRetry {
                    Text("·").accessibilityHidden(true)
                    Button("Retry") { boardModel.refresh() }.buttonStyle(.link)
                }
                if notice.offersBoard {
                    Text("·").accessibilityHidden(true)
                    Button("Open Board…", action: board).buttonStyle(.link)
                }
            }
            if let detail = notice.detail {
                Text(detail).font(.system(size: typography.caption)).lineLimit(2)
            }
            if let last = notice.lastRead {
                Text(CrewBoardNotice.lastReadLine(last)).font(.system(size: typography.caption))
            }
        }
        .font(.system(size: typography.secondary))
        .dimForeground()
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
    }

    /// Compact summary link to the inline Board tab when `Board` is visible in `AGENTS`,
    /// avoiding duplicating the full multi-line decision list across both tabs.
    private func urgentDecisionsSummary(count: Int) -> some View {
        Button(action: board) {
            HStack(spacing: 6) {
                AgentStatusDot(state: .blocked)
                    .accessibilityHidden(true)
                Text("Needs you · \(count)")
                    .font(.system(size: typography.secondary, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("Board")
                    .font(.system(size: typography.caption))
                    .foregroundStyle(theme.accent)
                Image(systemName: "chevron.right")
                    .font(.system(size: typography.tiny, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(theme.errorText.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(theme.errorText.opacity(0.22)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        .help("Open Crew Board tab")
        .accessibilityLabel(count == 1 ? "Needs you, 1 decision, open Board tab" : "Needs you, \(count) decisions, open Board tab")
    }

    /// What the crew waits on its owner for, above the roles as "Needs you" is above the agents.
    /// A decision opens the board writer's terminal, where the answer goes.
    private func urgentDecisions(_ decisions: [String], manifest: CrewReply) -> some View {
        let writer = CrewRoster.writerAddress(writer: manifest.writer, terminals: terminals)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                AgentStatusDot(state: .blocked)
                    .accessibilityHidden(true)
                Text(decisions.count == 1 ? "Needs you · 1 decision" : "Needs you · \(decisions.count) decisions")
                    .font(.system(size: typography.secondary, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .accessibilityAddTraits(.isHeader)
            ForEach(Array(decisions.prefix(3).enumerated()), id: \.offset) { _, decision in
                    CrewDecisionCardButton(
                        text: decision,
                        urgent: true,
                        horizontalInset: 8,
                        help: writer == nil ? "Open the crew board" : "Open the board writer’s terminal to answer"
                    ) {
                        if let writer { open(writer, for: manifest.writer ?? "the board writer") } else { board() }
                    }
            }
            if decisions.count > 3 {
                Button("All \(decisions.count) Decisions…", action: board)
                    .buttonStyle(.link)
                    .font(.system(size: typography.secondary))
                    .padding(.horizontal, 8)
            }
        }
        .padding(.bottom, 4)
    }

    /// Focuses a terminal; when it is gone, says which role's it was.
    private func open(_ address: String, for role: String) {
        if !focus(address) {
            missingTerminal = role
            retry += 1
        }
    }

    /// A role: its state mark and name, and what the board says it is doing. Clicking opens its
    /// terminal; editing the role is in its context menu.
    private func roleRow(_ row: CrewRosterRow) -> some View {
        Button {
            if let address = row.addresses.first { open(address, for: row.name) } else { manage(false, row.name) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                AgentStatusDot(state: row.state)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(row.name).lineLimit(1).layoutPriority(1)
                        if row.addresses.count > 1 {
                            Text("×\(row.addresses.count)")
                                .font(.system(size: typography.caption))
                                .monospacedDigit()
                                .foregroundStyle(theme.subtext)
                        }
                        if row.isWriter {
                            Text("Board writer")
                                .font(.system(size: typography.caption))
                                .dimForeground()
                                .lineLimit(1)
                        }
                    }
                    if let line = row.notRunningLine {
                        Text(line)
                            .font(.system(size: typography.caption))
                            .dimForeground()
                            .lineLimit(1)
                    }
                    if let caption = row.restart?.caption {
                        Text(caption)
                            .font(.system(size: typography.caption))
                            .dimForeground()
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if let now = row.now {
                        Text(now)
                            .font(.system(size: typography.caption))
                            .dimForeground()
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.system(size: typography.body))
        .sidebarRow(selected: activePaneID.map(row.addresses.contains) == true)
        .contextMenu {
            Button("Edit \(row.name)…") { manage(false, row.name) }
            ForEach(Array(zip(row.addresses, row.openTitles)), id: \.0) { address, title in
                Button(title) { open(address, for: row.name) }
            }
            if let offer = row.restart {
                Divider()
                Button(offer.title) { restartRoles([row.name]) }
                    .disabled(!offer.isReady || restart.run != nil || start.run != nil)
                if let why = offer.unavailable { Text(why) }
            }
        }
        .help(row.addresses.isEmpty ? "No terminal is running for \(row.name). Click to edit the role."
              : row.restart?.update != nil
              ? "Open the terminal for \(row.name). A newer Claude is installed: its menu restarts it to apply the update, "
                + "resuming the conversation it was started with."
              : "Open the terminal for \(row.name)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel([row.name, row.isWriter ? "board writer" : nil, row.spokenState, row.now, row.restart?.caption]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(row.addresses.isEmpty ? "Opens the role’s settings" : "Opens its terminal")
        .accessibilityAction(named: "Edit Role") { manage(false, row.name) }
        .accessibilityAction(named: row.restart?.title ?? "Restart Claude") {
            if row.restart?.isReady == true, restart.run == nil, start.run == nil { restartRoles([row.name]) }
        }
    }
}

/// What the roster offers for the project's crew: "Set Up" as a link while there is none, the
/// rest in its "⋯" menu.
enum CrewRosterAction: Hashable {
    case setUp, manage, preview, board

    var title: String {
        switch self {
        case .setUp: "Set Up Crew…"
        case .manage: "Manage Crew…"
        case .preview: "Start Crew…"
        case .board: "Crew Board…"
        }
    }

    /// Bring Crew Up is Start Crew…, so only Start Crew… is listed; a crew wooloo can't edit, it can't start.
    static func actions(exists: Bool?, supported: Bool) -> [CrewRosterAction] {
        if exists == false { return [.setUp] }
        return supported ? [.manage, .preview, .board] : [.manage, .board]
    }
}
