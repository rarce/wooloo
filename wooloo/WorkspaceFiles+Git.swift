import Foundation
import os

// Implementation of the shared WorkspaceFiles facade.
extension WorkspaceFiles {
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func listing(at location: WorkspaceFileLocation) throws -> WorkspaceFileListing {
        // Over SSH the listing comes from the refresh batch, which the Git bar and repository
        // panel share. It never reuses a finished one: it joins a running batch or starts one.
        if location.machine != nil { return try remoteRefresh(at: location, reusingFinished: false).listing.get() }
        // The work tree check is skipped when the repository panel or Git bar just found the root.
        let knownRoot = gitRoots.recent(for: location.identity)
        let generation = gitRoots.generation(for: location.identity)
        var results = try gitBatch(location, (knownRoot == nil ? [GitSection.root] : []) + listingGitSections)[...]
        let hasGit: Bool
        if knownRoot == nil, let rootResult = results.popFirst() {
            hasGit = rememberRoot(rootResult, at: location, generation: generation) != nil
        } else {
            hasGit = true
        }
        var listing = try makeListing(hasGit ? results : nil) { try folderWalk(at: location, readingSkipped: false) }
        listing.symbolicLinks = localSymbolicLinks(listing.files + listing.ignored.directories, root: location.root)
        return listing
    }

