import Foundation

/// What a work-tree path is, for the review's actions. A symlink is its link text, never what it points to.
enum GitWorkTreeState: String, Equatable, Sendable {
    case absent, file, executable, symlink, other
}

/// Everything an action needs to know about one path, read in one round trip **before** it writes: the
/// core's `StagingBase` plus the raw state of the work tree file, the HEAD entry and the facts that refuse
/// whole-file actions. It is the token of file-level actions and the "before" of an undo.
struct ReviewPlanRead: Equatable, Sendable {
    var base: StagingBase
    var state: GitWorkTreeState
    /// `wthash` of the path: the bytes' hash with no filters, the link text's for a symlink, `-` for none.
    var rawHash: String
    /// The file's size (the link text's for a symlink); 0 when there is none.
    var size: Int
    /// The raw bytes (the link text for a symlink) when they are within the cap; nil above it.
    var bytes: Data?
    var head: GitIndexEntry?
    /// HEAD has a folder (040000) at this path, which is not an entry to restore.
    var headIsTree = false
    /// For a renamed file: the old name, and the old path's HEAD entry and index entry.
    var originalPath: String?
    var originalHead: GitIndexEntry?
    var originalIndex: GitIndexEntry?
    var hasConflict: Bool
    var skipWorktree: Bool

    var path: String { base.path }
}

/// A change of one path's index entry, written under `index.lock` only if the entry is still `expect`.
struct GitIndexChange: Equatable, Sendable {
    enum Write: Equatable, Sendable {
        /// `update-index --add --cacheinfo`: an entry whose blob is already in the repository (`--add` so a
        /// path that is not in the index can get one, as in the undo of a deletion).
        case entry(mode: String, blob: String)
        /// `update-index --force-remove`.
        case remove
        /// `git add -N`: the file must exist; the entry becomes intent-to-add.
        case intentToAdd
        /// `git add`: the clean filter, the executable bit and symlinks as Git does them. `token` is the work
        /// tree's `wthash` that was reviewed; it is checked under the lock and again after the add.
        case add(token: String)
    }

    var path: String
    /// The entry the index must have now; nil means none.
    var expect: GitIndexEntry?
    var write: Write
    /// A work-tree `wthash` that must hold under the lock too (for a write that does not read the file).
    var workTreeToken: String?
}

extension WorkspaceFiles {
    /// The most bytes of a file that undo keeps for it.
    static let reviewUndoFileCap = 1_000_000

    // MARK: Scripts

    /// The empty blob of both object formats, which an entry that is intent-to-add or an empty staged file has.
    static let emptyBlobs: Set<String> = ["e69de29bb2d1d6434b8b29ae775ad8c2e48c5391", "473a0f4c3be8a93681a267e3b1e9a7dcda1185436fe141f7749120a303721813"]

    /// The plan read: `stagingBaseScript` and, in the same shell, what whole-file actions and undo need. The
    /// extras follow the entry's content, after a blank line and `wooloo-extras`.
    static func reviewPlanScript(path: String, originalPath: String?, cap: Int) -> String {
        let original = originalPath.map { "q=\(quote($0)); qspec=\":(top,literal)$q\"" } ?? "q=; qspec="
        return stagingBaseScript(for: path) + "\n" + workTreeHashFunction + "\n" + """
        \(original)
        printf '\\nwooloo-extras\\n'
        # One read of the file: the hash, the size and the bytes come from one copy of it, so an agent that writes
        # in between cannot make them disagree. A file above the cap is only hashed.
        rkind=none; rlen=0; wsize=0; cpy=
        if [ -L "$f" ]; then
          rkind=symlink; t=$(readlink "$f"); wsize=$(printf %s "$t" | wc -c | tr -d ' ')
          rhash=$(printf '%s\\n' "$t" | git hash-object --stdin)
        elif [ -f "$f" ]; then
          rkind=file; wsize=$(wc -c < "$f" | tr -d ' ')
          if [ "$wsize" -le \(cap) ]; then
            # The copy holds file contents, which are never left on disk: it goes on every way out of the script,
            # signals included (EXIT alone does not run when a signal kills the shell). The base script sets no trap.
            cpy=$(mktemp "${TMPDIR:-/tmp}/wooloo-plan.XXXXXX") || cpy=
            if [ -n "$cpy" ]; then
              trap 'rm -f "$cpy"' EXIT
              trap 'rm -f "$cpy"; exit 1' HUP INT TERM PIPE
              cp "$f" "$cpy" || { rm -f "$cpy"; cpy=; }
            fi
          fi
          if [ -n "$cpy" ]; then
            wsize=$(wc -c < "$cpy" | tr -d ' '); rhash=$(git hash-object --no-filters -- "$cpy")
          else rhash=$(wthash "$f"); fi
        else
          if [ -e "$f" ]; then rkind=other; fi
          rhash=$(wthash "$f")
        fi
        if [ "$wsize" -le \(cap) ] && { [ "$rkind" = symlink ] || [ -n "$cpy" ]; }; then rlen=$wsize; fi
        printf 'raw-hash %s\\nrkind %s\\nwsize %s\\nrlen %s\\n' "$rhash" "$rkind" "$wsize" "$rlen"
        printf 'head %s\\n' "$(git ls-tree -z --full-tree HEAD -- "$p" 2>/dev/null | tr '\\0' '\\n' | cut -f1 | awk '{ print $1, $3 }')"
        if [ -n "$q" ]; then
          printf 'ohead %s\\n' "$(git ls-tree -z --full-tree HEAD -- "$q" 2>/dev/null | tr '\\0' '\\n' | cut -f1 | awk '{ print $1, $3 }')"
          printf 'oindex %s\\n' "$(git ls-files -s -- "$qspec" | cut -f1)"
        fi
        printf 'unmerged %s\\n' "$(git ls-files -u -- "$spec" | wc -l | tr -d ' ')"
        printf 'bytes\\n'
        if [ "$rlen" -gt 0 ]; then
          if [ "$rkind" = symlink ]; then printf %s "$t"; else cat "$cpy"; fi
        fi
        if [ -n "$cpy" ]; then rm -f "$cpy"; fi
        """
    }

