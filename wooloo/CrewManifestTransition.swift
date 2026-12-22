import Foundation

/// herdr-crew's `validate_transition`: a manifest edit must not change what a running role was
/// told. While a role has a live terminal, in this core session or in another one, the roster,
/// the board writer and its prompt stay as they are.
enum CrewManifestTransition {
    /// Why the current board would no longer be valid under `manifest`; nil when it still is.
    typealias BoardCheck = @Sendable (_ board: Data, _ manifest: CrewManifest) -> String?

    /// Largest board file that is read, as herdr-crew's readers limit it.
    static let maxBoardBytes = 4 << 20

    /// The project's crew id.
    static func crewID(root: String) -> String { CrewRoot.crewID(root: root) }

    /// What the check of a save cannot see, for the editor to say beside Save. herdr-core tells wooloo neither
    /// where a session keeps its state nor which other sessions exist, so the sessions beyond the selected one
    /// are those found under `stateDirectory`, which follows wooloo's own environment. wooloo starts the cores
    /// it connects to with that same environment, so only a core someone else started can differ.
    static let stateLimit = "The check covers the sessions in wooloo's state directory; a core running with an "
        + "XDG_STATE_HOME or HOME wooloo doesn't have is invisible, so close its terminals by hand before "
        + "changing prompts, roster or board writer."

    /// Whether the editor says `stateLimit` beside Save: only for changes the check can refuse.
    static func showsStateLimit(exists: Bool, draft: CrewDraft?, saved: CrewDraft?) -> Bool {
        guard exists, let draft, let saved else { return false }
        return draft.changesWhatTheSaveChecks(from: saved)
    }

    /// Where herdr-core keeps its sessions' terminal records.
    static func stateDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let state = environment["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? ((environment["HOME"] ?? NSHomeDirectory()) as NSString).appendingPathComponent(".local/state")
        return URL(fileURLWithPath: state).appendingPathComponent("herdr-core")
    }

    /// Checks the edit from `old` to `new`. `terminals` are those of `session`, the one being
    /// edited from, as its core lists them now; other sessions are read from their records under
    /// `stateDirectory`, so that checking them never starts their core. Anything that cannot be
    /// inspected refuses the edit.
    ///
    /// The roles that `hosts` places on machines count as the local ones do, and `remote` asks about them; with none, nothing is asked. Any other
    /// terminal on a machine only gives a warning. Returns what the person should know of an edit that goes through.
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func check(from old: CrewManifest, to new: CrewManifest, terminals: [CoreTerminal], session: String,
                      stateDirectory: URL, hosts: CrewHostsFile.Loaded = .missing, remote: Remote = .unasked, board: BoardCheck) throws -> [String] {
        let same = CrewManifestEditor.same
        let rosterChanged = Set(old.roles.map(\.name)) != Set(new.roles.map(\.name))
        let writerChanged = !same(old.board.writer, new.board.writer)
        func promptChanged(_ role: CrewManifest.Role) -> Bool {
            new.role(role.name).map { !same($0.prompt, role.prompt) } ?? true
        }
        // Only a new choice: a crew that has such a writer already can be edited, and its plan and its board say it.
        if writerChanged, case .hosts(let placed) = hosts, let machine = placed.machine(of: new.board.writer) {
            throw CrewSaveError.refused("\(new.board.writer) runs on \(machine), and a role on another machine can't write the board, which stays on this Mac. "
                + "Choose a board writer that runs on this Mac.")
        }
        func isTold(_ role: CrewManifest.Role) -> Bool { rosterChanged || writerChanged || promptChanged(role) }
        func checkTerminal(_ label: String, _ session: String) throws {
            guard let role = old.sessionRole(label), isTold(role) else { return }
            throw CrewSaveError.refused("Close the terminal for \(label) in session \(session) before changing "
                + "its instructions, peers or board writer.")
        }

        let crew = crewID(root: old.root)
        // An address with a `/` belongs to another machine.
        for terminal in terminals where terminal.state == "live" && terminal.crewID == crew && !terminal.address.contains("/") {
            if let label = terminal.labels["crew.tab"] { try checkTerminal(label, session) }
        }
        var warnings: [String] = []
        if old.roles.contains(where: isTold) {
            warnings = try checkMachines(hosts, crew: crew, terminals: terminals, session: session, remote: remote,
                                         order: { label in old.sessionRole(label).flatMap { role in old.roles.firstIndex { same($0.name, role.name) } } },
                                         isTold: { old.sessionRole($0).map(isTold) ?? false })
        }
        if rosterChanged || writerChanged || old.roles.contains(where: promptChanged) {
            try checkOtherSessions(crew: crew, selected: session, in: stateDirectory, checkTerminal)
        }
        guard rosterChanged || writerChanged,
              let data = try CrewManifestStore.readFile(new.board.file, root: new.root, limit: maxBoardBytes) else { return warnings }
        if let reason = board(data, new) {
            throw CrewSaveError.refused("The current board would be invalid: \(reason). "
                + "Update the board before changing these roles.")
        }
        return warnings
    }

