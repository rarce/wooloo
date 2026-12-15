import SwiftUI

/// Creates a crew in the project, in the Crew sheet: the workflow, the name, where the roles work, the
/// models, what goes into `.gitignore`, and what the crew starts with, without a terminal. Creating
/// writes `.herdr/crew.toml`; starting is the plan's own button, with its confirmations.
struct CrewSetupAssistantView: View {
    @StateObject private var model: CrewSetupModel
    /// Called with what was created, and whether to go on to the plan.
    let created: (CrewSetupWriter.Created, _ preview: Bool) -> Void
    /// A crew.toml appeared meanwhile: the sheet reads the project again and moves on.
    let appeared: () -> Void
    /// Opens the editor with an empty crew, to define the roles by hand.
    let defineManually: () -> Void

    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    init(root: String, services: CrewSetupServices,
         created: @escaping (CrewSetupWriter.Created, Bool) -> Void, appeared: @escaping () -> Void = {},
         defineManually: @escaping () -> Void) {
        _model = StateObject(wrappedValue: CrewSetupModel(root: root, services: services))
        self.created = created
        self.appeared = appeared
        self.defineManually = defineManually
    }

    /// What the base check and the preview depend on, so that each is made again only when that changes.
    private struct BaseKey: Hashable {
        let base: String
        let wanted: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(CrewSetupWords.otherAgents)
                        .font(.system(size: typography.secondary)).foregroundStyle(.secondary)
                    if let failure = model.failure, model.context == nil {
                        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(theme.errorText)
                    }
                    workflow
                    nameField
                    if model.form.preset.checkout != .shared { checkout }
                    modelsField
                    gitignoreField
                    review
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            actions
        }
        .task { await model.load() }
        .task(id: BaseKey(base: model.form.trimmedBase, wanted: model.usesWorktrees)) { await model.refreshBase() }
        .task(id: PreviewKey(setup: model.setup, ready: model.blocker == nil)) { await model.refreshPreview() }
    }

    private struct PreviewKey: Hashable {
        let setup: CrewSetup
        let ready: Bool
    }

    // MARK: Fields

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: typography.emphasis, weight: .semibold))
    }

    private var workflow: some View {
        VStack(alignment: .leading, spacing: 8) {
            title("Workflow")
            ForEach(CrewPreset.allCases) { preset in
                Button { model.form.preset = preset } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: model.form.preset == preset ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(model.form.preset == preset ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title)
                            Text(preset.summary).font(.system(size: typography.caption)).foregroundStyle(.secondary)
                            Text(preset.roles.map(\.suffix).joined(separator: ", "))
                                .font(.system(size: typography.caption, design: .monospaced)).dimForeground()
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(model.form.preset == preset ? [.isButton, .isSelected] : .isButton)
            }
        }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 4) {
            title("Name")
            TextField("Name", text: $model.form.name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .labelsHidden()
                .accessibilityLabel("Crew name")
            if !CrewSetup.isValidName(model.form.name) {
                Text("Lowercase letters, digits, - and _, starting with a letter, up to \(CrewSetup.maxNameBytes) characters.")
                    .font(.system(size: typography.caption)).foregroundStyle(theme.errorText)
            } else {
                Text("The roles are named after it: \(model.form.preset.roles.map { "\(model.form.name)-\($0.suffix)" }.joined(separator: ", ")).")
                    .font(.system(size: typography.caption)).foregroundStyle(.secondary)
            }
        }
    }

    private var checkout: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("Where the roles work")
            if model.form.preset.checkout == .either {
                Toggle("Developer and reviewer in separate worktrees", isOn: $model.form.separateWorktrees)
                    .disabled(!model.form.choosesCheckout(model.context))
            }
            if model.context?.hasRemote == false {
                Text(model.form.preset.checkout == .worktrees
                     ? "Worktrees start from a remote branch, and this project has no Git remote. Add one, or choose another workflow."
                     : "This project has no Git remote, so every role shares the main checkout.")
                    .font(.system(size: typography.caption))
                    .foregroundStyle(model.form.preset.checkout == .worktrees ? theme.errorText : Color.secondary)
            } else if model.usesWorktrees {
                HStack {
                    Text("Start from")
                    TextField("origin/main", text: $model.form.base)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 240).accessibilityLabel("Branch worktrees start from")
                }
                baseStatus
                Text("Worktrees start from a remote branch, not from uncommitted local changes. Nothing is fetched while setting up.")
                    .font(.system(size: typography.caption)).foregroundStyle(.secondary)
            } else {
                Text("Every role works in the main checkout. Only the one that edits should change files.")
                    .font(.system(size: typography.caption)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var baseStatus: some View {
        if let status = model.baseStatus, status.base == model.form.trimmedBase {
            if let problem = status.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.errorText)
                    .font(.system(size: typography.caption))
            } else if !status.known {
                VStack(alignment: .leading, spacing: 4) {
                    Label(CrewWorktreeBase.unfetched(status.base), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(theme.warningText).font(.system(size: typography.caption))
                    Toggle("Use it anyway", isOn: $model.form.useUnfetchedBase)
                }
            }
        } else if !model.form.trimmedBase.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking the branch…").font(.system(size: typography.caption)).foregroundStyle(.secondary)
            }
        }
    }

    private var modelsField: some View {
        VStack(alignment: .leading, spacing: 4) {
            title("Models")
            Picker("Models", selection: $model.form.models) {
                Text("Inherit").tag(CrewSetup.Models.inherit)
                ForEach(CrewModelProfile.all) { profile in Text(profile.title).tag(CrewSetup.Models.profile(profile.id)) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
            .accessibilityLabel("Models")
            Text(model.form.models.profile?.detail ?? "No model settings: every role uses Claude Code's own defaults.")
                .font(.system(size: typography.caption)).foregroundStyle(.secondary)
        }
    }

    private var gitignoreField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Ignore generated crew files in .gitignore", isOn: $model.form.ignore)
            Text(CrewSetupWords.ignoreHelp).font(.system(size: typography.caption)).foregroundStyle(.secondary)
        }
    }

    // MARK: Review

    private var review: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            title("Review")
            claudeRow
            if model.usesWorktrees {
                Label(CrewSetupWords.trustNote, systemImage: "lock.shield")
                    .font(.system(size: typography.secondary)).foregroundStyle(.secondary)
            }
            switch model.preview {
            case .none: EmptyView()
            case .problem(let problem):
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.errorText)
            case .ready(let preview):
                if let warning = preview.warning {
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(theme.warningText)
                        .font(.system(size: typography.secondary))
                }
                if let problem = preview.gitignoreProblem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.warningText)
                        .font(.system(size: typography.secondary))
                }
                DisclosureGroup(".gitignore") {
                    Text(preview.gitignoreAddition.isEmpty ? "Nothing to add." : preview.gitignoreAddition)
                        .font(.system(size: typography.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                DisclosureGroup(".herdr/crew.toml") {
                    ScrollView(.horizontal) {
                        Text(preview.rendering.text)
                            .font(.system(size: typography.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder private var claudeRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let row = model.claudeRow {
                Image(systemName: row.isReady ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(row.isReady ? Color.secondary : theme.warningText).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                    ForEach(row.problems, id: \.self) {
                        Text($0).font(.system(size: typography.caption)).foregroundStyle(theme.warningText)
                    }
                    ForEach(row.unknowns, id: \.self) {
                        Text($0).font(.system(size: typography.caption)).foregroundStyle(.secondary)
                    }
                    if row.isReady {
                        Text("Found, new enough, signed in, and it lists the options the roles start with.")
                            .font(.system(size: typography.caption)).foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
                Text("Checking claude…").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Check Again") { Task { await model.checkClaude(refresh: true) } }
                .disabled(model.checkingClaude)
        }
    }

    // MARK: Actions

    private var actions: some View {
        HStack {
            Button("Define Roles Manually…") { defineManually() }
            Spacer()
            if let failure = model.createFailure {
                Text(failure).font(.system(size: typography.caption)).foregroundStyle(theme.errorText)
                    .lineLimit(2).frame(maxWidth: 300, alignment: .trailing).textSelection(.enabled)
            } else if let blocker = model.blocker {
                Text(blocker).font(.system(size: typography.caption)).foregroundStyle(.secondary)
                    .lineLimit(2).frame(maxWidth: 300, alignment: .trailing)
            }
            if model.creating { ProgressView().controlSize(.small) }
            Button("Create Crew") { create(preview: false) }.disabled(!model.canCreate)
            Button("Create and Preview Start…") { create(preview: true) }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!model.canCreate)
                .help("Creates the crew, then shows what starting it does, with its confirmations")
        }
        .padding()
        .padding(.trailing, 10)
    }

    private func create(preview: Bool) {
        Task {
            if let result = await model.create() {
                created(result, preview)
            } else if model.crewAppeared {
                appeared()
            }
        }
    }
}
