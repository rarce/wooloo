import CryptoKit
import Foundation
import SwiftUI

enum CrewOperation: String, Sendable { case inspect, save, plan, start, board, skill, installSkill = "installskill" }

struct CrewReply: Decodable, Sendable {
    struct Role: Decodable, Sendable {
        let name: String
        let agent: String
        let prompt: String?
        let checkout: String?
        let model, effort: String?
    }
    struct Action: Decodable, Sendable {
        let role: String
        let action: String
        /// Whether a role that is left alone would start with a new conversation: absent for every other reason to leave one alone.
        var freshStartsIt: Bool?
    }
    struct Instance: Decodable, Sendable {
        let role: String
        let address: String
        let session: String?
    }
    struct Skill: Decodable, Sendable {
        let existing: String?
        let template: String
        let revision: String
    }
    let skill: Skill?
    let board: CrewBoard?
    let topology, memory: String?
    let workers: [String]?
    let instances: [Instance]
    let exists: Bool?
    let revision: String?
    let preview: String?
    let writer: String?
    let version: Int
    let root: String
    let crew: String
    let supported: Bool
    let roles: [Role]
    let steps: [String]?
    let actions: [Action]
    /// What the plan warns of; a native plan also gets what is wrong with `claude` (`CrewClaudeAvailability`).
    var warnings: [String]
    /// The Claude options the roles start with, when the crew sets any (native plans only).
    var claude: CrewClaudeSummary?
    /// What the person must accept before a role runs on another machine, and the fingerprint a start presents once they did
    /// (native plans only; nil for a crew with no role on a machine).
    var consents: [CrewHostsConsent.Request]?
    var consentsFingerprint: String?
    /// What the editor can change beyond names and prompts (native inspections and saves only).
    var editable: Editable?
    /// Machines the hosts file no longer names that can still reach the hub, and what a Revoke would end, for the person to confirm
    /// (native plans only; nil when there are none).
    var revoke: Revoke?

    struct Revoke: Decodable, Equatable, Sendable {
        let machines: [String]
        /// What the person confirms, as `CrewLauncher.revoke` takes it, and what it means for the machines that still have a role.
        let confirmation: String
        let says: [String]
    }

    /// Why wooloo can't edit this crew, from the manifest: Codex roles, or memory that is not JSON.
    /// Nil for a crew it can edit.
    var readOnlyReason: String? {
        guard !supported else { return nil }
        var reasons: [String] = []
        let others = roles.filter { $0.agent.lowercased() != "claude" }
        if !others.isEmpty {
            let agents = Array(Set(others.map { $0.agent.capitalized })).sorted()
            reasons.append("\(agents.joined(separator: " and ")) roles (\(others.map(\.name).joined(separator: ", ")))")
        }
        if let memory, memory.lowercased() != "json" { reasons.append("\(memory) memory") }
        let because = reasons.isEmpty ? "" : " because of its " + reasons.joined(separator: " and ")
        return "wooloo can’t edit or start this crew" + because + CrewManifest.readOnlyAdvice
    }

    func workerNames(for prompt: String) -> [String] {
        var names = workers ?? []
        // Older generated tree manifests describe native workers only in the coordinator prompt.
        for line in prompt.split(separator: "\n") where line.hasPrefix("- ") && line.hasSuffix("):") {
            let declaration = line.dropFirst(2)
            if let marker = declaration.range(of: " (task_name: ") ?? declaration.range(of: " (TypeName: ") {
                let name = String(declaration[..<marker.lowerBound])
                if !names.contains(name) && !names.contains(name.replacingOccurrences(of: "-", with: "_")) {
                    names.append(name)
                }
            }
        }
        return names
    }

}

struct CrewDraft: Equatable, Sendable {
    struct Role: Identifiable, Equatable, Sendable {
        let id = UUID()
        var original: String?
        var name: String
        var prompt: String
        /// Starts in a git worktree of its own.
        var worktree = false
        /// Several instances of the role may run.
        var extra = false
        /// Nil takes the crew's; empty means none for this role.
        var startMessage: String?
        /// This role's own options: nil takes the crew's default.
        var claude = CrewClaudeSettings()
    }
    var roles: [Role]
    var writer: UUID?
    /// The crew-wide `common_prompt` and `start_message`, nil when the manifest has none.
    var commonPrompt: String?
    var startMessage: String?
    /// The crew's Claude options, which a role without its own takes.
    var defaults = CrewClaudeSettings()
    /// Whether the fields above are the manifest's, to be saved. A draft made from a reply that did
    /// not describe them (one for a crew still to create) leaves them as they are in the files.
    var editsFields = false

    init(reply: CrewReply) {
        roles = reply.roles.map { Role(original: $0.name, name: $0.name, prompt: $0.prompt ?? "") }
        if let editable = reply.editable, reply.exists != false {
            editsFields = true
            commonPrompt = editable.commonPrompt
            startMessage = editable.startMessage
            defaults = editable.defaults
            for index in roles.indices {
                guard let fields = editable.roles.first(where: { $0.name == roles[index].name }) else { continue }
                roles[index].worktree = fields.worktree
                roles[index].extra = fields.extra
                roles[index].startMessage = fields.startMessage
                roles[index].claude = fields.claude
            }
        }
        if reply.exists == false {
            editsFields = true
            if let editable = reply.editable { defaults = editable.defaults }
            roles = [Role(name: "lead", prompt: "Coordinate the crew, assign tasks, and keep the shared board current.")]
        }
        writer = roles.first(where: { $0.name == reply.writer })?.id ?? roles.first?.id
    }

