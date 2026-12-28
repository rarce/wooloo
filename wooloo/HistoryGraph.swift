import Foundation

/// The graph of Explorer > History (#602, `docs/proposals/git-graph.md`): the base branch as one line, and each branch with
/// work of its own hanging from the point where it left it. Foundation only: `HistoryReading` is what Git said, `HistoryGraph`
/// which commit belongs to which branch and where each branch leaves, `rows` the list that is drawn.

/// A commit with its parents, which the graph is made of.
struct HistoryCommit: Identifiable, Equatable, Sendable {
    let id: String
    let shortHash: String
    let parents: [String]
    let subject: String
    let author: String
    let date: Date

    var commit: WorkspaceCommit {
        WorkspaceCommit(id: id, shortHash: shortHash, subject: subject, author: author, date: date)
    }

    /// The number of the pull request, when the title ends in "(#588)", as GitHub writes it on a squash.
    var pullRequest: Int? {
        guard subject.hasSuffix(")"), let start = subject.range(of: "(#", options: .backwards) else { return nil }
        let digits = subject[start.upperBound...].dropLast()
        guard (1...9).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(digits)
    }
}

/// A checkout, as `git worktree list` names it. Bare and deleted ones are left out by the parser.
struct HistoryWorktree: Equatable, Sendable {
    let path: String
    let head: String
    /// The bytes of the branch's name; nil when HEAD is detached. Git tells names apart by their bytes.
    let branch: Data?
}

/// A local branch that is not in the base.
struct HistoryBranch: Equatable, Sendable {
    let name: Data
    let head: String
    /// Whether it follows a remote branch other than the base.
    let hasUpstream: Bool
}

/// The branch everything else is compared with: Review's (`ReviewBranchBase`), or HEAD where there is none.
struct HistoryBase: Equatable, Sendable {
    let name: String
    /// The local branch that is the base or has its name, such as `main` for `origin/main`.
    let branch: Data?
    /// Whether it is only HEAD, as in a repository without a remote or a `main`: then there is nothing to compare with.
    let isHead: Bool
}

/// What one read of the repository found.
struct HistoryReading: Equatable, Sendable {
    /// Names the state of the refs and worktrees this was read from; an equal one means that nothing changed.
    var signature = ""
    var base: HistoryBase?
    /// The first parents of the base, newest first, up to `mainLimit`.
    var main: [HistoryCommit] = []
    var mainLimit = 0
    /// The commits of the branches that the base lacks, up to a limit for each branch.
    var work: [HistoryCommit] = []
    /// The commits where that limit ended the read of a branch, themselves not read.
    var cuts: Set<String> = []
    /// The dates of commits the graph does not show but a branch starts from, and of the branches' tips.
    var dates: [String: Date] = [:]
    var worktrees: [HistoryWorktree] = []
    /// The newest branches that are not in the base; `branchCount` is how many there are.
    var branches: [HistoryBranch] = []
    var branchCount = 0
    /// The commits no remote has. Empty without remotes, where "not pushed" says nothing.
    var unpushed: Set<String> = []
    /// The top level of the Space's own checkout.
    var checkout = ""
    /// The main checkout, from which Herdr opens the others. Nil for a bare repository.
    var repository: String?
    /// When the repository was last fetched, if Git left a trace of it.
    var fetched: Date?
}

/// A branch with the commits it has that the base lacks.
struct HistoryGroup: Identifiable, Equatable, Sendable {
    /// Where a group's line ends.
    enum Attach: Equatable, Sendable {
        /// A commit of the base, by its index.
        case main(Int)
        /// A commit of another group: a branch stacked on another.
        case commit(String)
        /// Older than what was read, or without a common history.
        case none
    }

    /// The branch's bytes, or the worktree's path when HEAD is detached, with a letter before to tell them apart.
    let id: Data
    let name: String
    let worktree: HistoryWorktree?
    let isCurrent: Bool
    let head: String
    /// Newest first, each the first parent of the one before.
    let commits: [HistoryCommit]
    var attach: Attach
    /// Its older commits were not read.
    let isCut: Bool
    /// Commits of the base above the newest one this branch has. A merge counts as one. Nil when the branch left from inside
    /// a merge or by its date only, where that number would be a guess.
    var behind: Int?
    /// The branch it is stacked on.
    var stackedOn: String?
    let unpushed: Int
    /// Whether it follows no remote branch of its own and none has its commits. False when that is not known.
    let isUnpublished: Bool
    let date: Date

