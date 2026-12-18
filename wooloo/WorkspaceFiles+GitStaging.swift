import Foundation

/// What a path is in the index: its mode and blob, and the flags that decide what can be done to it.
struct GitIndexEntry: Equatable, Sendable {
    var mode: String
    var blob: String
    /// Added with `git add -N`: the entry is the empty blob and not yet content.
    var intentToAdd = false
}

/// What is on disk at a path of the work tree.
enum GitWorkTreeKind: String, Equatable, Sendable {
    case absent, file, executable, symlink, directory, other
}

/// Why line and hunk actions are not offered for a path, in words for the file header.
struct GitStagingRefusal: Equatable, Sendable {
    let reason: String
}

/// Everything a patch was made from, read in one round trip **before** the diff and kept with it, so
/// that a file that changes in between makes the checks below fail instead of writing a stale result.
struct StagingBase: Equatable, Sendable {
    /// Repository-relative, as in the patch.
    var path: String
    /// The stage-0 entry; nil when the path is not in the index.
    var entry: GitIndexEntry?
    /// The entry's blob bytes; nil when there is no entry or the blob is larger than the limit.
    var indexContent: Data?
    /// The clean hash of the work tree file (`git hash-object -- <path>`); nil when it is not a regular file.
    var workTreeHash: String?
    var workTree: GitWorkTreeKind
    var refusal: GitStagingRefusal?
}

/// The lines of one file's patch to act on.
struct LineSelection {
    var file: DiffFile
    var chosen: Set<DiffLineID>
    /// The patch was cut at the output limit, so its last hunk may be incomplete.
    var patchWasCut = false
}

/// What an undo needs. The core does not undo; #392's undo manager keeps this.
struct StagingResult: Equatable, Sendable {
    /// The index entry before an index action; nil when there was none.
    var previousEntry: GitIndexEntry?
    /// The work tree file before a discard, up to 1 MB; nil above that or when the file was absent.
    var previousContent: Data?
    var newBlob: String?
    /// The raw (`--no-filters`) hash of what a discard wrote, computed on the file just before it replaced the
    /// target, so nothing written afterwards can become the "after" of an undo. Nil for index writes.
    var writtenHash: String? = nil
}

enum GitStagingError: LocalizedError, Equatable {
    case refused(String)
    /// The index or the work tree is not what the patch was made from.
    case changed
    /// `index.lock` stayed taken through every retry.
    case busy

    var errorDescription: String? {
        switch self {
        case .refused(let reason): reason
        case .changed: "The file changed on disk: refresh the diff"
        case .busy: "Git is busy (another git process, maybe an agent). Try again in a moment."
        }
    }
}

extension WorkspaceFiles {
    /// Waits between the attempts to write the index when `index.lock` is taken. Tests widen them.
    static var stagingRetryDelays: [TimeInterval] = [0.2, 0.5, 1]
    /// How long a stage or unstage holds the index lock between its checks and its write. Always 0 in the app; a
    /// test sets it to look at the lock while it is held.
    static var stagingWriteHold: TimeInterval = 0

    /// The largest file line actions work on, in bytes.
    static let stagingByteLimit = 8_000_000

    /// Which patch a line action takes.
    private enum StagingScope {
        /// Index → work tree: stage and discard.
        case unstaged
        /// HEAD → index: unstage.
        case staged
    }

    // MARK: Reading what the patch will be made from

