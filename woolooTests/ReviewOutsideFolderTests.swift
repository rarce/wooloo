import XCTest
@testable import wooloo

/// A file of the repository outside a Space's folder, opened from that Space's Review, belongs to that Review (#489): the pure
/// rule first, then the tab, then a sandbox with a Space at `<repo>/app` and a changed `lib/y.swift`.
final class ReviewOutsideFolderRuleTests: XCTestCase {
    /// macOS's `realpath` of a path under /tmp, idempotent.
    private let privateTmp: (String) -> String = { path in
        path == "/tmp" || path.hasPrefix("/tmp/") ? "/private" + path : path
    }

    func testTheRootOfAReviewInTheFilesRepositoryIsTheFilesWorktree() {
        XCTAssertEqual(EditorWorktree.ownedRoot(reviewRoot: "/w/repo/app", reviewToplevel: "/w/repo", fileToplevel: "/w/repo",
                                                canonical: { $0 }), "/w/repo/app")
        XCTAssertEqual(EditorWorktree.ownedRoot(reviewRoot: "/w/repo/app/", reviewToplevel: "/w/repo", fileToplevel: "/w/repo/",
                                                canonical: { $0 }), "/w/repo/app", "as Review's location spells it")
        XCTAssertEqual(EditorWorktree.ownedRoot(reviewRoot: "/w/repo", reviewToplevel: "/w/repo", fileToplevel: "/w/repo",
                                                canonical: { $0 }), "/w/repo", "a Review of the top level itself")
    }

    func testARootOfAnotherRepositoryOrWorktreeIsNotTheFilesWorktree() {
        XCTAssertNil(EditorWorktree.ownedRoot(reviewRoot: "/w/repo/app", reviewToplevel: "/w/repo", fileToplevel: "/w/repo/vendor/lib",
                                              canonical: { $0 }), "the file is in a nested repository or a submodule")
        XCTAssertNil(EditorWorktree.ownedRoot(reviewRoot: "/w/repo/vendor/lib", reviewToplevel: "/w/repo/vendor/lib", fileToplevel: "/w/repo",
                                              canonical: { $0 }), "the Space's root is itself a nested repository")
        XCTAssertNil(EditorWorktree.ownedRoot(reviewRoot: "/w/other/app", reviewToplevel: "/w/other", fileToplevel: "/w/repo",
                                              canonical: { $0 }))
        XCTAssertNil(EditorWorktree.ownedRoot(reviewRoot: "/w/repo-wt/app", reviewToplevel: "/w/repo-wt", fileToplevel: "/w/repo",
                                              canonical: { $0 }), "a worktree of the same repository is another worktree")
    }

    func testTheComparisonIsOfTheTopLevelsNotOfTheRootsText() {
        // Git gave the physical top levels; the root is spelled through a link, with a prefix that is neither of them.
        XCTAssertEqual(EditorWorktree.ownedRoot(reviewRoot: "/home/me/code/app", reviewToplevel: "/data/code", fileToplevel: "/data/code",
                                                canonical: { $0 }), "/home/me/code/app")
        XCTAssertEqual(EditorWorktree.ownedRoot(reviewRoot: "/home/me/code/app/", reviewToplevel: "/data/code", fileToplevel: "/data/code/",
                                                canonical: { $0 }), "/home/me/code/app", "normalized")
        XCTAssertNil(EditorWorktree.ownedRoot(reviewRoot: "/home/me/code/app", reviewToplevel: "/data/code", fileToplevel: "/data/other",
                                              canonical: { $0 }))
    }

    func testASavedRootIsKeptOnlyWhenOpenReviewFileCouldHaveMadeIt() {
        XCTAssertEqual(EditorWorktree.restoredRoot("/w/repo/app", locationRoot: "/w/repo"), "/w/repo/app")
        for bad in ["app", "", "/", "/w/repo/app/", "/w//repo", "/w/./repo", "/w/repo/../x", "/w/repo/..", "/w/re\u{0}po"] {
            XCTAssertNil(EditorWorktree.restoredRoot(bad, locationRoot: "/w/repo"), bad)
        }
        XCTAssertNil(EditorWorktree.restoredRoot("/w/repo", locationRoot: "/w/repo"), "the tab's own location")
        XCTAssertNil(EditorWorktree.restoredRoot("/w/repo", locationRoot: "/w/repo/"), "also spelled with a slash")
    }

