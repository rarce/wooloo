import Foundation

/// Which branches are in the base by a squash (#602). Foundation only; `WorkspaceFiles.historyPatches` asks Git.
///
/// The ids of `git patch-id` only find candidates. A mark needs two proofs:
/// 1. Merging the branch where the commit landed gives that commit's files, to the byte.
/// 2. The commit's change is still in the newest base.
///
/// What can't be read or is not clear gives no mark, and there is no "not merged".
struct HistoryPatches: Equatable, Sendable {
    enum Patch: Equatable, Sendable {
        case id(String)
        /// It changes nothing.
        case none
        /// Git could not read it, as in a partial clone.
        case unread
    }

    enum Verdict: String, Sendable { case yes, no, unread }

    /// Where the search for a branch's start begins: the newest commit of the base, or the commit it is stacked on.
    struct Branch: Hashable, Sendable {
        let from: String
        let tip: String
    }

    /// A branch's commits, from the common ancestor. Its patch never changes, whatever lands on the base.
    struct Span: Hashable, Sendable {
        let start: String
        let tip: String
    }

    struct Pair: Hashable, Sendable {
        let span: Span
        let commit: String
    }

    struct Landing: Hashable, Sendable {
        let commit: String
        /// The newest commit of the base.
        let top: String
    }

    var commits: [String: Patch] = [:]
    /// The common ancestor; empty without one.
    var starts: [Branch: String] = [:]
    var spans: [Span: Patch] = [:]
    /// Whether the commit is the squash of the branch.
    var pairs: [Pair: Verdict] = [:]
    /// Whether the change of the commit is still there.
    var landings: [Landing: Verdict] = [:]

    mutating func merge(_ other: HistoryPatches) {
        commits.merge(other.commits) { $1 }
        starts.merge(other.starts) { $1 }
        spans.merge(other.spans) { $1 }
        pairs.merge(other.pairs) { $1 }
        landings.merge(other.landings) { $1 }
    }

    /// What another host may be able to read.
    mutating func forgetUnread() {
        commits = commits.filter { $0.value != .unread }
        spans = spans.filter { $0.value != .unread }
        pairs = pairs.filter { $0.value != .unread }
        landings = landings.filter { $0.value != .unread }
    }
}

struct HistoryMerged {
    /// What to ask Git for next.
    struct Question: Equatable, Sendable {
        /// Commits with their first parent, which is empty for the first commit of all.
        var commits: [Commit] = []
        var branches: [Branch] = []
        var pairs: [HistoryPatches.Pair] = []
        var landings: [HistoryPatches.Landing] = []

        var isEmpty: Bool { commits.isEmpty && branches.isEmpty && pairs.isEmpty && landings.isEmpty }
    }

    struct Commit: Equatable, Sendable {
        let id: String
        let parent: String
    }

    struct Branch: Equatable, Sendable {
        let branch: HistoryPatches.Branch
        /// The start whose patch is known: when it is still that one, there is no need to read it again.
        let known: String?
    }

    /// Commits of the base that are looked at, and how many of them one question asks for.
    static let maximumCommits = 200
    static let chunk = 50
    /// Pairs in one question: each takes several commands.
    static let pairs = 10

    private struct Candidate {
        let group: Data
        let branch: HistoryPatches.Branch
        /// The commits of the base that the branch lacks: an equal patch below them was there when the branch started.
        let landed: ArraySlice<HistoryCommit>
    }

    private enum Finding {
        case open(Question)
        case nothing
        case merged(HistoryMerge)
    }

    private let candidates: [Candidate]
    private let top: String