    private static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// Whether saving this draft over `saved` changes what the save check refuses on while a role runs: a role's
    /// prompt, the roster or the board writer. Options, models, start messages and the crew's common text are
    /// not checked.
    func changesWhatTheSaveChecks(from saved: CrewDraft) -> Bool {
        guard Set(roles.map(\.name)) == Set(saved.roles.map(\.name)) else { return true }
        func writerName(_ draft: CrewDraft) -> String? { draft.roles.first { $0.id == draft.writer }?.name }
        if writerName(self) != writerName(saved) { return true }
        return saved.roles.contains { old in roles.first { $0.name == old.name }?.prompt != old.prompt }
    }

    /// Why this role's name can't be saved, in words for under its field; nil when it can.
    func nameProblem(for id: UUID) -> String? {
        guard let role = roles.first(where: { $0.id == id }) else { return nil }
        let key = Self.key(role.name)
        if key.isEmpty { return "Give this role a name." }
        if roles.contains(where: { $0.id != id && Self.key($0.name) == key }) {
            return "Another role is already called “\(role.name.trimmingCharacters(in: .whitespacesAndNewlines))”."
        }
        return nil
    }

    /// Why Save is off, for next to the button; nil when the definition can be saved.
    var saveBlocker: String? {
        if roles.isEmpty { return "Add a role to save the crew." }
        if roles.contains(where: { Self.key($0.name).isEmpty }) { return "Name every role to save the crew." }
        var seen = Set<String>()
        for role in roles where !seen.insert(Self.key(role.name)).inserted {
            return "Two roles are called “\(role.name.trimmingCharacters(in: .whitespacesAndNewlines))”: rename one to save the crew."
        }
        return fieldProblem
    }

    /// Why the fields beyond names and prompts can't be saved; nil when they can.
    var fieldProblem: String? {
        guard editsFields else { return nil }
        if let why = startMessage.flatMap(CrewManifest.startMessageProblem) { return "Start message: \(why)." }
        for role in roles {
            if let why = role.startMessage.flatMap(CrewManifest.startMessageProblem) {
                return "\(role.name)’s start message: \(why)."
            }
        }
        for (place, settings) in [("Crew defaults", defaults)] + roles.map({ ($0.name, $0.claude) }) {
            if let why = settings.manifestOptions.problems.first ?? CrewClaudeOptionsEditor.problem(of: settings) {
                return "\(place): \(why)."
            }
        }
        if let why = modelConflict(for: nil) { return "Crew defaults: \(why)" }
        for role in roles {
            if let why = modelConflict(for: role) { return "\(role.name): \(why)" }
        }
        return nil
    }

    /// Why a role (or, for nil, the crew's defaults) would not start: Claude Code exits when the fallback
    /// model is the main model ("Fallback model cannot be the same as the main model"). Both are those
    /// the role is given, its own or the crew's, and the fallback may list several.
    func modelConflict(for role: Role?) -> String? {
        let model = role.flatMap { $0.claude.model } ?? defaults.model
        let fallback = role.flatMap { $0.claude.fallbackModel } ?? defaults.fallbackModel
        guard let model, let fallback else { return nil }
        let main = model.trimmingCharacters(in: .whitespaces)
        guard fallback.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == main }) else { return nil }
        return "the fallback model is the same as the model (\(main)); Claude Code does not start like that. Choose another."
    }

    /// Reorders by drag, as the list's `onMove` hands it over.
    mutating func moveRoles(fromOffsets source: IndexSet, toOffset destination: Int) {
        roles.move(fromOffsets: source, toOffset: destination)
    }

    var payload: [String: Any] {
        ["writer": roles.first(where: { $0.id == writer })?.name ?? "",
         "roles": roles.map { role -> [String: String] in
            var value = ["name": role.name, "prompt": role.prompt]
            value["original"] = role.original
            return value
         }]
    }
}

/// The Crew commands of the menu bar and the command palette, which `ContentView` carries out
/// where the sheets live.
enum CrewCommand: Equatable { case manage, board, bringUp }

/// When the Crew commands apply: a crew Space of a local herdr-core connection, with no crew
/// sheet already up. The sheets are siblings, so one asked for meanwhile would queue behind it.
enum CrewCommandGate {
    static func offers(applies: Bool, hasCrewSpace: Bool, crewSheetOpen: Bool, boardSheetOpen: Bool) -> Bool {
        applies && hasCrewSpace && !crewSheetOpen && !boardSheetOpen
    }
}

enum AgentsSectionTab: String, Equatable {
    case agents, crew, board
}

/// Visibility and Space-switch fallback rules for the inline Crew Board tab in AGENTS.
enum CrewBoardTabPolicy {
    /// Active when live crew terminals exist, a start is in flight, or a board file exists (including invalid/wiki).
    static func isActive(hasLiveTerminals: Bool, isStarting: Bool,
                         boardState: CrewBoard.State?, hasBoardError: Bool) -> Bool {
        if hasLiveTerminals || isStarting { return true }
        switch boardState {
        case .ready, .wiki, .invalid: return true
        case .missing, .noManifest: return false
        case nil: return hasBoardError
        }
    }

