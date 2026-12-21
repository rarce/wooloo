import Foundation

/// What the setup assistant reads of the project before it asks anything.
struct CrewSetupContext: Equatable, Sendable {
    /// The main checkout's folder name, which the crew's name is suggested from.
    var folder: String
    /// Whether the project has a Git remote, which worktrees start from.
    var hasRemote: Bool
    /// The remote branch worktrees would start from by default.
    var defaultBase: String?
}

/// What Git says of the base the person typed.
struct CrewSetupBaseStatus: Equatable, Sendable {
    var base: String
    /// Why it cannot be used; nil when it can.
    var problem: String?
    /// Whether it is among the remote branches already fetched.
    var known: Bool
}

/// The assistant's fields and what follows from them, without any view or any file: the defaults of
/// each workflow, what is asked of the person and what blocks Create.
struct CrewSetupForm: Equatable, Sendable {
    var preset: CrewPreset = .solo
    var name = ""
    /// Review only: development and review in worktrees of their own, rather than the main checkout.
    var separateWorktrees = true
    var base = ""
    /// The person accepted a base that is not among the fetched remote branches.
    var useUnfetchedBase = false
    /// `herdr-crew init`'s default models are the balanced ones; here that is the phase 10 profile.
    var models: CrewSetup.Models = .profile("balanced")
    var ignore = true

    init(context: CrewSetupContext? = nil) {
        guard let context else { return }
        name = CrewSetup.suggestedName(folder: context.folder)
        base = context.defaultBase ?? ""
        separateWorktrees = context.hasRemote && context.defaultBase != nil
    }

    /// This form with the project's answers in the fields the person has not touched yet.
    func filled(from context: CrewSetupContext) -> CrewSetupForm {
        let initial = CrewSetupForm()
        var merged = CrewSetupForm(context: context)
        if preset != initial.preset { merged.preset = preset }
        if name != initial.name { merged.name = name }
        if separateWorktrees != initial.separateWorktrees { merged.separateWorktrees = separateWorktrees }
        if base != initial.base { merged.base = base }
        if useUnfetchedBase != initial.useUnfetchedBase { merged.useUnfetchedBase = useUnfetchedBase }
        if models != initial.models { merged.models = models }
        if ignore != initial.ignore { merged.ignore = ignore }
        return merged
    }

    /// Whether the crew's developers and reviewer get worktrees of their own.
    func usesWorktrees(_ context: CrewSetupContext?) -> Bool {
        switch preset.checkout {
        case .shared: false
        case .either: separateWorktrees && context?.hasRemote == true
        case .worktrees: true
        }
    }

    /// Whether the person can choose between worktrees and the main checkout.
    func choosesCheckout(_ context: CrewSetupContext?) -> Bool { preset.checkout == .either && context?.hasRemote == true }

    var trimmedBase: String { base.trimmingCharacters(in: .whitespacesAndNewlines) }

    func setup(_ context: CrewSetupContext?) -> CrewSetup {
        CrewSetup(preset: preset, name: name, base: usesWorktrees(context) ? trimmedBase : nil, models: models, ignore: ignore)
    }

    /// The flags `claude` must list for the crew this form makes, before there is a preview to count
    /// them from: the ones every start line has, the permission mode wooloo passes unless a file says
    /// otherwise (every crew has one), and those a models profile adds.
    var requiredFlags: Set<String> {
        CrewClaudeAvailability.baseFlags.union(["--permission-mode"])
            .union(models == .inherit ? [] : ["--model", "--effort", "--fallback-model"])
    }

    /// A reason as Git or the helper words it, capitalised and ended.
    private static func sentence(_ text: String) -> String { text.prefix(1).uppercased() + String(text.dropFirst()) + "." }

