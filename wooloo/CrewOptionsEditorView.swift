import SwiftUI

/// The Claude options of one level: the crew's defaults, or one role's own over them.
struct CrewClaudeSettingsEditor: View {
    @Binding var settings: CrewClaudeSettings
    /// What this level inherits; nil for the crew's defaults.
    let inherited: CrewClaudeSettings?
    /// False when the options file cannot be edited: its options are shown and not changed.
    let siblingEditable: Bool
    /// Why the model and fallback model this level gets cannot start, shown beside the fallback model.
    var modelConflict: String?

    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    private var level: String { inherited == nil ? "crew" : "role" }

    /// A field's name beside it, wide enough for the longest.
    private func labeled<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).frame(width: typography.metric(120), alignment: .leading)
            content()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                title("Model")
                modelRow("Model", path: \.model, inheritedValue: inherited?.model, offersCatalog: true)
                labeled("Effort") {
                    Picker("Effort", selection: $settings.effort) {
                        Text(CrewOptionsText.origin(own: false, inherited: inherited?.effort)).tag(String?.none)
                        ForEach(CrewModelCatalog.efforts, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 300, alignment: .leading)
                    Spacer()
                }
                modelRow("Fallback model", path: \.fallbackModel, inheritedValue: inherited?.fallbackModel, offersCatalog: true)
                if let problem = settings.manifestOptions.problems.first {
                    warning(problem)
                }
                if let modelConflict { warning(modelConflict) }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                title("Permissions and tools")
                modePicker
                ListOptionRow(title: "Allowed tools", help: "Tools Claude runs without asking, such as Bash(git *). Anything listed is confirmed before a start.",
                              key: .allowedTools, value: $settings.allowedTools, inherited: inherited?.allowedTools, level: level)
                ListOptionRow(title: "Disallowed tools", help: "Tools Claude may not use.",
                              key: .disallowedTools, value: $settings.disallowedTools, inherited: inherited?.disallowedTools, level: level)
                ListOptionRow(title: "Tools", help: "The built-in tools Claude has; set and empty means none.",
                              key: .tools, value: $settings.tools, inherited: inherited?.tools, level: level)
                if let cutOff = CrewOptionsText.crewToolsWarning(tools: settings.tools ?? inherited?.tools,
                                                                 disallowed: settings.disallowedTools ?? inherited?.disallowedTools) {
                    Label(cutOff, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: typography.caption)).foregroundStyle(theme.warningText)
                }
                ListOptionRow(title: "Extra directories", help: "Absolute, or relative to the role’s checkout. A directory outside the repository is confirmed before a start.",
                              key: .addDir, value: $settings.addDir, inherited: inherited?.addDir, level: level)
                agentRow
            }
            .disabled(!siblingEditable)
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: typography.heading, weight: .semibold))
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.system(size: typography.secondary))
            .foregroundStyle(theme.errorText)
    }

    private func text(_ path: WritableKeyPath<CrewClaudeSettings, String?>) -> Binding<String> {
        Binding(get: { settings[keyPath: path] ?? "" }, set: { settings[keyPath: path] = $0.isEmpty ? nil : $0 })
    }

    private func modelRow(_ label: String, path: WritableKeyPath<CrewClaudeSettings, String?>, inheritedValue: String?,
                          offersCatalog: Bool) -> some View {
        labeled(label) {
            TextField(label, text: text(path),
                      prompt: Text(CrewOptionsText.origin(own: false, inherited: inheritedValue)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 300)
            if offersCatalog {
                Menu("Choose") {
                    ForEach(CrewModelCatalog.aliases) { entry in
                        Button("\(entry.name) — \(entry.note)") { settings[keyPath: path] = entry.name }
                    }
                    Divider()
                    Button("Not set") { settings[keyPath: path] = nil }
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            Spacer()
        }
        .accessibilityElement(children: .contain)
    }

    private var modePicker: some View {
        VStack(alignment: .leading, spacing: 2) {
            labeled("Permission mode") {
                Picker("Permission mode", selection: $settings.permissionMode) {
                    let fallback = inherited?.permissionMode.map(CrewOptionsText.modeTitle)
                    Text(CrewOptionsText.modeOrigin(inherited: fallback)).tag(String?.none)
                    ForEach(CrewClaudeOptions.PermissionMode.allCases, id: \.rawValue) { mode in
                        Text(CrewOptionsText.modeTitle(mode.rawValue)).tag(String?.some(mode.rawValue))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 300, alignment: .leading)
                Spacer()
            }
            // What the roles start with is confirmed, set or not: the default mode is Auto.
            if let reason = CrewOptionsText.modeWarning(
                level == "crew" || settings.permissionMode != nil
                    ? CrewOptionsText.effectiveMode(own: settings.permissionMode, inherited: nil) : nil,
                defaulted: settings.permissionMode == nil) {
                Label("Confirmed before a start: \(reason).", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: typography.caption)).foregroundStyle(theme.warningText)
            }
            if let note = CrewOptionsText.modeNote(settings.permissionMode ?? inherited?.permissionMode) {
                Label(note, systemImage: "info.circle")
                    .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
            }
        }
    }

    private var agentRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            labeled("Agent") {
                TextField("Agent", text: text(\.agent),
                          prompt: Text(CrewOptionsText.origin(own: false, inherited: inherited?.agent)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 300)
            }
            if let agent = settings.agent {
                if !CrewClaudeOptions.validAgent(agent) {
                    warning("An agent name has letters, digits and . _ : - and starts with a letter or digit.")
                } else {
                    Text("Runs .claude/agents/\(agent).md of the repository, which is confirmed before a start.")
                        .font(.system(size: typography.caption)).foregroundStyle(theme.warningText)
                }
            }
        }
    }
}

/// One list option: not set here (the level above decides), or set, one entry a line.
private struct ListOptionRow: View {
    let title: String
    let help: String
    let key: CrewClaudeOptions.Key
    @Binding var value: [String]?
    let inherited: [String]?
    let level: String

    @State private var buffer = ""
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(isOn: Binding(get: { value != nil }, set: { on in
                value = on ? (inherited ?? []) : nil
                buffer = CrewOptionsText.lines(value)
            })) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                    Text(value == nil ? inheritedText : "Set for this \(level); replaces the list above")
                        .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                }
            }
            if value != nil {
                TextEditor(text: $buffer)
                    .font(.system(size: typography.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(minHeight: 44, maxHeight: 96)
                    .background(theme.fieldBackground, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(theme.text.opacity(0.14)))
                    .accessibilityLabel(title)
                    .accessibilityHint("One entry a line")
                if let problem = problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.system(size: typography.caption)).foregroundStyle(theme.errorText)
                }
            }
            Text(help).font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
        }
        .onAppear { buffer = CrewOptionsText.lines(value) }
        .onChange(of: buffer) { _, text in
            let entries = CrewOptionsText.list(from: text)
            if value != nil, value != entries { value = entries }
        }
        .onChange(of: value) { _, now in
            // Changed from outside (a reload, a profile): the editor shows it.
            if let now, now != CrewOptionsText.list(from: buffer) { buffer = CrewOptionsText.lines(now) }
        }
    }

    private var inheritedText: String {
        guard let inherited else { return level == "crew" ? "Not set" : "Not set (Claude’s configured default)" }
        return "Crew default: \(inherited.isEmpty ? "none" : inherited.joined(separator: ", "))"
    }

    private var problem: String? {
        guard let value else { return nil }
        if value.count > CrewClaudeOptions.maxEntries { return "At most \(CrewClaudeOptions.maxEntries) entries." }
        return value.lazy.compactMap { CrewClaudeOptions.invalidEntry($0, directory: key == .addDir) }.first.map { "Invalid entry: \($0)." }
    }
}