    /// The shell for a list of index changes: one `lockedIndexScript`, so they are all written or none, and
    /// the entries as they are in the new index (`entry K <mode> <blob> <stage>`) are printed before `ok`.
    static func reviewIndexScript(_ changes: [GitIndexChange]) -> String {
        var setup = workTreeHashFunction + "\n", checks = "", update = "", result = ""
        for (k, change) in changes.enumerated() {
            let expect = change.expect.map { "\($0.mode) \($0.blob) 0" } ?? ""
            setup += "p\(k)=\(quote(change.path)); f\(k)=\"./$p\(k)\"; spec\(k)=\":(top,literal)$p\(k)\"; expect\(k)=\(quote(expect))\n"
            checks += """
            now=$(git ls-files -s -- "$spec\(k)" | cut -f1)
            if [ "$now" != "$expect\(k)" ]; then say index-changed; fi

            """
            if let entry = change.expect, entry.intentToAdd || emptyBlobs.contains(entry.blob) {
                // An intent-to-add entry and an empty staged file have the same entry; only status tells them apart.
                // `1 .A N...` is the i-t-a record. Once its file is deleted, status says `1 .D N...` with the empty blob
                // on both sides, exactly what a tracked empty file that was deleted looks like: both are "not
                // intent-to-add" here and in `stagingBase`, which agree, so the check cannot tell them apart and
                // does not need to (a test keeps that true). Status runs under our lock, so it must not try to take it.
                checks += """
                ita=0; if GIT_OPTIONAL_LOCKS=0 git status --porcelain=v2 --untracked-files=no -- "$spec\(k)" | grep -q '^1 \\.A N'; then ita=1; fi
                if [ "$ita" != \(entry.intentToAdd ? 1 : 0) ]; then say index-changed; fi

                """
            }
            var token = change.workTreeToken
            if case .add(let reviewed) = change.write { token = reviewed }
            if let token {
                checks += """
                cur=$(wthash "$f\(k)")
                if [ "$cur" != \(quote(token)) ]; then say worktree-changed; fi

                """
            }
            func run(_ command: String) -> String {
                """
                err=$(export GIT_INDEX_FILE="$lock"; \(command) 2>&1); rc=$?
                if [ "$rc" -ne 0 ]; then fail "$err" "$rc"; fi

                """
            }
            switch change.write {
            case .entry(let mode, let blob):
                update += run("git update-index --add --cacheinfo \(quote(mode)) \(quote(blob)) \"$p\(k)\"")
            case .remove:
                update += run("git update-index --force-remove -- \"$p\(k)\"")
            case .intentToAdd:
                update += run("git add -N -- \"$spec\(k)\"")
            case .add(let reviewed):
                if reviewed == "-" {
                    update += run("git update-index --force-remove -- \"$p\(k)\"")
                } else {
                    update += run("git add -- \"$spec\(k)\"")
                    // A file written while `add` read it is not what was reviewed: drop the copy.
                    update += """
                    cur=$(wthash "$f\(k)")
                    if [ "$cur" != \(quote(reviewed)) ]; then say worktree-changed; fi

                    """
                }
            }
            update += "entry\(k)=$(export GIT_INDEX_FILE=\"$lock\"; git ls-files -s -- \"$spec\(k)\" | cut -f1)\n"
            result += "printf 'entry \(k) %s\\n' \"$entry\(k)\"\n"
        }
        result += "echo ok; exit 0"
        return lockedIndexScript(setup: setup, checks: checks, update: update, result: result)
    }

