import XCTest
@testable import wooloo

/// The editor's viewed item and the marks Review shares with it (#450). The rules and the shared object are
/// Foundation only; the key, the model and Review's side need a Mac.
final class EditorViewedItemTests: XCTestCase {
    private func key(content: String = "c1", head: String = "h1") -> ReviewViewedKey {
        ReviewViewedKey(root: "/w", path: "a.txt", headBlob: head, contentHash: content)
    }

    private func item(_ key: ReviewViewedKey?, listed: Bool = true, worktree: Bool = true, current: Bool = true,
                      dirty: Bool = false, viewed: Bool = false) -> EditorViewedItem? {
        EditorViewedItem.of(key: key, isListed: listed, hasWorktree: worktree, isCurrent: current, isDirty: dirty, isViewed: viewed)
    }

    func testAListedSavedFileCanBeMarkedAndUnmarked() {
        let marking = item(key())
        XCTAssertEqual(marking, EditorViewedItem(isViewed: false, isEnabled: true, disabledReason: nil))
        XCTAssertEqual(marking?.title, "Mark Viewed")
        XCTAssertEqual(marking?.symbol, "circle")
        let viewed = item(key(), viewed: true)
        XCTAssertEqual(viewed?.title, "Viewed")
        XCTAssertEqual(viewed?.symbol, "checkmark.circle.fill")
        XCTAssertEqual(viewed?.isEnabled, true)
        XCTAssertEqual(viewed?.accessibilityValue, "Viewed")
    }

    func testThereIsNoItemOutsideGitWithoutAKeyForADeletedFileOrOneReviewDoesNotList() {
        XCTAssertNil(item(key(), worktree: false), "no repository")
        XCTAssertNil(item(nil), "a key that is not known")
        XCTAssertNil(item(key(content: ReviewViewedKey.deleted)), "a file that is gone")
        XCTAssertNil(item(key(content: "h1", head: "h1"), listed: false), "work tree and index are HEAD: Review lists it nowhere")
    }

    func testAFileStagedAndThenUndoneInTheFileCanBeMarkedAsInReview() {
        // Its content is its HEAD blob, but its index is not HEAD, so the read says Review lists it.
        let undone = item(key(content: "h1", head: "h1"), listed: true)
        XCTAssertEqual(undone?.isEnabled, true)
    }

    func testABufferWithUnsavedChangesCannotBeMarkedAndSaysWhy() {
        let dirty = item(key(), dirty: true)
        XCTAssertEqual(dirty?.isEnabled, false)
        XCTAssertEqual(dirty?.disabledReason, "Save first")
        XCTAssertEqual(dirty?.help, "Save first")
        XCTAssertEqual(item(key(), dirty: true, viewed: true)?.isViewed, true, "it is still viewed as it is on disk")
        XCTAssertEqual(item(key(), dirty: true, viewed: true)?.isEnabled, false, "and cannot be unmarked either")
    }

    func testWhileTheKeyIsBeingAskedAgainTheItemStaysDisabled() {
        let pending = item(key(), current: false)
        XCTAssertEqual(pending?.isEnabled, false)
        XCTAssertEqual(pending?.disabledReason, EditorViewedItem.checking)
    }

    func testTheCommandAppliesToAMarkableOrViewedFileAndOnlyWithTheKeyboard() {
        XCTAssertTrue(EditorViewedItem.commandApplies(item(key()), hasKeyboard: true))
        XCTAssertFalse(EditorViewedItem.commandApplies(item(key()), hasKeyboard: false), "the explorer or Review has the key")
        XCTAssertTrue(EditorViewedItem.commandApplies(item(key(), viewed: true), hasKeyboard: true),
                      "a viewed file goes on to the next one, as in Review; nothing is unmarked")
        XCTAssertFalse(EditorViewedItem.commandApplies(item(key(), dirty: true), hasKeyboard: true))
        XCTAssertFalse(EditorViewedItem.commandApplies(nil, hasKeyboard: true))
    }
}

