import Foundation

// The model of review notes (epic #385, issue #393): the list a worktree keeps and how a send changes it
// (`ReviewNoteList`), the file it is kept in (`ReviewNotesFile`), who a send goes to (`ReviewNoteTargets`) and
// how Add Note is offered (`ReviewNoteActions`). All Foundation-only, so they are tested without a Mac; the
// observable inbox and its registry are at the end.

// MARK: The list

/// The notes of one worktree, and a send in flight. A value, so what a send may and may not do is tested
/// without a window: one send at a time, and a send removes exactly the notes that were in its message.
struct ReviewNoteList: Equatable, Sendable {
    static let maximumNotes = 200

    enum Refusal: Error, Equatable {
        case empty, tooLong, full, busy, unknown

        var message: String {
            switch self {
            case .empty: "A note needs some text."
            case .tooLong: "A note can be at most 8 KiB."
            case .full: "The inbox is full: send or delete some notes first."
            case .busy: "Notes are being sent."
            case .unknown: "That note is not in the inbox."
            }
        }
    }

    private(set) var notes: [ReviewNote]
    /// The last batch that was pasted, kept in memory for this run so the person can take it back.
    private(set) var lastSent: [ReviewNote] = []
    private var inFlight: [ReviewNote]?

    init(notes: [ReviewNote] = []) { self.notes = notes }

    var isSending: Bool { inFlight != nil }

    static func validate(text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Refusal.empty }
        guard text.utf8.count <= ReviewNote.maximumTextBytes else { throw Refusal.tooLong }
    }

    /// A note may be added during a send: it is not in the message, so it stays.
    mutating func add(_ note: ReviewNote) throws {
        try Self.validate(text: note.text)
        guard notes.count < Self.maximumNotes else { throw Refusal.full }
        guard !notes.contains(where: { $0.id == note.id }) else { return }
        notes.append(note)
    }

    mutating func setText(_ text: String, of id: UUID) throws {
        guard !isSending else { throw Refusal.busy }
        try Self.validate(text: text)
        guard let index = notes.firstIndex(where: { $0.id == id }) else { throw Refusal.unknown }
        notes[index].text = text
    }

    mutating func remove(_ id: UUID) throws {
        guard !isSending else { throw Refusal.busy }
        guard let index = notes.firstIndex(where: { $0.id == id }) else { throw Refusal.unknown }
        notes.remove(at: index)
    }

    mutating func removeAll() throws {
        guard !isSending else { throw Refusal.busy }
        notes = []
    }

    /// Starts a send of `ids` (all notes when nil): the notes in the inbox's order, or nil when a send is under
    /// way or there is nothing to send.
    mutating func beginSend(ids: Set<UUID>? = nil) -> [ReviewNote]? {
        guard !isSending else { return nil }
        let chosen = notes.filter { ids?.contains($0.id) ?? true }
        guard !chosen.isEmpty else { return nil }
        inFlight = chosen
        return chosen
    }

    /// Ends the send. When it was pasted, exactly the notes of its message leave the inbox, whatever else
    /// changed meanwhile, and they become the last sent batch. Any other outcome keeps every note.
    mutating func finishSend(pasted: Bool) {
        guard let sent = inFlight else { return }
        inFlight = nil
        guard pasted else { return }
        let gone = Set(sent.map(\.id))
        notes.removeAll { gone.contains($0.id) }
        lastSent = sent
    }

    /// Adds notes that are not here yet (ones read from the file after it could not be read), by the time they were
    /// written, up to the cap.
    mutating func merge(_ others: [ReviewNote]) {
        let present = Set(notes.map(\.id))
        let room = max(Self.maximumNotes - notes.count, 0)
        let fresh = others.filter { !present.contains($0.id) }.prefix(room)
        guard !fresh.isEmpty else { return }
        notes = (notes + fresh).enumerated().sorted {
            $0.element.created == $1.element.created ? $0.offset < $1.offset : $0.element.created < $1.element.created
        }.map(\.element)
    }

    /// Puts the last sent batch back, with the notes in the order they were written, and forgets the batch.
    mutating func restoreLastSent() throws {
        guard !isSending else { throw Refusal.busy }
        guard !lastSent.isEmpty else { return }
        let present = Set(notes.map(\.id))
        let back = lastSent.filter { !present.contains($0.id) }
        guard notes.count + back.count <= Self.maximumNotes else { throw Refusal.full }
        notes = (notes + back).enumerated().sorted {
            $0.element.created == $1.element.created ? $0.offset < $1.offset : $0.element.created < $1.element.created
        }.map(\.element)
        lastSent = []
    }
}