    /// Writes a tracked file's index content to the work tree through the smudge filters, for a whole-file
    /// discard. It checks the index entry and the raw hash of the target, takes the index's mode, prints the
    /// raw hash of what it wrote (measured on the temporary file) and recreates a missing file and folder.
    static func reviewDiscardScript(path: String, entry: GitIndexEntry, token: String) -> String {
        workTreeHashFunction + "\n" + """
        p=\(quote(path)); f="./$p"; spec=":(top,literal)$p"
        token=\(quote(token)); expect=\(quote("\(entry.mode) \(entry.blob) 0")); imode=\(quote(entry.mode)); blob=\(quote(entry.blob))
        export GIT_OPTIONAL_LOCKS=0
        now=$(git ls-files -s -- "$spec" | cut -f1)
        if [ "$now" != "$expect" ]; then echo index-changed; exit 0; fi
        if { [ -d "$f" ] && [ ! -L "$f" ]; } || { [ -e "$f" ] && [ ! -f "$f" ] && [ ! -L "$f" ]; }; then echo special; exit 0; fi
        if [ -f "$f" ] && [ ! -L "$f" ] && [ ! -w "$f" ]; then echo read-only; exit 0; fi
        cur=$(wthash "$f")
        if [ "$cur" != "$token" ]; then echo worktree-changed; exit 0; fi
        dir=$(dirname "$f")
        mkdir -p "$dir" || exit 5
        tmp=$(mktemp "$dir/.wooloo-discard.XXXXXX") || exit 5
        trap 'rm -f "$tmp"' EXIT
        if [ "$imode" = 120000 ]; then
          target=$(git cat-file blob "$blob") || exit 6
          rm -f "$tmp"; ln -s "$target" "$tmp" || exit 5
        else
          if [ -f "$f" ] && [ ! -L "$f" ]; then cp -p "$f" "$tmp" || exit 5; fi
          git cat-file --filters --path="$p" "$blob" > "$tmp" || exit 6
          # A file that is new here, or replaces a symlink, starts at mktemp's 0600 and gets the index's mode.
          if [ ! -f "$f" ] || [ -L "$f" ]; then chmod 644 "$tmp"; fi
          if [ "$(git config --bool core.fileMode)" != false ] || [ ! -f "$f" ] || [ -L "$f" ]; then
            case "$imode" in 100755) chmod +x "$tmp";; *) chmod -x "$tmp";; esac
          fi
        fi
        after=$(wthash "$tmp") || exit 5
        cur=$(wthash "$f")
        if [ "$cur" != "$token" ]; then echo worktree-changed; exit 0; fi
        # `mv` onto a symlink to a directory moves into the directory. The link itself is what is replaced.
        if [ -L "$f" ]; then rm -f "$f" || exit 7; fi
        mv -f "$tmp" "$f" || exit 7
        trap - EXIT
        echo "ok $after"
        """
    }