final class ReviewViewedMarksTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-viewed-\(UUID().uuidString)")
    private lazy var file = ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json"))

    private func key(_ path: String = "a.txt", content: String = "c1", root: String = "/w") -> ReviewViewedKey {
        ReviewViewedKey(root: root, path: path, headBlob: "h1", contentHash: content)
    }

    func testTwoHoldersOfOneWorktreeShareOneObjectAndAMarkIsSeenAtOnce() {
        MainActor.assumeIsolated {
            let board = ReviewViewedBoard()
            let first = board.marks(root: "/w", file: file)
            let second = board.marks(root: "/w", file: file)
            XCTAssertTrue(first === second)
            first.mark(key())
            XCTAssertTrue(second.isViewed(key()), "seen without reading the file")
            XCTAssertFalse(board.marks(root: "/other", file: file) === first, "another worktree has its own")
        }
    }

    func testAMarkReachesTheOtherListenersWithItsOrigin() {
        MainActor.assumeIsolated {
            let marks = ReviewViewedBoard().marks(root: "/w", file: file)
            let owner = NSObject()
            var origins: [Bool] = []
            let observation = marks.observe { origin in origins.append(origin === owner) }
            marks.mark(key(), from: owner)
            marks.mark(key(), from: owner)
            marks.unmark(key())
            XCTAssertEqual(origins, [true, false], "an unchanged mark tells nobody")
            withExtendedLifetime(observation) {}
        }
    }

    func testAListenerThatIsReleasedHearsNothing() {
        MainActor.assumeIsolated {
            let marks = ReviewViewedBoard().marks(root: "/w", file: file)
            var calls = 0
            var observation: ReviewViewedObservation? = marks.observe { _ in calls += 1 }
            marks.mark(key())
            observation = nil
            marks.unmark(key())
            XCTAssertEqual(calls, 1)
            _ = observation
        }
    }

    func testAMarkMadeInOneTabSurvivesTheOtherOpeningBeforeTheSave() {
        MainActor.assumeIsolated {
            let board = ReviewViewedBoard()
            let tabA = board.marks(root: "/w", file: file)
            tabA.mark(key())
            // Tab B opens (a review's open) before the write queue has run.
            let tabB = board.marks(root: "/w", file: file)
            tabB.reloadForOpen()
            XCTAssertTrue(tabB.isViewed(key()))
            XCTAssertTrue(tabA.isViewed(key()))
            ReviewViewedFile.flush()
            XCTAssertTrue(file.load().isViewed(key()))
        }
    }

    func testASaveByOneHolderKeepsTheMarkTheOtherMade() {
        MainActor.assumeIsolated {
            let board = ReviewViewedBoard()
            let review = board.marks(root: "/w", file: file)
            let editor = board.marks(root: "/w", file: file)
            editor.mark(key("a.txt"))
            review.prune(computed: [key("b.txt")], absent: nil)
            ReviewViewedFile.flush()
            XCTAssertTrue(file.load().isViewed(key("a.txt")), "a prune of a read that did not list a.txt drops nothing")
            review.mark(key("b.txt"))
            ReviewViewedFile.flush()
            XCTAssertTrue(file.load().isViewed(key("a.txt")))
            XCTAssertTrue(file.load().isViewed(key("b.txt")))
        }
    }

    func testTheContentChangingEndsTheMarkAReadPrunes() {
        MainActor.assumeIsolated {
            let marks = ReviewViewedBoard().marks(root: "/w", file: file)
            marks.mark(key(content: "c1"))
            marks.prune(computed: [key(content: "c2")], absent: nil)
            XCTAssertFalse(marks.isViewed(key(content: "c1")))
            XCTAssertFalse(marks.isViewed(key(content: "c2")))
        }
    }

    func testOtherWorktreesMarksSurviveASave() {
        MainActor.assumeIsolated {
            let board = ReviewViewedBoard()
            board.marks(root: "/other", file: file).mark(key(root: "/other"))
            board.marks(root: "/w", file: file).mark(key())
            ReviewViewedFile.flush()
            let loaded = file.load()
            XCTAssertTrue(loaded.isViewed(key(root: "/other")))
            XCTAssertTrue(loaded.isViewed(key()))
        }
    }

    func testAnUnreadableFileKeepsTheMarkInMemoryAndSavesItOnceItReads() throws {
        try MainActor.assumeIsolated {
            try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: true)   // a directory: unreadable
            let marks = ReviewViewedBoard().marks(root: "/w", file: file)
            XCTAssertTrue(marks.loadFailed)
            marks.mark(key())
            XCTAssertTrue(marks.isViewed(key()))
            ReviewViewedFile.flush()
            marks.reloadForOpen()
            XCTAssertTrue(marks.loadFailed, "still unreadable")
            XCTAssertTrue(marks.isViewed(key()))
            try FileManager.default.removeItem(at: file.url)
            marks.reloadForOpen()
            XCTAssertFalse(marks.loadFailed)
            marks.save()
            ReviewViewedFile.flush()
            XCTAssertTrue(file.load().isViewed(key()))
        }
    }
}