// MARK: The file

/// Where the notes are kept: `review-notes.json` beside `review-viewed.json`, in `WOOLOO_SESSION_STORAGE_ROOT`
/// when it is set (so a check never touches the real notes). `{ "version": 1, "worktrees": { key: [note] } }`.
///
/// The version is a property of the whole file, set at every save: 2 while any worktree has a note on the file in the
/// work tree (`anchoring`), 1 otherwise, so an earlier wooloo, which reads a higher version as a newer file and
/// shows nothing, is shut out only while such a note exists. The key `anchoring` appears only in version 2.
struct ReviewNotesFile: Sendable {
    /// The version of a file with no note on the file, which every wooloo reads.
    static let baseVersion = 1
    /// The version of a file that holds one.
    static let workTreeVersion = 2
    /// The newest version this wooloo reads and writes; a higher one is a newer wooloo's and is left alone.
    static let supportedVersion = workTreeVersion

    /// The version `worktrees` must be written as: over every worktree's notes, not the one being saved.
    static func version(of worktrees: [String: [ReviewNote]]) -> Int {
        worktrees.values.contains { $0.contains { $0.anchoring == .workTree } } ? workTreeVersion : baseVersion
    }
    static let name = "review-notes.json"
    static let unreadablePrefix = "review-notes.json.unreadable-"
    static let keptUnreadable = 3

    let url: URL

    static var standard: ReviewNotesFile {
        let override = ProcessInfo.processInfo.environment["WOOLOO_SESSION_STORAGE_ROOT"]
        let root = override.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("wooloo", isDirectory: true)
        return ReviewNotesFile(url: root.appendingPathComponent(name))
    }

    /// The key of a worktree: its machine's context (or `local`) and its root, so two machines' `/home/x/repo`
    /// do not share notes.
    static func key(context: String?, root: String) -> String { (context ?? "local") + "\u{0}" + root }

    private struct Header: Decodable { let version: Int }
    private struct Contents: Codable {
        var version: Int
        var worktrees: [String: [ReviewNote]]
    }

    private enum State {
        case missing
        case readable(Contents)
        case unreadable
        /// Written by a newer wooloo: read as empty and never written over.
        case newer
        /// The file is there but could not be read (a transient I/O or permission error): nothing is written over it.
        case failed
    }

