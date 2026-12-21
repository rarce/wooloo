import Foundation

/// Restarting a crew role's Claude to apply an update (#504): the rules, with no I/O.
///
/// `/restart` refuses in a role (it starts with `--append-system-prompt-file`), so a restart is: `/exit`, wait for the
/// shell, resume the conversation the role was launched with. What is here decides whether a role may be restarted,
/// whether it runs an older Claude than the installed one, what a prompt on the screen holds, and what a restart says
/// of each role. `openspec/changes/crew-restart-update` has the reasons.
enum CrewRestart {
    /// What is typed to end Claude. Core pastes it and presses Enter.
    static let exitText = "/exit"
    /// How long the shell may take to come back after `/exit`.
    static let exitWait: TimeInterval = 20
    /// The terminal labels a launch writes: the version `claude` ran and the pid of that process.
    static let versionLabel = "crew.claude_version"
    static let pidLabel = "crew.claude_pid"

    static let unreadablePrompt = "can't tell whether something is typed in its prompt; exit it by hand and press Bring Up"
    static let manualWay = "exit it by hand and press Bring Up"

    // MARK: Facts

    /// What one `terminal.get` (or a terminal of `terminal.list`) says of a role's terminal.
    struct Facts: Equatable, Sendable {
        var live: Bool
        /// The shell's pid and the foreground process's.
        var shellPid: Int64?
        var foregroundPid: Int64?
        var foregroundArgv: [String]
        /// `status.app` of the program's report, such as `claude-code`.
        var app: String?
        /// The state wooloo shows (`AgentStatusRules.effective`): `working`, `idle`, `done`, `blocked`, `error`…
        var state: String?
        /// A question is open, from the root or a child record (`AgentStatusRules.needsYou`).
        var asking: Bool
        var labels: [String: String]

        init(live: Bool = true, shellPid: Int64? = nil, foregroundPid: Int64? = nil, foregroundArgv: [String] = [],
             app: String? = nil, state: String? = nil, asking: Bool = false, labels: [String: String] = [:]) {
            self.live = live
            self.shellPid = shellPid
            self.foregroundPid = foregroundPid
            self.foregroundArgv = foregroundArgv
            self.app = app
            self.state = state
            self.asking = asking
            self.labels = labels
        }

        /// The conversation the role was launched with (`crew.session`).
        var session: String? { labels["crew.session"] }

        /// The role's own Claude is the program in front: a live terminal whose foreground process is not the shell
        /// and reports as Claude Code, for a Claude role (`CrewMessaging.identify` asks the same).
        var claudeInFront: Bool {
            guard live, labels["crew.kind"] == "claude", app == "claude-code",
                  let front = foregroundPid, front >= 0, front != shellPid else { return false }
            return true
        }
    }

    /// The value of `--resume` or `--session-id` in a Claude's arguments: the conversation it runs. Only its options count
    /// (what follows `--` is the first message); `--fork-session` makes a resume run another conversation.
    static func conversation(inArguments argv: [String]) -> String? {
        let options = Array(argv.prefix { $0 != "--" })
        guard !options.contains("--fork-session") else { return nil }
        return zip(options, options.dropFirst()).first { $0.0 == "--resume" || $0.0 == "--session-id" }?.1
    }

    // MARK: The version a role started with

    /// The version the role's Claude started with, when the terminal still holds that Claude: the foreground pid is the one
    /// recorded **and** its conversation argument is `crew.session` (a pid can be reused after a core stop and start).
    /// Otherwise, or with no label, nil: a stale label can hide a notice, never invent one.
    static func startedVersion(_ facts: Facts) -> CrewClaudeAvailability.Version? {
        guard facts.live, let text = facts.labels[versionLabel], let version = CrewClaudeAvailability.Version(parsing: text),
              let recorded = facts.labels[pidLabel].flatMap(Int64.init), facts.foregroundPid == recorded,
              let session = facts.session, conversation(inArguments: facts.foregroundArgv) == session else { return nil }
        return version
    }