#if os(macOS)
/// The editor's key is the one Review lists the file under, for the same worktree.
final class EditorViewedKeyTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!

    override func setUpWithError() throws { sandbox = try WorkspaceGitSandbox() }
    override func tearDown() { sandbox.tearDown() }

    /// What Review lists `path` under in `scope`, and the editor's read of the same file.
    private func compare(_ path: String, in repo: WorkspaceFileLocation, scope: ReviewScope = .all,
                         file: StaticString = #filePath, line: UInt = #line) throws -> WorkspaceFiles.ReviewViewedFileKey? {
        let head = try WorkspaceFiles.reviewHead(at: repo)
        let listing = try WorkspaceFiles.reviewListing(scope: scope, revision: head, head: head, cache: ReviewHashCache(), at: repo)
        let editor = try WorkspaceFiles.reviewViewedKey(path: path, at: repo)
        if let entry = listing.entries.first(where: { $0.path == path }) {
            XCTAssertEqual(editor?.key, entry.viewedKey(root: ReviewWorktrees.normalized(repo.root)),
                           "the editor's key is Review's for \(path)", file: file, line: line)
            XCTAssertEqual(editor?.isListed, true, file: file, line: line)
        }
        return editor
    }

    func testAModifiedFileHasReviewsKey() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        XCTAssertEqual(try compare("a.txt", in: repo)?.isListed, true)
    }

    func testAnAddedAndAnUntrackedFileHaveTheEmptyBlobAsHeadBlob() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.sh("printf 'n\\n' > added.txt && printf 'u\\n' > untracked.txt && git add added.txt", in: "repo")
        let empty = try WorkspaceFiles.emptyObject("blob", at: repo)
        XCTAssertEqual(try compare("added.txt", in: repo)?.key.headBlob, empty)
        XCTAssertEqual(try compare("untracked.txt", in: repo)?.key.headBlob, empty)
    }

    func testASymlinkIsHashedByItsLinkTextAndNotByItsTarget() throws {
        let repo = try sandbox.repository("repo", files: ["target.txt": "one\n"])
        try sandbox.sh("ln -s target.txt link.txt", in: "repo")
        let read = try XCTUnwrap(try compare("link.txt", in: repo))
        // Review's `wthash` hashes `readlink`'s output, which ends in a newline (since #385), so the key is of
        // "target.txt\n"; the editor must match the listing, and `compare` has just checked that it does.
        let linkText = try sandbox.sh("printf 'target.txt\\n' | git hash-object --stdin", in: "repo").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(read.key.contentHash, linkText)
        // Editing the target does not change the link's key.
        try sandbox.write(["target.txt": "changed\n"], in: "repo")
        XCTAssertEqual(try WorkspaceFiles.reviewViewedKey(path: "link.txt", at: repo)?.key.contentHash, linkText)
    }

    func testAFileWithACleanFilterIsKeyedWithoutWritingObjectsOrTouchingTheIndex() throws {
        let repo = try sandbox.repository("repo", files: ["f.lfs": "1\n"])
        try sandbox.sh("""
            git config filter.spy.clean 'cat'
            printf '*.lfs filter=spy\\n' > .gitattributes && git add .gitattributes && git commit -qm attrs
            printf '2\\n' > f.lfs
            """, in: "repo")
        // The listing's `status` may run the filter, so the editor's read is allowed to, as Review's is; what it must
        // not do is write: no object is added and the index file is left as it was.
        let objects = try sandbox.sh("find .git/objects -type f | sort", in: "repo")
        let index = try sandbox.sh("stat -f '%m %z' .git/index", in: "repo")
        _ = try compare("f.lfs", in: repo)
        XCTAssertEqual(try sandbox.sh("find .git/objects -type f | sort", in: "repo"), objects, "the key writes no object")
        XCTAssertEqual(try sandbox.sh("stat -f '%m %z' .git/index", in: "repo"), index, "the key does not touch the index")
    }

    func testARenamedFileHasTheOldPathsBlobAsHeadBlobWithAndWithoutChanges() throws {
        let body = (1...30).map { "line \($0)\n" }.joined()
        let repo = try sandbox.repository("repo", files: ["old.txt": body, "other.txt": body + "x\n"])
        let original = try sandbox.sh("git rev-parse HEAD:old.txt", in: "repo").trimmingCharacters(in: .whitespacesAndNewlines)
        try sandbox.sh("git mv old.txt new.txt", in: "repo")
        let plain = try XCTUnwrap(try compare("new.txt", in: repo))
        XCTAssertEqual(plain.key.headBlob, original, "a rename keeps the old path's blob, as the listing does")
        XCTAssertTrue(plain.isListed, "a staged rename is listed in Staged, though its content is its HEAD blob")
        try sandbox.write(["new.txt": body.replacingOccurrences(of: "line 3\n", with: "line three\n")], in: "repo")
        let edited = try XCTUnwrap(try compare("new.txt", in: repo))
        XCTAssertEqual(edited.key.headBlob, original)
        XCTAssertNotEqual(edited.key.contentHash, original)
    }

    func testAFileStagedAndThenUndoneInTheFileIsStillListed() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.sh("printf 'two\\n' > a.txt && git add a.txt && printf 'one\\n' > a.txt", in: "repo")
        let read = try XCTUnwrap(try compare("a.txt", in: repo, scope: .staged))
        XCTAssertEqual(read.key.contentHash, read.key.headBlob, "the work tree is HEAD again")
        XCTAssertTrue(read.isListed, "but the index is not: Review shows it in Staged and Unstaged, and lets it be marked")
    }

    func testAnUnchangedFileIsListedNowhere() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n"])
        try sandbox.write(["b.txt": "changed\n"], in: "repo")
        XCTAssertEqual(try WorkspaceFiles.reviewViewedKey(path: "a.txt", at: repo)?.isListed, false)
        XCTAssertEqual(try WorkspaceFiles.reviewViewedKey(path: "b.txt", at: repo)?.isListed, true)
    }

    func testAnIgnoredFileIsNotListedAndANewEmptyFileIs() throws {
        let repo = try sandbox.repository("repo", files: [".gitignore": ".env\nbuild/\n", "a.txt": "one\n"])
        try sandbox.sh("printf 'SECRET=1\\n' > .env && mkdir build && printf 'x\\n' > build/out.o && : > empty.txt", in: "repo")
        XCTAssertEqual(try WorkspaceFiles.reviewViewedKey(path: ".env", at: repo)?.isListed, false, "ignored: status has no entry for it")
        XCTAssertEqual(try WorkspaceFiles.reviewViewedKey(path: "build/out.o", at: repo)?.isListed, false)
        let empty = try XCTUnwrap(try compare("empty.txt", in: repo))
        XCTAssertEqual(empty.key.contentHash, empty.key.headBlob, "an empty file is the empty blob, as HEAD's side of an added file")
        XCTAssertTrue(empty.isListed, "but status lists it as new, as Review does")
    }

    func testACommitAfterTheKeyWasReadLeavesTheFileListedNowhere() throws {
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        let before = try XCTUnwrap(try WorkspaceFiles.reviewViewedKey(path: "a.txt", at: repo))
        XCTAssertTrue(before.isListed)
        try sandbox.sh("git commit -qam two", in: "repo")
        let after = try XCTUnwrap(try WorkspaceFiles.reviewViewedKey(path: "a.txt", at: repo))
        XCTAssertFalse(after.isListed, "committed: Review lists nothing")
        XCTAssertNotEqual(after.key.headBlob, before.key.headBlob, "HEAD moved")
        XCTAssertEqual(after.key.contentHash, before.key.contentHash)
    }

    func testAModeOnlyChangeIsListed() throws {
        let repo = try sandbox.repository("repo", files: ["run.sh": "echo\n"])
        try sandbox.sh("chmod +x run.sh", in: "repo")
        XCTAssertEqual(try compare("run.sh", in: repo)?.isListed, true)
    }

    func testAPathWithANewlineAndAPathOutsideTheRepositoryHaveNoKey() throws {
        let repo = try sandbox.repository("repo")
        XCTAssertNil(try WorkspaceFiles.reviewViewedKey(path: "a\nb.txt", at: repo))
        XCTAssertNil(try WorkspaceFiles.reviewViewedKey(path: "../escape.txt", at: repo))
    }

    func testAnUnbornHeadKeysAFileWithTheEmptyBlob() throws {
        _ = try sandbox.sh("git init -q -b main fresh && cd fresh && printf 'x\\n' > f.txt")
        let repo = sandbox.location("fresh")
        let read = try XCTUnwrap(try WorkspaceFiles.reviewViewedKey(path: "f.txt", at: repo))
        XCTAssertEqual(read.key.headBlob, try WorkspaceFiles.emptyObject("blob", at: repo))
        XCTAssertTrue(read.isListed)
    }
}

