import XCTest
@testable import wooloo

/// The read behind the graph of Explorer > History against real repositories, on this Mac and through a stand-in for `ssh`
/// that runs the remote command with the local shell.
final class WorkspaceHistoryTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private let machine = HerdrMachineProfile(id: "dev", label: "Dev box", target: "dev@example.test", session: "default", enabled: true)

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try sandbox.write(["bin/ssh": """
            #!/bin/sh
            echo call >> '\(sandbox.path("ssh.log"))'
            for command; do :; done
            cd '\(sandbox.base)'
            exec /bin/sh -c "$command"
            """], in: ".")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.path("bin/ssh"))
        WorkspaceFiles.sshExecutable = sandbox.path("bin/ssh")
    }

    override func tearDown() {
        WorkspaceFiles.sshExecutable = "/usr/bin/ssh"
        sandbox.tearDown()
    }

    private func remote(_ name: String) -> WorkspaceFileLocation {
        WorkspaceFileLocation(machine: machine, session: "default", workspaceID: name, workspaceLabel: name, root: sandbox.path(name))
    }

    /// The same check on this Mac and over SSH.
    private func both(_ name: String = "repo", _ check: (WorkspaceFileLocation) throws -> Void) rethrows {
        try check(sandbox.location(name))
        try check(remote(name))
    }

    private func read(_ location: WorkspaceFileLocation, since signature: String? = nil, crewBase: String? = nil,
                      limit: Int = 200) throws -> HistoryReading {
        try XCTUnwrap(WorkspaceFiles.history(since: signature, crewBase: crewBase, limit: limit, at: location))
    }

    /// `repo` with three commits on `main`, the last of them as `origin/main`.
    private func repository() throws {
        try sandbox.repository("repo")
        try commit("Second")
        try commit("Third")
        try sandbox.sh("""
            git remote add origin ../nowhere.git
            git update-ref refs/remotes/origin/main HEAD
            git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
            """, in: "repo")
    }

    private var clock = 1_700_000_000
    private func commit(_ title: String, in name: String = "repo", file: String? = nil) throws {
        clock += 60
        if let file { try sandbox.write([file: title + "\n"], in: name) }
        try sandbox.sh("""
            git add -A
            GIT_AUTHOR_DATE='\(clock) +0000' GIT_COMMITTER_DATE='\(clock) +0000' git commit -q --allow-empty -m \(WorkspaceFiles.quote(title))
            """, in: name)
    }

    private func titles(_ reading: HistoryReading) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: HistoryGraph(reading).groups.map { ($0.name, $0.commits.map(\.subject)) })
    }

    // MARK: What it finds

    func testTheBaseTheBranchesAndTheirWorktrees() throws {
        try repository()
        try sandbox.sh("""
            git worktree add -q -b topic ../topic HEAD~1
            git worktree add -q --detach '../two words' HEAD
            git branch landed HEAD~1
            git branch loose
            """, in: "repo")
        try commit("Topic 1", in: "topic")
        try commit("Topic 2", in: "topic")
        try commit("Alone", in: "two words")
        try both { location in
            let reading = try read(location)
            XCTAssertEqual(reading.base, HistoryBase(name: "origin/main", branch: Data("main".utf8), isHead: false))
            XCTAssertEqual(reading.main.map(\.subject), ["Third", "Second", "Initial"])
            XCTAssertEqual(reading.main.map(\.parents.count), [1, 1, 0])
            XCTAssertEqual(reading.main.first?.author, "Test Author")
            XCTAssertEqual(reading.checkout, sandbox.path("repo"))
            XCTAssertEqual(titles(reading), ["topic": ["Topic 2", "Topic 1"], "two words (detached)": ["Alone"]],
                           "landed and loose have nothing the base lacks, and no worktree")
            let graph = HistoryGraph(reading)
            XCTAssertEqual(graph.groups.map(\.behind), [1, 0])
            XCTAssertEqual(graph.groups.map(\.unpushed), [2, 1])
            XCTAssertFalse(graph.hasMore)
        }
    }

    func testWhatIsNotPushed() throws {
        try repository()
        try sandbox.sh("git switch -q -c topic", in: "repo")
        try commit("One")
        try sandbox.sh("git update-ref refs/remotes/origin/topic HEAD && git branch -q --set-upstream-to=origin/topic", in: "repo")
        try commit("Two")
        try sandbox.sh("git branch other origin/main", in: "repo")
        try sandbox.sh("git worktree add -q ../other other", in: "repo")
        try commit("Mine", in: "other")
        try both { location in
            let groups = HistoryGraph(try read(location)).groups
            XCTAssertEqual(groups.map(\.name), ["topic", "other"])
            XCTAssertEqual(groups.map(\.unpushed), [1, 1])
            XCTAssertEqual(groups.map(\.isUnpublished), [false, true])
        }
        // Without a remote "not pushed" says nothing.
        try sandbox.sh("git for-each-ref --format='delete %(refname)' refs/remotes | git update-ref --no-deref --stdin", in: "repo")
        try both { XCTAssertEqual(try read($0).unpushed, []) }
    }

    /// The base is the one Review compares with, whatever the repository has.
    func testTheBaseIsReviews() throws {
        try repository()
        try sandbox.sh("git branch develop && git branch master", in: "repo")
        let setups = ["git symbolic-ref --delete refs/remotes/origin/HEAD", "git config init.defaultBranch develop",
                      "git config init.defaultBranch missing", "git branch -q -m main trunk", "git branch -q -m master other"]
        func check(_ crewBase: String?, _ location: WorkspaceFileLocation, _ setup: String) throws {
            let base = try read(location, crewBase: crewBase).base
            switch WorkspaceFiles.reviewBranchBase(crewBase: crewBase, at: location) {
            case .base(let name): XCTAssertEqual(base?.name, name, setup)
            case .unavailable: XCTAssertEqual(base, HistoryBase(name: "trunk", branch: Data("trunk".utf8), isHead: true), setup)
            }
        }
        for crewBase in [nil, "develop", "origin/missing", "--all", "$(touch hacked)"] {
            try both { try check(crewBase, $0, crewBase ?? "") }
        }
        for setup in setups {
            try sandbox.sh(setup, in: "repo")
            try check(nil, sandbox.location("repo"), setup)
        }
        try check("origin/main", sandbox.location("repo"), "The crew's, where there is no other")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/hacked")))
    }

    func testAMergeOfTheBaseAndASpaceInAFolder() throws {
        try repository()
        try sandbox.sh("git switch -q -c topic HEAD~2 && mkdir app", in: "repo")
        try commit("One", file: "app/one.txt")
        try sandbox.sh("git merge -q -m 'Merge main' origin/main", in: "repo")
        try commit("Two", file: "app/two.txt")
        try both("repo/app") { location in
            let reading = try read(location)
            let group = try XCTUnwrap(HistoryGraph(reading).current)
            XCTAssertEqual(group.commits.map(\.subject), ["Two", "Merge main", "One"])
            XCTAssertEqual(group.behind, 0)
        }
    }

    func testAnEmptyRepositoryAndAFolderWithoutOne() throws {
        try sandbox.sh("git init -q -b main empty && mkdir plain")
        try both("empty") { location in
            let reading = try read(location)
            XCTAssertEqual(reading.main, [])
            XCTAssertEqual(reading.worktrees, [])
            XCTAssertEqual(HistoryGraph(reading).rows(), [])
        }
        try both("plain") { XCTAssertThrowsError(try WorkspaceFiles.history(at: $0)) }
        // The script must not go on in the folder it starts from, which here is a repository.
        try sandbox.sh("git init -q -b main . && git -c user.name=a -c user.email=a@b commit -q --allow-empty -m Outer")
        try both("missing") { XCTAssertThrowsError(try WorkspaceFiles.history(at: $0)) }
    }

    /// A long branch leaves the others their commits, and says itself that it goes on.
    func testALongBranchTakesNoRoomFromTheOthers() throws {
        try repository()
        try sandbox.sh("""
            git update-ref refs/remotes/origin/work HEAD
            git worktree add -q -b short ../short HEAD~1 && GIT_COMMITTER_DATE='1500000000 +0000' git -C ../short commit -q --allow-empty -m Short
            git switch -q -c long
            for i in $(seq 1 130); do git commit -q --allow-empty -m "Long $i"; done
            git switch -q -c top && git commit -q --allow-empty -m Top
            """, in: "repo")
        try both { location in
            let groups = HistoryGraph(try read(location)).groups
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: groups.map { ($0.name, $0.commits.count) }), ["top": 1, "long": 100, "short": 1])
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: groups.map { ($0.name, $0.unpushed) }), ["top": 1, "long": 100, "short": 1])
            XCTAssertEqual(groups.filter(\.isCut).map(\.name), ["long"])
            XCTAssertEqual(groups.first { $0.name == "short" }?.attach, .main(1))
        }
    }

    /// Without a commit to name, `git log --stdin` would answer with HEAD.
    func testABranchWithoutCommitsReadsNone() throws {
        try repository()
        try sandbox.sh("git worktree add -q -b new ../new HEAD~1", in: "repo")
        try both { location in
            let reading = try read(location)
            XCTAssertEqual(HistoryGraph(reading).groups.map(\.name), ["new"])
            XCTAssertEqual(reading.work.map(\.subject), [])
        }
    }

    func testFurtherPages() throws {
        try repository()
        try both { location in
            let first = try read(location, limit: 2)
            XCTAssertEqual(first.main.count, 2)
            XCTAssertTrue(HistoryGraph(first).hasMore)
            XCTAssertFalse(HistoryGraph(try read(location, limit: 3)).hasMore, "The first commit has no parent")
        }
    }

    // MARK: Untrusted text

    func testNamesAndTitlesAreOnlyText() throws {
        try repository()
        let title = "end \u{1F}\u{1E}\u{1} main %x00 $(touch hacked) `touch hacked` \u{202E}é"
        let path = "line\nHEAD 0123456789012345678901234567890123456789\nbranch refs"
        try sandbox.sh("""
            git worktree add -q -b "it's/ñandú" \(WorkspaceFiles.quote("../" + path))
            git update-ref refs/heads/--all HEAD~1
            git switch -q --detach
            git update-ref refs/heads/-n $(git commit-tree -p HEAD -m 'Dash' 'HEAD^{tree}')
            """, in: "repo")
        try commit(title, in: path)
        try sandbox.sh("git config user.name 'worktrees' && git config log.showSignature true && git config log.decorate full", in: "repo")
        try both { location in
            let reading = try read(location)
            XCTAssertEqual(titles(reading), ["it's/ñandú": [title], "-n": ["Dash"], "repo (detached)": []])
            XCTAssertEqual(reading.worktrees.map(\.path).sorted(), [sandbox.path(path), sandbox.path("repo")].sorted())
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/hacked")))
    }

    func testAnswersThatAreCutShortAreErrors() throws {
        try repository()
        let whole = Data("state\0abc\0/repo\0\0base\0main\0refs/heads/main\0branch\00\0refs\0\0worktrees\0\0end\0".utf8)
        XCTAssertEqual(try HistoryParser.parse(whole, mainLimit: 1)?.base?.name, "main")
        XCTAssertNil(try HistoryParser.parse(Data("same\0".utf8), mainLimit: 1))
        for length in 0..<(whole.count - 1) {
            XCTAssertThrowsError(try HistoryParser.parse(whole.prefix(length), mainLimit: 1), "\(length)")
        }
    }

    // MARK: Refresh

    /// The check of an SSH Space every few seconds: one command, a few bytes and no history.
    func testAnUnchangedRepositoryAnswersOnlyThat() throws {
        try repository()
        let signature = try read(remote("repo")).signature
        XCTAssertEqual(try read(sandbox.location("repo")).signature, signature)
        try FileManager.default.removeItem(atPath: sandbox.path("ssh.log"))
        let (answer, processes) = try WorkspaceProcessLog.collect { try WorkspaceFiles.history(since: signature, at: remote("repo")) }
        XCTAssertNil(answer)
        XCTAssertEqual(try sandbox.read("ssh.log", in: "."), "call\n")
        XCTAssertEqual(processes.count, 1)
        XCTAssertLessThan(processes.first?.bytes ?? .max, 100)
        XCTAssertNil(try WorkspaceFiles.history(since: signature, at: sandbox.location("repo")))
        // Work that no commit has yet is not in the graph.
        try sandbox.write(["a.txt": "edited\n"], in: "repo")
        XCTAssertNil(try WorkspaceFiles.history(since: signature, at: sandbox.location("repo")))
    }

    func testEveryChangeTheGraphShowsIsSeen() throws {
        try repository()
        try sandbox.sh("git worktree add -q -b topic ../topic && git worktree add -q --detach ../alone", in: "repo")
        let changes: [(String, String)] = [
            ("a commit in another worktree", "git -C ../topic commit -q --allow-empty -m New"),
            ("a commit on a detached HEAD", "git -C ../alone commit -q --allow-empty -m New"),
            ("a branch", "git branch fresh topic"),
            ("a push", "git update-ref refs/remotes/origin/topic topic"),
            ("an upstream", "git branch -q --set-upstream-to=origin/topic topic"),
            ("a fetch", "git update-ref refs/remotes/origin/main topic"),
            ("a fetch that brings nothing", "touch -t 202001010000 .git/FETCH_HEAD"),
            ("a switch", "git switch -q fresh"),
            ("another default branch", "git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/topic"),
            ("a worktree that goes", "git worktree remove ../alone"),
            ("a commit that replaces another", "git replace HEAD~1 $(git commit-tree -m Other 'HEAD^{tree}')"),
            ("another base", "git symbolic-ref --delete refs/remotes/origin/HEAD && git config init.defaultBranch fresh"),
            ("and another", "git config init.defaultBranch main"),
        ]
        var signature = try read(sandbox.location("repo")).signature
        for (name, script) in changes {
            try sandbox.sh(script, in: "repo")
            let next = try WorkspaceFiles.history(since: signature, at: sandbox.location("repo"))
            signature = try XCTUnwrap(next, name).signature
        }
        XCTAssertNotNil(try read(sandbox.location("repo")).fetched)
        XCTAssertNotNil(try WorkspaceFiles.history(since: signature, crewBase: "topic", at: sandbox.location("repo")))
    }

    /// An agent that is committing holds the index's lock; reading the graph neither needs it nor touches the index.
    func testItLeavesTheIndexAndItsLockAlone() throws {
        try repository()
        try sandbox.write(["a.txt": "one\n"], in: "repo")
        let index = sandbox.path("repo/.git/index")
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: index)
        try sandbox.write([".git/index.lock": ""], in: "repo")
        try both { XCTAssertEqual(try read($0).main.count, 3) }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: index)[.modificationDate] as? Date, old)
        XCTAssertTrue(FileManager.default.fileExists(atPath: index + ".lock"))
    }
}