    // MARK: Roles on machines (`openspec/changes/crew-remote-hosts/design.md`, "Phase 4", T1 and T2)

    /// How the check asks about the roles on machines, over the connection of the save.
    struct Remote {
        /// The permanent id of the core of `session`.
        let core: String
        /// What each machine says, by its name, of the role of a placement that the list does not show there: all are asked at once.
        let presence: (_ placed: [(machine: String, placement: CrewHosts.Placement)], _ crew: String, _ listed: [CrewMachines.Listed])
            -> [String: CrewMachines.Presence]

        /// Nobody to ask: nothing is known of any machine.
        static var unasked: Remote { Remote(core: "") { _, _, _ in [:] } }

        /// How long the machines have, in all: the project's lock is held meanwhile.
        static let limit: TimeInterval = 10

        /// Asks over `connection`: `machine.list` once, then every machine at the same time.
        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        static func asking(_ connection: CoreConnection, limit: TimeInterval = Remote.limit) -> Remote {
            Remote(core: connection.hello?.core.id ?? "") { placed, crew, listed in
                let deadline = ProcessInfo.processInfo.systemUptime + limit
                let machines = try? CrewMachines.list(on: connection, timeout: limit)
                let answers = Answers(), group = DispatchGroup()
                for (machine, placement) in placed {
                    group.enter()
                    // A thread for each, as `BlockingWork` has: a machine that hangs must not hold another's answer.
                    Thread {
                        let left = max(0.1, deadline - ProcessInfo.processInfo.systemUptime)
                        answers.set(machine, CrewMachines.presence(of: placement, crew: crew, on: machine, machines: machines, listed: listed,
                                                                   limit: left, connection: connection))
                        group.leave()
                    }.start()
                }
                group.wait()
                return answers.all
            }
        }

        private final class Answers: @unchecked Sendable {
            private let lock = NSLock()
            private var held: [String: CrewMachines.Presence] = [:]
            func set(_ machine: String, _ presence: CrewMachines.Presence) { lock.withLock { held[machine] = presence } }
            var all: [String: CrewMachines.Presence] { lock.withLock { held } }
        }
    }

    /// What a placed role that no terminal shows does to an edit that changes what it was told.
    enum Verdict: Equatable {
        case allowed
        case warned(String)
        case refused(String)
    }

