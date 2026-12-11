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
                (terminal.labels["crew.project"] ?? terminal.labels["herdr.space"]) == crew
                    && !terminal.address.contains("/") && terminal.state == "live" && terminal.labels["crew.tab"] != nil
            }
        }
    }

    func read(_ operation: CrewOperation) async throws -> CrewReply {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/herdr-crew")
        return try await backend.crew(operation, root: root, space: id, helper: helper)
    }
}

struct CrewSpaceView: View {
    let space: CrewSpace
    var connected = true
    @State private var connectionGeneration = 0
    var previewOnOpen = false
    var initialRole: String?
    let request: (CrewOperation, CrewDraft?, String?, String?) async throws -> CrewReply
    let focus: (String) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var manifest: CrewReply?
    @State private var saved: CrewDraft?
    @State private var draft: CrewDraft?
    @FocusState private var nameFocused: Bool
    @State private var selected: UUID?
    @State private var preview: CrewReply?
    @State private var manualSetup = false
    @State private var skill: CrewReply.Skill?
    @State private var busy = false
    @State private var message: String?
    @State private var confirmation: DiscardAction?

    private enum DiscardAction { case reload, close }
    private var dirty: Bool { draft != saved }
    private var editable: Bool { manifest?.supported == true }
    private var roleIndex: Int? { draft?.roles.firstIndex(where: { $0.id == selected }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "person.3").font(.title2)
                VStack(alignment: .leading) {
                    Text(preview.map { $0.preview == nil ? "Startup result" : "Startup plan" }
                         ?? (manifest?.exists == false ? "Set up crew" : "Manage crew"))
                        .font(.title2.weight(.semibold))
                    Text(space.label).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Reload", systemImage: "arrow.clockwise") { discard(.reload) }
                    .labelStyle(.iconOnly).help("Reload manifest")
            }.padding()
            Divider()
            if let manifest, let draft {
                if let preview {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if !preview.actions.isEmpty { Text("Role actions").font(.headline) }
                            ForEach(preview.actions, id: \.role) { action in
                                HStack { Text(action.role); Spacer(); Text(action.action.capitalized).foregroundStyle(.secondary) }
                            }
                            if preview.steps?.isEmpty == false { Text("Checkout steps").font(.headline) }
                            ForEach(preview.steps ?? [], id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                            if !preview.warnings.isEmpty { Text("Warnings").font(.headline) }
                            ForEach(preview.warnings, id: \.self) { Text($0).foregroundStyle(.orange) }
                            if !preview.instances.isEmpty { Text("Terminals").font(.headline) }
                            ForEach(preview.instances, id: \.address) { instance in
                                Button("Open " + instance.role + " terminal", systemImage: "terminal") {
                                    if focus(instance.address) { dismiss() } else { message = "Terminal is unavailable. Preview again." }
                                }
                            }
                        }.padding().frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if manifest.exists == false && !manualSetup {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Configure and start a crew", systemImage: "person.3").font(.headline)
                        Text("Choose a workflow in the Herdr Crew setup assistant. Review the roles, agent and checkout settings before saving and starting sessions.")
                        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                            ForEach([("Solo", ["dev"]), ("Review", ["lead", "dev", "reviewer"]),
                                     ("Parallel", ["lead", "dev-a", "dev-b", "reviewer"]),
                                     ("Research", ["lead", "research-a", "research-b"])], id: \.0) { workflow, roles in
                                GridRow {
                                    Text(workflow).fontWeight(.medium)
                                    HStack {
                                        ForEach(roles, id: \.self) { role in
                                            Label(role, systemImage: CrewRoleSymbol.name(for: role))
                                        }
                                    }.foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        Button("Define roles manually…") { manualSetup = true }
                    }.padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                Text("Roles").font(.headline)
                                Spacer()
                                Text(draft.roles.count.formatted()).monospacedDigit()
                            }.foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 8)
                            List(selection: $selected) {
                                ForEach(draft.roles) { role in
                                    HStack {
                                        Image(systemName: CrewRoleSymbol.name(for: role.name)).accessibilityHidden(true)
                                        Text(role.name.isEmpty ? "Unnamed role" : role.name)
                                        Spacer()
                                        if draft.writer == role.id {
                                            Text("Board writer").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.tag(role.id)
                                }
                            }.listStyle(.sidebar)
                            if editable {
                                HStack {
                                    Button("Add role", systemImage: "plus") { addRole() }.help("Add role")
                                    Button("Remove definition", systemImage: "minus") { removeRole() }.disabled(roleIndex == nil)
                                        .help("Remove this role from the crew definition")
                                    Spacer()
                                    Button("Move up", systemImage: "chevron.up") { move(-1) }.disabled((roleIndex ?? 0) == 0).help("Move role up")
                                    Button("Move down", systemImage: "chevron.down") { move(1) }
                                        .disabled(roleIndex == nil || roleIndex == draft.roles.count - 1).help("Move role down")
                                }.labelStyle(.iconOnly).buttonStyle(.borderless).padding(10)
                            }
                        }.frame(width: 200)
                        Divider()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                if let topology = manifest.topology {
                                    Text([topology, manifest.memory.map { $0 + " memory" }].compactMap { $0 }.joined(separator: " · "))
                                        .font(.subheadline.weight(.medium))
                                }
                                if !editable { Label("Edit this configuration in herdr-crew.", systemImage: "eye") }
                                if let roleIndex {
                                    let role = draft.roles[roleIndex]
                                    Text("Role name").font(.headline)
                                    if editable {
                                        TextField("Role name", text: field(\.name, id: role.id)).focused($nameFocused)
                                    } else { Label(role.name, systemImage: CrewRoleSymbol.name(for: role.name)).textSelection(.enabled) }
                                    if let facts = manifest.roles.first(where: { $0.name == role.original }) {
                                        Text([facts.agent, facts.model, facts.effort, facts.checkout].compactMap { $0 }.joined(separator: " · "))
                                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                    if manifest.topology == "Tree" {
                                        let workers = manifest.workerNames(for: role.prompt)
                                        if !workers.isEmpty {
                                            Text("Native workers").font(.headline)
                                            ForEach(workers, id: \.self) { name in
                                                Label(name, systemImage: CrewRoleSymbol.name(for: name))
                                            }
                                        }
                                    }
                                    Text("Instructions").font(.headline)
                                    if editable {
                                        TextEditor(text: field(\.prompt, id: role.id)).font(.body)
                                            .frame(minHeight: 84).border(.separator)
                                    } else { Text(role.prompt).textSelection(.enabled) }
                                    if draft.writer == role.id {
                                        Label("Updates the shared board", systemImage: "list.clipboard")
                                    } else if editable {
                                        Button("Make board writer") { self.draft?.writer = role.id }
                                    }
                                } else {
                                    Text(draft.roles.isEmpty ? "Add a role to configure this crew." : "Select a role to view its instructions.")
                                        .foregroundStyle(.secondary)
                                }
                            }.padding().frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            } else {
                Spacer()
                if busy { ProgressView("Reading crew…") }
                Spacer()
            }
            if !connected { Text("Reconnect to this Space to save or start. Your role edits are preserved.").padding(.horizontal) }
            if let message {
                Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled).padding(.horizontal)
            }
            Divider()
            HStack {
                if preview != nil {
                    Button("Back to roles", systemImage: "chevron.left") { preview = nil }
                } else if dirty {
                    Label("Unsaved changes", systemImage: "circle.fill").font(.caption)
                }
                Text(manifest?.root ?? space.root).textSelection(.enabled).font(.caption).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary).help(manifest?.root ?? space.root)
                Spacer()
                Button("Done") { discard(.close) }.keyboardShortcut(.cancelAction)
                if connected && editable {
                    if dirty || (manifest?.exists == false && manualSetup) {
                        Button(manifest?.exists == false ? "Create Crew" : "Save Changes") { perform(.save) }
                            .buttonStyle(.borderedProminent)
                            .disabled(draft?.roles.isEmpty != false)
                    } else if preview != nil {
                        Button("Refresh plan") { perform(.plan) }
                        if preview?.preview != nil {
                            Button("Start or Recover") { perform(.start) }.buttonStyle(.borderedProminent)
                        }
                    } else if manifest?.exists == true {
                        Button("Crew Skill…") { perform(.skill) }
                        Button("Preview startup…") { perform(.plan) }
                    }
                }
                if connected, let manifest, !dirty, preview == nil, manifest.exists == true || !manualSetup {
                    Button(manifest.exists == true ? "Bring crew up…" : "Open setup assistant…") {
                        Task { await openUp() }
                    }.buttonStyle(.borderedProminent)
                }
            }.padding()
        }
        .frame(width: 700, height: 480)
        .disabled(busy)
        .interactiveDismissDisabled(dirty || busy)
        .task {
            await run(.inspect)
            if let initialRole { selected = draft?.roles.first { $0.name == initialRole }?.id ?? selected }
            if previewOnOpen && editable && manifest?.exists == true { await run(.plan) }
        }
        .sheet(isPresented: Binding(get: { skill != nil }, set: { if !$0 { skill = nil } })) {
            if let skill {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Install Wooloo Crew Skill").font(.title2.bold())
                    Text("Installs in the main checkout. On launch, Claude roles in linked worktrees receive the main checkout as an additional working directory.")
                    if skill.existing == skill.template {
                        Label("Installed and up to date", systemImage: "checkmark.circle")
                    } else {
                        Text(skill.existing == nil ? "New skill" : "Changes to the installed skill").font(.headline)
                        ScrollView([.horizontal, .vertical]) {
                            Text(Self.skillDiff(skill)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Close") { self.skill = nil }
                        if skill.existing != skill.template {
                            Button(skill.existing == nil ? "Install" : "Replace Reviewed Copy") { perform(.installSkill) }
                        }
                    }
                }.padding().frame(width: 640, height: 420).disabled(busy)
            }
        }
        .onChange(of: connected) { _, online in
            connectionGeneration += 1
            preview = nil
            skill = nil
            if online && manifest == nil && !busy { perform(.inspect) }
        }
        .alert("Discard unsaved role changes?", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { action in
            Button("Cancel", role: .cancel) {}
            Button("Discard Changes", role: .destructive) {
                if action == .reload { perform(.inspect) } else { dismiss() }
            }
        }
    }

    static func skillDiff(_ skill: CrewReply.Skill) -> String {
        let before = (skill.existing ?? "").components(separatedBy: "\n")
        let after = skill.template.components(separatedBy: "\n")
        guard skill.existing != nil else { return skill.template }
        let diff = after.difference(from: before)
        var removed = Set<Int>(), added = Set<Int>()
        for change in diff {
            switch change {
            case let .remove(index, _, _): removed.insert(index)
            case let .insert(index, _, _): added.insert(index)
            }
        }
        var i = 0, j = 0, lines = [String]()
        while i < before.count || j < after.count {
            if removed.contains(i) { lines.append("- " + before[i]); i += 1 }
            else if added.contains(j) { lines.append("+ " + after[j]); j += 1 }
            else { lines.append("  " + after[j]); i += 1; j += 1 }
        }
        return lines.joined(separator: "\n")
    }

    private func discard(_ action: DiscardAction) {
        if dirty { confirmation = action }
        else if action == .reload { perform(.inspect) }
        else { dismiss() }
    }

    private func field(_ key: WritableKeyPath<CrewDraft.Role, String>, id: UUID) -> Binding<String> {
        Binding(get: { draft?.roles.first(where: { $0.id == id })?[keyPath: key] ?? "" }, set: { value in
            guard let i = draft?.roles.firstIndex(where: { $0.id == id }) else { return }
            draft?.roles[i][keyPath: key] = value
        })
    }

    private func addRole() {
        let role = CrewDraft.Role(name: "", prompt: "")
        draft?.roles.append(role)
        selected = role.id
        nameFocused = true
        if draft?.writer == nil { draft?.writer = role.id }
    }

    private func removeRole() {
        guard let i = roleIndex else { return }
        let removed = draft?.roles.remove(at: i)
        if draft?.writer == removed?.id { let next = draft?.roles.first?.id; draft?.writer = next }
        if let roles = draft?.roles { selected = roles.isEmpty ? nil : roles[min(i, roles.count - 1)].id }
    }

    private func move(_ delta: Int) {
        guard let i = roleIndex, draft?.roles.indices.contains(i + delta) == true else { return }
        draft?.roles.swapAt(i, i + delta)
    }

    @MainActor private func openUp() async {
        guard connected, !busy else { return }
        busy = true
        defer { busy = false }
        let generation = connectionGeneration
        do {
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/herdr-crew")
            let address = try await space.backend.openCrewUp(root: space.root, space: space.id, helper: helper)
            for _ in 0..<30 {
                guard connected, generation == connectionGeneration else { return }
                if focus(address) { dismiss(); return }
                try await Task.sleep(for: .milliseconds(100))
            }
            message = "Crew setup is open in terminal " + address + "."
        } catch { message = error.localizedDescription }
    }

    private func perform(_ operation: CrewOperation) { Task { await run(operation) } }

    @MainActor private func run(_ operation: CrewOperation) async {
        guard connected, !busy else { return }
        let generation = connectionGeneration
        busy = true
        message = nil
        defer { busy = false }
        do {
            let result = try await request(operation, operation == .save ? draft : nil, operation == .installSkill ? skill?.revision : manifest?.revision, preview?.preview)
            try Task.checkCancellation()
            guard generation == connectionGeneration else { return }
            if operation == .skill || operation == .installSkill {
                skill = result.skill
                preview = nil
            } else if operation == .inspect || operation == .save {
                let selectedName = roleIndex.flatMap { draft?.roles[$0].name }
                let newDraft = CrewDraft(reply: result)
                draft = newDraft
                saved = newDraft
                manifest = result
                selected = newDraft.roles.first { $0.name == selectedName }?.id ?? newDraft.roles.first?.id
                preview = nil
            } else if result.revision != manifest?.revision {
                preview = nil
                message = "The manifest changed. Reload to see the current roles."
            } else {
                preview = result
            }
        } catch {
            skill = nil
            preview = nil
            message = error.localizedDescription
        }
    }
}

struct CrewRosterPanel: View {
    let space: CrewSpace?
    let unavailable: String
    let editing: Bool
    @ObservedObject var boardModel: CrewBoardModel
    let manage: (Bool, String?) -> Void
    let focus: (String) -> Bool
    @State private var missingTerminal: String?
    @State private var manifest: CrewReply?
    @State private var terminals: [CoreTerminal] = []
    @State private var problem: String?
    @State private var retry = 0
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let space {
                HStack(spacing: 4) {
                    Text(space.label)
                        .font(.system(size: typography.secondary, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    // With no crew yet, the link below is the one thing to do.
                    if let manifest, manifest.exists != false { actionsMenu(manifest) }
                }
                .padding(.leading, 8)
                if let manifest {
                    if manifest.exists == false {
                        note("Create a crew to define roles for this project.")
                        Button(CrewRosterAction.setUp.title) { manage(false, nil) }
                            .buttonStyle(.link)
                            .font(.system(size: typography.secondary))
                            .padding(.horizontal, 8)
                    } else {
                        ForEach(manifest.roles, id: \.name) { role in
                            roleRow(role.name, writer: role.name == manifest.writer)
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
                    Button("Retry") { retry += 1 }
                        .buttonStyle(.link)
                        .font(.system(size: typography.secondary))
                        .padding(.horizontal, 8)
                }
            } else { note(unavailable) }
        }
        .alert("Terminal unavailable", isPresented: Binding(get: { missingTerminal != nil }, set: { if !$0 { missingTerminal = nil } })) {
            Button("OK") { missingTerminal = nil }
        } message: {
            Text("Terminal " + (missingTerminal ?? "") + " is no longer available. The roster has been refreshed.")
        }
        .task(id: [retry, boardModel.manifestVersion, editing ? 1 : 0]) {
            guard !editing, let space else { return }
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
                Button(action.title) { manage(action == .preview, nil) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: typography.body, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 23, height: typography.metric(20))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Crew actions")
        .accessibilityLabel("Crew Actions")
    }

    private func roleRow(_ name: String, writer: Bool) -> some View {
        HStack(spacing: 4) {
            Button { manage(false, name) } label: {
                HStack(spacing: 7) {
                    Image(systemName: CrewRoleSymbol.name(for: name))
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                    Text(name).lineLimit(1).layoutPriority(1)
                    if writer {
                        Text("Board writer")
                            .font(.system(size: typography.caption))
                            .dimForeground()
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            let matches = terminals.filter { $0.labels["crew.tab"] == name }
            if !matches.isEmpty {
                Menu {
                    ForEach(matches, id: \.address) { terminal in
                        Button("Open " + terminal.address) {
                            if !focus(terminal.address) {
                                missingTerminal = terminal.address
                                retry += 1
                            }
                        }
                    }
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Open terminal for " + name)
                .accessibilityLabel("Open terminal for " + name)
            }
        }
        .font(.system(size: typography.body))
        .sidebarRow(selected: false)
    }
}

/// What the roster offers for the project's crew: "Set Up" as a link while there is none, the
/// rest in its "⋯" menu.
enum CrewRosterAction: Hashable {
    case setUp, manage, preview

    var title: String {
        switch self {
        case .setUp: "Set Up Crew…"
        case .manage: "Manage Crew…"
        case .preview: "Preview Startup…"
        }
    }

    static func actions(exists: Bool?, supported: Bool) -> [CrewRosterAction] {
        exists == false ? [.setUp] : supported ? [.manage, .preview] : [.manage]
    }
}