    /// Reads a path's index entry and content, work tree state and the facts that refuse line actions.
    /// One round trip. Call it before the diff and keep the result with the patch.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func stagingBase(for path: String, at location: WorkspaceFileLocation) throws -> StagingBase {
        try validateRelativePath(path)
        let output = try gitScript(stagingBaseScript(for: path), at: location, label: "git staging base", limit: stagingByteLimit + 8_192)
        return try parseStagingBase(output, path: path)
    }

    /// The shell text of `stagingBase`, for callers that read more in the same round trip. It sets `p`, `f` and
    /// `spec`, and ends with the entry's content after a `length` line.
    static func stagingBaseScript(for path: String) -> String {
        """
        p=\(quote(path)); f="./$p"; spec=":(top,literal)$p"
        export GIT_OPTIONAL_LOCKS=0
        if [ -L "$f" ]; then kind=symlink
        elif [ -d "$f" ]; then kind=directory
        elif [ -f "$f" ]; then if [ -x "$f" ]; then kind=executable; else kind=file; fi
        elif [ -e "$f" ]; then kind=other
        else kind=absent; fi
        printf 'kind %s\\n' "$kind"
        filter=$(git check-attr -z filter -- "$p" | tr '\\0' '\\n' | tail -n 1 | tr -d '\\n')
        work=none
        # An LFS file is refused without running its filter, which may not be installed here; any other
        # clean filter that fails is reported as such instead of failing the whole read.
        if [ "$filter" != lfs ]; then
          case "$kind" in file|executable) work=$(git hash-object -- "$f" 2>/dev/null) || work=error;; esac
        fi
        printf 'work-hash %s\\n' "$work"
        git -c core.quotePath=true ls-files -s -- "$spec" | cut -f1 | sed 's/^/entry /'
        if git ls-files -t -- "$spec" | cut -c1 | grep -q S; then echo skip-worktree; fi
        if git status --porcelain=v2 -z --untracked-files=no -- "$spec" | tr '\\0' '\\n' | grep -q '^1 \\.A N'; then echo intent-to-add; fi
        printf 'filter %s\\n' "$filter"
        sha=$(git ls-files -s -- "$spec" | cut -f1 | awk '$3 == 0 { print $2; exit }')
        len=0
        if [ -n "$sha" ]; then
          # A gitlink names a commit of another repository, which this one does not have.
          if size=$(git cat-file -s "$sha" 2>/dev/null); then
            printf 'size %s\\n' "$size"
            if [ "$size" -le \(stagingByteLimit) ]; then len=$size; fi
          else
            sha=
          fi
        fi
        printf 'length %s\\n' "$len"
        if [ "$len" -gt 0 ]; then git cat-file blob "$sha"; fi
        """
    }

    /// The reply of the script of `stagingBase`: header lines up to `length`, then that many bytes.
    static func parseStagingBase(_ output: Data, path: String) throws -> StagingBase {
        var position = output.startIndex
        var fields: [(String, String)] = []
        var length = 0
        while position < output.endIndex {
            guard let newline = output[position...].firstIndex(of: 0x0A) else { break }
            let line = String(decoding: output[position..<newline], as: UTF8.self)
            position = output.index(after: newline)
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]), value = parts.count > 1 ? String(parts[1]) : ""
            if key == "length" { length = Int(value) ?? 0; break }
            fields.append((key, value))
        }
        guard output.distance(from: position, to: output.endIndex) >= length else {
            throw WorkspaceFileError.message("Git returned an incomplete file")
        }
        let content = Data(output[position..<output.index(position, offsetBy: length)])
        func value(_ key: String) -> String? { fields.first { $0.0 == key }?.1 }

        let kind = GitWorkTreeKind(rawValue: value("kind") ?? "") ?? .other
        let entries = fields.filter { $0.0 == "entry" }.map { $0.1.split(separator: " ").map(String.init) }.filter { $0.count == 3 }
        let hash = value("work-hash").flatMap { $0 == "none" || $0 == "error" || $0.isEmpty ? nil : $0 }
        var entry = entries.first { $0[2] == "0" }.map { GitIndexEntry(mode: $0[0], blob: $0[1]) }
        if entry != nil, fields.contains(where: { $0.0 == "intent-to-add" }) { entry?.intentToAdd = true }

        let refusal: GitStagingRefusal?
        if entries.contains(where: { $0[2] != "0" }) { refusal = .init(reason: "Resolve the conflict first") }
        else if entry?.mode == "120000" || kind == .symlink { refusal = .init(reason: "Symlinks change as a whole") }
        else if entry?.mode == "160000" { refusal = .init(reason: "Submodules change as a whole") }
        else if fields.contains(where: { $0.0 == "skip-worktree" }) { refusal = .init(reason: "Not checked out here (sparse checkout)") }
        else if value("filter") == "lfs" { refusal = .init(reason: "Stored with Git LFS") }
        else if value("work-hash") == "error" { refusal = .init(reason: "Git's clean filter failed") }
        else if let size = value("size").flatMap(Int.init), size > stagingByteLimit { refusal = .init(reason: "Too large for line actions") }
        else { refusal = nil }

        return StagingBase(path: path, entry: entry, indexContent: entry == nil ? nil : content, workTreeHash: hash,
                           workTree: kind, refusal: refusal)
    }

    // MARK: Actions

    /// Stages the chosen lines of an **Unstaged** patch (index → work tree).
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func stage(_ selection: LineSelection, base: StagingBase, at location: WorkspaceFileLocation) throws -> StagingResult {
        let (entry, content) = try checkedBase(selection, base, scope: .unstaged, untracked: "Stage the whole file first")
        let result = try selecting(selection, in: content, .forward)
        return try writeIndex(result, removes: result.isEmpty && selection.file.status == "Deleted",
                              entry: entry, base: base, checksWorkTree: true, at: location)
    }

    /// Unstages the chosen lines of a **Staged** patch (HEAD → index).
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func unstage(_ selection: LineSelection, base: StagingBase, at location: WorkspaceFileLocation) throws -> StagingResult {
        let (entry, content) = try checkedBase(selection, base, scope: .staged, untracked: "Unstage the whole file instead")
        let result = try selecting(selection, in: content, .reverse)
        return try writeIndex(result, removes: result.isEmpty && selection.file.status == "Added",
                              entry: entry, base: base, checksWorkTree: false, at: location)
    }

    /// Discards the chosen lines of an **Unstaged** patch from the work tree file.
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func discard(_ selection: LineSelection, base: StagingBase, at location: WorkspaceFileLocation) throws -> StagingResult {
        let (entry, _) = try checkedBase(selection, base, scope: .unstaged, untracked: "Discard the whole file instead")
        // The work tree file's clean form is the base of the reverse selection.
        let marker = "wooloo-end-" + (0..<4).map { _ in String(UInt32.random(in: 0...UInt32.max), radix: 16) }.joined()
        let first = """
        p=\(quote(base.path)); f="./$p"; spec=":(top,literal)$p"
        export GIT_OPTIONAL_LOCKS=0
        now=$(git ls-files -s -- "$spec" | cut -f1)
        raw=none; clean=none; len=0; verdict=ok
        if [ "$now" != \(quote("\(entry.mode) \(entry.blob) 0")) ]; then verdict=index-changed
        elif [ -L "$f" ] || { [ -e "$f" ] && [ ! -f "$f" ]; }; then verdict=special
        elif [ -e "$f" ] && [ ! -w "$f" ]; then verdict=read-only
        elif [ -f "$f" ]; then
          raw=$(git hash-object --no-filters -- "$f") && clean=$(git hash-object -w -- "$f") && len=$(git cat-file -s "$clean") || exit 4
          if [ "$len" -gt \(stagingByteLimit) ]; then verdict=too-large; len=0; fi
        fi
        printf 'raw-hash %s\\nclean-hash %s\\nlength %s\\n' "$raw" "$clean" "$len"
        if [ "$len" -gt 0 ]; then git cat-file blob "$clean"; fi
        printf '\\n%s\\n%s\\n' \(quote(marker)) "$verdict"
        """
        let output = try gitScript(first, at: location, label: "git discard read", limit: stagingByteLimit + 8_192)
        let read = try parseDiscardRead(output, marker: marker)
        switch read.verdict {
        case "ok": break
        case "index-changed": throw GitStagingError.changed
        case "special": throw GitStagingError.refused("Not a regular file")
        case "read-only": throw GitStagingError.refused("The file is read-only")
        default: throw GitStagingError.refused("Too large for line actions")
        }
        let clean = read.content
        guard read.cleanHash == base.workTreeHash || (read.cleanHash == nil && base.workTreeHash == nil) else {
            throw GitStagingError.changed
        }
        let result = try selecting(selection, in: clean, .reverse)
        // Everything gone is a whole-file discard: the Trash and its undo are the review view's.
        guard !result.isEmpty else { throw GitStagingError.refused("Discard the whole file instead") }
        defer { forgetRecentResults(at: location) }

        let second = """
        p=\(quote(base.path)); f="./$p"; spec=":(top,literal)$p"
        token=\(quote(read.rawHash ?? "none")); imode=\(quote(entry.mode))
        new=$(git hash-object -w --stdin --no-filters) || exit 4
        now=$(git ls-files -s -- "$spec" | cut -f1)
        if [ "$now" != \(quote("\(entry.mode) \(entry.blob) 0")) ]; then echo index-changed; exit 0; fi
        # A rename replaces a read-only file without asking, so the person's protection is checked here.
        if [ -e "$f" ] && [ ! -w "$f" ]; then echo read-only; exit 0; fi
        fresh=0
        if [ ! -e "$f" ] && [ ! -L "$f" ]; then fresh=1; mkdir -p "$(dirname "$f")" || exit 5; fi
        tmp=$(mktemp "$(dirname "$f")/.wooloo-discard.XXXXXX") || exit 5
        trap 'rm -f "$tmp"' EXIT
        if [ "$fresh" = 0 ]; then cp -p "$f" "$tmp" || exit 5; fi
        git cat-file --filters --path="$p" "$new" > "$tmp" || exit 6
        if [ "$fresh" = 1 ]; then case "$imode" in 100755) chmod 755 "$tmp";; *) chmod 644 "$tmp";; esac; fi
        if [ "$token" = none ]; then
          if [ -e "$f" ] || [ -L "$f" ]; then echo worktree-changed; exit 0; fi
        else
          cur=$(git hash-object --no-filters -- "$f" 2>/dev/null)
          if [ "$cur" != "$token" ]; then echo worktree-changed; exit 0; fi
        fi
        # What the file will hold, measured on the temporary file: an agent that writes after the rename can
        # never become the "after" an undo checks against.
        after=$(git hash-object --no-filters -- "$tmp") || exit 5
        mv -f "$tmp" "$f" || exit 7
        trap - EXIT
        echo "ok $new $after"
        """
        let answer = try gitScript(second, at: location, label: "git discard", limit: 4_000, input: result)
        let verdict = lastLine(answer)
        let written = verdict.split(separator: " ").map(String.init)
        guard written.count >= 2, written[0] == "ok" else {
            switch verdict {
            case "index-changed", "worktree-changed": throw GitStagingError.changed
            case "read-only": throw GitStagingError.refused("The file is read-only")
            default: throw GitStagingError.refused(verdict)
            }
        }
        return StagingResult(previousEntry: entry, previousContent: clean.count <= 1_000_000 ? clean : nil,
                             newBlob: written[1], writtenHash: written.count > 2 ? written[2] : nil)
    }

    // MARK: Index writes

    /// The seconds to wait between the attempts to take `index.lock`, as the shell script wants them.
    /// Capped at a second: a timeout sends SIGTERM and then SIGKILL two seconds later, and a shell runs its trap
    /// only when the `sleep` it is waiting for ends.
    static func stagingLockDelays() -> [String] {
        (stagingRetryDelays + [0, 0, 0]).prefix(3).map { String(format: "%.3f", min(max($0, 0), 1)) }
    }

    /// The one script that writes the index, shared by every caller so the lock protocol exists once: it
    /// creates `index.lock` itself (`set -C`, retried with `stagingRetryDelays`, then `busy`), runs `checks`
    /// while it holds the lock, copies the index **into the lock** (`cp -p`, which keeps the index's time so
    /// racily clean entries stay visible), runs `update` with `GIT_INDEX_FILE` on that copy, renames the lock
    /// over the index, and prints its verdict only after the lock is let go. `setup` runs before the lock is
    /// taken (variables, objects written to the repository); `checks` and `update` use `say VERDICT` and
    /// `fail MESSAGE CODE`, which release the lock; `result` prints the success line.
    static func lockedIndexScript(setup: String, checks: String, update: String, result: String) -> String {
        let delays = stagingLockDelays()
        return """
        \(setup)
        hold=\(String(format: "%.3f", stagingWriteHold))
        idx=$(git rev-parse --git-path index) || exit 3
        lock="$idx.lock"; held=0; vanished=0
        release() { if [ "$held" = 1 ]; then held=0; rm -f "$lock"; fi; }
        # A verdict is printed after the lock is let go: an echo into a dropped SSH connection raises SIGPIPE, and a
        # shell killed by it may not run its EXIT trap.
        say() { release; echo "$1"; exit 0; }
        fail() { release; printf '%s\\n' "$1" >&2; exit "$2"; }
        trap release EXIT
        trap 'release; exit 1' HUP INT TERM PIPE
        attempt=0
        while :; do
          if ( set -C; : > "$lock" ) 2>/dev/null; then
            held=1; vanished=0
            \(checks)
            [ -f "$idx" ] || say index-changed
            # -p keeps the index's modification time. Git decides which entries are "racily clean" (modified in the
            # same second the index was written) from the time of the file it reads; a copy stamped now would hide
            # them from status and commit.
            cp -p "$idx" "$lock" || fail "Cannot copy the index" 5
            if [ "$hold" != 0.000 ]; then sleep "$hold"; fi
            \(update)
            mv -f "$lock" "$idx" || fail "Cannot replace the index" 5
            held=0
            \(result)
          fi
          if [ ! -e "$lock" ]; then
            # Creating it failed and it is not there: its holder let go at that moment. Try again at once; two
            # such failures in a row are a real error (a read-only .git, a missing folder).
            vanished=$((vanished + 1))
            if [ "$vanished" -ge 2 ]; then fail "Cannot create $lock" 5; fi
            continue
          fi
          vanished=0
          attempt=$((attempt + 1))
          case "$attempt" in 1) pause=\(delays[0]);; 2) pause=\(delays[1]);; 3) pause=\(delays[2]);; *) say busy;; esac
          sleep "$pause"
        done
        """
    }

    /// Writes the new blob (or removes the entry) in one script, holding the index lock the way Git does: the
    /// script creates `index.lock` itself, checks the entry (and, for stage, the work tree file) while it
    /// holds it, copies the index into the lock, lets `update-index` change that copy, and renames it over
    /// the index. Nobody else can write the index between the check and the rename, so an entry another
    /// process changed is never overwritten; a lock held by someone else is retried, and every retry repeats
    /// the checks.
    private static func writeIndex(_ content: Data, removes: Bool, entry: GitIndexEntry, base: StagingBase,
                                   checksWorkTree: Bool, at location: WorkspaceFileLocation) throws -> StagingResult {
        defer { forgetRecentResults(at: location) }
        let work = checksWorkTree ? (base.workTreeHash ?? "none") : ""
        let script = lockedIndexScript(setup: """
        p=\(quote(base.path)); f="./$p"; spec=":(top,literal)$p"
        expect=\(quote("\(entry.mode) \(entry.blob) 0")); mode=\(quote(entry.mode)); work=\(quote(work)); remove=\(removes ? 1 : 0)
        new=
        if [ "$remove" = 0 ]; then new=$(git hash-object -w --stdin --no-filters) || exit 4; fi
        """, checks: """
        now=$(git ls-files -s -- "$spec" | cut -f1)
        if [ "$now" != "$expect" ]; then say index-changed; fi
        if [ -n "$work" ]; then
          if [ "$work" = none ]; then
            if [ -e "$f" ] || [ -L "$f" ]; then say worktree-changed; fi
          else
            cur=$(git hash-object -- "$f" 2>/dev/null)
            if [ "$cur" != "$work" ]; then say worktree-changed; fi
          fi
        fi
        """, update: """
        if [ "$remove" = 1 ]; then err=$(export GIT_INDEX_FILE="$lock"; git update-index --force-remove -- "$p" 2>&1); else err=$(export GIT_INDEX_FILE="$lock"; git update-index --cacheinfo "$mode" "$new" "$p" 2>&1); fi
        rc=$?
        if [ "$rc" -ne 0 ]; then fail "$err" "$rc"; fi
        """, result: """
        echo "ok $new"; exit 0
        """)
        let answer = try gitScript(script, at: location, label: "git stage", limit: 4_000, input: removes ? Data() : content)
        let verdict = lastLine(answer)
        switch verdict {
        case "index-changed", "worktree-changed": throw GitStagingError.changed
        case "busy": throw GitStagingError.busy
        default:
            guard verdict.hasPrefix("ok") else { throw GitStagingError.refused(verdict) }
            return StagingResult(previousEntry: entry, previousContent: nil, newBlob: removes ? nil : String(verdict.dropFirst(3)))
        }
    }

    // MARK: Checks

    /// The base's refusals, the patch's own, and the `index` line against the base.
    private static func checkedBase(_ selection: LineSelection, _ base: StagingBase, scope: StagingScope,
                                    untracked: String) throws -> (GitIndexEntry, Data) {
        // A patch read with `-w` is not a patch of the index (git prints the new side's text as context), so
        // the `index` line cannot vouch for it: the mark the reader wrote is what refuses it.
        if selection.file.ignoresWhitespace { throw GitStagingError.refused(DiffOptions.hunkActionsOffReason) }
        if let refusal = base.refusal { throw GitStagingError.refused(refusal.reason) }
        if selection.patchWasCut { throw GitStagingError.refused("The diff is too large to change by hand") }
        let file = selection.file
        if !file.isLossless { throw GitStagingError.refused(file.note ?? "Not UTF-8") }
        if file.notes.contains(where: { $0.hasPrefix("Binary files") || $0.hasPrefix("GIT binary patch") }) {
            throw GitStagingError.refused("Binary file")
        }
        if file.hunks.isEmpty {
            let changesMode = file.notes.contains { $0.hasPrefix("old mode ") || $0.hasPrefix("new mode ") }
            throw GitStagingError.refused(changesMode ? "Only the whole file can change mode" : "Only the whole file can change")
        }
        guard let entry = base.entry else { throw GitStagingError.refused(untracked) }
        guard let content = base.indexContent else { throw GitStagingError.refused("Too large for line actions") }

        guard let line = HunkSelection.indexLine(of: file.headerRaw) else { throw GitStagingError.changed }
        func zeros(_ name: String) -> Bool { name.allSatisfy { $0 == "0" } }
        switch scope {
        case .unstaged:
            guard line.old == entry.blob || (entry.intentToAdd && zeros(line.old)) else { throw GitStagingError.changed }
            if let work = base.workTreeHash { guard line.new == work else { throw GitStagingError.changed } }
            else { guard zeros(line.new) else { throw GitStagingError.changed } }
        case .staged:
            guard line.new == entry.blob else { throw GitStagingError.changed }
        }
        return (entry, content)
    }

    private static func selecting(_ selection: LineSelection, in base: Data, _ direction: HunkSelection.Direction) throws -> Data {
        do {
            return try HunkSelection.apply(base: base, hunks: selection.file.hunks, chosen: selection.chosen, direction: direction)
        } catch let failure as HunkSelection.Failure {
            switch failure {
            case .baseDiffers: throw GitStagingError.changed
            case .splitsFinalNewline: throw GitStagingError.refused("Select the last line together with the lines after it")
            case .malformedHunk: throw GitStagingError.refused("This diff cannot be changed by hand")
            case .nothingSelected: throw GitStagingError.refused("No lines selected")
            }
        }
    }

    // MARK: Transport

    /// Runs a script from the repository top: locally with the resolved Git (not the `/usr/bin/git`
    /// shim) and `/bin/sh`, remotely as one `sh -c` argument so the login shell does not matter.
    static func gitScript(_ body: String, at location: WorkspaceFileLocation, label: String, limit: Int,
                                  input: Data? = nil) throws -> Data {
        var script = "export GIT_TERMINAL_PROMPT=0\n"
        if location.machine == nil {
            guard let localGit else {
                throw WorkspaceFileError.message("Git is not installed. Install Git to use repository features; terminals and the editor work without it.")
            }
            script += "git() { \(quote(localGit)) \"$@\"; }\n"
        }
        script += "cd \(quote(location.root)) || exit 3\n"
        script += "top=$(git rev-parse --show-toplevel) || exit 3\ncd \"$top\" || exit 3\n"
        script += body
        if let machine = location.machine {
            return try ssh(machine, "sh -c " + quote(script), input: input, limit: limit, timeout: 30, label: label)
        }
        return try run("/bin/sh", ["-c", script], input: input, limit: limit, timeout: 30, label: label)
    }

    static func lastLine(_ output: Data) -> String {
        String(decoding: output, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
    }

    /// The reply of the first discard script: three header lines, `length` bytes of content, a newline,
    /// the marker line and the verdict. The content is read by its length, so nothing inside it can be
    /// taken for the marker or the verdict.
    static func parseDiscardRead(_ output: Data, marker: String) throws -> (rawHash: String?, cleanHash: String?, content: Data, verdict: String) {
        var position = output.startIndex
        var header: [String: String] = [:]
        for _ in 0..<3 {
            guard let newline = output[position...].firstIndex(of: 0x0A) else { throw WorkspaceFileError.message("Git returned an incomplete file") }
            let line = String(decoding: output[position..<newline], as: UTF8.self)
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            header[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
            position = output.index(after: newline)
        }
        guard let length = header["length"].flatMap(Int.init), length >= 0,
              output.distance(from: position, to: output.endIndex) >= length else {
            throw WorkspaceFileError.message("Git returned an incomplete file")
        }
        let end = output.index(position, offsetBy: length)
        let content = Data(output[position..<end])
        let tail = String(decoding: output[end...], as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard tail.count >= 2, tail[0] == marker else { throw WorkspaceFileError.message("Git returned an incomplete file") }
        func hash(_ key: String) -> String? { header[key].flatMap { $0 == "none" || $0.isEmpty ? nil : $0 } }
        return (hash("raw-hash"), hash("clean-hash"), content, tail[1])
    }
}
