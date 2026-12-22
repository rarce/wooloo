import Foundation

/// What the machine picker of a role knows and offers (`openspec/changes/crew-remote-hosts/design.md`, phase 5, "The picker"). Pure; what a choice
/// does is `CrewPlacementChange`.
struct CrewPlacementFacts: Equatable, Sendable {
    var hosts: CrewHosts
    /// Why it isn't known where the roles run: nothing can be chosen then.
    var problem: String?
    /// `machine.list`, nil when it could not be read.
    var machines: [CrewMachines.Machine]?
    let writer: String
    /// The crew's, in order.
    let roles: [String]
    let worktreeRoles: Set<String>
    /// The session that asks: only the one that launched a role can correct the name of its machine.
    let session: String?

    init(hosts loaded: CrewHostsFile.Loaded, machines: [CrewMachines.Machine]?, writer: String, roles: [String], worktreeRoles: Set<String> = [],
         session: String? = nil) {
        (hosts, problem) = (CrewHosts(), nil)
        switch loaded {
        case .missing: break
        case .hosts(let read): hosts = read
        case .unreadable: problem = CrewRosterStar.unreadableHosts
        }
        self.machines = machines
        self.writer = writer
        self.roles = roles
        self.worktreeRoles = worktreeRoles
        self.session = session
    }

    /// Whether the sheet shows the picker: never to a person whose core has no machines and whose crew places no role.
    var isOffered: Bool { problem != nil || !hosts.isEmpty || machines?.isEmpty == false }

    var hub: String { hosts.hubRole(writer: writer, roles: roles) ?? writer }

    /// The place of a role; nil is this Mac.
    func place(of role: String) -> CrewPlacementChange.Place? {
        hosts.machine(of: role).flatMap { machine in hosts.placement(on: machine).map { .init(machine: machine, root: $0.root) } }
    }

    /// The name that the role's machine has now, when it is not the one it was placed by (`CrewMachines.newName`).
    func newName(of role: String) -> String? {
        hosts.machine(of: role).flatMap { machine in hosts.placement(on: machine).flatMap { CrewMachines.newName(of: $0, placedOn: machine, in: machines) } }
    }

    /// What to do about it; nil when the machine has the name it was placed by.
    func renamedNote(of role: String) -> String? {
        guard let old = hosts.machine(of: role), let now = newName(of: role) else { return nil }
        return "\(old) is now called \(now). Choose \(now), with the same folder, and \(role) goes on as it is."
    }

    /// Whether to place the role there only corrects the name of its machine (`CrewPlacementChange.Outcome.renamed`).
    private func onlyCorrects(_ role: String, _ place: CrewPlacementChange.Place) -> Bool {
        guard let own = hosts.machine(of: role).flatMap(hosts.placement(on:)), own.root == place.root, let session else { return false }
        return own.session == session && newName(of: role) == place.machine
    }

    struct Option: Equatable, Identifiable, Sendable {
        /// Nil is this Mac.
        let machine: String?
        /// Why it can't be chosen; the role's own machine always can.
        let why: String?
        /// What else to know of it.
        var note: String?

        var id: String { machine ?? "" }
        var title: String { (machine ?? "This Mac") + ((why ?? note).map { " (\($0))" } ?? "") }
    }

    func options(for role: String) -> [Option] {
        let own = hosts.machine(of: role), now = newName(of: role), called = now.map { "now called \($0)" }
        var options = [Option(machine: nil, why: nil)]
        for machine in (machines ?? []).sorted(by: { $0.name < $1.name }) where CrewHosts.validMachine(machine.name) {
            options.append(Option(machine: machine.name, why: machine.name == own || machine.name == now ? nil : why(machine)))
        }
        if let own, !options.contains(where: { $0.machine == own }) { options.append(Option(machine: own, why: nil, note: called)) }
        return options
    }

    private func why(_ machine: CrewMachines.Machine) -> String? {
        if let held = hosts.placement(on: machine.name) { return "runs \(held.role)" }
        // Under the name that it had.
        if let held = roles.first(where: { newName(of: $0) == machine.name }) { return "runs \(held)" }
        if !machine.isConnected { return "not connected" }
        if let version = machine.knownVersion, !CoreProtocol.version(version, isAtLeast: CrewRemotePlan.minimumCore) {
            return "herdr-core \(version), needs \(CrewRemotePlan.minimumCore)"
        }
        return nil
    }

