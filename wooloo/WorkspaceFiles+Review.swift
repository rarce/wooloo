import Foundation

/// The reads behind the Review Changes surface (epic #385, D6 and D7). Every one is a plumbing command, or
/// `status` with `GIT_OPTIONAL_LOCKS=0`, so none writes or locks the index; see the change's design, section 4.
/// Every path given to a command is a literal pathspec from the worktree root.
///
/// A Space can sit in a folder of its repository (`<repo>/app`), and then a command runs there, not at the top.
/// Every path Review lists is relative to the repository top level (`status`, `diff-index` and `diff-files` name
/// it so, whatever the directory), so a read that opens a path itself must start there: a script with
/// `repositoryTop`, a pathspec with `:(top,literal)`, a file read at `reviewTop`. The key's root stays the Space's.
extension WorkspaceFiles {
    /// What a read of a scope found.
    struct ReviewListing: Sendable {
        var entries: [ReviewFileEntry]
        /// Every path `status` named, in any scope: what is still changed somewhere, for pruning viewed marks.
        var statusPaths: Set<String> = []
        /// The hashes known now, for the next read.
        var cache: ReviewHashCache
        /// The work-tree hashes of the extra paths the read was asked for that no entry holds (files with notes on
        /// the file but no change in this scope). Never entries: the list, its counts and the viewed marks do not
        /// see them.
        var extraHashes: [String: String] = [:]
    }

    /// What `reviewWorkTreeFiles` found of one file: the hash it was read at and what it says.
    struct ReviewWorkTreeRead: Sendable {
        let hash: String
        let file: ReviewWorkTreeFile
    }

    /// A plumbing read with the config pinned, as `pinnedDiff` does for `diff`, but without prefixes or
    /// `--unified`, which would make git print the patch after a numstat.
    static func reviewPlumbing(_ name: String, _ arguments: [String]) -> [String] {
        diffPins + [name, "--no-color"] + arguments
    }

    /// The first line of a script that opens paths the listing named: the repository top level, where they are
    /// relative to. At the top it is `cd ./`; outside a repository the command prints nothing and the script
    /// stays where it is.
    static let repositoryTop = #"cd "./$(git rev-parse --show-cdup)" || exit 1"#