    /// The installed version when the role runs an older one: what "Claude X installed · restart to apply" names.
    static func updateAvailable(_ facts: Facts, installed: CrewClaudeAvailability.Version?) -> CrewClaudeAvailability.Version? {
        guard let installed, let started = startedVersion(facts), started < installed else { return nil }
        return installed
    }

    // MARK: May a role restart

    /// What a screen shows of Claude's prompt (`PromptDraft`), or nil when it has not been read.
    typealias Draft = PromptDraft.Reading

    enum Verdict: Equatable, Sendable {
        /// Safe, as far as what was read says. `sendIf` is the state to hand core's `if`: `idle` only; core takes no `done`.
        case ready(sendIf: String?)
        /// No live terminal: nothing to restart.
        case notRunning
        /// At work: left alone, and asked for again when it is free. Never queued.
        case busy(String)
        /// Not to be restarted, with why.
        case refused(String)

        var isReady: Bool { if case .ready = self { true } else { false } }

        /// The words of a role that is left alone, nil when it is ready or not running.
        var reason: String? {
            switch self {
            case .busy(let why), .refused(let why): why
            case .ready, .notRunning: nil
            }
        }
    }

    /// Whether `facts` may be restarted. `draft` is the reading of the screen, nil while it has not been taken: the
    /// verdict is then what the terminal's facts alone say, and a role that is `ready` still needs the screen read.
    static func verdict(_ facts: Facts, draft: Draft? = nil) -> Verdict {
        guard facts.live else { return .notRunning }
        guard facts.claudeInFront else { return .refused("Claude is not in front") }
        if facts.asking { return .refused("asks a question") }
        let sendIf: String?
        switch facts.state {
        case "working": return .busy("working")
        case "idle": sendIf = "idle"
        case "done": sendIf = nil
        case "blocked": return .refused("asks a question")
        default: return .refused("its state is unknown")
        }
        // The id is typed into a shell line by the resume: one that is not usable refuses before anything is sent.
        guard let session = facts.session, CrewPlanSessions.validSession(session) else {
            return .refused("its conversation id is not usable; \(manualWay)")
        }
        switch draft {
        case .text?: return .refused("has a draft")
        case .unknown?: return .refused(unreadablePrompt)
        case .empty?, nil: return .ready(sendIf: sendIf)
        }
    }

    // MARK: What the roster offers

    /// What a role's row offers: whether a newer Claude is installed than the one it runs, and whether it may restart now.
    struct Offer: Equatable, Sendable {
        /// The installed version, when the role runs an older one.
        let update: CrewClaudeAvailability.Version?
        let verdict: Verdict

        var isReady: Bool { verdict.isReady }

        /// The row's menu item: the update's own name, or the plain one for a role with no usable recorded version.
        var title: String { update == nil ? "Restart Claude" : "Restart to Apply Update" }

        /// The line under the role: only when a newer Claude is installed; says what to do, or why not now.
        var caption: String? {
            guard let update else { return nil }
            let installed = "Claude \(update) installed"
            if let reason = verdict.reason { return installed + " · can't restart: " + reason }
            return installed + " · restart to apply"
        }

        /// What the disabled menu item says.
        var unavailable: String? { verdict.reason.map { "Can't restart now: " + $0 } }
    }

    /// nil for a role with no terminal.
    static func offer(_ facts: Facts, installed: CrewClaudeAvailability.Version?) -> Offer? {
        let verdict = verdict(facts)
        if case .notRunning = verdict { return nil }
        return Offer(update: updateAvailable(facts, installed: installed), verdict: verdict)
    }

    /// The roles "Restart Idle Roles" acts on: those that run an older Claude and may restart, in the order given.
    static func idleRoles<Row>(_ rows: [Row], role: (Row) -> String, offer: (Row) -> Offer?) -> [String] {
        rows.compactMap { row in offer(row).flatMap { $0.update != nil && $0.isReady ? role(row) : nil } }
    }