    /// Writes raw bytes (from stdin) to a work-tree path with no filter, atomically, only if its `wthash` is
    /// `token` just before the rename. The file gets `mode` (100755 or 100644). A
    /// symlink is recreated from the link text on stdin. Prints `ok <wthash of what it wrote>`.
    static func reviewRestoreBytesScript(path: String, token: String, mode: String, symlink: Bool) -> String {
        let write = symlink ? """
        target=$(cat)
        rm -f "$tmp"; ln -s "$target" "$tmp" || exit 5
        """ : """
        cat > "$tmp" || exit 6
        # The recorded mode, whether the target exists or not: the hash does not see the executable bit, so an
        # undo of a mode-only discard (or of one that changed both) must put it back.
        case "$mode" in 100755) chmod 755 "$tmp";; *) chmod 644 "$tmp";; esac
        """
        return workTreeHashFunction + "\n" + """
        p=\(quote(path)); f="./$p"; token=\(quote(token)); mode=\(quote(mode))
        if { [ -d "$f" ] && [ ! -L "$f" ]; } || { [ -e "$f" ] && [ ! -f "$f" ] && [ ! -L "$f" ]; }; then echo special; exit 0; fi
        if [ -f "$f" ] && [ ! -L "$f" ] && [ ! -w "$f" ]; then echo read-only; exit 0; fi
        dir=$(dirname "$f")
        mkdir -p "$dir" || exit 5
        tmp=$(mktemp "$dir/.wooloo-restore.XXXXXX") || exit 5
        trap 'rm -f "$tmp"' EXIT
        \(write)
        after=$(wthash "$tmp") || exit 5
        cur=$(wthash "$f")
        if [ "$cur" != "$token" ]; then echo worktree-changed; exit 0; fi
        # `mv` onto a symlink to a directory moves into the directory. The link itself is what is replaced.
        if [ -L "$f" ]; then rm -f "$f" || exit 7; fi
        mv -f "$tmp" "$f" || exit 7
        trap - EXIT
        echo "ok $after"
        """
    }

    /// Removes a work-tree file only if its `wthash` is `token` (undo of a file a discard recreated).
    static func reviewRemoveScript(path: String, token: String) -> String {
        workTreeHashFunction + "\n" + """
        p=\(quote(path)); f="./$p"; token=\(quote(token))
        cur=$(wthash "$f")
        if [ "$cur" != "$token" ]; then echo worktree-changed; exit 0; fi
        if [ "$token" = - ]; then echo ok; exit 0; fi
        rm -f "$f" || exit 7
        echo ok
        """
    }

    /// Prints `ok` only if the path's `wthash` is `token` (the check before a move to the Trash).
    static func reviewCheckScript(path: String, token: String) -> String {
        workTreeHashFunction + "\n" + """
        p=\(quote(path)); f="./$p"
        cur=$(wthash "$f")
        if [ "$cur" != \(quote(token)) ]; then echo worktree-changed; exit 0; fi
        echo ok
        """
    }