    /// Why the role stays on this Mac; nil when it can be placed, and for one that is on a machine, which can always be taken off.
    func staysHere(_ role: String) -> String? {
        guard hosts.machine(of: role) == nil else { return nil }
        if role == hub { return "\(role) runs on this Mac: the roles on other machines send their messages to it." }
        if worktreeRoles.contains(role) { return "\(role) uses a worktree of its own, and a role on another machine can’t use one yet. Turn that off in its options and save to place it." }
        return nil
    }

    /// What the button does with what is chosen.
    enum Change: Equatable, Sendable {
        case none
        /// Not yet, and what is missing.
        case incomplete(String)
        case ready(title: String, place: CrewPlacementChange.Place?)

        var isReady: Bool { if case .ready = self { true } else { false } }
    }

    func change(of role: String, to machine: String?, folder: String) -> Change {
        let now = place(of: role)
        guard let machine else { return now == nil ? .none : .ready(title: "Run on This Mac", place: nil) }
        // A menu may let one be chosen that it shows as not available.
        if let option = options(for: role).first(where: { $0.machine == machine }), let why = option.why {
            return .incomplete("\(role) can’t be placed on \(machine): \(why).")
        }
        let root: String
        switch CrewHostsPath.normalize(folder.trimmingCharacters(in: .whitespaces)) {
        case .failure(.empty): return .incomplete("Type the folder of this project on \(machine).")
        case .failure(let why): return .incomplete(Self.words(why))
        case .success(let path): root = path
        }
        if !CrewHostsPath.shellSafe(root) { return .incomplete("The folder can’t have a ' or a \\ in its path.") }
        let place = CrewPlacementChange.Place(machine: machine, root: root)
        guard now == place else {
            if onlyCorrects(role, place) { return .ready(title: "Use the New Name", place: place) }
            let isThere = now?.machine == machine || newName(of: role) == machine
            return .ready(title: isThere ? "Change Folder" : now == nil ? "Place on \(machine)" : "Move to \(machine)", place: place)
        }
        // The name leads to another machine than the one that has the role.
        if let placement = hosts.placement(on: machine), CrewMachines.isAnother(machine, than: placement, in: machines) {
            return .ready(title: "Place Again on \(machine)", place: place)
        }
        return .none
    }

    private static func words(_ why: CrewHostsPath.Refusal) -> String {
        switch why {
        case .empty, .notAbsolute: "The folder has to be a whole path that starts with /, such as /home/you/project."
        case .parentSegment: "The folder can’t have .. in its path."
        case .controlCharacter: "The folder has a character that can’t be in a path."
        case .tooLong: "The folder’s path is too long."
        }
    }

    /// What a person reads before they press the button.
    func notes(of role: String, to place: CrewPlacementChange.Place?) -> [String] {
        if let place, onlyCorrects(role, place) {
            return ["Only the name is corrected. \(role) goes on as it is, with its conversation."]
        }
        var notes = ["\(role) starts a new conversation in its new place. One that it has now stays where it is and isn’t continued."]
        if let old = hosts.machine(of: role), hosts.placement(on: old)?.session != nil {
            notes.append("\(newName(of: role) ?? old) keeps its access to \(hub) until you press Revoke.")
        }
        if let place {
            if role == writer {
                notes.insert("\(role) is the board’s writer. On \(place.machine) it can’t write the board, which stays on this Mac, so nobody will. "
                    + "To keep the board current, first make a role that runs on this Mac the writer, on that role’s Instructions page.", at: 0)
            }
            notes.append("The folder has to be a copy of this project that is already on \(place.machine): wooloo copies and updates nothing there.")
            notes.append("The crew’s plan asks you to allow this, once, before \(role) starts there:\n" + CrewHostsConsent.text(machine: place.machine, hub: hub))
            notes.append(CrewRevokeWords.removing)
        }
        return notes
    }

    /// Of a change that could not be written.
    static func words(_ error: Error) -> String {
        switch error as? CrewHosts.Failure {
        case .machineTaken(let machine, let role): "\(machine) already runs \(role), and a machine has one role. Nothing was changed."
        case .root(_, let why): words(why)
        case .machineName(let name): "wooloo can’t place a role on a machine called \(name). Nothing was changed."
        case .roleName(let name): "\(name) isn’t a name that a role on another machine can have. Nothing was changed."
        case .some: "The crew’s machines changed meanwhile. Reload and try again."
        case nil: error.localizedDescription
        }
    }
}
