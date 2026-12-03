import SwiftUI

struct CrewSpace: Identifiable {
    let id: String
    let label: String
    let root: String
    let context: String
    let backend: CoreSessionBackend
}

struct CrewSpaceView: View {
    let space: CrewSpace
    let request: (CrewOperation, CrewDraft?, String?, String?) async throws -> CrewReply
    let focus: (String) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var manifest: CrewReply?
    @State private var saved: CrewDraft?
    @State private var draft: CrewDraft?
    @State private var selected: UUID?
    @State private var preview: CrewReply?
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
                    Text("Crew").font(.title2.bold())
                    Text(space.label).foregroundStyle(.secondary)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Reload", systemImage: "arrow.clockwise") { discard(.reload) }
                    .labelStyle(.iconOnly).help("Reload manifest")
            }.padding()
            Divider()
            if let manifest, let draft {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        List(selection: $selected) {
                            ForEach(draft.roles) { role in
                                HStack {
                                    Text(role.name.isEmpty ? "Unnamed role" : role.name)
                                    Spacer()
                                    if draft.writer == role.id {
                                        Image(systemName: "pencil").help("Board writer")
                                    }
                                }.tag(role.id)
                            }
                        }.listStyle(.sidebar)
                        if editable {
                            HStack {
                                Button("Add role", systemImage: "plus") { addRole() }
                                Button("Remove definition", systemImage: "minus") { removeRole() }.disabled(roleIndex == nil)
                                Spacer()
                                Button("Move up", systemImage: "chevron.up") { move(-1) }.disabled((roleIndex ?? 0) == 0)
                                Button("Move down", systemImage: "chevron.down") { move(1) }
                                    .disabled(roleIndex == nil || roleIndex == draft.roles.count - 1)
                            }.labelStyle(.iconOnly).buttonStyle(.borderless).padding(10)
                        }
                    }.frame(width: 200)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if !editable { Label("This crew is available for inspection only.", systemImage: "eye") }
                            if let roleIndex {
                                let role = draft.roles[roleIndex]
                                Text("Role name").font(.headline)
                                TextField("Role name", text: field(\.name, id: role.id)).disabled(!editable)
                                if let facts = manifest.roles.first(where: { $0.name == role.original }) {
                                    Text([facts.agent, facts.checkout].compactMap { $0 }.joined(separator: " · "))
                                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                Text("Instructions").font(.headline)
                                TextEditor(text: field(\.prompt, id: role.id)).font(.body)
                                    .frame(minHeight: 84).border(.separator).disabled(!editable)
                                Toggle("Writes the shared board", isOn: Binding(get: { draft.writer == role.id }, set: { on in
                                    if on { self.draft?.writer = role.id }
                                })).toggleStyle(.checkbox).disabled(!editable || draft.writer == role.id)
                            }
                            if let preview {
                                Divider()
                                Text(preview.preview == nil ? "Startup result" : "Startup plan").font(.headline)
                                ForEach(preview.actions, id: \.role) { action in
                                    HStack { Text(action.role); Spacer(); Text(action.action.capitalized).foregroundStyle(.secondary) }
                                }
                                ForEach(preview.steps ?? [], id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                                ForEach(preview.warnings, id: \.self) { Text($0).foregroundStyle(.orange) }
                                ForEach(preview.instances, id: \.address) { instance in
                                    Button("Open " + instance.role + " terminal", systemImage: "terminal") {
                                        if focus(instance.address) { dismiss() } else { message = "Terminal is unavailable. Preview again." }
                                    }
                                }
                            }
                        }.padding().frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                Spacer()
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled).padding(.horizontal)
            }
            Divider()
            HStack {
                Text(manifest?.root ?? space.root).font(.caption).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary).help(manifest?.root ?? space.root)
                Spacer()
                Button("Done") { discard(.close) }.keyboardShortcut(.cancelAction)
                if editable {
                    if dirty || manifest?.exists == false {
                        Button(manifest?.exists == false ? "Create Crew" : "Save Changes") { perform(.save) }
                            .disabled(draft?.roles.isEmpty != false)
                    } else {
                        Button("Crew Skill…") { perform(.skill) }
                        Button("Preview") { perform(.plan) }
                        Button("Start or Recover") { perform(.start) }.disabled(preview?.preview == nil)
                    }
                }
            }.padding()
        }
        .frame(width: 700, height: 480)
        .disabled(busy)
        .interactiveDismissDisabled(dirty || busy)
        .task { await run(.inspect) }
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
        .onChange(of: draft) { _, _ in preview = nil }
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
        if draft?.writer == nil { draft?.writer = role.id }
    }

    private func removeRole() {
        guard let i = roleIndex else { return }
        let removed = draft?.roles.remove(at: i)
        if draft?.writer == removed?.id { let next = draft?.roles.first?.id; draft?.writer = next }
        selected = draft?.roles.first?.id
    }

    private func move(_ delta: Int) {
        guard let i = roleIndex, draft?.roles.indices.contains(i + delta) == true else { return }
        draft?.roles.swapAt(i, i + delta)
    }

    private func perform(_ operation: CrewOperation) { Task { await run(operation) } }

    @MainActor private func run(_ operation: CrewOperation) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let result = try await request(operation, operation == .save ? draft : nil, operation == .installSkill ? skill?.revision : manifest?.revision, preview?.preview)
            if operation == .skill || operation == .installSkill {
                skill = result.skill
                preview = nil
            } else if operation == .inspect || operation == .save {
                let newDraft = CrewDraft(reply: result)
                draft = newDraft
                saved = newDraft
                manifest = result
                selected = newDraft.roles.first?.id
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
