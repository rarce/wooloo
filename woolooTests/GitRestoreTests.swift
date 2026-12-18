import XCTest
@testable import wooloo

/// Whole-file stage, unstage and discard, and the restores undo needs, against real Git in disposable
/// repositories (`WorkspaceGitSandbox`). The scripts themselves are also run in a Linux container with plain `git`.
final class GitRestoreTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        WorkspaceFiles.stagingRetryDelays = [0.05, 0.05, 0.05]
    }

    override func tearDown() {
        WorkspaceFiles.stagingRetryDelays = [0.2, 0.5, 1]
        sandbox.tearDown()
    }

    private func repository(_ files: [String: String] = ["a.txt": "one\ntwo\n", "b.txt": "x\n"]) throws -> WorkspaceFileLocation {
        try sandbox.repository("repo", files: files)
    }

    @discardableResult
    private func git(_ script: String) throws -> String { try sandbox.sh("git " + script, in: "repo") }

    private func plan(_ location: WorkspaceFileLocation, _ path: String, original: String? = nil) throws -> ReviewPlanRead {
        try WorkspaceFiles.reviewPlanRead(for: path, originalPath: original, at: location)
    }

    private func rawHash(_ path: String) throws -> String {
        try git("hash-object --no-filters -- " + WorkspaceFiles.quote(path)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func error(_ work: () throws -> Void) -> GitStagingError? {
        do { try work(); return nil } catch { return error as? GitStagingError }
    }

    private var lockExists: Bool { FileManager.default.fileExists(atPath: sandbox.path("repo/.git/index.lock")) }

    // MARK: Plan read

    func testThePlanReadHasTheRawHashTheBytesAndTheHeadEntry() throws {
        let location = try repository()
        try sandbox.write(["a.txt": "one\nTWO\n"], in: "repo")
        let read = try plan(location, "a.txt")
        XCTAssertEqual(read.state, .file)
        XCTAssertEqual(read.rawHash, try rawHash("a.txt"))
        XCTAssertEqual(read.bytes, Data("one\nTWO\n".utf8))
        XCTAssertEqual(read.head?.blob, read.base.entry?.blob)
        XCTAssertFalse(read.hasConflict)
    }

    func testThePlanReadHashesASymlinkByItsLinkTextAndKeepsNoBytesAboveTheCap() throws {
        let location = try repository()
        try sandbox.sh("ln -s other.txt link && head -c 1100000 /dev/zero | tr '\\0' a > big.txt", in: "repo")
        let link = try plan(location, "link")
        XCTAssertEqual(link.state, .symlink)
        XCTAssertEqual(link.bytes, Data("other.txt".utf8))
        let expected = try sandbox.sh("printf 'other.txt\\n' | git hash-object --stdin", in: "repo").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(link.rawHash, expected, "the link text with readlink's newline, as the viewed key has it")
        let big = try plan(location, "big.txt")
        XCTAssertEqual(big.size, 1_100_000)
        XCTAssertNil(big.bytes)
    }

    // MARK: Stage

    func testStagingAFileTakesItsCleanFormAndHonoursTheExecBitAndDeletions() throws {
        let location = try repository()
        try sandbox.sh("git config core.autocrlf true && printf 'one\\r\\ntwo\\r\\n' > c.txt && printf '#!/bin/sh\\n' > run.sh && chmod +x run.sh && rm b.txt", in: "repo")
        for path in ["c.txt", "run.sh", "b.txt"] { try WorkspaceFiles.reviewStageFile(plan(location, path), at: location) }
        XCTAssertEqual(try git("cat-file blob :c.txt"), "one\ntwo\n")
        XCTAssertTrue(try git("ls-files -s run.sh").hasPrefix("100755"))
        XCTAssertEqual(try git("ls-files -s b.txt"), "")
        XCTAssertFalse(lockExists)
    }

    func testStagingABinaryFileAndASymlinkKeepsTheirBytesAndTypes() throws {
        let location = try repository()
        try sandbox.sh("printf '\\0\\1\\2\\377' > bin.dat && ln -s a.txt link", in: "repo")
        for path in ["bin.dat", "link"] { try WorkspaceFiles.reviewStageFile(plan(location, path), at: location) }
        XCTAssertEqual(try git("ls-files -s bin.dat").prefix(6), "100644")
        XCTAssertEqual(try git("cat-file -s :bin.dat").trimmingCharacters(in: .whitespacesAndNewlines), "4", "the bytes are kept as they are")
        XCTAssertEqual(try git("ls-files -s link").prefix(6), "120000")
        XCTAssertEqual(try git("cat-file blob :link"), "a.txt", "the link text, not the file it points to")
        XCTAssertFalse(lockExists)
    }

    func testStagingThroughACrlfAttributeStoresTheCleanedForm() throws {
        let location = try repository()
        try sandbox.sh("printf '* text eol=crlf\\n' > .gitattributes && git add .gitattributes && git commit -qm attrs && printf 'one\\r\\ntwo\\r\\nthree\\r\\n' > c.txt", in: "repo")
        try WorkspaceFiles.reviewStageFile(plan(location, "c.txt"), at: location)
        XCTAssertEqual(try git("cat-file blob :c.txt"), "one\ntwo\nthree\n", "the index holds LF, as git add would store it")
        XCTAssertEqual(try sandbox.read("c.txt", in: "repo"), "one\r\ntwo\r\nthree\r\n", "the work tree is untouched")
    }

    func testAFailingRequiredCleanFilterLeavesTheIndexAndNoLockBehind() throws {
        let location = try repository()
        try sandbox.sh("git config filter.bad.clean false && git config filter.bad.required true && printf 'x.txt filter=bad\\n' > .gitattributes && printf 'x\\n' > x.txt", in: "repo")
        let before = try git("ls-files -s")
        let read = try plan(location, "x.txt")
        XCTAssertThrowsError(try WorkspaceFiles.reviewStageFile(read, at: location))
        XCTAssertEqual(try git("ls-files -s"), before, "the index is untouched")
        XCTAssertFalse(lockExists)
    }

    func testStagingAFileThatChangedSinceTheReadWritesNothing() throws {
        let location = try repository()
        try sandbox.write(["a.txt": "one\nTWO\n"], in: "repo")
        let read = try plan(location, "a.txt")
        try sandbox.write(["a.txt": "one\nTWO\nmore\n"], in: "repo")
        XCTAssertEqual(error { try WorkspaceFiles.reviewStageFile(read, at: location) }, .changed)
        XCTAssertEqual(try git("diff --cached"), "")
        XCTAssertFalse(lockExists)
    }

    func testStagingStopsAtAnUnmergedPathAndASubmoduleLikeEntry() throws {
        let location = try repository()
        try sandbox.sh("git checkout -q -b side && printf 's\\n' > b.txt && git commit -qam s && git checkout -q main && printf 'm\\n' > b.txt && git commit -qam m && (git merge side >/dev/null 2>&1 || true)", in: "repo")
        let read = try plan(location, "b.txt")
        XCTAssertEqual(error { try WorkspaceFiles.reviewStageFile(read, at: location) }, .refused("Resolve the conflict first"))
    }

    // MARK: Unstage

    func testUnstagingAFileRestoresTheHeadEntryOrRemovesANewOneAndARenameTogether() throws {
        let location = try repository()
        try sandbox.sh("printf 'one\\nTWO\\n' > a.txt && printf 'n\\n' > new.txt && git add a.txt new.txt", in: "repo")
        try WorkspaceFiles.reviewUnstageFile(plan(location, "a.txt"), at: location)
        try WorkspaceFiles.reviewUnstageFile(plan(location, "new.txt"), at: location)
        XCTAssertEqual(try git("diff --cached"), "")
        XCTAssertEqual(try git("status --porcelain"), " M a.txt\n?? new.txt\n")
        try sandbox.sh("git reset -q && git checkout -q -- a.txt && git mv b.txt c.txt", in: "repo")
        try WorkspaceFiles.reviewUnstageFile(plan(location, "c.txt", original: "b.txt"), at: location)
        XCTAssertEqual(try git("status --porcelain"), " D b.txt\n?? c.txt\n?? new.txt\n")
    }

    // MARK: Discard

    func testDiscardingAFileGoesThroughSmudgeAndPrintsTheHashItWrote() throws {
        let location = try repository(["a.txt": "one\n"])
        try sandbox.sh("git config core.autocrlf true && printf 'x\\r\\ny\\r\\n' > a.txt && git add a.txt && git commit -qm crlf && printf 'changed\\n' > a.txt", in: "repo")
        let hash = try WorkspaceFiles.reviewDiscardFile(plan(location, "a.txt"), at: location)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "x\r\ny\r\n")
        XCTAssertEqual(hash, try rawHash("a.txt"))
    }

    func testDiscardingRecreatesADeletedFileAndAStagedAddedFileReturnsToItsIndexContent() throws {
        let location = try repository()
        try sandbox.sh("mkdir -p d && printf 'r\\n' > d/run.sh && chmod 755 d/run.sh && git add d && git commit -qm x && rm -r d && printf 's\\n' > add.txt && git add add.txt && printf 's\\nmore\\n' > add.txt", in: "repo")
        let hash = try WorkspaceFiles.reviewDiscardFile(plan(location, "d/run.sh"), at: location)
        XCTAssertEqual(hash, try rawHash("d/run.sh"))
        XCTAssertEqual(try sandbox.sh("[ -x d/run.sh ] && echo exec", in: "repo"), "exec\n")
        try WorkspaceFiles.reviewDiscardFile(plan(location, "add.txt"), at: location)
        XCTAssertEqual(try sandbox.read("add.txt", in: "repo"), "s\n")
        XCTAssertEqual(try git("status --porcelain"), "A  add.txt\n")
    }

    func testDiscardingAFileThatChangedSinceTheReadLeavesIt() throws {
        let location = try repository()
        try sandbox.write(["a.txt": "x\n"], in: "repo")
        let read = try plan(location, "a.txt")
        try sandbox.write(["a.txt": "agent\n"], in: "repo")
        XCTAssertEqual(error { try WorkspaceFiles.reviewDiscardFile(read, at: location) }, .changed)
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "agent\n")
    }

    // MARK: Restores

    func testRestoringIntentToAddIsNotAStagedEmptyFile() throws {
        let location = try repository()
        try sandbox.write(["n.txt": "content\n"], in: "repo")
        try git("add -N n.txt")
        let ita = try plan(location, "n.txt")
        XCTAssertEqual(ita.base.entry?.intentToAdd, true)
        try WorkspaceFiles.reviewStageFile(ita, at: location)
        let staged = try plan(location, "n.txt")
        // Undo of the stage: the entry before is intent-to-add.
        try WorkspaceFiles.reviewWriteIndex([GitIndexChange(path: "n.txt", expect: staged.base.entry, write: .remove)], at: location)
        let entries = try WorkspaceFiles.reviewWriteIndex([GitIndexChange(path: "n.txt", expect: nil, write: .intentToAdd)], at: location)
        XCTAssertEqual(entries.first??.intentToAdd, true)
        XCTAssertTrue(try git("diff").contains("new file mode"))
        XCTAssertEqual(try git("diff --cached"), "")
    }

    func testAnIndexRestoreIsRefusedWhenTheEntryChangedAndWritesAllOrNothing() throws {
        let location = try repository()
        try sandbox.write(["a.txt": "one\nTWO\n"], in: "repo")
        let read = try plan(location, "a.txt")
        let wrong = GitIndexEntry(mode: "100644", blob: String(repeating: "1", count: 40))
        let before = try git("ls-files -s")
        XCTAssertEqual(error {
            try WorkspaceFiles.reviewWriteIndex([GitIndexChange(path: "a.txt", expect: read.base.entry, write: .remove),
                                                 GitIndexChange(path: "b.txt", expect: wrong, write: .remove)], at: location)
        }, .changed)
        XCTAssertEqual(try git("ls-files -s"), before)
        XCTAssertFalse(lockExists)
    }

    func testAHeldLockEndsInBusyAndStaysTheOtherProcesss() throws {
        let location = try repository()
        try sandbox.sh(": > .git/index.lock", in: "repo")
        let read = try plan(location, "a.txt")
        XCTAssertEqual(error { try WorkspaceFiles.reviewWriteIndex([GitIndexChange(path: "a.txt", expect: read.base.entry, write: .remove)], at: location) }, .busy)
        XCTAssertTrue(lockExists)
    }

    func testRestoringBytesWritesThemRawOnlyIfTheHashHoldsAndRemoveLikewise() throws {
        let location = try repository()
        try sandbox.sh("git config core.autocrlf true && printf 'cur\\n' > r.txt", in: "repo")
        let token = try rawHash("r.txt")
        let bytes = Data("a\r\nb\r\n".utf8)
        XCTAssertEqual(error { try WorkspaceFiles.reviewRestoreBytes(bytes, symlink: false, mode: "100644", expecting: "nope", path: "r.txt", at: location) }, .changed)
        let written = try WorkspaceFiles.reviewRestoreBytes(bytes, symlink: false, mode: "100644", expecting: token, path: "r.txt", at: location)
        XCTAssertEqual(try sandbox.read("r.txt", in: "repo"), "a\r\nb\r\n")
        XCTAssertEqual(written, try rawHash("r.txt"))
        XCTAssertEqual(error { try WorkspaceFiles.reviewRemoveFile(path: "r.txt", expecting: token, at: location) }, .changed)
        try WorkspaceFiles.reviewRemoveFile(path: "r.txt", expecting: written, at: location)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/r.txt")))
    }

    func testAnAbsentFileIsRecreatedWithTheRecordedMode() throws {
        let location = try repository()
        try WorkspaceFiles.reviewRestoreBytes(Data("#!/bin/sh\n".utf8), symlink: false, mode: "100755", expecting: "-", path: "sub/s.sh", at: location)
        XCTAssertEqual(try sandbox.sh("[ -x sub/s.sh ] && echo exec", in: "repo"), "exec\n")
    }

    // MARK: Symlinks to folders and types

    func testDiscardingARetargetedSymlinkToAFolderReplacesTheLinkAndWritesNothingInsideAFolder() throws {
        let location = try repository()
        try sandbox.sh("mkdir d1 d2 && ln -s d1 current && git add current && git commit -qm l && rm current && ln -s d2 current", in: "repo")
        let hash = try WorkspaceFiles.reviewDiscardFile(plan(location, "current"), at: location)
        XCTAssertEqual(try sandbox.sh("readlink current", in: "repo").trimmingCharacters(in: .whitespacesAndNewlines), "d1")
        XCTAssertEqual(try sandbox.sh("ls -A d1 d2", in: "repo"), "d1:\n\nd2:\n", "no stray file in either folder")
        XCTAssertEqual(hash, try plan(location, "current").rawHash, "the printed hash is what is on disk")
    }

    func testRestoringBytesOverASymlinkToAFolderReplacesTheLinkWithAFileOfNormalMode() throws {
        let location = try repository()
        try sandbox.sh("mkdir d1 && ln -s d1 current", in: "repo")
        let token = try plan(location, "current").rawHash
        try WorkspaceFiles.reviewRestoreBytes(Data("file\n".utf8), symlink: false, mode: "100644", expecting: token, path: "current", at: location)
        XCTAssertEqual(try sandbox.read("current", in: "repo"), "file\n")
        XCTAssertEqual(try sandbox.sh("ls -A d1", in: "repo"), "")
        XCTAssertEqual(try permissions(sandbox.path("repo/current")), 0o644)
    }

    func testAFolderInHeadIsNotAnEntryToRestoreAndAnIntentToAddDeletionLooksLikeAnEmptyFile() throws {
        let location = try repository()
        try sandbox.sh("mkdir x && printf 'f\\n' > x/f && git add x && git commit -qm x && git rm -rq x && printf 'file\\n' > x && git add x", in: "repo")
        let read = try plan(location, "x")
        XCTAssertTrue(read.headIsTree)
        XCTAssertEqual(error { try WorkspaceFiles.reviewUnstageFile(read, at: location) }, .refused("HEAD has a folder at this path: use Git in a terminal"))
        try sandbox.sh("git reset -q && git checkout -q -- . 2>/dev/null; printf 'content\\n' > n.txt && git add -N n.txt && rm n.txt", in: "repo")
        let deleted = try plan(location, "n.txt")
        XCTAssertEqual(deleted.base.entry?.intentToAdd, false, "once its file is gone, status says .D, as for a deleted empty file")
        try WorkspaceFiles.reviewWriteIndex([GitIndexChange(path: "n.txt", expect: deleted.base.entry, write: .remove)], at: location)
    }

    private func permissions(_ path: String) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? -1
    }

    func testUndoAndRedoOfAModeOnlyDiscardRestoreTheExecutableBitAtEveryStep() throws {
        let location = try repository()
        try sandbox.sh("chmod +x a.txt", in: "repo")
        let before = try plan(location, "a.txt")
        XCTAssertEqual(before.state, .executable)
        let afterHash = try WorkspaceFiles.reviewDiscardFile(before, at: location)
        XCTAssertEqual(try permissions(sandbox.path("repo/a.txt")), 0o644, "discarded")
        _ = try WorkspaceFiles.reviewRestoreBytes(before.bytes ?? Data(), symlink: false, mode: "100755", expecting: afterHash, path: "a.txt", at: location)
        XCTAssertEqual(try permissions(sandbox.path("repo/a.txt")), 0o755, "undone")
        _ = try WorkspaceFiles.reviewRestoreBytes(before.bytes ?? Data(), symlink: false, mode: "100644", expecting: before.rawHash, path: "a.txt", at: location)
        XCTAssertEqual(try permissions(sandbox.path("repo/a.txt")), 0o644, "redone")
    }
}
