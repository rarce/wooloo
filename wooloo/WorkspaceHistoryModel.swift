import Foundation

/// The graph of Explorer > History for one Space at a time. It owns its reads, not the view's tasks: a refresh every few
/// seconds must not cancel a read over a slow line before it ends.
@MainActor
final class WorkspaceHistoryModel: ObservableObject {
    struct Request: Equatable, Sendable {
        /// Of the graph on screen, when an equal repository would give the same one.
        var signature: String?
        var limit: Int
    }

    /// What a read brings: nil for the graph when nothing changed.
    struct Answer: Sendable {
        var graph: HistoryGraph?
        /// The crew's roles by the canonical path of their worktrees, read each time.
        var roles: [String: String] = [:]
    }

    @Published private(set) var graph: HistoryGraph?
    @Published private(set) var rows: [HistoryRow] = []
    /// Why the last read failed; the graph of the one before stays.
    @Published private(set) var error: String?
    @Published private(set) var isLoadingMore = false
    /// By the path of the worktree.
    @Published private(set) var agents: [String: HistoryAgent] = [:]
    @Published var selection: HistoryRowID?
    private(set) var folds = HistoryFolds()
    /// The branches that landed on the base by a squash.
    private(set) var landed: [Data: HistoryLanding] = [:]

    /// Replaced by tests, which answer when they want to.
    private let read: @Sendable (WorkspaceFileLocation, Request) async -> Result<Answer, Error>
    private let readPatches: @Sendable (WorkspaceFileLocation, HistoryLanded.Question) async -> HistoryPatches?
    private var location: WorkspaceFileLocation?
    private var limit = HistoryGraph.page
    /// Counts the refreshes asked for; a read that ends after another one was asked is followed by one more.
    private var requested = 0
    private var worker: Task<Void, Never>?
    private var roles: [String: String] = [:]
    private var panes: [ReviewWorktrees.Pane] = []
    /// The canonical spelling of the folders seen, so a change of an agent's state touches no disk.
    private var spellings: [String: String] = [:]
    /// By commits, whose patches never change, so it outlives the Space.
    private var patches = HistoryPatches()
    /// The search for landed branches in the graph on screen.
    private var search: HistoryLanded?
    /// Reads the patches, apart from the graph's reads, which don't wait for it.
    private(set) var searching: Task<Void, Never>?

    init(read: @escaping @Sendable (WorkspaceFileLocation, Request) async -> Result<Answer, Error> = { await WorkspaceHistoryModel.read($0, $1) },
         readPatches: @escaping @Sendable (WorkspaceFileLocation, HistoryLanded.Question) async -> HistoryPatches? = { await WorkspaceHistoryModel.readPatches($0, $1) }) {
        self.read = read
        self.readPatches = readPatches
    }

    /// Whether what is published is of `location`, and not of the Space shown before.
    func isShowing(_ location: WorkspaceFileLocation?) -> Bool { self.location?.identity == location?.identity }

    /// Where the list opens: the header of the Space's own branch.
    var currentHeader: HistoryRowID? { graph?.current.map { .group($0.id) } }

    /// Reads `location`, keeping what is on screen when it is the same Space. The refreshes that come while a read runs
    /// share the next one.
    @discardableResult
    func refresh(at location: WorkspaceFileLocation?) -> Task<Void, Never>? {
        if location?.identity != self.location?.identity { reset() }
        self.location = location
        guard let location else { return nil }
        requested += 1
        if let worker { return worker }
        let task = Task { [weak self] in
            while let self, !Task.isCancelled {
                let served = self.requested
                await self.load(location)
                // Another Space's worker may have taken its place meanwhile.
                guard !Task.isCancelled else { return }
                if served == self.requested { self.worker = nil; return }
            }
        }
        worker = task
        return task
    }

    /// Reads one more page of the base.
    @discardableResult
    func showMore() -> Task<Void, Never>? {
        guard let location, let graph, graph.hasMore, !isLoadingMore else { return nil }
        limit = graph.reading.mainLimit + HistoryGraph.page
        isLoadingMore = true
        return refresh(at: location)
    }