    /// Refuses an edit of a role that runs, or may run, on a machine; the first refusal, in the manifest's order of roles. `order` is the place of a
    /// label's role in it, nil for a label that is no role of the manifest.
    @available(*, noasync)
    private static func checkMachines(_ loaded: CrewHostsFile.Loaded, crew: String, terminals: [CoreTerminal], session: String, remote: Remote,
                                      order: (String) -> Int?, isTold: (String) -> Bool) throws -> [String] {
        let hosts: CrewHosts
        switch loaded {
        case .missing: hosts = CrewHosts()
        case .unreadable:
            throw CrewSaveError.refused("\(CrewHosts.file) cannot be read, so the roles on other machines cannot be checked. "
                + CrewHostsStore.Unreadable.advice)
        case .hosts(let held): hosts = held
        }
        /// Live terminals of the crew on machines, as the list shows them. The label is the machine's word: it counts against the edit only for the
        /// role that this Mac placed there, or a machine could block the edits of a role that is not its own.
        let live = terminals.compactMap { terminal -> (role: String, machine: String, terminal: CoreTerminal)? in
            guard terminal.state == "live", terminal.crewID == crew, let slash = terminal.address.firstIndex(of: "/") else { return nil }
            return (terminal.labels["crew.tab"] ?? "", String(terminal.address[..<slash]), terminal)
        }
        let placed = hosts.sorted.compactMap { machine, placement in order(placement.role).map { (order: $0, machine: machine, placement: placement) } }
            .filter { isTold($0.placement.role) }.sorted { ($0.order, $0.machine) < ($1.order, $1.machine) }
        /// What refuses the edit whatever a machine answers, and the ones that are asked: those before it.
        var certain: String?
        var asked: [(machine: String, placement: CrewHosts.Placement)] = []
        for (_, machine, placement) in placed {
            if let running = live.first(where: {
                $0.machine == machine && CrewRemoteMessaging.isRecipient(address: $0.terminal.address, role: $0.role, hosts: hosts)
            }) {
                certain = Self.running(placement.role, on: machine, labels: running.terminal.labels, placement: placement, core: remote.core, session: session)
            } else if asksItsMachine(placement, session: session) {
                asked.append((machine, placement))
                continue
            } else {
                certain = startedElsewhere(placement)
            }
            break
        }
        let listed = terminals.map { CrewMachines.Listed(address: $0.address, isLive: $0.state == "live", tab: $0.labels["crew.tab"]) }
        let presences = asked.isEmpty ? [:] : remote.presence(asked, crew, listed)
        var warnings: [String] = []
        for (machine, placement) in asked {
            switch judge(placement, on: machine, session: session, presence: presences[machine] ?? .unknown(.machinesUnreadable)) {
            case .allowed:
                // The machine shows no terminal but those under another role's name, which is its word too.
                if let other = live.first(where: { $0.machine == machine }) {
                    warnings.append(relabelled(machine, says: order(other.role) == nil ? nil : other.role, role: placement.role))
                }
            case .warned(let why): warnings.append(why)
            case .refused(let why): throw CrewSaveError.refused(why)
            }
        }
        if let certain { throw CrewSaveError.refused(certain) }
        // A role taken off a machine where it still runs, or one that a machine says it is: one on the machine where it is placed was refused above.
        let strays = live.compactMap { row in order(row.role).map { (order: $0, machine: row.machine, role: row.role) } }
            .filter { isTold($0.role) }
        for stray in strays.sorted(by: { ($0.order, $0.machine) < ($1.order, $1.machine) }) {
            let warning = relabelled(stray.machine, says: stray.role, role: stray.role)
            if !warnings.contains(warning) { warnings.append(warning) }
        }
        return warnings
    }

    /// `says` is the role that the terminal is labelled as, nil when the crew has none of that name.
    static func relabelled(_ machine: String, says: String?, role: String) -> String {
        "\(machine) has a terminal " + (says.map { "that says it is \($0)" } ?? "of this crew that is none of its roles")
            + ". If \(role) runs there, it keeps its old instructions."
    }