    private static let changeStatus = GitSection(
        ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "."], limit: 4_000_000)
    private static let worktreePrefix = GitSection(["rev-parse", "--show-prefix"], limit: 8_000)

    /// The Git commands of a listing; SSH adds link metadata within the same batch.
    private static let listingGitSections = [
        GitSection(["ls-files", "--cached", "--others", "--exclude-standard", "-t", "-z", "--", "."], limit: maximumListingBytes),
        GitSection(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z", "--", "."],
                   limit: maximumListingBytes),
        changeStatus, worktreePrefix,
    ]
    private static let listingSections = listingGitSections
        + [GitSection([], limit: maximumListingBytes, script: symbolicLinkListingScript)]

    /// A listing from the outputs of `listingSections`, or, outside a work tree (nil), from
    /// the walk `withoutGit` makes.
    private static func makeListing(_ results: ArraySlice<Result<Data, Error>>?,
                                    withoutGit: () throws -> WorkspaceFolderWalk) throws -> WorkspaceFileListing {
        guard let results else { return nonGitListing(try withoutGit()) }
        let outputs = Array(results)
        let (tracked, untrackedEntries) = trackedFirst(nulStrings(try outputs[0].get()))
        // Git does not descend into an untracked folder holding another repository, such as a
        // worktree, and lists it as "folder/": a folder, not a file.
        let nested = untrackedEntries.filter { $0.hasSuffix("/") }
        let untracked = nested.isEmpty ? untrackedEntries : untrackedEntries.filter { !$0.hasSuffix("/") }
        let ignored = WorkspaceIgnoredEntries(gitEntries: nulStrings(try outputs[1].get()))
        let ignoredFiles = ignored.files.sorted()
        let files = (tracked + untracked + ignoredFiles).prefix(maximumFiles).sorted()
        let visible = Set(files).union(ignored.directories)
        let changes = parseStatus(try outputs[2].get(), gitPrefix: try outputs[3].get())
        return WorkspaceFileListing(files: files, changes: changes, hasGit: true,
                                    totalFiles: tracked.count + untracked.count + ignoredFiles.count, ignored: ignored,
                                    nestedRepositories: Set(nested.map { String($0.dropLast()) }.filter { !$0.isEmpty }),
                                    symbolicLinks: outputs.count > 4 ? parseSymbolicLinks(try outputs[4].get()).filter { visible.contains($0.key) } : [:])
    }

    /// The files Go to File searches: tracked and untracked ones, and with `includeIgnored` those
    /// Git ignores, cut to `maximumFiles`; with the status of changed files for their colors.
    /// Lighter than `listing`, which also lists ignored folders for the explorer tree.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func quickOpenFiles(at location: WorkspaceFileLocation, includeIgnored: Bool = false) throws -> QuickOpenListing {
        guard (try? git(location, ["rev-parse", "--is-inside-work-tree"], limit: 100)) != nil else {
            return try quickOpenFilesWithoutGit(at: location, includeIgnored: includeIgnored)
        }
        let data = try git(location, ["ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", "."],
                           limit: maximumListingBytes)
        // A conflicted file is listed once per stage. A folder holding another repository is
        // listed as "folder/", which is not a file to open.
        var files = Array(Set(nulStrings(data))).filter { !$0.hasSuffix("/") }.sorted()
        var ignored: Set<String> = []
        if includeIgnored {
            let ignoredData = try git(location, ["ls-files", "--others", "--ignored", "--exclude-standard", "-z", "--", "."],
                                      limit: maximumListingBytes)
            let ignoredFiles = nulStrings(ignoredData).filter { !$0.hasSuffix("/") }.sorted()
            ignored = Set(ignoredFiles)
            files += ignoredFiles
        }
        let status = try gitBatch(location, [changeStatus, worktreePrefix])
        let entries = parseStatus(try status[0].get(), gitPrefix: try status[1].get())
        let changes = Dictionary(entries.map { ($0.path, $0.kind) }, uniquingKeysWith: { first, _ in first })
        return QuickOpenListing(files: Array(files.prefix(maximumFiles)), truncated: files.count > maximumFiles,
                                changes: changes, ignored: ignored)
    }

    /// Splits `git ls-files -t` entries so that a listing cut to `maximumFiles` keeps every tracked file
    /// before untracked ones, such as a build cache missing from `.gitignore`.
    static func trackedFirst(_ entries: [String]) -> (tracked: [String], untracked: [String]) {
        var tracked = Set<String>()
        var untracked = Set<String>()
        for entry in entries where entry.count > 2 {
            let path = String(entry.dropFirst(2))
            if entry.hasPrefix("? ") { untracked.insert(path) } else { tracked.insert(path) }
        }
        return (tracked.sorted(), untracked.subtracting(tracked).sorted())
    }

    /// Net changes against HEAD, plus text files that Git lists as untracked. Read only when
    /// Changes is visible so Files and background status refreshes stay lightweight.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func changeLineCounts(at location: WorkspaceFileLocation,
                                 changes: [WorkspaceFileChange]) throws -> [String: WorkspaceLineCounts] {
        let limit = 4_000_000
        let options = ["diff", "--no-ext-diff", "--no-textconv", "--relative", "--ignore-submodules=all", "-M", "--numstat", "-z"]
        let trackedData: Data
        do {
            trackedData = try git(location, options + ["HEAD", "--"], limit: limit)
        } catch {
            if (try? git(location, ["rev-parse", "--verify", "HEAD"], limit: 1_000)) != nil { throw error }
            let emptyTree = String(decoding: try git(location, ["hash-object", "-t", "tree", "/dev/null"], limit: 1_000),
                                   as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            trackedData = try git(location, options + [emptyTree, "--"], limit: limit)
        }
        var counts = parseNumstat(trackedData)
        // Status can see the rename in the index even if edits in the working tree
        // make the diff against HEAD report a separate addition and deletion.
        for change in changes where change.indexStatus == "R" || change.worktreeStatus == "R" {
            guard let source = change.originalPath, let removed = counts[source],
                  removed.additions == 0, removed.deletions > 0,
                  let added = counts[change.path], added.deletions == 0 else { continue }
            counts.removeValue(forKey: source)
            counts[change.path] = WorkspaceLineCounts(additions: added.additions, deletions: removed.deletions)
        }

        // Each no-index diff compares one file with /dev/null. Batch the paths for SSH and
        // keep each command short enough for the shell and the local process argument limit.
        let gitCommand = location.isLocal ? localGit.map(quote) ?? "git" : "git"
        var batches: [GitSection] = []
        var paths: [String] = []
        var size = 0
        func appendBatch() {
            guard !paths.isEmpty else { return }
            let script = "set -- " + paths.joined(separator: " ") + "\n" + #"""
            for path do
                if [ -L "$path" ] || [ -f "$path" ]; then
                    \#(gitCommand) diff --no-index --no-ext-diff --no-textconv --numstat -z -- /dev/null "$path" 2>/dev/null
                fi
            done
            exit 0
            """#
            batches.append(GitSection([], limit: limit, script: script))
            paths.removeAll(keepingCapacity: true)
            size = 0
        }
        for change in changes where change.kind == .untracked {
            let path = change.path
            guard !path.hasSuffix("/"), (try? validateRelativePath(path)) != nil else { continue }
            let argument = quote("./" + path)
            let bytes = argument.utf8.count + 1
            if size + bytes > 16_000 { appendBatch() }
            paths.append(argument)
            size += bytes
        }
        appendBatch()
        if !batches.isEmpty, let results = try? gitBatch(location, batches) {
            for result in results {
                guard case .success(let data) = result else { continue }
                for (path, count) in parseNumstat(data) where path.hasPrefix("./") {
                    counts[String(path.dropFirst(2))] = count
                }
            }
        }
        return counts
    }

    /// A changed file's patches. `.all` compares HEAD with the working tree; `.staged` and
    /// `.unstaged` are added when the file has both kinds of changes.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func diff(_ path: String, at location: WorkspaceFileLocation) throws -> [WorkspaceDiffScope: String] {
        let target = try literalPathspec(path)
        let options = ["--no-ext-diff", "--no-textconv", "--"]
        func patch(_ args: [String]) throws -> String {
            String(data: try git(location, ["diff"] + args + options + [target], limit: maximumDiffBytes), encoding: .utf8) ?? ""
        }
        let staged = try patch(["--cached"])
        let unstaged = try patch([])
        if !staged.isEmpty && !unstaged.isEmpty {
            let hasHead = (try? git(location, ["rev-parse", "--verify", "--quiet", "HEAD"], limit: 1_000)) != nil
            let base = hasHead ? "HEAD" : String(decoding: try git(location, ["hash-object", "-t", "tree", "/dev/null"], limit: 1_000),
                                                 as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return [.all: try patch([base]), .staged: staged, .unstaged: unstaged]
        }
        if !staged.isEmpty || !unstaged.isEmpty { return [.all: staged + unstaged] }
        if (try? git(location, ["ls-files", "--error-unmatch", "--", target], limit: 1_000)) == nil,
           let file = try? read(path, at: location) {
            return [.all: untrackedPatch(file.text, path: path)]
        }
        return [.all: "No text diff available. Open the file to view its contents."]
    }

    /// Compare captured text on this Mac, including text read over SSH. Exit 1 means a
    /// difference, not a command failure. Inputs stay in a private temporary directory.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func comparisonPatch(disk: String, buffer: String, path: String,
                                temporaryRoot: URL = FileManager.default.temporaryDirectory) throws -> String {
        let root = temporaryRoot.appendingPathComponent("wooloo-compare-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let name = (path as NSString).lastPathComponent
        try validateName(name)
        for (folder, text) in [("Disk", disk), ("Buffer", buffer)] {
            let directory = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data(text.utf8).write(to: directory.appendingPathComponent(name))
        }
        let script = #"/usr/bin/git --no-pager -C "$1" diff --no-index --no-color --no-ext-diff --no-textconv --text -- "$2" "$3"; status=$?; [ "$status" -eq 0 ] || [ "$status" -eq 1 ]"#
        let bytes = try run("/bin/sh", ["-c", script, "sh", root.path, "Disk/" + name, "Buffer/" + name],
                            limit: maximumDiffBytes, label: "compare disk")
        return String(decoding: bytes, as: UTF8.self)
    }

    /// A patch that adds every line of an untracked file, as `git diff --no-index /dev/null` would.
    static func untrackedPatch(_ text: String, path: String) -> String {
        let header = "--- /dev/null\n+++ b/\(path)\n"
        guard !text.isEmpty else { return header }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let endsWithNewline = text.hasSuffix("\n")
        if endsWithNewline { lines.removeLast() }
        return header + "@@ -0,0 +1,\(lines.count) @@\n" + lines.map { "+" + $0 }.joined(separator: "\n")
            + (endsWithNewline ? "\n" : "\n\\ No newline at end of file\n")
    }

    /// The whole file before and after a patch, for syntax highlighting and expanding unchanged lines.
    /// A side is nil when it doesn't exist, isn't UTF-8 text, or is too large.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func diffSides(_ path: String, originalPath: String?, commit: String?, scope: WorkspaceDiffScope,
                          at location: WorkspaceFileLocation) -> (old: String?, new: String?) {
        guard (try? validateRelativePath(path)) != nil,
              originalPath.map({ (try? validateRelativePath($0)) != nil }) ?? true else { return (nil, nil) }
        if let commit {
            guard (try? validateCommit(commit)) != nil else { return (nil, nil) }
            // Commit paths are relative to the repository root, like `diff-tree` output.
            return (blob("\(commit)^:\(originalPath ?? path)", at: location), blob("\(commit):\(path)", at: location))
        }
        let worktree = { (try? read(path, at: location))?.text }
        switch scope {
        case .all: return (blob("HEAD:./\(path)", at: location), worktree())
        case .staged: return (blob("HEAD:./\(path)", at: location), blob(":./\(path)", at: location))
        case .unstaged: return (blob(":./\(path)", at: location), worktree())
        }
    }

    private static func blob(_ revision: String, at location: WorkspaceFileLocation) -> String? {
        guard let data = try? git(location, ["cat-file", "blob", revision], limit: fileByteLimit(for: revision)),
              !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Recent repository listings. When the Files sidebar refreshes, the Git bar and the
    /// repository panel each ask for one; they share a single load instead of running the same
    /// four git commands twice.
    private static let repositoryLoads = SharedLoads<WorkspaceRepositoryListing>(maxAge: 2)

    /// Recent work tree roots (`git rev-parse --show-toplevel`). The listing and the repository
    /// load both need one; whichever runs first finds it, and the other skips the command.
    private static let gitRoots = SharedLoads<String>(maxAge: 2)

    /// What one refresh of an SSH location shows: the explorer's listing, the Git bar's
    /// branch status and the repository, which the Git bar and repository panel share.
    private struct RemoteRefresh {
        let listing: Result<WorkspaceFileListing, Error>
        let status: Result<WorkspaceBranchStatus, Error>
        let repository: Result<WorkspaceRepositoryListing, Error>
    }

    /// Recent SSH refreshes. A refresh starts the listing and the repository panel together and
    /// the Git bar once the listing arrives, so all three read one remote script: one round trip.
    private static let remoteRefreshes = SharedLoads<RemoteRefresh>(maxAge: 2)

    /// Forgets recently loaded results, so the next load reads the repository again. Git
    /// operations run here do this themselves; an explicit refresh does it for changes made
    /// elsewhere, such as in a terminal.
    static func forgetRecentResults() {
        repositoryLoads.forget()
        gitRoots.forget()
        remoteRefreshes.forget()
        NotificationCenter.default.post(name: repositoryDidChange, object: nil)
    }

    /// A refresh of one Space must not invalidate batches being shared by other windows.
    static func forgetRecentResults(at location: WorkspaceFileLocation) {
        repositoryLoads.forget(location.identity)
        gitRoots.forget(location.identity)
        remoteRefreshes.forget(location.identity)
        NotificationCenter.default.post(name: repositoryDidChange, object: location.identity)
    }

    /// Posted, on any thread, after a Git or file operation here or an explicit refresh; open
    /// editors reload their change bars' Git bases.
    static let repositoryDidChange = Notification.Name("WorkspaceFiles.repositoryDidChange")
    /// Posted on the main queue, at most once per batching window, when files of a local Space
    /// changed, including ones its listing skips; the object is the location's identity. Open
    /// documents compare themselves with the disk.
    static let filesDidChange = Notification.Name("WorkspaceFiles.filesDidChange")

    /// Posted on the main queue when a file tab turned out to be a folder, as a linked folder the
    /// SSH walk listed as a file; the object is the location's identity, "path" its path. The
    /// tab is closed and the explorer shows the folder.
    static let folderOpenedAsFile = Notification.Name("WorkspaceFiles.folderOpenedAsFile")

    /// A file's text at HEAD and in the index, for the editor's change bars. Nil when that version
    /// doesn't exist or isn't UTF-8 text.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func gitBases(_ path: String, at location: WorkspaceFileLocation) -> (head: String?, index: String?) {
        guard (try? validateRelativePath(path)) != nil else { return (nil, nil) }
        guard let index = blob(":./\(path)", at: location) else { return (nil, nil) }
        return (blob("HEAD:./\(path)", at: location), index)
    }

    /// Blame of the committed file, with its line content as the basis for unsaved edits.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func gitBlame(_ path: String, at location: WorkspaceFileLocation) -> EditorGitBlame? {
        guard (try? validateRelativePath(path)) != nil, !path.utf8.contains(0),
              let executable = location.isLocal ? localGit : "git" else { return nil }
        let gitCommand = quote(executable)
        let file = quote("./" + path)
        // Porcelain omits the original final LF state. Read the last byte and blame at the same
        // revision in one session, so refreshing HEAD cannot mix information from two commits.
        let script = """
            export GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0
            revision=$(\(gitCommand) rev-parse --verify HEAD) || exit 1
            last_byte=$(\(gitCommand) cat-file blob "$revision":\(file) | tail -c 1 | od -An -tu1)
            printf '%s\\n' "$last_byte"
            exec \(gitCommand) blame --porcelain --no-textconv --encoding=UTF-8 "$revision" -- \(file)
            """
        if let data = try? shell(script, at: location, limit: 64_000_000) { return EditorGitBlame.parse(data) }

        // An indexed addition has no HEAD blame, but its lines are still Git changes.
        guard let added = try? git(location, ["diff", "--cached", "--name-only", "--diff-filter=A",
            "--no-renames", "-z", "--", ":(literal)./" + path], limit: 16_384, optionalLocks: false),
            !added.isEmpty else { return nil }
        return EditorGitBlame(text: [], commits: [])
    }

    /// The Git directory of a local repository, e.g. `.git` or `.git/worktrees/<name>`, which an
    /// editor watches for index and HEAD changes. Nil for SSH locations and outside a repository.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func localGitDirectory(at location: WorkspaceFileLocation) -> String? {
        guard location.isLocal,
              let data = try? git(location, ["rev-parse", "--absolute-git-dir"], limit: 4096),
              let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              path.hasPrefix("/") else { return nil }
        return path
    }

    /// Both paths matter in a linked worktree: index/HEAD are private, refs are shared.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func localGitWatchPaths(at location: WorkspaceFileLocation) -> [String] {
        guard location.isLocal,
              let data = try? git(location, ["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"], limit: 16_384)
        else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func repository(at location: WorkspaceFileLocation) throws -> WorkspaceRepositoryListing {
        if location.machine != nil { return try remoteRefresh(at: location).repository.get() }
        return try repositoryLoads.value(for: location.identity) { try loadRepository(at: location).repository.get() }
    }

    /// The Git bar's branch status and the repository, which it shows together. Over SSH both
    /// come from the refresh batch, which the listing that comes before the Git bar just ran.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func gitBar(at location: WorkspaceFileLocation) throws -> (status: WorkspaceBranchStatus,
                                                                      repository: WorkspaceRepositoryListing?) {
        if location.machine != nil {
            let refresh = try remoteRefresh(at: location)
            return (try refresh.status.get(), try? refresh.repository.get())
        }
        var status: Result<WorkspaceBranchStatus, Error>?
        let repository = try? repositoryLoads.value(for: location.identity) {
            let loaded = try loadRepository(at: location, withBranchStatus: true)
            status = loaded.status
            return try loaded.repository.get()
        }
        // The repository came from a load already done or running: the status is read alone.
        return (try status?.get() ?? branchStatus(at: location), repository)
    }

    /// The commands of a branch status, for `branchStatus` and `parseBranchStatus`.
    private static let branchStatusSections = [
        GitSection(["status", "--porcelain=v2", "--branch", "--untracked-files=no"], limit: 4_000_000),
        GitSection(["remote"], limit: 20_000),
        GitSection(["for-each-ref", "--format=%(refname)%00%(upstream:remotename)%00%(upstream:remoteref)%00%(push:remotename)%00%(upstream)%00%(push)", "refs/heads"], limit: 200_000),
        GitSection(["config", "--get-regexp", "^(push\\.default|remote\\..*\\.(push|pushurl|mirror))$"], limit: 20_000),
        // Resolve both directions on the host that runs Git, including insteadOf/pushInsteadOf.
        // Keeping this in the batch avoids extra SSH round trips for status refreshes.
        GitSection([], limit: 20_000, script: """
            branch=$(git symbolic-ref --quiet HEAD) || exit 1
            remote=$(git for-each-ref --format='%(upstream:remotename)' "$branch") || exit 1
            [ -n "$remote" ] || exit 1
            git remote get-url --all -- "$remote" || exit 1
            printf '\\0'
            git remote get-url --push --all -- "$remote"
            """),
    ]

    private static func branchStatus(from results: ArraySlice<Result<Data, Error>>) throws -> WorkspaceBranchStatus {
        let outputs = Array(results)
        let remoteData = (try? outputs[1].get()) ?? Data()
        let remotes = String(decoding: remoteData, as: UTF8.self).split(separator: "\n").map(String.init)
        var status = parseBranchStatus(try outputs[0].get(), remotes: remotes)
        if let branch = status.branch, let refs = try? outputs[2].get(),
           let urlData = try? outputs[4].get() {
            let directions = String(decoding: urlData, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
            guard directions.count == 2 else { return status }
            let fetchURLs = directions[0].split(separator: "\n")
            let pushURLs = directions[1].split(separator: "\n")
            // A shared remote name/ref does not imply a shared repository. Refuse ambiguous
            // destinations, and retain the resolved URL so changing rewrite rules invalidates
            // an already displayed Sync action as well.
            guard fetchURLs.count == 1, pushURLs.count == 1, fetchURLs == pushURLs else { return status }
            let config = String(decoding: (try? outputs[3].get()) ?? Data(), as: UTF8.self)
            for line in String(decoding: refs, as: UTF8.self).split(separator: "\n") {
                let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
                guard fields.count == 6, fields[0] == "refs/heads/" + branch,
                      !fields[1].isEmpty, fields[1] != ".", fields[2].hasPrefix("refs/heads/"),
                      fields[1] == fields[3], !fields[4].isEmpty, fields[4] == fields[5] else { continue }
                // An explicit/multiple refspec or matching push may publish other branches.
                let configLines = config.split(separator: "\n")
                let unsafe = configLines.contains {
                    $0.hasPrefix("remote.\(fields[1]).push ") || $0.hasPrefix("remote.\(fields[1]).pushurl ")
                        || ($0.hasPrefix("remote.\(fields[1]).mirror") && $0 != "remote.\(fields[1]).mirror false")
                        || $0 == "push.default matching" || $0 == "push.default nothing"
                }
                if !unsafe {
                    status.syncTarget = WorkspaceSyncTarget(branch: branch, remote: fields[1], remoteRef: fields[2], remoteURL: String(fetchURLs[0]))
                }
            }
        }
        return status
    }

    /// The commands of a repository listing after the root, for `makeRepository`.
    private static let repositorySections = [
        GitSection(["log", "-n", "50", "--format=\(logFormat)"], limit: 200_000),
        GitSection(["for-each-ref", "--format=%(refname)%00%(HEAD)%00%(upstream:short)%00", "refs/heads", "refs/remotes"],
                   limit: 200_000),
        GitSection(["worktree", "list", "--porcelain", "-z"], limit: 200_000),
        GitSection([], limit: 200_000, script: branchDeletionCandidates, usesGit: true),
        branchOperationSection,
    ]

    /// Git temporarily detaches HEAD in these operations while still holding the original branch.
    /// Each linked worktree stores its own operation state below the common Git directory.
    private static let branchOperationSection = GitSection([], limit: 200_000, script: #"""
        common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 1
        for dir in "$common" "$common"/worktrees/*; do
            [ -d "$dir" ] || continue
            for state in rebase-merge/head-name rebase-apply/head-name BISECT_START; do
                [ -f "$dir/$state" ] || continue
                IFS= read -r name < "$dir/$state" || exit 1
                if [ "$state" = BISECT_START ]; then name="refs/heads/$name"; fi
                case "$name" in refs/heads/*) printf '%s\n' "$name" ;; esac
            done
        done
        """#, usesGit: true)

    /// List merged tips in bulk, without a network request or a Git process per branch.
    /// A remote-tracking ref can name a server branch only with the standard fetch mapping.
    private static let branchDeletionCandidates = #"""
        ref_git() { git -c core.precomposeunicode=false "$@"; }
        exists() { ref_git show-ref --verify --quiet -- "$1"; }
        remote_base() {
            base=$(ref_git symbolic-ref --quiet "$1/HEAD") &&
                case "$base" in "$1/"*) exists "$base" && { printf '%s\n' "$base"; return; } ;; esac
            for name in main master; do
                if exists "$1/$name"; then printf '%s\n' "$1/$name"; return; fi
            done
        }
        candidates() {
            [ -n "$1" ] || return 0
            printf 'base\0%s\0%s\0%s\n' "$1" "$3" "$4"
            ref_git --no-replace-objects for-each-ref --merged="$1" \
                --format='%(refname)%00%(objectname)%00%(symref)' "$2"
        }
        remotes=$(git remote) || exit 1
        printf '%s\n' "$remotes" | while IFS= read -r remote; do
            [ -z "$remote" ] || printf 'remote\0%s\n' "$remote"
        done
        primary_remote=origin
        case "$remotes" in
            ''|*'
        '*) ;;
            *) primary_remote=$remotes ;;
        esac
        primary_namespace="refs/remotes/$primary_remote"
        tracking_base=$(remote_base "$primary_namespace")
        local_base=
        if [ -n "$tracking_base" ]; then
            local_base=refs/heads/${tracking_base#"$primary_namespace"/}
        else
            configured=$(git config --get init.defaultBranch)
            for name in "$configured" main master; do
                if exists "refs/heads/$name"; then local_base=refs/heads/$name; break; fi
            done
        fi
        printf 'protected\0%s\n' "$local_base"
        candidates "$tracking_base" refs/heads "" ""
        if [ -n "$local_base" ] && exists "$local_base"; then candidates "$local_base" refs/heads "" ""; fi
        printf '%s\n' "$remotes" | while IFS= read -r remote; do
            [ -n "$remote" ] || continue
            namespace="refs/remotes/$remote"
            fetch=$(ref_git config --get-all "remote.$remote.fetch") || continue
            [ "${fetch#+}" = "refs/heads/*:$namespace/*" ] || continue
            fetch_url=$(ref_git remote get-url --all -- "$remote") || continue
            push_url=$(ref_git remote get-url --push --all -- "$remote") || continue
            case "$push_url" in
                ''|*'
            '*) continue ;;
            esac
            [ "$fetch_url" = "$push_url" ] || continue
            candidates "$(remote_base "$namespace")" "$namespace" "$remote" "$push_url"
        done
        """#

    /// A repository listing from the outputs of `repositorySections`; an empty repository has no log.
    private static func makeRepository(_ results: ArraySlice<Result<Data, Error>>, root: String?) throws
        -> WorkspaceRepositoryListing {
        let outputs = Array(results)
        let logData = (try? outputs[0].get()) ?? Data()
        let refData = try outputs[1].get()
        let worktreeData = try outputs[2].get()
        let branches = parseBranches(refData)
        let worktrees = parseWorktrees(worktreeData)
        let checkedOut = Set(worktrees.compactMap(\.branch).map { Data(("refs/heads/" + $0).utf8) })
        let held = (try? outputs[4].get()).map(branchOperationRefs)
        let available = Set(branches.filter { branch in
            branch.isRemote || (!branch.isCurrent && !checkedOut.contains(branch.refBytes)
                && held?.contains(branch.refBytes) == false)
        }.map(\.refBytes))
        // The saved remote HEAD can be stale, and a promotion can make an integration
        // branch appear merged into another one. Keep these long-lived branches out of cleanup.
        let integrationBranches: Set<String> = ["main", "master", "staging"]
        let candidateData = (try? outputs[3].get()) ?? Data()
        var deletions: [Data: WorkspaceBranchDeletion] = [:]
        var remotes: [String] = []
        var protectedLocal = ""
        var base = ""
        var remote: String?
        var remoteURL: String?
        for bytes in candidateData.split(separator: 10) {
            guard let line = String(data: bytes, encoding: .utf8) else {
                // An undecodable base record must not let later rows inherit an earlier base.
                base = ""
                continue
            }
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            switch fields[0] {
            case "remote" where fields.count == 2: remotes.append(fields[1])
            case "protected" where fields.count == 2: protectedLocal = fields[1]
            case "base" where fields.count == 4:
                base = fields[1]
                remote = fields[2].isEmpty ? nil : fields[2]
                remoteURL = fields[3].isEmpty ? nil : fields[3]
            default:
                let ref = fields[0]
                let refBytes = Data(ref.utf8)
                guard !base.isEmpty, fields.count == 3, fields[2].isEmpty, available.contains(refBytes),
                      !ref.utf8.elementsEqual(base.utf8), !ref.utf8.elementsEqual(protectedLocal.utf8) else { continue }
                if let remote {
                    let owners = remotes.filter { ref.utf8.starts(with: ("refs/remotes/" + $0 + "/").utf8) }
                    guard remoteURL != nil, owners.count == 1,
                          owners[0].utf8.elementsEqual(remote.utf8) else { continue }
                }
                let deletion = WorkspaceBranchDeletion(ref: ref, tip: fields[1], base: base,
                                                       remote: remote, remoteURL: remoteURL)
                let branchName = remote.map { String(deletion.name.dropFirst($0.count + 1)) } ?? deletion.name
                guard !integrationBranches.contains(branchName) else { continue }
                deletions[refBytes] = deletion
            }
        }
        return WorkspaceRepositoryListing(commits: parseLog(logData), branches: branches, worktrees: worktrees,
                                          root: root ?? "", branchDeletions: deletions)
    }

    private static func branchOperationRefs(_ data: Data) -> Set<Data> {
        Set(data.split(separator: 10).map { Data($0) })
    }

    private static func loadRepository(at location: WorkspaceFileLocation, withBranchStatus: Bool = false)
        throws -> (repository: Result<WorkspaceRepositoryListing, Error>, status: Result<WorkspaceBranchStatus, Error>?) {
        let knownRoot = gitRoots.recent(for: location.identity)
        let generation = gitRoots.generation(for: location.identity)
        // The branch status goes first, since a failed root check stops the commands after it.
        let sections = (withBranchStatus ? branchStatusSections : [])
            + (knownRoot == nil ? [GitSection.root] : []) + repositorySections
        var results = try gitBatch(location, sections)[...]
        let status = withBranchStatus ? Result { try branchStatus(from: results.prefix(branchStatusSections.count)) } : nil
        if withBranchStatus { results = results.dropFirst(branchStatusSections.count) }
        let repository = Result { () throws -> WorkspaceRepositoryListing in
            var root = knownRoot
            if root == nil, let rootResult = results.popFirst() {
                root = rememberRoot(rootResult, at: location, generation: generation)
                _ = try rootResult.get()
            }
            return try makeRepository(results, root: root)
        }
        return (repository, status)
    }

    /// The refresh of an SSH location, from a batch running or, with `reusingFinished`, one
    /// that finished less than 2 s ago, or else from a new one.
    private static func remoteRefresh(at location: WorkspaceFileLocation, reusingFinished: Bool = true) throws
        -> RemoteRefresh {
        try remoteRefreshes.value(for: location.identity, reusingFinished: reusingFinished) {
            try loadRemoteRefresh(at: location)
        }
    }

    /// One remote script with the listing, the branch status and the repository. Outside a work
    /// tree the root check fails, and the script lists the folder with `find` instead.
    private static func loadRemoteRefresh(at location: WorkspaceFileLocation) throws -> RemoteRefresh {
        guard let machine = location.machine else { throw WorkspaceFileError.message("Not an SSH location") }
        let knownRoot = gitRoots.recent(for: location.identity)
        let generation = gitRoots.generation(for: location.identity)
        // The branch status goes first, since a failed root check stops the commands after it.
        let sections = branchStatusSections + (knownRoot == nil ? [GitSection.root] : []) + listingSections
            + repositorySections
        let batch = try remoteGitBatch(machine, location, sections,
                                       otherwise: knownRoot == nil
                                           ? (folderWalkWords(location, readingSkipped: false, links: true), maximumListingBytes)
                                           : nil)
        var results = batch.results[...]
        let status = Result { try branchStatus(from: results.prefix(branchStatusSections.count)) }
        results = results.dropFirst(branchStatusSections.count)
        var root = knownRoot
        var rootError: Error?
        if knownRoot == nil, let rootResult = results.popFirst() {
            root = rememberRoot(rootResult, at: location, generation: generation)
            if case .failure(let error) = rootResult { rootError = error }
        }
        let listingResults = results.prefix(listingSections.count)
        let listing = Result { () throws -> WorkspaceFileListing in
            if rootError != nil {
                let data = try (batch.otherwise ?? .failure(WorkspaceFileError.message("Remote command output is incomplete"))).get()
                return nonGitListing(folderWalk(linkedScriptOutput: data))
            }
            return try makeListing(listingResults) { WorkspaceFolderWalk() }
        }
        let repository = Result { () throws -> WorkspaceRepositoryListing in
            if let rootError { throw rootError }
            return try makeRepository(results.dropFirst(listingSections.count), root: root)
        }
        return RemoteRefresh(listing: listing, status: status, repository: repository)
    }

    /// Keeps the root a root check found, unless results were forgotten since `generation`;
    /// nil when the check failed, outside a work tree.
    private static func rememberRoot(_ result: Result<Data, Error>, at location: WorkspaceFileLocation,
                                     generation: (Int, Int)) -> String? {
        guard case .success(let data) = result else { return nil }
        let root = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        gitRoots.store(root, for: location.identity, keyGeneration: generation)
        return root
    }

    /// Fields of `git log` records: hash, short hash, subject, author and commit time.
    static let logFormat = "%H%x1f%h%x1f%s%x1f%an%x1f%ct%x1e"

    static func parseLog(_ data: Data) -> [WorkspaceCommit] {
        String(decoding: data, as: UTF8.self).split(separator: "\u{1e}").compactMap { record -> WorkspaceCommit? in
            let fields = record.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 5, let timestamp = TimeInterval(fields[4]) else { return nil }
            return WorkspaceCommit(id: fields[0], shortHash: fields[1], subject: fields[2], author: fields[3],
                                   date: Date(timeIntervalSince1970: timestamp))
        }
    }

    /// Parses `for-each-ref` records of refname, HEAD marker and upstream, separated by NUL.
    static func parseBranches(_ data: Data) -> [WorkspaceBranch] {
        let refs = data.split(separator: 10)
        return refs.compactMap { line -> WorkspaceBranch? in
            guard let line = String(data: line, encoding: .utf8) else { return nil }
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3 else { return nil }
            let ref = fields[0]
            let remote = ref.hasPrefix("refs/remotes/")
            guard ref.hasPrefix("refs/heads/") || remote,
                  !ref.hasSuffix("/HEAD") else { return nil }
            let name = String(ref.dropFirst(remote ? "refs/remotes/".count : "refs/heads/".count))
            return WorkspaceBranch(id: ref, name: name, isRemote: remote,
                                   isCurrent: fields[1] == "*", upstream: fields[2])
        }
    }

    static func parseWorktrees(_ data: Data) -> [WorkspaceWorktree] {
        var worktrees: [WorkspaceWorktree] = []
        var path: String?
        var branch: String?
        var bare = false
        var locked = false
        var prunable = false
        let worktreeFields = data.split(separator: 0, omittingEmptySubsequences: false)
            .compactMap { String(data: Data($0), encoding: .utf8) }
        for field in worktreeFields {
            if field.isEmpty {
                if let path { worktrees.append(WorkspaceWorktree(path: path, branch: branch, isBare: bare, isLocked: locked, isPrunable: prunable)) }
                path = nil; branch = nil; bare = false; locked = false; prunable = false
            } else if field.hasPrefix("worktree ") { path = String(field.dropFirst("worktree ".count)) }
            else if field.hasPrefix("branch refs/heads/") { branch = String(field.dropFirst("branch refs/heads/".count)) }
            else if field == "bare" { bare = true }
            else if field.hasPrefix("locked") { locked = true }
            else if field.hasPrefix("prunable") { prunable = true }
        }
        return worktrees
    }

    /// Files touched by a commit, compared with its first parent (or the empty tree for a root commit).
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func commitFiles(_ hash: String, at location: WorkspaceFileLocation) throws -> [WorkspaceCommitFile] {
        try validateCommit(hash)
        let base = ["diff-tree", "-r", "--root", "-m", "--first-parent", "--no-commit-id", "-M", "-z"]
        let statusData = try git(location, base + ["--name-status", hash, "--"], limit: 4_000_000)
        let numstatData = try git(location, base + ["--numstat", hash, "--"], limit: 4_000_000)
        return parseCommitFiles(nameStatus: statusData, numstat: numstatData)
    }

    /// Joins `diff-tree -z --name-status` and `--numstat` output into one entry per file.
    static func parseCommitFiles(nameStatus statusData: Data, numstat numstatData: Data) -> [WorkspaceCommitFile] {
        var files: [WorkspaceCommitFile] = []
        var fields = nulStrings(statusData)[...]
        while let code = fields.popFirst(), let letter = code.first {
            guard let first = fields.popFirst() else { break }
            if letter == "R" || letter == "C", let second = fields.popFirst() {
                files.append(WorkspaceCommitFile(path: second, originalPath: first, status: letter,
                                                 additions: nil, deletions: nil))
            } else {
                files.append(WorkspaceCommitFile(path: first, originalPath: nil, status: letter,
                                                 additions: nil, deletions: nil))
            }
        }

        let counts = parseNumstat(numstatData)
        return files.map { file in
            let count = counts[file.path]
            return WorkspaceCommitFile(path: file.path, originalPath: file.originalPath, status: file.status,
                                       additions: count?.additions, deletions: count?.deletions)
        }
    }

    // numstat -z: "added\tdeleted\tpath" or "added\tdeleted\t" followed by old and new paths.
    // Binary records use hyphens in place of numbers.
    private static func parseNumstat(_ data: Data) -> [String: WorkspaceLineCounts] {
        var counts: [String: WorkspaceLineCounts] = [:]
        var stats = nulStrings(data)[...]
        while let record = stats.popFirst() {
            let parts = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            var path = parts[2]
            if path.isEmpty {
                _ = stats.popFirst()
                guard let destination = stats.popFirst() else { break }
                path = destination
            }
            if let additions = Int(parts[0]), let deletions = Int(parts[1]) {
                counts[path] = WorkspaceLineCounts(additions: additions, deletions: deletions)
            }
        }
        return counts
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func commitDiff(_ hash: String, path: String, originalPath: String?,
                           at location: WorkspaceFileLocation) throws -> String {
        try validateCommit(hash)
        try validateRelativePath(path)
        var paths = [path]
        if let originalPath {
            try validateRelativePath(originalPath)
            paths.insert(originalPath, at: 0)
        }
        let data = try git(location, ["diff-tree", "-p", "-r", "--root", "-m", "--first-parent", "-M",
                                      "--no-commit-id", hash, "--"] + paths, limit: maximumDiffBytes)
        let text = String(decoding: data, as: UTF8.self)
        return text.isEmpty ? "No textual changes" : text
    }

    static func validateCommit(_ hash: String) throws {
        guard (4...64).contains(hash.count), hash.allSatisfy(\.isHexDigit) else {
            throw WorkspaceFileError.message("Invalid commit")
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func addWorktree(at location: WorkspaceFileLocation, path: String,
                            branch: WorkspaceBranch, newBranch: String?) throws {
        defer { forgetRecentResults() }
        guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("\n"), path != "/" else {
            throw WorkspaceFileError.message("Enter an absolute worktree path")
        }
        var args = ["worktree", "add"]
        // Git checks out a branch only when given its short name; a full ref detaches HEAD.
        let start: String
        if let newBranch, !newBranch.isEmpty {
            guard isValidNewBranchName(newBranch) else {
                throw WorkspaceFileError.message("“\(newBranch)” is not a valid branch name")
            }
            args += ["-b", newBranch]
            start = branch.id
        } else if branch.isRemote {
            throw WorkspaceFileError.message("Enter a local branch name for a remote branch")
        } else {
            start = branch.name
        }
        args += ["--", path, start]
        _ = try git(location, args, limit: 20_000)
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func removeWorktree(at location: WorkspaceFileLocation, path: String) throws {
        defer { forgetRecentResults() }
        let repository = try repository(at: location)
        guard path != repository.root,
              let tree = repository.worktrees.first(where: { $0.path == path }),
              !tree.isBare, !tree.isLocked, !tree.isPrunable else {
            throw WorkspaceFileError.message("This worktree cannot be removed")
        }
        _ = try git(location, ["worktree", "remove", "--", path], limit: 20_000)
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func deleteBranch(_ deletion: WorkspaceBranchDeletion, at location: WorkspaceFileLocation) throws {
        defer { forgetRecentResults() }
        let current = try loadRepository(at: location).repository.get()
        guard current.branchDeletions[deletion.refBytes] == deletion else {
            throw WorkspaceFileError.message("This branch changed or is no longer eligible for deletion. Refresh and try again.")
        }
        if let remote = deletion.remote, let url = deletion.remoteURL {
            try deleteRemoteBranch(deletion, from: remote, url: url, at: location)
            return
        }

        let baseTip = try git(location, ["-c", "core.precomposeunicode=false", "rev-parse", "--verify", deletion.base], limit: 200)
        let base = String(decoding: baseTip, as: UTF8.self).trimmingCharacters(in: .newlines)
        try requireMerged(deletion.tip, into: base, at: location)
        // A checkout, rebase or bisect may have started since the listing was built.
        let checks = try gitBatch(location, [
            GitSection(["worktree", "list", "--porcelain", "-z"], limit: 200_000), branchOperationSection,
        ])
        let worktrees = parseWorktrees(try checks[0].get())
        let held = branchOperationRefs(try checks[1].get())
        guard !held.contains(deletion.refBytes),
              !worktrees.contains(where: { $0.branch?.utf8.elementsEqual(deletion.name.utf8) == true }) else {
            throw WorkspaceFileError.message("This branch is in use by a worktree.")
        }
        // Delete exactly the confirmed tip, with the integration branch still at the checked tip.
        let commands = "verify \(deletion.base) \(base)\noption no-deref\ndelete \(deletion.ref) \(deletion.tip)\n"
        _ = try git(location, ["update-ref", "--stdin"], input: Data(commands.utf8), limit: 20_000)
        // Match Git's branch cleanup when the repository has local tracking configuration.
        _ = try? git(location, ["-c", "core.precomposeunicode=false",
                                "config", "--local", "--remove-section", "branch.\(deletion.name)"], limit: 20_000)
    }

    private static func deleteRemoteBranch(_ deletion: WorkspaceBranchDeletion, from remote: String, url: String,
                                           at location: WorkspaceFileLocation) throws {
        let ref = "refs/heads/" + deletion.name.dropFirst(remote.count + 1)
        // A command-scoped remote pins both URLs without changing the repository config.
        // An explicit push URL also prevents Git from applying pushInsteadOf a second time.
        let destination = "wooloo-delete-" + UUID().uuidString
        let configuration = [
            "-c", "core.precomposeunicode=false",
            "-c", "remote.\(destination).url=\(url)",
            "-c", "remote.\(destination).pushurl=\(url)",
        ]
        try requireRemoteDestination(remote, url: url, at: location)
        let resolved = try git(location, configuration + ["ls-remote", "--get-url", "--", destination], limit: 20_000)
        guard resolved == Data((url + "\n").utf8) else {
            throw WorkspaceFileError.message("The remote destination changed. Refresh and confirm the branch again.")
        }
        let data = try git(location, configuration + ["ls-remote", "--symref", "--", destination, "HEAD"],
                           limit: 20_000, timeout: 120)
        let head = String(decoding: data, as: UTF8.self).split(separator: "\n")
            .compactMap { $0.hasSuffix("\tHEAD") ? String($0.dropLast("\tHEAD".count)) : nil }
        guard let symbolic = head.first(where: { $0.hasPrefix("ref: refs/heads/") }),
              let tip = head.first(where: { !$0.hasPrefix("ref: ") }) else {
            throw WorkspaceFileError.message("The remote’s default branch could not be verified.")
        }
        guard !symbolic.utf8.elementsEqual(("ref: " + ref).utf8) else {
            throw WorkspaceFileError.message("The remote’s default branch cannot be deleted.")
        }
        try requireMerged(deletion.tip, into: tip, at: location)
        try requireRemoteDestination(remote, url: url, at: location)
        _ = try git(location, configuration + ["push", "--no-mirror", "--no-follow-tags",
                              "--force-with-lease=\(ref):\(deletion.tip)", "--", destination, ":" + ref],
                    limit: 20_000, timeout: 120)
        // The command-scoped remote has no tracking refs. Remove only the old tip and
        // only while the configured remote still matches the confirmed destination.
        if (try? requireRemoteDestination(remote, url: url, at: location)) != nil {
            let commands = "option no-deref\ndelete \(deletion.ref) \(deletion.tip)\n"
            _ = try? git(location, ["update-ref", "--stdin"], input: Data(commands.utf8), limit: 20_000)
        }
    }

    private static func requireRemoteDestination(_ remote: String, url: String, at location: WorkspaceFileLocation) throws {
        let expected = Data((url + "\n").utf8)
        let args = ["-c", "core.precomposeunicode=false", "remote", "get-url", "--all"]
        let fetch = try git(location, args + ["--", remote], limit: 20_000)
        let push = try git(location, args + ["--push", "--", remote], limit: 20_000)
        guard fetch == expected, push == expected else {
            throw WorkspaceFileError.message("The remote destination changed. Refresh and confirm the branch again.")
        }
    }

    private static func requireMerged(_ tip: String, into base: String, at location: WorkspaceFileLocation) throws {
        try validateCommit(tip)
        try validateCommit(base)
        do {
            _ = try git(location, ["--no-replace-objects", "merge-base", "--is-ancestor", tip, base], limit: 20_000)
        } catch {
            throw WorkspaceFileError.message("Git could not verify that this branch is merged. Fetch the latest changes and try again.")
        }
    }

    /// Stages a file or folder; an empty path stages everything under the Space root.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func stage(_ path: String, at location: WorkspaceFileLocation) throws {
        defer { forgetRecentResults() }
        let target = path.isEmpty ? "." : try literalPathspec(path)
        _ = try git(location, ["add", "--", target], limit: 20_000)
    }

    /// Unstages a file or folder; an empty path unstages everything under the Space root.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func unstage(_ path: String, at location: WorkspaceFileLocation) throws {
        defer { forgetRecentResults() }
        let target = path.isEmpty ? "." : try literalPathspec(path)
        _ = try git(location, ["restore", "--staged", "--", target], limit: 20_000)
    }

    /// Discards a file's staged and unstaged changes, as Zed's Discard Changes does: a path in
    /// HEAD goes back to its committed version, and one that is not (untracked or newly added) is
    /// deleted. A rename also restores its source.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func discard(_ change: WorkspaceFileChange, at location: WorkspaceFileLocation) throws {
        defer { forgetRecentResults() }
        let paths = [change.path] + (change.originalPath.map { [$0] } ?? [])
        let targets = try paths.map(literalPathspec)
        for (path, target) in zip(paths, targets) {
            if (try? git(location, ["cat-file", "-e", "HEAD:./\(path)"], limit: 1_000)) != nil {
                _ = try git(location, ["restore", "--source=HEAD", "--staged", "--worktree", "--", target], limit: 20_000)
            } else {
                _ = try git(location, ["rm", "--cached", "--force", "--quiet", "--ignore-unmatch", "--", target], limit: 20_000)
                _ = try shell("p=\(quote("./" + path)); " + refuseOutside("p") + "rm -f \"$p\"", at: location, limit: 4_000)
            }
        }
    }

    /// The latest commits that changed a file, following it across renames.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func fileHistory(_ path: String, at location: WorkspaceFileLocation) throws -> [WorkspaceCommit] {
        try validateRelativePath(path)
        return parseLog(try git(location, ["log", "-n", "100", "--follow", "--format=\(logFormat)", "--", path], limit: 400_000))
    }

    private static func literalPathspec(_ path: String) throws -> String {
        try validateRelativePath(path)
        return ":(literal)./" + path
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func branchStatus(at location: WorkspaceFileLocation) throws -> WorkspaceBranchStatus {
        try branchStatus(from: gitBatch(location, branchStatusSections)[...])
    }

    /// Reads the `# branch.*` headers of `git status --porcelain=v2 --branch`.
    static func parseBranchStatus(_ data: Data, remotes: [String]) -> WorkspaceBranchStatus {
        var oid = ""
        var branch: String?
        var upstream: String?
        var ahead = 0
        var behind = 0
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasPrefix("# branch.") {
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count >= 3 else { continue }
            switch parts[1] {
            case "branch.oid": oid = parts[2]
            case "branch.head": branch = parts[2] == "(detached)" ? nil : parts[2]
            case "branch.upstream": upstream = parts[2]
            case "branch.ab" where parts.count >= 4:
                ahead = Int(parts[2].dropFirst()) ?? 0
                behind = Int(parts[3].dropFirst()) ?? 0
            default: break
            }
        }
        return WorkspaceBranchStatus(branch: branch, shortHead: String(oid.prefix(7)), upstream: upstream,
                                     ahead: ahead, behind: behind, remotes: remotes)
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func sync(_ action: WorkspaceGitSync, at location: WorkspaceFileLocation,
                     progress: @escaping @Sendable (String) -> Void = { _ in }) throws {
        defer { forgetRecentResults() }
        let args: [String]
        switch action {
        case .sync(let target, let strategy):
            try synchronize(target, strategy: strategy, at: location, progress: progress)
            return
        case .fetch: args = ["fetch", "--prune"]
        case .pull: args = ["pull"]
        case .pullRebase: args = ["pull", "--rebase"]
        case .push: args = ["push"]
        case .forcePush: args = ["push", "--force-with-lease"]
        case .publish(let remote, let branch):
            guard !remote.hasPrefix("-"), !branch.hasPrefix("-") else {
                throw WorkspaceFileError.message("Invalid remote or branch name")
            }
            args = ["push", "--set-upstream", remote, branch]
        }
        _ = try git(location, args, limit: 200_000, timeout: 120)
    }

    /// Uses the same verified destination for both halves; never force pushes or adds a stash.
    private static func synchronize(_ target: WorkspaceSyncTarget, strategy: WorkspacePullStrategy?,
                                    at location: WorkspaceFileLocation, progress: @Sendable (String) -> Void) throws {
        func validate() throws -> WorkspaceBranchStatus {
            let status = try branchStatus(at: location)
            guard status.syncTarget == target else {
                throw WorkspaceFileError.message("Branch or sync destination changed. Refresh and try again.")
            }
            // Also catches an autostash conflict, for which pull can exit successfully.
            let conflicts = try git(location, ["ls-files", "--unmerged", "--", ":/"], limit: 200_000)
            let paths = try git(location, ["rev-parse", "--git-path", "MERGE_HEAD", "--git-path", "rebase-merge",
                                           "--git-path", "rebase-apply"], limit: 20_000)
            let checks = String(decoding: paths, as: UTF8.self).split(separator: "\n")
            let pending = try gitBatch(location, checks.map { path in
                GitSection([], limit: 100, script: "test ! -e " + quote(String(path)))
            }).contains { if case .failure = $0 { return true }; return false }
            guard conflicts.isEmpty, !pending else {
                throw WorkspaceFileError.message("Resolve or abort the current Git integration before syncing.")
            }
            return status
        }
        func config(_ key: String) -> String? {
            guard let data = try? git(location, ["config", "--get", key], limit: 20_000) else { return nil }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let before = try validate()
        let rebase = config("branch.\(target.branch).rebase") ?? config("pull.rebase")
        let ff = config("pull.ff")
        if rebase == "interactive" || rebase == "i" {
            throw WorkspaceFileError.message("Interactive rebase requires a terminal. Run git pull there, then push.")
        }
        if before.ahead > 0, before.behind > 0 {
            if ff == "only" {
                throw WorkspaceFileError.message("This branch has diverged and pull.ff=only prevents integration. Choose Pull (Rebase) or merge in a terminal.")
            }
            if strategy == nil, rebase == nil, ff != "false", ff != "true" {
                throw WorkspaceSyncError.needsStrategy(target)
            }
        }
        var args = ["pull", "--no-edit"]
        switch strategy {
        case .merge: args.append("--no-rebase")
        case .rebase: args.append("--rebase")
        case nil: break
        }
        args += ["--", target.remote, target.remoteRef]
        progress("Pulling…")
        do {
            _ = try git(location, args, limit: 200_000, timeout: 120)
        } catch {
            // A fetch inside pull may discover divergence newer than the displayed counters.
            if strategy == nil, rebase == nil, ff == nil,
               let current = try? validate(), current.ahead > 0, current.behind > 0 {
                throw WorkspaceSyncError.needsStrategy(target)
            }
            throw error
        }
        do {
            let after = try validate()
            guard after.behind == 0 else {
                throw WorkspaceFileError.message("Remote commits are still pending. Refresh and try again.")
            }
            if after.ahead > 0 {
                progress("Pushing…")
                _ = try git(location, ["push", "--", target.remote, "refs/heads/\(target.branch):\(target.remoteRef)"],
                            limit: 200_000, timeout: 120)
            }
        } catch {
            throw WorkspaceFileError.message("Pull completed; push pending. " + error.localizedDescription)
        }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func commit(message: String, mode: WorkspaceCommitMode, at location: WorkspaceFileLocation) throws {
        defer { forgetRecentResults() }
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || mode == .amend else {
            throw WorkspaceFileError.message("Enter a commit message")
        }
        var args = ["commit"]
        switch mode {
        case .staged: break
        case .tracked: args.append("--all")
        case .all: _ = try git(location, ["add", "--all", "--", "."], limit: 20_000)
        case .amend: args.append("--amend")
        }
        // Commit hooks can be slow, so allow longer than a plain Git read.
        if message.isEmpty {
            _ = try git(location, args + ["--no-edit"], limit: 200_000, timeout: 120)
        } else {
            _ = try git(location, args + ["--file", "-"], input: Data(message.utf8), limit: 200_000, timeout: 120)
        }
    }

    /// Switches to a local branch, or to a remote one through a new local branch that tracks it.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func switchBranch(_ branch: WorkspaceBranch, at location: WorkspaceFileLocation) throws {
        defer { forgetRecentResults() }
        guard !branch.isCurrent, !branch.name.hasPrefix("-") else {
            throw WorkspaceFileError.message("Choose another branch")
        }
        // A remote branch by its full ref: `origin/x` alone could name a local branch called that.
        _ = try git(location, branch.isRemote ? ["switch", "--track", branch.id] : ["switch", branch.name],
                    limit: 20_000)
    }

    /// Creates a branch at HEAD and switches to it; uncommitted changes stay in the working tree.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func createBranch(_ name: String, at location: WorkspaceFileLocation) throws {
        defer { forgetRecentResults() }
        guard isValidNewBranchName(name) else {
            throw WorkspaceFileError.message("“\(name)” is not a valid branch name")
        }
        _ = try git(location, ["switch", "-c", name], limit: 20_000)
    }

    /// Whether `name` could name a new branch. Git checks its full rules when creating one; this
    /// keeps out names it always refuses, and any that it could read as an option.
    static func isValidNewBranchName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("-"), !name.hasPrefix("/"), !name.hasSuffix("/"),
              !name.hasSuffix("."), !name.hasSuffix(".lock"), name != "@",
              !name.contains(".."), !name.contains("@{"), !name.contains("//") else { return false }
        let forbidden = CharacterSet(charactersIn: "~^:?*[\\").union(.whitespacesAndNewlines).union(.controlCharacters)
        return name.unicodeScalars.allSatisfy { !forbidden.contains($0) }
    }

    static func git(_ location: WorkspaceFileLocation, _ args: [String], input: Data? = nil,
                            limit: Int, timeout: TimeInterval = 15, optionalLocks: Bool = true,
                            cancellation: ProcessCancellation? = nil) throws -> Data {
        // No terminal is attached, so credential prompts must fail instead of hanging.
        let label = "git " + (args.first ?? "")
        if let machine = location.machine {
            let remote = (["env", "GIT_TERMINAL_PROMPT=0", "git", "-C", location.root] + args).map(quote).joined(separator: " ")
            return try ssh(machine, remote, input: input, limit: limit, timeout: timeout, label: label)
        }
        guard let localGit else {
            throw WorkspaceFileError.message("Git is not installed. Install Git to use repository features; terminals and the editor work without it.")
        }
        var environment = ["GIT_TERMINAL_PROMPT": "0"]
        if !optionalLocks { environment["GIT_OPTIONAL_LOCKS"] = "0" }
        return try run(localGit, ["-C", location.root] + args, environment: environment,
                       input: input, limit: limit, timeout: timeout, label: label, cancellation: cancellation)
    }

    /// One Git command or listing script of a batch. A failed `gate` stops the batch: the commands after it need
    /// what it checks, so they fail with its error instead of running.
    struct GitSection {
        let args: [String]
        let limit: Int
        var gate = false
        var script: String?
        let usesGit: Bool

        init(_ args: [String], limit: Int, gate: Bool = false, script: String? = nil, usesGit: Bool = false) {
            self.args = args
            self.limit = limit
            self.gate = gate
            self.script = script
            self.usesGit = usesGit
        }

        /// The work tree root; fails outside a work tree, including inside a `.git` folder.
        static let root = GitSection(["rev-parse", "--show-toplevel"], limit: 4_000, gate: true)
    }

    /// Returns git command results in order. Locally independent reads overlap in pairs,
    /// with gates completed before dependent commands start. Over SSH they run in one remote script, which costs one
    /// round trip instead of one per command. Throws only when the batch as a whole fails, for
    /// example when SSH cannot connect.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func gitBatch(_ location: WorkspaceFileLocation, _ sections: [GitSection],
                         timeout: TimeInterval = 15) throws -> [Result<Data, Error>] {
        guard let machine = location.machine else {
            func run(_ section: GitSection) -> Result<Data, Error> {
                Result {
                    if let script = section.script {
                        guard section.usesGit else { return try shell(script, at: location, limit: section.limit) }
                        guard let localGit else { throw WorkspaceFileError.message("Git is not installed.") }
                        let preamble = "git() { \(quote(localGit)) \"$@\"; }\n"
                        return try shell(preamble + script, at: location, limit: section.limit)
                    }
                    // Reading status must not rewrite the index and trigger our own watcher.
                    return try git(location, section.args, limit: section.limit, timeout: timeout, optionalLocks: false)
                }
            }
            var results: [Result<Data, Error>] = []
            var index = 0
            while index < sections.count {
                // Gates run alone, before any command that depends on them.
                if sections[index].gate {
                    let result = run(sections[index])
                    results.append(result)
                    index += 1
                    if case .failure(let error) = result {
                        results.append(contentsOf: sections[index...].map { _ in .failure(error) })
                        break
                    }
                    continue
                }
                let end = sections[index...].firstIndex(where: \.gate) ?? sections.endIndex
                let batch = Array(sections[index..<end])
                let outputs = OSAllocatedUnfairLock<[Result<Data, Error>?]>(initialState: Array(repeating: nil, count: batch.count))
                // At most two processes per local load (and at most eight BlockingWork loads).
                // Independent read commands overlap startup and I/O without a thread per command.
                DispatchQueue.concurrentPerform(iterations: min(2, batch.count)) { worker in
                    for offset in stride(from: worker, to: batch.count, by: 2) {
                        let result = run(batch[offset])
                        outputs.withLock { $0[offset] = result }
                    }
                }
                results.append(contentsOf: outputs.withLock { $0.map { $0! } })
                index = end
            }
            return results
        }
        return try remoteGitBatch(machine, location, sections, timeout: timeout).results
    }

    /// `gitBatch` over SSH. `otherwise` runs in place of the commands after a failed gate, as
    /// a command of its own whose result comes back apart; nil when no gate failed.
    private static func remoteGitBatch(_ machine: HerdrMachineProfile, _ location: WorkspaceFileLocation,
                                       _ sections: [GitSection], otherwise: (words: [String], limit: Int)? = nil,
                                       timeout: TimeInterval = 15)
        throws -> (results: [Result<Data, Error>], otherwise: Result<Data, Error>?) {
        let commands = sections.map { section in
            (words: section.script.map { ["sh", "-c", "cd " + quote(location.root) + " && " + $0] }
                ?? (["env", "GIT_TERMINAL_PROMPT=0", "GIT_OPTIONAL_LOCKS=0", "git", "-C", location.root] + section.args), gate: section.gate)
        }
        let limit = sections.reduce(1_000) { $0 + $1.limit + 100 } + (otherwise.map { $0.limit + 100 } ?? 0)
        let script = remoteBatchScript(commands, otherwise: otherwise?.words)
        let command = "sh -c " + quote(script)
        // The login shell receives the whole quoted command as one argument. Leave
        // headroom below Linux's 128 KiB per-argument limit by streaming large scripts.
        let useStdin = command.utf8.count > 64 * 1024
        let output = try ssh(machine, useStdin ? "sh -s" : command, input: useStdin ? Data(script.utf8) : nil,
                             limit: limit, timeout: timeout * Double(max(1, sections.count)), label: "git batch")
        let parsed = try parseBatchOutput(output)
        let incomplete = WorkspaceFileError.message("Remote command output is incomplete")
        func outcome(_ index: Int, limit: Int) -> Result<Data, Error> {
            guard index < parsed.count else { return .failure(incomplete) }
            let section = parsed[index]
            if section.output.count > limit { return .failure(WorkspaceFileError.message("Output is too large")) }
            if section.status != 0 {
                return .failure(WorkspaceFileError.message(failureMessage(errors: section.errors, output: section.output)))
            }
            return .success(section.output)
        }
        var stopped: Error?
        var fallback: Result<Data, Error>?
        let results = sections.indices.map { index -> Result<Data, Error> in
            if let stopped { return .failure(stopped) }
            let result = outcome(index, limit: sections[index].limit)
            if sections[index].gate, case .failure(let error) = result {
                stopped = error
                // The script printed the gate's section, then the fallback's.
                if let otherwise, index < parsed.count { fallback = outcome(index + 1, limit: otherwise.limit) }
            }
            return result
        }
        return (results, fallback)
    }

    /// A POSIX shell script that runs each command with its output and errors in temporary
    /// files, then prints a header line, `wooloo-section <status> <output bytes> <error bytes>`,
    /// followed by both. The lengths delimit them, so no output can be mistaken for a header.
    /// After a failed gate, the script runs `otherwise` when given, then stops.
    ///
    /// The commands run at once, as background jobs, and the sections are printed in order once
    /// all have finished, so a batch costs its slowest command rather than their sum. On a remote
    /// with few processors they start in groups of twice its processor count, each once the
    /// previous group finished: there, more at once only adds memory, as each `git status` or
    /// `git ls-files` reads the whole index (docs/perf/README.md). A gate runs
    /// once the commands before it have started, and the commands after it only once it passed.
    /// This is safe because a batch only reads: its git commands run with `GIT_OPTIONAL_LOCKS=0`,
    /// so `git status` never takes `index.lock` to refresh the index. The script exits 0 once it
    /// printed every section, whatever their statuses, so each command fails on its own.
    static func remoteBatchScript(_ commands: [(words: [String], gate: Bool)], otherwise: [String]? = nil) -> String {
        // `start` runs a command in the background and `run` in the foreground, each into files
        // numbered by its section; `emit` prints sections. A signal stops the jobs still running,
        // and the exit then removes the folder. SIGPIPE is among them: without a terminal, sshd
        // sends no SIGHUP when the client goes away, so the script only learns it when `emit`
        // writes, and dash or BusyBox would otherwise die there without running the EXIT trap.
        // The folder is named from a template, which every `mktemp` takes and macOS needs to
        // honor TMPDIR, and the name shows what left it behind.
        var lines = [
            #"d=$(mktemp -d "${TMPDIR:-/tmp}/wooloo-batch.XXXXXX") || exit 1"#,
            #"p="#,
            #"trap 'rm -rf "$d"' EXIT"#,
            #"trap 'kill $p 2>/dev/null; exit 1' HUP INT PIPE TERM"#,
            #"export GIT_OPTIONAL_LOCKS=0"#,
            #"run() { i=$1; shift; "$@" >"$d/o$i" 2>"$d/e$i"; r=$?; echo "$r" >"$d/r$i"; return $r; }"#,
            #"start() { if [ "${c:-0}" -gt 0 ] 2>/dev/null && [ "$n" -ge $((c * 2)) ]; then wait; n=0; p=; fi; "#
                + #"run "$@" & p="$p $!"; n=$((n + 1)); }"#,
            #"emit() { for i do r=$(cat "$d/r$i" 2>/dev/null); "#
                + #"printf 'wooloo-section %s %s %s\n' "${r:-1}" $(wc -c <"$d/o$i") $(wc -c <"$d/e$i"); "#
                + #"cat "$d/o$i" "$d/e$i"; done; }"#,
        ]
        func words(_ words: [String]) -> String { words.map(quote).joined(separator: " ") }
        // Two background commands never reach the cap, so their batch skips looking up the processors.
        if commands.filter({ !$0.gate }).count > 2 {
            lines.append(#"c=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null); n=0"#)
        }
        for (index, command) in commands.enumerated() {
            guard command.gate else {
                lines.append("start \(index) " + words(command.words))
                continue
            }
            let printed = Array(0...index) + (otherwise == nil ? [] : [index + 1])
            lines.append("run \(index) " + words(command.words) + " || { "
                + (otherwise.map { "run \(index + 1) " + words($0) + "; " } ?? "")
                + "wait; emit " + printed.map(String.init).joined(separator: " ") + "; exit 0; }")
        }
        lines.append("wait")
        if !commands.isEmpty { lines.append("emit " + commands.indices.map(String.init).joined(separator: " ")) }
        lines.append("exit 0")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Splits the output of `remoteBatchScript` into each command's exit status, output and errors.
    static func parseBatchOutput(_ data: Data) throws -> [(status: Int32, output: Data, errors: Data)] {
        let bytes = [UInt8](data)
        var sections: [(status: Int32, output: Data, errors: Data)] = []
        var index = 0
        while index < bytes.count {
            guard let newline = bytes[index...].firstIndex(of: 0x0A) else {
                throw WorkspaceFileError.message("Remote command output is malformed")
            }
            let fields = String(decoding: bytes[index..<newline], as: UTF8.self).split(separator: " ")
            guard fields.count == 4, fields[0] == "wooloo-section", let status = Int32(fields[1]),
                  let outputCount = Int(fields[2]), let errorCount = Int(fields[3]), outputCount >= 0, errorCount >= 0,
                  newline + 1 + outputCount + errorCount <= bytes.count else {
                throw WorkspaceFileError.message("Remote command output is malformed")
            }
            let outputStart = newline + 1
            let errorStart = outputStart + outputCount
            sections.append((status, Data(bytes[outputStart..<errorStart]), Data(bytes[errorStart..<errorStart + errorCount])))
            index = errorStart + errorCount
        }
        return sections
    }

    /// Avoid the Apple git/xcrun shims: on a fresh Mac they prompt to install developer tools.
    private static let localGit: String? = {
        let paths = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/var/db/xcode_select_link/usr/bin/git",
                     "/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
                .map { String($0) + "/git" }
        return paths.first {
            $0.hasPrefix("/") && URL(fileURLWithPath: $0).resolvingSymlinksInPath().path != "/usr/bin/git"
                && FileManager.default.isExecutableFile(atPath: $0)
        }
    }()

    static func parseStatus(_ data: Data, gitPrefix: Data = Data()) -> [WorkspaceFileChange] {
        // Porcelain v1 paths start at the repository root. Remove only the terminating LF
        // from rev-parse --show-prefix and match the remaining prefix byte for byte.
        let prefix = gitPrefix.dropLast()
        func spacePath(_ path: Data.SubSequence) -> String? {
            guard path.count > prefix.count, path.starts(with: prefix) else { return nil }
            return String(data: path.dropFirst(prefix.count), encoding: .utf8)
        }

        var records = data.split(separator: 0).makeIterator()
        var changes: [WorkspaceFileChange] = []
        while let record = records.next() {
            guard record.count >= 4 else { continue }
            let status = Array(String(decoding: record.prefix(2), as: UTF8.self))
            guard status.count == 2 else { continue }
            var original: String?
            if status.contains("R") || status.contains("C") {
                original = records.next().flatMap(spacePath)
            }
            guard let path = spacePath(record.dropFirst(3)) else { continue }
            changes.append(WorkspaceFileChange(path: path, indexStatus: status[0],
                                               worktreeStatus: status[1], originalPath: original))
            if changes.count >= maximumEntries { break }
        }
        return changes.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Appends a pattern matching exactly this file or folder to the Space's `.gitignore`, or to
    /// the repository's `.git/info/exclude`, unless it is already there.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func ignore(_ path: String, isDirectory: Bool, inExclude: Bool, at location: WorkspaceFileLocation) throws {
        defer { forgetRecentResults() }
        try validateRelativePath(path)
        var file = "./.gitignore"
        var pattern = ignorePattern(path, isDirectory: isDirectory)
        if inExclude {
            // Exclude patterns are relative to the repository root, not the Space root.
            let lines = String(decoding: try git(location, ["rev-parse", "--show-prefix", "--git-path", "info/exclude"],
                                                 limit: 8_000), as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard lines.count >= 2, !lines[1].isEmpty else { throw WorkspaceFileError.message("No Git repository") }
            file = lines[1].hasPrefix("/") ? lines[1] : "./" + lines[1]
            pattern = ignorePattern(lines[0] + path, isDirectory: isDirectory)
        }
        _ = try shell("f=\(quote(file)); p=\(quote(pattern)); mkdir -p \"$(dirname \"$f\")\" || exit 1; "
                      + "if [ -f \"$f\" ] && grep -qxF -e \"$p\" \"$f\"; then exit 0; fi; "
                      + "if [ -s \"$f\" ] && [ -n \"$(tail -c 1 \"$f\")\" ]; then printf '\\n' >> \"$f\"; fi; "
                      + "printf '%s\\n' \"$p\" >> \"$f\"", at: location, limit: 4_000)
    }

    /// A gitignore pattern anchored at its file's folder that matches only `path`.
    static func ignorePattern(_ path: String, isDirectory: Bool) -> String {
        var escaped = ""
        for character in path {
            if "\\*?[".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        if isDirectory { return "/" + escaped + "/" }
        // Git drops trailing spaces unless they are escaped.
        let trailing = escaped.reversed().prefix { $0 == " " }.count
        return "/" + escaped.dropLast(trailing) + String(repeating: "\\ ", count: trailing)
    }

    /// A link to the file at the checked-out commit on the hosting site of the upstream remote
    /// (or `origin`, or the only remote).
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func permalink(_ path: String, at location: WorkspaceFileLocation) throws -> URL {
        try validateRelativePath(path)
        let lines = String(decoding: try git(location, ["rev-parse", "HEAD", "--show-prefix"], limit: 8_000), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 2 else { throw WorkspaceFileError.message("No commit checked out") }
        let remotes = String(decoding: (try? git(location, ["remote"], limit: 20_000)) ?? Data(), as: UTF8.self)
            .split(separator: "\n").map(String.init)
        let upstream = (try? git(location, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], limit: 4_000))
            .map { String(decoding: $0, as: UTF8.self) }
            .flatMap { value in remotes.first { value.hasPrefix($0 + "/") } }
        guard let remote = upstream ?? (remotes.contains("origin") ? "origin" : remotes.first) else {
            throw WorkspaceFileError.message("The repository has no remote")
        }
        let remoteURL = String(decoding: try git(location, ["remote", "get-url", remote], limit: 8_000), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = permalinkURL(remote: remoteURL, commit: lines[0], path: lines[1] + path) else {
            throw WorkspaceFileError.message("Unsupported remote URL: \(remoteURL)")
        }
        return url
    }

    /// Maps SSH (`git@host:owner/repo.git`, `ssh://…`) and HTTPS remotes to the hosting site's
    /// blob URL: GitLab and Bitbucket have their own layouts, anything else uses GitHub's.
    static func permalinkURL(remote: String, commit: String, path: String) -> URL? {
        guard commit.count >= 7, commit.allSatisfy(\.isHexDigit) else { return nil }
        var host: String
        var repository: String
        if let components = URLComponents(string: remote), let scheme = components.scheme,
           ["http", "https", "ssh", "git"].contains(scheme), let value = components.host {
            host = value
            repository = components.path
        } else if let colon = remote.firstIndex(of: ":"), !remote.contains("://") {
            host = String(remote[..<colon])
            if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
            repository = String(remote[remote.index(after: colon)...])
        } else {
            return nil
        }
        repository = repository.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if repository.hasSuffix(".git") { repository.removeLast(4) }
        guard !host.isEmpty, repository.contains("/") else { return nil }
        let encodedPath = path.split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/", "?", "#"])) ?? String($0) }
            .joined(separator: "/")
        let layout: String
        if host.contains("gitlab") { layout = "-/blob" }
        else if host.contains("bitbucket") { layout = "src" }
        else if host.contains("codeberg") || host.contains("gitea") { layout = "src/commit" }
        else { layout = "blob" }
        return URL(string: "https://\(host)/\(repository)/\(layout)/\(commit)/\(encodedPath)")
    }

}

/// Shares one load per key between callers that ask at about the same time: a caller waits
/// for a load already running, and reuses a result younger than `maxAge`. A load that
/// `forget()` overtook is returned to its caller but not kept.
final class SharedLoads<Value> {
    private let maxAge: TimeInterval
    private let condition = NSCondition()
    private var results: [String: (time: TimeInterval, value: Value)] = [:]
    private var running: Set<String> = []
    private var generationCount = 0
    private var keyGenerations: [String: Int] = [:]

    init(maxAge: TimeInterval) { self.maxAge = maxAge }

    /// The result of a load of `key` running now, or of one that finished less than `maxAge`
    /// ago, or else of `load`. Without `reusingFinished`, only a load that finishes after this
    /// call is shared: its caller needs results read after it asked.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking, or BlockingWork.run for work on this Mac")
    func value(for key: String, reusingFinished: Bool = true, load: () throws -> Value) throws -> Value {
        condition.lock()
        let asked = ProcessInfo.processInfo.systemUptime
        while running.contains(key) { condition.wait() }
        if let recent = results[key],
           reusingFinished ? ProcessInfo.processInfo.systemUptime - recent.time < maxAge : recent.time >= asked {
            condition.unlock()
            return recent.value
        }
        running.insert(key)
        let startedGeneration = generationCount
        let startedKeyGeneration = keyGenerations[key, default: 0]
        condition.unlock()

        let result = Result { try load() }
        condition.lock()
        running.remove(key)
        if case .success(let value) = result, generationCount == startedGeneration,
           keyGenerations[key, default: 0] == startedKeyGeneration {
            results[key] = (ProcessInfo.processInfo.systemUptime, value)
        }
        condition.broadcast()
        condition.unlock()
        return try result.get()
    }

    func forget() {
        condition.lock()
        results.removeAll()
        generationCount += 1
        condition.unlock()
    }

    func forget(_ key: String) {
        condition.lock()
        results.removeValue(forKey: key)
        keyGenerations[key, default: 0] += 1
        condition.unlock()
    }

    /// Counts `forget()` calls; read before a load whose result is kept with `store`.
    var generation: Int {
        condition.lock()
        defer { condition.unlock() }
        return generationCount
    }

    /// A token for values found outside `value`, such as a root discovered in a batch.
    func generation(for key: String) -> (Int, Int) {
        condition.lock()
        defer { condition.unlock() }
        return (generationCount, keyGenerations[key, default: 0])
    }

    func store(_ value: Value, for key: String, keyGeneration: (Int, Int)) {
        condition.lock()
        if generationCount == keyGeneration.0, keyGenerations[key, default: 0] == keyGeneration.1 {
            results[key] = (ProcessInfo.processInfo.systemUptime, value)
        }
        condition.unlock()
    }

    /// A result younger than `maxAge`, without loading or waiting for a running load.
    func recent(for key: String) -> Value? {
        condition.lock()
        defer { condition.unlock() }
        guard let recent = results[key], ProcessInfo.processInfo.systemUptime - recent.time < maxAge else { return nil }
        return recent.value
    }

    /// Keeps a value found by other work, as if a load had returned it, unless `forget()` ran
    /// since `generation` was read.
    func store(_ value: Value, for key: String, generation: Int) {
        condition.lock()
        if generationCount == generation { results[key] = (ProcessInfo.processInfo.systemUptime, value) }
        condition.unlock()
    }
}
