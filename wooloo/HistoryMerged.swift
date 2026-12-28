import Foundation

/// Which branches are in the base by a squash (#602): the patch of the whole branch equals the patch of one commit of the
/// base. Foundation only; `WorkspaceFiles.historyPatches` asks Git for the patches.
///
/// The ids of `git patch-id` find the pair, and a comparison of the two patches confirms it, because the ids leave out
/// white space. There is no "not merged": a branch that is not found just has no mark.
struct HistoryPatches: Equatable, Sendable {
    /// The id of each commit's patch, by its hash; empty for a commit without changes or whose patch could not be read.
    var forward: [String: String] = [:]
    /// The same for the patch that undoes the commit.
    var reverse: [String: String] = [:]
    /// The id of each branch's whole patch.
    var branches: [Branch: String] = [:]
    /// Whether the patch of a branch is that of a commit, to the byte but for line numbers.
    var exact: [Pair: Bool] = [:]

    struct Branch: Hashable, Sendable {
        /// The branch is compared from its common ancestor with this commit.
        let from: String
        let tip: String
    }

    struct Pair: Hashable, Sendable {
        let branch: Branch
        let commit: String
    }

    mutating func merge(_ other: HistoryPatches) {
        forward.merge(other.forward) { $1 }
        reverse.merge(other.reverse) { $1 }
        branches.merge(other.branches) { $1 }
        exact.merge(other.exact) { $1 }
    }
}

struct HistoryMerged {
    /// What to ask Git for next. Commits go with their first parent, which is empty for the first commit of all.
    struct Question: Equatable, Sendable {
        var forward: [Commit] = []
        var reverse: [Commit] = []
        var branches: [HistoryPatches.Branch] = []
        var exact: [HistoryPatches.Pair] = []

        var isEmpty: Bool { forward.isEmpty && reverse.isEmpty && branches.isEmpty && exact.isEmpty }
    }

    struct Commit: Equatable, Sendable {
        let id: String
        let parent: String
    }

    /// Commits of the base that are looked at, and how many of them one question asks for.
    static let maximumCommits = 200
    static let chunk = 50

    private struct Candidate {
        let group: Data
        let branch: HistoryPatches.Branch
        /// The commits of the base that the branch lacks: an equal patch below them was there when the branch started.
        let landed: ArraySlice<HistoryCommit>
    }

    private let candidates: [Candidate]
    private let parents: [String: String]

    init(_ graph: HistoryGraph) {
        let main = graph.reading.main
        parents = Dictionary(main.map { ($0.id, $0.parents.first ?? "") }, uniquingKeysWith: { first, _ in first })
        let owners = Dictionary(graph.groups.flatMap { group in group.commits.map { ($0.id, group) } }, uniquingKeysWith: { first, _ in first })
        /// Where the branch, or the one it is stacked on, leaves the base.
        func fork(_ group: HistoryGroup) -> Int? {
            var next: HistoryGroup? = group
            for _ in 0...graph.groups.count {
                guard let group = next else { return nil }
                if let behind = group.behind { return behind }
                guard case .commit(let id) = group.attach else { return nil }
                next = owners[id]
            }
            return nil
        }
        candidates = graph.groups.compactMap { group in
            guard !group.commits.isEmpty, let newest = main.first?.id, let fork = fork(group), fork > 0 else { return nil }
            let from: String
            switch group.attach {
            case .main: from = newest
            case .commit(let id): from = id
            case .none: return nil
            }
            return Candidate(group: group.id, branch: .init(from: from, tip: group.head),
                             landed: main.prefix(min(fork, Self.maximumCommits)))
        }
    }

    /// The next thing to ask, nil when `patches` has it all. Commits come before the pairs that they decide.
    func question(_ patches: HistoryPatches) -> Question? {
        var question = Question()
        question.branches = candidates.map(\.branch).filter { patches.branches[$0] == nil }
        let landed = candidates.map(\.landed).max { $0.count < $1.count } ?? []
        question.forward = landed.lazy.filter { patches.forward[$0.id] == nil }.prefix(Self.chunk).map(commit)
        if !question.isEmpty { return question }

        var seen: Set<String> = []
        for candidate in candidates {
            guard let found = match(candidate, patches) else { continue }
            let pair = HistoryPatches.Pair(branch: candidate.branch, commit: found.commit.id)
            if patches.exact[pair] == nil { question.exact.append(pair) }
            for newer in candidate.landed.prefix(found.index) where patches.reverse[newer.id] == nil && seen.insert(newer.id).inserted {
                question.reverse.append(commit(newer))
            }
        }
        return question.isEmpty ? nil : question
    }

    /// The merged branches, by group. A question that is still open leaves its branch out.
    func marks(_ patches: HistoryPatches) -> [Data: HistoryMerge] {
        var result: [Data: HistoryMerge] = [:]
        for candidate in candidates {
            guard let found = match(candidate, patches), let id = patches.branches[candidate.branch],
                  patches.exact[.init(branch: candidate.branch, commit: found.commit.id)] == true,
                  // A later commit that undoes it took the work out again.
                  candidate.landed.prefix(found.index).allSatisfy({ patches.reverse[$0.id].map { $0 != id } ?? false }) else { continue }
            result[candidate.group] = HistoryMerge(commit: found.commit.id, number: found.commit.pullRequest)
        }
        return result
    }

    private func commit(_ commit: HistoryCommit) -> Commit { Commit(id: commit.id, parent: parents[commit.id] ?? "") }

    /// The newest commit with the branch's patch.
    private func match(_ candidate: Candidate, _ patches: HistoryPatches) -> (index: Int, commit: HistoryCommit)? {
        guard let id = patches.branches[candidate.branch], !id.isEmpty,
              let index = candidate.landed.firstIndex(where: { patches.forward[$0.id] == id }) else { return nil }
        return (index, candidate.landed[index])
    }
}