    /// Keeps `.board` visible during the brief async read on Space switch to avoid flicker.
    static func showsBoardTab(selected: AgentsSectionTab, boardAvailable: Bool, isLoadingBoard: Bool) -> Bool {
        boardAvailable || (selected == .board && isLoadingBoard)
    }

    /// Effective tab for rendering without leaving the user on a hidden tab.
    static func effectiveTab(selected: AgentsSectionTab, crewApplies: Bool,
                             boardAvailable: Bool, isLoadingBoard: Bool) -> AgentsSectionTab {
        guard crewApplies else { return .agents }
        if selected == .board && !boardAvailable && !isLoadingBoard { return .crew }
        return selected
    }

    /// Fallback once a Space finishes loading without an active crew.
    static func fallbackAfterLoad(selected: AgentsSectionTab, boardAvailable: Bool,
                                  hasManifest: Bool) -> AgentsSectionTab {
        guard selected == .board, !boardAvailable else { return selected }
        return hasManifest ? .crew : .agents
    }
}

/// Terminals by the role they run, never by core address: "Open dev Terminal", numbered only
/// when a role has several.
enum CrewTerminalNames {
    static func openTitles(roles: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return roles.map { role in
            let total = roles.filter { $0 == role }.count
            seen[role, default: 0] += 1
            return total == 1 ? "Open \(role) Terminal" : "Open \(role) Terminal \(seen[role] ?? 1)"
        }
    }
}

/// One role in the Crew tab: its state as the Agents inbox draws it, what the board says it is
/// doing, and the terminals that clicking it focuses.
struct CrewRosterRow: Equatable, Identifiable {
    let name: String
    let isWriter: Bool
    /// The role terminal's agent state, nil while the role has no live terminal. The board's
    /// declaration is not Herdr's state and is never drawn as it.
    let state: AgentState?
    /// Whether the role has a live terminal.
    let live: Bool
    /// What the board declares for the role (`working`, `waiting`, `idle`, `blocked`), lowercased.
    let declared: String?
    /// The board's current task for the role, unless it only says "idle".
    let now: String?
    /// Its terminals on this Mac, which are the ones that can be opened.
    let addresses: [String]
    /// The machine where the crew places the role, and what is to be known of it; nil for a role of this Mac.
    var place: CrewRosterStar.Place? = nil
    /// What it asks, as its terminal reports it.
    var says: String? = nil
    /// A second terminal of the role on another machine.
    var copy: CrewRosterStar.Copy? = nil
    /// Whether a newer Claude is installed than the role runs, and whether it may restart now; nil without a terminal.
    var restart: CrewRestart.Offer? = nil

    var id: String { name }
    /// "Open dev Terminal" for each of its terminals, in `addresses` order.
    var openTitles: [String] { CrewTerminalNames.openTitles(roles: addresses.map { _ in name }) }
    /// Only a live terminal can need a person: the board's word is stale once the role stops.
    var needsYou: Bool { live && state?.needsYou == true }

    /// The state beside the role's name: its terminal's, or "Not running".
    /// A role on a machine is never said to be not running: that its terminal is not listed does not tell. `placeLine` says what is known.
    var stateWord: String? {
        if live { return AgentRowText.word(state ?? .unknown) }
        return place == nil ? "Not running" : nil
    }

    /// What is to be known of the role's machine; nil when it runs there and reaches the hub.
    var placeLine: String? { live ? place?.line : place.map { $0.line ?? "Checking \($0.machine)…" } }

    /// What the board still says of a role without a terminal; nil while it runs.
    var boardLine: String? { live ? nil : declared.map { "The board says " + $0 } }

    /// The state in words, for VoiceOver where only its mark is drawn.
    var spokenState: String {
        if live { return state?.spokenName ?? "unknown" }
        return (place.map { $0.line ?? "Checking \($0.machine)…" } ?? "not running") + (declared.map { ", the board says " + $0 } ?? "")
    }
}

/// The actions of the Crew tab, for the "⋯" menu that the AGENTS header draws.
struct CrewRosterMenu: Equatable {
    let identity: [String]
    let actions: [CrewRosterAction]
}

/// The one line the Crew tab shows when the board can't be used as it should.
struct CrewBoardNotice: Equatable {
    enum Kind: Equatable {
        /// The board couldn't be read; `detail` says why.
        case unreadable
        case waiting
        case waitingForWiki
    }
    let kind: Kind
    let detail: String?
    /// The last valid read the rows still show.
    let lastRead: Date?

    var title: String {
        switch kind {
        case .unreadable: "Couldn’t read the crew board"
        case .waiting: "Waiting for the crew board"
        case .waitingForWiki: "Waiting for the crew wiki board"
        }
    }
    var offersRetry: Bool { kind == .unreadable }
    var offersBoard: Bool { kind == .unreadable }

    /// The time of a read from today; a read from an earlier day also says which, so it never looks current.
    static func lastReadLine(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let today = calendar.isDate(date, inSameDayAs: now)
        return "Showing the last read from " + (today ? date.formatted(date: .omitted, time: .shortened)
                                                     : date.formatted(date: .abbreviated, time: .shortened))
    }