    /// Why a role with a live terminal on `machine` keeps the edit out, with who started it as far as is known.
    static func running(_ role: String, on machine: String, labels: [String: String], placement: CrewHosts.Placement?, core: String, session: String) -> String {
        let what = "before changing its instructions, peers or board writer."
        let origin = CrewStarHealth.origin(labels: labels, core: core, placedSession: placement?.session, labelsExpected: placement?.core != nil, session: session)
        if case .anotherCore(let theirs) = origin {
            return "Another herdr-core started \(role) on \(machine) (\(theirs.map { "its session is called \($0); " } ?? "")it may be on another Mac). "
                + "Stop it on \(machine) \(what)"
        }
        let named = labels[CrewStarHealth.sessionLabel].flatMap { CrewNames.validName($0) ? $0 : nil } ?? placement?.session
        return "Close the terminal for \(role) on \(machine)\(named.map { " in session \($0)" } ?? "") \(what)"
    }

    /// Whether the answer of its machine matters for a placed role that no terminal of the list shows. It does not for one that another session started
    /// on a machine whose core's id was not noted: nothing would tell that the machine is the same one.
    static func asksItsMachine(_ placement: CrewHosts.Placement, session: String) -> Bool {
        placement.session == nil || placement.session == session || placement.core != nil
    }

    private static func startedElsewhere(_ placement: CrewHosts.Placement) -> String {
        "\(placement.role) was started from session \(placement.session ?? ""); edit from there or stop it first"
    }

    /// What the placement of a role that no terminal of the list shows on `machine` does to the edit, by what the machine says.
    static func judge(_ placement: CrewHosts.Placement, on machine: String, session: String, presence: CrewMachines.Presence) -> Verdict {
        let role = placement.role
        // Released by the machine it was launched on, told by its core's id (`asksItsMachine`): a name may be another machine's in this session.
        if let started = placement.session, started != session {
            return presence == .absent ? .allowed : .refused(startedElsewhere(placement))
        }
        switch presence {
        case .absent: return .allowed
        case .unlisted:
            return .refused("\(machine) has a terminal of this crew that this core did not list. Close it on \(machine) before changing the "
                + "instructions, peers or board writer of \(role).")
        case .unknown where placement.session == nil:
            // Not launched from this checkout since it was placed: what may run there keeps what it was told, and nothing is started beside it.
            return .warned("\(machine) could not be checked: if \(role) runs there, it keeps its old instructions until it is brought up again")
        case .unknown(.anotherMachine):
            return .refused("\(role) was started on another machine that was called \(machine), which cannot be checked; if it no longer runs there, "
                + "place \(role) again, there or elsewhere")
        case .unknown: return .refused("The crew places \(role) on \(machine), which cannot be checked")
        }
    }

    /// Terminals kept by a stopped core can resume their role, so their records count too. A missing
    /// state directory means herdr-core never ran here, so no other session is running.
    @available(*, noasync)
    static func checkOtherSessions(crew: String, selected: String, in directory: URL,
                                           _ check: (String, String) throws -> Void) throws {
        let sessions: [String]
        do {
            sessions = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        } catch {
            // herdr-core never ran on this Mac: there are no other sessions.
            var status = stat()
            if lstat(directory.path, &status) != 0 && errno == ENOENT { return }
            throw CrewSaveError.refused("Cannot inspect local sessions at \(directory.path): \(error.localizedDescription)")
        }
        for session in sessions where !CrewManifestEditor.same(session, selected) {
            let folder = directory.appendingPathComponent(session).path
            var status = stat()
            guard lstat(folder, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { continue }
            let path = folder + "/terminals.json"
            let data: Data
            do {
                data = try Data(contentsOf: URL(fileURLWithPath: path))
            } catch {
                if stat(path, &status) != 0 && errno == ENOENT { continue }
                throw CrewSaveError.refused("Cannot inspect \(path): \(error.localizedDescription)")
            }
            guard let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let terminals = saved["terminals"] as? [String: Any] else {
                throw CrewSaveError.refused("Unrecognized terminal records at \(path)")
            }
            for case let terminal as [String: Any] in terminals.values where terminal["state"] as? String == "live" {
                let labels = terminal["labels"] as? [String: Any] ?? [:]
                let project = (labels["crew.project"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? labels["herdr.space"] as? String
                if project == crew, let label = labels["crew.tab"] as? String { try check(label, session) }
            }
        }
    }
}
