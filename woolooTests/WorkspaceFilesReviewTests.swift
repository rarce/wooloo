import XCTest
@testable import wooloo

/// The reads of the Review Changes surface (#390): scopes, untracked files, keys, the SSH signature, and that
/// none of them writes or locks the index.
final class WorkspaceFilesReviewTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
    }

    override func tearDown() {
        sandbox.tearDown()
    }

    private func listing(_ repo: WorkspaceFileLocation, _ scope: ReviewScope, base: String? = nil,
                         cache: ReviewHashCache = ReviewHashCache()) throws -> WorkspaceFiles.ReviewListing {
        let head = try WorkspaceFiles.reviewHead(at: repo)
        let revision = try base.map { try WorkspaceFiles.reviewMergeBase(of: $0, at: repo) } ?? head
        return try WorkspaceFiles.reviewListing(scope: scope, revision: revision, head: head, cache: cache, at: repo)
    }

    private func paths(_ listing: WorkspaceFiles.ReviewListing) -> [String] { listing.entries.map(\.path).sorted() }

    private func indexFingerprint(_ name: String = "repo") throws -> String {
        try sandbox.sh("cksum .git/index; stat -f '%m %N' .git/index 2>/dev/null || stat -c '%Y %n' .git/index", in: name)
    }

    // MARK: Scopes

    func testEachScopeListsItsOwnFiles() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n", "b.txt": "1\n", "c.txt": "1\n"])
        try sandbox.write(["a.txt": "2\n"], in: "repo")
        try sandbox.sh("git add a.txt && printf '3\\n' > b.txt && printf 'new\\n' > fresh.txt", in: "repo")
        XCTAssertEqual(paths(try listing(repo, .unstaged)), ["b.txt", "fresh.txt"], "Unstaged has the untracked file, not the staged one")
        XCTAssertEqual(paths(try listing(repo, .staged)), ["a.txt"])
        XCTAssertEqual(paths(try listing(repo, .all)), ["a.txt", "b.txt", "fresh.txt"], "All has the untracked file too")
    }

    func testANewDirectoryListsItsFilesAndAnEmptyFileAndAModeChangeStay() throws {
        let repo = try sandbox.repository("repo", files: ["run.sh": "echo\n"])
        try sandbox.sh("chmod +x run.sh && mkdir -p newdir/deep && printf 'x\\n' > newdir/deep/f.txt && : > empty.txt", in: "repo")
        let result = try listing(repo, .unstaged)
        XCTAssertEqual(paths(result), ["empty.txt", "newdir/deep/f.txt", "run.sh"])
        let counts = Dictionary(uniqueKeysWithValues: result.entries.map { ($0.path, $0.counts) })
        XCTAssertEqual(counts["run.sh"], ReviewLineCounts(additions: 0, deletions: 0))
        XCTAssertEqual(counts["empty.txt"], ReviewLineCounts(additions: 0, deletions: 0))
        XCTAssertEqual(counts["newdir/deep/f.txt"], ReviewLineCounts(additions: 1, deletions: 0))
    }

    func testTheHeadBlobIsHeadsAndAnAddedFileGetsTheEmptyBlob() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        let headBlob = try sandbox.sh("git rev-parse HEAD:a.txt", in: "repo").trimmingCharacters(in: .whitespacesAndNewlines)
        try sandbox.sh("printf 'two\\n' > a.txt && printf 'n\\n' > added.txt", in: "repo")
        let entries = Dictionary(uniqueKeysWithValues: try listing(repo, .all).entries.map { ($0.path, $0) })
        XCTAssertEqual(entries["a.txt"]?.headBlob, headBlob)
        XCTAssertEqual(entries["added.txt"]?.headBlob, try WorkspaceFiles.emptyObject("blob", at: repo))
    }

    func testAnUnbornHeadComparesWithTheEmptyTree() throws {
        _ = try sandbox.sh("git init -q -b main fresh && cd fresh && git config user.email a@b && git config user.name n && printf 'x\\n' > f.txt && git add f.txt")
        let repo = sandbox.location("fresh")
        XCTAssertEqual(paths(try listing(repo, .staged)), ["f.txt"])
        XCTAssertEqual(paths(try listing(repo, .all)), ["f.txt"])
    }

    func testTheBranchScopeStartsAtTheMergeBase() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n"])
        try sandbox.sh("""
            git checkout -q -b feature && printf 'f\\n' > on-feature.txt && git add . && git commit -qm feat
            git checkout -q main && printf 'm\\n' > on-main.txt && git add . && git commit -qm main && git checkout -q feature
            printf 'w\\n' > wip.txt
            """, in: "repo")
        let base = WorkspaceFiles.reviewBranchBase(crewBase: nil, at: repo)
        XCTAssertEqual(base, .base("main"))
        XCTAssertEqual(paths(try listing(repo, .branch, base: "main")), ["on-feature.txt", "wip.txt"])
    }

    func testNoBaseSaysWhy() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("git branch -m trunk", in: "repo")
        XCTAssertEqual(WorkspaceFiles.reviewBranchBase(crewBase: nil, at: repo), .unavailable(ReviewBranchBase.noBase))
        XCTAssertEqual(WorkspaceFiles.reviewBranchBase(crewBase: "trunk", at: repo), .base("trunk"))
    }

    // MARK: Patches and paths

    func testAPathWithGlobCharactersIsReadExactlyAndFromAnyDirectory() throws {
        let name = "sub dir/we[ir]d*:.txt"
        let repo = try sandbox.repository("repo", files: [name: "x\n", "other.txt": "x\n"])
        try sandbox.write([name: "y\n", "other.txt": "y\n"], in: "repo")
        let entry = try XCTUnwrap(try listing(repo, .unstaged).entries.first { $0.path == name })
        let patches = try WorkspaceFiles.reviewPatches([entry], scope: .unstaged, revision: "HEAD", options: DiffOptions(), at: repo)
        let text = try XCTUnwrap(try patches[name]?.get())
        XCTAssertTrue(text.contains("+y"), text)
        XCTAssertFalse(text.contains("other.txt"), "Only that file")
    }

    func testAnUntrackedFileHasAPatchAgainstDevNullAndARenameKeepsOnePatch() throws {
        let repo = try sandbox.repository("repo", files: ["old.txt": "1\n2\n3\n4\n5\n"])
        try sandbox.sh("git mv old.txt new.txt && printf 'u\\n' > untracked.txt", in: "repo")
        let staged = try listing(repo, .staged)
        let renamed = try XCTUnwrap(staged.entries.first { $0.path == "new.txt" })
        XCTAssertEqual(renamed.originalPath, "old.txt")
        let text = try XCTUnwrap(try WorkspaceFiles.reviewPatches([renamed], scope: .staged, revision: "HEAD", options: DiffOptions(), at: repo)["new.txt"]?.get())
        XCTAssertTrue(text.contains("rename from old.txt"), text)
        let untracked = try XCTUnwrap(try listing(repo, .unstaged).entries.first { $0.isUntracked })
        let added = try XCTUnwrap(try WorkspaceFiles.reviewPatches([untracked], scope: .unstaged, revision: "HEAD", options: DiffOptions(), at: repo)["untracked.txt"]?.get())
        XCTAssertTrue(added.contains("+u"), added)
    }

    func testEveryPatchReaderUsesTheOptionsItDecodesWith() {
        let ignoring = DiffOptions(ignoresWhitespace: true)
        let read = WorkspaceFiles.ReviewPatchRead(command: "diff-files", arguments: ["-p", "--"], options: ignoring)
        XCTAssertTrue(read.arguments.contains("-w"))
        XCTAssertEqual(read.options, ignoring)
        XCTAssertFalse(WorkspaceFiles.ReviewPatchRead(command: "diff-files", arguments: ["-p", "--"], options: DiffOptions()).arguments.contains("-w"))
    }

    /// The "-w carries the mark" rule for the review's readers: what a read decodes with `-w` is marked in every
    /// file, and what it decodes without is not.
    func testAPatchReadWithWhitespaceIgnoredCarriesTheMarkInEveryFile() throws {
        let patch = Data("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\ndiff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n-x\n+y\n".utf8)
        let ignoring = WorkspaceFiles.ReviewPatchRead(command: "diff-files", arguments: ["-p", "--"], options: DiffOptions(ignoresWhitespace: true))
        XCTAssertEqual(ParsedDiff(ignoring.text(patch)).files.map(\.ignoresWhitespace), [true, true])
        let plain = WorkspaceFiles.ReviewPatchRead(command: "diff-files", arguments: ["-p", "--"], options: DiffOptions())
        XCTAssertEqual(ParsedDiff(plain.text(patch)).files.map(\.ignoresWhitespace), [false, false])
    }

    /// The scope's plain and `-w` numstat give what is hidden: one indentation-only change in a file that also has a
    /// real one, and a file whose only change is indentation; staged and unstaged scopes each count their own side.
    func testWhitespaceHiddenIsCountedPerScope() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n  two\nthree\n", "b.txt": "x\ny\n"])
        try sandbox.write(["a.txt": "one\ntwo\nTHREE\n", "b.txt": "  x\ny\n"], in: "repo")
        let unstaged = try WorkspaceFiles.reviewWhitespaceHidden(scope: .unstaged, revision: "HEAD", at: repo)
        XCTAssertEqual(unstaged.summary, "2 whitespace-only changes hidden")
        XCTAssertEqual(unstaged.banner(for: "a.txt"), "1 whitespace-only change hidden")
        XCTAssertEqual(unstaged.banner(for: "b.txt"), "1 whitespace-only change hidden")
        XCTAssertTrue(unstaged.onlyWhitespace("b.txt"))
        XCTAssertFalse(unstaged.onlyWhitespace("a.txt"))
        XCTAssertNil(try WorkspaceFiles.reviewWhitespaceHidden(scope: .staged, revision: "HEAD", at: repo).summary, "nothing is staged")
        try sandbox.sh("git add b.txt", in: "repo")
        XCTAssertEqual(try WorkspaceFiles.reviewWhitespaceHidden(scope: .staged, revision: "HEAD", at: repo).summary, "1 whitespace-only change hidden")
        XCTAssertEqual(try WorkspaceFiles.reviewWhitespaceHidden(scope: .unstaged, revision: "HEAD", at: repo).summary, "1 whitespace-only change hidden")
        XCTAssertEqual(try WorkspaceFiles.reviewWhitespaceHidden(scope: .all, revision: "HEAD", at: repo).summary, "2 whitespace-only changes hidden")
    }

    func testReviewPatchesReadWithWhitespaceIgnoredAreMarkedAndStagingRefusesThem() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n  two\nthree\n"])
        try sandbox.write(["a.txt": "one\ntwo\nTHREE\n"], in: "repo")
        let entry = try XCTUnwrap(try listing(repo, .unstaged).entries.first { $0.path == "a.txt" })
        let text = try XCTUnwrap(try WorkspaceFiles.reviewPatches([entry], scope: .unstaged, revision: "HEAD",
                                                                   options: DiffOptions(ignoresWhitespace: true), at: repo)["a.txt"]?.get())
        let file = try XCTUnwrap(ParsedDiff(text).files.first)
        XCTAssertTrue(file.ignoresWhitespace, text)
        let base = try WorkspaceFiles.stagingBase(for: "a.txt", at: repo)
        let selection = LineSelection(file: file, chosen: [], patchWasCut: false)
        XCTAssertEqual({ () -> GitStagingError? in do { try WorkspaceFiles.stage(selection, base: base, at: repo); return nil } catch { return error as? GitStagingError } }(),
                       .refused(DiffOptions.hunkActionsOffReason))
    }

    // MARK: The index

    func testReadsLeaveTheIndexAloneEvenWhenFilesAreOnlyStatDirty() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n", "b.txt": "1\n"])
        try sandbox.sh("sleep 1; touch a.txt; printf '2\\n' > b.txt; printf 'u\\n' > u.txt", in: "repo")
        let before = try indexFingerprint()
        for scope in ReviewScope.allCases where scope != .branch {
            let result = try listing(repo, scope)
            _ = try WorkspaceFiles.reviewPatches(result.entries, scope: scope, revision: "HEAD", options: DiffOptions(), at: repo)
        }
        XCTAssertEqual(try indexFingerprint(), before, "No refresh may rewrite the index")
        XCTAssertEqual(paths(try listing(repo, .unstaged)), ["b.txt", "u.txt"], "A touched file with the same content is not listed")
    }

    func testAHeldIndexLockNeitherFailsARefreshNorIsRemoved() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n"])
        try sandbox.write(["a.txt": "2\n"], in: "repo")
        FileManager.default.createFile(atPath: sandbox.path("repo/.git/index.lock"), contents: Data())
        XCTAssertEqual(paths(try listing(repo, .unstaged)), ["a.txt"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.path("repo/.git/index.lock")))
    }

    // MARK: Keys

    func testTheKeyIsStableAcrossStagingAndChangesOnAnEdit() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n2\n3\n"])
        try sandbox.write(["a.txt": "1\nx\n3\n"], in: "repo")
        let before = try XCTUnwrap(try listing(repo, .unstaged).entries.first?.viewedKey(root: repo.root))
        try sandbox.sh("git add a.txt", in: "repo")
        let staged = try XCTUnwrap(try listing(repo, .staged).entries.first?.viewedKey(root: repo.root))
        XCTAssertEqual(staged, before, "Staging leaves HEAD and the working-tree bytes alone")
        try sandbox.write(["a.txt": "1\ny\n3\n"], in: "repo")
        let edited = try XCTUnwrap(try listing(repo, .all).entries.first?.viewedKey(root: repo.root))
        XCTAssertNotEqual(edited, before)
    }

    func testTheKeyIsUnchangedByATouchUnderAutocrlf() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n", "b.txt": "1\n"])
        // b.txt has CRLF endings on disk and LF in HEAD, which autocrlf makes the same content: not a change, though
        // its bytes differ from the blob. a.txt is a real edit.
        try sandbox.sh("git config core.autocrlf true && printf '1\\r\\n' > b.txt && printf '2\\r\\n' > a.txt", in: "repo")
        let first = try listing(repo, .all)
        XCTAssertEqual(paths(first), ["a.txt"])
        try sandbox.sh("sleep 1; touch a.txt b.txt", in: "repo")
        let second = try listing(repo, .all, cache: first.cache)
        XCTAssertEqual(paths(second), ["a.txt"], "A touched, unchanged file is not listed")
        XCTAssertNotNil(first.entries[0].viewedKey(root: repo.root))
        XCTAssertEqual(second.entries[0].viewedKey(root: repo.root), first.entries[0].viewedKey(root: repo.root),
                       "The HEAD blob is the raw left side, not a hash of the working tree, so a touch does not unview it")
    }

    /// An untracked file's counts arrive after its hash is asked for; the hash is still found, and found again
    /// from the cache on the next read.
    func testAnUntrackedFileGetsAKeyAndTheCacheKeepsIt() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n"])
        try sandbox.write(["u.txt": "one\ntwo\n"], in: "repo")
        let first = try listing(repo, .unstaged)
        let entry = try XCTUnwrap(first.entries.first { $0.path == "u.txt" })
        XCTAssertNotNil(entry.viewedKey(root: repo.root))
        XCTAssertEqual(entry.counts, ReviewLineCounts(additions: 2, deletions: 0))
        let second = try listing(repo, .unstaged, cache: first.cache)
        XCTAssertEqual(second.entries.first { $0.path == "u.txt" }?.contentHash, entry.contentHash)
    }

    func testTheKeyScriptStartsNoFilterAndWritesNoObject() throws {
        let repo = try sandbox.repository("repo", files: ["f.lfs": "1\n", "plain.txt": "1\n"])
        try sandbox.sh("""
            git config filter.spy.clean 'echo run >> '"$PWD/../filter.log"'; cat'
            printf '*.lfs filter=spy\\n' > .gitattributes && git add .gitattributes && git commit -qm attrs
            rm -f ../filter.log; printf '2\\n' > f.lfs
            """, in: "repo")
        let objects = try sandbox.sh("find .git/objects -type f | wc -l", in: "repo")
        let results = try WorkspaceFiles.gitBatch(repo, [WorkspaceFiles.hashSection(["f.lfs", "plain.txt", "gone.txt"])])
        let text = String(decoding: try results[0].get(), as: UTF8.self)
        XCTAssertTrue(text.contains("\tf.lfs"), text)
        XCTAssertTrue(text.contains("-\tgone.txt"), text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("filter.log")), "The key never runs the clean filter")
        XCTAssertEqual(try sandbox.sh("find .git/objects -type f | wc -l", in: "repo"), objects, "and writes no object")
    }

    func testAPathWithANewlineGetsNoKeyAndShowsAsNotViewed() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n"])
        try sandbox.sh("printf 'x\\n' > \"$(printf 'two\\nlines.txt')\"", in: "repo")
        let entry = try XCTUnwrap(try listing(repo, .unstaged).entries.first { $0.path.contains("\n") })
        XCTAssertNil(entry.viewedKey(root: repo.root))
        var state = ReviewState()
        state.apply([entry], manual: false)
        XCTAssertEqual(state.viewedSummary(ReviewViewedStore(), root: repo.root).viewed, 0)
    }

    // MARK: The SSH poll

    private func remote(_ repo: WorkspaceFileLocation, oldGit: Bool = false) throws -> WorkspaceFileLocation {
        var script = """
            #!/bin/sh
            for command; do :; done
            exec /bin/sh -c "$command"
            """
        if oldGit {
            // A git that predates `cat-file --batch-check -z` (2.38): it refuses the flag, as 2.34 and 2.30 do.
            try sandbox.write(["bin/git": """
                #!/bin/sh
                case " $* " in *' cat-file '*' -z'*) echo "error: unknown switch 'z'" >&2; exit 129;; esac
                [ "$1" = "--version" ] && { echo 'git version 2.30.2'; exit 0; }
                exec \(WorkspaceFiles.localGit ?? "/usr/bin/git") "$@"
                """], in: ".")
            try sandbox.sh("chmod 755 bin/git")
            script = "#!/bin/sh\nfor command; do :; done\nPATH=\(sandbox.path("bin")):$PATH exec /bin/sh -c \"$command\""
        }
        try sandbox.write(["bin/ssh": script], in: ".")
        try sandbox.sh("chmod 755 bin/ssh")
        WorkspaceFiles.sshExecutable = sandbox.path("bin/ssh")
        let machine = HerdrMachineProfile(id: "dev", label: "Dev", target: "host.test", session: "default", enabled: true)
        return WorkspaceFileLocation(machine: machine, session: "default", workspaceID: "w", workspaceLabel: "repo", root: repo.root)
    }

    func testTheFingerprintSeesAnEditThatKeepsTheLineCounts() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "a\nb\nc\n"])
        let previous = WorkspaceFiles.sshExecutable
        defer { WorkspaceFiles.sshExecutable = previous }
        let machine = try remote(repo)
        try sandbox.write(["a.txt": "a\nB\nc\n"], in: "repo")
        let first = try WorkspaceFiles.reviewSignature(scope: .unstaged, revision: "HEAD", at: machine)
        XCTAssertEqual(try WorkspaceFiles.reviewSignature(scope: .unstaged, revision: "HEAD", at: machine), first, "Nothing changed")
        try sandbox.write(["a.txt": "a\nC\nc\n"], in: "repo")
        let second = try WorkspaceFiles.reviewSignature(scope: .unstaged, revision: "HEAD", at: machine)
        XCTAssertNotEqual(second, first, "b→B→C keeps one added and one deleted line; the digest still changes")
        try sandbox.write(["u.txt": "new\n"], in: "repo")
        let third = try WorkspaceFiles.reviewSignature(scope: .unstaged, revision: "HEAD", at: machine)
        try sandbox.write(["u.txt": "NEW\n"], in: "repo")
        XCTAssertNotEqual(try WorkspaceFiles.reviewSignature(scope: .unstaged, revision: "HEAD", at: machine), third, "An untracked file's edit too")
    }

    func testAListingOverAnOldRemoteGitNeverAsksForTheZFlagAndLosesOnlyBranchKeys() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n"])
        try sandbox.sh("git checkout -q -b feature && printf 'f\\n' > f.txt && git add . && git commit -qm f && printf 'w\\n' > w.txt", in: "repo")
        let previous = WorkspaceFiles.sshExecutable
        defer { WorkspaceFiles.sshExecutable = previous }
        let machine = try remote(repo, oldGit: true)
        let head = try WorkspaceFiles.reviewHead(at: machine)
        let base = try WorkspaceFiles.reviewMergeBase(of: "main", at: machine)
        let result = try WorkspaceFiles.reviewListing(scope: .branch, revision: base, head: head, cache: ReviewHashCache(), at: machine)
        XCTAssertEqual(paths(result), ["f.txt", "w.txt"])
        for entry in result.entries {
            XCTAssertFalse(entry.headBlob.isEmpty, "No -z, so the lookup of \(entry.path) worked")
            XCTAssertFalse(entry.contentHash.isEmpty, "\(entry.path) has a hash")
        }
    }

    func testQuietFoldersAreTheIgnoredOnesAndTheNestedRepositories() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n", ".gitignore": "build/\nnode_modules/\n"])
        try sandbox.sh("""
            mkdir -p build node_modules/x .worktrees/agent src && printf o > build/x.o && printf j > node_modules/x/y.js
            git -C .worktrees/agent init -q && printf n > .worktrees/agent/n.txt && printf s > src/new.swift
            """, in: "repo")
        let quiet = WorkspaceFiles.reviewQuietFolders(at: repo)
        XCTAssertEqual(quiet, ["build", "node_modules", ".worktrees/agent"], "src holds an untracked file, which is a change to review")
    }
}
