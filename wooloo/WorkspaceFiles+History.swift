import Foundation

/// The read behind the graph of Explorer > History (#602): one script on the Space's host, so one round trip over SSH.
/// It only reads: `log`, `rev-list`, `for-each-ref`, `worktree list` and `rev-parse`, none of which takes the index's lock.
extension WorkspaceFiles {
    /// Commits of the branches, all together, that one read brings.
    static let historyWorkLimit = 200

    /// The repository's graph, or nil when nothing changed since the read that gave `signature`.
    /// - Parameters:
    ///   - crewBase: the base of the crew's worktrees, which goes before the others, as in Review.
    ///   - limit: how many commits of the base to read.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func history(since signature: String? = nil, crewBase: String? = nil, limit: Int = HistoryGraph.page,
                        at location: WorkspaceFileLocation) throws -> HistoryReading? {
        let values = "crew=\(quote(crewBase ?? ""))\nknown=\(quote(signature ?? ""))\nlimit=\(limit)\nwork=\(historyWorkLimit)\n"
        let section = GitSection([], limit: 32_000_000, script: historyPlaces + values + historyScript, usesGit: true)
        let data = try gitBatch(location, [section])[0].get()
        return try HistoryParser.parse(data, mainLimit: limit, workLimit: historyWorkLimit)
    }

    /// First, and with an `||`: the script runs after `cd … &&`, and must not go on in another folder when that fails.
    private static let historyPlaces = #"""
        places=$(git rev-parse --show-toplevel --git-common-dir) || exit 1
        export GIT_OPTIONAL_LOCKS=0 LC_ALL=C

        """#

    /// Runs with the shell and tools of macOS, Linux and BusyBox. Records are those of `HistoryParser`. What it passes to a
    /// command as a revision is a hash, or a base that doesn't start with a dash.
    private static let historyScript = #"""
        nl='
        '
        checkout=${places%"$nl"*}
        common=${places##*"$nl"}
        fetched=$(ls -t "$common/FETCH_HEAD" "$common"/worktrees/*/FETCH_HEAD 2>/dev/null | head -n 1)
        [ -z "$fetched" ] || fetched=$(date -r "$fetched" +%s 2>/dev/null)
        trees=$(git worktree list --porcelain -z | tr '\n\000' '\001\n')
        state=$({
            printf '%s\n' "$checkout" "$crew" "$fetched" "$trees"
            git for-each-ref --format='%(refname) %(objectname) %(symref) %(upstream)' refs/heads refs/remotes
        } | git hash-object --stdin) || exit 1
        if [ "$state" = "$known" ]; then printf 'same\0'; exit 0; fi
        printf 'state\0%s\0%s\0%s\0' "$state" "$checkout" "$fetched"

        kind=branch
        base=
        tip=
        for name in "$crew" "$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD)" \
            "$(git config --get init.defaultBranch)" main master; do
            case "$name" in ''|-*) continue ;; esac
            if tip=$(git rev-parse --verify --quiet "$name^{commit}"); then base=$name; break; fi
        done
        if [ -z "$base" ]; then
            kind=head
            base=$(git symbolic-ref --quiet --short HEAD) || base=HEAD
            tip=$(git rev-parse --verify --quiet 'HEAD^{commit}')
        fi
        branches=
        if [ "$kind" = branch ]; then
            branches=$(git for-each-ref --no-merged="$tip" --sort=-committerdate \
                --format='%(refname) %(objectname) %(upstream)' refs/heads) || exit 1
        fi
        count=0
        [ -z "$branches" ] || count=$(printf '%s\n' "$branches" | wc -l)
        branches=$(printf '%s\n' "$branches" | head -n 60)
        printf 'base\0%s\0%s\0%s\0%s\0' "$base" "$(git rev-parse --symbolic-full-name "$base" 2>/dev/null)" "$kind" "$count"
        printf 'refs\0%s\0' "$branches"

        log() { git -c i18n.logOutputEncoding=UTF-8 log --no-show-signature --no-color "$@"; }
        fields='%H%x00%h%x00%P%x00%s%x00%an%x00%ct%x00'
        [ -z "$tip" ] || log --first-parent -n "$limit" --format="main%x00$fields" "$tip" -- || exit 1
        tips=
        if [ "$kind" = branch ]; then
            tips=$({
                printf '%s\n' "$trees" | sed -n 's/^HEAD \([0-9a-f]*\)$/\1/p' | sed '/^0*$/d' | head -n 200
                printf '%s\n' "$branches" | cut -d ' ' -f 2
            } | sort -u)
        fi
        if [ -n "$tips" ]; then
            log --first-parent --boundary -n "$work" --format="work%x00%m%x00$fields" $tips --not "$tip" -- || exit 1
            log --no-walk --format='tip%x00%H%x00%ct%x00' $tips -- || exit 1
        fi
        if [ -n "$tip" ] && [ -n "$(git for-each-ref --count=1 refs/remotes)" ]; then
            printf 'unpushed\0'
            git rev-list --first-parent -n $((limit + work)) $tips "$tip" --not --remotes -- || exit 1
            printf '\0'
        fi
        printf 'worktrees\0%s\0end\0' "$trees"
        """#

    // MARK: Merged branches

    /// The answers to `question`. A commit or branch without an answer, such as one that changes nothing, gets an empty id,
    /// so it is not asked for again. The patches stay on the host.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func historyPatches(_ question: HistoryMerged.Question, at location: WorkspaceFileLocation) throws -> HistoryPatches {
        func lines(_ name: String, _ lines: [String]) -> String { "\(name)=\(quote(lines.joined(separator: "\n")))\n" }
        let values = lines("forward", question.forward.map { "\($0.id) \($0.parent)" })
            + lines("reverse", question.reverse.map { "\($0.id) \($0.parent)" })
            + lines("branches", question.branches.map { "\($0.from) \($0.tip)" })
            + lines("pairs", question.exact.map { "\($0.branch.from) \($0.branch.tip) \($0.commit)" })
        let section = GitSection([], limit: 1_000_000, script: historyPlaces + values + historyPatchScript, usesGit: true)
        let output = String(decoding: try gitBatch(location, [section])[0].get(), as: UTF8.self)

        var patches = HistoryPatches()
        for commit in question.forward { patches.forward[commit.id] = "" }
        for commit in question.reverse { patches.reverse[commit.id] = "" }
        for branch in question.branches { patches.branches[branch] = "" }
        for pair in question.exact { patches.exact[pair] = false }
        for line in output.split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            switch words.first {
            case "forward" where words.count == 3: patches.forward[words[2]] = words[1]
            case "reverse" where words.count == 3: patches.reverse[words[2]] = words[1]
            case "branch" where words.count == 4: patches.branches[.init(from: words[1], tip: words[2])] = words[3]
            case "exact" where words.count == 4:
                patches.exact[.init(branch: .init(from: words[1], tip: words[2]), commit: words[3])] = true
            default: break
            }
        }
        return patches
    }

    /// `diff-tree --stdin` compares the first commit of each line with the second, or the first commit of all with nothing.
    /// The exact comparison leaves out what a change elsewhere in the file moves: the blobs' names and the line numbers.
    private static let historyPatchScript = #"""
        export GIT_NO_LAZY_FETCH=1
        # -R swaps the prefixes of the paths too, which are part of the id.
        patches() { git diff-tree --stdin --root -p -U3 --no-renames --no-ext-diff --no-textconv --no-color --src-prefix=a/ --dst-prefix=b/ "$@"; }
        ids() { patches "$@" | git patch-id --stable; }
        text() { printf '%s\n' "$1" | patches --binary --full-index | sed -e 1d -e '/^index /d' -e 's/^@@ .*/@@/' | git hash-object --stdin; }

        [ -z "$forward" ] || printf '%s\n' "$forward" | sed 's/ $//' | ids | sed 's/^/forward /'
        [ -z "$reverse" ] || printf '%s\n' "$reverse" | sed 's/ $//' | ids -R --src-prefix=b/ --dst-prefix=a/ | sed 's/^/reverse /'
        [ -z "$branches" ] || printf '%s\n' "$branches" | while read -r from tip; do
            start=$(git merge-base "$from" "$tip") || continue
            id=$(printf '%s\n' "$tip $start" | ids)
            [ -z "$id" ] || printf 'branch %s %s %s\n' "$from" "$tip" "${id%% *}"
        done
        [ -z "$pairs" ] || printf '%s\n' "$pairs" | while read -r from tip commit; do
            start=$(git merge-base "$from" "$tip") || continue
            parent=$(git rev-parse --verify --quiet "$commit^1")
            if [ "$(text "$tip $start")" = "$(text "$commit${parent:+ $parent}")" ]; then
                printf 'exact %s %s %s\n' "$from" "$tip" "$commit"
            fi
        done
        exit 0
        """#
}
