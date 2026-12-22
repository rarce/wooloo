import SwiftUI

struct CrewSpace: Identifiable {
    let id: String
    let label: String
    let root: String
    let context: String
    let backend: CoreSessionBackend
    var identity: [String] { [context, id, root] }

    /// The crew's live terminals, also that of a role on the machine where the crew places it.
    func liveTerminals(crew: String) async throws -> [CoreTerminal] {
        try await BlockingWork.run { try backend.crewRosterNow(root: root, crew: crew).terminals }
    }

    /// Tells `said` why the board's `writer` can't write it, now and each time it changes, until it is cancelled. It reads the hosts file only: no
    /// process, no core and no machine.
    @MainActor
    func watchWriter(_ writer: String?, _ said: (String?) -> Void) async {
        said(nil)
        guard let writer else { return }
        while !Task.isCancelled {
            let problem = try? await BlockingWork.run { CrewRosterStar.writerProblem(writer, root: root) }
            guard !Task.isCancelled else { return }
            said(problem ?? nil)
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// The same, with where the roles run.
    func roster(_ manifest: CrewReply) async throws -> (terminals: [CoreTerminal], star: CrewRosterStar) {
        let crew = manifest.crew, roles = manifest.roles.map(\.name), writer = manifest.writer
        return try await BlockingWork.run { try backend.crewRosterNow(root: root, crew: crew, roles: roles, writer: writer) }
    }

    /// Where the roles are placed, which this Mac knows without core.
    func rosterPlaces(_ manifest: CrewReply) async -> CrewRosterStar {
        (try? await backend.crewRosterPlaces(root: root, roles: manifest.roles.map(\.name))) ?? CrewRosterStar()
    }

    /// Whether the crew may give a machine access, so that Revoke is offered: false when its checkout can't be found.
    func givesAccess(crew: String?) async -> Bool { (try? await backend.crewGivesAccess(root: root, crew: crew)) ?? false }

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
    /// Opens the role on its Machine page; the pictures of the tests use it.
    var opensMachinePage = false
    let request: (CrewOperation, CrewDraft?, String?, String?) async throws -> CrewReply
    let focus: (String) -> Bool
    /// What the draft would start each role with; nil when it cannot say.
    var optionsPreview: (CrewDraft) async throws -> CrewOptionsPreview? = { _ in nil }
    /// The Space that holds a crew's claim, by the crew's id; nil when none does.
    var findOwner: (String) async -> CrewOwner? = { _ in nil }
    var goToSpace: (String) -> Void = { _ in }
    /// Starts the planned crew outside the sheet, which then closes.
    /// The second value is the fingerprint of the Claude options the person confirmed, if any.
    /// The third is that of the access for machines that they accepted, if any, and the last the roles they chose to start a new conversation for.
    var startCrew: (CrewReply, String?, String?, Set<String>) -> Void = { _, _, _, _ in }
    /// The plan with some roles started on a new conversation, over their recorded one: the manifest's
    /// revision and those roles. Nil when it cannot, and then the plan offers no choice.
    var requestFresh: ((String?, Set<String>) async throws -> CrewReply)?
    /// Another start in this window is still running.
    var startBusy = false
    /// Shows the window's Connections, for a Space that is not connected.
    var showConnections: () -> Void = {}
    /// What the machine picker reads and saves; nil where there is none.
    var placements: CrewPlacementModel.Work?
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
    /// The person ticked that the plan's machines may have the access that it says.
    @State private var acceptedMachines = false
    /// The roles the person chose to start a new conversation for: this plan's, never kept.
    @State private var freshRoles: Set<String> = []
    @State private var manualSetup = false
    @State private var skill: CrewReply.Skill?
    @State private var skillInstalls = 0
    @State private var running: CrewOperation?
    @StateObject var placement = CrewPlacementModel()
    @State private var message: CrewMessage?
    @State private var owner: CrewOwner?
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @State private var confirmation: DiscardAction?
    @State private var removedRole: (role: CrewDraft.Role, index: Int, wasWriter: Bool)?

    private enum DiscardAction { case reload, close, connections }
    private enum RolePage: Hashable { case instructions, options, machine }
    private var busy: Bool { running != nil || placement.saving != nil }
    /// What a wait is for, when it may be long: a save that asks the machines of the roles that run on one.
    private var busyNote: String? {
        if let saving = placement.saving { return saving }
        guard running == .save, let machines = placement.facts?.hosts.sorted.map(\.machine), !machines.isEmpty,
              CrewManifestTransition.showsStateLimit(exists: manifest?.exists == true, draft: draft, saved: saved) else { return nil }
        return "Checking \(ListFormatter.localizedString(byJoining: machines))…"
    }
    /// The picker is there for a crew that has roles on machines, or could have.
    private var offersMachines: Bool { editable && manifest?.exists == true && placement.facts?.isOffered == true }
    /// The page that is shown: one that the crew doesn't have is its instructions.
    private var shownPage: RolePage {
        switch rolePage {
        case .options where draft?.editsFields == true: .options
        case .machine where offersMachines: .machine
        default: .instructions
        }
    }
    /// A place that was chosen and not saved: a start would use the old one.
    private var unplacedNote: String? {
        guard offersMachines, let role = placement.pending.first else { return nil }
        return "The machine chosen for \(role) is not saved: save it on the role’s Machine page, or cancel it there."
    }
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
                   && (showsDefaults || (roleIndex != nil && shownPage == .options)), skillInstalls: skillInstalls)
    }
    private var dirty: Bool { draft != saved }
    /// Whether the footer offers Save: changes to keep, or a crew still to create.
    private var offersSave: Bool { dirty || (manifest?.exists == false && manualSetup) || manifest?.editable?.unfinished == true }
    private var editable: Bool { manifest?.supported == true }
    /// What the footer says above Save, one thing at a time: what stops the save, a save left unfinished, or,
    /// for an existing crew and a change its save checks, the limit of that check
    /// (it sees only the sessions in wooloo's state directory).
    private var footerNote: (text: String, style: NoteStyle)? {
        if connected, preview == nil, let unplacedNote { return (unplacedNote, .warning) }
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
                if let busyNote { Text(busyNote).font(.system(size: typography.secondary)).foregroundStyle(theme.subtext).lineLimit(2) }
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
                            // Said here too: what has to be accepted may be below what is shown, and a disabled Start explains itself only to a pointer.
                            // Nothing is there when nothing is missing, not even its space.
                            if CrewPlanWords.startTitle(preview.actions, roles: preview.roles.map(\.name)) != nil, let missing = missingAnswer(preview) {
                                Label(missing, systemImage: "hand.raised").foregroundStyle(theme.warningText).fixedSize(horizontal: false, vertical: true)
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
                            if let consents = preview.consents, !consents.isEmpty {
                                Divider()
                                VStack(alignment: .leading, spacing: 8) {
                                    machineAccess(consents)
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
                                            if offersMachines, let machine = role.original.flatMap({ placement.facts?.hosts.machine(of: $0) }) {
                                                Text(machine).font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                                                    .lineLimit(1).truncationMode(.middle)
                                                    .help("Runs on \(machine)").accessibilityLabel("on \(machine)")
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
                        if editable && roleIndex != nil && shownPage == .instructions {
                            detail(manifest: manifest, draft: draft)
                                .padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        } else {
                            VStack(spacing: 0) {
                                ScrollView {
                                    detail(manifest: manifest, draft: draft)
                                        .padding().frame(maxWidth: .infinity, alignment: .leading)
                                }
                                if shownPage == .machine, let placements, let role = roleIndex.map({ draft.roles[$0] }), role.original == role.name {
                                    CrewPlacementActions(role: role.name, model: placement, work: placements).id(role.id)
                                }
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
                                        startCrew(plan, confirmedOptions ? plan.claude?.fingerprint : nil, acceptedMachines ? plan.consentsFingerprint : nil, freshRoles)
                                        dismiss()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .keyboardShortcut(.defaultAction)
                                    .disabled(ownedElsewhere != nil || startBusy || missingAnswer(plan) != nil)
                                    .help(missingAnswer(plan) ?? startHelp)
                                } else {
                                    Text(CrewPlanWords.idleNote(plan.actions)).foregroundStyle(theme.subtext)
                                }
                            }
                        } else if manifest?.exists == true {
                            Button("Crew Skill…") { perform(.skill) }
                            Button("Start Crew…") { perform(.plan) }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                                .disabled(ownedElsewhere != nil || startBusy || unplacedNote != nil)
                                .help(unplacedNote ?? startHelp)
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
        .interactiveDismissDisabled(dirty || busy || unplacedNote != nil)
        .task {
            await run(.inspect)
            if opensMachinePage { rolePage = .machine }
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
        .onChange(of: preview?.preview) {
            confirmedOptions = false
            acceptedMachines = false
        }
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
                if editable && (draft.editsFields || offersMachines) {
                    Picker("Page", selection: Binding(get: { shownPage }, set: { rolePage = $0 })) {
                        Text("Instructions").tag(RolePage.instructions)
                        if draft.editsFields { Text("Options").tag(RolePage.options) }
                        if offersMachines { Text("Machine").tag(RolePage.machine) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: offersMachines ? 340 : 260, alignment: .leading)
                }
                if shownPage == .machine {
                    CrewPlacementPage(role: role.original ?? role.name, isSaved: role.original != nil && role.original == role.name,
                                      model: placement)
                        .id(role.id)
                } else if editable && shownPage == .options {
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
                        // Not once it is one: a crew may have such a writer already, and the save refuses only a new one.
                        let machine = machine(of: role)
                        Button("Make Board Writer") { self.draft?.writer = role.id }
                            .disabled(machine != nil)
                        if let machine {
                            Text("\(role.name) runs on \(machine), and a role on another machine can’t write the board, which stays on this Mac.")
                                .font(.system(size: typography.caption)).foregroundStyle(theme.subtext).fixedSize(horizontal: false, vertical: true)
                        }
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
            Toggle(CrewPlanWords.allowsOptions, isOn: $confirmedOptions)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.warningText.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.warningText.opacity(0.3)))
        } else if claude.hasSensitive {
            Text("You confirmed these options on this Mac.").foregroundStyle(theme.subtext)
        }
    }

    /// What each machine gets access to, in the words that are kept once the person accepts them (`CrewHostsConsent`).
    @ViewBuilder
    private func machineAccess(_ consents: [CrewHostsConsent.Request]) -> some View {
        groupHeading("Access from other machines")
        ForEach(consents, id: \.machine) { consent in
            VStack(alignment: .leading, spacing: 6) {
                Text(consent.machine).font(.system(size: typography.emphasis, weight: .semibold))
                ForEach(Array(consent.text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    Text(line).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
        Toggle(CrewPlanWords.allowsAccess(consents.map(\.machine)), isOn: $acceptedMachines)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.warningText.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.warningText.opacity(0.3)))
    }

    /// What the person has to answer before this plan can start; nil when nothing is missing.
    private func missingAnswer(_ plan: CrewReply) -> String? {
        let missing = CrewPlanWords.missing(asksOptions: plan.claude?.needsConfirmation == true, options: confirmedOptions,
                                            machines: (plan.consents ?? []).map(\.machine), access: acceptedMachines)
        return missing.isEmpty ? nil : missing.joined(separator: "\n")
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
        if dirty || unplacedNote != nil { confirmation = action } else { proceed(action) }
    }

    private func proceed(_ action: DiscardAction) {
        switch action {
        case .reload:
            placement.putBack()
            perform(.inspect)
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

    /// The machine where the crew places the role; nil for this Mac.
    private func machine(of role: CrewDraft.Role) -> String? { role.original.flatMap { placement.facts?.hosts.machine(of: $0) } }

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
        // The next writer is one that can write the board; with none here the save says why it can't be the first.
        if wasWriter, let roles = draft?.roles { draft?.writer = (roles.first { machine(of: $0) == nil } ?? roles.first)?.id }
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
        running = operation
        message = nil
        defer { running = nil }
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
                if result.exists == true, let placements { Task { await placement.load(placements) } }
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
