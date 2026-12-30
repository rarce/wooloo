import os
import XCTest
@testable import wooloo

/// `WorkspaceFiles` against real Git repositories and files in a local sandbox.
final class WorkspaceFilesIntegrationTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
    }

    override func tearDown() {
        sandbox.tearDown()
    }

    private func changes(_ location: WorkspaceFileLocation) throws -> [String: String] {
        try WorkspaceFiles.listing(at: location).changes.reduce(into: [:]) {
            $0[$1.path] = String([$1.indexStatus, $1.worktreeStatus])
        }
    }

    func testWarmGitBarReusesRepositoryButReadsCurrentBranchStatus() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        WorkspaceFiles.forgetRecentResults(at: repo)
        _ = try WorkspaceFiles.gitBar(at: repo)
        // Change HEAD outside WorkspaceFiles: SharedLoads still holds the repository listing.
        _ = try WorkspaceFiles.run("/usr/bin/git", ["-C", repo.root, "checkout", "-q", "-b", "changed"], limit: 4096)
        let (bar, residual) = try WorkspaceProcessLog.collect { try WorkspaceFiles.gitBar(at: repo) }
        XCTAssertEqual(bar.status.branch, "changed")
        let (_, statusOnly) = try WorkspaceProcessLog.collect { _ = try WorkspaceFiles.branchStatus(at: repo) }
        XCTAssertEqual(residual.count, statusOnly.count, "A warm SharedLoads hit runs only branchStatus")
        XCTAssertGreaterThan(residual.count, 0)
        print("PR3 warm git-bar branchStatus: \(residual.count) processes, \(Double(residual.reduce(0) { $0 + $1.nanos }) / 1_000_000) accumulated ms")
    }

    func testLocalBatchRunsIndependentReadsTogetherAndKeepsResultOrder() throws {
        let location = sandbox.location("")
        let first = "touch first; n=0; while [ ! -f second ] && [ $n -lt 100 ]; do sleep 0.02; n=$((n + 1)); done; [ -f second ] && printf first"
        let second = "touch second; n=0; while [ ! -f first ] && [ $n -lt 100 ]; do sleep 0.02; n=$((n + 1)); done; [ -f first ] && printf second"
        let results = try WorkspaceFiles.gitBatch(location, [
            .init([], limit: 100, script: first), .init([], limit: 100, script: second),
            .init([], limit: 100, script: "printf third")
        ])
        XCTAssertEqual(try results.map { String(decoding: try $0.get(), as: UTF8.self) }, ["first", "second", "third"])
    }

    func testLocalBatchGateStopsDependentCommandsButReadFailureDoesNot() throws {
        let location = sandbox.location("")
        let reads = try WorkspaceFiles.gitBatch(location, [
            .init([], limit: 100, script: "exit 1"), .init([], limit: 100, script: "printf kept")
        ])
        XCTAssertThrowsError(try reads[0].get())
        XCTAssertEqual(try String(decoding: reads[1].get(), as: UTF8.self), "kept")
        let gated = try WorkspaceFiles.gitBatch(location, [
            .init([], limit: 100, gate: true, script: "exit 1"),
            .init([], limit: 100, script: "touch forbidden")
        ])
        XCTAssertEqual(gated.count, 2)
        for result in gated { XCTAssertThrowsError(try result.get()) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("forbidden")))
    }

    func testLocalGitBatchScriptsUseResolvedGitWithoutPath() throws {
        let repo = try sandbox.repository("repo")
        let path = ProcessInfo.processInfo.environment["PATH"]
        setenv("PATH", sandbox.base, 1)
        defer {
            if let path { setenv("PATH", path, 1) } else { unsetenv("PATH") }
        }
        let results = try WorkspaceFiles.gitBatch(repo, [
            .init(["--version"], limit: 1_000),
            .init([], limit: 1_000, script: "git --version", usesGit: true),
        ])
        XCTAssertEqual(try results[0].get(), try results[1].get())
    }

    func testBlameMapsCommittedLinesAroundStagedDiskAndUnsavedEdits() throws {
        let name = "blame repo"
        let path = "source folder/notes.txt"
        _ = try sandbox.repository(name, files: [path: "first\r\n\r\nold\r\nlast"])
        try sandbox.write([path: "first\r\n\r\nsecond\r\nlast"], in: name)
        try sandbox.sh("git add -A && git -c user.name='Second Author' commit -q -m 'Change the third line'", in: name)
        try sandbox.write([path: "staged\r\nfirst\r\n\r\nsecond\r\nlast"], in: name)
        try sandbox.sh("git add -A", in: name)
        try sandbox.write([path: "staged\r\nfirst\r\n\r\nsecond\r\ndisk"], in: name)

        let nested = sandbox.location(name + "/source folder")
        let blame = try XCTUnwrap(WorkspaceFiles.gitBlame("notes.txt", at: nested))
        XCTAssertEqual(blame.text, ["first\r\n", "\r\n", "second\r\n", "last"])
        XCTAssertEqual(blame.commits.map(\.author), ["Test Author", "Test Author", "Second Author", "Test Author"])
        let buffer = "staged\r\nfirst\r\n\r\nunsaved\r\nsecond\r\ndisk\r\n"
        let labels = blame.lines(matching: buffer).map { line in
            switch line {
            case .committed(let commit): return commit.subject
            case .uncommitted: return "uncommitted"
            case nil: return "hidden"
            }
        }
        XCTAssertEqual(labels, ["uncommitted", "Initial", "Initial", "uncommitted", "Change the third line", "uncommitted"])
        XCTAssertNil(WorkspaceFiles.gitBlame("../notes.txt", at: nested))
    }

    func testBlameMapsUnicodeSeparatorsToEditorRows() throws {
        let original = "first\u{2028}second\u{2029}third\nold\n"
        let current = "first\u{2028}second\u{2029}third\nfourth\n"
        let repo = try sandbox.repository("blame", files: ["file.txt": original])
        try sandbox.write(["file.txt": current], in: "blame")
        try sandbox.sh("git -c user.name='Second Author' commit -qam 'Change the last line'", in: "blame")

        let blame = try XCTUnwrap(WorkspaceFiles.gitBlame("file.txt", at: repo))
        XCTAssertEqual(blame.text, ["first\u{2028}", "second\u{2029}", "third\n", "fourth\n"])
        let authors = blame.lines(matching: current).map { line -> String? in
            guard case .committed(let commit)? = line else { return nil }
            return commit.author
        }
        XCTAssertEqual(authors, ["Test Author", "Test Author", "Test Author", "Second Author"])
    }

    func testBlameTreatsAddingAndRemovingTheFinalNewlineAsAnEdit() throws {
        let repo = try sandbox.repository("blame", files: ["with.txt": "first\nlast\n", "without.txt": "first\nlast"])
        for (path, edit) in [("with.txt", "first\nlast"), ("without.txt", "first\nlast\n")] {
            let blame = try XCTUnwrap(WorkspaceFiles.gitBlame(path, at: repo))
            let lines = blame.lines(matching: edit)
            XCTAssertEqual(lines.count, 2)
            guard case .committed? = lines.first ?? nil, case .uncommitted? = lines.last ?? nil else {
                XCTFail("Only the last line should be marked uncommitted for \(path)")
                continue
            }
        }
    }

    func testBlameLoadsManyLinesFromTheSameCommit() throws {
        let source = String(repeating: "x\n", count: 70_000)
        let repo = try sandbox.repository("blame", files: ["short-lines.txt": source])
        let blame = try XCTUnwrap(WorkspaceFiles.gitBlame("short-lines.txt", at: repo))
        XCTAssertEqual(blame.text.count, 70_000)
        XCTAssertEqual(blame.commits.count, 70_000)
        XCTAssertEqual(blame.commits.last?.subject, "Initial")
    }

    func testBlameDistinguishesAnIndexedAdditionFromAnUntrackedFile() throws {
        let repo = try sandbox.repository("blame")
        try sandbox.write(["new [file].txt": "staged\n", "untracked.txt": "untracked\n"], in: "blame")
        try sandbox.sh("git add -- 'new [file].txt'", in: "blame")
        let added = try XCTUnwrap(WorkspaceFiles.gitBlame("new [file].txt", at: repo))
        guard case .uncommitted? = added.lines(matching: "staged\n").first ?? nil else {
            return XCTFail("An indexed addition should be shown as uncommitted")
        }
        XCTAssertNil(WorkspaceFiles.gitBlame("untracked.txt", at: repo))
    }

    // MARK: Listing

    func testListingShowsTrackedAndUntrackedFilesWithTheirChanges() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "dir/b.txt": "b\n"])
        try sandbox.sh("echo two >> a.txt && git add a.txt && echo three >> a.txt && echo new > notes.md && rm dir/b.txt",
                       in: "repo")
        let listing = try WorkspaceFiles.listing(at: repo)
        XCTAssertTrue(listing.hasGit)
        XCTAssertEqual(listing.files, ["a.txt", "dir/b.txt", "notes.md"])
        XCTAssertEqual(listing.totalFiles, 3)
        XCTAssertEqual(listing.changes.map(\.path), ["a.txt", "dir/b.txt", "notes.md"])
        XCTAssertEqual(listing.changes.map(\.kind), [.modified, .deleted, .untracked])
        XCTAssertEqual(listing.changes[0].stageState, .partial)
    }

    func testChangeLineCountsAreRelativeAndIncludeNetEditsRenamesAndUntrackedText() throws {
        try sandbox.repository("repo", files: ["outside.txt": "outside\n", "sub/edit.txt": "one\ntwo\n",
                                                "sub/old.txt": "move\n", "sub/remove.txt": "delete\n"])
        try sandbox.sh("echo changed >> outside.txt && git mv sub/old.txt sub/new.txt && rm sub/remove.txt", in: "repo")
        try sandbox.write(["edit.txt": "staged\ntwo\n"], in: "repo/sub")
        try sandbox.sh("git add edit.txt", in: "repo/sub")
        let untracked = "quote'\t\nname.txt"
        try sandbox.write(["edit.txt": "one\nthree\nfour\n", untracked: "one\ntwo", "binary": "\0binary"], in: "repo/sub")

        let location = sandbox.location("repo/sub")
        let changes = try WorkspaceFiles.listing(at: location).changes
        XCTAssertEqual(Set(changes.map(\.path)), ["binary", "edit.txt", "new.txt", "remove.txt", untracked])
        XCTAssertEqual(changes.first { $0.path == "new.txt" }?.originalPath, "old.txt")
        let counts = try WorkspaceFiles.changeLineCounts(at: location, changes: changes)
        XCTAssertEqual(counts, [
            "edit.txt": WorkspaceLineCounts(additions: 2, deletions: 1),
            "new.txt": WorkspaceLineCounts(additions: 0, deletions: 0),
            "remove.txt": WorkspaceLineCounts(additions: 0, deletions: 1),
            untracked: WorkspaceLineCounts(additions: 2, deletions: 0)
        ])
    }

    func testChangeLineCountsIncludeDeletionsFromTheSourceOfARewrittenRename() throws {
        let location = try sandbox.repository("repo", files: ["before.txt": "first\nsecond\n"])
        try sandbox.sh("git mv before.txt after.txt", in: "repo")
        try sandbox.write(["after.txt": "three\nfour\nfive\n"], in: "repo")

        let changes = try WorkspaceFiles.listing(at: location).changes
        XCTAssertEqual(changes.first?.originalPath, "before.txt")
        XCTAssertEqual(try WorkspaceFiles.changeLineCounts(at: location, changes: changes), [
            "after.txt": WorkspaceLineCounts(additions: 3, deletions: 2)
        ])
    }

    func testChangesInSubdirectoryOpenRenamedDiffAndExcludeOutsidePaths() throws {
        let folder = "space \nroot"
        let edited = "modified \nname.txt"
        let untracked = "untracked \nname.txt"
        try sandbox.repository("repo", files: [
            folder + "/before.txt": "first\nsecond\n",
            folder + "/" + edited: "old\n",
            folder + "/moved out.txt": "leave\n",
            "moved in.txt": "arrive\n",
            "outside.txt": "outside\n"
        ])
        let prefix = WorkspaceFiles.quote(folder)
        try sandbox.sh("""
            git mv \(prefix)/before.txt \(prefix)/after.txt &&
            git mv \(prefix)/'moved out.txt' 'outside move.txt' &&
            git mv 'moved in.txt' \(prefix)/'moved in.txt'
            """, in: "repo")
        try sandbox.write(["outside.txt": "edited outside\n"], in: "repo")
        try sandbox.write(["after.txt": "three\nfour\nfive\n", edited: "changed\n", untracked: "new\n"],
                          in: "repo/" + folder)

        let location = sandbox.location("repo/" + folder)
        let changes = try WorkspaceFiles.listing(at: location).changes
        XCTAssertEqual(Set(changes.map(\.path)), ["after.txt", edited, untracked, "moved in.txt", "moved out.txt"])
        let rename = try XCTUnwrap(changes.first { $0.path == "after.txt" })
        XCTAssertEqual(rename.originalPath, "before.txt")
        XCTAssertTrue(changes.filter { $0.path.hasPrefix("moved ") }.allSatisfy { $0.originalPath == nil })
        XCTAssertEqual(try WorkspaceFiles.changeLineCounts(at: location, changes: changes), [
            "after.txt": WorkspaceLineCounts(additions: 3, deletions: 2),
            edited: WorkspaceLineCounts(additions: 1, deletions: 1),
            untracked: WorkspaceLineCounts(additions: 1, deletions: 0),
            "moved in.txt": WorkspaceLineCounts(additions: 1, deletions: 0),
            "moved out.txt": WorkspaceLineCounts(additions: 0, deletions: 1)
        ])
        let patch = try XCTUnwrap(WorkspaceFiles.diff(rename.path, at: location)[.all])
        XCTAssertTrue(patch.contains("+three\n+four\n+five"), patch)
        XCTAssertEqual(try WorkspaceFiles.quickOpenFiles(at: location).changes[edited], .modified)
    }

    func testChangeLineCountsBeforeTheFirstCommitUseTheWorkingFile() throws {
        try sandbox.sh("git init -q fresh")
        try sandbox.write(["a.txt": "staged\n"], in: "fresh")
        try sandbox.sh("git add a.txt", in: "fresh")
        try sandbox.write(["a.txt": "current\nsecond\n"], in: "fresh")

        let location = sandbox.location("fresh")
        let changes = try WorkspaceFiles.listing(at: location).changes
        XCTAssertEqual(try WorkspaceFiles.changeLineCounts(at: location, changes: changes),
                       ["a.txt": WorkspaceLineCounts(additions: 2, deletions: 0)])
    }

    func testListingShowsIgnoredFilesAndIgnoredFoldersWithoutTheirContents() throws {
        let repo = try sandbox.repository("repo", files: [".gitignore": "*.log\nnode_modules/\n", "a/y.txt": "y\n"])
        try sandbox.write(["a/x.log": "x", "b/z.log": "z", "node_modules/pkg/index.js": "i", "node_modules/.bin/tool": "t",
                           "debug.log": "d"], in: "repo")
        let listing = try WorkspaceFiles.listing(at: repo)
        XCTAssertEqual(listing.files, [".gitignore", "a/x.log", "a/y.txt", "debug.log"])
        XCTAssertEqual(listing.totalFiles, 4)
        // Git lists b/ and b/z.log; the folder stands for both.
        XCTAssertEqual(listing.ignored.directories, ["b", "node_modules"])
        XCTAssertEqual(listing.ignored.files, ["a/x.log", "debug.log"])
        XCTAssertTrue(listing.ignored.contains("node_modules/pkg/index.js"))
        XCTAssertFalse(listing.ignored.contains("a/y.txt"))
        XCTAssertTrue(listing.changes.isEmpty, "ignored files are not changes")

        let modules = try WorkspaceFiles.folderContents("node_modules", at: repo)
        XCTAssertEqual(modules.directories.sorted(), ["node_modules/.bin", "node_modules/pkg"])
        XCTAssertEqual(modules.files, [])
        XCTAssertEqual(try WorkspaceFiles.folderContents("node_modules/pkg", at: repo).files, ["node_modules/pkg/index.js"])
        XCTAssertFalse(try WorkspaceFiles.folderContents("", at: repo).directories.contains(".git"))
    }

    /// Git lists an untracked folder holding another repository, such as an agent's worktree, as
    /// "folder/" without descending into it. Such an entry once failed the whole listing.
    func testNestedRepositoriesAreListedAsFoldersReadWhenExpanded() throws {
        let repo = try nestedRepositories()
        let listing = try WorkspaceFiles.listing(at: repo)
        XCTAssertEqual(listing.files, [".gitignore", "a.txt", "dir/b.txt"])
        XCTAssertEqual(listing.nestedRepositories, [".claude/worktrees/feature x", "nested repo", "ünï"])
        XCTAssertEqual(listing.ignored.directories, ["ignored"])
        XCTAssertEqual(listing.totalFiles, 3)
        let kinds = WorkspaceExplorer.directoryKinds(listing.changes)
        XCTAssertEqual(kinds["nested repo"], .untracked)
        XCTAssertEqual(kinds[".claude/worktrees/feature x"], .untracked)
        XCTAssertEqual(kinds[".claude"], .untracked)

        XCTAssertEqual(try WorkspaceFiles.folderContents("nested repo", at: repo).files, ["nested repo/f.txt"])
        let worktree = try WorkspaceFiles.folderContents(".claude/worktrees/feature x", at: repo)
        XCTAssertEqual(worktree.files.sorted(), [".claude/worktrees/feature x/.gitignore", ".claude/worktrees/feature x/a.txt"])
        XCTAssertEqual(worktree.directories, [".claude/worktrees/feature x/dir"])

        for includeIgnored in [false, true] {
            let files = try WorkspaceFiles.quickOpenFiles(at: repo, includeIgnored: includeIgnored).files
            XCTAssertEqual(files.filter { $0.hasSuffix("/") }, [], "ignored: \(includeIgnored)")
            XCTAssertTrue(files.contains("a.txt"))
        }

        // Once added it is a gitlink, which Git lists like a submodule, without a slash.
        try sandbox.sh("git add '.claude/worktrees/feature x' 2>/dev/null", in: "repo")
        let added = try WorkspaceFiles.listing(at: repo)
        XCTAssertEqual(added.nestedRepositories, ["nested repo", "ünï"])
        XCTAssertTrue(added.files.contains(".claude/worktrees/feature x"))
    }

    /// A repository with untracked nested repositories at its root, a worktree in an untracked
    /// folder, and a repository inside an ignored folder.
    private func nestedRepositories() throws -> WorkspaceFileLocation {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "dir/b.txt": "b\n", ".gitignore": "ignored/\n"])
        try sandbox.write(["nested repo/f.txt": "f\n", "ignored/inner/g.txt": "g\n"], in: "repo")
        try sandbox.sh("git init -q 'nested repo' && git init -q ignored/inner && git init -q ünï"
                       + " && mkdir -p .claude/worktrees && git worktree add -q -b feature '.claude/worktrees/feature x'",
                       in: "repo")
        return repo
    }

    func testFolderContentsStayInsideTheSpace() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.write(["outside/secret.txt": "s"], in: ".")
        try sandbox.sh("ln -s ../outside escape && ln -s a.txt link.txt", in: "repo")
        for path in ["../outside", "escape", "escape/..", "/etc"] {
            XCTAssertThrowsError(try WorkspaceFiles.folderContents(path, at: repo), path)
        }
        let root = try WorkspaceFiles.folderContents("", at: repo)
        XCTAssertTrue(root.files.contains("link.txt"))
        XCTAssertTrue(root.directories.contains("escape"))
        XCTAssertEqual(root.symbolicLinks["escape"], WorkspaceSymbolicLink(target: "../outside", isDirectory: true))
    }

    func testListingWithoutGitIncludesSymbolicLinksWithoutFollowingDirectories() throws {
        try sandbox.write(["plain/a.txt": "a", "plain/sub/c.txt": "c"], in: ".")
        try sandbox.sh("ln -s /etc/hosts outside && ln -s sub alias && ln -s missing broken", in: "plain")
        let listing = try WorkspaceFiles.listing(at: sandbox.location("plain"))
        XCTAssertFalse(listing.hasGit)
        XCTAssertEqual(listing.files, ["a.txt", "alias", "broken", "outside", "sub/c.txt"])
        XCTAssertEqual(listing.symbolicLinks["alias"], WorkspaceSymbolicLink(target: "sub", isDirectory: true))
        XCTAssertEqual(listing.symbolicLinks["broken"], WorkspaceSymbolicLink(target: "missing", isDirectory: false))
        XCTAssertTrue(listing.changes.isEmpty)
    }

    func testGitListingKeepsUnicodeAndLongSymbolicLinkTargets() throws {
        let repo = try sandbox.repository("repo", files: ["café.txt": "text\n"])
        let longTarget = String(repeating: "a", count: 900)
        try sandbox.sh("ln -s 'café.txt' 'lien 👩🏽‍💻' && ln -s " + WorkspaceFiles.quote(longTarget) + " long-link", in: "repo")
        let links = try WorkspaceFiles.listing(at: repo).symbolicLinks
        XCTAssertEqual(links["lien 👩🏽‍💻"], WorkspaceSymbolicLink(target: "café.txt", isDirectory: false))
        XCTAssertEqual(links["long-link"], WorkspaceSymbolicLink(target: longTarget, isDirectory: false))
    }

    func testListingIdentifiesTrackedIgnoredAndBrokenLinks() throws {
        let repo = try sandbox.repository("repo", files: [".gitignore": "ignored*\n", "dir/a.txt": "a\n"])
        try sandbox.sh("ln -s dir/a.txt tracked && git add tracked && git commit -qm Link"
                       + " && ln -s dir folder && ln -s missing broken && ln -s dir ignored-folder", in: "repo")
        let listing = try WorkspaceFiles.listing(at: repo)
        XCTAssertEqual(listing.symbolicLinks, [
            "tracked": WorkspaceSymbolicLink(target: "dir/a.txt", isDirectory: false),
            "folder": WorkspaceSymbolicLink(target: "dir", isDirectory: true),
            "broken": WorkspaceSymbolicLink(target: "missing", isDirectory: false),
            "ignored-folder": WorkspaceSymbolicLink(target: "dir", isDirectory: true),
        ])
        XCTAssertFalse(listing.files.contains("folder/a.txt"), "Linked folders load only when expanded")
    }

    func testSavingThroughLinksPreservesTheLinkAndUpdatesTheTarget() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.write(["outside/secret.txt": "s\n"], in: ".")
        try sandbox.write(["dir/b.txt": "b\n"], in: "repo")
        try sandbox.sh("ln -s a.txt link.txt && ln -s dir internal && ln -s ../outside folder && ln -s missing broken", in: "repo")
        for (path, target) in [("link.txt", "a.txt"), ("internal/b.txt", "dir/b.txt")] {
            let file = try WorkspaceFiles.read(path, at: repo)
            _ = try WorkspaceFiles.save("new\n", path: path, expectedVersion: file.version, at: repo)
            XCTAssertEqual(try sandbox.read(target, in: "repo"), "new\n")
            XCTAssertThrowsError(try WorkspaceFiles.save("stale", path: path, expectedVersion: file.version, at: repo))
        }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.path("repo/link.txt")), "a.txt")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.path("repo/folder")), "../outside")
        XCTAssertThrowsError(try WorkspaceFiles.read("folder/secret.txt", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.save("escape", path: "folder/secret.txt",
                                                    expectedVersion: WorkspaceFiles.gitBlobHash(Data("s\n".utf8)), at: repo))
        XCTAssertEqual(try sandbox.read("outside/secret.txt", in: "."), "s\n")
        XCTAssertThrowsError(try WorkspaceFiles.read("broken", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.read("../outside/secret.txt", at: repo))
        try sandbox.sh("ln -s . loop && ln -s loop loop-again", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.folderContents("loop", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.folderContents("loop-again", at: repo))
    }

    // MARK: Staging and commits

    func testStageAndUnstageFilesAndFolders() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "a\n", "dir/b.txt": "b\n", "dir/c.txt": "c\n"])
        try sandbox.sh("echo x >> a.txt && echo x >> dir/b.txt && echo x >> dir/c.txt", in: "repo")

        try WorkspaceFiles.stage("dir", at: repo)
        XCTAssertEqual(try changes(repo), ["a.txt": " M", "dir/b.txt": "M ", "dir/c.txt": "M "])
        try WorkspaceFiles.unstage("", at: repo)
        XCTAssertEqual(try changes(repo), ["a.txt": " M", "dir/b.txt": " M", "dir/c.txt": " M"])
        try WorkspaceFiles.stage("", at: repo)
        XCTAssertEqual(try changes(repo), ["a.txt": "M ", "dir/b.txt": "M ", "dir/c.txt": "M "])

        XCTAssertThrowsError(try WorkspaceFiles.stage("../outside", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.stage("/etc", at: repo))
    }

    func testChangesActionsTreatSpaceRelativeFilenamesAsLiteral() throws {
        let path = "notes[1].txt"
        let sibling = "notes1.txt"
        let added = "notes[12].txt"
        try sandbox.repository("repo", files: ["sub/" + path: "original\n", "sub/" + sibling: "sibling original\n"])
        try sandbox.write([path: "selected edit\n", sibling: "sibling edit\n", added: "added contents\n"], in: "repo/sub")
        let location = sandbox.location("repo/sub")

        let patch = try XCTUnwrap(WorkspaceFiles.diff(path, at: location)[.all])
        XCTAssertTrue(patch.contains("+selected edit"), patch)
        XCTAssertFalse(patch.contains("sibling edit"), patch)

        try WorkspaceFiles.stage(path, at: location)
        XCTAssertEqual(try changes(location), [path: "M ", sibling: " M", added: "??"])
        try WorkspaceFiles.stage(sibling, at: location)
        try WorkspaceFiles.unstage(path, at: location)
        XCTAssertEqual(try changes(location), [path: " M", sibling: "M ", added: "??"])

        let trackedChange = try XCTUnwrap(WorkspaceFiles.listing(at: location).changes.first { $0.path == path })
        try WorkspaceFiles.discard(trackedChange, at: location)
        XCTAssertEqual(try sandbox.read(path, in: "repo/sub"), "original\n")

        let addedPatch = try XCTUnwrap(WorkspaceFiles.diff(added, at: location)[.all])
        XCTAssertTrue(addedPatch.contains("+added contents"), addedPatch)
        XCTAssertFalse(addedPatch.contains("sibling edit"), addedPatch)
        try WorkspaceFiles.stage(added, at: location)
        let addedChange = try XCTUnwrap(WorkspaceFiles.listing(at: location).changes.first { $0.path == added })
        try WorkspaceFiles.discard(addedChange, at: location)

        XCTAssertThrowsError(try sandbox.read(added, in: "repo/sub"))
        XCTAssertEqual(try sandbox.read(sibling, in: "repo/sub"), "sibling edit\n")
        XCTAssertEqual(try changes(location), [sibling: "M "])
    }

    func testDiscardRestoresHeadAndDeletesNewFiles() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "a\n", "b.txt": "b\n", "old.txt": "o\n", "gone.txt": "g\n"])
        try sandbox.sh("echo x >> a.txt && git add a.txt && echo y >> a.txt && echo new > new.txt && echo added > added.txt"
                       + " && git add added.txt && git mv old.txt renamed.txt && rm gone.txt", in: "repo")
        for change in try WorkspaceFiles.listing(at: repo).changes {
            try WorkspaceFiles.discard(change, at: repo)
        }
        XCTAssertEqual(try changes(repo), [:])
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "a\n")
        XCTAssertEqual(try sandbox.read("old.txt", in: "repo"), "o\n")
        XCTAssertEqual(try sandbox.read("gone.txt", in: "repo"), "g\n")
        XCTAssertThrowsError(try sandbox.read("new.txt", in: "repo"))
        XCTAssertThrowsError(try sandbox.read("added.txt", in: "repo"))
        XCTAssertThrowsError(try sandbox.read("renamed.txt", in: "repo"))
    }

    func testFileHistoryFollowsRenames() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "a\n", "b.txt": "b\n"])
        try sandbox.sh("echo x >> b.txt && git commit -qam 'Touch b' && git mv a.txt c.txt && git commit -qm 'Rename a'"
                       + " && echo y >> c.txt && git commit -qam 'Edit c'", in: "repo")
        let subjects = try WorkspaceFiles.fileHistory("c.txt", at: repo).map(\.subject)
        XCTAssertEqual(subjects.count, 3)
        XCTAssertEqual(Array(subjects.prefix(2)), ["Edit c", "Rename a"])
        XCTAssertThrowsError(try WorkspaceFiles.fileHistory("../x", at: repo))
    }

    func testCommitModesChooseWhatIsCommitted() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("echo more >> a.txt && echo new > new.txt", in: "repo")

        XCTAssertThrowsError(try WorkspaceFiles.commit(message: "  \n", mode: .staged, at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.commit(message: "Nothing staged", mode: .staged, at: repo))

        try WorkspaceFiles.commit(message: "Tracked\n\nBody text", mode: .tracked, at: repo)
        XCTAssertEqual(try changes(repo), ["new.txt": "??"])
        XCTAssertEqual(try sandbox.shownCommits(at: repo).first?.subject, "Tracked")

        try WorkspaceFiles.commit(message: "All", mode: .all, at: repo)
        XCTAssertEqual(try changes(repo), [:])

        try WorkspaceFiles.commit(message: "", mode: .amend, at: repo)
        var commits = try sandbox.shownCommits(at: repo)
        XCTAssertEqual(commits.map(\.subject), ["All", "Tracked", "Initial"])

        try WorkspaceFiles.commit(message: "Everything", mode: .amend, at: repo)
        commits = try sandbox.shownCommits(at: repo)
        XCTAssertEqual(commits.map(\.subject), ["Everything", "Tracked", "Initial"])
    }

    // MARK: Reading and saving

    func testSaveReplacesTheFileAndKeepsItsPermissions() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("chmod 755 a.txt", in: "repo")
        let file = try WorkspaceFiles.read("a.txt", at: repo)
        XCTAssertEqual(file.text, "one\n")
        XCTAssertEqual(file.version, WorkspaceFiles.gitBlobHash(Data("one\n".utf8)))

        let version = try WorkspaceFiles.save("two\n", path: "a.txt", expectedVersion: file.version, at: repo)
        XCTAssertEqual(version, WorkspaceFiles.gitBlobHash(Data("two\n".utf8)))
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "two\n")
        let attributes = try FileManager.default.attributesOfItem(atPath: sandbox.path("repo/a.txt"))
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: sandbox.path("repo"))
            .filter { $0.hasPrefix(".wooloo-") }
        XCTAssertEqual(leftovers, [])
    }

    func testSaveRejectsAFileChangedSinceItWasRead() throws {
        let repo = try sandbox.repository("repo")
        let file = try WorkspaceFiles.read("a.txt", at: repo)
        try sandbox.write(["a.txt": "changed elsewhere\n"], in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.save("mine\n", path: "a.txt", expectedVersion: file.version, at: repo)) {
            XCTAssertTrue($0.localizedDescription.contains("changed on disk"))
        }
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "changed elsewhere\n")

        let tooLarge = String(repeating: "x", count: WorkspaceFiles.maximumFileBytes + 1)
        let current = try WorkspaceFiles.read("a.txt", at: repo).version
        XCTAssertThrowsError(try WorkspaceFiles.save(tooLarge, path: "a.txt", expectedVersion: current, at: repo))
    }

    func testSaveRejectsChangesWhilePreparingReplacement() throws {
        let repo = try sandbox.repository("repo")
        let version = try WorkspaceFiles.read("a.txt", at: repo).version
        for edit in ["printf 'external\\n' > a.txt", "printf 'external\\n' > replacement && mv replacement a.txt", "rm a.txt"] {
            try sandbox.write(["a.txt": "one\n"], in: "repo")
            XCTAssertThrowsError(try WorkspaceFiles.save("mine\n", path: "a.txt", expectedVersion: version,
                                                       at: repo, afterPreparingLocalReplacement: {
                _ = try self.sandbox.sh(edit, in: "repo")
            }))
            if FileManager.default.fileExists(atPath: sandbox.path("repo/a.txt")) {
                XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "external\n")
            }
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("repo"))
                .contains { $0.hasPrefix(".wooloo-") })
        }
    }

    func testSaveAcceptsReplacementWithIdenticalContents() throws {
        let repo = try sandbox.repository("repo")
        let version = try WorkspaceFiles.read("a.txt", at: repo).version
        let saved = try WorkspaceFiles.save("mine\n", path: "a.txt", expectedVersion: version,
                                            at: repo, afterPreparingLocalReplacement: {
            _ = try self.sandbox.sh("cp a.txt replacement && mv replacement a.txt", in: "repo")
        })
        XCTAssertEqual(saved, WorkspaceFiles.gitBlobHash(Data("mine\n".utf8)))
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "mine\n")
    }

    func testSaveRejectsSymlinkRetargetWhilePreparingReplacement() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "one\n"])
        try sandbox.sh("ln -s a.txt link.txt", in: "repo")
        let version = try WorkspaceFiles.read("link.txt", at: repo).version
        XCTAssertThrowsError(try WorkspaceFiles.save("mine\n", path: "link.txt", expectedVersion: version,
                                                   at: repo, afterPreparingLocalReplacement: {
            _ = try self.sandbox.sh("rm link.txt && ln -s b.txt link.txt", in: "repo")
        }))
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "one\n")
        XCTAssertEqual(try sandbox.read("b.txt", in: "repo"), "one\n")
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("repo"))
            .contains { $0.hasPrefix(".wooloo-") })
    }

    func testSaveIntoAReadOnlyFolderNamesTheFile() throws {
        let repo = try sandbox.repository("repo")
        let file = try WorkspaceFiles.read("a.txt", at: repo)
        try sandbox.sh("chmod 555 .", in: "repo")
        defer { _ = try? sandbox.sh("chmod 755 .", in: "repo") }
        XCTAssertThrowsError(try WorkspaceFiles.save("two\n", path: "a.txt", expectedVersion: file.version, at: repo)) {
            XCTAssertEqual($0.localizedDescription, "You don’t have permission to save the file “a.txt” in the folder “repo”.")
        }
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "one\n")
    }

    func testReadRefusesFilesItCannotEditSafely() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "a\n", "dir/b.txt": "b\n"])
        try sandbox.sh("""
            printf 'a\\000b' > binary.dat
            printf '\\377\\376' > latin.txt
            head -c \(WorkspaceFiles.maximumFileBytes + 1) /dev/zero | tr '\\000' x > large.txt
            ln -s /etc/hosts escape.txt
            ln -s a.txt inside.txt
            """, in: "repo")
        for path in ["binary.dat", "latin.txt", "large.txt", "escape.txt", "dir", "missing.txt", "../repo/a.txt", "/etc/hosts"] {
            XCTAssertThrowsError(try WorkspaceFiles.read(path, at: repo), path)
        }
        XCTAssertEqual(try WorkspaceFiles.read("inside.txt", at: repo).text, "a\n")
        XCTAssertThrowsError(try WorkspaceFiles.save("x", path: "escape.txt",
                                                     expectedVersion: WorkspaceFiles.gitBlobHash(Data()), at: repo))
    }

    func testReadClassifiesLargeBinaryFilesAsBinaryAndLargeTextAsTooLarge() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "a\n"])
        var largePptx = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x06, 0x00])
        largePptx.append(Data(repeating: 0x41, count: WorkspaceFiles.maximumFileBytes + 64))
        try largePptx.write(to: URL(fileURLWithPath: repo.absolutePath("deck.pptx")))

        // Place a 4-byte emoji right across the 8 KiB binary-probe boundary.
        var largeUTF8 = Data(repeating: 0x61, count: WorkspaceFiles.binaryProbeBytes - 2)
        largeUTF8.append(contentsOf: "😀".utf8)
        largeUTF8.append(Data(repeating: 0x62, count: WorkspaceFiles.maximumFileBytes))
        try largeUTF8.write(to: URL(fileURLWithPath: repo.absolutePath("large-utf8.txt")))

        XCTAssertThrowsError(try WorkspaceFiles.read("deck.pptx", at: repo)) { error in
            XCTAssertEqual(error as? WorkspaceFileError, .binary)
        }
        XCTAssertThrowsError(try WorkspaceFiles.read("large-utf8.txt", at: repo)) { error in
            XCTAssertEqual(error as? WorkspaceFileError, .fileTooLarge)
        }
        XCTAssertFalse(WorkspaceFiles.isBinaryData(Data(largeUTF8.prefix(WorkspaceFiles.binaryProbeBytes)), truncated: true))
        XCTAssertTrue(WorkspaceFiles.isBinaryData(Data([0xFF, 0xFE, 0x61]), truncated: true))
        XCTAssertTrue(WorkspaceFiles.isBinaryData(Data([0x61, 0x00, 0x62]), truncated: false))
    }

    // MARK: Diffs

    func testFileWithStagedAndUnstagedChangesHasThreeDiffs() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "1\n2\n3\n"])
        try sandbox.sh("printf 'ONE\\n2\\n3\\n' > a.txt && git add a.txt && printf 'ONE\\n2\\nTHREE\\n' > a.txt", in: "repo")

        let patches = try WorkspaceFiles.diff("a.txt", at: repo)
        XCTAssertEqual(Set(patches.keys), [.all, .staged, .unstaged])
        XCTAssertTrue(patches[.staged]!.contains("+ONE"))
        XCTAssertFalse(patches[.staged]!.contains("+THREE"))
        XCTAssertTrue(patches[.unstaged]!.contains("+THREE"))
        XCTAssertFalse(patches[.unstaged]!.contains("+ONE"))
        XCTAssertTrue(patches[.all]!.contains("+ONE") && patches[.all]!.contains("+THREE"))

        let staged = WorkspaceFiles.diffSides("a.txt", originalPath: nil, commit: nil, scope: .staged, at: repo)
        XCTAssertEqual(staged.old, "1\n2\n3\n")
        XCTAssertEqual(staged.new, "ONE\n2\n3\n")
        let unstaged = WorkspaceFiles.diffSides("a.txt", originalPath: nil, commit: nil, scope: .unstaged, at: repo)
        XCTAssertEqual(unstaged.old, "ONE\n2\n3\n")
        XCTAssertEqual(unstaged.new, "ONE\n2\nTHREE\n")
    }

    func testDiffBeforeTheFirstCommitComparesWithAnEmptyTree() throws {
        try sandbox.sh("git init -q -b main fresh")
        try sandbox.configure("fresh")
        try sandbox.sh("echo a > a.txt && git add a.txt && echo b > a.txt", in: "fresh")
        let patches = try WorkspaceFiles.diff("a.txt", at: sandbox.location("fresh"))
        XCTAssertEqual(Set(patches.keys), [.all, .staged, .unstaged])
        XCTAssertTrue(patches[.all]!.contains("+b"))
        XCTAssertFalse(patches[.all]!.contains("+a"))
    }

    /// An untracked file has no Git diff; the app builds one that adds every line.
    func testUntrackedFileDiffAddsEachLine() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.write(["new.txt": "x\ny\n", "partial.txt": "last"], in: "repo")

        let lines = ParsedDiff(try WorkspaceFiles.diff("new.txt", at: repo)[.all]!).files[0].hunks[0].lines
        XCTAssertEqual(lines.map(\.text), ["x", "y"])
        XCTAssertEqual(lines.map(\.newNumber), [1, 2])

        let partial = ParsedDiff(try WorkspaceFiles.diff("partial.txt", at: repo)[.all]!).files[0].hunks[0].lines
        XCTAssertEqual(partial.map(\.text), ["last"])
        XCTAssertTrue(partial[0].missingNewline)
    }

    // MARK: History

    func testRepositoryHistoryAndCommitFiles() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "old name.txt": "same text\nfor rename\n"])
        try sandbox.sh("git mv 'old name.txt' 'new name.txt' && echo two >> a.txt && git commit -qam Second && git branch feature",
                       in: "repo")

        let listing = try WorkspaceFiles.repository(at: repo)
        XCTAssertEqual(listing.root, sandbox.path("repo"))
        let commits = try sandbox.shownCommits(at: repo)
        XCTAssertEqual(commits.map(\.subject), ["Second", "Initial"])
        XCTAssertEqual(listing.branches.map(\.name), ["feature", "main"])
        XCTAssertEqual(listing.branches.first { $0.isCurrent }?.name, "main")
        XCTAssertEqual(listing.worktrees.map(\.path), [sandbox.path("repo")])

        let head = commits[0].id
        let files = try WorkspaceFiles.commitFiles(head, at: repo)
        XCTAssertEqual(files.map(\.path), ["a.txt", "new name.txt"])
        XCTAssertEqual(files.map(\.status), ["M", "R"])
        XCTAssertEqual(files[1].originalPath, "old name.txt")
        XCTAssertEqual(files[0].additions, 1)

        let rename = try WorkspaceFiles.commitDiff(head, path: "new name.txt", originalPath: "old name.txt", at: repo)
        XCTAssertTrue(rename.contains("rename from old name.txt"))
        let sides = WorkspaceFiles.diffSides("a.txt", originalPath: nil, commit: head, scope: .all, at: repo)
        XCTAssertEqual(sides.old, "one\n")
        XCTAssertEqual(sides.new, "one\ntwo\n")

        // The first commit has no parent: its files are all added.
        let root = commits[1].id
        XCTAssertEqual(try WorkspaceFiles.commitFiles(root, at: repo).map(\.status), ["A", "A"])
        XCTAssertNil(WorkspaceFiles.diffSides("a.txt", originalPath: nil, commit: root, scope: .all, at: repo).old)

        XCTAssertThrowsError(try WorkspaceFiles.commitFiles("HEAD", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.commitDiff(head, path: "../a.txt", originalPath: nil, at: repo))
    }

    /// Processes started from Swift concurrency all at once must all finish. The cooperative pool
    /// has a thread per core; a process that waited there on work queued to a global queue could
    /// starve that queue and hang every load, as happened on CI's small runners.
    func testManyConcurrentProcessesFinish() throws {
        let count = ProcessInfo.processInfo.activeProcessorCount * 4
        let runs = DispatchGroup()
        let finished = Locked(0)
        // Run on Swift's cooperative threads, as the app's loads do, but waited on from this test's
        // own thread: awaiting would need a cooperative thread too, so a regression would hang the
        // test instead of failing it. The app no longer blocks the pool (`run` is unavailable from
        // async code), so a synchronous closure does it here on purpose.
        let runOnce: @Sendable () -> Data? = {
            try? WorkspaceFiles.run("/bin/sh", ["-c", "sleep 0.3; echo out; echo err >&2"], limit: 1_000)
        }
        for _ in 0..<count {
            runs.enter()
            Task.detached {
                let output = runOnce()
                if output == Data("out\n".utf8) { finished.withLock { $0 += 1 } }
                runs.leave()
            }
        }
        XCTAssertEqual(runs.wait(timeout: .now() + 20), .success, "Every process finished")
        XCTAssertEqual(finished.value, count)
    }

    /// Loads run through `BlockingWork` leave Swift's cooperative threads free: with more slow
    /// loads than there are cores, some running and the rest waiting for a slot, an unrelated
    /// async task still runs at once.
    func testSlowProcessLoadsLeaveCooperativeThreadsFree() throws {
        let count = max(ProcessInfo.processInfo.activeProcessorCount, BlockingWork.limit) * 3
        // The loads stay blocked until the check is done, however slow the machine; on a
        // regression they hold the pool and the check fails at its timeout instead of hanging.
        let gate = DispatchSemaphore(value: 0)
        var opened = false
        func open() {
            guard !opened else { return }
            opened = true
            for _ in 0..<count { gate.signal() }
        }
        defer { open() }
        let runs = DispatchGroup()
        let finished = Locked(0)
        for _ in 0..<count {
            runs.enter()
            Task.detached {
                let output = try? await BlockingWork.run(priority: .utility) {
                    gate.wait()
                    return try WorkspaceFiles.run("/bin/sh", ["-c", "echo out"], limit: 1_000)
                }
                if output == Data("out\n".utf8) { finished.withLock { $0 += 1 } }
                runs.leave()
            }
        }
        Thread.sleep(forTimeInterval: 0.3)
        // Waited on from this test's own thread, so a regression fails instead of hanging.
        let progressed = DispatchSemaphore(value: 0)
        Task.detached {
            await Task.yield()
            progressed.signal()
        }
        XCTAssertEqual(progressed.wait(timeout: .now() + 10), .success, "An unrelated task ran while the loads did")
        open()
        XCTAssertEqual(runs.wait(timeout: .now() + 30), .success, "Every load finished")
        XCTAssertEqual(finished.value, count)
    }

    /// A command that prints while it reads its input, beyond what a pipe holds, finishes; and one
    /// that exits before reading its input reports its failure instead of ending the app.
    func testInputAndOutputLargerThanAPipe() throws {
        let input = Data(repeating: UInt8(ascii: "x"), count: 1_000_000)
        let echoed = try WorkspaceFiles.run("/bin/cat", [], input: input, limit: 2_000_000, timeout: 10)
        XCTAssertEqual(echoed.count, input.count)
        XCTAssertThrowsError(try WorkspaceFiles.run("/bin/sh", ["-c", "exit 3"], input: input, limit: 1_000, timeout: 10))
        // Exits successfully without reading its input: the failed write is reported.
        XCTAssertThrowsError(try WorkspaceFiles.run("/bin/sh", ["-c", "exec 0<&-; sleep 0.1; exit 0"],
                                                    input: input, limit: 1_000, timeout: 10))
    }

    /// A background process that keeps stderr open does not hold the command's result.
    func testBackgroundProcessDoesNotHoldTheResult() throws {
        let started = Date()
        let output = try WorkspaceFiles.run("/bin/sh", ["-c", "sleep 30 >/dev/null & echo done"], limit: 1_000, timeout: 10)
        XCTAssertEqual(output, Data("done\n".utf8))
        XCTAssertLessThan(Date().timeIntervalSince(started), 8)
    }

    /// A command's result comes back as soon as it exits, also on a thread whose run loop has a
    /// source, as the main thread's does. `Process.waitUntilExit()` runs that run loop and
    /// notices the exit only when a turn of it ends, which here came about 65 ms after the exit,
    /// while on a thread without sources it returned at once. Compared with such a thread, so a
    /// slow machine slows both.
    func testResultComesBackWhenTheCommandExits() throws {
        func medianMillis(withRunLoopSource: Bool) -> Double? {
            let millis = OSAllocatedUnfairLock(initialState: [Double]())
            let finished = DispatchSemaphore(value: 0)
            Thread {
                let timer = Timer(timeInterval: 3_600, repeats: false) { _ in }
                if withRunLoopSource { RunLoop.current.add(timer, forMode: .default) }
                for _ in 0..<15 {
                    let started = DispatchTime.now().uptimeNanoseconds
                    let output = try? WorkspaceFiles.run("/bin/sh", ["-c", "echo out"], limit: 1_000)
                    millis.withLock { $0.append(output == Data("out\n".utf8) ? Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6 : .infinity) }
                }
                timer.invalidate()
                finished.signal()
            }.start()
            guard finished.wait(timeout: .now() + 20) == .success else { return nil }
            return millis.withLock { $0.sorted()[$0.count / 2] }
        }
        guard let plain = medianMillis(withRunLoopSource: false), let withSource = medianMillis(withRunLoopSource: true) else {
            return XCTFail("The commands did not finish")
        }
        XCTAssertLessThan(withSource - plain, 25, "Median \(Int(withSource)) ms with a run loop source, \(Int(plain)) ms without")
    }

    /// A command that ignores SIGTERM is killed once its timeout has passed, rather than holding
    /// the caller until it ends.
    func testTimedOutCommandThatIgnoresTerminationIsKilled() {
        let started = Date()
        XCTAssertThrowsError(try WorkspaceFiles.run("/bin/sh", ["-c", "trap '' TERM; exec sleep 30"], limit: 1_000, timeout: 0.5))
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    // MARK: Branches and worktrees

    func testDeletesOnlyMergedLocalBranchesOutsideWorktrees() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            git switch -qc merged && git commit -q --allow-empty -m merged &&
            git switch -q main && git merge -q --ff-only merged &&
            git branch checked-out && git worktree add -q ../linked checked-out &&
            git switch -qc unmerged && git commit -q --allow-empty -m unmerged
            """, in: "repo")
        let listing = try WorkspaceFiles.repository(at: repo)
        XCTAssertEqual(Set(listing.branchDeletions.values.map(\.ref)), ["refs/heads/merged"])
        let deletion = try XCTUnwrap(listing.branchDeletions[Data("refs/heads/merged".utf8)])

        try sandbox.sh("git branch -f merged unmerged", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(deletion, at: repo))
        XCTAssertEqual(try sandbox.sh("git rev-parse merged", in: "repo"),
                       try sandbox.sh("git rev-parse unmerged", in: "repo"))

        try sandbox.sh("git branch -f merged main && git branch --set-upstream-to=main merged", in: "repo")
        try WorkspaceFiles.deleteBranch(deletion, at: repo)
        XCTAssertThrowsError(try sandbox.sh("git show-ref --verify refs/heads/merged", in: "repo"))
        XCTAssertThrowsError(try sandbox.sh("git config --get branch.merged.merge", in: "repo"))
    }

    func testDeletesMergedRemoteBranchOnServerAndRejectsStaleTip() throws {
        try sandbox.sh("git init -q --bare -b trunk server.git")
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            git branch -m trunk &&
            git remote add team/origin ../server.git &&
            git switch -qc topic/merged && git commit -q --allow-empty -m merged &&
            git push -q team/origin topic/merged:trunk topic/merged &&
            git remote set-head team/origin trunk &&
            git switch -qc topic/unmerged && git commit -q --allow-empty -m unmerged &&
            git push -q team/origin topic/unmerged &&
            git switch -q trunk
            """, in: "repo")
        let listing = try WorkspaceFiles.repository(at: repo)
        let remoteRef = "refs/remotes/team/origin/topic/merged"
        // The topic is merged on the server even though the local trunk is behind.
        XCTAssertEqual(Set(listing.branchDeletions.values.map(\.ref)), ["refs/heads/topic/merged", remoteRef])
        let deletion = try XCTUnwrap(listing.branchDeletions[Data(remoteRef.utf8)])

        try sandbox.sh("git update-ref refs/heads/topic/merged refs/heads/topic/unmerged", in: "server.git")
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(deletion, at: repo))
        XCTAssertEqual(try sandbox.sh("git rev-parse topic/merged", in: "server.git"),
                       try sandbox.sh("git rev-parse topic/unmerged", in: "server.git"))

        try sandbox.sh("git update-ref refs/heads/topic/merged refs/heads/trunk", in: "server.git")
        try WorkspaceFiles.deleteBranch(deletion, at: repo)
        XCTAssertThrowsError(try sandbox.sh("git show-ref --verify refs/heads/topic/merged", in: "server.git"))
        XCTAssertThrowsError(try sandbox.sh("git show-ref --verify " + remoteRef, in: "repo"))
        XCTAssertNoThrow(try sandbox.sh("git show-ref --verify refs/heads/topic/merged", in: "repo"))
    }

    func testOffersUnmergedBranchesApartFromMergedOnesAndNeverProtectedOnes() throws {
        try sandbox.sh("git init -q --bare -b main server.git")
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            git remote add origin ../server.git && git push -q origin main && git remote set-head origin main &&
            git branch merged &&
            for name in topic linked staging; do
                git switch -qc $name main && git commit -q --allow-empty -m $name && git push -q origin $name
            done
            git switch -q main && git commit -q --allow-empty -m ahead &&
            git worktree add -q ../linked linked && git switch -qc current
            """, in: "repo")
        let listing = try WorkspaceFiles.repository(at: repo)
        XCTAssertEqual(Set(listing.branchDeletions.values.map(\.ref)), ["refs/heads/merged"])
        XCTAssertEqual(Set(listing.unmergedBranches.values.map(\.ref)),
                       ["refs/heads/topic", "refs/remotes/origin/topic", "refs/remotes/origin/linked"])
        XCTAssertEqual(Set(listing.unmergedBranches.values.map(\.base)), ["refs/remotes/origin/main"])
        for ref in ["refs/heads/main", "refs/heads/staging", "refs/heads/linked", "refs/heads/current", "refs/remotes/origin/main"] {
            XCTAssertThrowsError(try WorkspaceFiles.unmergedDeletion(of: Data(ref.utf8), at: repo), ref)
        }
    }

    func testDeletesAnUnmergedLocalBranchOnlyAsItWasConfirmed() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            git switch -qc topic && git commit -q --allow-empty -m one && git tag kept &&
            git commit -q --allow-empty -m two && git switch -q main && git branch copy topic
            """, in: "repo")
        let ref = Data("refs/heads/topic".utf8)
        let shared = try WorkspaceFiles.unmergedDeletion(of: ref, at: repo)
        XCTAssertEqual(shared.unmerged, WorkspaceUnmergedCommits(count: 2, unique: 0), "copy has them all")

        // The branch that kept the commits goes away while the confirmation is open.
        try sandbox.sh("git branch -qD copy", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(shared, at: repo))
        let confirmed = try WorkspaceFiles.unmergedDeletion(of: ref, at: repo)
        XCTAssertEqual(confirmed.unmerged, WorkspaceUnmergedCommits(count: 2, unique: 1), "a tag has the first")

        // So does a new commit.
        let tip = try sandbox.sh("git rev-parse topic", in: "repo").trimmingCharacters(in: .newlines)
        try sandbox.sh("git switch -q topic && git commit -q --allow-empty -m three && git switch -q main", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(confirmed, at: repo))
        XCTAssertNoThrow(try sandbox.sh("git show-ref --verify refs/heads/topic", in: "repo"))

        // A deletion for a merged branch cannot be used for one that is not.
        try sandbox.sh("git branch -f topic \(tip)", in: "repo")
        var unwarned = confirmed
        unwarned.unmerged = nil
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(unwarned, at: repo))

        try sandbox.sh("git worktree add -q ../linked topic", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(confirmed, at: repo), "checked out")
        try sandbox.sh("git worktree remove ../linked", in: "repo")

        try WorkspaceFiles.deleteBranch(confirmed, at: repo)
        XCTAssertThrowsError(try sandbox.sh("git show-ref --verify refs/heads/topic", in: "repo"))
    }

    func testDeletesAnUnmergedRemoteBranchOnTheServerAndRejectsAStaleTip() throws {
        try sandbox.sh("git init -q --bare -b main server.git")
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            git remote add origin ../server.git && git push -q origin main && git remote set-head origin main &&
            git switch -qc topic && git commit -q --allow-empty -m one && git push -q origin topic && git switch -q main
            """, in: "repo")
        let ref = "refs/remotes/origin/topic"
        XCTAssertEqual(try WorkspaceFiles.unmergedDeletion(of: Data(ref.utf8), at: repo).unmerged,
                       WorkspaceUnmergedCommits(count: 1, unique: 0), "the local branch has it")
        try sandbox.sh("git branch -qD topic", in: "repo")
        let deletion = try WorkspaceFiles.unmergedDeletion(of: Data(ref.utf8), at: repo)
        XCTAssertEqual(deletion.unmerged, WorkspaceUnmergedCommits(count: 1, unique: 1))

        // Someone pushed since the last fetch.
        let tip = try sandbox.sh("git rev-parse topic", in: "server.git").trimmingCharacters(in: .newlines)
        try sandbox.sh("git update-ref refs/heads/topic main", in: "server.git")
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(deletion, at: repo))
        XCTAssertNoThrow(try sandbox.sh("git show-ref --verify refs/heads/topic", in: "server.git"))

        // Nor can the server's default branch go, whatever the cached one says.
        try sandbox.sh("git update-ref refs/heads/topic \(tip) && git symbolic-ref HEAD refs/heads/topic", in: "server.git")
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(deletion, at: repo))
        try sandbox.sh("git symbolic-ref HEAD refs/heads/main", in: "server.git")

        try WorkspaceFiles.deleteBranch(deletion, at: repo)
        XCTAssertThrowsError(try sandbox.sh("git show-ref --verify refs/heads/topic", in: "server.git"))
        XCTAssertThrowsError(try sandbox.sh("git show-ref --verify " + ref, in: "repo"))
    }

    func testAWorktreesRemovalSaysWhichCommitsAreNotMergedOrInNoBranch() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            git worktree add -q -b topic ../topic && git worktree add -q -b clean '../clean one' &&
            git worktree add -q --detach ../loose
            """, in: "repo")
        try sandbox.sh("git commit -q --allow-empty -m one", in: "topic")
        try sandbox.sh("git commit -q --allow-empty -m loose && git commit -q --allow-empty -m two", in: "loose")
        func removal(_ name: String) throws -> WorkspaceWorktreeRemoval {
            let trees = try WorkspaceFiles.repository(at: repo).worktrees
            return WorkspaceFiles.worktreeRemoval(try XCTUnwrap(trees.first { $0.path == sandbox.path(name) }), at: repo)
        }
        XCTAssertEqual(try removal("topic").commits?.count, 1)
        XCTAssertEqual(try removal("topic").base, "refs/heads/main")
        XCTAssertEqual(try removal("clean one").commits?.count, 0)
        XCTAssertEqual(try removal("loose").commits?.unique, 2)
        try sandbox.sh("git tag kept", in: "loose")
        XCTAssertEqual(try removal("loose").commits?.unique, 0)
    }

    func testProtectsStagingBranchesWhenTheCachedRemoteHeadStillPointsToMain() throws {
        try sandbox.sh("git init -q --bare -b main server.git")
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            git remote add origin ../server.git &&
            git branch staging && git branch topic/merged &&
            git push -q origin main staging topic/merged &&
            git remote set-head origin main &&
            git switch --detach -q main
            """, in: "repo")
        try sandbox.sh("git symbolic-ref HEAD refs/heads/staging", in: "server.git")

        let listing = try WorkspaceFiles.repository(at: repo)
        XCTAssertEqual(Set(listing.branchDeletions.values.map(\.ref)),
                       ["refs/heads/topic/merged", "refs/remotes/origin/topic/merged"])
    }

    func testBranchDeletionProtectsTheOriginalBranchOfALinkedWorktreeBisect() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            for step in 1 2 3; do git commit -q --allow-empty -m "$step"; done
            git branch topic
            """, in: "repo")
        let ref = Data("refs/heads/topic".utf8)
        let deletion = try XCTUnwrap(WorkspaceFiles.repository(at: repo).branchDeletions[ref])

        try sandbox.sh("git worktree add -q ../bisect topic", in: "repo")
        try sandbox.sh("git bisect start HEAD HEAD~3", in: "bisect")
        XCTAssertThrowsError(try sandbox.sh("git symbolic-ref -q HEAD", in: "bisect"))
        XCTAssertNil(try WorkspaceFiles.repository(at: repo).branchDeletions[ref])
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(deletion, at: repo))
        try sandbox.sh("git bisect reset", in: "bisect")
        XCTAssertEqual(try sandbox.sh("git symbolic-ref HEAD", in: "bisect"), "refs/heads/topic\n")
    }

    func testBranchDeletionProtectsTheOriginalBranchOfAConflictedRebase() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            git switch -qc alternate
            printf 'alternate\n' > a.txt
            git commit -qam alternate
            git switch -q main
            printf 'main\n' > a.txt
            git commit -qam main
            git branch topic
            """, in: "repo")
        let ref = Data("refs/heads/topic".utf8)
        let deletion = try XCTUnwrap(WorkspaceFiles.repository(at: repo).branchDeletions[ref])

        try sandbox.sh("git worktree add -q ../rebase topic", in: "repo")
        XCTAssertThrowsError(try sandbox.sh("git rebase alternate", in: "rebase"))
        XCTAssertThrowsError(try sandbox.sh("git symbolic-ref -q HEAD", in: "rebase"))
        XCTAssertNil(try WorkspaceFiles.repository(at: repo).branchDeletions[ref])
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(deletion, at: repo))
        try sandbox.sh("git rebase --abort", in: "rebase")
        XCTAssertEqual(try sandbox.sh("git symbolic-ref HEAD", in: "rebase"), "refs/heads/topic\n")
    }

    func testRemoteBranchDeletionRejectsARepointedRemoteWithTheSameTip() throws {
        try sandbox.sh("git init -q --bare -b main original.git")
        let repo = try sandbox.repository("repo")
        try sandbox.sh("""
            git remote add origin ../original.git
            git push -q origin main main:refs/heads/topic
            git remote set-head origin main
            """, in: "repo")
        try sandbox.sh("git clone -q --bare original.git replacement.git")
        let ref = Data("refs/remotes/origin/topic".utf8)
        let deletion = try XCTUnwrap(WorkspaceFiles.repository(at: repo).branchDeletions[ref])

        try sandbox.sh("git remote set-url origin ../replacement.git", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.deleteBranch(deletion, at: repo))
        for server in ["original.git", "replacement.git"] {
            XCTAssertNoThrow(try sandbox.sh("git show-ref --verify refs/heads/topic", in: server))
        }
        // The explicit push URL must stay pinned even if a push rewrite matches it.
        try sandbox.sh("""
            git remote set-url origin ../original.git
            git remote set-url --push origin ../original.git
            git config 'url.../replacement.git.pushInsteadOf' ../original.git
            """, in: "repo")
        try WorkspaceFiles.deleteBranch(deletion, at: repo)
        XCTAssertThrowsError(try sandbox.sh("git show-ref --verify refs/heads/topic", in: "original.git"))
        XCTAssertNoThrow(try sandbox.sh("git show-ref --verify refs/heads/topic", in: "replacement.git"))
    }

    func testBranchDeletionDistinguishesCanonicallyEquivalentRefNames() throws {
        let repo = try sandbox.repository("repo")
        let merged = "refs/heads/cafe\u{0301}"
        let unmerged = "refs/heads/caf\u{00E9}"
        let mainTip = try sandbox.sh("git rev-parse main", in: "repo").trimmingCharacters(in: .newlines)
        try sandbox.sh("""
            git switch --detach -q main
            git commit -q --allow-empty -m unmerged
            git config core.precomposeunicode true
            """, in: "repo")
        let otherTip = try sandbox.sh("git rev-parse HEAD", in: "repo").trimmingCharacters(in: .newlines)
        try sandbox.sh("git switch -q main", in: "repo")
        // Packed refs preserve exact bytes even on volumes with normalization-insensitive filenames.
        try sandbox.write([".git/packed-refs": "\(mainTip) \(merged)\n\(otherTip) \(unmerged)\n"], in: "repo")
        let listing = try WorkspaceFiles.repository(at: repo)
        let refBytes = Set(listing.branches.map(\.refBytes))
        XCTAssertTrue(refBytes.contains(Data(merged.utf8)))
        XCTAssertTrue(refBytes.contains(Data(unmerged.utf8)))
        XCTAssertNil(listing.branchDeletions[Data(unmerged.utf8)])
        let deletion = try XCTUnwrap(listing.branchDeletions[Data(merged.utf8)])
        try WorkspaceFiles.deleteBranch(deletion, at: repo)
        let remaining = Set(try WorkspaceFiles.repository(at: repo).branches.map(\.refBytes))
        XCTAssertFalse(remaining.contains(Data(merged.utf8)))
        XCTAssertTrue(remaining.contains(Data(unmerged.utf8)))
    }

    func testSwitchBranch() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("git branch feature", in: "repo")
        let branches = try WorkspaceFiles.repository(at: repo).branches
        let feature = try XCTUnwrap(branches.first { $0.name == "feature" })
        let main = try XCTUnwrap(branches.first { $0.name == "main" })

        XCTAssertThrowsError(try WorkspaceFiles.switchBranch(main, at: repo), "main is already current")
        try WorkspaceFiles.switchBranch(feature, at: repo)
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).branch, "feature")
        let remote = WorkspaceBranch(id: "refs/remotes/origin/x", name: "origin/x", isRemote: true, isCurrent: false, upstream: "")
        XCTAssertThrowsError(try WorkspaceFiles.switchBranch(remote, at: repo), "There is no such remote branch")
    }

    /// Choosing a remote branch creates a local branch that tracks it, as `git switch --track` does.
    func testSwitchingToARemoteBranchTracksIt() throws {
        try sandbox.repository("upstream")
        try sandbox.sh("git branch topic/remote-only", in: "upstream")
        try sandbox.sh("git clone -q upstream clone")
        let clone = sandbox.location("clone")
        let remote = try XCTUnwrap(WorkspaceFiles.repository(at: clone).branches.first { $0.name == "origin/topic/remote-only" })
        XCTAssertTrue(remote.isRemote)
        try WorkspaceFiles.switchBranch(remote, at: clone)
        let status = try WorkspaceFiles.branchStatus(at: clone)
        XCTAssertEqual(status.branch, "topic/remote-only")
        XCTAssertEqual(status.upstream, "origin/topic/remote-only")
    }

    func testCreateBranchSwitchesToItAndKeepsChanges() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.write(["a.txt": "changed\n"], in: "repo")
        try WorkspaceFiles.createBranch("topic/new", at: repo)
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).branch, "topic/new")
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "changed\n", "Uncommitted changes stay")
        XCTAssertThrowsError(try WorkspaceFiles.createBranch("main", at: repo), "main already exists")
        XCTAssertThrowsError(try WorkspaceFiles.createBranch("has space", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.createBranch("--orphan", at: repo))
        let main = try XCTUnwrap(WorkspaceFiles.repository(at: repo).branches.first { $0.name == "main" })
        XCTAssertThrowsError(try WorkspaceFiles.addWorktree(at: repo, path: sandbox.path("wt"), branch: main,
                                                            newBranch: "has space"),
                             "A new worktree's branch name is checked the same way")
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).branch, "topic/new")
    }

    func testWorktreesAreAddedAndOnlyCleanOnesRemoved() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.sh("git branch feature", in: "repo")
        let branches = try WorkspaceFiles.repository(at: repo).branches
        let feature = try XCTUnwrap(branches.first { $0.name == "feature" })
        let main = try XCTUnwrap(branches.first { $0.name == "main" })
        let remote = WorkspaceBranch(id: "refs/remotes/origin/main", name: "origin/main", isRemote: true, isCurrent: false, upstream: "")

        XCTAssertThrowsError(try WorkspaceFiles.addWorktree(at: repo, path: "relative", branch: feature, newBranch: nil))
        XCTAssertThrowsError(try WorkspaceFiles.addWorktree(at: repo, path: sandbox.path("r"), branch: remote, newBranch: nil))
        XCTAssertThrowsError(try WorkspaceFiles.addWorktree(at: repo, path: sandbox.path("x"), branch: main, newBranch: "-x"))

        let dirty = sandbox.path("dirty"), clean = sandbox.path("clean")
        try WorkspaceFiles.addWorktree(at: repo, path: dirty, branch: feature, newBranch: nil)
        try WorkspaceFiles.addWorktree(at: repo, path: clean, branch: main, newBranch: "topic")
        // Git lists linked worktrees in directory order, so compare without order.
        func worktreeBranches() throws -> [String: String?] {
            try WorkspaceFiles.repository(at: repo).worktrees.reduce(into: [:]) { $0.updateValue($1.branch, forKey: $1.path) }
        }
        XCTAssertEqual(try worktreeBranches(), [sandbox.path("repo"): "main", dirty: "feature", clean: "topic"])

        // Git's own check refuses to remove a worktree with changes or untracked files.
        try sandbox.sh("echo edit >> a.txt", in: "dirty")
        XCTAssertThrowsError(try WorkspaceFiles.removeWorktree(at: repo, path: dirty))
        try sandbox.sh("git checkout -q a.txt && echo new > untracked.txt", in: "dirty")
        XCTAssertThrowsError(try WorkspaceFiles.removeWorktree(at: repo, path: dirty))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirty + "/untracked.txt"))

        try sandbox.sh("rm untracked.txt && git worktree lock .", in: "dirty")
        XCTAssertThrowsError(try WorkspaceFiles.removeWorktree(at: repo, path: dirty), "locked")
        XCTAssertThrowsError(try WorkspaceFiles.removeWorktree(at: repo, path: sandbox.path("repo")), "main worktree")
        XCTAssertThrowsError(try WorkspaceFiles.removeWorktree(at: repo, path: sandbox.path("unknown")))

        try WorkspaceFiles.removeWorktree(at: repo, path: clean)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clean))
        XCTAssertEqual(try worktreeBranches(), [sandbox.path("repo"): "main", dirty: "feature"])
    }

    func testPublishPushFetchAndPullWithARemote() throws {
        try sandbox.sh("git init -q --bare -b main origin.git")
        let repo = try sandbox.repository("repo")
        try sandbox.sh("git remote add origin ../origin.git", in: "repo")

        var status = try WorkspaceFiles.branchStatus(at: repo)
        XCTAssertEqual(status.branch, "main")
        XCTAssertNil(status.upstream)
        XCTAssertEqual(status.remotes, ["origin"])

        XCTAssertThrowsError(try WorkspaceFiles.sync(.publish(remote: "--mirror", branch: "main"), at: repo))
        try WorkspaceFiles.sync(.publish(remote: "origin", branch: "main"), at: repo)
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).upstream, "origin/main")

        try sandbox.sh("echo local >> a.txt && git commit -qam Local", in: "repo")
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).ahead, 1)
        try WorkspaceFiles.sync(.push, at: repo)
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).ahead, 0)

        try sandbox.sh("git clone -q origin.git other")
        try sandbox.configure("other")
        try sandbox.sh("echo other > b.txt && git add b.txt && git commit -qm Other && git push -q", in: "other")
        try WorkspaceFiles.sync(.fetch, at: repo)
        status = try WorkspaceFiles.branchStatus(at: repo)
        XCTAssertEqual(status.behind, 1)
        XCTAssertEqual(status.ahead, 0)

        try WorkspaceFiles.sync(.pull, at: repo)
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).behind, 0)
        XCTAssertEqual(try sandbox.read("b.txt", in: "repo"), "other\n")
    }

    /// A real divergence with non-overlapping changes and an isolated bare remote.
    private func divergedRepository() throws -> WorkspaceFileLocation {
        try sandbox.sh("git init -q --bare -b main origin.git")
        let repo = try sandbox.repository("repo")
        try sandbox.sh("git remote add origin ../origin.git && git push -qu origin main", in: "repo")
        try sandbox.sh("git clone -q origin.git other")
        try sandbox.configure("other")
        try sandbox.sh("echo remote > remote.txt && git add remote.txt && git commit -qm Remote && git push -q", in: "other")
        try sandbox.sh("echo local > local.txt && git add local.txt && git commit -qm Local && git fetch -q", in: "repo")
        return repo
    }

    func testSyncIntegratesAndPushesWithConfiguredMergeOrRebase() throws {
        let repo = try divergedRepository()
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        try sandbox.sh("git config pull.rebase false", in: "repo")
        try WorkspaceFiles.sync(.sync(target: target), at: repo)
        var status = try WorkspaceFiles.branchStatus(at: repo)
        XCTAssertEqual(status.ahead, 0)
        XCTAssertEqual(status.behind, 0)
        XCTAssertEqual(try sandbox.sh("git rev-list --parents -n 1 HEAD", in: "repo").split(separator: " ").count, 3)

        try sandbox.sh("git pull -q && echo next > next.txt && git add next.txt && git commit -qm Next && git push -q", in: "other")
        try sandbox.sh("echo again >> local.txt && git commit -qam Again && git fetch -q && git config branch.main.rebase true", in: "repo")
        try WorkspaceFiles.sync(.sync(target: target), at: repo)
        status = try WorkspaceFiles.branchStatus(at: repo)
        XCTAssertEqual(status.ahead, 0)
        XCTAssertEqual(status.behind, 0)
        XCTAssertEqual(try sandbox.sh("git rev-list --parents -n 1 HEAD", in: "repo").split(separator: " ").count, 2)
        XCTAssertEqual(try sandbox.read("next.txt", in: "repo"), "next\n")
    }

    func testSyncRequiresAnIntegrationChoiceWithoutChangingConfig() throws {
        let repo = try divergedRepository()
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        let head = try sandbox.sh("git rev-parse HEAD", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo)) { error in
            guard case WorkspaceSyncError.needsStrategy(let requested) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(requested, target)
        }
        XCTAssertEqual(try sandbox.sh("git rev-parse HEAD", in: "repo"), head)
        try WorkspaceFiles.sync(.sync(target: target, strategy: .rebase), at: repo)
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).ahead, 0)
        XCTAssertEqual(try sandbox.sh("git config --get pull.rebase || true", in: "repo"), "")
    }

    func testSyncRespectsFastForwardOnlyAndRejectsChangedDestination() throws {
        let repo = try divergedRepository()
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        try sandbox.sh("git remote set-url origin ../other-origin.git", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo)) {
            XCTAssertTrue($0.localizedDescription.contains("destination changed"))
        }
        try sandbox.sh("git remote set-url origin ../origin.git", in: "repo")
        try sandbox.sh("git config pull.ff only", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target, strategy: .merge), at: repo)) {
            XCTAssertTrue($0.localizedDescription.contains("pull.ff=only"))
        }
        try sandbox.sh("git remote add fork ../origin.git && git config branch.main.pushRemote fork", in: "repo")
        XCTAssertNil(try WorkspaceFiles.branchStatus(at: repo).syncTarget)
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo))
        try sandbox.sh("git config --unset branch.main.pushRemote && git config remote.origin.push refs/heads/main:refs/heads/main", in: "repo")
        XCTAssertNil(try WorkspaceFiles.branchStatus(at: repo).syncTarget, "Explicit refspecs are conservative separate actions")
    }

    func testPushInsteadOfDisablesSyncAndInvalidatesAnExistingAction() throws {
        let repo = try divergedRepository()
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        try sandbox.sh("git clone -q --bare origin.git fork.git")
        let head = try sandbox.sh("git rev-parse HEAD", in: "repo")
        let origin = try sandbox.sh("git --git-dir=origin.git rev-parse main")
        let fork = try sandbox.sh("git --git-dir=fork.git rev-parse main")
        try sandbox.sh("git config url.../fork.git.pushInsteadOf ../origin.git", in: "repo")
        XCTAssertEqual(try sandbox.sh("git remote get-url origin", in: "repo"), "../origin.git\n")
        XCTAssertEqual(try sandbox.sh("git remote get-url --push origin", in: "repo"), "../fork.git\n")
        let rewritten = try WorkspaceFiles.branchStatus(at: repo)
        XCTAssertNil(rewritten.syncTarget)
        guard case .pull = WorkspaceSyncPlan(status: rewritten).primaryAction else {
            return XCTFail("Different repositories must keep Pull and Push separate")
        }
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target, strategy: .merge), at: repo)) {
            XCTAssertTrue($0.localizedDescription.contains("destination changed"))
        }
        XCTAssertEqual(try sandbox.sh("git rev-parse HEAD", in: "repo"), head)
        XCTAssertEqual(try sandbox.sh("git --git-dir=origin.git rev-parse main"), origin)
        XCTAssertEqual(try sandbox.sh("git --git-dir=fork.git rev-parse main"), fork)
    }

    func testSharedInsteadOfDestinationCanSyncButRewriteChangesInvalidateTheTarget() throws {
        let repo = try divergedRepository()
        try sandbox.sh("git config url.../origin.git.insteadOf alias: && git remote set-url origin alias:", in: "repo")
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        XCTAssertEqual(target.remoteURL, "../origin.git")
        try WorkspaceFiles.sync(.sync(target: target, strategy: .merge), at: repo)
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).ahead, 0)
        try sandbox.sh("git config --unset url.../origin.git.insteadOf && git config url.../fork.git.insteadOf alias:", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo)) {
            XCTAssertTrue($0.localizedDescription.contains("destination changed"))
        }
    }

    func testMultipleResolvedPushDestinationsKeepSyncDisabled() throws {
        let repo = try divergedRepository()
        try sandbox.sh("git remote set-url --add --push origin ../origin.git && git remote set-url --add --push origin ../fork.git", in: "repo")
        XCTAssertEqual(try sandbox.sh("git remote get-url --push --all origin", in: "repo"), "../origin.git\n../fork.git\n")
        XCTAssertNil(try WorkspaceFiles.branchStatus(at: repo).syncTarget)
    }

    func testSyncStopsAtConflictsAndPreservesDirtyFiles() throws {
        let repo = try divergedRepository()
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        try sandbox.sh("git config pull.rebase true && echo dirty >> a.txt", in: "repo")
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo))
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "one\ndirty\n")
        try sandbox.sh("git checkout -- a.txt && echo local > a.txt && git commit -qam LocalConflict", in: "repo")
        try sandbox.sh("echo remote > a.txt && git commit -qam RemoteConflict && git push -q", in: "other")
        let remoteHead = try sandbox.sh("git rev-parse HEAD", in: "other")
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo))
        XCTAssertEqual(try sandbox.sh("git --git-dir=../origin.git rev-parse main", in: "repo"), remoteHead)
        XCTAssertFalse(try sandbox.sh("git ls-files --unmerged", in: "repo").isEmpty)
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo))
    }

    func testAutostashConflictOutsideTheWorkspaceFolderPreventsPush() throws {
        _ = try divergedRepository()
        try sandbox.sh("mkdir subfolder && git config pull.rebase true && git config rebase.autoStash true && echo dirty > a.txt", in: "repo")
        try sandbox.sh("echo remote > a.txt && git commit -qam RemoteChange && git push -q", in: "other")
        let repo = sandbox.location("repo/subfolder")
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        let remoteHead = try sandbox.sh("git rev-parse HEAD", in: "other")
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo)) {
            XCTAssertTrue($0.localizedDescription.contains("Pull completed; push pending"))
        }
        XCTAssertEqual(try sandbox.sh("git --git-dir=../origin.git rev-parse main", in: "repo"), remoteHead)
        XCTAssertFalse(try sandbox.sh("git ls-files --unmerged", in: "repo").isEmpty)
    }

    func testRejectedPushReportsCompletedPullAndKeepsIntegratedCommits() throws {
        let repo = try divergedRepository()
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        try sandbox.sh("git config pull.rebase false", in: "repo")
        try sandbox.write(["hooks/pre-receive": "#!/bin/sh\nexit 1\n"], in: "origin.git")
        try sandbox.sh("chmod +x origin.git/hooks/pre-receive")
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo)) {
            XCTAssertTrue($0.localizedDescription.contains("Pull completed; push pending"))
        }
        let status = try WorkspaceFiles.branchStatus(at: repo)
        XCTAssertEqual(status.behind, 0)
        XCTAssertGreaterThan(status.ahead, 0)
        XCTAssertEqual(try sandbox.read("remote.txt", in: "repo"), "remote\n")
    }

    // MARK: Explorer file operations

    func testCreateRenameAndDeleteFilesAndFolders() throws {
        let repo = try sandbox.repository("repo")
        try WorkspaceFiles.createFile("docs/new/-note.md", at: repo)
        XCTAssertEqual(try sandbox.read("docs/new/-note.md", in: "repo"), "")
        XCTAssertThrowsError(try WorkspaceFiles.createFile("a.txt", at: repo)) {
            XCTAssertEqual($0.localizedDescription, "a.txt already exists")
        }
        try WorkspaceFiles.createFolder("empty", at: repo)
        XCTAssertThrowsError(try WorkspaceFiles.createFolder("empty", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.createFile("../outside.txt", at: repo))

        XCTAssertEqual(try WorkspaceFiles.renameItem("docs/new", to: "old", at: repo), "docs/old")
        XCTAssertEqual(try sandbox.read("docs/old/-note.md", in: "repo"), "")
        XCTAssertThrowsError(try WorkspaceFiles.renameItem("docs", to: "a.txt", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.renameItem("docs", to: "x/y", at: repo))
        XCTAssertEqual(try WorkspaceFiles.renameItem("a.txt", to: "A.txt", at: repo), "A.txt")
        XCTAssertEqual(try sandbox.read("A.txt", in: "repo"), "one\n")

        try WorkspaceFiles.delete("docs", at: repo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/docs")))
        XCTAssertThrowsError(try WorkspaceFiles.delete("", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.delete("..", at: repo))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.path("repo")))
    }

    func testFileOperationsStayInsideTheSpaceThroughLinkedFolders() throws {
        let repo = try sandbox.repository("repo")
        try sandbox.write(["outside/secret.txt": "s"], in: ".")
        try sandbox.sh("ln -s ../outside escape", in: "repo")
        let a = sandbox.path("repo/a.txt")

        XCTAssertThrowsError(try WorkspaceFiles.delete("escape/secret.txt", at: repo)) {
            XCTAssertEqual($0.localizedDescription, "Path is outside the selected Space")
        }
        XCTAssertThrowsError(try WorkspaceFiles.renameItem("escape/secret.txt", to: "s.txt", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.moveItem("escape/secret.txt", to: "s.txt", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.moveItem("a.txt", to: "escape/new/a.txt", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.createFile("escape/new.txt", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.createFolder("escape/new", at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.paste([a], into: "escape", move: false, at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.paste([a], into: "escape", move: true, at: repo))
        XCTAssertEqual(try sandbox.read("outside/secret.txt", in: "."), "s")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("outside")), ["secret.txt"])
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "one\n")

        // The link itself is an item of the Space.
        XCTAssertEqual(try WorkspaceFiles.renameItem("escape", to: "away", at: repo), "away")
        try WorkspaceFiles.delete("away", at: repo)
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: sandbox.path("repo/away")))
        XCTAssertEqual(try sandbox.read("outside/secret.txt", in: "."), "s")
    }

    func testPasteCopiesWithFreeNamesAndMoves() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "a\n", "dir/b.txt": "b\n", "out/c.txt": "c\n"])
        let a = sandbox.path("repo/a.txt")
        XCTAssertEqual(try WorkspaceFiles.paste([a], into: "", move: false, at: repo), ["a copy.txt"])
        XCTAssertEqual(try WorkspaceFiles.paste([a], into: "", move: false, at: repo), ["a copy 2.txt"])
        XCTAssertEqual(try WorkspaceFiles.paste([a, sandbox.path("repo/dir")], into: "out", move: false, at: repo),
                       ["out/a.txt", "out/dir"])
        XCTAssertEqual(try sandbox.read("out/dir/b.txt", in: "repo"), "b\n")
        XCTAssertEqual(try WorkspaceFiles.paste([sandbox.path("repo/dir")], into: "", move: false, at: repo), ["dir copy"])
    }

    func testMoveRefusesExistingNamesAndItsOwnSubfolders() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "a\n", "dir/sub/b.txt": "b\n", "out/a.txt": "x\n"])
        XCTAssertThrowsError(try WorkspaceFiles.paste([sandbox.path("repo/a.txt")], into: "out", move: true, at: repo))
        XCTAssertThrowsError(try WorkspaceFiles.paste([sandbox.path("repo/dir")], into: "dir/sub", move: true, at: repo))
        XCTAssertEqual(try WorkspaceFiles.paste([sandbox.path("repo/dir")], into: "out", move: true, at: repo), ["out/dir"])
        XCTAssertEqual(try sandbox.read("out/dir/sub/b.txt", in: "repo"), "b\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/dir")))
        XCTAssertThrowsError(try WorkspaceFiles.paste(["relative"], into: "", move: false, at: repo))
    }

    func testIgnoreAppendsAnchoredPatternsOnce() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "a\n", "sub/.gitignore": "*.log", "sub/b[1].txt": "b\n"])
        let space = sandbox.location("repo/sub")
        try WorkspaceFiles.ignore("b[1].txt", isDirectory: false, inExclude: false, at: space)
        try WorkspaceFiles.ignore("b[1].txt", isDirectory: false, inExclude: false, at: space)
        XCTAssertEqual(try sandbox.read("sub/.gitignore", in: "repo"), "*.log\n/b\\[1].txt\n")

        try WorkspaceFiles.ignore("cache", isDirectory: true, inExclude: true, at: space)
        XCTAssertTrue(try sandbox.read(".git/info/exclude", in: "repo").hasSuffix("\n/sub/cache/\n"))
        try sandbox.write(["sub/cache/x.bin": "x"], in: "repo")
        XCTAssertEqual(try changes(repo), ["sub/.gitignore": " M"])
    }

    func testPermalinkUsesTheUpstreamRemoteAndHead() throws {
        let repo = try sandbox.repository("repo", files: ["src/a b.swift": "a\n"])
        XCTAssertThrowsError(try WorkspaceFiles.permalink("src/a b.swift", at: repo))
        try sandbox.sh("git remote add origin git@github.com:owner/repo.git && git remote add fork https://gitlab.com/me/repo", in: "repo")
        let head = try sandbox.sh("git rev-parse HEAD", in: "repo").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(try WorkspaceFiles.permalink("a b.swift", at: sandbox.location("repo/src")).absoluteString,
                       "https://github.com/owner/repo/blob/\(head)/src/a%20b.swift")
    }
}