    /// Only a file that is not there is missing: any other read error must not look like an empty file, or the
    /// next save would erase the other worktrees' notes.
    private static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOENT) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain, underlying.code == Int(ENOENT) { return true }
        return false
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func read() -> State {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { return Self.isMissing(error) ? .missing : .failed }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { return .unreadable }
        if header.version > Self.supportedVersion { return .newer }
        guard let contents = try? Self.decoder.decode(Contents.self, from: data) else { return .unreadable }
        return .readable(contents)
    }

    /// What a load found: the notes, and why saving is off when it is (design 3).
    struct Loaded: Equatable {
        var notes: [ReviewNote]
        var problem: String?
        /// The problem may pass (a read error); a newer file's does not.
        var isTransient = false
        var savingDisabled: Bool { problem != nil }
    }

    static let newerMessage = "Notes are not being saved: the notes file is from a newer wooloo."
    static let unreadableMessage = "The notes file couldn't be read; changes aren't saved."

    /// What is saved for `key`, including every `saveLater` made before: a read waits for the writes ahead of it.
    /// Saving is off for a file from a newer wooloo, which this one will not write over, and for one that could not
    /// be read now; the second is tried again.
    func load(key: String) -> Loaded {
        Self.flush()
        switch read() {
        case .readable(let contents): return Loaded(notes: contents.worktrees[key] ?? [])
        case .newer: return Loaded(notes: [], problem: Self.newerMessage)
        case .failed: return Loaded(notes: [], problem: Self.unreadableMessage, isTransient: true)
        case .missing, .unreadable: return Loaded(notes: [])
        }
    }

    /// One serial queue for every writer in the process, with the writes waiting for it coalesced by file and
    /// worktree: only the last value of each is written, and two windows never interleave a read-modify-write.
    private final class Writes: @unchecked Sendable {
        let queue = DispatchQueue(label: "dev.wooloo.review-notes", qos: .utility)
        let lock = NSLock()
        var pending: [String: (file: ReviewNotesFile, key: String, notes: [ReviewNote])] = [:]
        var scheduled = false
    }
    private static let writes = Writes()

    /// Saves `key`'s notes off the calling thread. The latest value wins.
    func saveLater(key: String, notes: [ReviewNote]) {
        let writes = Self.writes
        writes.lock.lock()
        writes.pending[url.path + "\u{1}" + key] = (self, key, notes)
        let start = !writes.scheduled
        writes.scheduled = true
        writes.lock.unlock()
        guard start else { return }
        writes.queue.async {
            while true {
                writes.lock.lock()
                let batch = writes.pending
                writes.pending = [:]
                if batch.isEmpty { writes.scheduled = false }
                writes.lock.unlock()
                if batch.isEmpty { return }
                for entry in batch.values { entry.file.save(key: entry.key, notes: entry.notes) }
            }
        }
    }

    /// Waits until every `saveLater` made so far is written (tests, and a quit).
    static func flush() { writes.queue.sync {} }

    /// Saves `key`'s notes into the file as it is now, atomically and readable by the user only. A file that does
    /// not decode is first moved to `review-notes.json.unreadable-<UTC time>` (the three newest are kept); a file
    /// from a newer version is left alone. Call it on the queue (`saveLater`), or where blocking is fine.
    func save(key: String, notes: [ReviewNote], now: Date = Date()) {
        var contents = Contents(version: Self.baseVersion, worktrees: [:])
        switch read() {
        case .newer:
            NSLog("wooloo: review notes not saved: %@ is from a newer version", url.path)
            return
        case .failed:
            NSLog("wooloo: review notes not saved: %@ could not be read; they stay in memory and are saved with the next change", url.path)
            return
        case .readable(let saved): contents = saved
        case .unreadable: moveAside(now: now)
        case .missing: break
        }
        contents.worktrees[key] = notes.isEmpty ? nil : notes
        // After the merge, over every worktree the file holds: B saving only diff notes must not undo A's version.
        contents.version = Self.version(of: contents.worktrees)
        guard let data = try? Self.encoder.encode(contents) else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".review-notes-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temporary.path, url.path) != 0 { try? FileManager.default.removeItem(at: temporary) }
    }

    private func moveAside(now: Date) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let directory = url.deletingLastPathComponent()
        var destination = directory.appendingPathComponent(Self.unreadablePrefix + formatter.string(from: now))
        var suffix = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent(Self.unreadablePrefix + formatter.string(from: now) + "-\(suffix)")
            suffix += 1
        }
        guard rename(url.path, destination.path) == 0 else { return }
        chmod(destination.path, 0o600)
        NSLog("wooloo: review notes file did not decode; kept as %@", destination.lastPathComponent)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(Self.unreadablePrefix) }.sorted(by: >)
        for stale in names.dropFirst(Self.keptUnreadable) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(stale))
        }
    }
}

// MARK: The target

/// Who a send goes to (design 5), over what the window can say: the live snapshot, the crew's own record of
/// where its roles are, and the store's focus history. The rules run again at send time.
enum ReviewNoteTargets {
    enum Why: Equatable, Sendable {
        case crewRole(String)
        case worktree
        case lastFocused
        case chosen
    }

    struct Choice: Equatable, Sendable {
        let paneID: String
        /// The agent's name among the Space's agents (`names(of:in:)`): its crew role, else what the sidebar calls it,
        /// with its tab or pane where another has the same.
        let name: String
        let status: String?
        let why: Why
        /// `name` with its long parts cut in the middle, when it has any.
        var shortened: String? = nil
        /// The agent itself, which another one started later in its pane is not.
        var agent: HerdrAgent.Identity? = nil

        var shortName: String { shortened ?? name }
        var isBlocked: Bool { status == "blocked" }
    }

