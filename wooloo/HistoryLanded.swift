import Foundation

/// Which branches landed on the base by a squash (#602). Foundation only; `WorkspaceFiles.historyPatches` asks Git.
///
/// The ids of `git patch-id` only find candidates. The proof is that merging the branch where the commit landed gives that
/// commit's files, to the byte. It says that the branch went into the base with that commit, and stays true when the commit is
/// reverted later. What can't be read gives no mark, and there is no "not landed".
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

    var commits: [String: Patch] = [:]
    /// The common ancestor; empty without one.
    var starts: [Branch: String] = [:]
    var spans: [Span: Patch] = [:]
    /// Whether the commit is the squash of the branch.
    var pairs: [Pair: Verdict] = [:]
    /// Whether there was no time for all of the question.
    var isLate = false
    /// Tips that took too long by themselves. They are not asked for again.
    private(set) var tooSlow: Set<String> = []
    /// How many things of each kind the next question may have: fewer after one that took too long.
    private(set) var size = HistoryLanded.chunk
    /// The answers in time since then. After some, the next question may be larger again.
    private var inTime = 0

    /// Takes the answer to `question`, nil when there was none.
    mutating func take(_ answer: HistoryPatches?, to question: HistoryLanded.Question) {
        if let answer { merge(answer) }
        guard answer?.isLate ?? true else {
            inTime += 1
            if inTime == 8 {
                size = min(HistoryLanded.chunk, size * 8)
                inTime = 0
            }
            return
        }
        inTime = 0
        guard question.count == 1 else {
            size = max(1, size / 8)
            return
        }
        for commit in question.commits { commits[commit.id] = .unread }
        for branch in question.branches { tooSlow.insert(branch.branch.tip) }
        for pair in question.pairs { pairs[pair] = .unread }
        size = HistoryLanded.chunk
    }

    mutating func merge(_ other: HistoryPatches) {
        commits.merge(other.commits) { $1 }
        starts.merge(other.starts) { $1 }
        spans.merge(other.spans) { $1 }
        pairs.merge(other.pairs) { $1 }
    }

    /// What another host may be able to read.
    mutating func forgetUnread() {
        tooSlow = []
        size = HistoryLanded.chunk
        commits = commits.filter { $0.value != .unread }
        spans = spans.filter { $0.value != .unread }
        pairs = pairs.filter { $0.value != .unread }
    }
}

struct HistoryLanded {
    /// What to ask Git for next.
    struct Question: Equatable, Sendable {
        /// Commits with their first parent, which is empty for the first commit of all.
        var commits: [Commit] = []
        var branches: [Branch] = []
        var pairs: [HistoryPatches.Pair] = []

        var count: Int { commits.count + branches.count + pairs.count }

        /// At most `size` of each kind, and of all of them when that is one.
        func limited(to size: Int) -> Question {
            var result = Question(commits: Array(commits.prefix(size)), branches: Array(branches.prefix(size)),
                                  pairs: Array(pairs.prefix(size)))
            guard size == 1 else { return result }
            if !result.commits.isEmpty { result.branches = [] }
            if result.count > 1 { result.pairs = [] }
            return result
        }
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
        /// The commits of the base that may be its squash: those the branch lacks, and not older than its tip. What was
        /// committed to the branch later did not land with them.
        let newer: [HistoryCommit]
    }

    private enum Finding {
        case open(Question)
        case nothing
        case landed(HistoryLanding)
    }

    private let known: [Data: HistoryLanding]
    private let candidates: [Candidate]

    /// `known` are the groups whose commit was found before. That doesn't change, so nothing is asked about them.
    init(_ graph: HistoryGraph, known: [Data: HistoryLanding] = [:]) {
        self.known = known
        let main = graph.reading.main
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
            guard known[group.id] == nil, let tip = group.commits.first, let top = main.first?.id,
                  let fork = fork(group), fork > 0 else { return nil }
            let from: String
            if case .commit(let id) = group.attach { from = id } else { from = top }
            return Candidate(group: group.id, branch: .init(from: from, tip: group.head),
                             newer: main.prefix(min(fork, Self.maximumCommits)).filter { $0.date >= tip.date })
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
        }
        // Every candidate looks at the same newest commits, so this drops only what another one needs further down.
        question = question.limited(to: patches.size)
        return question.count == 0 ? nil : question
    }

    /// Whether an answer about `branch` is of use for this graph.
    func asks(_ branch: HistoryPatches.Branch) -> Bool { candidates.contains { $0.branch == branch } }

    /// The branches that landed, by group.
    func landings(_ patches: HistoryPatches) -> [Data: HistoryLanding] {
        var result = known
        for candidate in candidates {
            if case .landed(let landing) = find(candidate, patches) { result[candidate.group] = landing }
        }
        return result
    }

    private func find(_ candidate: Candidate, _ patches: HistoryPatches) -> Finding {
        var question = Question()
        for commit in candidate.newer where patches.commits[commit.id] == nil {
            question.commits.append(Commit(id: commit.id, parent: commit.parents.first ?? ""))
            if question.commits.count == Self.chunk { break }
        }
        guard !patches.tooSlow.contains(candidate.branch.tip) else { return .nothing }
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
        for commit in candidate.newer {
            guard let own = patches.commits[commit.id] else { return .open(question) }
            guard own == patch else { continue }
            let pair = HistoryPatches.Pair(span: span, commit: commit.id)
            switch patches.pairs[pair] {
            case .no: continue
            case .unread: return .nothing
            case .yes: return .landed(HistoryLanding(commit))
            case nil: return .open(Question(pairs: [pair]))
            }
        }
        return .nothing
    }
}