    var isDetached: Bool { worktree != nil && worktree?.branch == nil }
}

/// The commit of the base whose patch is the whole branch's.
struct HistoryLanding: Equatable, Sendable {
    let commit: String
    /// "#588", or the short hash of a commit without a pull request.
    let name: String

    init(_ commit: HistoryCommit) {
        self.commit = commit.id
        name = commit.pullRequest.map { "#\($0)" } ?? commit.shortHash
    }
}

/// What the person opened and folded.
struct HistoryFolds: Equatable, Sendable {
    /// Groups folded or opened by hand; the others are open unless they landed.
    var groups: [Data: Bool] = [:]
    /// Runs of the base's commits that are open, by the commit below them.
    var runs: Set<String> = []

    func isFolded(_ group: HistoryGroup, landed: [Data: HistoryLanding]) -> Bool {
        !group.commits.isEmpty && (groups[group.id] ?? (landed[group.id] != nil))
    }
}

/// The lines a row draws. Lane 0 is the base's.
struct HistoryLanes: Equatable, Sendable {
    /// Lanes that go through the whole height of the row.
    var through: [Int] = []
    /// The lane of the row's own dot; nil for a row without one.
    var lane: Int?
    var comesFromAbove = false
    var goesDown = false
    /// The lane the row's line curves into at its bottom, where it ends.
    var joins: Int?
    /// The lane that at the top of the row is the line of the Space's own branch.
    var current: Int?

    var width: Int { max(through.max() ?? 0, lane ?? 0, joins ?? 0) + 1 }
}

enum HistoryRowID: Hashable, Sendable {
    case base, more, older, branches
    case group(Data)
    case commit(String)
    case run(String)
    case cut(Data)
}

struct HistoryRow: Identifiable, Equatable, Sendable {
    enum Content: Equatable, Sendable {
        /// The name of the base, above its newest commit.
        case base
        case group(HistoryGroup, isFolded: Bool)
        /// A commit, of a group or of the base (nil).
        case commit(HistoryCommit, group: HistoryGroup?)
        /// Commits of the base between two forks, behind one row.
        case run(count: Int, isOpen: Bool)
        /// The older commits of a group, which were not read.
        case cut(HistoryGroup)
        /// The base goes on: a click reads more.
        case more
        /// The title of the groups that leave the base below what was read. Nil without a common history.
        case older(than: Int?)
        /// Branches beyond `HistoryGraph.maximumGroups`.
        case branches(Int)
    }

    let id: HistoryRowID
    let content: Content
    var lanes = HistoryLanes()
}

struct HistoryGraph: Equatable, Sendable {
    static let maximumGroups = 30
    /// Commits of the base read at first, and with each further page.
    static let page = 200
    /// A run shorter than this takes no less room folded.
    static let shortestRun = 3

    let reading: HistoryReading
    /// In the order they own commits: the Space's worktree, the others, then the branches by date.
    private(set) var groups: [HistoryGroup] = []
    /// Branches and worktrees without a group here.
    private(set) var hiddenBranches = 0

    var current: HistoryGroup? { groups.first(where: \.isCurrent) }
    /// Whether the base goes on below what was read.
    var hasMore: Bool { reading.main.count >= reading.mainLimit && reading.main.last?.parents.isEmpty == false }

    /// The newest commits of the base that no remote has, when the base is a local branch.
    var unpushedInBase: Int { reading.main.filter { reading.unpushed.contains($0.id) }.count }