/// The crew's own fields: how its roles are modelled, what they are all told and start with.
struct CrewDefaultsPage: View {
    @Binding var draft: CrewDraft
    let siblingEditable: Bool
    /// Why the options file cannot be edited, which the sheet says above this page.
    var siblingProblem: String?
    let preview: CrewOptionsPreview?
    let previewProblem: String?

    @State private var overwriteRoles = false
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Crew defaults").font(.system(size: typography.title, weight: .semibold))
                Text("What every role starts with unless its own page says otherwise.")
                    .font(.system(size: typography.secondary)).foregroundStyle(theme.subtext)
            }
            CrewOptionsProblemView(preview: preview, problem: previewProblem, shown: siblingProblem)
            profiles
            Divider()
            CrewClaudeSettingsEditor(settings: $draft.defaults, inherited: nil, siblingEditable: siblingEditable,
                                     modelConflict: draft.modelConflict(for: nil))
            // The crew's own is beside its fields; each role's is told here, as it is on that role's page.
            let conflicts = draft.roles.map { ($0.name, draft.modelConflict(for: $0)) }
            ForEach(conflicts.compactMap { place, why in why.map { "\(place): \($0)" } }, id: \.self) { text in
                Label(text, systemImage: "exclamationmark.triangle")
                    .font(.system(size: typography.secondary)).foregroundStyle(theme.errorText)
            }
            notices
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Start message").font(.system(size: typography.heading, weight: .semibold))
                Toggle("Send a first message to every role", isOn: Binding(get: { draft.startMessage != nil }, set: {
                    draft.startMessage = $0 ? CrewManifestEditor.defaultStartMessage : nil
                }))
                if draft.startMessage != nil {
                    TextField("Start message", text: Binding(get: { draft.startMessage ?? "" }, set: { draft.startMessage = $0 }), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...3)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Common instructions").font(.system(size: typography.heading, weight: .semibold))
                Text("Added to the instructions of every role.")
                    .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                TextEditor(text: Binding(get: { draft.commonPrompt ?? "" }, set: { draft.commonPrompt = $0.isEmpty ? nil : $0 }))
                    .font(.system(size: typography.body))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(minHeight: 84, maxHeight: 160)
                    .background(theme.fieldBackground, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(theme.text.opacity(0.14)))
            }
            Divider()
            CrewOptionsPreviewView(preview: preview, problem: previewProblem, role: nil)
        }
    }

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Model profile").font(.system(size: typography.heading, weight: .semibold))
            let current = CrewModelProfile.matching(draft)
            HStack {
                ForEach(CrewModelProfile.all) { profile in
                    Button(profile.title) { profile.apply(to: &draft, overwritingRoles: overwriteRoles) }
                        .buttonStyle(.bordered)
                        .tint(current == profile ? theme.accent : nil)
                        .help(profile.detail)
                        .accessibilityValue(current == profile ? "Current" : "")
                }
                Text(current.map { "Current: \($0.title)" } ?? "Custom")
                    .font(.system(size: typography.secondary)).foregroundStyle(theme.subtext)
            }
            Text("A profile sets the model, effort and fallback model of the crew and of its board writer; nothing else.")
                .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
            let own = CrewModelProfile.rolesKeepingTheirOwn(draft)
            if !own.isEmpty {
                Toggle("Also replace the model options of \(own.joined(separator: ", "))", isOn: $overwriteRoles)
                    .font(.system(size: typography.secondary))
            }
        }
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 4) {
            if CrewOptionsText.setsSiblingOptions(draft) {
                Label(CrewOptionsText.ignoredByHelper, systemImage: "info.circle")
            }
            Label(CrewOptionsText.confirmation, systemImage: "lock")
        }
        .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
    }
}