    // MARK: The exit

    enum ExitStep: Equatable, Sendable {
        case waiting
        /// The shell is in front: Claude is gone, resume.
        case exited
        /// Not back in `exitWait`: nothing more is typed and nothing is resumed.
        case timedOut
    }

    static func exitStep(shellInFront: Bool, waited: TimeInterval, limit: TimeInterval = exitWait) -> ExitStep {
        if shellInFront { return .exited }
        return waited >= limit ? .timedOut : .waiting
    }

    // MARK: What a restart says

    enum Outcome: Equatable, Sendable {
        case restarted(CrewClaudeAvailability.Version?)
        case leftAlone(String)
        case didNotExit
        /// `claude --resume` exited: the role stays stopped, and no new conversation is started.
        case couldNotResume(String)
        /// The plan was not a resume of the conversation that was running.
        case notAResume
        /// Something else went wrong; the words say what.
        case failed(String)
        /// The role exited and was not resumed, whatever the reason (a cancel, a changed file, an error): it is stopped.
        case stopped(String)

        func line(role: String) -> String {
            switch self {
            case .restarted(let version): "\(role) restarted" + (version.map { " on Claude \($0)" } ?? "")
            case .leftAlone(let why): "\(role) left alone: \(why)"
            case .didNotExit:
                "\(role) did not exit within \(Int(CrewRestart.exitWait)) s; check its tab, and press Bring Up once it has"
            case .couldNotResume(let id): "claude could not resume \(id); see its tab"
            case .notAResume: "\(role) would not resume its conversation; press Bring Up to see its plan"
            case .failed(let why): "\(role): \(why)"
            case .stopped(let why): "\(role) exited but was not resumed (\(why)); press Bring Up to resume it"
            }
        }

        var isFailure: Bool {
            switch self {
            case .restarted, .leftAlone: false
            case .didNotExit, .couldNotResume, .notAResume, .failed, .stopped: true
            }
        }
    }

    /// The first of `roles` (name to the conversation that is running) that `plan` would not resume, nil when it resumes
    /// them all. A restart must never start a new conversation, so anything but `.resume(<the conversation running>)` ends it.
    static func firstNotResumed(_ plan: CrewPlan, roles: [String: String]) -> String? {
        for (role, session) in roles.sorted(by: { $0.key < $1.key }) {
            guard let verdict = plan.verdicts.first(where: { CrewBoardText.same($0.role, role) })?.verdict,
                  case .resume(let planned) = verdict, planned == session else { return role }
        }
        return nil
    }
}

extension CrewPlan {
    /// The plan kept to `roles`: their verdicts, their prompt and resume steps, their readable names, and the warnings that
    /// name one of them. A restart runs this and nothing else of what Bring Up would do.
    func restricted(to roles: Set<String>) -> CrewPlan {
        let same = CrewBoardText.same
        func chosen(_ name: String) -> Bool { roles.contains { same($0, name) } }
        func names(_ text: String) -> Bool { roles.contains { CrewPlan.mentions(text, $0) } }
        var plan = CrewPlan()
        plan.verdicts = verdicts.filter { chosen($0.role) }
        plan.readableNames = readableNames.filter(chosen)
        plan.steps = steps.filter { step in
            switch step {
            case .writePrompt(let name, _), .resumeAgent(_, let name, _, _, _): chosen(name)
            case .warn(let message): names(message)
            // A restart never creates a tab, here or on a machine: it does not reach a role that runs on one.
            case .createWorktree, .createTab, .createRemoteTab, .dropRemoteTab, .startAgent, .writeSchema, .seedStatus: false
            }
        }
        return plan
    }

    /// Whether `name` is in `text` as a word: not inside a longer one.
    static func mentions(_ text: String, _ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        var from = text.startIndex
        while let range = text.range(of: name, options: [.caseInsensitive], range: from..<text.endIndex) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            func letter(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false }
            if !letter(before) && !letter(after) { return true }
            from = range.upperBound
        }
        return false
    }
}