    /// Nil when the board is fine, still loading, or the crew has no manifest (the roster says that itself).
    static func make(message: String?, state: CrewBoard.State?, lastRead: Date?, hasContent: Bool) -> CrewBoardNotice? {
        let last = hasContent ? lastRead : nil
        if let message { return CrewBoardNotice(kind: .unreadable, detail: message, lastRead: last) }
        switch state {
        case .missing: return CrewBoardNotice(kind: .waiting, detail: nil, lastRead: nil)
        case .wiki: return CrewBoardNotice(kind: .waitingForWiki, detail: nil, lastRead: nil)
        case .invalid: return CrewBoardNotice(kind: .unreadable, detail: "Invalid board.", lastRead: last)
        case .ready, .noManifest, nil: return nil
        }
    }
}

/// The words of the Crew Board sheet that depend on what the board says.
enum CrewBoardWords {
    /// A time the board wrote, as "2 hours ago" with the full local time for a tooltip. A string
    /// that isn't ISO 8601 is shown as written, with no tooltip.
    struct Time: Equatable {
        let text: String
        let help: String?
    }

    // The board body asks for a time per role and per entry, so the formatters are made once. Both
    // classes are thread-safe to use; `cache` is only touched under `lock`.
    private nonisolated(unsafe) static let plainParser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    private nonisolated(unsafe) static let fractionalParser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private final class Formatters {
        let relative = RelativeDateTimeFormatter()
        let absolute = DateFormatter()
        init(locale: Locale, timeZone: TimeZone) {
            relative.locale = locale
            relative.unitsStyle = .full
            absolute.locale = locale
            absolute.timeZone = timeZone
            absolute.dateStyle = .medium
            absolute.timeStyle = .medium
        }
    }
    private nonisolated(unsafe) static var cache: [String: Formatters] = [:]
    private static let lock = NSLock()

    private static func formatters(locale: Locale, timeZone: TimeZone) -> Formatters {
        let key = locale.identifier + "|" + timeZone.identifier
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[key] { return cached }
        let made = Formatters(locale: locale, timeZone: timeZone)
        cache[key] = made
        return made
    }

    static func parse(_ raw: String) -> Date? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return plainParser.date(from: value) ?? fractionalParser.date(from: value)
    }

    static func time(_ raw: String, now: Date = Date(), locale: Locale = .current,
                     timeZone: TimeZone = .current) -> Time {
        guard let date = parse(raw) else { return Time(text: raw, help: nil) }
        let formatters = formatters(locale: locale, timeZone: timeZone)
        return Time(text: formatters.relative.localizedString(for: date, relativeTo: now),
                    help: formatters.absolute.string(from: date))
    }

    /// A live crew terminal in the board's list: the role it runs and its state.
    static func terminalLine(tab: String?, state: String, machine: String? = nil) -> String {
        (tab ?? "Terminal") + (machine.map { " on " + $0 } ?? "") + " · " + state
    }

    /// "Updated by lead · 2 hours ago"; without a writer, "Updated · 2 hours ago".
    static func updatedLine(writer: String?, at time: Time) -> String {
        let name = writer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let by = name.flatMap { $0.isEmpty ? nil : " by " + $0 } ?? ""
        return "Updated" + by + " · " + time.text
    }

    /// What a board that has no content yet says, and what to do about it. Nil when it has content.
    static func emptyBoard(_ state: CrewBoard.State, writer: String?) -> String? {
        let name = writer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let who = name.flatMap { $0.isEmpty ? nil : $0 } ?? "The board writer"
        switch state {
        case .missing:
            return "\(who) creates the board on its first update. Start the crew if it isn’t running."
        case .wiki:
            return "Waiting for the crew wiki board. \(who) writes it on its first update. Start the crew if it isn’t running."
        case .noManifest:
            return "This Space has no crew manifest. Set up a crew from the Crew tab."
        case .ready, .invalid:
            return nil
        }
    }
}

enum CrewRoster {
    /// The board's four declared states as Herdr's marks: "waiting" waits on someone else, so it
    /// rests like idle; a state this build doesn't know has no mark.
    static func declaredState(_ raw: String) -> AgentState {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "working": .working
        case "blocked": .blocked
        case "idle", "waiting": .idle
        default: .unknown
        }
    }

    /// The roles in manifest order, whatever their states: a role that needs the person is shown by its dot, and its row
    /// does not move (#500). A role's state
    /// is its terminal's: `states` by address when it has them (they follow Herdr's events),
    /// else the terminal's own report, read as the Agents inbox reads `herdr.seen`. Without a
    /// terminal the role is not running, whatever the board declares.
    static func rows(roles: [String], writer: String?, terminals: [CoreTerminal],
                     states: [String: AgentState] = [:], board: CrewBoard.Content?,
                     installed: CrewClaudeAvailability.Version? = nil, star: CrewRosterStar = CrewRosterStar()) -> [CrewRosterRow] {
        let rows = roles.map { name -> CrewRosterRow in
            let matches = terminals.filter { $0.labels["crew.tab"] == name }
            let reported = matches.compactMap { terminal in
                states[terminal.address] ?? CoreSessionBackend.agentState(terminal).map { AgentState($0) }
            }
            let session = board?.sessions.first { $0.role == name }
            let live = !matches.isEmpty, local = matches.filter { !$0.address.contains("/") }
            let declared = session.map { $0.state.trimmingCharacters(in: .whitespaces).lowercased() }
            let now = session?.now.trimmingCharacters(in: .whitespacesAndNewlines)
            let task = now.flatMap { $0.isEmpty || $0.lowercased() == "idle" ? nil : $0 }
            return CrewRosterRow(name: name, isWriter: name == writer,
                                 state: live ? AgentState.mostUrgent(reported) ?? reported.first : nil,
                                 live: live, declared: declared?.isEmpty == false ? declared : nil,
                                 now: task, addresses: local.map(\.address), place: star.places[name],
                                 says: matches.lazy.compactMap(CoreSessionBackend.question).first, copy: star.copies[name],
                                 restart: local.first.map { CrewRestart.offer(CrewRestart.Facts($0), installed: installed) }
                                     ?? offer(on: star.places[name], in: matches))
        }
        return rows
    }

    /// The restart of a role on a machine, only of the terminal that the crew's place says is the role's.
    private static func offer(on place: CrewRosterStar.Place?, in terminals: [CoreTerminal]) -> CrewRestart.Offer? {
        guard let place, place.canRestart, let there = terminals.first(where: { $0.address == place.address }) else { return nil }
        return CrewRestart.offer(CrewRestart.Facts(there), on: place.machine)
    }

    /// The decisions the crew waits on the owner for, most urgent first.
    static func decisions(_ board: CrewBoard.Content?) -> [String] {
        board?.owner.urgent.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? []
    }

    /// Where an answer goes: the board writer's terminal.
    static func writerAddress(writer: String?, terminals: [CoreTerminal]) -> String? {
        guard let writer else { return nil }
        return address(of: writer, terminals: terminals)
    }

    /// The first live terminal of this Mac that runs `role`: one on a machine can't be opened here.
    static func address(of role: String, terminals: [CoreTerminal]) -> String? {
        terminals.first { $0.labels["crew.tab"] == role && !$0.address.contains("/") }?.address
    }
}