/// A role's fields: how it starts, and its own Claude options over the crew's.
struct CrewRoleOptionsPage: View {
    @Binding var role: CrewDraft.Role
    let defaults: CrewClaudeSettings
    let crewStartMessage: String?
    /// Why the model and fallback model this role gets cannot start; nil when they can.
    var modelConflict: String?
    let siblingEditable: Bool
    /// Why the options file cannot be edited, which the sheet says above this page.
    var siblingProblem: String?
    let preview: CrewOptionsPreview?
    let previewProblem: String?

    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    /// Whether Custom is the choice for this role, kept apart from the text so that an emptied message
    /// stays a message being typed.
    @State private var custom = false

    private var startMode: CrewOptionsText.StartMode { CrewOptionsText.startMode(role.startMessage, custom: custom) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CrewOptionsProblemView(preview: preview, problem: previewProblem, shown: siblingProblem)
            VStack(alignment: .leading, spacing: 6) {
                Text("Checkout").font(.system(size: typography.heading, weight: .semibold))
                Toggle("Start in a worktree of its own", isOn: $role.worktree)
                Text("Needs a [worktrees] table in crew.toml. A running role keeps its checkout until it is restarted.")
                    .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
                Toggle("Allow extra instances", isOn: $role.extra)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Start message").font(.system(size: typography.heading, weight: .semibold))
                HStack(alignment: .firstTextBaseline) {
                    Text("First message").frame(width: typography.metric(120), alignment: .leading)
                    Picker("First message", selection: Binding(get: { startMode }, set: { mode in
                        switch mode {
                        case .inherit: custom = false; role.startMessage = nil
                        case .noMessage: custom = false; role.startMessage = ""
                        case .custom: custom = true; role.startMessage = crewStartMessage ?? CrewManifestEditor.defaultStartMessage
                        }
                    })) {
                        Text(crewStartMessage.map { "Crew’s: \($0)" } ?? "Crew’s (none)").tag(CrewOptionsText.StartMode.inherit)
                        Text("None").tag(CrewOptionsText.StartMode.noMessage)
                        Text("Custom").tag(CrewOptionsText.StartMode.custom)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 300, alignment: .leading)
                    Spacer()
                }
                if startMode == .custom {
                    TextField("Start message", text: Binding(get: { role.startMessage ?? "" }, set: { role.startMessage = $0 }), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...3)
                }
            }

            Divider()

            CrewClaudeSettingsEditor(settings: $role.claude, inherited: defaults, siblingEditable: siblingEditable,
                                     modelConflict: modelConflict)
            VStack(alignment: .leading, spacing: 4) {
                if !role.claude.siblingValues.isEmpty || !defaults.siblingValues.isEmpty {
                    Label(CrewOptionsText.ignoredByHelper, systemImage: "info.circle")
                }
                Label(CrewOptionsText.confirmation, systemImage: "lock")
            }
            .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
            Divider()
            CrewOptionsPreviewView(preview: preview, problem: previewProblem, role: role.name)
        }
        .onAppear { custom = CrewOptionsText.startsCustom(role.startMessage) }
    }
}