/// The model: the key for the file, the shared marks, and what marking does.
@MainActor
final class EditorViewedModelTests: XCTestCase {
    private var directory: URL!
    private var file: ReviewViewedFile!
    private var board: ReviewViewedBoard!
    private let location = WorkspaceFileLocation(machine: nil, session: "s", workspaceID: "w", workspaceLabel: "w", root: "/w")
    private let resolved = EditorWorktree.Resolved(root: "/w", path: "a.txt")

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-viewed-\(UUID().uuidString)")
        file = ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json"))
        board = ReviewViewedBoard()
    }

    override func tearDown() {
        ReviewViewedFile.flush()
        try? FileManager.default.removeItem(at: directory)
    }

    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var content = "c1"
        private(set) var asked = 0
        private(set) var committed = false
        func commit() { lock.lock(); committed = true; lock.unlock() }
        func set(_ value: String) { lock.lock(); content = value; lock.unlock() }
        func answer(_ worktree: WorkspaceFileLocation, _ path: String) -> WorkspaceFiles.ReviewViewedFileKey? {
            lock.lock(); defer { lock.unlock() }
            asked += 1
            return .init(key: ReviewViewedKey(root: worktree.root, path: path, headBlob: "h1", contentHash: content), isListed: true)
        }
    }

    private func model(_ answers: Answers) -> EditorViewedModel {
        EditorViewedModel(.init(board: board, file: file, key: { worktree, path in answers.answer(worktree, path) }))
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), description)
    }

    func testTheKeyIsAskedOnceForAFileAndAgainWhenItsVersionChanges() async {
        let answers = Answers()
        let model = model(answers)
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false)
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false)
        await waitUntil("key") { model.isCurrent }
        XCTAssertEqual(answers.asked, 1)
        model.update(location: location, resolved: resolved, version: "v2", isDirty: false)
        XCTAssertFalse(model.isCurrent, "the old key is not the file's now")
        XCTAssertEqual(model.item?.isEnabled, false, "the item stays, disabled, until the new key is known")
        await waitUntil("key again") { model.isCurrent }
        XCTAssertEqual(answers.asked, 2)
    }

    func testMarkingMakesTheFileViewedForEveryoneAndUnmarkingUndoesIt() async {
        let model = model(Answers())
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false)
        await waitUntil("key") { model.isCurrent }
        XCTAssertTrue(model.mark())
        XCTAssertTrue(model.isViewed)
        XCTAssertTrue(board.marks(root: "/w", file: file).isViewed(try! XCTUnwrap(model.key)), "Review's holder of the marks sees it")
        XCTAssertFalse(model.mark(), "already viewed")
        XCTAssertTrue(model.unmark())
        XCTAssertFalse(model.isViewed)
    }

    func testAMarkMadeInReviewShowsInTheEditor() async throws {
        let model = model(Answers())
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false)
        await waitUntil("key") { model.isCurrent }
        board.marks(root: "/w", file: file).mark(try XCTUnwrap(model.key))
        XCTAssertTrue(model.isViewed)
    }

    func testBecomingViewedAnywhereTellsTheStoreOnlyOnce() async throws {
        let model = model(Answers())
        var told = 0
        model.onBecameViewed = { told += 1 }
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false)
        await waitUntil("key") { model.isCurrent }
        model.mark()
        model.unmark()
        XCTAssertEqual(told, 1, "unmarking is not a change to announce")
        board.marks(root: "/w", file: file).mark(try XCTUnwrap(model.key))
        XCTAssertEqual(told, 2, "a mark made in Review counts too")
    }

    func testADirtyBufferCannotBeMarked() async {
        let model = model(Answers())
        model.update(location: location, resolved: resolved, version: "v1", isDirty: true)
        await waitUntil("key") { model.isCurrent }
        XCTAssertEqual(model.item?.disabledReason, "Save first")
        XCTAssertFalse(model.mark())
        XCTAssertFalse(model.isViewed)
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false)
        XCTAssertTrue(model.mark(), "saved: it can be marked")
    }

    func testTheMarkEndsWhenTheContentChanges() async {
        let answers = Answers()
        let model = model(answers)
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false)
        await waitUntil("key") { model.isCurrent }
        model.mark()
        answers.set("c2")
        model.update(location: location, resolved: resolved, version: "v2", isDirty: false)
        await waitUntil("new key") { model.isCurrent }
        XCTAssertFalse(model.isViewed, "another content, another key")
    }

    func testAStaleAnswerIsDropped() async {
        let slow = Answers()
        let model = EditorViewedModel(.init(board: board, file: file, key: { worktree, path in
            if path == "a.txt" { try? await Task.sleep(for: .milliseconds(200)) }
            return slow.answer(worktree, path)
        }))
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false)
        model.update(location: location, resolved: EditorWorktree.Resolved(root: "/w", path: "b.txt"), version: "v1", isDirty: false)
        await waitUntil("b's key") { model.key?.path == "b.txt" }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.key?.path, "b.txt", "the answer for a.txt, which came later, is dropped")
    }

    func testACommitAfterTheKeyIsKnownAsksAgainAndTheItemGoes() async {
        let answers = Answers()
        let model = EditorViewedModel(.init(board: board, file: file, key: { worktree, path in
            var read = answers.answer(worktree, path)
            if answers.committed { read = .init(key: read!.key, isListed: false) }
            return read
        }))
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false, repository: 1)
        await waitUntil("key") { model.isCurrent }
        XCTAssertNotNil(model.item)
        answers.commit()
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false, repository: 1)
        XCTAssertNotNil(model.item, "nothing changed in the repository yet")
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false, repository: 2)
        XCTAssertEqual(model.item?.isEnabled, true, "a change of the repository alone does not disable the item")
        await waitUntil("asked again") { answers.asked == 2 && model.item == nil }
        XCTAssertNil(model.item)
    }

    func testNoWorktreeMeansNoItem() async {
        let model = model(Answers())
        model.update(location: location, resolved: resolved, version: "v1", isDirty: false)
        await waitUntil("key") { model.isCurrent }
        model.update(location: location, resolved: nil, version: "v1", isDirty: false)
        XCTAssertNil(model.item)
    }
}