enum CrewRoleSymbol {
    static func name(for role: String) -> String {
        var parts = role.lowercased().split { $0 == "-" || $0 == "_" }.map(String.init)
        while let last = parts.last, Int(last) != nil || last == "a" || last == "b" { parts.removeLast() }
        switch parts.last {
        case "lead", "leader", "coordinator": return "flag"
        case "review", "reviewer": return "checkmark.bubble"
        case "dev", "developer", "implementer": return "chevron.left.forwardslash.chevron.right"
        case "design", "designer": return "paintpalette"
        case "research", "researcher": return "magnifyingglass"
        default: return "person"
        }
    }
}

enum CrewRuntime {
    /// The bundled `wooloo-crew`, which the roles run from a copy in Application Support.
    static var bundledCLI: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/wooloo-crew") }

    /// Prompts retain the exact executable they were generated with across app moves and updates, so
    /// copies are kept by digest and never deleted: also those of the herdr-crew helper earlier
    /// versions bundled, which prompts recorded before its removal still name.
    static func executable(from bundleHelper: URL, in support: URL, name: String = "wooloo-crew") throws -> URL {
        let manager = FileManager.default
        let bytes = try Data(contentsOf: bundleHelper, options: .mappedIfSafe)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let directory = support.appendingPathComponent("runtime/crew").appendingPathComponent(digest)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name)
        if manager.isExecutableFile(atPath: destination.path) { return destination }
        let staging = directory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: bundleHelper, to: staging)
        do { try manager.moveItem(at: staging, to: destination) }
        catch { if !manager.isExecutableFile(atPath: destination.path) { throw error } }
        return destination
    }
}

extension CoreSessionBackend {
    /// What `draft` would start each role with, from the project's files as they are now: nil for a draft
    /// that does not edit the options. Nothing is written.
    func crewOptionsPreview(root: String, draft: CrewDraft) async throws -> CrewOptionsPreview? {
        guard draft.editsFields else { return nil }
        try checkLocalCrewTarget()
        return try await BlockingWork.run {
            let main = try CrewManifest.mainRootBlocking(of: root)
            let snapshot = try CrewManifestStore.read(root: main)
            return try CrewOptionsPreview.make(draft, manifest: snapshot.text, sibling: snapshot.sibling, root: main,
                                               skillInstalled: CrewPlanInputs.skillInstalled(root: main, host: .live),
                                               autoMode: CrewClaudeAvailability.autoMode())
        }
    }

    /// The Space that holds the crew's claim, if any. Reads the layout only: it never opens a transport.
    func crewOwner(of crew: String) async throws -> String? {
        try await BlockingWork.run {
            let connection = try self.connectedCrewSession()
            return try self.arrangement(on: connection).structure.crewSpaces[crew]
        }
    }

    /// Claims the crew for the Space, starts it with `start` and files the terminals it made.
    func startClaimedCrew(_ crew: String, in space: String, cancellation: ProcessCancellation?,
                          start: () throws -> CrewReply) throws -> CrewReply {
        if cancellation?.isCancelled == true { throw CancellationError() }
        try mutate { structure, terminals in
            try structure.claimCrew(crew, in: space, terminals: terminals)
        }
        let reply = try start()
        // Reconciliation also runs on reconnect if the start or the app exits before this write.
        try mutate { _, _ in () }
        return reply
    }

    func checkLocalCrewTarget() throws {
        guard target.banner == nil, target.arguments.count == 3,
              target.arguments.prefix(2) == ["connect", "--session"] else {
            throw WorkspaceFileError.message("Crew requires a local herdr-core connection.")
        }
    }