    static func parseReviewPlan(_ output: Data, path: String, originalPath: String? = nil) throws -> ReviewPlanRead {
        let base = try parseStagingBase(output, path: path)
        // Skip the base: header lines to `length`, then that many bytes.
        var position = output.startIndex
        var length = 0
        while position < output.endIndex, let newline = output[position...].firstIndex(of: 0x0A) {
            let line = String(decoding: output[position..<newline], as: UTF8.self)
            position = output.index(after: newline)
            if line.hasPrefix("length ") { length = Int(line.dropFirst(7)) ?? 0; break }
        }
        var extras = output[output.index(position, offsetBy: length)...]
        var fields: [String: String] = [:]
        var bytes = Data()
        var seenMarker = false
        var readingBytes = false
        var wanted = 0
        while !extras.isEmpty {
            guard let newline = extras.firstIndex(of: 0x0A) else { break }
            let line = String(decoding: extras[extras.startIndex..<newline], as: UTF8.self)
            extras = extras[extras.index(after: newline)...]
            if !seenMarker { if line == "wooloo-extras" { seenMarker = true }; continue }
            if line == "bytes" {
                wanted = Int(fields["rlen"] ?? "") ?? 0
                guard extras.count >= wanted else { throw WorkspaceFileError.message("Git returned an incomplete file") }
                bytes = Data(extras.prefix(wanted))
                readingBytes = true
                break
            }
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            fields[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
        }
        guard seenMarker, readingBytes else { throw WorkspaceFileError.message("Git returned an incomplete reply") }
        func entry(_ text: String?) -> GitIndexEntry? {
            let parts = (text ?? "").split(separator: " ").map(String.init)
            return parts.count >= 2 ? GitIndexEntry(mode: parts[0], blob: parts[1]) : nil
        }
        let state: GitWorkTreeState
        switch fields["rkind"] {
        case "symlink": state = .symlink
        case "file": state = base.workTree == .executable ? .executable : .file
        case "other": state = .other
        default: state = .absent
        }
        let size = Int(fields["wsize"] ?? "") ?? 0
        let rlen = Int(fields["rlen"] ?? "") ?? 0
        func tree(_ text: String?) -> Bool { (text ?? "").hasPrefix("040000 ") }
        var oindex = entry(fields["oindex"])
        if oindex != nil, oindex?.mode.isEmpty == true { oindex = nil }
        return ReviewPlanRead(base: base, state: state, rawHash: fields["raw-hash"].flatMap { $0.isEmpty ? nil : $0 } ?? "-",
                              size: size, bytes: rlen == size ? bytes : nil,
                              head: tree(fields["head"]) ? nil : entry(fields["head"]), headIsTree: tree(fields["head"]),
                              originalPath: originalPath, originalHead: tree(fields["ohead"]) ? nil : entry(fields["ohead"]),
                              originalIndex: oindex,
                              hasConflict: (Int(fields["unmerged"] ?? "") ?? 0) > 0,
                              skipWorktree: base.refusal?.reason.hasPrefix("Not checked out") == true)
    }

    /// Why a whole-file action on this path is refused, or nil.
    static func reviewFileRefusal(_ plan: ReviewPlanRead) -> String? {
        if plan.hasConflict { return "Resolve the conflict first" }
        if plan.base.entry?.mode == "160000" || plan.head?.mode == "160000" { return "Submodules change as a whole: use Git in a terminal" }
        if plan.skipWorktree { return "Not checked out here (sparse checkout)" }
        if plan.state == .other { return "Not a regular file" }
        return nil
    }

    /// The verdict of a script as the core's errors.
    static func reviewVerdict(_ answer: Data) throws -> [String] {
        let lines = String(decoding: answer, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        switch lines.last ?? "" {
        case "index-changed", "worktree-changed": throw GitStagingError.changed
        case "busy": throw GitStagingError.busy
        case "read-only": throw GitStagingError.refused("The file is read-only")
        case "special": throw GitStagingError.refused("Not a regular file")
        default: break
        }
        guard let last = lines.last, last == "ok" || last.hasPrefix("ok ") else { throw GitStagingError.refused(lines.last ?? "Git did not answer") }
        return lines
    }

    // MARK: Run

    /// Reads what an action needs about `path` in one round trip. `originalPath` is the old name of a rename.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewPlanRead(for path: String, originalPath: String? = nil, at location: WorkspaceFileLocation) throws -> ReviewPlanRead {
        try validateRelativePath(path)
        if let originalPath { try validateRelativePath(originalPath) }
        let script = reviewPlanScript(path: path, originalPath: originalPath, cap: reviewUndoFileCap)
        let output = try gitScript(script, at: location, label: "git review plan", limit: stagingByteLimit + reviewUndoFileCap + 16_384)
        return try parseReviewPlan(output, path: path, originalPath: originalPath)
    }

    /// Writes all the index changes under one lock, or none. Returns each path's entry as it is in the new
    /// index (an intent-to-add write returns the entry with its flag set).
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewWriteIndex(_ changes: [GitIndexChange], at location: WorkspaceFileLocation) throws -> [GitIndexEntry?] {
        guard !changes.isEmpty else { return [] }
        for change in changes { try validateRelativePath(change.path) }
        defer { forgetRecentResults(at: location) }
        let answer = try gitScript(reviewIndexScript(changes), at: location, label: "git review index", limit: 64_000)
        let lines = try reviewVerdict(answer)
        var entries = [GitIndexEntry?](repeating: nil, count: changes.count)
        for line in lines where line.hasPrefix("entry ") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, let k = Int(parts[1]), k < changes.count else { continue }
            let fields = (parts.count > 2 ? parts[2] : "").split(separator: " ").map(String.init)
            if fields.count == 3 { entries[k] = GitIndexEntry(mode: fields[0], blob: fields[1]) }
            if changes[k].write == .intentToAdd { entries[k]?.intentToAdd = true }
        }
        return entries
    }

    /// Stages a whole file as `git add` would (see `GitIndexChange.Write.add`); returns the entry now in the index.
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewStageFile(_ plan: ReviewPlanRead, at location: WorkspaceFileLocation) throws -> GitIndexEntry? {
        if let refusal = reviewFileRefusal(plan) { throw GitStagingError.refused(refusal) }
        if plan.state == .absent, plan.base.entry == nil { throw GitStagingError.refused("Nothing to stage") }
        let change = GitIndexChange(path: plan.path, expect: plan.base.entry, write: .add(token: plan.rawHash))
        return try reviewWriteIndex([change], at: location).first ?? nil
    }