/// What a screen shows of Claude Code's prompt box: the last box on the screen, drawn between two rules, whose first line
/// starts with the prompt mark. Nothing but the placeholder in it is `empty`; anything else is `text`; a screen with no such
/// box is `unknown`, which refuses a restart: it never guesses.
enum PromptDraft {
    enum Reading: Equatable, Sendable { case empty, text, unknown }

    private static let marks: Set<Character> = [">", "❯", "›"]
    private static let sides: Set<Character> = ["│", "┃", "|"]
    private static let ruleCharacters: Set<Character> = ["─", "━", "═", "╌", "┄", "╭", "╮", "╰", "╯", "┌", "┐", "└", "┘"]

    static func read(_ screen: String) -> Reading {
        var lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        let rules = lines.indices.filter { isRule(lines[$0]) }
        guard rules.count >= 2, let bottom = rules.last, let top = rules.dropLast().last, bottom - top >= 2 else { return .unknown }
        // Claude Code draws both edges of the box the full width, so a ruled line typed in a draft almost never matches the
        // other edge: a box whose edges differ in width is not read (it could be a draft that holds a rule).
        guard width(lines[top]) == width(lines[bottom]) else { return .unknown }
        let inside = contents(lines[(top + 1)..<bottom])
        guard let first = inside.first, let mark = first.first, marks.contains(mark) else { return .unknown }
        let typed = ([String(first.dropFirst())] + inside.dropFirst()).map { $0.trimmingCharacters(in: .whitespaces) }
        let text = typed.filter { !$0.isEmpty }
        if text.isEmpty || (text.count == 1 && isPlaceholder(text[0])) { return .empty }
        return .text
    }

    private static func width(_ line: String) -> Int { line.trimmingCharacters(in: .whitespaces).count }

    /// A box's edge: a line of nothing but rule characters, at least 8 wide, or one that carries a label, as Claude Code
    /// started with `-n <name>` draws it (`──── mc-dev ─`): rule characters, a space, the name, a space, rule characters
    /// (spaces on both sides of the name).
    /// A line that merely contains rule characters (a prompt, a message) is not an edge.
    private static func isRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 8, trimmed.allSatisfy({ ruleCharacters.contains($0) }) { return true }
        let leading = trimmed.prefix(while: { ruleCharacters.contains($0) })
        let trailing = trimmed.reversed().prefix(while: { ruleCharacters.contains($0) })
        guard leading.count >= 3, !trailing.isEmpty, leading.count + trailing.count < trimmed.count else { return false }
        let label = trimmed.dropFirst(leading.count).dropLast(trailing.count)
        guard label.first == " ", label.last == " " else { return false }
        let name = label.trimmingCharacters(in: .whitespaces)
        return !name.isEmpty && name.count <= 64 && !name.contains(where: { ruleCharacters.contains($0) })
    }

    /// The lines of a box without its side borders, which it has only when every line starts and ends with the same one.
    /// The prompt line of a box without sides starts with the mark, so a `|` or `│` in it, or on a line under it, was typed.
    private static func contents(_ lines: ArraySlice<String>) -> [String] {
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        let hasSides = trimmed.allSatisfy { line in
            line.count >= 2 && line.first == line.last && line.first.map { sides.contains($0) } == true
        }
        return hasSides ? trimmed.map { $0.dropFirst().dropLast().trimmingCharacters(in: .whitespaces) } : trimmed
    }

    /// The dim suggestion Claude shows in an empty prompt: `Try "…"`. The text of a screen has no colors, so a draft typed
    /// as exactly `Try "…"` cannot be told from it and reads as empty: a known limit.
    private static func isPlaceholder(_ text: String) -> Bool {
        text.hasPrefix("Try \"") && text.hasSuffix("\"")
    }
}
