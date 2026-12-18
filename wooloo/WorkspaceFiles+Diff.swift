import Foundation

// Diff reads of the shared WorkspaceFiles facade: patches, their whole-file sides and line counts.
extension WorkspaceFiles {
    /// Config that would change a patch's shape; pinned on every diff command so what the parser reads
    /// does not depend on the person's or the repository's settings.
    static let diffPins = ["-c", "diff.suppressBlankEmpty=false", "-c", "diff.noprefix=false", "-c", "diff.mnemonicPrefix=false",
                           "-c", "diff.relative=false", "-c", "core.quotePath=true"]

    /// A repository diff command with the format pinned: the `-c` pins before the command, and colour,
    /// prefixes, full object names in the `index` line (the staging core checks a patch against the
    /// blobs it was made from, and an abbreviation could not be compared) and `DiffOptions.gitArguments`
    /// (which fixes the context size) after it.
    static func pinnedDiff(_ command: String = "diff", _ arguments: [String], options: DiffOptions = DiffOptions()) -> [String] {
        diffPins + [command, "--no-color", "--full-index", "--src-prefix=a/", "--dst-prefix=b/"] + options.gitArguments + arguments
    }

    /// A numstat command with the config pinned. It has no prefixes or `--unified`, which would make git print the
    /// patch after the counts, and the counts parser reads only the counts. With `ignoresWhitespace` it counts as
    /// `pinnedDiff` does with `-w`, so the two can be compared.
    static func pinnedNumstat(_ arguments: [String], ignoresWhitespace: Bool = false) -> [String] {
        diffPins + ["diff", "--no-color"] + (ignoresWhitespace ? ["-w"] : []) + arguments
    }

    /// A patch as text. Each file is decoded on its own: one that is not valid UTF-8 comes out with
    /// replacement characters, and the line `wooloo-note: not-utf8` is added to its extended header so the
    /// parser can say so. When the command ran with `-w` (`options` is the value that built it, so the mark cannot
    /// drift from the arguments), every file also gets `wooloo-note: ignores-whitespace`: git prints a context line
    /// from the new side when only whitespace differs, so such a patch is not one to stage from. Bytes before the
    /// first `diff --git` line pass through unchanged.
    static func patchText(_ data: Data, options: DiffOptions = DiffOptions()) -> String {
        let marksWhitespace = options.ignoresWhitespace
        if !marksWhitespace, let text = String(data: data, encoding: .utf8) { return text }
        let bytes = [UInt8](data)
        let marker = Array("diff --git ".utf8)
        var starts: [Int] = []
        var index = 0
        while index < bytes.count {
            if bytes[index...].starts(with: marker) { starts.append(index) }
            guard let newline = bytes[index...].firstIndex(of: 10) else { break }
            index = newline + 1
        }
        var result = String(decoding: bytes[..<(starts.first ?? bytes.count)], as: UTF8.self)
        for (offset, start) in starts.enumerated() {
            let end = offset + 1 < starts.count ? starts[offset + 1] : bytes.count
            let file = Data(bytes[start..<end])
            let text = String(data: file, encoding: .utf8)
            if let text, !marksWhitespace {
                result += text
                continue
            }
            let lineEnd = bytes[start..<end].firstIndex(of: 10).map { $0 + 1 } ?? end
            result += String(decoding: bytes[start..<lineEnd], as: UTF8.self)
            if bytes[lineEnd - 1] != 10 { result += "\n" }
            if text == nil { result += ParsedDiff.notUTF8Mark + "\n" }
            if marksWhitespace { result += ParsedDiff.ignoresWhitespaceMark + "\n" }
            result += String(decoding: bytes[lineEnd..<end], as: UTF8.self)
        }
        return result
    }

