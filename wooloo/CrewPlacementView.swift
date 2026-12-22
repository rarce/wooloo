import SwiftUI

/// The places of a crew's roles while its sheet is open: what is chosen for each, what is being saved, and what a machine did not answer.
@MainActor
final class CrewPlacementModel: ObservableObject {
    /// What the picker reads and saves, replaced in tests.
    struct Work {
        var load: @MainActor () async throws -> CrewPlacementFacts
        var save: @MainActor (_ role: String, _ from: String?, _ to: CrewPlacementChange.Place?,
                              _ accepted: CrewPlacementChange.Unanswered?) async throws -> CrewPlacementChange.Outcome
    }

    /// What the person chose and did not save yet.
    struct Choice: Equatable {
        var machine: String?
        var folder = ""
    }

    struct Said: Equatable {
        let lines: [String]
        let failed: Bool
    }

    struct Question: Equatable {
        let place: CrewPlacementChange.Place?
        let unanswered: CrewPlacementChange.Unanswered
    }

    @Published private(set) var facts: CrewPlacementFacts?
    @Published private(set) var choices: [String: Choice] = [:]
    @Published private(set) var said: [String: Said] = [:]
    @Published private(set) var questions: [String: Question] = [:]
    /// What is waited for, as the sheet says it.
    @Published private(set) var saving: String?
    /// Said to VoiceOver on a result.
    var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    /// Without an answer the picker is not offered, or keeps what it knew.
    func load(_ work: Work) async {
        guard saving == nil, let read = try? await work.load(), saving == nil else { return }
        facts = read
        choices = choices.filter { read.roles.contains($0.key) && isPending($0.key) }
    }

    func choice(of role: String) -> Choice {
        if let choice = choices[role] { return choice }
        let place = facts?.place(of: role)
        return Choice(machine: place?.machine, folder: place?.root ?? "")
    }

    func choose(_ choice: Choice, for role: String) {
        guard saving == nil, choice != self.choice(of: role) else { return }
        choices[role] = choice
        (said[role], questions[role]) = (nil, nil)
    }

    /// Whether something is chosen that is not where the role is: the crew would start it in its old place.
    func isPending(_ role: String) -> Bool {
        guard let facts, let choice = choices[role] else { return false }
        let place = facts.place(of: role)
        return choice.machine != place?.machine || (choice.machine != nil && choice.folder != place?.root)
    }

    var pending: [String] { (facts?.roles ?? []).filter(isPending) }

    /// Forgets what was chosen for a role, or for all of them.
    func putBack(_ role: String? = nil) {
        guard saving == nil else { return }
        for role in role.map({ [$0] }) ?? Array(Set(choices.keys).union(questions.keys)) {
            (choices[role], questions[role], said[role]) = (nil, nil, nil)
        }
    }

    func save(_ role: String, to place: CrewPlacementChange.Place?, accepted: CrewPlacementChange.Unanswered? = nil, _ work: Work) async {
        guard saving == nil, let facts else { return }
        let old = facts.hosts.machine(of: role)
        saving = old.map { "Checking \($0)…" } ?? "Saving…"
        (said[role], questions[role]) = (nil, nil)
        defer { saving = nil }
        do {
            switch try await work.save(role, old, place, accepted) {
            case .saved(let hosts, let warnings):
                self.facts?.hosts = hosts
                choices[role] = nil
                let done = place.map { "\(role) runs on \($0.machine) the next time the crew starts." } ?? "\(role) runs on this Mac the next time the crew starts."
                tell(role, Said(lines: [done] + warnings.map { $0.hasSuffix(".") ? $0 : $0 + "." }, failed: false))
            case .renamed(let hosts):
                self.facts?.hosts = hosts
                choices[role] = nil
                tell(role, Said(lines: ["The name was corrected. \(role) goes on as it was."], failed: false))
            case .unanswered(let unanswered):
                questions[role] = Question(place: place, unanswered: unanswered)
                announce(unanswered.question)
            }
        } catch {
            tell(role, Said(lines: [CrewPlacementFacts.words(error)], failed: true))
        }
    }

