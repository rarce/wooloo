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

    func testTheSpaceAndTheTopNameTheTopAndTheFolder() async throws {
        let (location, topLocation) = (space!, top!)
        let found = try await WorkspaceFiles.blocking(at: location) { (WorkspaceFiles.reviewTop(of: location), WorkspaceFiles.reviewTop(of: topLocation)) }
        XCTAssertEqual(found.0?.prefix, "app/")
        XCTAssertEqual(found.1?.prefix, "")
        XCTAssertEqual(found.0?.toplevel, found.1?.toplevel)
    }

    func testTheEditorAndReviewAgreeOnTheRootAndThePathOfAFileInASubfolderSpace() async throws {
        let location = space!
        let found = try await WorkspaceFiles.blocking(at: location) { WorkspaceFiles.reviewTop(of: location) }
        let git = try XCTUnwrap(found)
        // The editor's answer for a file in the Space's folder: the Space's own root, and the path from the top.
        let root = EditorWorktree.root(forToplevel: git.toplevel, directory: space.root, known: [space.root], canonical: { $0 })
        XCTAssertEqual(root, ReviewWorktrees.normalized(space.root))
        XCTAssertEqual(git.prefix + "x.swift", "app/x.swift", "the path Review lists the file under")
        let parsed = EditorWorktree.parse(Data("\(git.toplevel)\n\(git.prefix)\n".utf8))
        XCTAssertEqual(parsed?.prefix, git.prefix)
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

    // MARK: A session

    private func openSession() async -> ReviewSession {
        let session = ReviewSession(location: space,
                                    viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")),
                                    notesFile: ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json")),
                                    inboxes: ReviewNoteInboxes())
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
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
        try? await Task.sleep(for: .milliseconds(500))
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
}
#endif