    /// The Crew operations of the Space controls. `crewCLI` is the bundled `wooloo-crew`, which the
    /// roles are given a copy of.
    func crew(_ operation: CrewOperation, root: String, space: String, crewCLI: URL = CrewRuntime.bundledCLI,
              draft: CrewDraft? = nil, revision: String? = nil, preview: String? = nil, acceptedOptions: String? = nil,
              acceptedRemote: String? = nil, freshRoles: Set<String> = [], runtimeRoot: URL = HerdrRuntimePaths.supportRoot,
              cancellation: ProcessCancellation? = nil, runs: CrewNativeRuns = .live) async throws -> CrewReply {
        try checkLocalCrewTarget()
        return try await nativeCrew(
            operation, root: root, space: space, draft: draft, revision: revision, preview: preview,
            acceptedOptions: acceptedOptions, acceptedRemote: acceptedRemote, freshRoles: freshRoles, crewCLI: crewCLI,
            runtimeRoot: runtimeRoot, cancellation: cancellation, runs: runs)
    }
}

/// What a startup plan says, in words. A reply gives each role one of the verdicts of
/// `CrewPlanVerdict`; any other verb passes through as written.
enum CrewPlanWords {
    /// The two ticks that a plan can ask for. `missing` says them with the same words, so that the person finds them.
    static let allowsOptions = "I reviewed these options and allow this crew to start with them"
    static func allowsAccess(_ machines: [String]) -> String { "I allow \(list(machines)) to have this access" }

    /// What has to be ticked before a plan can start: empty when nothing is, as in a plan that asks for nothing.
    static func missing(asksOptions: Bool, options: Bool, machines: [String], access: Bool) -> [String] {
        [asksOptions && !options ? allowsOptions : nil, !machines.isEmpty && !access ? allowsAccess(machines) : nil].compactMap { $0 }.map { "To start, tick “\($0)” below." }
    }

    /// What start does with a role.
    enum Effect: Equatable {
        /// Starts a new conversation: in a new terminal, or over the recorded one in its idle one.
        case start
        /// Starts its agent again: the recorded conversation resumes, or the board tab's idle shell runs it.
        case recover
        /// Nothing: the role runs, has no agent (start only warns how to restart it), or is not touched.
        case none
        /// A verb this build doesn't know; start is assumed to act on it.
        case other
    }

    static func effect(_ action: String) -> Effect {
        switch action {
        case "create", "new": .start
        case "resume", "repair": .recover
        case "running", "stopped", "skip": .none
        default: .other
        }
    }

    static func isRunning(_ action: String) -> Bool { action == "running" }

    /// Whether the plan lets the person choose a new conversation for this role: it resumes the recorded
    /// one, or it starts a new one now because they chose so (in its idle terminal, `new`, or in a new one,
    /// `create`, so that the choice can be taken back). A role that runs has nothing to choose (its tab is
    /// closed first, as the plan says), and the board is no role. One that is left alone has the choice only when a new
    /// conversation is what would start it.
    static func canStartFresh(_ action: CrewReply.Action, roles: [String], chosen: Set<String>) -> Bool {
        guard !isBoard(action, roles: roles) else { return false }
        return action.action == "resume" || action.freshStartsIt == true || (["new", "create"].contains(action.action) && chosen.contains(action.role))
    }

    /// What the choice does, under the role's row.
    static let freshNote = "The earlier conversation stays in Claude's own storage but is no longer resumed from here. "
        + "Nothing changes until you start the crew."

    /// How a role's action reads in the plan.
    static func verb(_ action: String) -> String {
        switch action {
        case "create": "Starts in a new terminal"
        case "running": "Already running"
        case "stopped": "No agent in its terminal; left as it is"
        case "resume": "Resumes its session"
        case "repair": "Starts in its idle terminal"
        case "skip": "Left alone"
        case "new": "Starts a new conversation in its idle terminal"
        default: action.capitalized
        }
    }

    /// A plan lists the crew's board tab beside the roles, keyed by the board's own tab label.
    /// `roles` are the manifest's role names: whatever else a plan names is the board.
    static func isBoard(_ action: CrewReply.Action, roles: [String]) -> Bool {
        !roles.isEmpty && !roles.contains(action.role)
    }

    /// How a plan row names its subject.
    static func name(_ action: CrewReply.Action, roles: [String]) -> String {
        isBoard(action, roles: roles) ? "the board" : action.role
    }

    private static func acts(_ action: CrewReply.Action) -> Bool { effect(action.action) != .none }

    /// The roles a start acts on: everything but those running, without an agent, or left alone.
    /// The board is not a role: see `boardActs`.
    static func rolesToStart(_ actions: [CrewReply.Action], roles: [String]) -> [String] {
        actions.filter { !isBoard($0, roles: roles) && acts($0) }.map(\.role)
    }

    /// The board's tab label when a start acts on it.
    static func boardToStart(_ actions: [CrewReply.Action], roles: [String]) -> String? {
        actions.first { isBoard($0, roles: roles) && acts($0) }?.role
    }