    func testTmpAndPrivateTmpAreOnePlace() {
        XCTAssertEqual(EditorWorktree.ownedRoot(reviewRoot: "/tmp/r/app", reviewToplevel: "/private/tmp/r", fileToplevel: "/tmp/r",
                                                canonical: privateTmp), "/tmp/r/app", "in the spelling the Review gave")
        XCTAssertEqual(EditorWorktree.ownedRoot(reviewRoot: "/private/tmp/r/app", reviewToplevel: "/private/tmp/r", fileToplevel: "/tmp/r",
                                                canonical: privateTmp), "/private/tmp/r/app")
    }
}

#if os(macOS)
/// The tab: its identity, its title among its peers and its session record.
@MainActor
final class ReviewOutsideFolderTabTests: XCTestCase {
    private let top = WorkspaceFileLocation(machine: nil, session: "s", workspaceID: "w", workspaceLabel: "w", root: "/w/repo")

    private func tab(_ reviewRoot: String?, path: String = "lib/y.swift") -> WorkspaceDocument {
        WorkspaceDocument(space: "k", location: top, path: path, kind: .file, reviewRoot: reviewRoot)
    }

    func testTheReviewIsPartOfTheTabsIdentity() {
        XCTAssertNotEqual(tab("/w/repo/app").id, tab(nil).id)
        XCTAssertNotEqual(tab("/w/repo/app").id, tab("/w/repo").id)
        XCTAssertEqual(tab("/w/repo/app").id, tab("/w/repo/app").id)
        XCTAssertEqual(tab(nil).id, "k|\(top.identity)|file||lib/y.swift", "a tab with no root keeps the id it had")
    }

    func testTabsOfOneFileFromTwoReviewsSayWhichReview() {
        let peers = [tab("/w/repo/app"), tab(nil)]
        XCTAssertEqual(peers[0].tabTitle(among: peers), "y.swift — Review of app")
        XCTAssertEqual(peers[1].tabTitle(among: peers), "y.swift — Review of repo", "named after its own location's root")
        XCTAssertEqual(tab("/w/repo/app").tabTitle(among: [tab("/w/repo/app"), tab(nil, path: "lib/z.swift")]), "y.swift",
                       "another file does not need it")
    }

    func testTheRootIsSavedWithTheSessionAndRestored() throws {
        let data = try JSONEncoder().encode(WorkspaceDocumentSnapshot(tab("/w/repo/app")))
        let restored = try JSONDecoder().decode(WorkspaceDocumentSnapshot.self, from: data).document()
        XCTAssertEqual(restored.reviewRoot, "/w/repo/app")
        XCTAssertEqual(restored.id, tab("/w/repo/app").id, "the same tab after a relaunch")
    }

    func testASessionSavedBeforeHasNoRoot() throws {
        let data = try JSONEncoder().encode(WorkspaceDocumentSnapshot(tab("/w/repo/app")))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "reviewRoot"))
        let old = try JSONSerialization.data(withJSONObject: object)
        let restored = try JSONDecoder().decode(WorkspaceDocumentSnapshot.self, from: old).document()
        XCTAssertNil(restored.reviewRoot)
        XCTAssertEqual(restored.id, tab(nil).id)
    }

    func testARootThatCannotBeOneIsDroppedOnRestore() throws {
        for bad in ["app", "../app", "/w/repo/../app", "/w/repo/app/", "/w/repo/a\u{0}pp", "", "/w/repo"] {
            var snapshot = WorkspaceDocumentSnapshot(tab(nil))
            snapshot.reviewRoot = bad
            XCTAssertNil(try snapshot.document().reviewRoot, "\(bad) (the last is the tab's own location)")
        }
    }

    func testOnlyASavedFileTabKeepsARoot() throws {
        var review = WorkspaceDocumentSnapshot(WorkspaceDocument(space: "k", location: top, path: ".", kind: .review))
        review.reviewRoot = "/w/repo/app"
        XCTAssertNil(try review.document().reviewRoot)
        var draft = WorkspaceDocumentSnapshot(WorkspaceDocument(space: "k", location: top, path: "", kind: .file))
        draft.untitledNumber = 1
        draft.reviewRoot = "/w/repo/app"
        XCTAssertNil(try draft.document().reviewRoot)
    }

    func testTheIdIsStableWhileTheTabChanges() {
        var document = tab("/w/repo/app")
        let id = document.id
        document.text = "edited"
        document.savedText = "edited"
        document.version = "v2"
        document.isPreview = true
        document.diskState = .deleted
        XCTAssertEqual(document.id, id)
        XCTAssertEqual(document.reviewRoot, "/w/repo/app")
    }
}

