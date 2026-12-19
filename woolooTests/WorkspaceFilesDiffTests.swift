import XCTest
@testable import wooloo

/// The diff reads of `WorkspaceFiles`: the pinned format, per-file UTF-8, paths, renames and locks.
final class WorkspaceFilesDiffTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
    }

    override func tearDown() {
        sandbox.tearDown()
    }

    // MARK: patchText

    func testPatchTextLeavesValidOutputAlone() {
        let patch = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-é\n+ü\n"
        XCTAssertEqual(WorkspaceFiles.patchText(Data(patch.utf8)), patch)
    }

    func testPatchTextMarksOnlyTheFileThatIsNotUTF8() {
        var data = Data("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n".utf8)
        data.append(Data("diff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n-x\n+caf".utf8))
        data.append(0xE9)
        data.append(Data("\n".utf8))
        let diff = ParsedDiff(WorkspaceFiles.patchText(data))
        XCTAssertEqual(diff.files.map(\.isLossless), [true, false])
        XCTAssertEqual(diff.files[1].hunks[0].lines[1].text, "caf\u{FFFD}")
        XCTAssertFalse(WorkspaceFiles.patchText(data).hasPrefix(ParsedDiff.notUTF8Mark))
    }

    func testPatchTextKeepsBytesBeforeTheFirstFileUnchanged() {
        var data = Data("commit 0123456789abcdef\n".utf8)
        data.append(Data("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n".utf8))
        data.append(Data("diff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n-x\n+".utf8))
        data.append(0xFF)
        data.append(Data("\n".utf8))
        let text = WorkspaceFiles.patchText(data)
        XCTAssertTrue(text.hasPrefix("commit 0123456789abcdef\ndiff --git a/a b/a\n"), text)
    }

    func testPatchTextMarkIsInTheExtendedHeaderOfTheLossyFile() {
        var data = Data("diff --git a/b b/b\nindex 1..2 100644\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n-x\n+".utf8)
        data.append(0xFF)
        data.append(Data("\n".utf8))
        let text = WorkspaceFiles.patchText(data)
        XCTAssertTrue(text.hasPrefix("diff --git a/b b/b\n\(ParsedDiff.notUTF8Mark)\nindex 1..2"), text)
    }

    // MARK: Ignoring whitespace

    private func counts(_ repo: WorkspaceFileLocation, ignoring: Bool) throws -> [String: WorkspaceLineCounts] {
        // The changes the app passes: untracked files are counted from them, not from the numstat against HEAD.
        try WorkspaceFiles.changeLineCounts(at: repo, changes: try WorkspaceFiles.listing(at: repo).changes, ignoresWhitespace: ignoring)
    }

    func testIgnoringWhitespaceHidesTheIndentationAndKeepsTheRealChange() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n  two\nthree\nfour\n"])
        try sandbox.write(["a.txt": "one\ntwo\nTHREE\nfour\n"], in: "repo")
        let plain = try counts(repo, ignoring: false), ignoring = try counts(repo, ignoring: true)
        XCTAssertEqual(plain["a.txt"], WorkspaceLineCounts(additions: 2, deletions: 2))
        XCTAssertEqual(ignoring["a.txt"], WorkspaceLineCounts(additions: 1, deletions: 1))
        let hidden = WhitespaceOnlyChanges(plain: plain, ignoring: ignoring)
        XCTAssertEqual(hidden.total, 1)
        XCTAssertEqual(hidden.summary, "1 whitespace-only change hidden")

        let patch = try XCTUnwrap(WorkspaceFiles.diff("a.txt", options: DiffOptions(ignoresWhitespace: true), at: repo)[.all])
        let file = try XCTUnwrap(ParsedDiff(patch).files.first)
        XCTAssertEqual(file.hunks.flatMap(\.lines).filter { $0.kind != .context }.map(\.text), ["three", "THREE"])
        XCTAssertTrue(file.ignoresWhitespace)
        let normal = try XCTUnwrap(ParsedDiff(try WorkspaceFiles.diff("a.txt", at: repo)[.all] ?? "").files.first)
        XCTAssertFalse(normal.ignoresWhitespace)
        XCTAssertEqual(normal.hunks.flatMap(\.lines).filter { $0.kind != .context }.count, 4)
    }

    func testAFileConvertedFromCRLFToLFChangesOnlyWhitespace() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "x\r\ny\r\nz\r\n"])
        try sandbox.write(["a.txt": "x\ny\nz\n"], in: "repo")
        let plain = try counts(repo, ignoring: false), ignoring = try counts(repo, ignoring: true)
        XCTAssertEqual(plain["a.txt"], WorkspaceLineCounts(additions: 3, deletions: 3))
        let hidden = WhitespaceOnlyChanges(plain: plain, ignoring: ignoring)
        XCTAssertEqual(hidden.byPath["a.txt"], 3)
        XCTAssertTrue(hidden.onlyWhitespace("a.txt"))
    }

    func testIgnoringWhitespaceDoesNotChangeTheCountsOfAnUntrackedFile() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.write(["new.txt": "   \n  x\n\t\n"], in: "repo")
        let plain = try counts(repo, ignoring: false), ignoring = try counts(repo, ignoring: true)
        XCTAssertEqual(plain["new.txt"], WorkspaceLineCounts(additions: 3, deletions: 0))
        XCTAssertEqual(ignoring, plain)
    }

    func testOnlyAReaderThatIgnoredWhitespaceMarksItsPatch() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        XCTAssertFalse(try patch(repo).contains("wooloo-note"))
        let marked = try XCTUnwrap(WorkspaceFiles.diff("a.txt", options: DiffOptions(ignoresWhitespace: true), at: repo)[.all])
        XCTAssertTrue(marked.contains("\n" + ParsedDiff.ignoresWhitespaceMark + "\n"), marked)
        // A commit's diff never runs with -w, so it is never marked.
        let head = try sandbox.sh("git rev-parse HEAD", in: "repo").trimmingCharacters(in: .whitespacesAndNewlines)
        let commit = try WorkspaceFiles.commitDiff(head, path: "a.txt", originalPath: nil, at: repo)
        XCTAssertFalse(commit.contains("wooloo-note"))
    }

    // MARK: Pinned format

    private func patch(_ repo: WorkspaceFileLocation, _ path: String = "a.txt") throws -> String {
        try XCTUnwrap(WorkspaceFiles.diff(path, at: repo)[.all])
    }

    /// Each setting is aimed at what it changes: a blank context line, paths below a subdirectory root, and a
    /// non-ASCII name.
    func testRepositoryConfigCannotChangeThePatch() throws {
        let files = ["sub/a.txt": "1\n2\n\n4\n5\n6\n7\n8\n", "caf\u{00E9}.txt": "x\n"]
        let plain = try sandbox.repository("plain", files: files)
        let hostile = try sandbox.repository("hostile", files: files)
        try sandbox.sh("""
            git config diff.noprefix true
            git config diff.mnemonicPrefix true
            git config diff.relative true
            git config diff.suppressBlankEmpty true
            git config diff.context 0
            git config core.quotePath false
            git config color.ui always
            git config diff.external /usr/bin/false
            """, in: "hostile")
        for name in ["plain", "hostile"] {
            try sandbox.write(["sub/a.txt": "1\n2\n\n4\nFIVE\n6\n7\n8\n", "caf\u{00E9}.txt": "y\n"], in: name)
        }
        // At the repository root: the blank context line keeps its space, and a non-ASCII name is quoted.
        let root = try XCTUnwrap(WorkspaceFiles.diff("sub/a.txt", at: hostile)[.all])
        XCTAssertEqual(root, try XCTUnwrap(WorkspaceFiles.diff("sub/a.txt", at: plain)[.all]))
        XCTAssertTrue(root.contains("\n \n"), "A blank context line is a single space: \(root.debugDescription)")
        let accented = try XCTUnwrap(WorkspaceFiles.diff("caf\u{00E9}.txt", at: hostile)[.all])
        XCTAssertEqual(accented, try XCTUnwrap(WorkspaceFiles.diff("caf\u{00E9}.txt", at: plain)[.all]))
        XCTAssertTrue(accented.contains("\"a/caf\\303\\251.txt\""), accented)
        // From a subdirectory root: `diff.relative` would drop the `sub/` of the header paths.
        let nested = { (name: String) in
            WorkspaceFileLocation(machine: nil, session: "test", workspaceID: name, workspaceLabel: name, root: self.sandbox.path(name + "/sub"))
        }
        let inSub = try XCTUnwrap(WorkspaceFiles.diff("a.txt", at: nested("hostile"))[.all])
        XCTAssertEqual(inSub, try XCTUnwrap(WorkspaceFiles.diff("a.txt", at: nested("plain"))[.all]))
        XCTAssertTrue(inSub.contains("--- a/sub/a.txt"), inSub)
    }

    func testTheIndexLineNamesFullObjectsWhateverTheConfigSays() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.sh("git config core.abbrev 4", in: "repo")
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        let file = try XCTUnwrap(ParsedDiff(try patch(repo)).files.first)
        let line = try XCTUnwrap(HunkSelection.indexLine(of: file.headerRaw))
        XCTAssertEqual(line.old.count, 40, "the old object is named in full")
        XCTAssertEqual(line.new.count, 40, "and so is the work tree's")
    }

    func testContextLinesComeFromTheOptions() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": (1...20).map(String.init).joined(separator: "\n") + "\n"])
        try sandbox.write(["a.txt": (1...20).map { $0 == 10 ? "ten" : String($0) }.joined(separator: "\n") + "\n"], in: "repo")
        let three = try XCTUnwrap(WorkspaceFiles.diff("a.txt", at: repo)[.all])
        let one = try XCTUnwrap(WorkspaceFiles.diff("a.txt", options: DiffOptions(contextLines: 1), at: repo)[.all])
        XCTAssertTrue(three.contains("@@ -7,7 +7,7 @@"), three)
        XCTAssertTrue(one.contains("@@ -9,3 +9,3 @@"), one)
    }

    func testQuotedPathsIncludingANonUTF8NameParseToTheirExactBytes() throws {
        // APFS refuses a file name that is not valid UTF-8, so the names exist only in git's objects: two commits
        // built with plumbing, each tree holding a Latin-1 name and a UTF-8 one with a tab.
        let repo = try sandbox.repository("repo", files: ["plain.txt": "x\n"])
        let utf8Name = "caf\u{00E9} tab\there.txt"
        // A person's own setting must not change what wooloo reads: the pinned command overrides it.
        let hashes = try sandbox.sh("""
            git config core.quotePath false
            one=$(printf 'one\\n' | git hash-object -w --stdin)
            two=$(printf 'two\\n' | git hash-object -w --stdin)
            first=$(printf '100644 blob %s\\tcaf\\351.txt\\000100644 blob %s\\tcaf\\303\\251 tab\\there.txt\\000' "$one" "$one" | git mktree -z)
            second=$(printf '100644 blob %s\\tcaf\\351.txt\\000100644 blob %s\\tcaf\\303\\251 tab\\there.txt\\000' "$two" "$two" | git mktree -z)
            a=$(git -c user.name=t -c user.email=t@t commit-tree "$first" -m a)
            b=$(git -c user.name=t -c user.email=t@t commit-tree "$second" -p "$a" -m b)
            echo "$a $b"
            """, in: "repo").split(whereSeparator: \.isWhitespace).map(String.init)
        let (first, second) = (hashes[0], hashes[1])
        // A name that is valid UTF-8 goes through wooloo's own `commitDiff` and parses back to the String.
        let text = try WorkspaceFiles.commitDiff(second, path: utf8Name, originalPath: nil, at: repo)
        let utf8File = try XCTUnwrap(ParsedDiff(text).files.first { $0.path == utf8Name }, text)
        XCTAssertTrue(utf8File.isLossless)
        // A Latin-1 name can't be a String path, so it is a parser-only check: git writes it in escapes, which
        // parse back to its exact bytes without making the file lossy.
        let raw = try sandbox.sh("git -c core.quotePath=true diff-tree -p -r --no-color \(first) \(second)", in: "repo")
        let latin1 = Data([0x63, 0x61, 0x66, 0xE9, 0x2E, 0x74, 0x78, 0x74])
        XCTAssertTrue(ParsedDiff(raw).files.contains { $0.newPathBytes == latin1 && $0.isLossless }, raw)
    }

    func testAFileThatIsNotUTF8IsShownLossilyWithItsNote() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.sh("printf 'caf\\351\\n' > a.txt", in: "repo")
        let file = try XCTUnwrap(ParsedDiff(try patch(repo)).files.first)
        XCTAssertFalse(file.isLossless)
        XCTAssertEqual(file.note, DiffFile.notUTF8Note)
        XCTAssertEqual(file.hunks[0].lines.last?.text, "caf\u{FFFD}")
    }

    func testCommitDiffMarksALossyFile() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.sh("printf 'caf\\351\\n' > a.txt && git commit -qam latin", in: "repo")
        let hash = try sandbox.sh("git rev-parse HEAD", in: "repo").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = try WorkspaceFiles.commitDiff(hash, path: "a.txt", originalPath: nil, at: repo)
        XCTAssertFalse(ParsedDiff(text).isLossless)
    }

    // MARK: Renames

    func testAStagedRenameWithEditsShowsOnePatchAndItsOriginalSide() throws {
        let repo = try sandbox.repository("repo", files: ["before.txt": "1\n2\n3\n4\n5\n"])
        try sandbox.sh("git mv before.txt after.txt && printf '1\\n2\\nthree\\n4\\n5\\n' > after.txt", in: "repo")
        let patches = try WorkspaceFiles.diff("after.txt", originalPath: "before.txt", at: repo)
        let all = try XCTUnwrap(patches[.all])
        XCTAssertTrue(all.contains("rename from before.txt"), all)
        XCTAssertTrue(all.contains("rename to after.txt"), all)
        let file = try XCTUnwrap(ParsedDiff(all).files.first)
        XCTAssertEqual(file.oldPath, "before.txt")
        XCTAssertEqual(file.newPath, "after.txt")
        let sides = WorkspaceFiles.diffSides("after.txt", originalPath: "before.txt", commit: nil, scope: .all, at: repo)
        XCTAssertEqual(sides.old, "1\n2\n3\n4\n5\n")
        XCTAssertEqual(sides.new, "1\n2\nthree\n4\n5\n")
        let staged = WorkspaceFiles.diffSides("after.txt", originalPath: "before.txt", commit: nil, scope: .staged, at: repo)
        XCTAssertEqual(staged.old, "1\n2\n3\n4\n5\n")
        XCTAssertEqual(staged.new, "1\n2\n3\n4\n5\n")
        let unstaged = WorkspaceFiles.diffSides("after.txt", originalPath: "before.txt", commit: nil, scope: .unstaged, at: repo)
        XCTAssertEqual(unstaged.old, "1\n2\n3\n4\n5\n", "The index holds the file at its new path")
        XCTAssertEqual(unstaged.new, "1\n2\nthree\n4\n5\n")
    }

    // MARK: Locks

    func testADiffReadSucceedsWhileTheIndexIsLocked() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        FileManager.default.createFile(atPath: sandbox.path("repo/.git/index.lock"), contents: Data())
        XCTAssertTrue(try patch(repo).contains("+two"))
    }

    func testARemoteGitReadWithoutOptionalLocksSaysSoInItsCommand() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        try sandbox.write(["bin/ssh": """
            #!/bin/sh
            for command; do :; done
            printf '%s\\n' "$command" >> "\(sandbox.path("commands.log"))"
            exec /bin/sh -c "$command"
            """], in: ".")
        try sandbox.sh("chmod 755 bin/ssh")
        let previous = WorkspaceFiles.sshExecutable
        defer { WorkspaceFiles.sshExecutable = previous }
        WorkspaceFiles.sshExecutable = sandbox.path("bin/ssh")
        let machine = HerdrMachineProfile(id: "dev", label: "Dev", target: "host.test", session: "default", enabled: true)
        let remote = WorkspaceFileLocation(machine: machine, session: "default", workspaceID: "w", workspaceLabel: "repo", root: repo.root)
        let text = try XCTUnwrap(WorkspaceFiles.diff("a.txt", at: remote)[.all])
        XCTAssertTrue(text.contains("+two"), text)
        let log = try String(contentsOfFile: sandbox.path("commands.log"), encoding: .utf8)
        // Each argument is single-quoted, so the command is the word 'diff', not " diff ".
        let diffCommands = log.split(separator: "\n").filter { $0.contains("'diff'") }
        XCTAssertFalse(diffCommands.isEmpty, log)
        for command in diffCommands {
            XCTAssertTrue(command.contains("GIT_OPTIONAL_LOCKS=0"), String(command))
            XCTAssertTrue(command.contains("core.quotePath=true"), String(command))
            XCTAssertTrue(command.contains("--unified=3"), String(command))
        }
    }
}