    /// Why Create is off, for next to the button; nil when the crew can be created.
    func blocker(_ context: CrewSetupContext?, baseStatus: CrewSetupBaseStatus?) -> String? {
        guard let context else { return "Reading the project…" }
        if !CrewSetup.isValidName(name) { return "The name must match [a-z][a-z0-9_-]{0,\(CrewSetup.maxNameBytes - 1)}." }
        guard usesWorktrees(context) else { return nil }
        if !context.hasRemote { return Self.sentence(CrewWorktreeBase.noRemote) }
        if trimmedBase.isEmpty { return "Choose the remote branch the worktrees start from, such as origin/main." }
        if let problem = setup(context).problem { return Self.sentence(problem) }
        guard let baseStatus, baseStatus.base == trimmedBase else { return "Checking the branch…" }
        if let problem = baseStatus.problem { return Self.sentence(problem) }
        if !baseStatus.known && !useUnfetchedBase { return "\(trimmedBase) is not among the fetched remote branches: fetch it, or choose Use it anyway." }
        return nil
    }
}

/// The words of the assistant.
enum CrewSetupWords {
    static let otherAgents = "This assistant makes crews of Claude Code sessions with the board kept in the project and one tab per role. "
        + "Crews of other agents (Codex, pi, agy), tree topologies and wiki memory need the herdr-crew command-line tool, installed separately: run herdr-crew up in a terminal in the project."

    static let trustNote = "Claude Code asks whether to trust each new folder the first time it opens in it, and every worktree is a new folder. "
        + "Answer it in that role's terminal; the role's first message waits for you."

    static let ignoreHelp = "Adds the files Crew generates (the board, prompts and, with worktrees, the worktrees folder) to .gitignore as one block at the end. "
        + "Your own lines are not changed, and a rule that is already there is not added again."
}

extension CrewSetupWords {
    /// What to say once the crew is created: what creating did, after anything that reading the crew
    /// again or planning its start already said, so that neither hides the other.
    static func outcome(of created: CrewSetupWriter.Created, after said: (text: String, isError: Bool)?) -> (text: String, isError: Bool) {
        var note: (text: String, isError: Bool)
        switch created.ignore {
        case .failed(let text): note = (text, true)
        case .updated: note = ("Created \(CrewManifest.file) and added its rules to .gitignore.", false)
        case .current, .skipped: note = ("Created \(CrewManifest.file).", false)
        }
        if let warning = created.warning { note.text += " " + warning }
        guard let said else { return note }
        return (said.text + "\n" + note.text, said.isError || note.isError)
    }
}

/// How the assistant shows what is known of `claude`.
struct CrewSetupClaudeRow: Equatable, Sendable {
    /// "claude 2.1.347", or nil when it was not found or its version could not be read.
    var title: String
    /// What to fix before the roles can start well.
    var problems: [String]
    /// What could not be told.
    var unknowns: [String]

    var isReady: Bool { problems.isEmpty && unknowns.isEmpty }

    static func make(_ report: CrewClaudeAvailability.Report) -> CrewSetupClaudeRow {
        let found = report.problems
        let title: String
        if report.path == nil {
            title = "claude was not found"
        } else if let version = report.version {
            title = "claude \(version)"
        } else {
            title = "claude, version unknown"
        }
        return CrewSetupClaudeRow(title: title, problems: found.filter { $0.severity == .problem }.map(\.message),
                                  unknowns: found.filter { $0.severity == .unknown }.map(\.message))
    }
}

/// What the assistant needs of the machine, so that tests can answer without Git, files or `claude`.
struct CrewSetupServices: Sendable {
    var context: @Sendable (_ root: String) async throws -> CrewSetupContext
    var checkBase: @Sendable (_ root: String, _ base: String) async -> CrewSetupBaseStatus
    var preview: @Sendable (_ setup: CrewSetup, _ root: String) async throws -> CrewSetupWriter.Preview
    var create: @Sendable (_ setup: CrewSetup, _ root: String) async throws -> CrewSetupWriter.Created
    /// What is known of `claude`; `refresh` forgets what was cached and checks again.
    var claude: @Sendable (_ required: Set<String>, _ refresh: Bool) async -> CrewClaudeAvailability.Report
}
