import XCTest
@testable import wooloo

#if os(macOS)
private func fileText(_ lines: [String]) -> String { lines.joined(separator: "\n") + "\n" }

/// A Space whose root is a folder of its repository (`<repo>/app`): the paths Review lists start at the repository top
/// (`app/x.swift`), so every read that opens one itself has to start there (#458). The key's root stays the Space's.
@MainActor
final class ReviewSubfolderSpaceTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var top: WorkspaceFileLocation!
    private var space: WorkspaceFileLocation!
    private var directory: URL!
    private var savedTrash: (@Sendable (URL) throws -> URL)?
    private let notes = (1...6).map { "b line \($0)" }

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        top = try sandbox.repository("repo", files: [
            "top.txt": "top\n",
            "app/x.swift": "one\ntwo\n",
            "app/b.txt": fileText(notes),
            ".gitignore": "app/build/\nout/\n",
        ])
        space = sandbox.location("repo/app")
        directory = NoteFixture.temporaryDirectory()
        // A change inside the Space, one outside it, a new file inside it.
        try sandbox.write(["app/x.swift": "one\ntwo\nthree\n", "top.txt": "top\nmore\n", "app/new.swift": "new\n"], in: "repo")
    }

    override func tearDown() {
        if let savedTrash { WorkspaceFiles.trashItem = savedTrash }
        ReviewNotesFile.flush()
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    private func hash(_ path: String) throws -> String {
        try sandbox.sh("git hash-object --no-filters -- \(WorkspaceFiles.quote(path))", in: "repo")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func listing(at location: WorkspaceFileLocation, extra: [String] = []) async throws -> WorkspaceFiles.ReviewListing {
        try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceFiles.reviewListing(scope: .unstaged, revision: "HEAD", head: "HEAD", cache: ReviewHashCache(),
                                             extraPaths: extra, at: location)
        }
    }

    func testAFileOfASubfolderSpaceHasItsHashAndTheOneOutsideItToo() async throws {
        let read = try await listing(at: space)
        let entries = Dictionary(uniqueKeysWithValues: read.entries.map { ($0.path, $0) })
        XCTAssertEqual(Set(entries.keys), ["app/x.swift", "app/new.swift", "top.txt"], "the listing is the whole repository's")
        XCTAssertEqual(entries["app/x.swift"]?.contentHash, try hash("app/x.swift"))
        XCTAssertEqual(entries["app/new.swift"]?.contentHash, try hash("app/new.swift"))
        XCTAssertEqual(entries["top.txt"]?.contentHash, try hash("top.txt"))
        XCTAssertNotEqual(entries["app/x.swift"]?.contentHash, "-")
    }

    func testTheListingAtTheTopHasTheSameHashes() async throws {
        let inside = try await listing(at: space)
        let atTop = try await listing(at: top)
        XCTAssertEqual(inside.entries.map(\.path), atTop.entries.map(\.path))
        XCTAssertEqual(inside.entries.map(\.contentHash), atTop.entries.map(\.contentHash))
        XCTAssertEqual(inside.entries.map(\.counts), atTop.entries.map(\.counts))
    }

    func testAnUntrackedFileOfASubfolderSpaceHasItsCountsAndItsPatch() async throws {
        let read = try await listing(at: space)
        let entry = try XCTUnwrap(read.entries.first { $0.path == "app/new.swift" })
        XCTAssertTrue(entry.isUntracked)
        XCTAssertEqual(entry.counts, ReviewLineCounts(additions: 1, deletions: 0))
        let location = space!
        let patches = try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceFiles.reviewPatches([entry], scope: .unstaged, revision: "HEAD", options: DiffOptions(), at: location)
        }
        let patch = try XCTUnwrap(patches["app/new.swift"]).get()
        XCTAssertTrue(patch.contains("+new"), patch)
        XCTAssertTrue(patch.contains("app/new.swift"), patch)
    }

    func testHashesOfFilesWithNoChangeComeBackForASubfolderSpace() async throws {
        let read = try await listing(at: space, extra: ["app/b.txt", "app/gone.txt"])
        XCTAssertEqual(read.extraHashes["app/b.txt"], try hash("app/b.txt"))
        XCTAssertEqual(read.extraHashes["app/gone.txt"], "-")
    }

    func testTheWorkTreeFileOfASubfolderSpaceIsReadFromTheTop() async throws {
        let location = space!
        let found = try await WorkspaceFiles.blocking(at: location) {
            WorkspaceFiles.reviewWorkTreeFiles([("app/b.txt", nil), ("top.txt", nil), ("app/none.txt", nil)], at: location)
        }
        XCTAssertEqual(found["app/b.txt"]?.file, .lines(notes))
        XCTAssertEqual(found["app/b.txt"]?.hash, try hash("app/b.txt"))
        XCTAssertEqual(found["top.txt"]?.file, .lines(["top", "more"]))
        XCTAssertEqual(found["app/none.txt"]?.file, .missing)
    }

    func testTheWorkTreeFileAtTheTopIsReadAsBefore() async throws {
        let location = top!
        let found = try await WorkspaceFiles.blocking(at: location) {
            WorkspaceFiles.reviewWorkTreeFiles([("app/b.txt", nil)], at: location)
        }
        XCTAssertEqual(found["app/b.txt"]?.file, .lines(notes))
        XCTAssertEqual(found["app/b.txt"]?.hash, try hash("app/b.txt"))
    }

    func testTheEditorKeyOfAFileInASubfolderSpaceIsTheListingsKeyUnderTheSpaceRoot() async throws {
        let location = space!
        let found = try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceFiles.reviewViewedKey(path: "app/x.swift", at: location)
        }
        let key = try XCTUnwrap(found)
        XCTAssertTrue(key.isListed, "status named it: the pathspec is from the top")
        XCTAssertEqual(key.key.contentHash, try hash("app/x.swift"))
        XCTAssertEqual(key.key.root, ReviewWorktrees.normalized(space.root), "the root of the key is the Space's, not the top")
        let read = try await listing(at: space)
        let entry = try XCTUnwrap(read.entries.first { $0.path == "app/x.swift" })
        XCTAssertEqual(entry.viewedKey(root: ReviewWorktrees.normalized(space.root)), key.key)
    }

    func testTheEditorAndReviewAgreeOnTheRootAndThePathOfAFileInASubfolderSpace() async throws {
        let location = space!
        let found = try await WorkspaceFiles.blocking(at: location) { WorkspaceFiles.reviewRepository(of: location) }
        let repository = try XCTUnwrap(found)
        // The editor's answer for a file in the Space's folder: the Space's own root, and the path from the top.
        let root = EditorWorktree.root(forToplevel: repository.toplevel, directory: space.root, known: [space.root], canonical: { $0 })
        XCTAssertEqual(root, ReviewWorktrees.normalized(space.root))
        XCTAssertEqual(repository.listed("x.swift"), "app/x.swift", "the path Review lists the file under")
        let parsed = EditorWorktree.parse(Data("\(repository.toplevel)\n\(repository.prefix)\n".utf8))
        XCTAssertEqual(parsed?.prefix, repository.prefix)
        XCTAssertEqual(parsed?.toplevel, repository.toplevel)
    }

    func testTheSpaceAndTheTopNameTheTopAndTheFolder() async throws {
        let (location, topLocation) = (space!, top!)
        let found = try await WorkspaceFiles.blocking(at: location) {
            (WorkspaceFiles.reviewRepository(of: location), WorkspaceFiles.reviewRepository(of: topLocation))
        }
        XCTAssertEqual(found.0?.prefix, "app/")
        XCTAssertEqual(found.1?.prefix, "")
        XCTAssertEqual(found.0?.toplevel, found.1?.toplevel)
    }

    func testTheQuietFoldersAreTheSpacesOwnAndFromItsFolder() async throws {
        // The watcher names paths from the Space's folder, so the folders are named from it too; out/ is not watched.
        try sandbox.write(["app/build/f.o": "x\n", "out/f.o": "x\n"], in: "repo")
        _ = try sandbox.sh("git init -q nested", in: "repo/app")
        let location = space!
        let folders = try await WorkspaceFiles.blocking(at: location) { WorkspaceFiles.reviewQuietFolders(at: location) }
        XCTAssertEqual(folders, ["build", "nested"])
    }

    func testTheSignatureSeesAnEditOfAnUntrackedFileOutsideTheSpaceFolder() async throws {
        try sandbox.write(["other/u.txt": "a\n"], in: "repo")
        let location = space!
        let before = try await WorkspaceFiles.blocking(at: location) { try WorkspaceFiles.reviewSignature(scope: .unstaged, revision: "HEAD", at: location) }
        try sandbox.write(["other/u.txt": "b\n"], in: "repo")
        let after = try await WorkspaceFiles.blocking(at: location) { try WorkspaceFiles.reviewSignature(scope: .unstaged, revision: "HEAD", at: location) }
        XCTAssertNotEqual(before, after, "the signature covers what the listing lists: the whole repository")
    }

    // MARK: Reached through a symlink

    func testASpaceReachedThroughASymlinkReadsFromTheRealTopLevel() async throws {
        // `cd` into the link is logical, and `../` of it leaves the folder that holds the link, not the repository.
        _ = try sandbox.sh("ln -s repo/app link")
        let linked = sandbox.location("link")
        let read = try await listing(at: linked, extra: ["app/b.txt"])
        let entries = Dictionary(uniqueKeysWithValues: read.entries.map { ($0.path, $0) })
        XCTAssertEqual(entries["app/x.swift"]?.contentHash, try hash("app/x.swift"))
        XCTAssertEqual(entries["top.txt"]?.contentHash, try hash("top.txt"))
        XCTAssertEqual(entries["app/new.swift"]?.counts, ReviewLineCounts(additions: 1, deletions: 0))
        XCTAssertEqual(read.extraHashes["app/b.txt"], try hash("app/b.txt"))
        let signature = try await WorkspaceFiles.blocking(at: linked) { try WorkspaceFiles.reviewSignature(scope: .unstaged, revision: "HEAD", at: linked) }
        XCTAssertFalse(signature.isEmpty)
    }

    // MARK: What is written

    private func useSandboxTrash() throws {
        let trash = sandbox.path("Trash")
        try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
        savedTrash = WorkspaceFiles.trashItem
        WorkspaceFiles.trashItem = { url in
            let destination = URL(fileURLWithPath: trash).appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
    }

    func testTheTrashTakesTheListedFileAndNotAnotherAtTheDoubledPath() async throws {
        try useSandboxTrash()
        // The listed path read from the Space's folder would be app/app/new.swift: a file there is not Review's.
        try sandbox.write(["app/app/new.swift": "decoy\n"], in: "repo")
        let location = space!
        let expected = try hash("app/new.swift")
        let item = try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceFiles.reviewTrashFile(path: "app/new.swift", expecting: expected, at: location)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/app/new.swift")), "the listed file is in the Trash")
        XCTAssertEqual(try sandbox.read("app/app/new.swift", in: "repo"), "decoy\n", "the file at the doubled path is untouched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.trashPath))

        try await WorkspaceFiles.blocking(at: location) { try WorkspaceFiles.reviewRestoreTrashed(item, at: location) }
        XCTAssertEqual(try sandbox.read("app/new.swift", in: "repo"), "new\n", "it comes back where it was")
        XCTAssertEqual(try sandbox.read("app/app/new.swift", in: "repo"), "decoy\n")
    }

    func testTheTrashAtTheTopIsAsBefore() async throws {
        try useSandboxTrash()
        let location = top!
        let expected = try hash("app/new.swift")
        let item = try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceFiles.reviewTrashFile(path: "app/new.swift", expecting: expected, at: location)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/app/new.swift")))
        try await WorkspaceFiles.blocking(at: location) { try WorkspaceFiles.reviewRestoreTrashed(item, at: location) }
        XCTAssertEqual(try sandbox.read("app/new.swift", in: "repo"), "new\n")
    }

    // MARK: Unsaved tabs

    func testTheUnsavedTabsOfASubfolderSpaceAreNamedAsTheListingNamesThem() async throws {
        let location = space!
        let found = try await WorkspaceFiles.blocking(at: location) { WorkspaceFiles.reviewRepository(of: location) }
        let repository = try XCTUnwrap(found)
        let tabs: [(machine: String?, absolute: String)] = [(nil, sandbox.path("repo/app/x.swift")), (nil, sandbox.path("repo/top.txt"))]
        XCTAssertEqual(ReviewTabPaths.unsavedPaths(tabs: tabs, space: space, repository: repository), ["app/x.swift", "top.txt"],
                       "also a file of the repository outside the Space's folder")
        XCTAssertEqual(ReviewTabPaths.unsavedPaths(tabs: tabs, space: space, repository: nil), ["x.swift"],
                       "until the place of the folder is known, from the Space's root")
    }

    // MARK: A session

    private func openSession() async -> ReviewSession {
        let session = ReviewSession(location: space,
                                    viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")),
                                    notesFile: ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json")),
                                    inboxes: ReviewNoteInboxes())
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty && session.repository != nil }
        return session
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    func testAViewedMarkOfAFileInASubfolderSpaceIsKeptUntilTheFileChanges() async throws {
        let session = await openSession()
        let entry = try XCTUnwrap(session.state.entry("app/x.swift"))
        XCTAssertEqual(entry.contentHash, try hash("app/x.swift"))
        session.markViewed("app/x.swift")
        XCTAssertTrue(session.isViewed("app/x.swift"))
        session.refresh(manual: true)
        await waitUntil("refreshed") { !session.isLoading && !session.isStale("app/x.swift") }
        XCTAssertTrue(session.isViewed("app/x.swift"), "an unchanged file keeps its mark")

        // Same number of lines, so only the content hash tells.
        try sandbox.write(["app/x.swift": "one\ntwo\nTHREE\n"], in: "repo")
        session.refresh(manual: true)
        await waitUntil("mark dropped") { !session.isViewed("app/x.swift") }
        XCTAssertEqual(session.state.entry("app/x.swift")?.contentHash, try hash("app/x.swift"))
        session.close()
    }

    func testANoteOnAFileOfASubfolderSpaceIsLocated() async throws {
        let session = await openSession()
        var note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "app/b.txt", firstLine: 3, lastLine: 3, in: fileText(notes)))
        note.text = "Why?"
        try session.notes.add(note)
        await waitUntil("located") { session.noteResolutions[note.id] == .inFile(start: 3, end: 3) }
        XCTAssertEqual(session.display(of: note).state, "In the file")
        session.close()
    }

    func testAnEventOfTheWatcherNamesTheListedFileStaleAndNotAnother() async throws {
        let session = await openSession()
        await waitUntil("settled") { !session.isStale("app/x.swift") && !session.isStale("top.txt") }
        // The watcher names the path from the Space's folder.
        session.live.onChange(["x.swift"])
        XCTAssertTrue(session.isStale("app/x.swift"), "the listed path, not the watcher's")
        XCTAssertFalse(session.isStale("x.swift"))
        XCTAssertFalse(session.isStale("top.txt"), "not everything: the prefix was known")
        await waitUntil("read") { !session.isStale("app/x.swift") }
        session.close()
    }

    func testAnEventRereadsAnEditThatKeepsTheCounts() async throws {
        let session = await openSession()
        try sandbox.write(["app/x.swift": "one\ntwo\nTHREE\n"], in: "repo")
        session.live.onChange(["x.swift"])
        let expected = try hash("app/x.swift")
        await waitUntil("hash of the new text") { session.state.entry("app/x.swift")?.contentHash == expected }
        session.close()
    }

    func testAnActionsRefreshInvalidatesTheListedPathOnce() async throws {
        let session = await openSession()
        // What an action names is the listing's path already: it must not get the folder's prefix a second time.
        try sandbox.write(["app/x.swift": "one\ntwo\nTHREE\n"], in: "repo")
        session.refreshReleasingBusy(paths: ["app/x.swift"])
        let expected = try hash("app/x.swift")
        await waitUntil("hash of the new text") { session.state.entry("app/x.swift")?.contentHash == expected }
        session.close()
    }

    func testARefreshOfOneFileAlsoReadsAgainTheFilesOutsideTheFolder() async throws {
        let session = await openSession()
        // No event reaches the review from outside the folder, so the next refresh is when this edit is noticed: the
        // counts stay the same, which is all the stored hash is keyed by.
        try sandbox.write(["top.txt": "top\nMORE\n"], in: "repo")
        session.refresh(manual: false, paths: ["app/x.swift"])
        let expected = try hash("top.txt")
        await waitUntil("hash of the new text") { session.state.entry("top.txt")?.contentHash == expected }
        session.close()
    }

    func testAFailedFirstLookupIsAskedAgainAndDiscardWaitsForIt() async throws {
        let session = ReviewSession(location: space,
                                    viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")),
                                    notesFile: ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json")),
                                    inboxes: ReviewNoteInboxes())
        // As an SSH connection that dropped: git does not say where the repository is.
        session.repositoryLookup = { _ in nil }
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        XCTAssertNil(session.repository)
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("patch") { session.diff.files.first { $0.path == "app/x.swift" }?.hunks.isEmpty == false }
        let key = try XCTUnwrap(session.diff.files.first { $0.path == "app/x.swift" }?.key)
        await waitUntil("refused") { session.actions.availability(of: .discard, for: .file(key)) == .unavailable(reason: ReviewActions.repositoryUnknown) }

        // The next read asks again, whatever it names.
        session.repositoryLookup = { WorkspaceFiles.reviewRepository(of: $0) }
        session.refresh(manual: true)
        await waitUntil("known") { session.repository?.prefix == "app/" }
        await waitUntil("available") { session.actions.availability(of: .discard, for: .file(key)) == .available }
        session.close()
    }

    func testADiscardOfAFileWithAnUnsavedTabIsRefusedInASubfolderSpace() async throws {
        let session = await openSession()
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("patch") { session.diff.files.first { $0.path == "app/x.swift" }?.hunks.isEmpty == false }
        let key = try XCTUnwrap(session.diff.files.first { $0.path == "app/x.swift" }?.key)
        await waitUntil("available") { session.actions.availability(of: .discard, for: .file(key)) == .available }
        let tabs: [(machine: String?, absolute: String)] = [(nil, sandbox.path("repo/app/x.swift"))]
        session.setUnsavedPaths(ReviewTabPaths.unsavedPaths(tabs: tabs, space: space, repository: session.repository))
        XCTAssertEqual(session.actions.availability(of: .discard, for: .file(key)), .unavailable(reason: "Save or close the editor tab first"))
        session.close()
    }
}
#endif
