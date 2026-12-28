import Foundation

/// The read behind the graph of Explorer > History (#602): one script on the Space's host, so one round trip over SSH.
/// It only reads, with commands that don't take the index's lock.
extension WorkspaceFiles {
    /// Commits of each branch that one read brings.
    static let historyWorkLimit = 100
    /// Commits of the branches, all together, among which Git looks for those.
    private static let historyWalkLimit = 20_000

    /// The repository's graph, or nil when nothing changed since the read that gave `signature`.
    /// - Parameters:
    ///   - crewBase: the base of the crew's worktrees, which goes before the others, as in Review.
    ///   - limit: how many commits of the base to read.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func history(since signature: String? = nil, crewBase: String? = nil, limit: Int = HistoryGraph.page,
                        at location: WorkspaceFileLocation) throws -> HistoryReading? {
        let values = "crew=\(quote(crewBase ?? ""))\nknown=\(quote(signature ?? ""))\nlimit=\(limit)\nwork=\(historyWorkLimit)\nwalk=\(historyWalkLimit)\n"
        let section = GitSection([], limit: 32_000_000, script: historyPlaces + values + historyScript, usesGit: true)
        let data = try gitBatch(location, [section])[0].get()
        return try HistoryParser.parse(data, mainLimit: limit)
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
        kind=branch
        base=
        tip=
        for name in "$crew" "$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD)" \
            "$(git config --get init.defaultBranch)" main master; do
            case "$name" in ''|-*) continue ;; esac
            if tip=$(git rev-parse --verify --quiet "$name^{commit}"); then base=$name; break; fi
        done
        # Everything the graph shows is in this checksum, or a change of it would not be seen.
        state=$({
            printf '%s\n' "$checkout" "$base $tip" "$fetched" "$trees"
            git for-each-ref --format='%(refname) %(objectname) %(symref) %(upstream)' refs/heads refs/remotes refs/replace
        } | git hash-object --stdin) || exit 1
        if [ "$state" = "$known" ]; then printf 'same\0'; exit 0; fi
        printf 'state\0%s\0%s\0%s\0' "$state" "$checkout" "$fetched"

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
        # Each branch gets commits of its own: with one limit for all, a long one would leave the others without any.
        own=
        if [ -n "$tips" ]; then
            chains=$(git rev-list --first-parent --parents -n "$walk" $tips --not "$tip" --) || exit 1
            chosen=$(printf '%s\n' "$tips" '' "$chains" | awk -v each="$work" -v walk="$walk" '
                !read && $0 == "" { read = 1; next }
                !read { tips[++count] = $1; isTip[$1] = 1; next }
                $0 != "" { parent[$1] = $2; found++ }
                END {
                    for (i = 1; i <= count; i++) {
                        id = tips[i]
                        for (left = each; left > 0 && (id in parent); left--) {
                            if (!(id in taken)) { taken[id] = 1; print "own " id }
                            id = parent[id]
                            # That tip has its own turn.
                            if (id in isTip) id = ""
                        }
                        if (id != "") print ((id in parent) || found >= walk ? "cut " : "edge ") id
                    }
                }') || exit 1
            own=$(printf '%s\n' "$chosen" | sed -n 's/^own //p')
            printf 'cuts\0%s\0' "$(printf '%s\n' "$chosen" | sed -n 's/^cut //p')"
            [ -z "$own" ] || printf '%s\n' "$own" | log --no-walk --stdin --format="work%x00$fields" || exit 1
            { printf '%s\n' "$tips"; printf '%s\n' "$chosen" | sed -n 's/^edge //p'; } |
                log --no-walk --stdin --format='tip%x00%H%x00%ct%x00' || exit 1
        fi
        if [ -n "$tip" ] && [ -n "$(git for-each-ref --count=1 refs/remotes)" ]; then
            printf 'unpushed\0'
            git rev-list --first-parent -n "$limit" "$tip" --not --remotes -- || exit 1
            if [ -n "$own" ]; then
                unpushed=$(git rev-list --first-parent -n "$walk" $tips --not --remotes --) || exit 1
                printf '%s\n' "$own" '' "$unpushed" |
                    awk '!read && $0 == "" { read = 1; next } !read { own[$1] = 1; next } $1 in own'
            fi
            printf '\0'
        fi
        printf 'worktrees\0%s\0end\0' "$trees"
        """#

    // MARK: Merged branches

    /// The answers to `question`: one for each thing it asks, though it may be that it could not be read. Those that there was
    /// no time for are missing, and then it `isLate`. The patches stay on the host.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func historyPatches(_ question: HistoryMerged.Question, at location: WorkspaceFileLocation) throws -> HistoryPatches {
        let section = GitSection([], limit: 1_000_000, script: historyPatchScript(question), usesGit: true)
        let output = String(decoding: try gitBatch(location, [section])[0].get(), as: UTF8.self)

        var patches = HistoryPatches()
        func patch(_ word: String) -> HistoryPatches.Patch { word == "unread" ? .unread : .id(word) }
        var isWhole = false
        var lines = output.split(separator: "\n")
        // The one it was writing then may be cut.
        if let late = lines.lastIndex(of: "late"), late > 0 { lines.remove(at: late - 1) }
        for line in lines {
            let words = line.split(separator: " ").map(String.init)
            switch (words.first, words.count) {
            case ("commit", 3): patches.commits[words[1]] = patch(words[2])
            case ("start", 3): patches.starts[.init(from: words[1], tip: words[2])] = ""
            case ("start", 4): patches.starts[.init(from: words[1], tip: words[2])] = words[3]
            case ("span", 3): patches.spans[.init(start: words[1], tip: words[2])] = HistoryPatches.Patch.none
            case ("span", 4): patches.spans[.init(start: words[1], tip: words[2])] = patch(words[3])
            case ("pair", 5): patches.pairs[.init(span: .init(start: words[1], tip: words[2]), commit: words[3])] = .init(rawValue: words[4])
            case ("landing", 4): patches.landings[.init(commit: words[1], top: words[2])] = .init(rawValue: words[3])
            case ("late", 1): patches.isLate = true
            case ("end", 1): isWhole = true
            default: break
            }
        }
        guard isWhole else { throw HistoryParser.Problem.incomplete }
        // Git says nothing of a commit that changes nothing.
        if !patches.isLate {
            for commit in question.commits where patches.commits[commit.id] == nil { patches.commits[commit.id] = HistoryPatches.Patch.none }
        }
        return patches
    }

    /// `seconds` is less than the time `gitBatch` gives: over SSH that only ends the connection, and nothing here would stop.
    static func historyPatchScript(_ question: HistoryMerged.Question, seconds: Int = 8) -> String {
        func lines(_ name: String, _ lines: [String]) -> String { "\(name)=\(quote(lines.joined(separator: "\n")))\n" }
        return historyPlaces + "nl='\n'\nseconds=\(seconds)\n"
            + lines("commits", question.commits.map { "\($0.id) \($0.parent)" })
            + lines("branches", question.branches.map { "\($0.branch.from) \($0.branch.tip) \($0.known ?? "-")" })
            + lines("pairs", question.pairs.map { "\($0.span.start) \($0.span.tip) \($0.commit)" })
            + lines("landings", question.landings.map { "\($0.commit) \($0.top)" })
            + historyWork + historyWatch
    }

    /// Runs `work` in the background, since a shell runs its traps only when the command it waits for ends. Whatever ends the
    /// script, it stops the commands that still run and removes their folder.
    private static let historyWatch = #"""

        scratch= worker= late=
        cleanup() {
            trap '' HUP INT PIPE TERM USR1
            running=$({ ps -A -o pid= -o ppid= 2>/dev/null || ps -o pid= -o ppid= 2>/dev/null; } | awk -v root=$$ '
                { parent[$1] = $2 }
                END {
                    for (id in parent) {
                        next_id = parent[id]
                        for (n = 0; n < 64 && next_id != root && (next_id in parent); n++) next_id = parent[next_id]
                        if (next_id == root) print id
                    }
                }')
            kill -9 $running $worker 2>/dev/null
            for try in 1 2 3; do
                [ -n "$scratch" ] && [ -e "$scratch" ] || break
                rm -rf "$scratch" 2>/dev/null
            done
        }
        trap cleanup EXIT
        trap '' INT
        trap 'exit 1' HUP PIPE TERM
        trap 'late=1' USR1
        # What a script left that was killed itself. No script lasts an hour, and the name has the process it belongs to.
        find "${TMPDIR:-/tmp}/" -maxdepth 1 -type d -name 'wooloo-history.*' -user "$(id -u)" -mmin +60 2>/dev/null |
            while IFS= read -r old; do
                owner=${old##*/wooloo-history.}
                owner=${owner%%.*}
                case $owner in ''|*[!0-9]*) continue ;; esac
                kill -0 "$owner" 2>/dev/null || rm -rf "$old"
            done
        scratch=$(mktemp -d "${TMPDIR:-/tmp}/wooloo-history.$$.XXXXXX") || exit 1
        work &
        worker=$!
        { sleep "$seconds"; kill -USR1 $$; } >/dev/null 2>&1 &
        wait "$worker"
        code=$?
        if [ -n "$late" ]; then
            cleanup
            printf '\nlate\nend\n'
            exit 0
        fi
        [ "$code" = 0 ] || exit 1
        echo end
        """#

    /// `git merge-tree` writes what it merges, so its objects go to a folder of their own. It needs Git 2.40; an older one
    /// answers "unread". A merge must not run the drivers of the person's configuration either: they fail here, which is a
    /// conflict.
    private static let historyWork = #"""
        work() {
        cd "${places%"$nl"*}" || exit 1
        # A partial clone reads only what it has.
        export GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none
        objects=$(git rev-parse --git-path objects) && objects=$(cd "$objects" && pwd -P) || exit 1
        mkdir "$scratch/objects" || exit 1
        # Quoted, since a colon would end the path.
        escaped=$(printf '%s' "$objects" | sed 's/[\\"]/\\&/g')
        GIT_ALTERNATE_OBJECT_DIRECTORIES="\"$escaped\""
        export GIT_OBJECT_DIRECTORY="$scratch/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES

        count=${GIT_CONFIG_COUNT:-0}
        configure() {
            export "GIT_CONFIG_KEY_$count=$1" "GIT_CONFIG_VALUE_$count=$2"
            count=$((count + 1))
        }
        git config --name-only --get-regexp '^merge\..*\.driver$' > "$scratch/drivers"
        while IFS= read -r key; do configure "$key" false; done < "$scratch/drivers"
        configure merge.default text
        configure merge.renormalize false
        configure merge.renameLimit 7000
        configure merge.directoryRenames conflict
        export GIT_CONFIG_COUNT="$count"

        # Without context: a line changed beside the branch's must not hide its squash, and the proof comes later.
        plain() { git diff-tree --root -p -U0 --no-renames --no-ext-diff --no-textconv --no-color --no-relative --src-prefix=a/ --dst-prefix=b/ "$@"; }
        # The ids of the patches that the lines of the input name, or a failure: a patch read in part has an id too.
        ids() {
            rm -f "$scratch/failed"
            { plain --stdin || : > "$scratch/failed"; } | git patch-id --stable > "$scratch/ids"
            [ ! -e "$scratch/failed" ] && cat "$scratch/ids"
        }
        # Whether to follow renames, the common ancestor and both sides.
        merge() { git -c merge.renames="$1" merge-tree --write-tree --no-messages --merge-base="$2" "$3" "$4" 2>/dev/null; }

        # Whether merging the branch onto the parent of the commit gives the commit's files.
        is_squash() (
            parent=$(git rev-parse --verify --quiet "$3^1") || return 2
            tree=$(git rev-parse --verify --quiet "$3^{tree}") || return 2
            merged=$(merge true "$1" "$parent" "$2")
            case $? in 0) [ "$merged" = "$tree" ] ;; 1) return 1 ;; *) return 2 ;; esac
        )

        # Whether the commit's change is still in the newest commit of the base: making it once more changes nothing. A
        # conflict is a no, since lines that changed since don't tell what became of the change. Of a file that was moved, a
        # merge can take the wrong thing either way: following renames, another file like it, which has the change; without,
        # that it is gone, as the commit wanted. So both have to agree.
        is_there() (
            [ "$1" != "$2" ] || return 0
            parent=$(git rev-parse --verify --quiet "$1^1") || return 2
            tree=$(git rev-parse --verify --quiet "$2^{tree}") || return 2
            for renames in false true; do
                merged=$(merge "$renames" "$parent" "$2" "$1")
                case $? in 0) [ "$merged" = "$tree" ] || return 1 ;; 1) return 1 ;; *) return 2 ;; esac
            done
        )
        verdict() { case $1 in 0) echo yes ;; 1) echo no ;; *) echo unread ;; esac; }

        if [ -n "$commits" ]; then
            if found=$(printf '%s\n' "$commits" | sed 's/ $//' | ids); then
                printf '%s\n' "$found" | sed -n 's/^\([^ ]*\) \([^ ]*\)$/commit \2 \1/p'
            else
                printf '%s\n' "$commits" | while read -r commit parent; do
                    if id=$(printf '%s\n' "$commit${parent:+ $parent}" | ids); then
                        [ -z "$id" ] || echo "commit $commit ${id%% *}"
                    else
                        echo "commit $commit unread"
                    fi
                done
            fi
        fi
        [ -z "$branches" ] || printf '%s\n' "$branches" | while read -r from tip known; do
            start=$(git merge-base "$from" "$tip")
            echo "start $from $tip $start"
            [ -n "$start" ] && [ "$start" != "$known" ] || continue
            id=$(echo "$tip $start" | ids) || id=unread
            echo "span $start $tip ${id%% *}"
        done
        [ -z "$pairs" ] || printf '%s\n' "$pairs" | while read -r start tip commit; do
            is_squash "$start" "$tip" "$commit"
            echo "pair $start $tip $commit $(verdict $?)"
        done
        [ -z "$landings" ] || printf '%s\n' "$landings" | while read -r commit top; do
            is_there "$commit" "$top"
            echo "landing $commit $top $(verdict $?)"
        done
        return 0
        }
        """#
}