    init(_ graph: HistoryGraph) {
        let main = graph.reading.main
        let top = main.first?.id ?? ""
        self.top = top
        let owners = Dictionary(graph.groups.flatMap { group in group.commits.map { ($0.id, group) } }, uniquingKeysWith: { first, _ in first })
        /// Where the branch, or the one it is stacked on, leaves the base.
        func fork(_ group: HistoryGroup) -> Int? {
            var next: HistoryGroup? = group
            for _ in 0...graph.groups.count {
                guard let group = next else { return nil }
                switch group.attach {
                case .main(let index): return index
                case .commit(let id):
                    if let behind = group.behind { return behind }
                    next = owners[id]
                case .none: return nil
                }
            }
            return nil
        }
        candidates = graph.groups.compactMap { group in
            guard !group.commits.isEmpty, !main.isEmpty, let fork = fork(group), fork > 0 else { return nil }
            let from: String
            if case .commit(let id) = group.attach { from = id } else { from = top }
            return Candidate(group: group.id, branch: .init(from: from, tip: group.head),
                             landed: main.prefix(min(fork, Self.maximumCommits)))
        }
    }

    /// The next thing to ask, nil when `patches` has it all.
    func question(_ patches: HistoryPatches) -> Question? {
        var question = Question()
        for candidate in candidates {
            guard case .open(let more) = find(candidate, patches) else { continue }
            question.branches += more.branches
            for commit in more.commits where !question.commits.contains(commit) { question.commits.append(commit) }
            for pair in more.pairs where question.pairs.count < Self.pairs { question.pairs.append(pair) }
            for landing in more.landings where question.landings.count < Self.pairs && !question.landings.contains(landing) {
                question.landings.append(landing)
            }
        }
        // Every candidate looks at the same newest commits, so this drops only what another one needs further down.
        question.commits = Array(question.commits.prefix(Self.chunk))
        return question.isEmpty ? nil : question
    }

    /// Whether an answer about `branch` or `landing` is of use for this graph.
    func asks(_ branch: HistoryPatches.Branch) -> Bool { candidates.contains { $0.branch == branch } }
    func asks(_ landing: HistoryPatches.Landing) -> Bool { landing.top == top }

    /// The merged branches, by group. One whose question is open keeps what `meanwhile` says of it.
    func marks(_ patches: HistoryPatches, meanwhile: [Data: HistoryMerge] = [:]) -> [Data: HistoryMerge] {
        var result: [Data: HistoryMerge] = [:]
        for candidate in candidates {
            switch find(candidate, patches) {
            case .open: result[candidate.group] = meanwhile[candidate.group]
            case .nothing: break
            case .merged(let merge): result[candidate.group] = merge
            }
        }
        return result
    }

    private func find(_ candidate: Candidate, _ patches: HistoryPatches) -> Finding {
        var question = Question()
        for commit in candidate.landed where patches.commits[commit.id] == nil {
            question.commits.append(Commit(id: commit.id, parent: commit.parents.first ?? ""))
            if question.commits.count == Self.chunk { break }
        }
        guard let start = patches.starts[candidate.branch] else {
            let known = patches.spans.keys.first { $0.tip == candidate.branch.tip }?.start
            question.branches = [Branch(branch: candidate.branch, known: known)]
            return .open(question)
        }
        let span = HistoryPatches.Span(start: start, tip: candidate.branch.tip)
        guard !start.isEmpty else { return .nothing }
        guard let patch = patches.spans[span] else {
            question.branches = [Branch(branch: candidate.branch, known: nil)]
            return .open(question)
        }
        guard case .id = patch else { return .nothing }
        // The newest commit with the branch's patch that is not another change that looks the same.
        for commit in candidate.landed {
            guard let own = patches.commits[commit.id] else { return .open(question) }
            guard own == patch else { continue }
            let pair = HistoryPatches.Pair(span: span, commit: commit.id)
            let landing = HistoryPatches.Landing(commit: commit.id, top: top)
            switch (patches.pairs[pair], patches.landings[landing]) {
            case (.no, _): continue
            case (.unread, _), (.yes, .no), (.yes, .unread): return .nothing
            case (.yes, .yes): return .merged(HistoryMerge(commit: commit.id, number: commit.pullRequest))
            case (.yes, nil): return .open(Question(landings: [landing]))
            // Both at once spares a round trip.
            case (nil, let known): return .open(Question(pairs: [pair], landings: known == nil ? [landing] : []))
            }
        }
        return .nothing
    }
}