    private func reset() {
        worker?.cancel()
        worker = nil
        searching?.cancel()
        searching = nil
        landed = [:]
        search = nil
        patches.forgetUnread()
        graph = nil
        rows = []
        error = nil
        isLoadingMore = false
        selection = nil
        folds = HistoryFolds()
        limit = HistoryGraph.page
        agents = [:]
        roles = [:]
        spellings = [:]
    }

    private func load(_ location: WorkspaceFileLocation) async {
        let start = TerminalPipelineMetrics.now()
        let shown = graph?.reading
        let request = Request(signature: shown?.mainLimit == limit ? shown?.signature : nil, limit: limit)
        let result = await read(location, request)
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let answer):
            if error != nil { error = nil }
            roles = answer.roles
            if let graph = answer.graph {
                show(graph, at: location)
            }
            await matchAgents()
        case .failure(let failure):
            // The page that failed is not asked for again by itself.
            limit = shown?.mainLimit ?? limit
            error = failure.localizedDescription
        }
        if isLoadingMore { isLoadingMore = false }
        TerminalPipelineMetrics.spanShown("history", start: start, detail: location.isLocal ? "local" : "ssh")
    }

    /// Shows `graph`. A branch that landed stays so while its tip is the same and the commit is in the base: in the part that was
    /// read, or under what was its newest commit. One that shows commits it didn't have then, as when the branch below it went
    /// away, is looked at again.
    private func show(_ graph: HistoryGraph, at location: WorkspaceFileLocation) {
        let main = Set(graph.reading.main.map(\.id))
        let isLonger = self.graph?.reading.main.first.map { main.contains($0.id) } ?? false
        let before = Dictionary(uniqueKeysWithValues: (self.graph?.groups ?? []).map { ($0.id, $0) })
        var known: [Data: HistoryLanding] = [:]
        for group in graph.groups {
            guard let landing = landed[group.id], isLonger || main.contains(landing.commit), let old = before[group.id], old.head == group.head,
                  Set(group.commits.map(\.id)).isSubset(of: old.commits.map(\.id)) else { continue }
            known[group.id] = landing
        }
        let search = HistoryLanded(graph, known: known)
        self.graph = graph
        self.search = search
        patches.starts = patches.starts.filter { search.asks($0.key) }
        mark(search.landings(patches))
        rebuild()
        findLanded(at: location)
    }

    private func rebuild() {
        rows = graph?.rows(folds: folds, landed: landed) ?? []
        if let selection, !rows.contains(where: { $0.id == selection }) { self.selection = nil }
    }

    // MARK: Landed branches

    /// A branch that landed folds by itself, but not under the selection. Its header still says who works there.
    /// One that loses its mark opens, also when it was folded by hand meanwhile: what it shows now has not landed.
    private func mark(_ landed: [Data: HistoryLanding]) {
        for id in self.landed.keys where landed[id] == nil && folds.groups[id] == true { folds.groups[id] = nil }
        for group in graph?.groups ?? [] where landed[group.id] != nil && !folds.isFolded(group, landed: self.landed) && holdsSelection(group) {
            folds.groups[group.id] = false
        }
        self.landed = landed
    }

    private func holdsSelection(_ group: HistoryGroup) -> Bool {
        switch selection {
        case .commit(let id): group.commits.contains { $0.id == id }
        case .group(let id), .cut(let id): group.id == id
        default: false
        }
    }

    /// Asks for what the marks need, a little at a time. A graph that comes meanwhile doesn't start it again: the answers are
    /// about commits, so they stay true, and the next question is of the newer graph. Without an answer there is no other try until the repository
    /// changes; that one is for less, and what fails alone is given up.
    private func findLanded(at location: WorkspaceFileLocation) {
        guard searching == nil else { return }
        searching = Task { [weak self, readPatches] in
            while let search = self?.search, let question = self.flatMap({ search.question($0.patches) }) {
                let answer = await readPatches(location, question)
                guard !Task.isCancelled, let self, let newest = self.search else { return }
                self.patches.take(answer, to: question)
                let landed = newest.landings(self.patches)
                if landed != self.landed {
                    self.mark(landed)
                    self.rebuild()
                }
                if answer == nil || newest.question(self.patches) == question { break }
            }
            guard !Task.isCancelled else { return }
            self?.searching = nil
        }
    }

    // MARK: Agents

    /// The panes of the session, whose agents the headers name.
    @discardableResult
    func show(_ panes: [ReviewWorktrees.Pane]) -> Task<Void, Never>? {
        guard panes != self.panes else { return nil }
        self.panes = panes
        return Task { await matchAgents() }
    }

    private func matchAgents() async {
        guard let location, let reading = graph?.reading else { return }
        let folders = Set([reading.checkout] + reading.worktrees.map(\.path) + panes.compactMap(\.cwd)).subtracting(spellings.keys)
        if !folders.isEmpty {
            let found = await Self.canonical(folders, at: location)
            guard isShowing(location) else { return }
            spellings.merge(found) { _, new in new }
        }
        // Read again: the panes or the graph may have changed while the folders were looked up.
        guard let reading = graph?.reading else { return }
        let agents = HistoryAgents.byWorktree(reading, roles: roles, panes: panes) { spellings[$0] ?? ReviewWorktrees.normalized($0) }
        if agents != self.agents { self.agents = agents }
    }

    nonisolated private static func canonical(_ folders: Set<String>, at location: WorkspaceFileLocation) async -> [String: String] {
        guard location.isLocal else {
            return Dictionary(uniqueKeysWithValues: folders.map { ($0, ReviewWorktrees.normalized($0)) })
        }
        let found: [String: String]? = await WorkspaceFiles.blocking(at: location) {
            Dictionary(uniqueKeysWithValues: folders.map { ($0, ReviewWorktrees.normalized(WorkspaceFileWatcher.canonicalPath($0))) })
        }
        return found ?? [:]
    }

    // MARK: Folds and keyboard

    func toggle(_ row: HistoryRow) {
        guard let isFolded = row.isFolded else { return }
        setFolded(row, !isFolded)
    }

    func setFolded(_ row: HistoryRow, _ isFolded: Bool) {
        guard row.isFolded != nil, row.isFolded != isFolded else { return }
        folds.set(row, folded: isFolded)
        rebuild()
    }

    /// Up and down.
    func move(by offset: Int) {
        selection = HistoryNavigation.row(from: selection, by: offset, in: rows) ?? selection
    }

    /// Left folds what the selected row belongs to, or goes to its header; right opens it.
    func fold(_ isFolded: Bool) {
        switch HistoryNavigation.fold(isFolded, at: selection, in: rows) {
        case .fold(let row): setFolded(row, isFolded)
        case .select(let id): selection = id
        case nil: break
        }
    }

    var selectedRow: HistoryRow? { selection.flatMap { id in rows.first { $0.id == id } } }

    // MARK: The reads

    nonisolated static func readPatches(_ location: WorkspaceFileLocation, _ question: HistoryLanded.Question) async -> HistoryPatches? {
        await WorkspaceFiles.blocking(at: location, priority: .utility) { try? WorkspaceFiles.historyPatches(question, at: location) }
    }

    nonisolated static func read(_ location: WorkspaceFileLocation, _ request: Request) async -> Result<Answer, Error> {
        await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            Result {
                let crew = HistoryCrew.read(at: location)
                let reading = try WorkspaceFiles.history(since: request.signature, crewBase: crew.base, limit: request.limit, at: location)
                return Answer(graph: reading.map(HistoryGraph.init), roles: crew.roles)
            }
        }
    }
}

/// What the Space's crew says about its worktrees. Only on this Mac, where its manifest is.
struct HistoryCrew: Equatable, Sendable {
    /// The branch the roles' worktrees start from, which goes before the repository's own base, as in Review.
    var base: String?
    /// The worktree of each role, by canonical path.
    var roles: [String: String] = [:]

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(at location: WorkspaceFileLocation) -> HistoryCrew {
        guard location.isLocal, case .success(let manifest)? = try? CrewManifest.readBlocking(root: location.root),
              let worktrees = manifest.worktrees, !manifest.roles.isEmpty else { return HistoryCrew() }
        var crew = HistoryCrew(base: "\(worktrees.remote)/\(worktrees.branch)")
        for role in manifest.roles {
            guard let path = manifest.worktreePath(role.name) else { continue }
            crew.roles[ReviewWorktrees.normalized(WorkspaceFileWatcher.canonicalPath(path))] = role.name
        }
        return crew
    }
}