    /// Net changes against HEAD, plus text files that Git lists as untracked. Read only when
    /// Changes is visible so Files and background status refreshes stay lightweight.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func changeLineCounts(at location: WorkspaceFileLocation, changes: [WorkspaceFileChange],
                                 ignoresWhitespace: Bool = false) throws -> [String: WorkspaceLineCounts] {
        let limit = 4_000_000
        // Whitespace is ignored for tracked files only: an untracked file is read against /dev/null, where every
        // line is an addition and `-w` hides none.
        let options = pinnedNumstat(["--no-ext-diff", "--no-textconv", "--relative", "--ignore-submodules=all", "-M", "--numstat", "-z"],
                                    ignoresWhitespace: ignoresWhitespace)
        let trackedData: Data
        do {
            trackedData = try git(location, options + ["HEAD", "--"], limit: limit, optionalLocks: false)
        } catch {
            if (try? git(location, ["rev-parse", "--verify", "HEAD"], limit: 1_000, optionalLocks: false)) != nil { throw error }
            let emptyTree = String(decoding: try git(location, ["hash-object", "-t", "tree", "/dev/null"], limit: 1_000, optionalLocks: false),
                                   as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            trackedData = try git(location, options + [emptyTree, "--"], limit: limit, optionalLocks: false)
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
        let gitCommand = (location.isLocal ? localGit.map(quote) ?? "git" : "git") + " "
            + pinnedNumstat(["--no-index", "--no-ext-diff", "--no-textconv", "--numstat", "-z"]).map(quote).joined(separator: " ")
        var batches: [GitSection] = []
        var paths: [String] = []
        var size = 0
        func appendBatch() {
            guard !paths.isEmpty else { return }
            let script = "set -- " + paths.joined(separator: " ") + "\n" + #"""
            for path do
                if [ -L "$path" ] || [ -f "$path" ]; then
                    \#(gitCommand) -- /dev/null "$path" 2>/dev/null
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
    /// `.unstaged` are added when the file has both kinds of changes. With the file's `originalPath`
    /// (a rename the Changes listing knows) the patches cover both paths, so a staged rename shows as one.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func diff(_ path: String, originalPath: String? = nil, options: DiffOptions = DiffOptions(),
                     at location: WorkspaceFileLocation) throws -> [WorkspaceDiffScope: String] {
        let target = try literalPathspec(path)
        let targets = try originalPath.map { [try literalPathspec($0), target] } ?? [target]
        let rename = originalPath == nil ? [] : ["-M"]
        func patch(_ args: [String], renames: Bool = false) throws -> String {
            let command = pinnedDiff("diff", args + (renames ? rename : []) + ["--no-ext-diff", "--no-textconv", "--"] + targets,
                                     options: options)
            return patchText(try git(location, command, limit: maximumDiffBytes, optionalLocks: false), options: options)
        }
        let staged = try patch(["--cached"], renames: true)
        let unstaged = try patch([])
        if !staged.isEmpty && !unstaged.isEmpty {
            let hasHead = (try? git(location, ["rev-parse", "--verify", "--quiet", "HEAD"], limit: 1_000, optionalLocks: false)) != nil
            let base = hasHead ? "HEAD" : String(decoding: try git(location, ["hash-object", "-t", "tree", "/dev/null"], limit: 1_000,
                                                                    optionalLocks: false), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return [.all: try patch([base], renames: true), .staged: staged, .unstaged: unstaged]
        }
        if !staged.isEmpty || !unstaged.isEmpty { return [.all: staged + unstaged] }
        if (try? git(location, ["ls-files", "--error-unmatch", "--", target], limit: 1_000, optionalLocks: false)) == nil,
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
        let script = #"/usr/bin/git --no-pager -C "$1" -c diff.suppressBlankEmpty=false -c diff.noprefix=false -c diff.mnemonicPrefix=false -c diff.relative=false -c core.quotePath=true diff --no-index --no-color --src-prefix=a/ --dst-prefix=b/ --unified=3 --no-ext-diff --no-textconv --text -- "$2" "$3"; status=$?; [ "$status" -eq 0 ] || [ "$status" -eq 1 ]"#
        let bytes = try run("/bin/sh", ["-c", script, "sh", root.path, "Disk/" + name, "Buffer/" + name],
                            limit: maximumDiffBytes, label: "compare disk")
        return patchText(bytes)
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
        // A rename the listing knows: the old side is at the old path in HEAD. Unstaged compares the index
        // with the working tree at the new path, so it has no rename.
        case .all: return (blob("HEAD:./\(originalPath ?? path)", at: location), worktree())
        case .staged: return (blob("HEAD:./\(originalPath ?? path)", at: location), blob(":./\(path)", at: location))
        case .unstaged: return (blob(":./\(path)", at: location), worktree())
        }
    }

    static func blob(_ revision: String, at location: WorkspaceFileLocation) -> String? {
        guard let data = try? git(location, ["cat-file", "blob", revision], limit: fileByteLimit(for: revision), optionalLocks: false),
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
        let data = try git(location, pinnedDiff("diff-tree", ["-p", "-r", "--root", "-m", "--first-parent", "-M",
                                                              "--no-commit-id", hash, "--"] + paths),
                           limit: maximumDiffBytes, optionalLocks: false)
        let text = patchText(data)
        return text.isEmpty ? "No textual changes" : text
    }
}