/// What the draft would start with: each option and where it comes from, and the line a start types.
struct CrewOptionsPreviewView: View {
    let preview: CrewOptionsPreview?
    let problem: String?
    /// Only this role's; nil for every role.
    let role: String?

    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What it starts with").font(.system(size: typography.heading, weight: .semibold))
            if problem != nil {
                // Said at the top of the page, where the options are.
                Text("Fix the problem at the top of this page to see it.").foregroundStyle(theme.subtext)
            } else if let preview {
                ForEach(preview.roles.filter { role == nil || $0.name == role }, id: \.name) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        if role == nil { Text(entry.name).font(.system(size: typography.emphasis, weight: .semibold)) }
                        ForEach(entry.options, id: \.key) { option in
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    if option.sensitive != nil {
                                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warningText)
                                            .accessibilityLabel("Needs confirmation")
                                    }
                                    Text("\(option.displayTitle): \(option.valueText)").textSelection(.enabled)
                                    Text("(\(option.originText))").foregroundStyle(theme.subtext)
                                }
                                if let reason = option.sensitive {
                                    Text(reason).font(.system(size: typography.caption)).foregroundStyle(theme.warningText)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                        Text(entry.line)
                            .font(.system(size: typography.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.fieldBackground, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                Text(CrewOptionsText.previewCaption)
                    .font(.system(size: typography.caption)).foregroundStyle(theme.subtext)
            } else {
                Text("Preview unavailable.").foregroundStyle(theme.subtext)
            }
        }
    }
}

/// Why the options cannot be previewed or saved as they are (the options file does not read, or a
/// change to it is refused), at the top of the page that sets them rather than at its end.
struct CrewOptionsProblemView: View {
    let preview: CrewOptionsPreview?
    let problem: String?
    /// What the page already says of the options file; not said again.
    var shown: String?

    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        if let text = CrewOptionsText.previewProblem(preview: preview, problem: problem, shown: shown) {
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.system(size: typography.secondary)).foregroundStyle(theme.errorText)
                .textSelection(.enabled)
        }
    }
}
