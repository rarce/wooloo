import Foundation

// Diff reads of the shared WorkspaceFiles facade: patches, their whole-file sides and line counts.
extension WorkspaceFiles {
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

    static func blob(_ revision: String, at location: WorkspaceFileLocation) -> String? {
        guard let data = try? git(location, ["cat-file", "blob", revision], limit: fileByteLimit(for: revision)),
              !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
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
}
