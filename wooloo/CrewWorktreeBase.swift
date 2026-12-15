import Foundation

/// Which `REMOTE/BRANCH` a crew's worktrees start from, as `herdr-crew init` suggests and checks it
/// (`git.rs`' `default_base`, `validate_base`, `knows_base` and `has_remote`). Everything is offline: no
/// fetch runs, and nothing in Git changes.
enum CrewWorktreeBase {
    /// Runs `git -C <project> <arguments>` and returns its output without the final newline.
    typealias Git = @Sendable (_ arguments: [String]) throws -> String

    /// What setup says when worktrees are wanted and the project has no remote.
    static let noRemote = "worktrees require a configured Git remote; configure one first, or use solo, research, or review --shared-checkout"

    static func unfetched(_ base: String) -> String {
        "\(base) is not among the fetched remote branches. Check its name; starting the crew fetches it and stops if the remote lacks it."
    }

    /// `REMOTE/BRANCH`, split at the first `/` like the worktree planner does.
    static func split(_ base: String) -> (remote: String, branch: String)? {
        guard let slash = base.firstIndex(of: "/"), slash != base.startIndex, base.index(after: slash) != base.endIndex else { return nil }
        return (String(base[..<slash]), String(base[base.index(after: slash)...]))
    }

    static func hasRemote(_ git: Git) throws -> Bool {
        !(try git(["remote"])).isEmpty
    }

    /// A locally known remote branch to start from, preferring a default branch over the current branch's
    /// upstream: a feature branch would become the base of every future worktree. The upstream wins only
    /// when it is its remote's recorded default branch, or is named `main` or `master` on a remote without
    /// one. Next come the upstream remote's recorded default, origin's, `origin/main` and `origin/master`,
    /// any remote's recorded default or `main`/`master`, and only then the upstream itself or any branch.
    static func defaultBase(_ git: Git) -> String? {
        guard let refs = try? git(["for-each-ref", "--format=%(refname)%09%(symref)", "refs/remotes"]) else { return nil }
        var branches: [String] = []
        // (remote, its default branch) for each remote with a recorded `<remote>/HEAD`.
        var heads: [(remote: String, branch: String)] = []
        for line in refs.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(fields[0])
            let target = fields.count > 1 ? String(fields[1]) : ""
            let prefix = "refs/remotes/"
            guard name.hasPrefix(prefix) else { continue }
            let rest = String(name.dropFirst(prefix.count))
            if rest.hasSuffix("/HEAD") {
                if target.hasPrefix(prefix) { heads.append((String(rest.dropLast("/HEAD".count)), String(target.dropFirst(prefix.count)))) }
            } else {
                branches.append(rest)
            }
        }
        let upstream = try? git(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"])
        func recorded(_ base: String) -> String? {
            heads.first { head in
                base.hasPrefix(head.remote) && base.dropFirst(head.remote.count).hasPrefix("/")
            }?.branch
        }
        func namedDefault(_ base: String) -> Bool {
            guard let slash = base.firstIndex(of: "/") else { return false }
            let branch = base[base.index(after: slash)...]
            return branch == "main" || branch == "master"
        }
        // A recorded default, such as `develop`, beats a stale or release `master`.
        let upstreamDefault = upstream.flatMap(recorded)
        let upstreamWins = upstream.flatMap { upstream -> String? in
            if let upstreamDefault { return upstreamDefault == upstream ? upstream : nil }
            return namedDefault(upstream) ? upstream : nil
        }
        var candidates: [String] = []
        candidates += [upstreamWins, upstreamDefault, heads.first { $0.remote == "origin" }?.branch].compactMap { $0 }
        candidates += ["origin/main", "origin/master"]
        candidates += heads.map(\.branch)
        candidates += branches.filter(namedDefault)
        if let upstream { candidates.append(upstream) }
        return candidates.first { branches.contains($0) } ?? branches.first
    }

    /// Why `base` is not a configured remote and a branch name Git accepts, as `validate_base` words it;
    /// nil when it is.
    static func problem(with base: String, _ git: Git) -> String? {
        guard let (remote, branch) = split(base) else { return "use a configured remote and branch, such as origin/main" }
        if remote.hasPrefix("-") || branch.hasPrefix("-") { return "remote and branch names cannot start with -" }
        let remotes: String
        do { remotes = try git(["remote"]) } catch { return error.localizedDescription }
        guard remotes.split(separator: "\n", omittingEmptySubsequences: false).contains(where: { $0 == remote }) else {
            return "remote \(CrewIgnoreRules.debug(remote)) is not configured in this repository"
        }
        guard (try? git(["check-ref-format", "refs/heads/\(branch)"])) != nil else {
            return "\(CrewIgnoreRules.debug(branch)) is not a valid Git branch name"
        }
        return nil
    }

    /// Whether `base` is already known locally, without fetching.
    static func isKnown(_ base: String, _ git: Git) -> Bool {
        guard let (remote, branch) = split(base) else { return false }
        return (try? git(["rev-parse", "--verify", "--quiet", "refs/remotes/\(remote)/\(branch)^{commit}"])) != nil
    }
}
