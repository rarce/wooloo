import XCTest
@testable import wooloo

/// Stage, unstage and discard of lines against real Git in disposable repositories (`WorkspaceGitSandbox`).
final class GitStagingTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private let lines = ["one", "two", "three", "four", "five", "six", "seven", "eight"]

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        WorkspaceFiles.stagingRetryDelays = [0.05, 0.05, 0.05]
    }

    override func tearDown() {
        WorkspaceFiles.stagingRetryDelays = [0.2, 0.5, 1]
        WorkspaceFiles.stagingWriteHold = 0
        sandbox.tearDown()
    }

    // MARK: Helpers

    private func text(_ lines: [String], eol: String = "\n") -> String { lines.map { $0 + eol }.joined() }

    /// A repository with `a.txt` committed, then edited in two places (lines 2 and 7).
    @discardableResult
    private func editedRepository(_ name: String = "repo", eol: String = "\n", files: [String: String] = [:]) throws -> WorkspaceFileLocation {
        let location = try sandbox.repository(name, files: ["a.txt": text(lines, eol: eol)].merging(files) { $1 })
        try sandbox.write(["a.txt": text(edited, eol: eol)], in: name)
        return location
    }

    private var edited: [String] { var copy = lines; copy[1] = "TWO"; copy[6] = "SEVEN"; return copy }

    @discardableResult
    private func git(_ script: String, in name: String = "repo") throws -> String { try sandbox.sh("git " + script, in: name) }

    /// The patch of one path as the review would read it, with full object names.
    private func patch(_ name: String = "repo", _ path: String = "a.txt", staged: Bool = false) throws -> DiffFile {
        let output = try WorkspaceFiles.run(try XCTUnwrap(WorkspaceFiles.localGit),
            ["-C", sandbox.path(name), "diff", "--full-index", "--no-color"] + (staged ? ["--cached"] : []) + ["--", ":(top,literal)" + path],
            limit: 4_000_000)
        return try XCTUnwrap(ParsedDiff(output).files.first, "no patch for \(path)")
    }

    private func patch(path: String, staged: Bool = false) throws -> DiffFile { try patch("repo", path, staged: staged) }

    /// The changed lines of `file` whose marker and text are listed, such as `-two` and `+TWO`.
    private func pick(_ file: DiffFile, _ wanted: [String], cut: Bool = false) -> LineSelection {
        var chosen = Set<DiffLineID>()
        for hunk in file.hunks {
            for (ordinal, line) in hunk.lines.enumerated() where line.kind != .context {
                if wanted.contains((line.kind == .added ? "+" : "-") + line.text) { chosen.insert(.hunkLine(hunk.id, ordinal: ordinal)) }
            }
        }
        XCTAssertEqual(chosen.count, wanted.count, "every wanted line is in the patch")
        return LineSelection(file: file, chosen: chosen, patchWasCut: cut)
    }

    private func error(_ work: () throws -> Void) -> GitStagingError? {
        do { try work(); return nil } catch { return error as? GitStagingError }
    }

    /// The `+` and `-` lines of a diff, without its file headers.
    private func changedLines(_ diff: String) -> [String] {
        diff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            .filter { ($0.hasPrefix("+") && !$0.hasPrefix("+++")) || ($0.hasPrefix("-") && !$0.hasPrefix("---")) }
    }

    private func staged(_ name: String = "repo") throws -> String { try git("diff --cached", in: name) }
    private func unstaged(_ name: String = "repo") throws -> String { try git("diff", in: name) }

    private func permissions(_ path: String) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? -1
    }

    // MARK: Stage, unstage, discard

    func testStagingOneChangeLeavesTheOtherAndTheWorkTreeAlone() throws {
        let location = try editedRepository()
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let result = try WorkspaceFiles.stage(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        XCTAssertNotNil(result.newBlob)
        XCTAssertTrue(try staged().contains("-two\n+TWO"))
        XCTAssertFalse(try staged().contains("SEVEN"))
        XCTAssertTrue(try unstaged().contains("-seven\n+SEVEN"))
        XCTAssertFalse(try unstaged().contains("TWO"))
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(edited), "the work tree file is not touched")
    }

    func testUnstagingOneChangeKeepsTheOtherStaged() throws {
        let location = try editedRepository()
        try git("add a.txt")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.unstage(pick(try patch(staged: true), ["-seven", "+SEVEN"]), base: base, at: location)
        XCTAssertTrue(try staged().contains("+TWO"))
        XCTAssertFalse(try staged().contains("SEVEN"))
        XCTAssertTrue(try unstaged().contains("+SEVEN"))
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(edited))
    }

    func testDiscardingOneChangeRestoresItInTheWorkTreeOnly() throws {
        let location = try editedRepository()
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let result = try WorkspaceFiles.discard(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        var expected = edited; expected[1] = "two"
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(expected))
        XCTAssertEqual(try staged(), "", "the index is not touched")
        XCTAssertEqual(result.previousContent, Data(text(edited).utf8), "what an undo would restore")
        XCTAssertEqual(try sandbox.sh("ls -A", in: "repo").split(separator: "\n").filter { $0.hasPrefix(".wooloo") }, [], "no temporary file is left")
    }

    func testAPartialStageOfAWholeFileOfChangesMatchesGitsOwnResult() throws {
        let location = try editedRepository()
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()
        try WorkspaceFiles.stage(LineSelection(file: file, chosen: file.hunks.reduce(into: Set()) { $0.formUnion(HunkSelection.changedLines(of: $1)) }),
                                 base: base, at: location)
        XCTAssertEqual(try unstaged(), "", "everything staged leaves nothing unstaged")
        XCTAssertEqual(try git("show :a.txt"), text(edited))
    }

    // MARK: Line endings and filters

    func testAutocrlfStagesCleanLinesAndDiscardsBackToCRLF() throws {
        try sandbox.sh("git init -q -b main repo", in: ".")
        try sandbox.configure("repo")
        try git("config core.autocrlf true")
        try sandbox.write(["a.txt": text(lines, eol: "\r\n")], in: "repo")
        try git("add -A && git commit -q -m Initial")
        try sandbox.write(["a.txt": text(edited, eol: "\r\n")], in: "repo")
        let location = sandbox.location("repo")

        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.stage(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        XCTAssertFalse(try git("show :a.txt").contains("\r"), "the index keeps the clean (LF) form")
        XCTAssertTrue(try staged().contains("-two\n+TWO"))
        XCTAssertFalse(try staged().contains("SEVEN"))
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(edited, eol: "\r\n"))

        let again = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.discard(pick(try patch(), ["-seven", "+SEVEN"]), base: again, at: location)
        var expected = edited; expected[6] = "seven"
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(expected, eol: "\r\n"), "the discarded file is CRLF again, line for line")
        XCTAssertEqual(try unstaged(), "", "and nothing is left unstaged")
    }

    func testAnEolAttributeKeepsTheWorkTreeFormThroughDiscard() throws {
        try sandbox.sh("git init -q -b main repo", in: ".")
        try sandbox.configure("repo")
        try sandbox.write([".gitattributes": "* text eol=crlf\n", "a.txt": text(lines, eol: "\r\n")], in: "repo")
        try git("add -A && git commit -q -m Initial")
        try sandbox.write(["a.txt": text(edited, eol: "\r\n")], in: "repo")
        let location = sandbox.location("repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.discard(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        var expected = edited; expected[1] = "two"
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(expected, eol: "\r\n"))
    }

    func testIdentKeepsTheCleanFormInTheIndexAndExpandsOnDiscard() throws {
        try sandbox.sh("git init -q -b main repo", in: ".")
        try sandbox.configure("repo")
        try sandbox.write([".gitattributes": "a.txt ident\n", "a.txt": "$Id$\n" + text(lines)], in: "repo")
        try git("add -A && git commit -q -m Initial && rm a.txt && git checkout -q a.txt")
        XCTAssertTrue(try sandbox.read("a.txt", in: "repo").hasPrefix("$Id: "), "the checkout expanded the keyword")
        var changed = try sandbox.read("a.txt", in: "repo").replacingOccurrences(of: "\ntwo\n", with: "\nTWO\n")
        changed = changed.replacingOccurrences(of: "\nseven\n", with: "\nSEVEN\n")
        try sandbox.write(["a.txt": changed], in: "repo")
        let location = sandbox.location("repo")

        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.stage(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        XCTAssertTrue(try git("show :a.txt").hasPrefix("$Id$\n"), "the keyword is not expanded in the index")
        XCTAssertFalse(try changedLines(staged()).contains { $0.contains("$Id") }, "the keyword is not part of the change")

        let again = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.discard(pick(try patch(), ["-seven", "+SEVEN"]), base: again, at: location)
        XCTAssertTrue(try sandbox.read("a.txt", in: "repo").hasPrefix("$Id: "), "the work tree form has it expanded")
        XCTAssertFalse(try changedLines(unstaged()).contains { $0.contains("$Id") }, "and Git sees no change from it")
    }

    func testACleanAndSmudgeFilterRoundTrips() throws {
        try sandbox.sh("git init -q -b main repo", in: ".")
        try sandbox.configure("repo")
        try git("config filter.pfx.clean \"sed 's/^> //'\" && git config filter.pfx.smudge \"sed 's/^/> /'\"")
        try sandbox.write([".gitattributes": "*.txt filter=pfx\n", "a.txt": text(lines.map { "> " + $0 })], in: "repo")
        try git("add -A && git commit -q -m Initial")
        try sandbox.write(["a.txt": text(edited.map { "> " + $0 })], in: "repo")
        let location = sandbox.location("repo")

        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.stage(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        XCTAssertEqual(try git("show :a.txt"), text(lines.enumerated().map { $0.offset == 1 ? "TWO" : $0.element }), "the index holds the clean text")

        let again = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.discard(pick(try patch(), ["-seven", "+SEVEN"]), base: again, at: location)
        var expected = edited.map { "> " + $0 }; expected[6] = "> seven"
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(expected))
    }

    // MARK: Modes, new and deleted files

    func testAnExecutableFileKeepsItsModeThroughStageAndDiscard() throws {
        let location = try sandbox.repository("repo", files: ["run.sh": text(lines)])
        try sandbox.sh("chmod 755 run.sh && git add run.sh && git commit -q -m exec", in: "repo")
        try sandbox.write(["run.sh": text(edited)], in: "repo")
        try sandbox.sh("chmod 755 run.sh", in: "repo")

        let base = try WorkspaceFiles.stagingBase(for: "run.sh", at: location)
        try WorkspaceFiles.stage(pick(try patch(path: "run.sh"), ["-two", "+TWO"]), base: base, at: location)
        XCTAssertTrue(try git("ls-files -s run.sh").hasPrefix("100755"))
        let again = try WorkspaceFiles.stagingBase(for: "run.sh", at: location)
        try WorkspaceFiles.discard(pick(try patch(path: "run.sh"), ["-seven", "+SEVEN"]), base: again, at: location)
        XCTAssertEqual(try permissions(sandbox.path("repo/run.sh")), 0o755)
    }

    func testADestinationKeepsItsPermissionsThroughDiscard() throws {
        let location = try editedRepository()
        try sandbox.sh("chmod 600 a.txt", in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.discard(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        XCTAssertEqual(try permissions(sandbox.path("repo/a.txt")), 0o600)
    }

    func testDiscardRefusesAReadOnlyFileAndLeavesItAlone() throws {
        try XCTSkipIf(getuid() == 0, "root can write a read-only file")
        let location = try editedRepository()
        try sandbox.sh("chmod 0444 a.txt", in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        XCTAssertEqual(error { try WorkspaceFiles.discard(pick(try patch(), ["-two", "+TWO"]), base: base, at: location) },
                       .refused("The file is read-only"))
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(edited))
        XCTAssertEqual(try permissions(sandbox.path("repo/a.txt")), 0o444)
        XCTAssertEqual(try sandbox.sh("ls -A", in: "repo").split(separator: "\n").filter { $0.hasPrefix(".wooloo") }, [])
    }

    func testLinesOfAChangeThatAlsoChangesTheModeKeepTheEntrysMode() throws {
        let location = try editedRepository()
        try sandbox.sh("chmod 755 a.txt", in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.stage(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        XCTAssertTrue(try git("ls-files -s a.txt").hasPrefix("100644"), "the mode change stays unstaged")
        XCTAssertTrue(try unstaged().contains("new mode 100755"))
    }

    func testAModeOnlyChangeHasNoLinesToAct() throws {
        let location = try sandbox.repository("repo")
        try sandbox.sh("chmod 755 a.txt", in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()
        XCTAssertEqual(error { try WorkspaceFiles.stage(LineSelection(file: file, chosen: []), base: base, at: location) },
                       .refused("Only the whole file can change mode"))
    }

    func testAnEmptyFileDeletedHasNoLinesAndSaysSo() throws {
        let location = try sandbox.repository("repo", files: ["a.txt": "x\n", "empty.txt": ""])
        try sandbox.sh("rm empty.txt", in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "empty.txt", at: location)
        let file = try patch(path: "empty.txt")
        XCTAssertTrue(file.hunks.isEmpty)
        XCTAssertEqual(error { try WorkspaceFiles.stage(LineSelection(file: file, chosen: []), base: base, at: location) },
                       .refused("Only the whole file can change"))
    }

    func testStagingEveryLineOfADeletedFileRemovesTheEntry() throws {
        let location = try sandbox.repository("repo", files: ["a.txt": "x\n", "b.txt": text(["a", "b", "c"])])
        try sandbox.sh("rm b.txt", in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "b.txt", at: location)
        XCTAssertEqual(base.workTree, .absent)
        let file = try patch(path: "b.txt")
        try WorkspaceFiles.stage(LineSelection(file: file, chosen: HunkSelection.changedLines(of: file.hunks[0])), base: base, at: location)
        XCTAssertEqual(try git("ls-files b.txt"), "")
        XCTAssertTrue(try git("status --porcelain").contains("D  b.txt"))
    }

    func testStagingSomeLinesOfADeletedFileKeepsTheRest() throws {
        let location = try sandbox.repository("repo", files: ["a.txt": "x\n", "b.txt": text(["a", "b", "c"])])
        try sandbox.sh("rm b.txt", in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "b.txt", at: location)
        try WorkspaceFiles.stage(pick(try patch(path: "b.txt"), ["-a"]), base: base, at: location)
        XCTAssertEqual(try git("show :b.txt"), text(["b", "c"]))
    }

    func testUnstagingEveryLineOfANewFileRemovesItFromTheIndexButKeepsTheFile() throws {
        let location = try sandbox.repository("repo")
        try sandbox.write(["new.txt": text(["a", "b", "c"])], in: "repo")
        try git("add new.txt")
        let base = try WorkspaceFiles.stagingBase(for: "new.txt", at: location)
        let file = try patch(path: "new.txt", staged: true)
        try WorkspaceFiles.unstage(LineSelection(file: file, chosen: HunkSelection.changedLines(of: file.hunks[0])), base: base, at: location)
        XCTAssertEqual(try git("ls-files new.txt"), "")
        XCTAssertEqual(try sandbox.read("new.txt", in: "repo"), text(["a", "b", "c"]))
    }

    func testUnstagingSomeLinesOfANewFileKeepsTheRestStaged() throws {
        let location = try sandbox.repository("repo")
        try sandbox.write(["new.txt": text(["a", "b", "c"])], in: "repo")
        try git("add new.txt")
        let base = try WorkspaceFiles.stagingBase(for: "new.txt", at: location)
        try WorkspaceFiles.unstage(pick(try patch(path: "new.txt", staged: true), ["+b"]), base: base, at: location)
        XCTAssertEqual(try git("show :new.txt"), text(["a", "c"]))
    }

    func testIntentToAddIsDetectedAndLosesItsMarkWhenLinesAreStaged() throws {
        let location = try sandbox.repository("repo")
        try sandbox.write(["ita.txt": text(["a", "b", "c"]), "ita2.txt": text(["x", "y", "z"])], in: "repo")
        try git("add -N ita.txt ita2.txt")
        let base = try WorkspaceFiles.stagingBase(for: "ita.txt", at: location)
        XCTAssertEqual(base.entry?.intentToAdd, true)
        XCTAssertEqual(base.indexContent, Data(), "its base is the empty blob")
        XCTAssertNil(base.refusal)

        try WorkspaceFiles.stage(pick(try patch(path: "ita.txt"), ["+b"]), base: base, at: location)
        XCTAssertEqual(try git("show :ita.txt"), text(["b"]))
        let after = try WorkspaceFiles.stagingBase(for: "ita.txt", at: location)
        XCTAssertEqual(after.entry?.intentToAdd, false, "a normal entry now")
        XCTAssertTrue(try git("status --porcelain").contains("AM ita.txt"))

        // One line of the other intent-to-add file is discarded; the file stays marked.
        let other = try WorkspaceFiles.stagingBase(for: "ita2.txt", at: location)
        try WorkspaceFiles.discard(pick(try patch(path: "ita2.txt"), ["+y"]), base: other, at: location)
        XCTAssertEqual(try sandbox.read("ita2.txt", in: "repo"), text(["x", "z"]))
        XCTAssertEqual(try WorkspaceFiles.stagingBase(for: "ita2.txt", at: location).entry?.intentToAdd, true)
    }

    // MARK: Untracked files

    func testUntrackedFilesAreNotStagedByLinesButWholeFileStageStillWorks() throws {
        try sandbox.sh("git init -q -b main repo", in: ".")
        try sandbox.configure("repo")
        try git("config core.autocrlf true")
        try sandbox.write(["a.txt": "one\n"], in: "repo")
        try git("add -A && git commit -q -m Initial")
        try sandbox.write(["crlf.txt": text(["a", "b"], eol: "\r\n")], in: "repo")
        try Data([0x63, 0xE9, 0x0A, 0x64, 0x0A]).write(to: URL(fileURLWithPath: sandbox.path("repo/latin1.txt")))
        let location = sandbox.location("repo")

        for path in ["crlf.txt", "latin1.txt"] {
            let base = try WorkspaceFiles.stagingBase(for: path, at: location)
            XCTAssertNil(base.entry)
            let output = try sandbox.sh("git diff --no-index --full-index --no-color -- /dev/null \(path) || true", in: "repo")
            let file = try XCTUnwrap(ParsedDiff(Data(output.utf8)).files.first)
            let selection = LineSelection(file: file, chosen: file.hunks.first.map(HunkSelection.changedLines) ?? [])
            let refused = error { try WorkspaceFiles.stage(selection, base: base, at: location) }
            guard case .refused? = refused else { return XCTFail("\(path): \(String(describing: refused))") }
            if path == "crlf.txt" { XCTAssertEqual(refused, .refused("Stage the whole file first")) }
            XCTAssertEqual(error { try WorkspaceFiles.discard(selection, base: base, at: location) } != nil, true)
            try WorkspaceFiles.stage(path, at: location)
            XCTAssertNotEqual(try git("ls-files -s \(path)"), "", "\(path) is staged as a whole")
        }
        XCTAssertFalse(try git("show :crlf.txt").contains("\r"), "the whole-file stage applied the filters")
    }

    // MARK: Where the Space root is

    func testASpaceRootBelowTheRepositoryTopStillStagesUnstagesAndDiscards() throws {
        try sandbox.repository("sp", files: ["sub/a.txt": text(lines), "other/b.txt": text(lines)])
        try sandbox.write(["sub/a.txt": text(edited), "other/b.txt": text(edited)], in: "sp")
        let location = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "sp", workspaceLabel: "sp", root: sandbox.path("sp/sub"))

        for path in ["sub/a.txt", "other/b.txt"] {
            let base = try WorkspaceFiles.stagingBase(for: path, at: location)
            XCTAssertNotNil(base.entry, path)
            try WorkspaceFiles.stage(pick(try patch("sp", path), ["-two", "+TWO"]), base: base, at: location)
            XCTAssertTrue(try git("diff --cached -- \(path)", in: "sp").contains("+TWO"), path)

            let stagedBase = try WorkspaceFiles.stagingBase(for: path, at: location)
            try WorkspaceFiles.unstage(pick(try patch("sp", path, staged: true), ["-two", "+TWO"]), base: stagedBase, at: location)
            XCTAssertEqual(try git("diff --cached -- \(path)", in: "sp"), "", path)

            let again = try WorkspaceFiles.stagingBase(for: path, at: location)
            try WorkspaceFiles.discard(pick(try patch("sp", path), ["-seven", "+SEVEN"]), base: again, at: location)
            XCTAssertFalse(try sandbox.read(path, in: "sp").contains("SEVEN"), path)
            XCTAssertTrue(try sandbox.read(path, in: "sp").contains("TWO"), path)
        }
    }

    // MARK: Refusals

    private func refusal(_ name: String, _ path: String, at location: WorkspaceFileLocation) throws -> String? {
        try WorkspaceFiles.stagingBase(for: path, at: location).refusal?.reason
    }

    func testPathsGitCannotChangeByLinesAreRefusedWithAReason() throws {
        let location = try sandbox.repository("repo", files: ["a.txt": text(lines), "big.dat": "data\n", ".gitattributes": "*.dat filter=lfs\n"])
        // A symlink and a gitlink.
        try sandbox.sh("ln -s a.txt link && git init -q nested && cd nested && git config user.name t && git config user.email t@e.test && git commit -q --allow-empty -m n && cd .. && git add link nested && git commit -q -m more", in: "repo")
        XCTAssertEqual(try refusal("repo", "link", at: location), "Symlinks change as a whole")
        XCTAssertEqual(try refusal("repo", "nested", at: location), "Submodules change as a whole")
        XCTAssertEqual(try refusal("repo", "big.dat", at: location), "Stored with Git LFS")
        XCTAssertNil(try refusal("repo", "a.txt", at: location))
        // Skip-worktree, as a sparse checkout sets it.
        try git("update-index --skip-worktree a.txt")
        XCTAssertEqual(try refusal("repo", "a.txt", at: location), "Not checked out here (sparse checkout)")
    }

    func testALargeFileStoredWithLFSIsRefusedEvenWhenGitLFSIsMissing() throws {
        let location = try sandbox.repository("repo", files: ["big.dat": "data\n"])
        // `git-lfs` is not installed here, and its required filter would fail if anything ran it.
        try sandbox.write([".gitattributes": "*.dat filter=lfs\n"], in: "repo")
        try git("config filter.lfs.required true && git config filter.lfs.clean 'git-lfs clean -- %f'")
        try sandbox.write(["big.dat": "data2\n"], in: "repo")
        XCTAssertEqual(try refusal("repo", "big.dat", at: location), "Stored with Git LFS")
    }

    func testACleanFilterThatFailsIsReportedNotThrown() throws {
        let location = try sandbox.repository("repo", files: ["a.txt": text(lines)])
        try sandbox.write([".gitattributes": "*.txt filter=broken\n"], in: "repo")
        try git("config filter.broken.required true && git config filter.broken.clean false")
        try sandbox.write(["a.txt": text(edited)], in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        XCTAssertEqual(base.refusal?.reason, "Git's clean filter failed")
        XCTAssertNil(base.workTreeHash)
    }

    func testAnUnmergedPathIsRefused() throws {
        let location = try sandbox.repository("repo", files: ["a.txt": text(lines)])
        try git("checkout -q -b side && sed -i.bak 's/two/side/' a.txt && rm a.txt.bak && git commit -q -am side && git checkout -q main && sed -i.bak 's/two/main/' a.txt && rm a.txt.bak && git commit -q -am main && (git merge side >/dev/null 2>&1 || true)")
        XCTAssertEqual(try refusal("repo", "a.txt", at: location), "Resolve the conflict first")
    }

    func testBinaryNonUTF8TruncatedAndWrongScopePatchesAreRefused() throws {
        let location = try sandbox.repository("repo", files: ["a.txt": text(lines), "latin.txt": "caf\u{E9}\n"])
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x62, 0x0A]).write(to: URL(fileURLWithPath: sandbox.path("repo/latin.txt")))
        try Data([0x00, 0x01, 0x02, 0x00]).write(to: URL(fileURLWithPath: sandbox.path("repo/bin.dat")))
        try git("add bin.dat && git commit -q -m bin")
        try Data([0x00, 0x01, 0x03, 0x00]).write(to: URL(fileURLWithPath: sandbox.path("repo/bin.dat")))
        try sandbox.write(["a.txt": text(edited)], in: "repo")

        let binary = try patch(path: "bin.dat")
        XCTAssertEqual(error { try WorkspaceFiles.stage(LineSelection(file: binary, chosen: []), base: try WorkspaceFiles.stagingBase(for: "bin.dat", at: location), at: location) },
                       .refused("Binary file"))
        let latin = try patch(path: "latin.txt")
        XCTAssertFalse(latin.isLossless)
        let latinBase = try WorkspaceFiles.stagingBase(for: "latin.txt", at: location)
        XCTAssertEqual(error { try WorkspaceFiles.stage(LineSelection(file: latin, chosen: HunkSelection.changedLines(of: latin.hunks[0])), base: latinBase, at: location) },
                       .refused(DiffFile.notUTF8Note))
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        XCTAssertEqual(error { try WorkspaceFiles.stage(pick(try patch(), ["-two", "+TWO"], cut: true), base: base, at: location) },
                       .refused("The diff is too large to change by hand"))
        // A Staged patch given to stage, and an Unstaged one given to unstage.
        try git("add a.txt")
        let stagedBase = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        XCTAssertEqual(error { try WorkspaceFiles.stage(pick(try patch(staged: true), ["-two", "+TWO"]), base: stagedBase, at: location) }, .changed)
        try sandbox.write(["a.txt": text(edited) + "more\n"], in: "repo")
        XCTAssertEqual(error { try WorkspaceFiles.unstage(pick(try patch(), ["+more"]), base: try WorkspaceFiles.stagingBase(for: "a.txt", at: location), at: location) }, .changed)
    }

    func testAFileThatChangedAfterTheBaseOrBeforeThePatchIsRefusedAndNothingIsWritten() throws {
        let location = try editedRepository()
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()

        // The work tree changes after the base was read, in a line outside the hunks' text.
        try sandbox.write(["a.txt": text(edited) + "late\n"], in: "repo")
        XCTAssertEqual(error { try WorkspaceFiles.stage(pick(file, ["-two", "+TWO"]), base: base, at: location) }, .changed)
        XCTAssertEqual(try staged(), "")

        // The index changes after the base was read.
        try sandbox.write(["a.txt": text(edited)], in: "repo")
        let fresh = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let freshPatch = try patch()
        try git("add a.txt")
        XCTAssertEqual(error { try WorkspaceFiles.stage(pick(freshPatch, ["-two", "+TWO"]), base: fresh, at: location) }, .changed)

        // The patch was made before the work tree changed: its `index` line no longer names the base.
        try git("reset -q")
        let newest = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try sandbox.write(["a.txt": text(edited).replacingOccurrences(of: "three", with: "3")], in: "repo")
        let after = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        XCTAssertEqual(error { try WorkspaceFiles.stage(pick(freshPatch, ["-two", "+TWO"]), base: after, at: location) }, .changed)
        _ = newest
        XCTAssertEqual(try staged(), "")
    }

    func testAPatchMadeBeforeTheIndexChangedIsRefusedEvenWhenItsLinesStillMatch() throws {
        let long = (1...30).map { "line \($0)" }
        let location = try sandbox.repository("repo", files: ["a.txt": text(long)])
        var mine = long; mine[1] = "mine"
        try sandbox.write(["a.txt": text(mine)], in: "repo")
        let before = try patch()
        // Another process stages a change far from this hunk, then the person's file is as it was.
        var theirs = mine; theirs[24] = "theirs"
        try sandbox.write(["a.txt": text(theirs)], in: "repo")
        try git("add a.txt")
        try sandbox.write(["a.txt": text(mine)], in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        XCTAssertEqual(error { try WorkspaceFiles.stage(pick(before, ["-line 2", "+mine"]), base: base, at: location) }, .changed,
                       "the hunk's lines still match, but its `index` line names the old blob")
        XCTAssertEqual(try git("show :a.txt"), text(theirs), "the index is as the other process left it")
    }

    // MARK: index.lock

    func testALockThatStaysTakenEndsInBusyAndWritesNothing() throws {
        let location = try editedRepository()
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()
        try sandbox.sh("touch .git/index.lock", in: "repo")
        XCTAssertEqual(error { try WorkspaceFiles.stage(pick(file, ["-two", "+TWO"]), base: base, at: location) }, .busy)
        try sandbox.sh("rm .git/index.lock", in: "repo")
        XCTAssertEqual(try staged(), "")
        try WorkspaceFiles.stage(pick(file, ["-two", "+TWO"]), base: base, at: location)
        XCTAssertTrue(try staged().contains("+TWO"), "and it works once the lock is gone")
    }

    func testALockReleasedWhileWaitingLetsTheStageThrough() throws {
        WorkspaceFiles.stagingRetryDelays = [0.4, 0.4, 0.4]
        let location = try editedRepository()
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()
        try sandbox.sh("touch .git/index.lock", in: "repo")
        let release = DispatchWorkItem { _ = try? self.sandbox.sh("rm .git/index.lock", in: "repo") }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15, execute: release)
        try WorkspaceFiles.stage(pick(file, ["-two", "+TWO"]), base: base, at: location)
        XCTAssertTrue(try staged().contains("+TWO"))
        XCTAssertFalse(try staged().contains("SEVEN"))
    }

    func testAnEntryChangedByTheLockHolderIsNotOverwrittenByTheRetry() throws {
        WorkspaceFiles.stagingRetryDelays = [0.4, 0.4, 0.4]
        let location = try editedRepository()
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()
        // The other process's result: the whole file staged, in an index file of its own.
        // Written explicitly: `git add` on a copy of the index trusts the cached file stats, and a file edited in the
        // same timestamp tick as the index (a loaded machine) would stay as it was.
        try sandbox.sh("cp .git/index ../other-index && GIT_INDEX_FILE=../other-index git update-index --cacheinfo 100644,$(git hash-object -w a.txt),a.txt", in: "repo")
        XCTAssertEqual(try sandbox.sh("GIT_INDEX_FILE=../other-index git show :a.txt", in: "repo"), text(edited), "the other writer's index holds the whole file")
        try sandbox.sh("touch .git/index.lock", in: "repo")
        // It releases the lock the way Git does: the new index is written into index.lock and renamed over index.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
            _ = try? self.sandbox.sh("cp ../other-index .git/index.lock && mv .git/index.lock .git/index", in: "repo")
        }
        XCTAssertEqual(error { try WorkspaceFiles.stage(pick(file, ["-two", "+TWO"]), base: base, at: location) }, .changed)
        XCTAssertEqual(try git("show :a.txt"), text(edited), "what the other process staged is intact")
        XCTAssertEqual(try unstaged(), "")
    }

    /// The check and the write are not two steps with a gap between them: the script holds `index.lock` from
    /// the moment it checks the entry until the new index is renamed into place, so no other writer can
    /// change the entry in between (a slow `update-index` on a loaded machine once let one through).
    func testTheIndexStaysLockedFromTheCheckToTheWrite() throws {
        WorkspaceFiles.stagingWriteHold = 1.0
        defer { WorkspaceFiles.stagingWriteHold = 0 }
        let location = try editedRepository(files: ["other.txt": "x\n"])
        try sandbox.write(["other.txt": "y\n"], in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()
        let lockPath = sandbox.path("repo/.git/index.lock")
        let probe = expectation(description: "another writer tried while the script held the lock")
        final class Seen: @unchecked Sendable { var lockWasThere = false, otherWriterGotIn = true, copyKeptTheTime = false }
        let seen = Seen()
        let indexPath = sandbox.path("repo/.git/index")
        func modified(_ path: String) -> Date? { try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date }
        func size(_ path: String) -> Int { (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0 }
        DispatchQueue.global().async {
            let deadline = Date().addingTimeInterval(10)
            while !FileManager.default.fileExists(atPath: lockPath), Date() < deadline { usleep(5_000) }
            seen.lockWasThere = FileManager.default.fileExists(atPath: lockPath)
            // The copy is made right after the lock is taken, and `cp -p` sets the times after it has written the
            // data: wait for the data, then until the two files' times match (the script holds the lock for a
            // second, so there is time) and assert on what was seen last.
            while size(lockPath) == 0, Date() < deadline { usleep(5_000) }
            let timesDeadline = Date().addingTimeInterval(0.8)
            repeat {
                if let copy = modified(lockPath), let original = modified(indexPath) {
                    seen.copyKeptTheTime = abs(copy.timeIntervalSince(original)) < 0.001
                }
                if seen.copyKeptTheTime { break }
                usleep(5_000)
            } while Date() < timesDeadline
            seen.otherWriterGotIn = (try? self.sandbox.sh("git add other.txt", in: "repo")) != nil
            probe.fulfill()
        }
        let result = try WorkspaceFiles.stage(pick(file, ["-two", "+TWO"]), base: base, at: location)
        wait(for: [probe], timeout: 10)
        XCTAssertTrue(seen.lockWasThere, "the script took the lock itself")
        XCTAssertTrue(seen.copyKeptTheTime, "the copy keeps the index's time, so Git still sees which entries are racily clean")
        XCTAssertFalse(seen.otherWriterGotIn, "no one else could write the index while the entry was checked and written")
        XCTAssertNotNil(result.newBlob)
        XCTAssertFalse(FileManager.default.fileExists(atPath: lockPath), "and it let go")
        XCTAssertTrue(try git("diff --cached").contains("+TWO"))
        XCTAssertFalse(try git("diff --cached --name-only").contains("other.txt"))
    }

    func testASplitIndexStaysValid() throws {
        let location = try editedRepository(files: ["b.txt": "b\n", "c.txt": "c\n"])
        try sandbox.sh("git config core.splitIndex true && git update-index --split-index", in: "repo")
        XCTAssertFalse(try sandbox.sh("ls .git | grep -c '^sharedindex\\.' || true", in: "repo").hasPrefix("0"), "the index is split")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()
        try WorkspaceFiles.stage(pick(file, ["-two", "+TWO"]), base: base, at: location)
        XCTAssertTrue(try staged().contains("+TWO"))
        XCTAssertFalse(try staged().contains("SEVEN"))
        XCTAssertEqual(try git("status --porcelain"), "MM a.txt\n")
        // fsck prints nothing about the index or the objects.
        XCTAssertEqual(try sandbox.sh("git fsck --strict 2>&1; echo status=$?", in: "repo").split(separator: "\n").last, "status=0")
        let again = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.unstage(pick(try patch(staged: true), ["-two", "+TWO"]), base: again, at: location)
        XCTAssertEqual(try staged(), "")
        XCTAssertEqual(try git("status --porcelain"), " M a.txt\n")
    }

    func testAScriptThatStopsWhileHoldingTheLockLeavesNoLockBehind() throws {
        let location = try editedRepository()
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()
        // The work tree file changed after the base: the script has the lock when it finds out.
        try sandbox.write(["a.txt": text(edited) + "late\n"], in: "repo")
        XCTAssertEqual(error { try WorkspaceFiles.stage(pick(file, ["-two", "+TWO"]), base: base, at: location) }, .changed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/.git/index.lock")))
        XCTAssertEqual(try git("diff --cached"), "")
    }

    // MARK: A patch read with -w

    /// What the review reads with Ignore Whitespace on: `git diff -w`, through the same `patchText` the app uses.
    private func patchIgnoringWhitespace(staged: Bool = false) throws -> DiffFile {
        let output = try WorkspaceFiles.run(try XCTUnwrap(WorkspaceFiles.localGit),
            ["-C", sandbox.path("repo"), "diff", "--full-index", "--no-color", "-w"] + (staged ? ["--cached"] : []) + ["--", ":(top,literal)a.txt"],
            limit: 4_000_000)
        let file = try XCTUnwrap(ParsedDiff(WorkspaceFiles.patchText(output, options: DiffOptions(ignoresWhitespace: true))).files.first)
        XCTAssertTrue(file.ignoresWhitespace, "the reader marked the patch")
        return file
    }

    /// Git prints the new side's text as context under `-w` (`  b` becomes ` b`), so the `index` line and the base cannot
    /// tell such a patch from a real one: the mark refuses it before any process starts, and the same changes read
    /// without `-w` work.
    func testActionsRefuseAPatchReadWithIgnoreWhitespace() throws {
        let location = try sandbox.repository("repo", files: ["a.txt": "a\n  b\nc\nd\ne\n"])
        try sandbox.write(["a.txt": "a\nb\nc\nD\ne\n"], in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let marked = try patchIgnoringWhitespace()
        let everything = Set(marked.hunks.flatMap { hunk in hunk.lines.indices.filter { hunk.lines[$0].kind != .context }.map { DiffLineID.hunkLine(hunk.id, ordinal: $0) } })
        XCTAssertFalse(everything.isEmpty)
        let selection = LineSelection(file: marked, chosen: everything, patchWasCut: false)
        let before = (try staged(), try unstaged(), try sandbox.sh("ls -A . .git | sort | md5sum; cat a.txt", in: "repo"))
        let reason = DiffOptions.hunkActionsOffReason
        XCTAssertEqual(error { try WorkspaceFiles.stage(selection, base: base, at: location) }, .refused(reason))
        XCTAssertEqual(error { try WorkspaceFiles.unstage(selection, base: base, at: location) }, .refused(reason))
        XCTAssertEqual(error { try WorkspaceFiles.discard(selection, base: base, at: location) }, .refused(reason))
        XCTAssertEqual(try staged(), before.0)
        XCTAssertEqual(try unstaged(), before.1)
        XCTAssertEqual(try sandbox.sh("ls -A . .git | sort | md5sum; cat a.txt", in: "repo"), before.2, "nothing was written")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/.git/index.lock")))
        // The same changes read the ordinary way are staged exactly.
        let plain = try patch()
        XCTAssertFalse(plain.ignoresWhitespace)
        let all = Set(plain.hunks.flatMap { hunk in hunk.lines.indices.filter { hunk.lines[$0].kind != .context }.map { DiffLineID.hunkLine(hunk.id, ordinal: $0) } })
        try WorkspaceFiles.stage(LineSelection(file: plain, chosen: all, patchWasCut: false), base: base, at: location)
        XCTAssertEqual(try git("show :a.txt"), "a\nb\nc\nD\ne\n")
        XCTAssertEqual(try unstaged(), "")
    }

    // MARK: Discard in detail

    /// The hash a discard prints is the one of the file it wrote, so an undo is guarded by it and not by a later read.
    func testDiscardPrintsTheRawHashOfTheFileItWrote() throws {
        // The way a repository with autocrlf looks: LF blobs in the index, set before the files are written as CRLF.
        // (With CRLF blobs committed first, `git diff` keeps the work tree file as it is while `git hash-object`
        // normalizes it, so the patch's `index` line and the base's hash disagree and the discard is refused.)
        let location = try sandbox.repository("repo", files: ["a.txt": text(lines)])
        try sandbox.sh("git config core.autocrlf true", in: "repo")
        try sandbox.write(["a.txt": text(edited, eol: "\r\n")], in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let result = try WorkspaceFiles.discard(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        let expected = try git("hash-object --no-filters -- a.txt").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(result.writtenHash, expected, "with autocrlf the work tree form differs from the blob, and the hash is of the form written")
        XCTAssertNotEqual(result.writtenHash, result.newBlob)
    }

    func testDiscardRestoresADeletedFileAndItsFolderWithTheIndexMode() throws {
        let location = try sandbox.repository("repo", files: ["a.txt": "x\n", "d/e/run.sh": text(lines)])
        try sandbox.sh("chmod 755 d/e/run.sh && git add d/e/run.sh && git commit -q -m exec", in: "repo")
        try sandbox.sh("rm -r d", in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "d/e/run.sh", at: location)
        let file = try patch(path: "d/e/run.sh")
        try WorkspaceFiles.discard(LineSelection(file: file, chosen: HunkSelection.changedLines(of: file.hunks[0])), base: base, at: location)
        XCTAssertEqual(try sandbox.read("d/e/run.sh", in: "repo"), text(lines))
        XCTAssertEqual(try permissions(sandbox.path("repo/d/e/run.sh")), 0o755)
        XCTAssertEqual(try git("status --porcelain"), "")
    }

    func testDiscardIgnoresContentThatLooksLikeItsOwnReply() throws {
        let tricky = ["raw-hash abc", "clean-hash def", "length 3", "ok", "index-changed", "wooloo-end-0", "two", "tail"]
        let location = try sandbox.repository("repo", files: ["a.txt": text(tricky)])
        var changed = tricky; changed[6] = "TWO"; changed[0] = "FIRST"
        try sandbox.write(["a.txt": text(changed)], in: "repo")
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.discard(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        var expected = tricky; expected[0] = "FIRST"
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(expected))
    }

    func testDiscardLeavesNothingBehindWhenTheFileChangedOrNothingWouldRemain() throws {
        let location = try editedRepository()
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        let file = try patch()
        try sandbox.write(["a.txt": text(edited) + "late\n"], in: "repo")
        XCTAssertEqual(error { try WorkspaceFiles.discard(pick(file, ["-two", "+TWO"]), base: base, at: location) }, .changed)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), text(edited) + "late\n", "the file is as the person left it")
        XCTAssertEqual(try sandbox.sh("ls -A", in: "repo").split(separator: "\n").filter { $0.hasPrefix(".wooloo") }, [])

        // Every line of a file with nothing committed: that would delete it, so it is a file action.
        try sandbox.write(["n.txt": "a\nb\n"], in: "repo")
        try git("add -N n.txt")
        let ita = try WorkspaceFiles.stagingBase(for: "n.txt", at: location)
        let nfile = try patch(path: "n.txt")
        XCTAssertEqual(error { try WorkspaceFiles.discard(LineSelection(file: nfile, chosen: HunkSelection.changedLines(of: nfile.hunks[0])), base: ita, at: location) },
                       .refused("Discard the whole file instead"))
        XCTAssertEqual(try sandbox.read("n.txt", in: "repo"), "a\nb\n")
    }

    func testTheReplyOfTheDiscardReadIsParsedByLength() throws {
        let marker = "wooloo-end-1"
        // A reply cut short, and one whose marker is wrong.
        XCTAssertThrowsError(try WorkspaceFiles.parseDiscardRead(Data("raw-hash aa\nclean-hash bb\nlength 99\nxx".utf8), marker: marker))
        XCTAssertThrowsError(try WorkspaceFiles.parseDiscardRead(Data("raw-hash aa\nclean-hash bb\nlength 2\nxx\nother\nok\n".utf8), marker: marker))
        // The marker and an `ok` inside the content are content: the verdict is what follows the counted bytes.
        let content = "\(marker)\nok\n\(marker)\n"
        let inside = Data("raw-hash aa\nclean-hash bb\nlength \(content.utf8.count)\n\(content)\n\(marker)\nindex-changed\n".utf8)
        let parsed = try WorkspaceFiles.parseDiscardRead(inside, marker: marker)
        XCTAssertEqual(parsed.verdict, "index-changed")
        XCTAssertEqual(parsed.content, Data(content.utf8))
    }
}

#if os(macOS)
extension GitStagingTests {
    /// Every write says the repository changed, so the Git bar and the repository panel read it again.
    func testAWriteMakesTheSharedRepositoryLoadReadAgain() throws {
        let location = try editedRepository()
        _ = try WorkspaceFiles.repository(at: location)
        // A branch made behind the facade's back is not seen while the load is shared.
        _ = try WorkspaceFiles.run(try XCTUnwrap(WorkspaceFiles.localGit), ["-C", sandbox.path("repo"), "branch", "late"], limit: 4_000)
        XCTAssertFalse(try WorkspaceFiles.repository(at: location).branches.contains { $0.name == "late" }, "the load is shared")

        var announced: [String] = []
        let token = NotificationCenter.default.addObserver(forName: WorkspaceFiles.repositoryDidChange, object: nil, queue: nil) {
            if let identity = $0.object as? String { announced.append(identity) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: location)
        try WorkspaceFiles.stage(pick(try patch(), ["-two", "+TWO"]), base: base, at: location)
        XCTAssertEqual(announced, [location.identity])
        XCTAssertTrue(try WorkspaceFiles.repository(at: location).branches.contains { $0.name == "late" }, "the next load reads the repository again")
    }
}

/// Over SSH: one round trip for the base, for stage and for unstage, two for discard, with the new
/// content on stdin and a path with a space, a quote and brackets intact. A fake `ssh` records its
/// arguments and runs the remote command with the local shell.
final class GitStagingRemoteTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private let machine = HerdrMachineProfile(id: "dev", label: "Dev box", target: "ssh://dev@example.test:2222",
                                              session: "default", enabled: true)
    private let path = "dir/a quote's [name].txt"

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        WorkspaceFiles.stagingRetryDelays = [0.05, 0.05, 0.05]
        try sandbox.write(["bin/ssh": """
            #!/bin/sh
            printf '%s\\0' "$@" >> '\(sandbox.path("ssh.log"))'
            printf '\\036' >> '\(sandbox.path("ssh.log"))'
            for command; do :; done
            cd '\(sandbox.base)'
            exec /bin/sh -c "$command"
            """], in: ".")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.path("bin/ssh"))
        WorkspaceFiles.sshExecutable = sandbox.path("bin/ssh")
    }

    override func tearDown() {
        WorkspaceFiles.sshExecutable = "/usr/bin/ssh"
        WorkspaceFiles.stagingRetryDelays = [0.2, 0.5, 1]
        WorkspaceFiles.stagingWriteHold = 0
        sandbox.tearDown()
    }

    private func invocations() throws -> [[String]] {
        let log = (try? String(contentsOfFile: sandbox.path("ssh.log"), encoding: .utf8)) ?? ""
        return log.split(separator: "\u{1e}").map { $0.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init) }
    }

    private func file(staged: Bool = false) throws -> DiffFile {
        let output = try WorkspaceFiles.run(try XCTUnwrap(WorkspaceFiles.localGit),
            ["-C", sandbox.path("repo"), "diff", "--full-index", "--no-color"] + (staged ? ["--cached"] : []) + ["--", ":(top,literal)" + path], limit: 1_000_000)
        return try XCTUnwrap(ParsedDiff(output).files.first)
    }

    private func choose(_ file: DiffFile, _ texts: [String]) -> LineSelection {
        var chosen = Set<DiffLineID>()
        for hunk in file.hunks {
            for (ordinal, line) in hunk.lines.enumerated() where line.kind != .context && texts.contains((line.kind == .added ? "+" : "-") + line.text) {
                chosen.insert(.hunkLine(hunk.id, ordinal: ordinal))
            }
        }
        return LineSelection(file: file, chosen: chosen)
    }

    func testEachActionIsOneRoundTripAndDiscardIsTwo() throws {
        let lines = ["one", "two", "three", "four", "five", "six", "seven", "eight"]
        try sandbox.repository("repo", files: [path: lines.map { $0 + "\n" }.joined()])
        var edited = lines; edited[1] = "TWO"; edited[6] = "SEVEN"
        try sandbox.write([path: edited.map { $0 + "\n" }.joined()], in: "repo")
        let location = WorkspaceFileLocation(machine: machine, session: "default", workspaceID: "repo", workspaceLabel: "repo", root: sandbox.path("repo"))

        var count = try invocations().count
        func trips(_ expected: Int, _ what: String) throws {
            let now = try invocations().count
            XCTAssertEqual(now - count, expected, what)
            count = now
        }
        let base = try WorkspaceFiles.stagingBase(for: path, at: location)
        try trips(1, "the base")
        XCTAssertNotNil(base.entry)
        try WorkspaceFiles.stage(choose(try file(), ["-two", "+TWO"]), base: base, at: location)
        try trips(1, "stage")
        XCTAssertTrue(try sandbox.sh("git diff --cached", in: "repo").contains("+TWO"), "the new content arrived on stdin")

        let stagedBase = try WorkspaceFiles.stagingBase(for: path, at: location)
        try trips(1, "the base again")
        try WorkspaceFiles.unstage(choose(try file(staged: true), ["-two", "+TWO"]), base: stagedBase, at: location)
        try trips(1, "unstage")
        XCTAssertEqual(try sandbox.sh("git diff --cached", in: "repo"), "")

        let again = try WorkspaceFiles.stagingBase(for: path, at: location)
        try trips(1, "the base once more")
        try WorkspaceFiles.discard(choose(try file(), ["-seven", "+SEVEN"]), base: again, at: location)
        try trips(2, "discard reads, then writes")
        XCTAssertFalse(try sandbox.read(path, in: "repo").contains("SEVEN"))
        XCTAssertTrue(try sandbox.read(path, in: "repo").contains("TWO"))
        // The command is one `sh -c` argument, whatever the remote login shell is.
        let last = try XCTUnwrap(try invocations().last?.last)
        XCTAssertTrue(last.hasPrefix("sh -c "), last)
    }
}
#endif
