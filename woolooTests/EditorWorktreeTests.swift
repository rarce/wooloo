import XCTest
@testable import wooloo

final class EditorWorktreeTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private let box = HerdrMachineProfile(id: "box", label: "Box", target: "ssh://dev@example.test", session: "default", enabled: true)

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
    }

    override func tearDown() {
        sandbox.tearDown()
        WorkspaceFiles.sshExecutable = "/usr/bin/ssh"
    }

    private func resolve(_ path: String, in space: WorkspaceFileLocation) -> EditorWorktree.Resolved? {
        EditorWorktree.resolve(path: path, in: space)
    }

    /// The worktree Review would open for a pane in `directory` (what Review → Open Review Changes does).
    private func reviewRoot(for directory: String, in space: WorkspaceFileLocation) async -> String? {
        let pane = ReviewWorktrees.Pane(cwd: directory, agent: nil, agentStatus: nil)
        return await ContentCommands.reviewWorktreeEntries(at: space, panes: [pane], focusedDirectory: directory).focused
    }

    // MARK: Pure matching

    /// macOS's `realpath` of a path under /tmp, idempotent: a path that is already /private/tmp stays as it is.
    private let privateTmp: (String) -> String = { path in
        path == "/tmp" || path.hasPrefix("/tmp/") ? "/private" + path : path
    }

    func testTheToplevelTakesTheSpellingOfTheKnownPlace() {
        XCTAssertEqual(EditorWorktree.root(forToplevel: "/private/tmp/r", directory: "/tmp/r/src",
                                           known: ["/tmp/r/", "/tmp/r/w"], canonical: privateTmp), "/tmp/r")
        XCTAssertEqual(EditorWorktree.root(forToplevel: "/private/tmp/r/w/", directory: "/tmp/r/w/docs",
                                           known: ["/tmp/r", "/tmp/r/w"], canonical: privateTmp), "/tmp/r/w")
    }

    func testAnUnknownToplevelIsKeptNormalized() {
        XCTAssertEqual(EditorWorktree.root(forToplevel: "/x/y/", directory: "/x/y", known: ["/a"], canonical: { $0 }), "/x/y")
        XCTAssertEqual(EditorWorktree.root(forToplevel: "/x/y", directory: "/x/y", known: [], canonical: { $0 }), "/x/y")
        XCTAssertNil(EditorWorktree.match(toplevel: "/x/y", directory: "/x/y", known: ["/a"], canonical: { $0 }))
    }

    func testTheFirstKnownSpellingWins() {
        let canonical: (String) -> String = { $0 == "/link" ? "/real" : $0 }
        XCTAssertEqual(EditorWorktree.root(forToplevel: "/real", directory: "/real", known: ["/link", "/real"], canonical: canonical),
                       "/link")
    }

    func testASpaceThatIsASubfolderOfItsRepositoryKeepsItsOwnRoot() {
        // The Space is /r/app, in the repository /r: Review offers /r/app as the checkout.
        XCTAssertEqual(EditorWorktree.root(forToplevel: "/r", directory: "/r/app/src", known: ["/r/app"], canonical: { $0 }),
                       "/r/app")
        // A file of the repository outside the Space's folder is not the Space's checkout.
        XCTAssertEqual(EditorWorktree.root(forToplevel: "/r", directory: "/r/docs", known: ["/r/app"], canonical: { $0 }), "/r")
    }

    func testTheDeepestWorktreeHoldingTheFileWins() {
        let known = ["/r", "/r/.worktrees/w"]
        XCTAssertEqual(EditorWorktree.root(forToplevel: "/r/.worktrees/w", directory: "/r/.worktrees/w/src", known: known,
                                           canonical: { $0 }), "/r/.worktrees/w")
        // The Space's own folder holds the file, but it is not inside the worktree that is its top level.
        XCTAssertEqual(EditorWorktree.root(forToplevel: "/r", directory: "/r/src", known: known, canonical: { $0 }), "/r")
    }

    func testTheOutputOfRevParseIsParsed() {
        XCTAssertEqual(EditorWorktree.parse(Data("/r\nsrc/\n".utf8))?.toplevel, "/r")
        XCTAssertEqual(EditorWorktree.parse(Data("/r\nsrc/\n".utf8))?.prefix, "src/")
        XCTAssertEqual(EditorWorktree.parse(Data("/r\n\n".utf8))?.prefix, "")
        XCTAssertNil(EditorWorktree.parse(Data("/r\n".utf8)))
        XCTAssertNil(EditorWorktree.parse(Data()))
        XCTAssertNil(EditorWorktree.parse(Data("/a\nb\nsrc/\n".utf8)), "A path with a newline is not read")
    }

    // MARK: With Git

    func testAFileOfTheSpacesCheckout() async throws {
        let space = try sandbox.repository("r", files: ["a.txt": "one\n", "src/b.txt": "two\n"])
        let top = resolve("a.txt", in: space)
        XCTAssertEqual(top, .init(root: sandbox.path("r"), path: "a.txt"))
        let nested = resolve("src/b.txt", in: space)
        XCTAssertEqual(nested, .init(root: sandbox.path("r"), path: "src/b.txt"))
        let key = await reviewRoot(for: space.absolutePath("src"), in: space)
        XCTAssertEqual(nested?.root, key)
    }

    func testTmpAndPrivateTmpAreOnePlace() async throws {
        try sandbox.repository("r")
        // A Space that spells its root through the /tmp link.
        let spelled = sandbox.path("r").replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
        let space = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "r", workspaceLabel: "r", root: spelled)
        let found = resolve("a.txt", in: space)
        XCTAssertEqual(found?.root, spelled, "The Space's own spelling, not Git's /private/tmp")
        let key = await reviewRoot(for: spelled, in: space)
        XCTAssertEqual(found?.root, key)
    }

    func testASymlinkedCheckoutKeepsTheLinksSpelling() async throws {
        try sandbox.repository("real", files: ["a.txt": "one\n", "src/b.txt": "two\n"])
        try sandbox.sh("ln -s real link")
        let space = sandbox.location("link")
        let found = resolve("src/b.txt", in: space)
        XCTAssertEqual(found, .init(root: sandbox.path("link"), path: "src/b.txt"))
        let key = await reviewRoot(for: space.absolutePath("src"), in: space)
        XCTAssertEqual(found?.root, key)
    }

    func testANestedWorktreeIsItsOwnRoot() async throws {
        let space = try sandbox.repository("r")
        try sandbox.sh("git worktree add -q .worktrees/w -b w", in: "r")
        try sandbox.write(["a.txt": "other\n", "docs/c.md": "# c\n"], in: "r/.worktrees/w")
        let found = resolve(".worktrees/w/docs/c.md", in: space)
        XCTAssertEqual(found, .init(root: sandbox.path("r/.worktrees/w"), path: "docs/c.md"))
        let key = await reviewRoot(for: space.absolutePath(".worktrees/w/docs"), in: space)
        XCTAssertEqual(found?.root, key)
        XCTAssertEqual(resolve("a.txt", in: space)?.root, sandbox.path("r"), "The checkout's own files are not the worktree's")
    }

    func testASpaceThatIsASubfolderOfItsRepositoryAgreesWithReview() async throws {
        try sandbox.repository("r", files: ["app/x.txt": "one\n", "docs/y.md": "# y\n"])
        let space = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "app", workspaceLabel: "app",
                                          root: sandbox.path("r/app"))
        try sandbox.write(["app/x.txt": "two\n"], in: "r")
        let found = resolve("x.txt", in: space)
        XCTAssertEqual(found?.root, sandbox.path("r/app"), "The checkout Review offers is the Space's folder")
        let key = await reviewRoot(for: space.root, in: space)
        XCTAssertEqual(found?.root, key)
        // Review names the file from the repository's top level, whatever its root is.
        let listing = try reviewListing(of: space)
        XCTAssertEqual(listing, ["app/x.txt"])
        XCTAssertEqual(found?.path, listing.first)
    }

    private func reviewListing(of space: WorkspaceFileLocation) throws -> [String] {
        try WorkspaceFiles.reviewListing(scope: .unstaged, revision: "HEAD", head: "HEAD", cache: ReviewHashCache(), at: space)
            .entries.map(\.path)
    }

    func testAWorktreeAddedBehindItsBackIsFound() throws {
        let space = try sandbox.repository("r")
        XCTAssertNotNil(resolve("a.txt", in: space), "The list of worktrees is read and kept")
        // An agent adds a worktree in a terminal: nothing tells the repository to reload.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "cd \"$1\" && git worktree add -q .worktrees/w -b w", "sh", sandbox.path("r")]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        try sandbox.write(["docs/c.md": "# c\n"], in: "r/.worktrees/w")
        XCTAssertEqual(resolve(".worktrees/w/docs/c.md", in: space), .init(root: sandbox.path("r/.worktrees/w"), path: "docs/c.md"))
    }

    func testAFileOutsideAnyRepositoryHasNoWorktree() throws {
        try sandbox.write(["x.txt": "x\n"], in: "plain")
        XCTAssertNil(resolve("x.txt", in: sandbox.location("plain")))
    }

    func testAFileOnAnSSHMachine() throws {
        try sandbox.repository("box", files: ["a.txt": "remote\n", "src/main.swift": "print(2)\n"])
        try sandbox.write(["bin/ssh": "#!/bin/sh\nfor command; do :; done\ncd '\(sandbox.base)'\nexec /bin/sh -c \"$command\"\n"], in: ".")
        try sandbox.sh("chmod 755 bin/ssh")
        WorkspaceFiles.sshExecutable = sandbox.path("bin/ssh")
        let space = WorkspaceFileLocation(machine: box, session: "default", workspaceID: "box", workspaceLabel: "box",
                                          root: sandbox.path("box"))
        XCTAssertEqual(resolve("src/main.swift", in: space), .init(root: sandbox.path("box"), path: "src/main.swift"))
        XCTAssertEqual(resolve("a.txt", in: space)?.root, sandbox.path("box"))
    }

    func testWhatWasReadIsKeptUntilTheRepositoryReloads() throws {
        let space = try sandbox.repository("r", files: ["src/a.txt": "one\n"])
        XCTAssertNotNil(resolve("src/a.txt", in: space))
        // Git can no longer answer, but the answer for this folder was kept.
        try FileManager.default.removeItem(atPath: sandbox.path("r/.git"))
        XCTAssertNotNil(resolve("src/a.txt", in: space))
        WorkspaceFiles.forgetRecentResults(at: space)
        XCTAssertNil(resolve("src/a.txt", in: space), "A reload reads again")
    }
}

final class EditorWorktreeAsyncTests: XCTestCase {
    func testTheAsyncFormGivesTheSameAnswer() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let space = try sandbox.repository("r", files: ["src/a.txt": "one\n"])
        let found = await EditorWorktree.worktree(ofFile: "src/a.txt", at: space)
        XCTAssertEqual(found, .init(root: sandbox.path("r"), path: "src/a.txt"))
        let outside = await EditorWorktree.worktree(ofFile: "x.txt", at: sandbox.location("nowhere"))
        XCTAssertNil(outside)
    }
}