    /// The top level of the repository `location` is in and the Space's folder within it (`app/`, empty at the top),
    /// as `git rev-parse --show-toplevel --show-prefix` prints them. Nil when git cannot say.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewTop(of location: WorkspaceFileLocation) -> (toplevel: String, prefix: String)? {
        guard let data = try? git(location, ["rev-parse", "--show-toplevel", "--show-prefix"], limit: 16_000, optionalLocks: false) else { return nil }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 2, !lines[0].isEmpty else { return nil }
        return (lines[0], lines[1])
    }

    /// `location` moved to the repository top level, to read a path the listing named; `location` itself at the top
    /// or when git cannot say.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewTopLocation(of location: WorkspaceFileLocation) -> WorkspaceFileLocation {
        guard let top = reviewTop(of: location), !top.prefix.isEmpty else { return location }
        return WorkspaceFileLocation(machine: location.machine, session: location.session, workspaceID: location.workspaceID,
                                     workspaceLabel: location.workspaceLabel, root: top.toplevel, backend: location.backend)
    }

    /// A patch read with its diff options: the arguments and the decoding take the same `DiffOptions`, so a
    /// patch made with whitespace ignored always carries the mark that stops staging (design 3).
    struct ReviewPatchRead: Sendable {
        let arguments: [String]
        let options: DiffOptions

        init(command: String, arguments: [String], options: DiffOptions) {
            self.options = options
            self.arguments = WorkspaceFiles.pinnedDiff(command, arguments, options: options)
        }

        /// Decodes with the options that built the arguments: a patch read with `-w` is marked in every file.
        func text(_ data: Data) -> String { WorkspaceFiles.patchText(data, options: options) }
    }

    private static func text(_ result: Result<Data, Error>?) -> String? {
        guard case .success(let data)? = result else { return nil }
        let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    // MARK: Revisions

    /// `HEAD`, or the empty tree when the repository has no commit yet.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewHead(at location: WorkspaceFileLocation) throws -> String {
        if (try? git(location, ["rev-parse", "--verify", "--quiet", "HEAD"], limit: 1_000, optionalLocks: false)) != nil { return "HEAD" }
        return try emptyObject("tree", at: location)
    }

    /// The id of the empty tree or blob in this repository's hash format (SHA-1 or SHA-256).
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func emptyObject(_ type: String, at location: WorkspaceFileLocation) throws -> String {
        let arguments = type == "tree" ? ["hash-object", "-t", "tree", "/dev/null"] : ["hash-object", "--stdin"]
        let data = try git(location, arguments, input: type == "tree" ? nil : Data(), limit: 1_000, optionalLocks: false)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The branch the Branch scope compares with: the crew's base, `origin/HEAD`, `init.defaultBranch`, `main`
    /// or `master`, whichever exists first (D6).
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewBranchBase(crewBase: String?, at location: WorkspaceFileLocation) -> ReviewBranchBase {
        let reads = try? gitBatch(location, [
            GitSection(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], limit: 1_000),
            GitSection(["config", "--get", "init.defaultBranch"], limit: 1_000),
        ])
        let origin = text(reads?[0]), configured = text(reads?[1])
        let candidates = [crewBase, origin, configured, "main", "master"].compactMap { $0 }.filter { !$0.isEmpty && !$0.hasPrefix("-") }
        let script = "for c do git rev-parse --verify --quiet \"$c^{commit}\" >/dev/null 2>&1 && printf '%s\\n' \"$c\"; done; exit 0"
        let verify = GitSection([], limit: 8_000, script: "set -- " + candidates.map(quote).joined(separator: " ") + "\n" + script, usesGit: true)
        let found = (try? gitBatch(location, [verify]).first?.get()).map { String(decoding: $0, as: UTF8.self) }
            .map { Set($0.split(separator: "\n").map(String.init)) } ?? []
        return ReviewBranchBase.resolve(crewBase: crewBase, originHead: origin, defaultBranch: configured, exists: found.contains)
    }

    /// The commit the Branch scope starts from, or why there is none.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewMergeBase(of base: String, at location: WorkspaceFileLocation) throws -> String {
        guard !base.hasPrefix("-") else { throw WorkspaceFileError.message(ReviewBranchBase.noBase) }
        let data = try git(location, ["merge-base", base, "HEAD"], limit: 1_000, optionalLocks: false)
        let id = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw WorkspaceFileError.message("\(base) and HEAD have no common ancestor") }
        return id
    }

    // MARK: The list

    private static let chunkBytes = 16_000

    /// Splits `paths` into groups whose quoted size stays below the shell and process argument limits.
    private static func chunks(_ paths: [String]) -> [[String]] {
        var groups: [[String]] = [], current: [String] = [], size = 0
        for path in paths {
            let bytes = quote(path).utf8.count + 1
            if size + bytes > chunkBytes, !current.isEmpty { groups.append(current); current = []; size = 0 }
            current.append(path)
            size += bytes
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// The files of a scope with their counts, HEAD blobs and working-tree hashes. `revision` is `reviewHead`
    /// for Staged and All and the merge base for Branch; `head` is `reviewHead` always. Two batches: what
    /// changed, then what is asked of the changed paths.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewListing(scope: ReviewScope, revision: String, head: String, cache: ReviewHashCache,
                              extraPaths: [String] = [], at location: WorkspaceFileLocation) throws -> ReviewListing {
        let command = scope.command
        let numstatArguments = ["--no-ext-diff", "--no-textconv"] + command.arguments + ["--numstat", "-z"]
            + (scope.needsRevision ? [revision] : []) + ["--"]
        let rawArguments = ["--no-ext-diff", "--no-textconv", "-M", "--raw", "-z"]
        let limit = 8_000_000
        let first = try gitBatch(location, [
            GitSection(["status", "--porcelain=v2", "-z", "--untracked-files=all"], limit: limit),
            GitSection(reviewPlumbing(command.name, numstatArguments), limit: limit),
            GitSection(reviewPlumbing("diff-index", rawArguments + [head, "--"]), limit: limit),
            GitSection(reviewPlumbing("diff-index", rawArguments + ["--cached", head, "--"]), limit: limit),
        ])
        let status = ReviewReadParsing.status(try first[0].get())
        let numstat = ReviewReadParsing.numstat(try first[1].get())
        // The HEAD side of a path is the left oid of either read; a failure of one (an unborn HEAD) leaves the other.
        let raws = ReviewReadParsing.raw((try? first[2].get()) ?? Data()) + ReviewReadParsing.raw((try? first[3].get()) ?? Data())
        let emptyBlob = try emptyObject("blob", at: location)
        let untracked = scope.includesUntracked ? status.filter(\.isUntracked).map(\.path) : []

        // What the second batch asks: counts of untracked files, then hashes, then HEAD blobs of paths no raw read named.
        var sections: [GitSection] = []
        for group in chunks(untracked.filter { (try? validateRelativePath($0)) != nil }) {
            sections.append(untrackedNumstatSection(group))
        }
        let untrackedSections = sections.count
        var assembly = ReviewReadParsing.assemble(scope: scope, status: status, numstat: numstat, untrackedCounts: [:],
                                                  raws: raws, emptyBlob: emptyBlob)
        let signatures = Dictionary(assembly.entries.map { ($0.path, $0.signature) }, uniquingKeysWith: { first, _ in first })
        let toHash = cache.missing(signatures)
        let hashGroups = chunks(toHash)
        sections += hashGroups.map(hashSection)
        // Files that have notes on the file and no entry here: hashed in the same batch, kept apart from the entries.
        let listed = Set(assembly.entries.map(\.path))
        let extra = Set(extraPaths).subtracting(listed).filter { (try? validateRelativePath($0)) != nil }.sorted()
        let extraGroups = chunks(extra)
        sections += extraGroups.map(hashSection)
        let headGroups = chunks(assembly.needsHeadBlob)
        sections += headGroups.map(headBlobSection)
        let second = sections.isEmpty ? [] : try gitBatch(location, sections)

        var counts: [String: ReviewLineCounts] = [:]
        for result in second.prefix(untrackedSections) {
            guard case .success(let data) = result else { continue }
            for entry in ReviewReadParsing.numstat(data) where entry.path.hasPrefix("./") {
                if let value = entry.counts { counts[String(entry.path.dropFirst(2))] = value }
            }
        }
        var cache = cache
        var hashed: [String: String] = [:]
        for result in second.dropFirst(untrackedSections).prefix(hashGroups.count) {
            guard case .success(let data) = result else { continue }
            hashed.merge(parseHashes(data)) { first, _ in first }
        }
        var extraHashes: [String: String] = [:]
        for result in second.dropFirst(untrackedSections + hashGroups.count).prefix(extraGroups.count) {
            guard case .success(let data) = result else { continue }
            extraHashes.merge(parseHashes(data)) { first, _ in first }
        }
        for (path, hash) in hashed { cache.store(hash, for: path, signature: signatures[path] ?? "") }
        // A failed lookup leaves these paths without a HEAD blob, so no key: they show as not viewed.
        var blobs: [String: String] = [:]
        for (group, result) in zip(headGroups, second.suffix(headGroups.count)) {
            guard case .success(let data) = result else { continue }
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            for (path, line) in zip(group.filter { !$0.contains("\n") }, lines) {
                let fields = line.split(separator: " ")
                if fields.last == "missing" { blobs[path] = emptyBlob } else if fields.count == 3 { blobs[path] = String(fields[0]) }
            }
        }
        assembly = ReviewReadParsing.assemble(scope: scope, status: status, numstat: numstat, untrackedCounts: counts,
                                              raws: raws, emptyBlob: emptyBlob)
        let entries = assembly.entries.map { entry -> ReviewFileEntry in
            var entry = entry
            // The hashes were stored under the signature the first assembly made, before an untracked file's counts
            // were known; the entry's own signature has them, so it would never find the hash it was stored under.
            entry.contentHash = cache.hash(for: entry.path, signature: signatures[entry.path] ?? entry.signature) ?? ""
            if entry.headBlob.isEmpty { entry.headBlob = blobs[entry.path] ?? "" }
            return entry
        }
        return ReviewListing(entries: entries, statusPaths: Set(status.map(\.path)), cache: cache, extraHashes: extraHashes)
    }

    /// `hash<TAB>path` lines, as `hashScript` prints them.
    private static func parseHashes(_ data: Data) -> [String: String] {
        var result: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            result[String(line[line.index(after: tab)...])] = String(line[..<tab])
        }
        return result
    }

    /// The text of the files that have notes on the file, up to `maximumFileBytes`, for `asks`: a path and the
    /// content hash the caller knows for it, or nil, in which case it is hashed here first. A hash of `-` is a file
    /// that is gone (no read). The text must be UTF-8 without NUL bytes, else it is unreadable. A path that cannot be
    /// asked about or cannot be read is `unreadable`; nothing is claimed about its lines.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewWorkTreeFiles(_ asks: [(path: String, hash: String?)],
                                    at location: WorkspaceFileLocation) -> [String: ReviewWorkTreeRead] {
        let valid = asks.filter { (try? validateRelativePath($0.path)) != nil }
        var hashes = Dictionary(valid.compactMap { ask in ask.hash.map { (ask.path, $0) } }, uniquingKeysWith: { first, _ in first })
        let unhashed = valid.filter { $0.hash == nil || $0.hash == "" }.map(\.path)
        if !unhashed.isEmpty, let results = try? gitBatch(location, chunks(unhashed).map(hashSection)) {
            for result in results {
                guard case .success(let data) = result else { continue }
                hashes.merge(parseHashes(data)) { _, found in found }
            }
        }
        var found: [String: ReviewWorkTreeRead] = [:]
        // The paths are the listing's: relative to the repository top level, which a Space in a folder of it is not.
        let top = valid.isEmpty ? location : reviewTopLocation(of: location)
        for ask in asks {
            let hash = hashes[ask.path] ?? ""
            guard (try? validateRelativePath(ask.path)) != nil else { found[ask.path] = ReviewWorkTreeRead(hash: hash, file: .unreadable); continue }
            if hash == "-" { found[ask.path] = ReviewWorkTreeRead(hash: hash, file: .missing); continue }
            guard let data = try? readData(ask.path, at: top, limit: maximumFileBytes), !isBinaryData(data) else {
                found[ask.path] = ReviewWorkTreeRead(hash: hash, file: .unreadable)
                continue
            }
            found[ask.path] = ReviewWorkTreeRead(hash: hash,
                                                 file: .lines(ReviewNoteWorkTree.lines(of: String(decoding: data, as: UTF8.self))))
        }
        return found
    }

    /// Numstat of untracked files against /dev/null; each path comes back as `./path`.
    private static func untrackedNumstatSection(_ paths: [String]) -> GitSection {
        let command = (["git"] + reviewPlumbing("diff", ["--no-index", "--no-ext-diff", "--no-textconv", "--numstat", "-z"])).map(quote).joined(separator: " ")
        let header = ["set -- " + paths.map { quote("./" + $0) }.joined(separator: " "), repositoryTop].joined(separator: "\n")
        let script = header + "\n" + """
            for path do
                if [ -L "$path" ] || [ -f "$path" ]; then
                    \(command) -- /dev/null "$path" 2>/dev/null
                fi
            done
            exit 0
            """
        return GitSection([], limit: 4_000_000, script: script, usesGit: true)
    }

    /// A shell function `wthash PATH`: the hash a work-tree path has as raw content, one convention for every
    /// place that hashes one (the review's viewed keys, the actions' plan read, the hash a discard prints, the
    /// guards of undo and redo). A regular file is hashed as its bytes with no filters; a **symlink as its link
    /// text** (`hash-object -- <path>` would follow the link), including readlink's trailing newline, which is
    /// stable and not the blob git stores for it: only equality with an earlier hash matters; an absent path
    /// is `-`. `hashSection` hashes many regular files with one `hash-object --stdin-paths` process, which gives
    /// the same hash as this function for each of them.
    /// A noted file that is a symlink is hashed by its link text but read through the link (`reviewWorkTreeFiles`):
    /// when only the target changes, the hash does not, and the cached text is kept until the link changes (rare).
    static let workTreeHashFunction = #"""
        wthash() {
            if [ -L "$1" ]; then readlink "$1" | git hash-object --stdin
            elif [ -f "$1" ]; then git hash-object --no-filters -- "$1"
            else echo -; fi
        }
        """#

    /// `hash<TAB>path` for each path: the hash of the file's bytes with no filter run (one `--stdin-paths`
    /// process), the hash of the link text for a symlink, `-` for a missing path. A path with a newline gets no
    /// line. `--stdin-paths` stops at the first path that does not exist, which is why only regular files reach it.
    static func hashSection(_ paths: [String]) -> GitSection {
        GitSection([], limit: 4_000_000, script: hashScript(paths), usesGit: true)
    }

    static func hashScript(_ paths: [String]) -> String {
        let header = ["set -- " + paths.map(quote).joined(separator: " "), repositoryTop, workTreeHashFunction].joined(separator: "\n")
        return header + "\n" + #"""
            tmp=$(mktemp -d "${TMPDIR:-/tmp}/wooloo-review.XXXXXX") || exit 1
            trap 'rm -rf "$tmp"' EXIT
            : > "$tmp/list"
            for p do
                case $p in *'
            '*) continue ;; esac
                if [ -L "$p" ]; then
                    h=$(wthash "$p") && printf '%s\t%s\n' "$h" "$p"
                elif [ -f "$p" ]; then
                    printf '%s\n' "$p" >> "$tmp/list"
                else
                    printf '%s\t%s\n' - "$p"
                fi
            done
            if [ -s "$tmp/list" ]; then
                git hash-object --no-filters --stdin-paths < "$tmp/list" > "$tmp/out" && paste "$tmp/out" "$tmp/list"
            fi
            exit 0
            """#
    }

    /// One line per path that has no newline, in order: `<oid> blob <size>` or `HEAD:<path> missing`. Lines are
    /// newline-separated (`-z` needs git 2.38, which older remotes lack). A failure costs only these paths' keys.
    static func headBlobSection(_ paths: [String]) -> GitSection {
        let script = "set -- " + paths.map(quote).joined(separator: " ") + "\n" + #"""
            for p do
                case $p in *'
            '*) continue ;; esac
                printf 'HEAD:%s\n' "$p"
            done | git cat-file --batch-check
            exit 0
            """#
        return GitSection([], limit: 4_000_000, script: script, usesGit: true)
    }

    // MARK: The key of one file (#450)

    /// The key of one file, and whether Review lists the file.
    struct ReviewViewedFileKey: Equatable, Sendable {
        let key: ReviewViewedKey
        /// Review lists the file in some scope: `status` has an entry for it (so not an ignored file, and a new empty
        /// file is listed), and it is not only stat-dirty.
        let isListed: Bool
    }

    /// The viewed key Review computes for `path` of the worktree at `location`, for a caller that has one file: the
    /// editor. It takes the key the way the listing does, in one batch: `hashScript` (the hash of the bytes with no
    /// filter, the link text of a symlink, `-` for a path that is not there), the work tree's and the index's
    /// `diff-index -M --raw` of the whole repository, whose left oid is the path's HEAD blob also for a renamed
    /// file, and, for a path they do not name, `headBlobSection`. The version the editor read is not used: it hashes
    /// what the editor opened, which for a symlink is the target. `path` is relative to `location.root`, as the
    /// listing names it. Nil when a part is unknown: a path with a newline or that does not validate, or a lookup
    /// that failed. `status` (with `GIT_OPTIONAL_LOCKS=0`, as every batch read) says whether the listing has the path at all.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewViewedKey(path: String, at location: WorkspaceFileLocation) throws -> ReviewViewedFileKey? {
        guard !path.contains("\n"), (try? validateRelativePath(path)) != nil else { return nil }
        let head = try reviewHead(at: location)
        let emptyBlob = try emptyObject("blob", at: location)
        let rawArguments = ["--no-ext-diff", "--no-textconv", "-M", "--raw", "-z"]
        let limit = 8_000_000
        let results = try gitBatch(location, [
            hashSection([path]),
            headBlobSection([path]),
            GitSection(reviewPlumbing("diff-index", rawArguments + [head, "--"]), limit: limit),
            GitSection(reviewPlumbing("diff-index", rawArguments + ["--cached", head, "--"]), limit: limit),
            GitSection(["status", "--porcelain=v2", "-z", "--untracked-files=all", "--", ":(top,literal)" + path], limit: limit),
        ])
        guard results.count == 5, case .success(let hashed) = results[0], let hash = parseHashes(hashed)[path], !hash.isEmpty else { return nil }
        let blobLine = (try? results[1].get()).flatMap { String(decoding: $0, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).first }
        return viewedFileKey(root: location.root, path: path, hash: hash, blobLine: blobLine.map(String.init), emptyBlob: emptyBlob,
                             work: ReviewReadParsing.raw((try? results[2].get()) ?? Data()),
                             cached: ReviewReadParsing.raw((try? results[3].get()) ?? Data()),
                             status: ReviewReadParsing.status((try? results[4].get()) ?? Data()))
    }

    /// The pure part of `reviewViewedKey`, with the rules of the listing: a path a `diff-index` names has its left oid as
    /// HEAD blob (the empty blob for a zero one), the work tree's record before the index's; any other path has the
    /// blob `headBlobSection` found, the empty blob when HEAD has none. The file is listed when `status` has an entry
    /// for it, which is the listing's own source (an ignored file has none, a new empty file has), and it is not
    /// only stat-dirty: a tracked file is listed when its content is not its HEAD blob, when the index differs from
    /// HEAD for it (it was staged, also if undone in the file since), or when its mode changed.
    static func viewedFileKey(root: String, path: String, hash: String, blobLine: String?, emptyBlob: String,
                              work: [ReviewReadParsing.RawEntry], cached: [ReviewReadParsing.RawEntry],
                              status: [ReviewReadParsing.StatusEntry]) -> ReviewViewedFileKey? {
        let headBlob: String
        if let raw = (work + cached).first(where: { $0.path == path }) {
            headBlob = ReviewReadParsing.isZero(raw.oldOID) ? emptyBlob : raw.oldOID
        } else {
            let fields = (blobLine ?? "").split(separator: " ")
            if fields.last == "missing" { headBlob = emptyBlob } else if fields.count == 3 { headBlob = String(fields[0]) } else { return nil }
        }
        let staged = cached.contains { $0.path == path || $0.originalPath == path }
        let modeOnly = work.first { $0.path == path }.map { $0.oldMode != $0.newMode } ?? false
        let key = ReviewViewedKey(root: ReviewWorktrees.normalized(root), path: path, headBlob: headBlob, contentHash: hash)
        let known = status.first { $0.path == path }
        let changed = hash != headBlob || staged || modeOnly || known?.originalPath != nil
        return ReviewViewedFileKey(key: key, isListed: known.map { $0.isUntracked || $0.isUnmerged || changed } ?? false)
    }

    // MARK: Patches

    /// The patches of `files`, each read on its own so one that is too large or fails does not take the rest.
    /// A file's patch is read with `options`, and decoded with the same ones (design 3).
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewPatches(_ files: [ReviewFileEntry], scope: ReviewScope, revision: String, options: DiffOptions,
                              at location: WorkspaceFileLocation) throws -> [String: Result<String, Error>] {
        var reads: [ReviewPatchRead?] = []
        var sections: [GitSection] = []
        for file in files {
            guard (try? validateRelativePath(file.path)) != nil else { reads.append(nil); sections.append(GitSection([], limit: 0, script: "exit 1")); continue }
            if file.isUntracked {
                // Not in the index: a patch against /dev/null, which reads no index either.
                reads.append(ReviewPatchRead(command: "diff", arguments: [], options: options))
                sections.append(untrackedPatchSection(file.path, options: options))
                continue
            }
            let command = scope.command
            var targets = [":(top,literal)" + file.path]
            if let original = file.originalPath, (try? validateRelativePath(original)) != nil, scope != .unstaged {
                targets.insert(":(top,literal)" + original, at: 0)
            }
            let read = ReviewPatchRead(command: command.name,
                                       arguments: command.arguments + ["--no-ext-diff", "--no-textconv"] + ["-p"]
                                           + (scope.needsRevision ? [revision] : []) + ["--"] + targets,
                                       options: options)
            reads.append(read)
            sections.append(GitSection(read.arguments, limit: maximumDiffBytes))
        }
        let results = try gitBatch(location, sections)
        var patches: [String: Result<String, Error>] = [:]
        for (index, file) in files.enumerated() {
            guard let read = reads[index] else { patches[file.path] = .failure(WorkspaceFileError.message("Invalid path outside the selected Space")); continue }
            patches[file.path] = results[index].map { read.text($0) }
        }
        return patches
    }

    /// What `-w` hides in the tracked files of a scope, from its plain and its `-w` numstat read together (one
    /// extra numstat, made only while whitespace is ignored). Untracked files are not in either: they are read
    /// against /dev/null, where `-w` hides nothing.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewWhitespaceHidden(scope: ReviewScope, revision: String, at location: WorkspaceFileLocation) throws -> WhitespaceOnlyChanges {
        let command = scope.command
        func section(ignoring: Bool) -> GitSection {
            GitSection(reviewPlumbing(command.name, (ignoring ? ["-w"] : []) + command.arguments
                                      + ["--no-ext-diff", "--no-textconv", "--numstat", "-z"]
                                      + (scope.needsRevision ? [revision] : []) + ["--"]), limit: 4_000_000)
        }
        let results = try gitBatch(location, [section(ignoring: false), section(ignoring: true)])
        return WhitespaceOnlyChanges(plain: parseNumstat(try results[0].get()), ignoring: parseNumstat(try results[1].get()))
    }

    private static func untrackedPatchSection(_ path: String, options: DiffOptions) -> GitSection {
        let command = (["git"] + pinnedDiff("diff", ["--no-index", "--no-ext-diff", "--no-textconv", "--text", "--", "/dev/null", path], options: options))
            .map(quote).joined(separator: " ")
        return GitSection([], limit: maximumDiffBytes, script: "\(repositoryTop)\n\(command); status=$?; [ \"$status\" -eq 0 ] || [ \"$status\" -eq 1 ]", usesGit: true)
    }

    // MARK: Quiet folders

    /// The folders whose churn the review ignores: those Git ignores (listed whole, not their files) and the
    /// untracked folders that hold another repository, such as a crew's worktrees, which Git lists as `folder/`.
    /// Relative to the Space's folder, not to the repository top, on purpose: the events that read them are the watcher's,
    /// which watches the Space's folder and names paths from it (`ReviewLiveUpdates`). Nothing outside it is watched.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewQuietFolders(at location: WorkspaceFileLocation) -> Set<String> {
        let reads = try? gitBatch(location, [
            GitSection(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z", "--", "."], limit: maximumListingBytes),
            GitSection(["ls-files", "--others", "--exclude-standard", "-z", "--", "."], limit: maximumListingBytes),
        ])
        func entries(_ index: Int) -> [String] {
            guard let data = try? reads?[index].get() else { return [] }
            return data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        }
        let ignored = entries(0).filter { $0.hasSuffix("/") }
        let nested = entries(1).filter { $0.hasSuffix("/") }
        return Set((ignored + nested).map { String($0.dropLast()) }.filter { !$0.isEmpty })
    }

    // MARK: The SSH poll

    /// A digest of everything a refresh would read: status, HEAD, the scope's patch and the contents of untracked
    /// files, computed where the repository is, so only a line of text crosses the wire (design 6). It sees an edit
    /// that keeps the line counts, which status and numstat cannot.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewSignature(scope: ReviewScope, revision: String, at location: WorkspaceFileLocation) throws -> String {
        let command = scope.command
        let diff = (["git"] + pinnedDiff(command.name, command.arguments + ["--no-ext-diff", "--no-textconv", "-p"]
                                         + (scope.needsRevision ? [revision] : []) + ["--"])).map(quote).joined(separator: " ")
        var parts = [
            "git rev-parse --git-dir >/dev/null || exit 1",
            "{ git status --porcelain=v2 -z --untracked-files=all",
            "git rev-parse HEAD 2>/dev/null",
            diff,
        ]
        if scope.includesUntracked {
            parts.append(#"git ls-files -o --exclude-standard -z | xargs -0 sh -c 'for f; do cksum < "$f"; done' sh"#)
        }
        let body = parts[1...].joined(separator: "; ") + "; } 2>/dev/null | cksum"
        let script = ["export GIT_OPTIONAL_LOCKS=0", parts[0], repositoryTop, body].joined(separator: "\n")
        let result = try gitBatch(location, [GitSection([], limit: 1_000, script: script, usesGit: true)])
        return String(decoding: try result[0].get(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
