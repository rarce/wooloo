import Foundation

/// The health of a crew with roles on other machines, a star around its hub (`openspec/changes/crew-remote-hosts/design.md`, "Phase 4",
/// H2, H3, H5): which hub a role names and whether it can reach it, what is in front of the hub's terminal, and which core launched a
/// role. Pure and Foundation-only: the plan, a save and `wooloo-crew` share it, and the helper compiles it without the app.
enum CrewStarHealth {
    // MARK: Labels

    /// On the hub's own terminal: a machine may have been given access to it.
    static let markLabel = "crew.remote"
    /// On a role on a machine: the hub's address on the core that launched it.
    static let hubLabel = "crew.hub"
    /// On a role on a machine: the nonce (`crew.core`) of the hub's terminal. Not the core's id, which is `serverLabel`.
    static let coreLabel = "crew.hub.core"
    /// On a role on a machine: the permanent id of the core that launched it, which decides whose role it is (`origin`).
    static let serverLabel = "crew.hub.server"
    /// On a role on a machine: the session that launched it, for the texts a person reads.
    static let sessionLabel = "crew.hub.session"

    // MARK: The link of a role to its hub

    /// A hub: its address and, when it is known, the nonce its terminal was made with (`crew.core`). Compared as a whole.
    struct Identity: Equatable, Sendable {
        let address: String
        let core: String?

        init(address: String, core: String? = nil) {
            self.address = address
            self.core = core.flatMap { $0.isEmpty ? nil : $0 }
        }

        /// The same hub: the same address, and the same nonce when both sides know one.
        func matches(_ other: Identity) -> Bool {
            guard address == other.address else { return false }
            if let core, let theirs = other.core { return core == theirs }
            return true
        }
    }

    /// The hub a role's labels name, nil when they name none.
    static func claimed(by labels: [String: String]) -> Identity? {
        guard let address = labels[hubLabel], !address.isEmpty else { return nil }
        return Identity(address: address, core: labels[coreLabel])
    }

    /// What the hub's core says of an address a role claims as its hub.
    enum Status: Equatable, Sendable {
        case live(core: String?)
        /// Its record is there and ended; `core` is the nonce it was made with.
        case finished(core: String?)
        /// Core answered that there is no such terminal.
        case gone
        /// It could not be asked, or it did not answer.
        case unreadable
    }

    enum Link: Equatable, Sendable {
        /// Its hub is the one the crew uses.
        case reaches
        case cannotReach(String)
        /// Nothing says it, and why.
        case unknown(String)
    }

    /// Whether a role can reach its hub, from the hub it names, what that hub's core says of the address (nil when it was not asked) and the
    /// hub the crew uses now (nil when there is not exactly one).
    static func link(claimed: Identity?, status: Status?, chosen: Identity?) -> Link {
        guard let claimed else { return .unknown("its hub is not known") }
        switch status {
        case nil, .unreadable: return .unknown("its hub \(claimed.address) could not be read")
        case .finished, .gone: return .cannotReach("its hub \(claimed.address) is gone")
        case .live(let core):
            guard claimed.matches(Identity(address: claimed.address, core: core)) else {
                return .cannotReach("its hub's address \(claimed.address) now belongs to another terminal")
            }
            guard let chosen else { return .unknown("its hub is not known") }
            return claimed.matches(chosen) ? .reaches : .cannotReach("the hub is now \(chosen.address), not \(claimed.address)")
        }
    }

    // MARK: The crew's hub

    /// What choosing the hub needs of a terminal.
    struct Terminal: Equatable, Sendable {
        let address: String
        let state: String?
        let labels: [String: String]
    }

    /// The crew a terminal's labels name: `crew.project`, else the label older crews have.
    static func crew(of labels: [String: String]) -> String? {
        if let project = labels["crew.project"], !project.isEmpty { return project }
        return labels["herdr.space"]
    }

    /// Whether a terminal is the crew's hub: live, on this core, and of the hub's role or with the mark (it granted access).
    static func isLiveHub(_ terminal: Terminal, crew: String, hubRole: String?) -> Bool {
        terminal.state == "live" && !terminal.address.contains("/")
            && Self.crew(of: terminal.labels).map { CrewBoardText.same($0, crew) } == true
            && (hubRole != nil && terminal.labels["crew.tab"] == hubRole || terminal.labels[markLabel] != nil)
    }

    /// The hub the crew uses. Nil when there is none or when there are several: then none is chosen.
    static func chosenHub(in terminals: [Terminal], crew: String, hubRole: String?) -> Identity? {
        let hubs = terminals.filter { isLiveHub($0, crew: crew, hubRole: hubRole) }
        guard hubs.count == 1, let hub = hubs.first else { return nil }
        return Identity(address: hub.address, core: hub.labels["crew.core"])
    }

    // MARK: What is in front of the hub