    /// The agent the person was last shown in each pane, so that another one that started there is not taken for it when the
    /// target is read again. It outlives the moment in which the pane has no agent.
    struct Shown: Equatable, Sendable {
        private var agents: [String: HerdrAgent.Identity] = [:]

        /// `target` is shown now, or nobody is; `live` are the panes of the Space that have an agent.
        mutating func show(_ target: HerdrAgent.Identity?, live: Set<String>) {
            guard let target else { return }
            // The target is another pane though the earlier one still has its agent: that one is not what the person waits for.
            agents = agents.filter { $0.key == target.paneID || !live.contains($0.key) }
            // One whose program was not known yet is known better now.
            if let known = agents[target.paneID], known.processID != nil || !known.isSame(as: target) { return }
            agents[target.paneID] = target
        }

        /// Whether `target` is another agent than the one shown in its pane.
        func isReplaced(by target: HerdrAgent.Identity) -> Bool {
            agents[target.paneID].map { !$0.isSame(as: target) } ?? false
        }

        /// The person was told of `target`.
        mutating func told(of target: HerdrAgent.Identity?) {
            if let target { agents[target.paneID] = target }
        }

        mutating func forget() { agents = [:] }
    }

    /// What the tray and the editor's notes popover say of who a send goes to: "To Claude (in this worktree)".
    static func line(for choice: Choice?) -> String {
        guard let choice else { return "No agent here: use Copy" }
        let why: String
        switch choice.why {
        case .crewRole(let role): why = choice.name == role ? "crew role" : "crew role \(role)"
        case .worktree: why = "in this worktree"
        case .lastFocused: why = "last focused"
        case .chosen: why = "chosen"
        }
        return "To \(choice.shortName) (\(why))" + (choice.isBlocked ? ", waiting for an answer" : "")
    }

    struct Terminal: Equatable, Sendable {
        /// The terminal's address, which is its pane id.
        let address: String
        /// Its `crew.tab` label: the role it runs.
        let role: String
    }

    struct Inputs {
        var snapshot: HerdrSnapshot?
        /// The Space being reviewed in.
        var workspaceID: String
        /// The reviewed worktree's root and the other worktree roots of the Space.
        var worktree: String
        var otherRoots: [String] = []
        /// The crew's roles that have a worktree, and the crew's live terminals (herdr-core only).
        var roles: [(name: String, path: String)] = []
        var terminals: [Terminal] = []
        /// The store's focus history for this Space, newest first.
        var focusHistory: [String] = []
    }

    /// The live agents of the Space, in the snapshot's order.
    static func agents(in inputs: Inputs) -> [(pane: HerdrPane, agent: HerdrAgent)] {
        guard let snapshot = inputs.snapshot else { return [] }
        return snapshot.panes.filter { $0.workspaceID == inputs.workspaceID }.compactMap { pane in
            snapshot.agents.first { $0.paneID == pane.paneID }.map { (pane, $0) }
        }
    }

    /// What to call each agent of the Space, by pane, so that no two read the same: its crew role, else its name as the
    /// sidebar shows it; then, for those that share one, the tab, and the pane where the tab does not tell them apart.
    /// `limit` cuts each part, and they are told apart as cut.
    static func names(in inputs: Inputs, limit: Int = .max) -> [String: String] {
        let agents = agents(in: inputs)
        func cut(_ text: String) -> String {
            guard text.count > limit else { return text }
            return "\(text.prefix(limit - limit / 3 - 1))…\(text.suffix(limit / 3))"
        }
        let base = Dictionary(agents.map { found in
            (found.pane.paneID, cut(inputs.terminals.first { $0.address == found.pane.paneID }?.role ?? found.agent.displayName))
        }, uniquingKeysWith: { first, _ in first })
        // Herdr's numbered tab names read as "tab 2", as in the sidebar.
        let tabs = Dictionary(agents.map { found in
            let label = inputs.snapshot?.tabs.first { $0.tabID == found.pane.tabID }?.label ?? ""
            return (found.pane.paneID, cut(label.allSatisfy(\.isNumber) && !label.isEmpty ? "tab \(label)" : label))
        }, uniquingKeysWith: { first, _ in first })
        var names = base.reduce(into: [String: String]()) { result, entry in
            let others = base.filter { $0.value == entry.value && $0.key != entry.key }.map(\.key)
            guard !others.isEmpty else { result[entry.key] = entry.value; return }
            let tab = tabs[entry.key] ?? ""
            let tells = !tab.isEmpty && !others.contains { tabs[$0] == tab }
            result[entry.key] = "\(entry.value) · \(tells ? tab : entry.key)"
        }
        // Someone's own name may read as another's with its tab: the pane, which no two share, settles it.
        let repeated = Set(Dictionary(grouping: names.values, by: { $0 }).filter { $0.value.count > 1 }.keys)
        for (pane, name) in names where repeated.contains(name) { names[pane] = "\(name) · \(pane)" }
        return names
    }

