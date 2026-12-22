import Foundation

/// The facts a crew plan is made from, and the plan itself, as herdr-crew's `plan.rs` holds them
/// for a host that already owns the Space (wooloo's embedded mode): the live terminals read as
/// herdr-core's `hc` module reads them (`state_of`), the verdicts and the steps with the words the
/// helper prints for them.

/// One terminal of `terminal.list`, with only what a plan reads. A record without an address is
/// not a terminal here, as in `state_of`; any other field of the wrong type reads as absent.
struct CrewPlanTerminal: Decodable, Equatable, Sendable {
    struct Foreground: Equatable, Sendable {
        var pid: UInt64?
        var name: String?
        var argv: [String]?
        /// The process's own directory (physical), which the top-level `cwd` is not.
        var cwd: String?

        init(pid: UInt64? = nil, name: String? = nil, argv: [String]? = nil, cwd: String? = nil) {
            self.pid = pid
            self.name = name
            self.argv = argv
            self.cwd = cwd
        }
    }

    var address: String
    var state: String?
    var labels: [String: String]
    var pid: UInt64?
    var createdMs: UInt64?
    var cwd: String?
    var foreground: Foreground?
    /// `status.app` of an OSC 7501 report, such as `claude-code`.
    var statusApp: String?
    /// `status.state` (`working`, `idle`, `blocked`, …), when it reports one.
    var statusState: String?
    /// The list shows it but its own record could not be read (the machine it is on did not answer): what is known of it is the
    /// list's, which may lack its foreground. Never set by decoding.
    var unread = false

    init(address: String, state: String? = "live", labels: [String: String] = [:], pid: UInt64? = nil,
         createdMs: UInt64? = nil, cwd: String? = nil, foreground: Foreground? = nil, statusApp: String? = nil,
         statusState: String? = nil) {
        self.address = address
        self.state = state
        self.labels = labels
        self.pid = pid
        self.createdMs = createdMs
        self.cwd = cwd
        self.foreground = foreground
        self.statusApp = statusApp
        self.statusState = statusState
    }

    private struct Key: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    /// A value that is `nil` instead of an error when it is not of type `Value`.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(Value.self) }
    }

    private static func integer(_ container: KeyedDecodingContainer<Key>, _ key: String) -> UInt64? {
        (try? container.decodeIfPresent(Lossy<UInt64>.self, forKey: Key(key)))?.value
    }

    private static func text(_ container: KeyedDecodingContainer<Key>, _ key: String) -> String? {
        (try? container.decodeIfPresent(Lossy<String>.self, forKey: Key(key)))?.value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        guard let address = Self.text(container, "address") else {
            throw DecodingError.keyNotFound(Key("address"), .init(codingPath: decoder.codingPath, debugDescription: "no address"))
        }
        self.address = address
        state = Self.text(container, "state")
        pid = Self.integer(container, "pid")
        createdMs = Self.integer(container, "created_ms")
        cwd = Self.text(container, "cwd")
        if let labels = (try? container.decodeIfPresent([String: Lossy<String>].self, forKey: Key("labels"))) ?? nil {
            self.labels = labels.compactMapValues(\.value)
        } else {
            labels = [:]
        }
        if let nested = (try? container.nestedContainer(keyedBy: Key.self, forKey: Key("foreground"))) {
            let argv = (try? nested.decodeIfPresent([Lossy<String>].self, forKey: Key("argv"))) ?? nil
            foreground = Foreground(pid: Self.integer(nested, "pid"), name: Self.text(nested, "name"),
                                    argv: argv.map { $0.compactMap(\.value) }, cwd: Self.text(nested, "cwd"))
        } else {
            foreground = nil
        }
        if let nested = (try? container.nestedContainer(keyedBy: Key.self, forKey: Key("status"))) {
            statusApp = Self.text(nested, "app")
            statusState = Self.text(nested, "state")
        } else {
            statusApp = nil
            statusState = nil
        }
    }

    /// `terminal.list`'s result: its terminals, those without an address left out.
    struct List: Decodable, Sendable {
        let terminals: [CrewPlanTerminal]

        private struct Element: Decodable {
            let terminal: CrewPlanTerminal?
            init(from decoder: Decoder) throws { terminal = try? CrewPlanTerminal(from: decoder) }
        }

        private enum CodingKeys: String, CodingKey { case terminals }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            terminals = try container.decode([Element].self, forKey: .terminals).compactMap(\.terminal)
        }
    }

    func label(_ key: String) -> String? { labels[key] }

    /// What choosing the crew's hub reads of it.
    var star: CrewStarHealth.Terminal { .init(address: address, state: state, labels: labels) }

    /// What it says of the hub, when it is the hub's (`CrewStarHealth.hub`). One that could not be read says nothing.
    var hubRead: CrewStarHealth.Read {
        unread ? .failed : .record(.init(state: state, pid: pid, frontPid: foreground?.pid, argv: foreground?.argv,
                                         name: foreground?.name, app: statusApp))
    }

    /// The shell itself is in the foreground: nothing runs in it.
    var shellInFront: Bool {
        if let front = foreground?.pid, let pid { return front == pid }
        return false
    }
}