    init(_ reading: HistoryReading) {
        self.reading = reading
        guard reading.base?.isHead == false else { return }
        let places = Places(reading)
        let work = Dictionary(reading.work.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let (candidates, hidden) = Self.candidates(reading, work: work)
        hiddenBranches = hidden

        // A commit belongs to the branch that ends at it, else to the first branch that reaches it. A detached HEAD takes
        // only what no branch has.
        let tips = Set(candidates.filter { $0.branch != nil }.map(\.head))
        var owners: [String: String] = [:]
        var found: [Data: HistoryGroup] = [:]
        for candidate in candidates.filter({ $0.branch != nil }) + candidates.filter({ $0.branch == nil }) {
            var commits: [HistoryCommit] = []
            var next: String? = candidate.head
            while let id = next, owners[id] == nil, id == candidate.head || !tips.contains(id), let commit = work[id] {
                commits.append(commit)
                owners[id] = candidate.name
                next = commit.parents.first
            }
            let end = places.end(of: candidate, commits: commits, at: next, work: work)
            let unpushed = commits.filter { reading.unpushed.contains($0.id) }.count
            found[candidate.id] = HistoryGroup(
                id: candidate.id, name: candidate.name, worktree: candidate.worktree, isCurrent: candidate.isCurrent,
                head: candidate.head, commits: commits, attach: end.attach, isCut: end.isCut, behind: end.behind,
                unpushed: unpushed,
                isUnpublished: unpushed > 0 && unpushed == commits.count && candidate.upstream == false,
                date: commits.first?.date ?? reading.dates[candidate.head] ?? .distantPast)
        }
        groups = candidates.compactMap { found[$0.id] }
        for index in groups.indices {
            if case .commit(let id) = groups[index].attach { groups[index].stackedOn = owners[id] }
        }
    }

    // MARK: Which branches

    private struct Candidate {
        let id: Data
        let name: String
        let branch: Data?
        let head: String
        var worktree: HistoryWorktree?
        var isCurrent = false
        /// Whether the branch follows a remote one; nil when it was not read.
        var upstream: Bool?
    }

    static func branchID(_ name: Data) -> Data { Data("b".utf8) + name }
    static func worktreeID(_ path: String) -> Data { Data(("w" + path).utf8) }

    private static func candidates(_ reading: HistoryReading, work: [String: HistoryCommit]) -> (shown: [Candidate], hidden: Int) {
        let upstreams = Dictionary(reading.branches.map { ($0.name, $0.hasUpstream) }, uniquingKeysWith: { first, _ in first })
        var result: [Candidate] = []
        for tree in reading.worktrees {
            // The base's own branch without work of its own is the line itself.
            if let branch = tree.branch, branch == reading.base?.branch, work[tree.head] == nil,
               upstreams[branch] == nil { continue }
            let isCurrent = tree.path == reading.checkout
            let folder = (tree.path as NSString).lastPathComponent
            let candidate = Candidate(
                id: tree.branch.map(branchID) ?? worktreeID(tree.path),
                name: tree.branch.map { String(decoding: $0, as: UTF8.self) } ?? "\(folder) (detached)",
                branch: tree.branch, head: tree.head, worktree: tree, isCurrent: isCurrent,
                upstream: tree.branch.flatMap { upstreams[$0] })
            if isCurrent { result.insert(candidate, at: 0) } else { result.append(candidate) }
        }
        let checkedOut = Set(reading.worktrees.compactMap(\.branch))
        for branch in reading.branches where !checkedOut.contains(branch.name) {
            result.append(Candidate(id: branchID(branch.name), name: String(decoding: branch.name, as: UTF8.self),
                                    branch: branch.name, head: branch.head, upstream: branch.hasUpstream))
        }
        // Git can hold one branch in two worktrees when it is forced to; its first one has the group.
        var seen: Set<Data> = []
        result = result.filter { seen.insert($0.id).inserted }
        // Worktrees where nothing was done yet give way to the branches with work.
        func hasWork(_ candidate: Candidate) -> Bool {
            work[candidate.head] != nil || reading.cuts.contains(candidate.head) || candidate.upstream != nil
        }
        let ranked = result.filter { $0.isCurrent || hasWork($0) } + result.filter { !$0.isCurrent && !hasWork($0) }
        let shown = Set(ranked.prefix(maximumGroups).map(\.id))
        // Git named the newest branches with work, and counted them all.
        let named = Set(reading.branches.map(\.name))
        let unnamed = result.filter { $0.branch.map { !named.contains($0) } ?? false && work[$0.head] != nil }.count
        let hidden = result.count - shown.count + max(0, reading.branchCount - reading.branches.count - unnamed)
        return (result.filter { shown.contains($0.id) }, hidden)
    }

    // MARK: Where a branch leaves

    private struct Places {
        let reading: HistoryReading
        /// The place of each commit of the base's line, and of each commit that a merge brought into it.
        private var line: [String: Int] = [:]
        private var merged: [String: Int] = [:]

        init(_ reading: HistoryReading) {
            self.reading = reading
            for (index, commit) in reading.main.enumerated() {
                line[commit.id] = index
                for parent in commit.parents.dropFirst() where merged[parent] == nil { merged[parent] = index }
            }
        }

        /// Where the line of `commits` ends, when the first commit after them is `next`.
        func end(of candidate: Candidate, commits: [HistoryCommit], at next: String?,
                 work: [String: HistoryCommit]) -> (attach: HistoryGroup.Attach, isCut: Bool, behind: Int?) {
            // After a merge of the base the branch has what the base had then, so its newest one counts.
            let fork = (commits.flatMap(\.parents) + [next].compactMap { $0 }).compactMap { line[$0] }.min()
            // What the branch merged beside the base may have brought newer commits of the base, so there is no number.
            let isCounted = commits.allSatisfy { $0.parents.dropFirst().allSatisfy { line[$0] != nil } }
            // Another branch has this commit: a stack.
            if let next, work[next] != nil { return (.commit(next), false, isCounted ? fork : nil) }
            let entry = next.flatMap { merged[$0] }
            let isCut = next.map { reading.cuts.contains($0) && line[$0] == nil && entry == nil } ?? false
            var place = [fork, entry].compactMap { $0 }.min()
            // Only a place in the first page is sure to be there whatever was read: a further page must not move the branch.
            if place ?? .max >= HistoryGraph.page, !isCut, let dated = next.flatMap({ reading.dates[$0] }).flatMap(self.place) {
                place = min(place ?? dated, dated)
            }
            guard let place else { return (.none, isCut, nil) }
            return (.main(place), isCut, isCounted && place == fork ? fork : nil)
        }

        /// Above the first commit of the base that is not newer: for a branch that left from inside a merge.
        private func place(_ date: Date) -> Int? {
            if let index = reading.main.firstIndex(where: { $0.date <= date }) { return index }
            let isWhole = reading.main.count < reading.mainLimit || reading.main.last?.parents.isEmpty == true
            return isWhole && !reading.main.isEmpty ? reading.main.count - 1 : nil
        }
    }

    // MARK: Rows

    /// The list from top to bottom. For each commit first the groups that leave from it, then the commit.
    func rows(folds: HistoryFolds = HistoryFolds(), landed: [Data: HistoryLanding] = [:]) -> [HistoryRow] {
        var list = Rows(graph: self, folds: folds, landed: landed)
        list.build()
        return list.rows
    }

    private struct Rows {
        let graph: HistoryGraph
        let folds: HistoryFolds
        let landed: [Data: HistoryLanding]
        var rows: [HistoryRow] = []
        private var pass: LanePass
        private var children: [String: [HistoryGroup]] = [:]
        private var forks: [Int: [HistoryGroup]] = [:]
        private var loose: [HistoryGroup] = []
        /// The commits of a folded group, by the one that stands for all of them.
        private var folded: [String: String] = [:]

        init(graph: HistoryGraph, folds: HistoryFolds, landed: [Data: HistoryLanding]) {
            self.graph = graph
            self.folds = folds
            self.landed = landed
            pass = LanePass(base: graph.reading.main.first?.id)
            // The Space's own first, then the most recent.
            let sorted = graph.groups.enumerated().sorted { left, right in
                if left.element.isCurrent != right.element.isCurrent { return left.element.isCurrent }
                if left.element.date != right.element.date { return left.element.date > right.element.date }
                return left.offset < right.offset
            }.map(\.element)
            for group in sorted {
                switch group.attach {
                case .main(let index): forks[index, default: []].append(group)
                case .commit(let id): children[id, default: []].append(group)
                case .none: loose.append(group)
                }
                if let tip = group.commits.first, folds.isFolded(group, landed: landed) {
                    for commit in group.commits { folded[commit.id] = tip.id }
                }
            }
        }

        mutating func build() {
            let main = graph.reading.main
            // What a further page brings folds nothing above it, so the rows on screen stay where they are.
            let shown = Set(forks.keys.filter { $0 < HistoryGraph.page } + [0]).sorted()
            var index = 0
            while index < main.count {
                for group in forks[index] ?? [] { append(group) }
                if index == 0 { rows.append(HistoryRow(id: .base, content: .base, lanes: pass.passing())) }
                appendMain(index)
                index += 1
                guard let next = shown.first(where: { $0 >= index }), next - index >= HistoryGraph.shortestRun else { continue }
                let id = main[next].id
                let isOpen = folds.runs.contains(id)
                rows.append(HistoryRow(id: .run(id), content: .run(count: next - index, isOpen: isOpen),
                                       lanes: isOpen ? pass.passing() : pass.node(main[index].id, next: id)))
                if isOpen {
                    while index < next { appendMain(index); index += 1 }
                } else {
                    index = next
                }
            }
            if graph.hasMore {
                rows.append(HistoryRow(id: .more, content: .more, lanes: pass.node(main.last?.parents.first ?? "", next: nil)))
            }
            if !loose.isEmpty {
                rows.append(HistoryRow(id: .older, content: .older(than: graph.hasMore || loose.contains(where: \.isCut) ? main.count : nil)))
                for group in loose { append(group) }
            }
            if graph.hiddenBranches > 0 {
                rows.append(HistoryRow(id: .branches, content: .branches(graph.hiddenBranches)))
            }
        }

        private mutating func appendMain(_ index: Int) {
            let commit = graph.reading.main[index]
            rows.append(HistoryRow(id: .commit(commit.id), content: .commit(commit, group: nil),
                                   lanes: pass.node(commit.id, next: commit.parents.first)))
        }

        /// The commit the group's line goes to after its last one.
        private func target(_ group: HistoryGroup) -> String? {
            switch group.attach {
            case .main(let index): graph.reading.main[index].id
            case .commit(let id): folded[id] ?? id
            case .none: nil
            }
        }

        private mutating func append(_ group: HistoryGroup) {
            let target = target(group)
            let isFolded = folds.isFolded(group, landed: landed)
            func row(_ lanes: HistoryLanes) -> HistoryRow {
                HistoryRow(id: .group(group.id), content: .group(group, isFolded: isFolded), lanes: lanes)
            }
            guard let tip = group.commits.first, !isFolded else {
                // The header stands for the group's commits: its line shows where the branch leaves.
                for commit in group.commits { for child in children[commit.id] ?? [] { append(child) } }
                rows.append(row(pass.node(group.commits.first?.id ?? "", next: target, isCurrent: group.isCurrent)))
                return
            }
            for child in children[tip.id] ?? [] { append(child) }
            rows.append(row(pass.passing()))
            for (index, commit) in group.commits.enumerated() {
                if index > 0 { for child in children[commit.id] ?? [] { append(child) } }
                let isLast = index == group.commits.count - 1
                let next = isLast ? (group.isCut ? "cut " + commit.id : target) : group.commits[index + 1].id
                rows.append(HistoryRow(id: .commit(commit.id), content: .commit(commit, group: group),
                                       lanes: pass.node(commit.id, next: next, isCurrent: group.isCurrent)))
                if isLast, group.isCut {
                    rows.append(HistoryRow(id: .cut(group.id), content: .cut(group),
                                           lanes: pass.node("cut " + commit.id, next: target, isCurrent: group.isCurrent)))
                }
            }
        }
    }
}

/// Gives each row its lane, from top to bottom: `wants` is the commit that each lane waits for.
struct LanePass {
    private var wants: [String?]
    /// Whether something above already leads to the base's line, which starts at its newest commit.
    private var baseStarted = false
    private var current: Int?