    /// The parts of a name that are longer than this are cut where the button and its menu show it.
    static let shownNameLimit = 32

    private static func choice(_ found: (pane: HerdrPane, agent: HerdrAgent), _ why: Why, in inputs: Inputs) -> Choice {
        let pane = found.pane.paneID
        let name = names(in: inputs)[pane] ?? found.agent.displayName
        let short = names(in: inputs, limit: shownNameLimit)[pane] ?? name
        return Choice(paneID: pane, name: name, status: found.agent.agentStatus, why: why,
                      shortened: short == name ? nil : short, agent: found.agent.identity)
    }

    /// Every live agent of the Space, for the menu that picks another for one send.
    static func candidates(_ inputs: Inputs) -> [Choice] {
        agents(in: inputs).map { choice($0, .chosen, in: inputs) }
    }

    static func choose(_ inputs: Inputs) -> Choice? {
        let live = agents(in: inputs)
        let root = ReviewWorktrees.normalized(inputs.worktree)
        // 1. The crew role whose worktree this is, by the crew's own record of its terminal.
        for role in inputs.roles where ReviewWorktrees.normalized(role.path) == root {
            let panes = Set(live.map(\.pane.paneID))
            let claiming = inputs.terminals.filter { $0.role == role.name && panes.contains($0.address) }
            if claiming.count == 1, let found = live.first(where: { $0.pane.paneID == claiming[0].address }) {
                return choice(found, .crewRole(role.name), in: inputs)
            }
        }
        // 2. An agent whose pane is in this worktree: a pane belongs to the innermost known worktree holding it.
        let roots = ([inputs.worktree] + inputs.otherRoots).map(ReviewWorktrees.normalized)
        let inside = live.enumerated().filter { _, found in
            guard let cwd = found.pane.cwd.map(ReviewWorktrees.normalized) else { return false }
            let innermost = roots.filter { ReviewWorktrees.contains($0, cwd) }.max { $0.count < $1.count }
            return innermost == root
        }
        let ranked = inside.sorted { left, right in
            func key(_ item: (offset: Int, element: (pane: HerdrPane, agent: HerdrAgent))) -> (Int, Int, Int) {
                (inputs.focusHistory.firstIndex(of: item.element.pane.paneID) ?? Int.max,
                 item.element.agent.agentStatus == "blocked" ? 1 : 0, item.offset)
            }
            return key(left) < key(right)
        }
        if let first = ranked.first { return choice(first.element, .worktree, in: inputs) }
        // 3. The Space's last focused agent that is still there.
        for paneID in inputs.focusHistory {
            if let found = live.first(where: { $0.pane.paneID == paneID }) { return choice(found, .lastFocused, in: inputs) }
        }
        return nil
    }
}

// MARK: Add Note as a diff action

/// Offers Add Note to a table's context menu and action bar (#392 composes it into the review's `DiffActions`).
/// It holds only the options, so it is rebuilt when they change and never goes stale with the selection: what
/// can be noted is read from the target.
struct ReviewNoteActions: DiffActions {
    let options: DiffOptions
    let begin: @MainActor @Sendable (DiffTarget) -> Void

    init(options: DiffOptions, begin: @escaping @MainActor @Sendable (DiffTarget) -> Void) {
        self.options = options
        self.begin = begin
    }