/// The crew's state from its Space's terminals, `hc::state_of`: its tabs, its panes and the agents
/// running in them.
struct CrewPlanState: Equatable, Sendable {
    struct Tab: Equatable, Sendable {
        let id: String
        let label: String
        /// Its terminal is on a machine: `id` is then its address.
        var onMachine = false
    }

    struct Pane: Equatable, Sendable {
        let id: String
        let tabID: String
        /// `crew.session`: the Claude conversation that can be resumed.
        let agentSession: String?
        /// `crew.kind`.
        let sessionAgent: String?
        /// `crew.agent`: the role whose agent the terminal was launched for. A terminal that never had
        /// an agent launched has none.
        var launchedAgent: String?
        /// The terminal is bound to the core that made it (`crew.core`): without that, no role
        /// started in it can message a peer.
        var hasCore = true
        /// A live Claude whose name is `<role>-<conversation>`, as the helper named it: the prompt
        /// it recorded cites the helper's own `wooloo-peer`.
        var helperNamed = false
    }

    struct Agent: Equatable, Sendable {
        let kind: String?
        let name: String?
        let tabID: String
        let paneID: String
    }

    struct Workspace: Equatable, Sendable {
        let id: String
        var tabs: [Tab]
        var panes: [Pane]
    }

    var workspace: Workspace?
    var agents: [Agent]

    init(workspace: Workspace? = nil, agents: [Agent] = []) {
        self.workspace = workspace
        self.agents = agents
    }

    func agent(inTab tabID: String) -> Agent? { agents.first { CrewBoardText.same($0.tabID, tabID) } }
}

/// What a role's plan says: the words of herdr-crew's `Verdict`.
enum CrewPlanVerdict: Equatable, Sendable {
    case create
    case occupied(String)
    case noAgent
    /// The role's recorded conversation resumes.
    case resume(String)
    case repair
    case leaveAlone(String)
    /// The user chose a new conversation over the recorded one.
    case new

    /// The action a plan reply names it by.
    var action: String {
        switch self {
        case .create: "create"
        case .occupied: "running"
        case .noAgent: "stopped"
        case .resume: "resume"
        case .repair: "repair"
        case .leaveAlone: "skip"
        case .new: "new"
        }
    }

    /// `Verdict`'s `Display`.
    var text: String {
        switch self {
        case .create: "create"
        case .occupied(let why): "occupied (\(why))"
        case .noAgent: "no agent"
        case .resume(let session): "resume (session \(session))"
        case .repair: "repair"
        case .leaveAlone(let why): "leave alone (\(why))"
        case .new: "new conversation"
        }
    }
}

/// A pane a step acts on: an existing one, or the first pane of a tab the plan creates.
enum CrewPlanPane: Equatable, Sendable {
    case existing(String)
    case ofTab(String)

    /// `PaneRef`'s `Display`.
    var text: String {
        switch self {
        case .existing(let id): id
        case .ofTab(let label): "<pane of \"\(label)\">"
        }
    }
}