/// A Space at `<repo>/app` with a changed `lib/y.swift` outside it and a changed `app/x.swift` inside.
@MainActor
final class ReviewOutsideFolderTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var top: WorkspaceFileLocation!
    private var space: WorkspaceFileLocation!
    private var inside: WorkspaceFileLocation!
    private var directory: URL!
    private var viewedFile: ReviewViewedFile!
    private var notesFile: ReviewNotesFile!
    private var board: ReviewViewedBoard!
    private var inboxes: ReviewNoteInboxes!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        top = try sandbox.repository("mono", files: ["app/x.swift": "one\n", "lib/y.swift": "one\ntwo\n", "other/z.txt": "z\n"])
        space = sandbox.location("mono/app")
        inside = sandbox.location("mono/lib")
        try sandbox.write(["app/x.swift": "one\nmore\n", "lib/y.swift": "one\ntwo\nthree\n"], in: "mono")
        directory = NoteFixture.temporaryDirectory()
        viewedFile = ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json"))
        notesFile = ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json"))
        board = ReviewViewedBoard()
        inboxes = ReviewNoteInboxes()
    }

    override func tearDown() {
        ReviewViewedFile.flush()
        ReviewNotesFile.flush()
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    private func review() -> ReviewSession {
        ReviewSession(location: space, viewedFile: viewedFile, notesFile: notesFile, inboxes: inboxes, viewedBoard: board)
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    private var spaceRoot: String { ReviewWorktrees.normalized(space.root) }

    // `resolve` and the listing block their thread: the tests call them through these, as `EditorWorktreeTests` does.
    private func resolve(_ path: String, in location: WorkspaceFileLocation, reviewRoot: String? = nil) -> EditorWorktree.Resolved? {
        EditorWorktree.resolve(path: path, in: location, reviewRoot: reviewRoot)
    }

    private func listedPaths() throws -> [String] {
        try WorkspaceFiles.reviewListing(scope: .unstaged, revision: "HEAD", head: "HEAD", cache: ReviewHashCache(), at: space)
            .entries.map(\.path)
    }

    // MARK: The worktree the editor finds

    func testTheFileIsReviewsFileWhenTheTabCarriesTheReviewsRoot() async throws {
        let found = try XCTUnwrap(resolve("lib/y.swift", in: top, reviewRoot: space.root))
        XCTAssertEqual(found, EditorWorktree.Resolved(root: spaceRoot, path: "lib/y.swift"))
        XCTAssertTrue(try listedPaths().contains(found.path), "the path the Space's Review lists it under")
        let reviewRoot = await ContentCommands.reviewWorktreeEntries(at: space, panes: [], focusedDirectory: nil).entries.first?.path
        XCTAssertEqual(found.root, reviewRoot, "the root Review opens")
        let asynchronous = await EditorWorktree.worktree(ofFile: "lib/y.swift", at: top, reviewRoot: space.root)
        XCTAssertEqual(asynchronous, found)
    }

    func testATabAtTheFilesOwnFolderFindsTheSameWorktree() throws {
        let found = try XCTUnwrap(resolve("y.swift", in: inside, reviewRoot: space.root))
        XCTAssertEqual(found, EditorWorktree.Resolved(root: spaceRoot, path: "lib/y.swift"))
    }

    func testWithoutTheRootTheFileIsTheTopLevelsAsBefore() throws {
        let found = try XCTUnwrap(resolve("lib/y.swift", in: top))
        XCTAssertEqual(found, EditorWorktree.Resolved(root: ReviewWorktrees.normalized(top.root), path: "lib/y.swift"))
        XCTAssertEqual(found, resolve("lib/y.swift", in: top, reviewRoot: nil))
    }

    func testARootThatIsNotInTheFilesRepositoryIsIgnored() throws {
        let other = try sandbox.repository("other", files: ["a.txt": "a\n"])
        let toplevel = EditorWorktree.Resolved(root: ReviewWorktrees.normalized(top.root), path: "lib/y.swift")
        XCTAssertEqual(resolve("lib/y.swift", in: top, reviewRoot: other.root), toplevel)
        XCTAssertEqual(resolve("lib/y.swift", in: top, reviewRoot: sandbox.path("gone/app")), toplevel, "a local folder that no longer exists")
    }

    /// Git not answering for the root is not "the top level": the worktree is unknown, as when Git does not answer for the file.
    func testARootGitDoesNotAnswerForIsUnknownAndNotTheTopLevel() throws {
        try FileManager.default.createDirectory(atPath: sandbox.path("plain"), withIntermediateDirectories: true)
        XCTAssertNil(resolve("lib/y.swift", in: top, reviewRoot: sandbox.path("plain")), "a folder that is there but is no repository")
        XCTAssertNotNil(resolve("lib/y.swift", in: top), "the file itself is fine")
        XCTAssertEqual(resolve("lib/y.swift", in: top, reviewRoot: space.root)?.root, spaceRoot, "and a root Git answers for is used")
    }

    func testAFileInsideTheFolderIsUnchanged() throws {
        let plain = resolve("x.swift", in: space)
        XCTAssertEqual(plain, EditorWorktree.Resolved(root: spaceRoot, path: "app/x.swift"))
        XCTAssertEqual(resolve("x.swift", in: space, reviewRoot: space.root), plain)
    }

    // MARK: The mark, the note

    func testAMarkFromTheEditorShowsInTheSpacesReviewAndTheReverse() async throws {
        let session = review()
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.files.count == 2 }
        let resolved = try XCTUnwrap(resolve("lib/y.swift", in: top, reviewRoot: space.root))
        let model = EditorViewedModel(.init(board: board, file: viewedFile))
        model.update(location: top, resolved: resolved, version: "v1", isDirty: false)
        await waitUntil("key") { model.isCurrent }
        XCTAssertTrue(model.item?.isEnabled == true, "Review lists the file")
        XCTAssertTrue(model.mark())
        XCTAssertTrue(session.isViewed("lib/y.swift"), "the Space's Review shows the mark at once")
        ReviewViewedFile.flush()
        XCTAssertEqual(viewedFile.load().isViewed(try XCTUnwrap(model.key)), true)

        session.toggleViewed("lib/y.swift")
        XCTAssertFalse(model.isViewed, "unmarked in Review, unmarked in the editor")
        session.toggleViewed("lib/y.swift")
        XCTAssertTrue(model.isViewed, "marked in Review, marked in the editor")
        session.close()
    }

    func testWithoutTheRootTheTabWasAnotherWorktreesMarks() async throws {
        let session = review()
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.files.count == 2 }
        let atTop = try XCTUnwrap(resolve("lib/y.swift", in: top))
        let model = EditorViewedModel(.init(board: board, file: viewedFile))
        model.update(location: top, resolved: atTop, version: "v1", isDirty: false)
        await waitUntil("key") { model.isCurrent }
        model.mark()
        XCTAssertFalse(session.isViewed("lib/y.swift"), "the limit this change removes, kept as a contrast")
        session.close()
    }

    func testANoteFromTheEditorIsInTheSpacesInbox() async throws {
        let top = top!, spaceRoot = space.root
        var host = EditorHostActions()
        host.worktreeOfFile = { await EditorWorktree.worktree(ofFile: $0, at: top, reviewRoot: spaceRoot) }
        let model = EditorNoteModel(.init(inbox: { [inboxes, notesFile] in inboxes!.inbox(context: $0, root: $1, file: notesFile!) },
                                          copy: { _ in }, announce: { _ in }))
        let request = EditorNoteModel.Request(path: "lib/y.swift", savedText: "one\ntwo\nthree\n", selection: NSRange(location: 4, length: 3),
                                              version: nil, source: EditorNoteSource(), context: nil, label: "Space")
        await model.begin(request, using: host)
        XCTAssertEqual(model.resolved?.root, ReviewWorktrees.normalized(spaceRoot))
        model.confirm(text: "Why?")
        let session = review()
        XCTAssertEqual(session.notes.notes.map(\.text), ["Why?"], "the inbox the Space's Review shows")
        XCTAssertEqual(session.notes.notes.first?.path, "lib/y.swift")
        XCTAssertTrue(session.notes === model.inbox(context: nil))
        let atTop = inboxes.inbox(context: nil, root: ReviewWorktrees.normalized(top.root), file: notesFile)
        XCTAssertTrue(atTop.notes.isEmpty, "nothing in the inbox of the top level")
        session.close()
    }

    // MARK: Saving one of two tabs of the file

    private func twins(_ store: WorkspaceDocumentStore) async -> (rooted: WorkspaceDocument, plain: WorkspaceDocument) {
        store.open(.file, path: "lib/y.swift", at: top)
        store.open(.file, path: "lib/y.swift", at: top, reviewRoot: spaceRoot)
        for _ in 0..<500 where store.documents.contains(where: { $0.isLoading }) { try? await Task.sleep(nanoseconds: 10_000_000) }
        return (store.documents.first { $0.reviewRoot != nil }!, store.documents.first { $0.reviewRoot == nil }!)
    }

    private func settle(_ store: WorkspaceDocumentStore) async {
        for _ in 0..<500 where store.documents.contains(where: { $0.isLoading || $0.isSaving }) {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testTheSameFileFromTheReviewAndFromElsewhereIsTwoTabs() async throws {
        let store = WorkspaceDocumentStore()
        let (rooted, plain) = await twins(store)
        XCTAssertNotEqual(rooted.id, plain.id)
        XCTAssertEqual(store.documents.count, 2)
        XCTAssertEqual(rooted.text, plain.text)
        XCTAssertEqual(rooted.tabTitle(among: store.documents), "y.swift — Review of app")
    }

    /// #492 writes a tab by its `backupID` and checks its `id`; the review root is part of the `id` and never changes, so a tab
    /// that has one is read and written through its binding like any other, whichever place it has after a tab before it closes.
    func testATabWithAReviewRootIsReadAndWrittenThroughItsBinding() async throws {
        let store = WorkspaceDocumentStore()
        let (rooted, plain) = await twins(store)
        let binding = store.binding(for: rooted.id, backupID: rooted.backupID, hint: 0, fallback: rooted)
        XCTAssertNotEqual(rooted.backupID, plain.backupID)
        XCTAssertEqual(binding.wrappedValue.reviewRoot, ReviewWorktrees.normalized(spaceRoot))
        XCTAssertTrue(store.close(plain.id))
        binding.wrappedValue.findNoticeAt = Date(timeIntervalSince1970: 7)
        let after = try XCTUnwrap(store.document(rooted.id))
        XCTAssertEqual(after.findNoticeAt, Date(timeIntervalSince1970: 7), "the write reached the tab, now first")
        XCTAssertEqual(after.id, rooted.id, "the id, and the root in it, did not change")
        XCTAssertEqual(after.backupID, rooted.backupID)
        XCTAssertEqual(after.reviewRoot, rooted.reviewRoot)
    }

    func testSavingOneOfTheTwoTabsLeavesTheCleanOneCurrentWithNoNotice() async throws {
        let store = WorkspaceDocumentStore()
        let (rooted, plain) = await twins(store)
        let index = try XCTUnwrap(store.documents.firstIndex { $0.id == rooted.id })
        store.documents[index].text = "one\ntwo\nthree\nfour\n"
        XCTAssertTrue(store.save(rooted.id))
        await settle(store)
        let saved = try XCTUnwrap(store.document(rooted.id))
        let twin = try XCTUnwrap(store.document(plain.id))
        XCTAssertEqual(saved.diskState, .current)
        XCTAssertEqual(twin.text, "one\ntwo\nthree\nfour\n")
        XCTAssertEqual(twin.savedText, twin.text)
        XCTAssertEqual(twin.version, saved.version)
        XCTAssertFalse(twin.isDirty)
        XCTAssertEqual(twin.diskState, .current)
        XCTAssertNil(twin.unseen)
        XCTAssertNotNil(twin.diskReload, "a shown editor takes the new text")
        await store.checkDisk().value
        XCTAssertEqual(store.document(plain.id)?.diskState, .current, "the disk check finds nothing to report")
        XCTAssertEqual(try WorkspaceFiles.read("lib/y.swift", at: top).text, "one\ntwo\nthree\nfour\n")
    }

    /// A disk check that started before the save and reads after it must not undo what the save gave the twin: the check
    /// goes by the version the twin had when it started and leaves a tab that has since been saved over alone.
    func testADiskCheckInFlightDuringTheSaveLeavesTheTwinCurrent() async throws {
        let store = WorkspaceDocumentStore()
        let (rooted, plain) = await twins(store)
        let index = try XCTUnwrap(store.documents.firstIndex { $0.id == rooted.id })
        store.documents[index].text = "one\ntwo\nthree\nfour\n"
        let check = store.checkDisk()
        XCTAssertTrue(store.save(rooted.id))
        await check.value
        await settle(store)
        // A reload the check started lands on its own, not counted by `isLoading`: wait for the twin to be what was saved.
        for _ in 0..<300 where store.document(plain.id)?.text != "one\ntwo\nthree\nfour\n" || store.document(plain.id)?.diskState != .current {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let twin = try XCTUnwrap(store.document(plain.id))
        XCTAssertEqual(twin.text, "one\ntwo\nthree\nfour\n")
        XCTAssertEqual(twin.diskState, .current)
        XCTAssertFalse(twin.isDirty)
        XCTAssertFalse(twin.asksToOverwrite)
        XCTAssertNil(twin.overwriteVersion)
        XCTAssertEqual(twin.version, store.document(rooted.id)?.version)
    }

    func testATwinWithEditsOfItsOwnIsMarkedChangedAsBefore() async throws {
        let store = WorkspaceDocumentStore()
        let (rooted, plain) = await twins(store)
        let (rootedIndex, plainIndex) = (try XCTUnwrap(store.documents.firstIndex { $0.id == rooted.id }),
                                         try XCTUnwrap(store.documents.firstIndex { $0.id == plain.id }))
        store.documents[rootedIndex].text = "saved\n"
        store.documents[plainIndex].text = "mine\n"
        XCTAssertTrue(store.save(rooted.id))
        await settle(store)
        XCTAssertEqual(store.document(plain.id)?.text, "mine\n", "the edits are kept")
        await store.checkDisk().value
        guard case .changed = store.document(plain.id)?.diskState else { return XCTFail("the twin's file changed under its edits") }
    }

    func testATabOpenedFromTheReviewAfterARootlessOneWasEditedReadsTheDisk() async throws {
        let store = WorkspaceDocumentStore()
        store.open(.file, path: "lib/y.swift", at: top)
        for _ in 0..<500 where store.documents.contains(where: { $0.isLoading }) { try? await Task.sleep(nanoseconds: 10_000_000) }
        store.documents[0].text = "unsaved\n"
        store.open(.file, path: "lib/y.swift", at: top, reviewRoot: spaceRoot)
        await settle(store)
        let rooted = try XCTUnwrap(store.documents.first { $0.reviewRoot != nil })
        XCTAssertEqual(rooted.text, "one\ntwo\nthree\n", "the text on disk, not the other tab's edits")
        XCTAssertFalse(rooted.isDirty)
        XCTAssertEqual(store.documents[0].text, "unsaved\n")
    }
}
#endif