    private func tell(_ role: String, _ what: Said) {
        said[role] = what
        announce(what.lines.joined(separator: " "))
    }
}

/// Where a role runs: this Mac or a machine of herdr-core, and the project's folder there.
struct CrewPlacementPage: View {
    let role: String
    /// The role is in the crew's file under this name: one that is not saved yet has nothing to place.
    let isSaved: Bool
    @ObservedObject var model: CrewPlacementModel
    let work: CrewPlacementModel.Work
    @State private var confirming: CrewPlacementModel.Question?
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem = model.facts?.problem {
                warning(problem)
            } else if !isSaved {
                note("Save the crew first, then choose where this role runs.")
            } else if let facts = model.facts {
                if let why = facts.staysHere(role) { note(why) } else { form(facts) }
            }
        }
        .alert("Move \(role) anyway?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { question in
            Button("Cancel", role: .cancel) {}
            Button("Move Anyway", role: .destructive) { save(question.place, accepted: question.unanswered) }
        } message: { question in
            Text(question.unanswered.question + " " + question.unanswered.risk)
        }
    }

    @ViewBuilder private func form(_ facts: CrewPlacementFacts) -> some View {
        let choice = model.choice(of: role), change = facts.change(of: role, to: choice.machine, folder: choice.folder)
        title("Runs on")
        Picker("Runs on", selection: Binding(get: { choice.machine }, set: { pick($0, facts) })) {
            ForEach(facts.options(for: role)) { option in
                Text(option.title).tag(option.machine).selectionDisabled(option.why != nil)
            }
        }
        .labelsHidden().fixedSize()
        if let machine = choice.machine {
            title("Folder on \(machine)")
            TextField("Folder on \(machine)", text: Binding(get: { model.choice(of: role).folder }, set: { model.choose(.init(machine: machine, folder: $0), for: role) }),
                      prompt: Text(verbatim: "/home/you/project"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: typography.body, design: .monospaced))
                .autocorrectionDisabled()
        }
        if let place = facts.place(of: role), choice.machine == place.machine, let renamed = facts.renamedNote(of: role) { warning(renamed) }
        switch change {
        case .none: EmptyView()
        case .incomplete(let missing): note(missing)
        case .ready(let action, let place):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(facts.notes(of: role, to: place), id: \.self) { note($0) }
            }
            if model.questions[role] == nil {
                HStack {
                    Button(action) { save(place) }
                    if model.isPending(role) { Button("Cancel") { model.putBack(role) } }
                }
            }
        }
        if let question = model.questions[role] {
            warning(question.unanswered.question + " Nothing was changed.")
            HStack {
                Button("Try Again") { save(question.place) }
                Button("Cancel") { model.putBack(role) }
                Button("Move Anyway…") { confirming = question }
            }
        }
        if let said = model.said[role] {
            ForEach(Array(said.lines.enumerated()), id: \.offset) { index, line in
                if said.failed || index > 0 { warning(line) } else { Label(line, systemImage: "checkmark.circle").fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private func pick(_ machine: String?, _ facts: CrewPlacementFacts) {
        let place = facts.place(of: role)
        // A folder that was typed goes along to another machine; the role's own machine has the one it had.
        let isThere = machine == place?.machine || machine != nil && machine == facts.newName(of: role)
        let folder = isThere ? place?.root ?? "" : model.choice(of: role).machine == place?.machine ? "" : model.choice(of: role).folder
        model.choose(.init(machine: machine, folder: folder), for: role)
    }

    private func save(_ place: CrewPlacementChange.Place?, accepted: CrewPlacementChange.Unanswered? = nil) {
        Task { await model.save(role, to: place, accepted: accepted, work) }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: typography.emphasis, weight: .semibold))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: typography.secondary)).foregroundStyle(theme.subtext)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.system(size: typography.secondary)).foregroundStyle(theme.warningText)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