/// What start would do, in order. Prompt, schema and board contents are not here: they are made
/// when the step runs.
enum CrewPlanStep: Equatable, Sendable {
    case createWorktree(name: String, path: String, remote: String, branch: String)
    case createTab(workspace: String, label: String, cwd: String)
    /// The same on another machine: `cwd` is the role's root there, and the tab's terminal is made with `terminal.run on:`.
    case createRemoteTab(machine: String, workspace: String, label: String, cwd: String)
    /// Ends a remote role's terminal whose hub is gone (`CrewRemoteHub.judge`): killed on its machine, before the same plan makes it again
    /// with the conversation it had. Its text is what the plan, its token and a Revoke's fingerprint say of it.
    case dropRemoteTab(CrewRemoteHub.Replacement)
    case writePrompt(name: String, path: String)
    /// Starts the role's agent in a tab the plan has just created or in the one it names.
    case startAgent(args: [String], name: String, pane: CrewPlanPane, prompt: String, message: String?)
    case resumeAgent(args: [String], name: String, pane: CrewPlanPane, prompt: String, session: String)
    case writeSchema(path: String)
    case seedStatus(path: String)
    case warn(String)

    /// `Step`'s `Display`.
    var text: String {
        switch self {
        case .createWorktree(let name, let path, let remote, let branch):
            "create the worktree of \(name) in \(path) from \(remote)/\(branch)"
        case .createTab(let workspace, let label, let cwd):
            "create tab \"\(label)\" in \(workspace) (\(cwd))"
        case .createRemoteTab(let machine, let workspace, let label, let cwd):
            "create tab \"\(label)\" in \(workspace) on \(machine) (\(cwd))"
        case .dropRemoteTab(let replacement): replacement.text
        case .writePrompt(_, let path): "write \(path)"
        case .resumeAgent(_, let name, let pane, _, let session):
            "resume \(name) in \(pane.text) (session \(session))"
        case .startAgent(let args, let name, let pane, _, _):
            args.isEmpty
                ? "start \(name) in \(pane.text)"
                : "start \(name) (claude, [\(args.map(CrewBoardText.debugQuoted).joined(separator: ", "))]) in \(pane.text)"
        case .writeSchema(let path): "write \(path)"
        case .seedStatus(let path): "seed \(path)"
        case .warn(let message): "warning: \(message)"
        }
    }

    var warning: String? {
        if case .warn(let message) = self { message } else { nil }
    }
}

/// The plan of a crew: a verdict for each role, in manifest order, and the steps.
struct CrewPlan: Equatable, Sendable {
    var verdicts: [(role: String, verdict: CrewPlanVerdict)] = []
    var steps: [CrewPlanStep] = []
    /// The roles whose conversation `claude` names after the role alone (`CrewConversationNames`); a
    /// start names every other one `<role>-<conversation>`. Not part of what a plan says, only of how
    /// its steps are carried out.
    var readableNames: Set<String> = []
    /// What the person must accept before this start (a role is about to run on a machine): empty for a crew with no
    /// role on another machine, and for one that accepted these exact words.
    var consents: [CrewHostsConsent.Request] = []
    /// The machines the hosts file no longer names that can still reach the hub (`CrewRemoteHub.strays`).
    var strays: [String] = []
    /// The warnings that are true only until the start does what the plan says (a hub at a shell that it resumes): the preview says them,
    /// the start's own reply does not.
    var untilStarted: Set<String> = []
    /// The roles left alone that a new conversation would start: only what holds the recorded one keeps them (`CrewPlanner.claim`).
    var freshStartsIt: Set<String> = []

    static func == (lhs: CrewPlan, rhs: CrewPlan) -> Bool {
        lhs.steps == rhs.steps && lhs.consents == rhs.consents && lhs.strays == rhs.strays && lhs.verdicts.count == rhs.verdicts.count
            && zip(lhs.verdicts, rhs.verdicts).allSatisfy { $0.role == $1.role && $0.verdict == $1.verdict }
    }

    var warnings: [String] { steps.compactMap(\.warning) }

    /// The steps that change something: all but the warnings.
    var actions: [CrewPlanStep] { steps.filter { $0.warning == nil } }
}