    /// "Will start lead and dev. reviewer is already running." The plan page's first line.
    static func summary(_ actions: [CrewReply.Action], roles: [String]) -> String? {
        guard !actions.isEmpty else { return nil }
        func names(_ verbs: Set<String>) -> [String] {
            actions.filter { verbs.contains($0.action) }.map { name($0, roles: roles) }
        }
        let known: Set<String> = ["create", "new", "resume", "repair", "running", "stopped", "skip"]
        var parts: [String] = []
        let started = names(["create"])
        if !started.isEmpty { parts.append("Will start \(list(started)).") }
        let fresh = names(["new"])
        if !fresh.isEmpty {
            parts.append("Will start \(fresh.count == 1 ? "a new conversation" : "new conversations") for \(list(fresh)).")
        }
        let resumed = names(["resume"])
        if !resumed.isEmpty { parts.append("Will resume \(list(resumed)).") }
        let repaired = names(["repair"])
        if !repaired.isEmpty { parts.append("Will start \(list(repaired)) in \(repaired.count == 1 ? "its" : "their") idle terminal.") }
        for action in actions where !known.contains(action.action) {
            parts.append("\(sentence(name(action, roles: roles))): \(verb(action.action)).")
        }
        let running = names(["running"])
        if !running.isEmpty { parts.append("\(sentence(list(running))) \(running.count == 1 ? "is" : "are") already running.") }
        let stopped = names(["stopped"])
        if !stopped.isEmpty {
            parts.append("\(sentence(list(stopped))) \(stopped.count == 1 ? "has" : "have") no agent; start leaves \(stopped.count == 1 ? "it" : "them") and the warnings say how to restart.")
        }
        let skipped = names(["skip"])
        if !skipped.isEmpty { parts.append("\(sentence(list(skipped))) \(skipped.count == 1 ? "is" : "are") left alone.") }
        return parts.joined(separator: " ")
    }

    /// The button that confirms the plan: "Start 2 Roles", "Recover 1 Role", "Start 2 Roles and the Board",
    /// "Start 1, Recover 2"; nil when start would act on nothing. Only roles are counted.
    static func startTitle(_ actions: [CrewReply.Action], roles: [String]) -> String? {
        if actions.isEmpty { return "Start Crew" }
        let own = actions.filter { !isBoard($0, roles: roles) }
        let recovering = own.filter { effect($0.action) == .recover }.count
        let starting = own.filter { [.start, .other].contains(effect($0.action)) }.count
        func count(_ n: Int) -> String { n == 1 ? "1 Role" : "\(n) Roles" }
        let board = actions.first { isBoard($0, roles: roles) && acts($0) }
        let boardVerb = board.map { effect($0.action) == .recover ? "Recover" : "Start" }
        let base: String?
        switch (starting, recovering) {
        case (0, 0): base = nil
        case (_, 0): base = "Start \(count(starting))"
        case (0, _): base = "Recover \(count(recovering))"
        default: base = "Start \(starting), Recover \(recovering)"
        }
        switch (base, boardVerb) {
        case (nil, nil): return nil
        case (let base?, nil): return base
        case (nil, let verb?): return "\(verb) the Board"
        case (let base?, _?): return base + " and the Board"
        }
    }

    /// What the plan page says when a plan lists no role at all.
    static let emptyPlan = "The plan lists no role actions."

    /// Why the plan has nothing to start.
    static func idleNote(_ actions: [CrewReply.Action]) -> String {
        actions.allSatisfy { isRunning($0.action) } ? "Every role is already running." : "There is nothing for start to do."
    }

    /// What a finished start did: "Crew started: 2 started, 1 recovered, 1 already running."
    /// Roles are counted; the board is named after them.
    static func result(_ actions: [CrewReply.Action], roles: [String]) -> String {
        let own = actions.filter { !isBoard($0, roles: roles) }
        func count(_ verbs: Set<String>) -> Int { own.filter { verbs.contains($0.action) }.count }
        var parts: [String] = []
        let started = count(["create", "new"]), recovered = count(["resume", "repair"])
        let running = count(["running"]), stopped = count(["stopped"]), skipped = count(["skip"])
        if started > 0 { parts.append("\(started) started") }
        if recovered > 0 { parts.append("\(recovered) recovered") }
        if running > 0 { parts.append("\(running) already running") }
        if stopped > 0 { parts.append("\(stopped) without an agent") }
        if skipped > 0 { parts.append("\(skipped) left alone") }
        let known: Set<String> = ["create", "new", "resume", "repair", "running", "stopped", "skip"]
        for verb in Set(own.map(\.action)).subtracting(known).sorted() {
            parts.append("\(count([verb])) \(verb)")
        }
        for board in actions.filter({ isBoard($0, roles: roles) }) {
            switch board.action {
            case "create", "new": parts.append("the board started")
            case "resume", "repair": parts.append("the board recovered")
            case "running": parts.append("the board already running")
            case "stopped": parts.append("the board without an agent")
            case "skip": parts.append("the board left alone")
            default: parts.append("the board \(board.action)")
            }
        }
        return parts.isEmpty ? "Crew started." : "Crew started: " + parts.joined(separator: ", ") + "."
    }

    /// A list that starts a sentence: "the board" gets its capital.
    private static func sentence(_ text: String) -> String {
        text.hasPrefix("the board") ? "T" + text.dropFirst() : text
    }

    private static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        default: names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }
}

/// A crew start that runs outside any sheet: the sheet starts it and closes, and the Crew tab
/// shows its progress and result. One start at a time per window.
@MainActor
final class CrewStartModel: ObservableObject {
    struct Run: Equatable {
        let identity: [String]
        let space: String
        /// The roles the start will act on.
        let roles: [String]
        /// The board's tab label when the start acts on it too.
        var board: String?
        /// How many of them have a new live terminal.
        var started = 0
        var cancelling = false
    }

