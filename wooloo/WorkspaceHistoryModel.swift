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
    /// The branches whose work is in the base by a squash.
    private(set) var merged: [Data: HistoryMerge] = [:]

    /// Replaced by tests, which answer when they want to.
    private let read: @Sendable (WorkspaceFileLocation, Request) async -> Result<Answer, Error>
    private let readPatches: @Sendable (WorkspaceFileLocation, HistoryMerged.Question) async -> HistoryPatches?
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
    /// Reads the patches, apart from the graph's reads, which don't wait for it.
    private(set) var merging: Task<Void, Never>?

    init(read: @escaping @Sendable (WorkspaceFileLocation, Request) async -> Result<Answer, Error> = { await WorkspaceHistoryModel.read($0, $1) },
         readPatches: @escaping @Sendable (WorkspaceFileLocation, HistoryMerged.Question) async -> HistoryPatches? = { await WorkspaceHistoryModel.readPatches($0, $1) }) {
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
        merging?.cancel()
        merging = nil
        merged = [:]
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
                self.graph = graph
                let search = HistoryMerged(graph)
                merged = search.marks(patches)
                rebuild()
                findMerged(search, at: location)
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

    private func rebuild() {
        rows = graph?.rows(folds: folds, merged: merged) ?? []
        if let selection, !rows.contains(where: { $0.id == selection }) { self.selection = nil }
    }

    // MARK: Merged branches

    /// Asks for the patches the marks need, a few at a time. Without an answer there is no mark, and no other try until the
    /// repository changes.
    private func findMerged(_ search: HistoryMerged, at location: WorkspaceFileLocation) {
        merging?.cancel()
        merging = Task { [weak self, readPatches] in
            while let question = self.flatMap({ search.question($0.patches) }) {
                guard let answer = await readPatches(location, question), !Task.isCancelled, let self else { return }
                self.patches.merge(answer)
                if search.question(self.patches) == question { break }
            }
            guard !Task.isCancelled, let self else { return }
            let marks = search.marks(self.patches)
            guard marks != self.merged else { return }
            self.merged = marks
            self.rebuild()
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

    nonisolated static func readPatches(_ location: WorkspaceFileLocation, _ question: HistoryMerged.Question) async -> HistoryPatches? {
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