/// Review keeps what the editor marks, and the editor what Review marks.
@MainActor
final class ReviewSharedMarksTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var file: ReviewViewedFile!
    private var directory: URL!
    private var board: ReviewViewedBoard!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n"])
        try sandbox.write(["a.txt": "uno\n", "b.txt": "dos\n"], in: "repo")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-viewed-\(UUID().uuidString)")
        file = ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json"))
        board = ReviewViewedBoard()
    }

    override func tearDown() {
        ReviewViewedFile.flush()
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    private func session() -> ReviewSession { ReviewSession(location: repo, viewedFile: file, viewedBoard: board) }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    func testAMarkFromTheEditorShowsInAnOpenReviewAndSurvivesItsSave() async throws {
        let review = session()
        review.open()
        await waitUntil("listing") { !review.isLoading && review.state.files.count == 2 }
        // The editor's side: the key it computes for a.txt, marked in the shared object.
        let read = try XCTUnwrap(try WorkspaceFiles.reviewViewedKey(path: "a.txt", at: repo))
        board.marks(root: repo.root, file: file).mark(read.key)
        XCTAssertTrue(review.isViewed("a.txt"), "seen without a refresh")
        XCTAssertEqual(review.summary.viewed, 1)
        // Review saves its marks (it toggles another file): the editor's mark is still there.
        review.toggleViewed("b.txt")
        ReviewViewedFile.flush()
        XCTAssertTrue(file.load().isViewed(read.key))
        review.refresh(manual: true)
        await waitUntil("refreshed") { !review.isLoading }
        XCTAssertTrue(review.isViewed("a.txt"), "a read's prune keeps a mark whose key it also computed")
        review.close()
    }

    func testAMarkFromReviewShowsInTheEditorsKey() async throws {
        let review = session()
        review.open()
        await waitUntil("listing") { !review.isLoading && review.state.files.count == 2 }
        review.toggleViewed("a.txt")
        let read = try XCTUnwrap(try WorkspaceFiles.reviewViewedKey(path: "a.txt", at: repo))
        XCTAssertTrue(board.marks(root: repo.root, file: file).isViewed(read.key), "the editor's key finds Review's mark")
        review.close()
    }

    func testTwoReviewsOfOneWorktreeAgree() async throws {
        let first = session(), second = session()
        first.open(); second.open()
        await waitUntil("listings") { !first.isLoading && !second.isLoading && first.state.files.count == 2 && second.state.files.count == 2 }
        first.toggleViewed("a.txt")
        XCTAssertTrue(second.isViewed("a.txt"))
        second.toggleViewed("b.txt")
        XCTAssertTrue(first.isViewed("b.txt"))
        first.close(); second.close()
    }

    func testTheMarkEndsWhenTheContentChanges() async throws {
        let review = session()
        review.open()
        await waitUntil("listing") { !review.isLoading && review.state.files.count == 2 }
        let read = try XCTUnwrap(try WorkspaceFiles.reviewViewedKey(path: "a.txt", at: repo))
        board.marks(root: repo.root, file: file).mark(read.key)
        try sandbox.write(["a.txt": "tres\n"], in: "repo")
        review.refresh(manual: true)
        await waitUntil("edit seen") { !review.isViewed("a.txt") }
        review.close()
    }
}
#endif