    struct Outcome: Equatable {
        enum Kind: Equatable { case started, stopped, failed }
        let identity: [String]
        let kind: Kind
        let message: String
    }

    @Published private(set) var run: Run?
    @Published private(set) var outcome: Outcome?
    /// Said to VoiceOver on start and on each result.
    var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    var pollInterval: Duration = .seconds(2)

    private var task: Task<Void, Never>?
    private var cancellation: ProcessCancellation?

    static let stoppedMessage = "Crew start stopped. Roles already started keep running; Start Crew… again shows what’s left."
    static let failureAdvice = " Some roles may have started; Start Crew… again shows what’s left."

    /// Starts the crew in the background. `space` is the Space's label. `start` starts the roles,
    /// which `cancel()` can stop; `live` names the roles that have a live terminal now. False
    /// while another start runs.
    @discardableResult
    func begin(identity: [String], space: String, roles: [String], board: String? = nil,
               start: @escaping @MainActor (ProcessCancellation) async throws -> CrewReply,
               live: @escaping @MainActor () async throws -> Set<String>) -> Bool {
        guard run == nil else { return false }
        outcome = nil
        let cancellation = ProcessCancellation()
        self.cancellation = cancellation
        run = Run(identity: identity, space: space, roles: roles, board: board)
        let watched = Set(roles).union(board.map { [$0] } ?? [])
        announce("Starting the crew in \(space).")
        task = Task { [weak self] in
            let baseline = (try? await live()) ?? []
            let poller = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: self?.pollInterval ?? .seconds(2))
                    guard !Task.isCancelled, let now = try? await live() else { continue }
                    self?.recordStarted(now.subtracting(baseline).intersection(watched).count)
                }
            }
            do {
                let reply = try await start(cancellation)
                poller.cancel()
                self?.finish(identity, .started, CrewPlanWords.result(reply.actions, roles: reply.roles.map(\.name)))
            } catch {
                poller.cancel()
                if cancellation.isCancelled || error is CancellationError {
                    self?.finish(identity, .stopped, Self.stoppedMessage)
                } else {
                    self?.finish(identity, .failed, error.localizedDescription
                        + Self.failureAdvice)
                }
            }
        }
        return true
    }

    /// Stops the start. Whatever it already started keeps running.
    func cancel() {
        guard var current = run, !current.cancelling else { return }
        current.cancelling = true
        run = current
        cancellation?.cancel()
    }

    func dismissOutcome() { outcome = nil }

    private func recordStarted(_ count: Int) {
        guard var current = run, current.started != count else { return }
        current.started = count
        run = current
    }

    private func finish(_ identity: [String], _ kind: Outcome.Kind, _ message: String) {
        run = nil
        task = nil
        cancellation = nil
        outcome = Outcome(identity: identity, kind: kind, message: message)
        announce(message)
    }
}

extension CrewRestart.Facts {
    /// What a restart reads of a terminal of `terminal.list`.
    init(_ terminal: CoreTerminal) {
        self.init(live: terminal.state == "live", shellPid: terminal.pid, foregroundPid: terminal.foreground?.pid,
                  foregroundArgv: terminal.foreground?.argv ?? [], app: terminal.status?.app,
                  state: CoreSessionBackend.agentState(terminal),
                  asking: AgentStatusRules.needsYou(root: terminal.status, records: terminal.records), labels: terminal.labels)
    }
}

/// A restart of some roles that runs outside any sheet, with its progress and result in the Crew tab (#504). One at a
/// time per window, and never while a start runs.
@MainActor
final class CrewRestartModel: ObservableObject {
    struct Run: Equatable {
        let identity: [String]
        let space: String
        let roles: [String]
        var cancelling = false
    }

    struct Outcome: Equatable {
        let identity: [String]
        /// One line per role, in the order they were asked.
        let lines: [String]
        let failed: Bool
    }

    @Published private(set) var run: Run?
    @Published private(set) var outcome: Outcome?
    /// Said to VoiceOver on start and on the result.
    var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    private var task: Task<Void, Never>?
    private var cancellation: ProcessCancellation?

    /// Restarts `roles`. False while another restart runs.
    @discardableResult
    func begin(identity: [String], space: String, roles: [String],
               restart: @escaping @MainActor (ProcessCancellation) async throws -> CrewLauncher.Restart.Report) -> Bool {
        guard run == nil, !roles.isEmpty else { return false }
        outcome = nil
        let cancellation = ProcessCancellation()
        self.cancellation = cancellation
        run = Run(identity: identity, space: space, roles: roles)
        announce(roles.count == 1 ? "Restarting \(roles[0])." : "Restarting \(roles.count) roles.")
        task = Task { [weak self] in
            do {
                let report = try await restart(cancellation)
                self?.finish(identity, report.lines + report.warnings, report.failed)
            } catch {
                self?.finish(identity, [error.localizedDescription], true)
            }
        }
        return true
    }

    /// Stops after the role being restarted; the others are left as they are.
    func cancel() {
        guard var current = run, !current.cancelling else { return }
        current.cancelling = true
        run = current
        cancellation?.cancel()
    }

    func dismissOutcome() { outcome = nil }

    private func finish(_ identity: [String], _ lines: [String], _ failed: Bool) {
        run = nil
        task = nil
        cancellation = nil
        outcome = Outcome(identity: identity, lines: lines, failed: failed)
        announce(lines.joined(separator: " "))
    }
}