    func availability(of action: DiffAction, for target: DiffTarget) -> DiffActionAvailability {
        guard action == .addNote else { return .unavailable(reason: nil) }
        switch target {
        case .file:
            return .unavailable(reason: nil)
        case .hunk:
            break
        case .lines(let ids):
            // Nothing selected, a line revealed from a gap, or lines of two files cannot be noted.
            guard let first = ids.first, ids.allSatisfy({ $0.hunk != nil && $0.file == first.file }) else {
                return .unavailable(reason: nil)
            }
        }
        // Under -w a patch's context is not the file's, so the quotation would not be what the file says.
        if let reason = options.hunkActionsNote { return .unavailable(reason: reason) }
        return .available
    }

    func perform(_ action: DiffAction, on target: DiffTarget) async throws {
        guard action == .addNote, availability(of: action, for: target).isAvailable else { return }
        await begin(target)
    }
}

// MARK: The observable inbox

#if canImport(Combine)
import Combine

/// The inbox of one worktree: its list, kept in the file. There is one per worktree per process
/// (`ReviewNoteInboxes`), so every window's review shows and changes the same notes.
@MainActor
final class ReviewNoteInbox: ObservableObject {
    let key: String
    private let file: ReviewNotesFile
    @Published private(set) var list: ReviewNoteList
    /// Why notes are not being saved (a file from a newer wooloo, or one that could not be read): they work in
    /// memory meanwhile.
    @Published private(set) var savingProblem: String?
    private var problemIsTransient = false
    var savingDisabled: Bool { savingProblem != nil }

    init(key: String, file: ReviewNotesFile) {
        self.key = key
        self.file = file
        // Read on the main thread: a worktree's notes are few and small.
        let loaded = file.load(key: key)
        list = ReviewNoteList(notes: loaded.notes)
        savingProblem = loaded.problem
        problemIsTransient = loaded.isTransient
    }

    /// Reads the file again when it could not be read: once it can be, its notes join the ones written meanwhile and
    /// saving is back on. Called when the tray opens and before a note is added.
    func retryLoad() {
        guard problemIsTransient else { return }
        let loaded = file.load(key: key)
        guard !loaded.savingDisabled else {
            // Still not saving, perhaps for another reason now (the file was replaced by a newer wooloo's).
            savingProblem = loaded.problem
            problemIsTransient = loaded.isTransient
            return
        }
        savingProblem = nil
        problemIsTransient = false
        var next = list
        next.merge(loaded.notes)
        list = next
        file.saveLater(key: key, notes: next.notes)
    }

    var notes: [ReviewNote] { list.notes }
    var lastSent: [ReviewNote] { list.lastSent }
    var isSending: Bool { list.isSending }

    private func change(_ body: (inout ReviewNoteList) throws -> Void) throws {
        var next = list
        try body(&next)
        guard next != list else { return }
        let notesChanged = next.notes != list.notes
        list = next
        if notesChanged, !savingDisabled { file.saveLater(key: key, notes: next.notes) }
    }

    func add(_ note: ReviewNote) throws {
        retryLoad()
        try change { try $0.add(note) }
    }
    func setText(_ text: String, of id: UUID) throws { try change { try $0.setText(text, of: id) } }
    func remove(_ id: UUID) throws { try change { try $0.remove(id) } }
    func removeAll() throws { try change { try $0.removeAll() } }
    func restoreLastSent() throws { try change { try $0.restoreLastSent() } }

    func beginSend(ids: Set<UUID>? = nil) -> [ReviewNote]? {
        var next = list
        guard let batch = next.beginSend(ids: ids) else { return nil }
        list = next
        return batch
    }

    func finishSend(pasted: Bool) { try? change { $0.finishSend(pasted: pasted) } }
}

/// The inboxes of the process, one per worktree and file: a second window's review of the same worktree gets
/// the first one's inbox, so two windows adding notes never overwrite each other.
@MainActor
final class ReviewNoteInboxes {
    static let shared = ReviewNoteInboxes()

    private var inboxes: [String: ReviewNoteInbox] = [:]

    func inbox(context: String?, root: String, file: ReviewNotesFile = .standard) -> ReviewNoteInbox {
        let key = ReviewNotesFile.key(context: context, root: root)
        let identity = file.url.path + "\u{1}" + key
        if let existing = inboxes[identity] { return existing }
        let created = ReviewNoteInbox(key: key, file: file)
        inboxes[identity] = created
        return created
    }
}
#endif