    /// What one `terminal.get` of the hub's terminal came to.
    enum Read: Equatable, Sendable {
        case record(Record)
        /// Core answered that there is no such terminal.
        case notFound
        case failed
    }

    struct Record: Equatable, Sendable {
        var state: String?
        /// The terminal's own program: its shell.
        var pid: UInt64?
        /// The process in front, `foreground.pid`.
        var frontPid: UInt64?
        /// `foreground.argv` and `foreground.name`.
        var argv: [String]?
        var name: String?
        /// `status.app`.
        var app: String?
    }

    enum Hub: Equatable, Sendable {
        case ended
        /// It could not be read, or core has no program for it yet, or has not looked yet at what is in front.
        case unknown
        /// Its shell is in front, whatever its last status says. A Claude suspended with Ctrl+Z reads so too.
        case shell
        /// Claude, or an editor that Claude opened in its own process group.
        case agent
        /// Another program, by name.
        case other(String)
    }

    static func hub(_ read: Read) -> Hub {
        switch read {
        case .notFound: return .ended
        case .failed: return .unknown
        case .record(let record):
            // A record without a state says nothing: a doubt, never an end.
            guard let state = record.state else { return .unknown }
            guard state == "live" else { return .ended }
            guard let pid = record.pid, let front = record.frontPid else { return .unknown }
            if front == pid { return .shell }
            if record.app == "claude-code" || claudeArguments(record.argv) != nil { return .agent }
            return .other(programName(record.argv?.first.flatMap { $0.isEmpty ? nil : $0 } ?? record.name))
        }
    }

    /// The last component of a program's path as a sentence can show it (`shown`), 40 characters at most.
    static func programName(_ program: String?) -> String {
        let clean = shown(((program ?? "") as NSString).lastPathComponent, limit: 40)
        return clean.isEmpty ? "another program" : clean
    }

    /// The text of another terminal or machine as a sentence can show it: on one line, without control or invisible characters, and `limit`
    /// Unicode scalars at most, since one character may be made of any number of them.
    static func shown(_ text: String, limit: Int) -> String {
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .surrogate, .privateUse, .unassigned]
        var clean = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where clean.count < limit {
            if scalar.properties.isWhitespace {
                if let last = clean.last, last != " " { clean.append(" ") }
            } else if !hidden.contains(scalar.properties.generalCategory) {
                clean.append(scalar)
            }
        }
        if clean.last == " " { clean.removeLast() }
        return String(clean)
    }

    /// The arguments of Claude after its program, nil when `argv` is not a Claude's. An npm install of Claude Code runs as `node …/bin/claude`.
    static func claudeArguments(_ argv: [String]?) -> ArraySlice<String>? {
        guard let argv, let program = argv.first else { return nil }
        if (program as NSString).lastPathComponent == "node" {
            guard argv.count > 1, (argv[1] as NSString).lastPathComponent == "claude" else { return nil }
            return argv.dropFirst(2)
        }
        return (program as NSString).lastPathComponent == "claude" ? argv.dropFirst() : nil
    }

    // MARK: Which core launched a role

    enum Origin: Equatable, Sendable {
        /// This core launched it: its hub is looked up here (`link`).
        case here
        /// Another core did, whatever its session is called; `session` is what its label says, when it is a valid name.
        case anotherCore(session: String?)
        /// It has no core's id, and its label or its placement names another session.
        case anotherSession(String)
        /// Nothing says it, or what does is not enough: it is this core's only when the hub it names is found here (`isFoundHere`).
        case unsaid
    }

    /// Where a role on a machine comes from: `labels` are its own, `core` the id of this core (`CoreConnection.hello.core.id`), `session` the
    /// selected session and `placedSession` the one its placement names. The labels are the machine's word: the id is only compared, and a
    /// session that is not a valid name counts as none.
    ///
    /// `labelsExpected` is that the placement notes the machine's core: the build that notes it also gives every role it launches the core's id,
    /// so a role with none is not the launch the placement tells of, whatever session it names. Another core's may be there with its labels lost.
    static func origin(labels: [String: String], core: String, placedSession: String?, labelsExpected: Bool, session: String) -> Origin {
        let named = labels[sessionLabel].flatMap { CrewNames.validName($0) ? $0 : nil }
        if let server = labels[serverLabel], !server.isEmpty {
            return server == core ? .here : .anotherCore(session: named)
        }
        guard let from = named ?? placedSession else { return .unsaid }
        guard from == session else { return .anotherSession(from) }
        return labelsExpected ? .unsaid : .here
    }

    /// Whether the hub a role names is on this core: its record is there, live or finished, with the nonce the role names. A role that names
    /// no nonce cannot tell. Nil when the record could not be read.
    static func isFoundHere(_ claimed: Identity?, status: Status?) -> Bool? {
        guard let claimed, let nonce = claimed.core else { return false }
        switch status {
        case nil, .unreadable: return nil
        case .gone: return false
        case .live(let core), .finished(let core): return core == nonce
        }
    }
}