    init(base: String?) { wants = [base] }

    /// A row without a dot, which the lines only go through.
    func passing() -> HistoryLanes {
        HistoryLanes(through: wants.indices.filter { wants[$0] != nil && ($0 > 0 || baseStarted) }, current: current)
    }

    /// The row of the commit `id`, whose line goes on to `next`. `isCurrent` says that it is of the Space's own branch.
    mutating func node(_ id: String, next: String?, isCurrent: Bool = false) -> HistoryLanes {
        var lanes = passing()
        let lane: Int
        if let waiting = wants.firstIndex(of: id) {
            lane = waiting
            lanes.comesFromAbove = lanes.through.contains(waiting)
            lanes.through.removeAll { $0 == waiting }
        } else if let free = wants.indices.first(where: { $0 > 0 && wants[$0] == nil }) {
            lane = free
        } else {
            lane = wants.count
            wants.append(nil)
        }
        lanes.lane = lane
        wants[lane] = nil
        if current == lane { current = nil }
        if lane == 0 { baseStarted = true }
        guard let next else { return lanes }
        if let other = wants.firstIndex(of: next) {
            lanes.joins = other
            if other == 0 { baseStarted = true }
        } else {
            wants[lane] = next
            lanes.goesDown = true
            if isCurrent { current = lane }
        }
        return lanes
    }
}