    /// Unstages a whole file: its HEAD entry returns, or the entry goes when HEAD has none. A rename
    /// (`originalPath` was read into the plan) restores both names together.
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewUnstageFile(_ plan: ReviewPlanRead, at location: WorkspaceFileLocation) throws -> [GitIndexEntry?] {
        if let refusal = reviewFileRefusal(plan) { throw GitStagingError.refused(refusal) }
        if plan.originalHead?.mode == "160000" { throw GitStagingError.refused("Submodules change as a whole: use Git in a terminal") }
        if plan.headIsTree { throw GitStagingError.refused("HEAD has a folder at this path: use Git in a terminal") }
        func write(_ head: GitIndexEntry?) -> GitIndexChange.Write { head.map { .entry(mode: $0.mode, blob: $0.blob) } ?? .remove }
        var changes = [GitIndexChange(path: plan.path, expect: plan.base.entry, write: write(plan.head))]
        if let originalPath = plan.originalPath {
            changes.append(GitIndexChange(path: originalPath, expect: plan.originalIndex, write: write(plan.originalHead)))
        }
        return try reviewWriteIndex(changes, at: location)
    }

    /// Replaces a tracked file in the work tree with its index content (smudged), as `git restore` does;
    /// returns the raw hash of what it wrote. The file may be absent (it is recreated).
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewDiscardFile(_ plan: ReviewPlanRead, at location: WorkspaceFileLocation) throws -> String {
        if let refusal = reviewFileRefusal(plan) { throw GitStagingError.refused(refusal) }
        guard let entry = plan.base.entry, !entry.intentToAdd else { throw GitStagingError.refused("This file is not in the index") }
        defer { forgetRecentResults(at: location) }
        let answer = try gitScript(reviewDiscardScript(path: plan.path, entry: entry, token: plan.rawHash), at: location,
                                   label: "git review discard", limit: 4_000)
        let lines = try reviewVerdict(answer)
        guard let last = lines.last, last.hasPrefix("ok "), last.count > 3 else { throw GitStagingError.refused("Git did not answer") }
        return String(last.dropFirst(3))
    }

    /// Writes raw bytes back (undo and redo of a discard); returns the raw hash of what was written.
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewRestoreBytes(_ bytes: Data, symlink: Bool, mode: String, expecting token: String, path: String,
                                   at location: WorkspaceFileLocation) throws -> String {
        try validateRelativePath(path)
        defer { forgetRecentResults(at: location) }
        let answer = try gitScript(reviewRestoreBytesScript(path: path, token: token, mode: mode, symlink: symlink), at: location,
                                   label: "git review restore", limit: 4_000, input: bytes)
        let lines = try reviewVerdict(answer)
        guard let last = lines.last, last.hasPrefix("ok "), last.count > 3 else { throw GitStagingError.refused("Git did not answer") }
        return String(last.dropFirst(3))
    }

    /// Removes a file only if its raw hash is `token` (undo of a discard that recreated it).
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewRemoveFile(path: String, expecting token: String, at location: WorkspaceFileLocation) throws {
        try validateRelativePath(path)
        defer { forgetRecentResults(at: location) }
        _ = try reviewVerdict(gitScript(reviewRemoveScript(path: path, token: token), at: location, label: "git review remove", limit: 4_000))
    }

    /// Moves a whole untracked (or intent-to-add) file to the Trash if it is still what was reviewed; returns
    /// the Trash item. The Trash is local only.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewTrashFile(path: String, expecting token: String, at location: WorkspaceFileLocation) throws -> WorkspaceTrashedItem {
        try validateRelativePath(path)
        guard location.isLocal else { throw GitStagingError.refused("The Trash is only available on this Mac") }
        _ = try reviewVerdict(gitScript(reviewCheckScript(path: path, token: token), at: location, label: "git review check", limit: 4_000))
        // The check above ran at the top level, where the listed path is; the Trash takes it from there too, not from
        // the Space's folder, where the same words name another file (or none).
        return WorkspaceTrashedItem(path: path, trashPath: try trash(path, at: reviewTopLocation(of: location)))
    }

    /// Puts what `reviewTrashFile` trashed back, at the listed path from the repository's top level.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewRestoreTrashed(_ item: WorkspaceTrashedItem, at location: WorkspaceFileLocation) throws {
        try restore(item.trashPath, to: item.path, at: reviewTopLocation(of: location))
    }

    /// `location` at the repository's top level, for the writes of a listed path. Throws when git cannot say where
    /// that is: a write at a guess could reach another file.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    private static func reviewTopLocation(of location: WorkspaceFileLocation) throws -> WorkspaceFileLocation {
        guard let repository = reviewRepository(of: location) else { throw GitStagingError.refused("Git did not say where the repository is") }
        return repository.topLocation(in: location)
    }
}
