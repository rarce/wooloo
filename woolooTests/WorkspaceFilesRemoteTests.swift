import XCTest
@testable import wooloo

/// The SSH paths of `WorkspaceFiles`. A fake `ssh` records its arguments, prints the warning
/// OpenSSH 10 writes to stderr, and runs the remote command with the local shell, so the
/// scripts sent to a remote machine run as they would there.
final class WorkspaceFilesRemoteTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private let machine = HerdrMachineProfile(id: "dev", label: "Dev box", target: "ssh://dev@example.test:2222",
                                              session: "default", enabled: true)
    private let walkBudget = WorkspaceFiles.folderWalkBudget
    private static let warning = "** WARNING: connection is not using a post-quantum key exchange algorithm."

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try sandbox.write(["bin/ssh": """
            #!/bin/sh
            printf '%s\\0' "$@" >> '\(sandbox.path("ssh.log"))'
            printf '\\036' >> '\(sandbox.path("ssh.log"))'
            echo '\(Self.warning)' >&2
            [ -e '\(sandbox.path("slow"))' ] && sleep 0.4
            for command; do :; done
            [ -d '\(sandbox.path("shims"))' ] && PATH='\(sandbox.path("shims"))':$PATH && export PATH
            cd '\(sandbox.base)'
            exec /bin/sh -c "$command"
            """], in: ".")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.path("bin/ssh"))
        WorkspaceFiles.sshExecutable = sandbox.path("bin/ssh")
        // A walk of a few small folders can take longer than the app's 2 s on a busy machine, and would then be partial (#531).
        // The tests of the time limit set their own.
        WorkspaceFiles.folderWalkBudget = 30
    }

    override func tearDown() {
        WorkspaceFiles.sshExecutable = "/usr/bin/ssh"
        WorkspaceFiles.folderWalkBudget = walkBudget
        sandbox.tearDown()
    }

    private func remote(_ name: String, machine: HerdrMachineProfile? = nil) -> WorkspaceFileLocation {
        WorkspaceFileLocation(machine: machine ?? self.machine, session: "default", workspaceID: name,
                              workspaceLabel: name, root: sandbox.path(name))
    }

    func testBlameUsesTheRemoteRepositoryAndPassesThePathLiterally() throws {
        let name = "blame repo"
        let path = "dir/a quote's [name].txt"
        try sandbox.repository(name, files: [path: "remote\n"])
        let blame = try XCTUnwrap(WorkspaceFiles.gitBlame(path, at: remote(name)))
        XCTAssertEqual(blame.text, ["remote\n"])
        XCTAssertEqual(try invocations().count, 1)
        XCTAssertEqual(blame.commits.first?.subject, "Initial")
        XCTAssertEqual(blame.commits.first?.id.count, 40)
    }

    func testChangeLineCountsIncludeUntrackedPathsThroughSSH() throws {
        try sandbox.repository("repo", files: ["a.txt": "before\n"])
        let untracked = "it's\nnew.txt"
        try sandbox.write(["a.txt": "after\n", untracked: "one\ntwo", "new.md": "one\n"], in: "repo")

        let changes = try WorkspaceFiles.listing(at: remote("repo")).changes
        let before = try invocations().count
        XCTAssertEqual(try WorkspaceFiles.changeLineCounts(at: remote("repo"), changes: changes), [
            "a.txt": WorkspaceLineCounts(additions: 1, deletions: 1),
            untracked: WorkspaceLineCounts(additions: 2, deletions: 0),
            "new.md": WorkspaceLineCounts(additions: 1, deletions: 0)
        ])
        XCTAssertEqual(try invocations().count - before, 2, "Untracked files share a remote batch")
    }

    func testChangesInSubdirectoryUseSpaceRelativePathsThroughSSH() throws {
        let folder = "source folder"
        let edited = "modified \nname.txt"
        let untracked = "untracked \nname.txt"
        try sandbox.repository("repo", files: [
            folder + "/before.txt": "old\nlines\n",
            folder + "/" + edited: "before\n",
            "outside.txt": "outside\n"
        ])
        try sandbox.sh("git mv 'source folder/before.txt' 'source folder/after.txt'", in: "repo")
        try sandbox.write(["outside.txt": "edited outside\n"], in: "repo")
        try sandbox.write(["after.txt": "three\nfour\nfive\n", edited: "after\n", untracked: "new\n"],
                          in: "repo/" + folder)

        let location = remote("repo/" + folder)
        let changes = try WorkspaceFiles.listing(at: location).changes
        XCTAssertEqual(try invocations().count, 1)
        XCTAssertEqual(Set(changes.map(\.path)), ["after.txt", edited, untracked])
        let rename = try XCTUnwrap(changes.first { $0.path == "after.txt" })
        XCTAssertEqual(rename.originalPath, "before.txt")
        XCTAssertEqual(try WorkspaceFiles.changeLineCounts(at: location, changes: changes), [
            "after.txt": WorkspaceLineCounts(additions: 3, deletions: 2),
            edited: WorkspaceLineCounts(additions: 1, deletions: 1),
            untracked: WorkspaceLineCounts(additions: 1, deletions: 0)
        ])
        let patch = try XCTUnwrap(WorkspaceFiles.diff(rename.path, at: location)[.all])
        XCTAssertTrue(patch.contains("+three\n+four\n+five"), patch)
    }

    func testChangeLineCountsStreamAnOversizedSSHBatch() throws {
        try sandbox.repository("repo", files: ["tracked.txt": "before\n"])
        let paths = (0..<180).map { "file-\($0)-" + String(repeating: "'", count: 200) }
        try sandbox.write(Dictionary(uniqueKeysWithValues: paths.map { ($0, "line\n") }), in: "repo")

        let location = remote("repo")
        let changes = try WorkspaceFiles.listing(at: location).changes
        let before = try invocations().count
        let counts = try WorkspaceFiles.changeLineCounts(at: location, changes: changes)
        XCTAssertEqual(counts, Dictionary(uniqueKeysWithValues: paths.map {
            ($0, WorkspaceLineCounts(additions: 1, deletions: 0))
        }))
        let calls = try invocations()
        XCTAssertEqual(calls.count - before, 2)
        XCTAssertEqual(calls.last?.last, "sh -s")
    }

    func testChangingSSHTargetWithTheSameProfileIDDoesNotReuseRepositoryCache() throws {
        _ = try sandbox.repository("repo", files: ["a.txt": "original\n"])
        let first = remote("repo")
        let old = try WorkspaceFiles.repository(at: first)
        try sandbox.sh("git branch changed", in: "repo")
        let nextMachine = HerdrMachineProfile(id: machine.id, label: machine.label, target: "other.example.test",
                                             session: machine.session, enabled: true)
        let next = remote("repo", machine: nextMachine)
        XCTAssertNotEqual(first.identity, next.identity)
        let fresh = try WorkspaceFiles.repository(at: next)
        XCTAssertEqual(old.branches.map(\.name), ["main"])
        XCTAssertEqual(fresh.branches.map(\.name), ["changed", "main"])
        let renamed = remote("repo", machine: HerdrMachineProfile(id: machine.id, label: "Renamed", target: machine.target,
                                                                  session: machine.session, enabled: false))
        XCTAssertEqual(first.identity, renamed.identity)
    }

    @MainActor
    func testDirtyFilesAndBackupsStayScopedToTheirOriginalSSHTarget() throws {
        let first = remote("repo")
        let next = remote("repo", machine: HerdrMachineProfile(id: machine.id, label: machine.label, target: "another-host",
                                                              session: machine.session, enabled: true))
        var document = WorkspaceDocument(space: machine.contextID(session: first.session) + "|repo",
                                         location: first, path: "a.txt", kind: .file)
        document.text = "unsaved original host"
        document.savedText = "original"
        document.isLoading = false
        let store = WorkspaceDocumentStore(persistence: nil)
        store.documents = [document]
        XCTAssertTrue(store.hasUnsavedEdits(at: first, path: "a.txt"))
        XCTAssertFalse(store.hasUnsavedEdits(at: next, path: "a.txt"))
        let snapshot = WorkspaceDocumentSnapshot(document)
        let restored = try JSONDecoder().decode(WorkspaceDocumentSnapshot.self, from: JSONEncoder().encode(snapshot)).document()
        XCTAssertEqual(restored.backupID, document.backupID)
        XCTAssertEqual(restored.id, document.id)
        XCTAssertEqual(restored.space, document.space)
        XCTAssertEqual(restored.location, first)
        XCTAssertTrue(restored.isDirty)
    }

    /// Arguments of each ssh invocation, oldest first.
    private func invocations() throws -> [[String]] {
        let log = (try? String(contentsOfFile: sandbox.path("ssh.log"), encoding: .utf8)) ?? ""
        return log.split(separator: "\u{1e}").map { $0.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init) }
    }

    private func stopPollAtTeardown(_ poll: Task<Void, Never>) {
        addTeardownBlock {
            poll.cancel()
            await poll.value
        }
    }

    /// A tab of an SSH Space follows its file without the explorer showing that Space: a clean
    /// tab reloads, and nothing is read while the app is inactive.
    @MainActor
    func testOpenRemoteFilesFollowTheDiskWhileTheAppIsActive() async throws {
        try sandbox.write(["notes.md": "first\n"], in: "other")
        let location = remote("other")
        let contents = try await WorkspaceFiles.blocking(at: location) { try WorkspaceFiles.read("notes.md", at: location) }
        var document = WorkspaceDocument(location: location, path: "notes.md", kind: .file)
        document.text = contents.text
        document.savedText = contents.text
        document.version = contents.version
        document.isLoading = false
        let store = WorkspaceDocumentStore(persistence: nil)
        store.documents = [document]
        var active = false
        let poll = Task { await store.pollRemoteDisk(every: .milliseconds(50), isActive: { active }) }
        stopPollAtTeardown(poll)
        try sandbox.write(["notes.md": "second\n"], in: "other")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(store.documents[0].text, "first\n", "Inactive: nothing is read")
        active = true
        let deadline = Date().addingTimeInterval(5)
        while store.documents[0].text != "second\n", Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(store.documents[0].text, "second\n")
        XCTAssertFalse(store.documents[0].isDirty)
    }

    @MainActor
    private func openTab(_ path: String, at location: WorkspaceFileLocation, space: String? = nil) async throws -> WorkspaceDocument {
        let contents = try await WorkspaceFiles.blocking(at: location) { try WorkspaceFiles.read(path, at: location) }
        var document = WorkspaceDocument(space: space, location: location, path: path, kind: .file)
        document.text = contents.text
        document.savedText = contents.text
        document.version = contents.version
        document.isLoading = false
        return document
    }

    private func gateRemoteCommand(_ executable: String) throws -> (started: String, release: String) {
        let command = URL(fileURLWithPath: executable).lastPathComponent
        let started = sandbox.path("\(command)-started")
        let release = sandbox.path("\(command)-release")
        try sandbox.write(["shims/\(command)": """
            #!/bin/sh
            /usr/bin/touch '\(started)' || exit 1
            attempts=0
            while [ ! -e '\(release)' ]; do
                [ "$attempts" -lt 500 ] || exit 1
                attempts=$((attempts + 1))
                /bin/sleep 0.02
            done
            exec '\(executable)' "$@"
            """], in: ".")
        try sandbox.sh("chmod 755 shims/\(command)")
        return (started, release)
    }

    @MainActor
    private func waitForRemotePoll(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// A slow reload completes while the poll continues checking other tabs at that location.
    @MainActor
    func testRemotePollKeepsCheckingOtherTabsDuringASlowReload() async throws {
        try sandbox.write(["notes.md": "first\n", "other.md": "other\n"], in: "slow-read")
        let location = remote("slow-read")
        let store = WorkspaceDocumentStore(persistence: nil)
        store.documents = [try await openTab("notes.md", at: location), try await openTab("other.md", at: location)]
        try sandbox.write(["notes.md": "second\n"], in: "slow-read")
        let gate = try gateRemoteCommand("/bin/cat")
        defer { _ = FileManager.default.createFile(atPath: gate.release, contents: nil) }
        let poll = Task { await store.pollRemoteDisk(every: .milliseconds(50), isActive: { true }) }
        stopPollAtTeardown(poll)
        try await waitForRemotePoll { FileManager.default.fileExists(atPath: gate.started) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: gate.started), "The reload has started")
        try sandbox.sh("rm other.md", in: "slow-read")
        try await waitForRemotePoll { store.documents[1].isDeletedOnDisk }
        XCTAssertTrue(store.documents[1].isDeletedOnDisk, "The poll detects the deletion during the reload")
        XCTAssertEqual(store.documents[0].text, "first\n", "The reload is still blocked")
        XCTAssertTrue(FileManager.default.createFile(atPath: gate.release, contents: nil))
        try await waitForRemotePoll { store.documents[0].text == "second\n" }
        XCTAssertEqual(store.documents[0].text, "second\n")
    }

    @MainActor
    func testCancellingRemotePollWaitsForTheInFlightCheckAndReload() async throws {
        try sandbox.write(["notes.md": "first\n"], in: "cancel-poll")
        let location = remote("cancel-poll")
        let store = WorkspaceDocumentStore(persistence: nil)
        store.documents = [try await openTab("notes.md", at: location)]
        try sandbox.write(["notes.md": "second\n"], in: "cancel-poll")
        let gate = try gateRemoteCommand("/usr/bin/git")
        defer { _ = FileManager.default.createFile(atPath: gate.release, contents: nil) }
        try sandbox.sh("rm -f ssh.log")
        let poll = Task { await store.pollRemoteDisk(every: .milliseconds(50), isActive: { true }) }
        stopPollAtTeardown(poll)
        try await waitForRemotePoll { FileManager.default.fileExists(atPath: gate.started) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: gate.started), "The disk check has started")
        poll.cancel()
        XCTAssertTrue(FileManager.default.createFile(atPath: gate.release, contents: nil))
        await poll.value

        XCTAssertEqual(store.documents[0].text, "second\n", "The in-flight reload has finished")
        XCTAssertEqual(try invocations().count, 2, "Only the in-flight check and its reload ran")
    }

    /// A machine that cannot be reached is tried again ever less often, not on every poll.
    @MainActor
    func testThePollBacksOffFromAnUnreachableLocation() async throws {
        try sandbox.write(["notes.md": "x\n"], in: "gone")
        let location = remote("gone")
        let store = WorkspaceDocumentStore(persistence: nil)
        store.documents = [try await openTab("notes.md", at: location)]
        try sandbox.sh("rm -rf gone; rm -f ssh.log")
        let poll = Task {
            await store.pollRemoteDisk(every: .milliseconds(50), maximumRetryDelay: .milliseconds(400), isActive: { true })
        }
        stopPollAtTeardown(poll)
        try await Task.sleep(for: .milliseconds(1_000))
        poll.cancel()
        await poll.value
        let attempts = try invocations().count
        XCTAssertGreaterThan(attempts, 1)
        XCTAssertLessThanOrEqual(attempts, 7, "About 18 without backing off")
    }

    /// Tabs of a Space not shown are checked every `hiddenInterval`, not on every poll.
    @MainActor
    func testTabsOfHiddenSpacesAreCheckedLessOften() async throws {
        try sandbox.write(["notes.md": "first\n"], in: "hidden")
        let location = remote("hidden")
        let store = WorkspaceDocumentStore(persistence: nil)
        // An older version, so the poll's first check, once it ends, shows as a reload.
        var document = try await openTab("notes.md", at: location, space: "elsewhere")
        document.text = "zero\n"
        document.savedText = "zero\n"
        document.version = "0"
        store.documents = [document]
        let poll = Task {
            await store.pollRemoteDisk(every: .milliseconds(50), hiddenInterval: .seconds(60), isActive: { true })
        }
        stopPollAtTeardown(poll)
        let deadline = Date().addingTimeInterval(5)
        while store.documents[0].text != "first\n", Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(store.documents[0].text, "first\n", "Checked when the poll started")
        try sandbox.sh("rm -f ssh.log")
        try sandbox.write(["notes.md": "second\n"], in: "hidden")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(try invocations().count, 0, "Not checked again within `hiddenInterval`")
        XCTAssertEqual(store.documents[0].text, "first\n")
    }

    func testGitHubReadsUseTheRemoteCLIAndExplicitRepository() async throws {
        try sandbox.repository("repo")
        try sandbox.sh("git remote add origin https://github.com/team/app.git", in: "repo")
        try sandbox.write(["shims/gh": """
            #!/bin/sh
            [ "$GH_PROMPT_DISABLED" = 1 ] || exit 10
            printf '%s\\n' "$*" >> '\(sandbox.path("gh.log"))'
            case "$1 $2" in
              'repo view') printf '%s' '{"nameWithOwner":"team/app","url":"https://github.com/team/app","hasIssuesEnabled":true}' ;;
              'pr list') printf '%s' '[{"number":42,"title":"Remote PR","url":"https://github.com/team/app/pull/42","author":null,"isDraft":true,"createdAt":"2026-10-01T12:00:00Z"}]' ;;
              'pr view') printf '%s' '{"number":42,"title":"Renamed PR","url":"https://github.com/team/app/pull/42","author":null,"isDraft":false,"createdAt":"2026-10-01T12:00:00Z","body":"Remote PR description","state":"OPEN"}' ;;
              'issue view') printf '%s' '{"number":12,"title":"Remote issue","url":"https://github.com/team/app/issues/12","author":null,"body":"","state":"CLOSED"}' ;;
              *) exit 11 ;;
            esac
            """], in: ".")
        try sandbox.sh("chmod 755 shims/gh")
        let location = remote("repo")
        let (items, pr, issue) = try await WorkspaceFiles.blocking(at: location) {
            let repository = try WorkspaceGitHub.repository(at: location)
            let items = try WorkspaceGitHub.items(.prs, repository: repository, at: location)
            let pr = try WorkspaceGitHub.detail(.prs, number: 42, repository: repository, at: location)
            let issue = try WorkspaceGitHub.detail(.issues, number: 12, repository: repository, at: location)
            return (items, pr, issue)
        }
        XCTAssertEqual(items.first?.title, "Remote PR")
        XCTAssertEqual(items.first?.isDraft, true)
        XCTAssertEqual(items.first?.createdAt, ISO8601DateFormatter().date(from: "2026-10-01T12:00:00Z"))
        XCTAssertEqual(pr.item.title, "Renamed PR")
        XCTAssertEqual(pr.item.isDraft, false)
        XCTAssertEqual(pr.item.createdAt, items.first?.createdAt)
        XCTAssertEqual(pr.body, "Remote PR description")
        XCTAssertEqual(pr.state, "OPEN")
        XCTAssertEqual(issue.item.title, "Remote issue")
        XCTAssertNil(issue.item.isDraft)
        XCTAssertTrue(issue.body.isEmpty)
        XCTAssertEqual(issue.state, "CLOSED")
        let log = try String(contentsOfFile: sandbox.path("gh.log"), encoding: .utf8)
        let calls = log.split(separator: "\n")
        let repoArgument = " --repo https://github.com/team/app"
        XCTAssertTrue(calls.contains { $0.hasPrefix("pr list ") && $0.hasSuffix(repoArgument) })
        XCTAssertTrue(calls.contains { $0.hasPrefix("pr view 42 ") && $0.hasSuffix(repoArgument) })
        XCTAssertTrue(calls.contains { $0.hasPrefix("issue view 12 ") && $0.hasSuffix(repoArgument) })
        let repositoryCalls = try invocations().filter { $0.last?.contains(location.root) == true }
        XCTAssertEqual(repositoryCalls.count, 4, "Repository detection, lists and details must all use SSH")
    }

    func testRemoteSyncResolvesURLRewritesOnTheRemoteHost() throws {
        try sandbox.repository("repo")
        try sandbox.sh("git remote add origin alias: && git config branch.main.remote origin && git config branch.main.merge refs/heads/main && git config url.../origin.git.insteadOf alias:", in: "repo")
        let repo = remote("repo")
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        XCTAssertEqual(target.remoteURL, "../origin.git")
        try sandbox.sh("git config url.../fork.git.pushInsteadOf alias:", in: "repo")
        XCTAssertNil(try WorkspaceFiles.branchStatus(at: repo).syncTarget)
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo))
    }

    func testRemoteSyncIntegratesAndPushesThenStopsAtAConflict() throws {
        try sandbox.sh("git init -q --bare -b main origin.git")
        try sandbox.repository("repo")
        try sandbox.sh("git remote add origin ../origin.git && git push -qu origin main && git config pull.rebase true", in: "repo")
        try sandbox.sh("git clone -q origin.git other")
        try sandbox.configure("other")
        try sandbox.sh("echo remote > remote.txt && git add remote.txt && git commit -qm Remote && git push -q", in: "other")
        try sandbox.sh("echo local > local.txt && git add local.txt && git commit -qm Local && git fetch -q", in: "repo")
        let repo = remote("repo")
        let target = try XCTUnwrap(WorkspaceFiles.branchStatus(at: repo).syncTarget)
        try WorkspaceFiles.sync(.sync(target: target), at: repo)
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).ahead, 0)
        XCTAssertEqual(try WorkspaceFiles.branchStatus(at: repo).behind, 0)
        XCTAssertEqual(try sandbox.read("remote.txt", in: "repo"), "remote\n")
        try sandbox.sh("git pull -q && echo remote > a.txt && git commit -qam RemoteConflict && git push -q", in: "other")
        try sandbox.sh("echo local > a.txt && git commit -qam LocalConflict && git fetch -q", in: "repo")
        let remoteHead = try sandbox.sh("git rev-parse HEAD", in: "other")
        XCTAssertThrowsError(try WorkspaceFiles.sync(.sync(target: target), at: repo))
        XCTAssertEqual(try sandbox.sh("git --git-dir=../origin.git rev-parse main", in: "repo"), remoteHead)
    }

    func testSSHArgumentsAndTargets() throws {
        try sandbox.repository("repo")
        _ = try WorkspaceFiles.listing(at: remote("repo"))
        let arguments = try XCTUnwrap(try invocations().last)
        XCTAssertEqual(Array(arguments.prefix(5)), ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5"])
        XCTAssertTrue(arguments.contains("ServerAliveInterval=10") && arguments.contains("ServerAliveCountMax=2"),
                      "A line that died ends by itself")
        XCTAssertTrue(arguments.contains("ControlMaster=auto"))
        XCTAssertTrue(arguments.contains("ControlPath=/tmp/wooloo-ssh-\(getuid())/%C"))
        XCTAssertEqual(Array(arguments.dropLast().suffix(3)), ["-p", "2222", "dev@example.test"])

        let plain = HerdrMachineProfile(id: "p", label: "Plain", target: "plain-host", session: "default", enabled: true)
        _ = try WorkspaceFiles.listing(at: remote("repo", machine: plain))
        let plainArguments = try XCTUnwrap(try invocations().last)
        XCTAssertEqual(plainArguments.dropLast().last, "plain-host")
        XCTAssertFalse(plainArguments.contains("-p"))

        let count = try invocations().count
        let hostile = HerdrMachineProfile(id: "h", label: "Hostile", target: "-oProxyCommand=touch /tmp/x",
                                          session: "default", enabled: true)
        XCTAssertThrowsError(try WorkspaceFiles.read("a.txt", at: remote("repo", machine: hostile)))
        XCTAssertEqual(try invocations().count, count, "ssh must not run with an option as its target")
    }

    /// A path a terminal printed resolves the same on this Mac and over SSH: from the pane's
    /// directory, through symbolic links, and inside the Space's root or not.
    func testTerminalPathsResolveLocallyAndOverSSH() throws {
        try sandbox.write(["space/src/a.swift": "a\n", "space/src/it's here.txt": "q\n", "other/b.txt": "b\n"], in: ".")
        try sandbox.sh("ln -s ../other space/link")
        for machine in [nil, machine] {
            func resolve(_ path: String, cwd: String? = sandbox.path("space/src")) throws -> WorkspaceTerminalPath? {
                try WorkspaceFiles.terminalPath(path, cwd: cwd, root: sandbox.path("space"), machine: machine)
            }
            let side = machine == nil ? "local" : "SSH"
            XCTAssertEqual(try resolve("a.swift"),
                           WorkspaceTerminalPath(path: sandbox.path("space/src/a.swift"), isDirectory: false, pathInRoot: "src/a.swift"), side)
            XCTAssertEqual(try resolve("it's here.txt")?.pathInRoot, "src/it's here.txt", side)
            XCTAssertEqual(try resolve("../link/b.txt"),
                           WorkspaceTerminalPath(path: sandbox.path("other/b.txt"), isDirectory: false, pathInRoot: nil), side)
            XCTAssertEqual(try resolve(sandbox.path("space/src")),
                           WorkspaceTerminalPath(path: sandbox.path("space/src"), isDirectory: true, pathInRoot: "src"), side)
            XCTAssertNil(try resolve("missing.txt"), side)
            XCTAssertNil(try resolve("a.swift", cwd: nil), "A relative path needs the pane's directory (\(side))")
            XCTAssertNotNil(try resolve("~"), side)
        }
    }

    /// Whatever ssh prints on stderr must never become part of a file or a listing.
    func testReadingOverSSHKeepsStderrOutOfTheContents() throws {
        try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n"])
        let file = try WorkspaceFiles.read("a.txt", at: remote("repo"))
        XCTAssertEqual(file.text, "one\n")
        XCTAssertEqual(file.version, WorkspaceFiles.gitBlobHash(Data("one\n".utf8)))
        XCTAssertEqual(try WorkspaceFiles.listing(at: remote("repo")).files, ["a.txt", "b.txt"])
        XCTAssertEqual(try sandbox.shownCommits(at: remote("repo")).map(\.subject), ["Initial"])
    }

    func testRemoteSaveReplacesTheFileOnlyWhenUnchanged() throws {
        try sandbox.repository("repo", files: ["it's here.txt": "one\n"])
        try sandbox.sh("chmod 640 \"it's here.txt\"", in: "repo")
        let location = remote("repo")
        let file = try WorkspaceFiles.read("it's here.txt", at: location)

        let version = try WorkspaceFiles.save("two\n", path: "it's here.txt", expectedVersion: file.version, at: location)
        XCTAssertEqual(version, WorkspaceFiles.gitBlobHash(Data("two\n".utf8)))
        XCTAssertEqual(try sandbox.read("it's here.txt", in: "repo"), "two\n")
        let attributes = try FileManager.default.attributesOfItem(atPath: sandbox.path("repo/it's here.txt"))
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: sandbox.path("repo")).filter { $0.contains(".wooloo.") }
        XCTAssertEqual(leftovers, [])

        XCTAssertThrowsError(try WorkspaceFiles.save("three\n", path: "it's here.txt", expectedVersion: file.version, at: location)) {
            XCTAssertTrue($0.localizedDescription.contains("File changed on disk"), $0.localizedDescription)
        }
        XCTAssertEqual(try sandbox.read("it's here.txt", in: "repo"), "two\n")
        XCTAssertThrowsError(try WorkspaceFiles.save("x", path: "it's here.txt", expectedVersion: "'; rm -rf /; '", at: location)) {
            XCTAssertEqual($0.localizedDescription, "Invalid file version")
        }
    }

    func testRemoteSaveRejectsChangesDuringUpload() throws {
        try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "one\n"])
        let location = remote("repo")
        let version = try WorkspaceFiles.read("a.txt", at: location).version
        // Only stdin-only cat is the upload. Mutate after it finishes, before the final check.
        try sandbox.write(["shims/cat": """
            #!/bin/sh
            /bin/cat "$@" || exit $?
            if [ "$#" -eq 0 ]; then /bin/sh '\(sandbox.path("edit.sh"))'; fi
            """], in: ".")
        try sandbox.sh("chmod 755 shims/cat")
        for edit in ["printf 'external\\n' > a.txt", "printf 'external\\n' > replacement && mv replacement a.txt", "rm a.txt",
                     "rm a.txt && ln -s b.txt a.txt"] {
            try sandbox.sh("rm -f a.txt", in: "repo")
            try sandbox.write(["a.txt": "one\n"], in: "repo")
            try sandbox.write(["edit.sh": "cd '\(sandbox.path("repo"))' && \(edit)"], in: ".")
            XCTAssertThrowsError(try WorkspaceFiles.save("mine\n", path: "a.txt", expectedVersion: version, at: location))
            if FileManager.default.fileExists(atPath: sandbox.path("repo/a.txt")) {
                XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), edit.contains("ln -s") ? "one\n" : "external\n")
            }
            XCTAssertEqual(try sandbox.read("b.txt", in: "repo"), "one\n")
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("repo"))
                .contains { $0.contains(".wooloo.") })
        }
    }

    /// Open documents learn what is on disk with one SSH command, in the version they keep;
    /// a file outside the Space counts as gone, and one without a readable version is left out.
    func testRemoteDiskVersionsMatchTheLocalOnes() throws {
        try sandbox.repository("repo", files: ["a.txt": "one\n", "it's b.txt": "two\n"])
        try sandbox.write(["secret.txt": "secret\n"], in: ".")
        try sandbox.sh("ln -s ../secret.txt escape.txt && mkdir dir", in: "repo")
        let paths = ["a.txt", "it's b.txt", "escape.txt", "dir", "missing.txt", "../secret.txt"]
        let before = try invocations().count
        let versions = WorkspaceFiles.diskVersions(paths, at: remote("repo"))
        XCTAssertEqual(try invocations().count, before + 1, "One command for every file")
        XCTAssertEqual(versions, [
            "a.txt": .present(WorkspaceFiles.gitBlobHash(Data("one\n".utf8))),
            "it's b.txt": .present(WorkspaceFiles.gitBlobHash(Data("two\n".utf8))),
            "escape.txt": .missing, "dir": .missing, "missing.txt": .missing,
        ])
        XCTAssertEqual(WorkspaceFiles.diskVersions(paths, at: sandbox.location("repo")), versions)

        // Without git on the machine nothing is known, rather than every file seeming deleted.
        try sandbox.write(["shims/git": "#!/bin/sh\nexit 127\n"], in: ".")
        try sandbox.sh("chmod 755 shims/git")
        XCTAssertEqual(WorkspaceFiles.diskVersions(["a.txt", "missing.txt"], at: remote("repo")), ["missing.txt": .missing])
        XCTAssertEqual(WorkspaceFiles.diskVersions(["a.txt"], at: remote("missing-space")), [:])
    }

    @MainActor
    func testRemoteComparisonCapturesDiskAndRejectsEscapingLinks() async throws {
        try sandbox.repository("compare-repo", files: ["a.txt": "original\n"])
        let store = WorkspaceDocumentStore()
        store.open(.file, path: "a.txt", at: remote("compare-repo"))
        await waitUntil("a.txt is read") { store.documents.first?.isLoading != true }
        let document = try XCTUnwrap(store.documents.first)
        store.documents[0].text = "my buffer\n"
        try sandbox.write(["a.txt": "remote disk\n"], in: "compare-repo")
        store.compareWithDisk(document.id)
        await waitUntil("the comparison is read") { store.diskComparison?.isLoading != true }
        XCTAssertFalse(store.diskComparison?.isLoading == true)
        XCTAssertNil(store.diskComparison?.error)
        XCTAssertEqual(store.diskComparison?.disk, "remote disk\n")
        XCTAssertEqual(store.diskComparison?.buffer, "my buffer\n")
        XCTAssertEqual(store.document(document.id)?.version, document.version)
        XCTAssertEqual(try sandbox.read("a.txt", in: "compare-repo"), "remote disk\n")
        try sandbox.write(["outside.txt": "private\n"], in: ".")
        try sandbox.sh("rm a.txt && ln -s ../outside.txt a.txt", in: "compare-repo")
        store.compareWithDisk(document.id)
        await waitUntil("the second comparison is read") { store.diskComparison?.isLoading != true }
        XCTAssertNotNil(store.diskComparison?.error)
        XCTAssertNil(store.diskComparison?.disk)
        XCTAssertEqual(store.document(document.id)?.text, "my buffer\n")
    }

    /// A document of an SSH Space reloads when its file changes there, and is marked when it was
    /// edited or deleted.
    @MainActor
    func testRemoteDocumentsFollowTheirFiles() async throws {
        try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n", "c.txt": "three\n"])
        let location = remote("repo")
        let store = WorkspaceDocumentStore()
        for path in ["a.txt", "b.txt", "c.txt"] { store.open(.file, path: path, at: location) }
        await waitUntil("no document is loading") { !store.documents.contains(where: \.isLoading) }
        store.documents[1].text = "mine\n"
        try sandbox.write(["a.txt": "theirs\n", "b.txt": "theirs\n"], in: "repo")
        try sandbox.sh("rm c.txt", in: "repo")
        await store.checkDisk(at: location.identity).value
        await waitUntil("a.txt reloads") { store.documents[0].text == "theirs\n" }
        XCTAssertEqual(store.documents.map(\.text), ["theirs\n", "mine\n", "three\n"])
        XCTAssertEqual(store.documents.map(\.diskState), [
            .current, .changed(version: WorkspaceFiles.gitBlobHash(Data("theirs\n".utf8))), .deleted,
        ])
    }

    /// A remote file whose size, times and inode are unchanged is not hashed again, unless they
    /// changed in the last two seconds, which a write in the same second would not change; the
    /// status change time counts, since tools that keep the modification time cannot set it back.
    func testRemoteDiskVersionsHashOnlyChangedFiles() throws {
        try sandbox.repository("repo", files: ["old.txt": "one\n", "kept.txt": "two\n"])
        try sandbox.sh("touch -t 202001010000 old.txt kept.txt", in: "repo")
        Thread.sleep(forTimeInterval: 2.2)
        try sandbox.write(["shims/git": "#!/bin/sh\necho \"$@\" >> '\(sandbox.path("git.log"))'\nexec /usr/bin/git \"$@\"\n"], in: ".")
        try sandbox.sh("chmod 755 shims/git")
        func hashed() -> [String] {
            ((try? String(contentsOfFile: sandbox.path("git.log"), encoding: .utf8)) ?? "")
                .split(separator: "\n").compactMap { $0.split(separator: "/").last.map(String.init) }.sorted()
        }
        let location = remote("repo")
        let first = WorkspaceFiles.diskVersions(["old.txt", "kept.txt"], at: location)
        XCTAssertEqual(hashed(), ["kept.txt", "old.txt"])
        XCTAssertEqual(WorkspaceFiles.diskVersions(["old.txt", "kept.txt"], at: location), first)
        XCTAssertEqual(hashed(), ["kept.txt", "old.txt"], "Unchanged files are not hashed again")

        // The same size, with the modification time put back: only the change time moved.
        try sandbox.sh("printf 'TWO\\n' > kept.txt && touch -t 202001010000 kept.txt", in: "repo")
        let kept = WorkspaceFiles.gitBlobHash(Data("TWO\n".utf8))
        XCTAssertEqual(WorkspaceFiles.diskVersions(["kept.txt"], at: location), ["kept.txt": .present(kept)])
        XCTAssertEqual(WorkspaceFiles.diskVersions(["kept.txt"], at: location), ["kept.txt": .present(kept)])
        XCTAssertEqual(hashed(), ["kept.txt", "kept.txt", "kept.txt", "old.txt"],
                       "A recent change time is hashed again each time")
    }

    /// An unreachable machine does not hold up the check of this Mac's files.
    @MainActor
    func testSlowMachineDoesNotDelayLocalChecks() async throws {
        try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.repository("local", files: ["b.txt": "two\n"])
        let store = WorkspaceDocumentStore()
        store.open(.file, path: "a.txt", at: remote("repo"))
        store.open(.file, path: "b.txt", at: sandbox.location("local"))
        await waitUntil("no document is loading") { !store.documents.contains(where: \.isLoading) }
        try sandbox.write(["slow": ""], in: ".")
        try sandbox.write(["b.txt": "theirs\n"], in: "local")
        let check = store.checkDisk()
        await waitUntil("the local file reloads while the machine answers", seconds: 0.3, every: 0.01) {
            store.documents[1].text == "theirs\n"
        }
        XCTAssertEqual(store.documents[1].text, "theirs\n", "The local file reloads while the machine answers")
        await check.value
    }

    /// GNU's and BusyBox's `realpath` succeed when only the last component is missing, unlike macOS's.
    private func useRealpathThatAcceptsAMissingName() throws {
        try sandbox.write(["shims/realpath": """
            #!/bin/sh
            PATH=/bin:/usr/bin
            [ -e "$1" ] && exec realpath "$1"
            folder=$(realpath "$(dirname "$1")") && [ -d "$folder" ] || exit 1
            printf '%s\\n' "${folder%/}/$(basename "$1")"
            """], in: ".")
        try sandbox.sh("chmod 755 shims/realpath")
    }

    /// A Space whose folder is gone, or is no folder any more, says nothing about its files.
    func testDiskVersionsOfASpaceThatIsGoneAreUnknownWhateverRealpathAnswers() throws {
        try sandbox.write(["file": "x\n"], in: ".")
        for shim in [false, true] {
            if shim { try useRealpathThatAcceptsAMissingName() }
            for space in ["missing-space", "file"] {
                XCTAssertEqual(WorkspaceFiles.diskVersions(["a.txt", "sub/b.txt"], at: remote(space)), [:], "\(space), shim: \(shim)")
            }
        }
    }

    /// Reading or saving a file that was deleted says so, instead of only that a command failed.
    func testAFileThatIsGoneIsNamedWhateverRealpathAnswers() throws {
        try sandbox.repository("repo")
        let version = WorkspaceFiles.gitBlobHash(Data("one\n".utf8))
        for shim in [false, true] {
            if shim { try useRealpathThatAcceptsAMissingName() }
            for attempt in [{ _ = try WorkspaceFiles.readData("missing.txt", at: self.remote("repo"), limit: 100) },
                            { _ = try WorkspaceFiles.save("two\n", path: "missing.txt", expectedVersion: version, at: self.remote("repo")) }] {
                XCTAssertThrowsError(try attempt(), "shim: \(shim)") { error in
                    XCTAssertTrue(error.localizedDescription.contains("missing.txt: No such file or directory"), error.localizedDescription)
                }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/missing.txt")))
        }
    }

    func testRemoteReadRefusesFilesOutsideTheSpace() throws {
        try sandbox.repository("repo")
        try sandbox.write(["secret.txt": "secret\n"], in: ".")
        try sandbox.sh("ln -s ../secret.txt escape.txt && mkdir dir", in: "repo")
        let location = remote("repo")
        for path in ["escape.txt", "dir", "missing.txt", "../secret.txt", "/etc/hosts"] {
            XCTAssertThrowsError(try WorkspaceFiles.read(path, at: location), path)
        }
        XCTAssertThrowsError(try WorkspaceFiles.readData("a.txt", at: location, limit: 2)) {
            XCTAssertTrue($0.localizedDescription.contains("File is too large"), $0.localizedDescription)
        }
    }

    func testRemoteReadClassifiesLargeBinaryFilesAsBinary() throws {
        try sandbox.repository("repo")
        var largePptx = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x06, 0x00])
        largePptx.append(Data(repeating: 0x41, count: WorkspaceFiles.maximumFileBytes + 64))
        try largePptx.write(to: URL(fileURLWithPath: sandbox.path("repo/slides.pptx")))
        let largeText = Data(repeating: 0x78, count: WorkspaceFiles.maximumFileBytes + 64)
        try largeText.write(to: URL(fileURLWithPath: sandbox.path("repo/large.txt")))

        let location = remote("repo")
        XCTAssertThrowsError(try WorkspaceFiles.read("slides.pptx", at: location)) { error in
            XCTAssertEqual(error as? WorkspaceFileError, .binary)
        }
        XCTAssertThrowsError(try WorkspaceFiles.read("large.txt", at: location)) { error in
            XCTAssertEqual(error as? WorkspaceFileError, .fileTooLarge)
        }
    }

    private func remoteWalkMatchingLocal(_ name: String, excludedRemoteFolderLinks: Set<String> = [],
                                         file: StaticString = #filePath, line: UInt = #line) throws
        -> (visible: QuickOpenListing, includingIgnored: QuickOpenListing, listing: WorkspaceFileListing) {
        let remoteLocation = remote(name)
        let localLocation = sandbox.location(name)
        func expectedQuickOpen(includeIgnored: Bool) throws -> QuickOpenListing {
            var listing = try WorkspaceFiles.quickOpenFiles(at: localLocation, includeIgnored: includeIgnored)
            listing.files.removeAll { excludedRemoteFolderLinks.contains($0) }
            listing.ignored.subtract(excludedRemoteFolderLinks)
            return listing
        }
        let visible = try WorkspaceFiles.quickOpenFiles(at: remoteLocation)
        XCTAssertEqual(visible, try expectedQuickOpen(includeIgnored: false), name, file: file, line: line)
        let includingIgnored = try WorkspaceFiles.quickOpenFiles(at: remoteLocation, includeIgnored: true)
        XCTAssertEqual(includingIgnored, try expectedQuickOpen(includeIgnored: true),
                       "\(name), including ignored files", file: file, line: line)

        WorkspaceFiles.forgetRecentResults()
        let listing = try WorkspaceFiles.listing(at: remoteLocation)
        let localListing = try WorkspaceFiles.listing(at: localLocation)
        XCTAssertEqual(listing.files, localListing.files, name, file: file, line: line)
        XCTAssertEqual(listing.ignored, localListing.ignored, name, file: file, line: line)
        XCTAssertEqual(listing.symbolicLinks, localListing.symbolicLinks, name, file: file, line: line)
        XCTAssertEqual(listing.partial, localListing.partial, name, file: file, line: line)
        return (visible, includingIgnored, listing)
    }

    func testRemoteWalkWithoutGitMatchesTheLocalOne() throws {
        let depth = WorkspaceFiles.folderWalkMaximumDepth
        let chain = (1..<depth).map { "d\($0)" }.joined(separator: "/")
        try sandbox.write(["a b.txt": "x\n", "d1/b.txt": "x\n", "\(chain)/last.txt": "x\n",
                           "\(chain)/d\(depth)/too-deep.txt": "x\n", "node_modules/pkg/index.js": "x\n",
                           "app/.build/out.o": "x\n", ".git/HEAD": "x\n", "it's\nodd.txt": "x\n"], in: "loose")
        try sandbox.sh("ln -s d1 loose/alias")
        try sandbox.write(["c.txt": "x\n", "sub/d.txt": "x\n"], in: "small")
        try sandbox.sh("mkdir -p small/\(chain)/d\(depth) small/\(chain)/node_modules/x")
        var wideFiles = ["top.txt": "x\n"]
        for index in 0..<300 { wideFiles["w\(index)/f.txt"] = "x\n" }
        try sandbox.write(wideFiles, in: "wide")

        let loose = try remoteWalkMatchingLocal("loose", excludedRemoteFolderLinks: ["alias"])
        let small = try remoteWalkMatchingLocal("small")
        let wide = try remoteWalkMatchingLocal("wide")
        XCTAssertEqual(loose.includingIgnored.files, ["a b.txt", "app/.build/out.o", "d1/b.txt", "\(chain)/last.txt",
                                                     "it's\nodd.txt", "node_modules/pkg/index.js"])
        XCTAssertEqual(loose.includingIgnored.ignored, ["app/.build/out.o", "node_modules/pkg/index.js"])
        XCTAssertTrue(loose.includingIgnored.partial)
        XCTAssertFalse(small.visible.partial, "Empty or skipped folders at the depth limit leave nothing unread")
        XCTAssertEqual(wide.visible.files.count, 301, "A level read in several batches is read in full")
        XCTAssertEqual(loose.listing.ignored.directories, ["app/.build", "node_modules"])
        XCTAssertEqual(loose.listing.symbolicLinks["alias"], WorkspaceSymbolicLink(target: "d1", isDirectory: true))
        XCTAssertTrue(loose.listing.partial)
    }

    /// A level stopped by the time limit ends the walk with what earlier levels found.
    func testRemoteWalkStopsAtItsTimeBudgetWithoutFailing() throws {
        defer { WorkspaceFiles.folderWalkBudget = 2 }
        var files = ["top.txt": "x\n"]
        for index in 0..<300 { files["w\(index)/nested/f.txt"] = "x\n" }
        try sandbox.write(files, in: "wide")
        WorkspaceFiles.folderWalkBudget = 0
        let timed = try WorkspaceFiles.quickOpenFiles(at: remote("wide"))
        XCTAssertEqual(timed.files, ["top.txt"], "Only the root is read once the time is up")
        XCTAssertTrue(timed.partial)
        WorkspaceFiles.forgetRecentResults()
        let listing = try WorkspaceFiles.listing(at: remote("wide"))
        XCTAssertEqual(listing.files, ["top.txt"])
        XCTAssertTrue(listing.partial)
    }

    /// Both walks outside Git follow one specification (above `WorkspaceFiles.folderWalkScript`);
    /// on folders with every kind of entry they must find the same files.
    func testRemoteAndLocalWalksAgreeOnEveryKindOfEntry() throws {
        let depth = WorkspaceFiles.folderWalkMaximumDepth
        let chain = (1...depth).map { "d\($0)" }.joined(separator: "/")
        try sandbox.write(["top.txt": "x\n", "-dash.txt": "x\n", "back\\slash.txt": "x\n", "star*.txt": "x\n",
                           "quote\"s 'and' $vars.txt": "x\n", "tab\tname.txt": "x\n", "naïve/über.txt": "x\n",
                           "wooloo-partial": "x\n", "sub/wooloo-partial": "x\n", "sub/wooloo-symbolic-links": "x\n",
                           ".hidden/inner.txt": "x\n", "sub/.git/config": "x\n", "lib/node_modules": "file\n",
                           "a/b/__pycache__/x.pyc": "x\n", "a/b/c.py": "x\n", ".venv/bin/python": "x\n",
                           "DerivedData/Build/x.o": "x\n", "locked/inner.txt": "x\n", "locked-deep/x/inner.txt": "x\n",
                           "new\nline/node_modules/x.js": "x\n", "new\nline/f.txt": "x\n",
                           "\(chain)/node_modules/pkg/i.js": "x\n"], in: "rich")
        try sandbox.sh("""
            mkdir empty empty-parent empty-parent/empty && mkfifo pipe sub/pipe \
            && ln -s missing broken && ln -s wooloo-partial to-marker && ln -s sub alias && ln -s ../a lib/up && ln -s ../sub lib/__pycache__ \
            && chmod 000 locked locked-deep/x
            """, in: "rich")
        defer { _ = try? sandbox.sh("chmod 755 locked locked-deep/x", in: "rich") }
        try sandbox.write(["only.txt": "x\n", "\(chain)/.git/HEAD": "x\n", "\(chain)/node_modules/a.js": "x\n"],
                          in: "limit")

        let rich = try remoteWalkMatchingLocal("rich", excludedRemoteFolderLinks: ["alias", "lib/__pycache__", "lib/up"])
        let limit = try remoteWalkMatchingLocal("limit")
        XCTAssertEqual(rich.visible.files, ["-dash.txt", ".hidden/inner.txt", "a/b/c.py", "back\\slash.txt", "broken",
                                            "lib/node_modules", "naïve/über.txt", "new\nline/f.txt",
                                            "quote\"s 'and' $vars.txt", "star*.txt", "sub/wooloo-partial",
                                            "sub/wooloo-symbolic-links", "tab\tname.txt", "to-marker", "top.txt", "wooloo-partial"])
        XCTAssertFalse(rich.visible.partial, "Only skipped folders are at the depth limit")
        XCTAssertEqual(rich.listing.ignored.directories,
                       [".venv", "DerivedData", "a/b/__pycache__", "new\nline/node_modules"],
                       "A folder at the depth limit is not read")
        XCTAssertEqual(rich.listing.symbolicLinks["to-marker"]?.target, "wooloo-partial")
        XCTAssertTrue(rich.includingIgnored.partial, "Read, the skipped folder at the depth limit has something unread")
        XCTAssertFalse(limit.visible.partial)
    }

    /// Makes the `find` that matches `pattern` (a `case` pattern of its arguments) print `output`
    /// and hang, and the watchdog's `sleep` end once it has printed, so the time is up there
    /// however long the walk took to reach it.
    private func stopAtTheWatchdog(findOf pattern: String, printing output: String) throws {
        let printed = sandbox.path("printed")
        try sandbox.write(["shims/find": """
            #!/bin/sh
            case " $* " in
            \(pattern)) printf '\(output)'; : > '\(printed)'; exec /bin/sleep 30;;
            esac
            exec /usr/bin/find "$@"
            """, "shims/sleep": """
            #!/bin/sh
            i=0; while [ ! -e '\(printed)' ] && [ $i -lt 3000 ]; do /bin/sleep 0.01; i=$((i + 1)); done; rm -f '\(printed)'
            """], in: ".")
        try sandbox.sh("chmod 755 shims/find shims/sleep")
    }

    /// Over SSH, one folder too large to read in time is stopped inside its `find`, here a
    /// stand-in that prints two names and part of a third and then hangs. The names it printed
    /// whole are kept and the cut one is dropped.
    func testRemoteWalkStopsInsideAHugeFolderAtItsTimeBudget() throws {
        defer { WorkspaceFiles.folderWalkBudget = 2 }
        try sandbox.write(["top.txt": "x\n", "big/real.txt": "x\n", "other/o.txt": "x\n"], in: "huge")
        try stopAtTheWatchdog(findOf: #"*" ./big "*" -type f "*"#, printing: #"./big/a\0./big/b\0./big/cu"#)
        WorkspaceFiles.folderWalkBudget = 1
        let started = Date()
        let walk = try WorkspaceFiles.quickOpenFiles(at: remote("huge"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "The walk stops at its time limit, not at the SSH timeout")
        XCTAssertTrue(walk.files.contains("top.txt"), "The root is read in full")
        XCTAssertTrue(walk.files.contains("big/a") && walk.files.contains("big/b"), "\(walk.files)")
        XCTAssertFalse(walk.files.contains { $0.hasPrefix("big/c") }, "The name cut short is dropped: \(walk.files)")
        XCTAssertTrue(walk.partial)

        WorkspaceFiles.forgetRecentResults()
        let listing = try WorkspaceFiles.listing(at: remote("huge"))
        XCTAssertTrue(listing.files.contains("big/b"))
        XCTAssertFalse(listing.files.contains { $0.hasPrefix("big/c") })
        XCTAssertTrue(listing.partial)
    }

    /// The watchdog can also stop the `find` of skipped folders: those it printed whole are kept,
    /// and nothing it started prints after the walk.
    func testRemoteWalkStoppedWhileListingSkippedFoldersKeepsTheWholeOnes() throws {
        defer { WorkspaceFiles.folderWalkBudget = 2 }
        try sandbox.write(["top.txt": "x\n", "big/real.txt": "x\n", "big/node_modules/m.js": "x\n"], in: "huge")
        try stopAtTheWatchdog(findOf: #"*" ./big "*" ( -name node_modules "*"#, printing: #"./big/node_modules\0./big/.ven"#)
        WorkspaceFiles.folderWalkBudget = 1
        let started = Date()
        let listing = try WorkspaceFiles.listing(at: remote("huge"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 8)
        XCTAssertEqual(listing.files, ["big/real.txt", "top.txt"])
        XCTAssertEqual(listing.ignored.directories, ["big/node_modules"])
        XCTAssertTrue(listing.partial)
    }

    /// Over SSH the walk stops after `folderWalkMaximumRecords`, also inside the root, so a huge
    /// remote folder cannot reach the output limit. It is then truncated, as on this Mac, and
    /// the explorer's listing says so.
    func testRemoteWalkStopsAtTheMaximumFilesAsLocally() throws {
        let maximum = WorkspaceFiles.maximumFiles
        defer { WorkspaceFiles.maximumFiles = maximum }
        WorkspaceFiles.maximumFiles = 5
        try sandbox.write(Dictionary(uniqueKeysWithValues: (0..<1_200).map { ("f\($0).txt", "x\n") }), in: "many")
        try sandbox.write(["a.txt": "x\n", "sub/b.txt": "x\n"], in: "few")

        let words = ["sh", "-c", WorkspaceFiles.folderWalkScript(readingSkipped: false, links: true), "sh", sandbox.path("many")]
        let output = try WorkspaceFiles.remoteOutput(machine, script: words.map(WorkspaceFiles.quote).joined(separator: " "),
                                                     label: "walk", limit: 1_000_000)
        XCTAssertEqual(WorkspaceFiles.folderWalkSections(output).records,
                       Array(WorkspaceFiles.folderWalkSections(output).records.prefix(WorkspaceFiles.folderWalkMaximumFileRecords))
                           + ["wooloo-skipped", "wooloo-files"],
                       "The remote stops printing files")

        for location in [remote("many"), sandbox.location("many")] {
            let files = try WorkspaceFiles.quickOpenFiles(at: location)
            XCTAssertTrue(files.truncated, location.root)
            XCTAssertLessThanOrEqual(files.files.count, 5)
            XCTAssertTrue(files.files.allSatisfy { $0.hasPrefix("f") }, "\(files.files)")
            WorkspaceFiles.forgetRecentResults()
            let listing = try WorkspaceFiles.listing(at: location)
            XCTAssertTrue(listing.truncated && listing.partial, location.root)
            XCTAssertLessThanOrEqual(listing.files.count, 5)
        }
        // A cut walk still describes the links it lists, and no more than `maximumLinks` of all it finds.
        try sandbox.write(["f.txt": "x\n"], in: "linked")
        for index in 1...1_500 {
            try FileManager.default.createSymbolicLink(
                atPath: sandbox.path("linked/link-with-a-much-longer-name-to-fill-the-pipe-\(index)"),
                withDestinationPath: "f.txt")
        }
        // Its `find` of files waits after printing, so `head` has cut the walk before the next one.
        try sandbox.write(["shims/find": """
            #!/bin/sh
            case " $* " in *" -type f "*) /usr/bin/find "$@"; sleep 0.3; exit 0;; esac
            exec /usr/bin/find "$@"
            """], in: ".")
        try sandbox.sh("chmod 755 shims/find")
        WorkspaceFiles.forgetRecentResults()
        let linked = try WorkspaceFiles.listing(at: remote("linked"))
        XCTAssertTrue(linked.truncated)
        XCTAssertEqual(Set(linked.symbolicLinks.keys), Set(linked.files).subtracting(["f.txt"]))
        let linkWords = ["sh", "-c", WorkspaceFiles.folderWalkScript(readingSkipped: false, links: true, maximumLinks: 3), "sh",
                         sandbox.path("linked")]
        let capped = try WorkspaceFiles.remoteOutput(machine, script: linkWords.map(WorkspaceFiles.quote).joined(separator: " "),
                                                     label: "walk", limit: 1_000_000)
        let metadata = WorkspaceFiles.folderWalkSections(capped).linkMetadata
        XCTAssertEqual(metadata.split(separator: 0).count, 3 * 3, "Three links of 1,500, with target and kind each")

        let few = try WorkspaceFiles.listing(at: remote("few"))
        XCTAssertEqual(few.files, ["a.txt", "sub/b.txt"])
        XCTAssertFalse(few.truncated || few.partial)
        XCTAssertFalse(try WorkspaceFiles.quickOpenFiles(at: remote("few")).truncated)
    }

    /// A walk cut at `maximumFiles` lists the skipped folders of the folders it was reading
    /// however soon `head` cuts it: they are collected before the files.
    func testRemoteWalkCutAtTheMaximumListsTheSkippedFoldersItWasReading() throws {
        let maximum = WorkspaceFiles.maximumFiles
        defer { WorkspaceFiles.maximumFiles = maximum }
        WorkspaceFiles.maximumFiles = 5
        // More names than `tr` buffers, so `head` sees them while the walk runs.
        try sandbox.write(["keep.txt": "x\n"], in: "cut")
        try sandbox.sh("mkdir -p node_modules/a .venv/b; for i in $(seq 1 3000); do : > file-with-a-long-name-to-fill-the-pipe-$i.txt; done", in: "cut")
        // Its `find` of files waits after printing, so `head` has cut the walk before the next one.
        try sandbox.write(["shims/find": """
            #!/bin/sh
            case " $* " in *" -type f "*) /usr/bin/find "$@"; sleep 0.3; exit 0;; esac
            exec /usr/bin/find "$@"
            """], in: ".")
        try sandbox.sh("chmod 755 shims/find")
        let listing = try WorkspaceFiles.listing(at: remote("cut"))
        XCTAssertTrue(listing.truncated)
        XCTAssertEqual(Set(listing.ignored.directories), [".venv", "node_modules"])
    }

    private func createSkippedFolders(_ indices: ClosedRange<Int>, in name: String) throws {
        for index in indices {
            try FileManager.default.createDirectory(atPath: sandbox.path("\(name)/p\(index)/node_modules"),
                                                    withIntermediateDirectories: true)
        }
        WorkspaceFiles.forgetRecentResults()
    }

    /// Over SSH, skipped folders are printed after the files, so many of them do not cut the walk
    /// before `maximumFiles` files. Past `folderWalkMaximumRecords` in all, the skipped folders
    /// are left out; every file was read, so the walk is not partial.
    func testRemoteWalkCountsOnlyFilesAgainstTheMaximum() throws {
        let maximum = WorkspaceFiles.maximumFiles
        defer { WorkspaceFiles.maximumFiles = maximum }
        WorkspaceFiles.maximumFiles = 5
        let files = ["a.txt", "b.txt", "c.txt", "z/y/d.txt", "z/y/e.txt"]
        try sandbox.write(Dictionary(uniqueKeysWithValues: files.map { ($0, "x\n") }), in: "skips")
        try createSkippedFolders(1...800, in: "skips")
        for location in [remote("skips"), sandbox.location("skips")] {
            WorkspaceFiles.forgetRecentResults()
            let listing = try WorkspaceFiles.listing(at: location)
            XCTAssertEqual(listing.files, files, location.root)
            XCTAssertEqual(listing.ignored.directories.count, 800, location.root)
            XCTAssertFalse(listing.truncated || listing.partial, location.root)
        }
        try createSkippedFolders(801...1_200, in: "skips")
        let quickOpen = try WorkspaceFiles.quickOpenFiles(at: remote("skips"))
        XCTAssertEqual(quickOpen.files, files, "The skipped folders do not cut the files")
        XCTAssertFalse(quickOpen.truncated)
        WorkspaceFiles.forgetRecentResults()
        let listing = try WorkspaceFiles.listing(at: remote("skips"))
        XCTAssertEqual(listing.files, files)
        XCTAssertFalse(listing.truncated)
        XCTAssertFalse(listing.partial, "Skipped folders were cut, but every file was read")
        XCTAssertLessThan(listing.ignored.directories.count, 1_200)
        XCTAssertGreaterThan(listing.ignored.directories.count, 990)
        try sandbox.write(["z/y/f.txt": "x\n"], in: "skips")
        XCTAssertTrue(try WorkspaceFiles.quickOpenFiles(at: remote("skips")).truncated, "One file more than the maximum")
    }

    /// A partial walk with exactly `maximumFiles` files is not truncated: the empty record before
    /// its `wooloo-partial` has room before `wooloo-end`.
    func testRemotePartialWalkWithTheMaximumFilesIsNotTruncated() throws {
        let maximum = WorkspaceFiles.maximumFiles
        defer { WorkspaceFiles.maximumFiles = maximum }
        WorkspaceFiles.maximumFiles = 5
        let chain = (1...WorkspaceFiles.folderWalkMaximumDepth).map { "d\($0)" }.joined(separator: "/")
        try sandbox.write(["a.txt": "x\n", "b.txt": "x\n", "c.txt": "x\n", "d1/e.txt": "x\n", "d1/f.txt": "x\n",
                           "\(chain)/unread.txt": "x\n"], in: "exact")
        for location in [remote("exact"), sandbox.location("exact")] {
            let files = try WorkspaceFiles.quickOpenFiles(at: location)
            XCTAssertEqual(files.files.count, 5, location.root)
            XCTAssertTrue(files.partial, location.root)
            XCTAssertFalse(files.truncated, location.root)
        }
    }

    /// Runs the walk with links, describing the first `maximumLinks` in full, with `environment`
    /// set for the remote shell.
    private func linkedWalk(_ name: String, maximumLinks: Int, environment: String = "") throws -> WorkspaceFolderWalk {
        let words = ["sh", "-c", WorkspaceFiles.folderWalkScript(readingSkipped: false, links: true, maximumLinks: maximumLinks),
                     "sh", sandbox.path(name)]
        let output = try WorkspaceFiles.remoteOutput(machine, script: environment + words.map(WorkspaceFiles.quote).joined(separator: " "),
                                                     label: "walk", limit: 1_000_000)
        return WorkspaceFiles.folderWalk(linkedScriptOutput: output)
    }

    /// The explorer knows the kind of listed directory links beyond its link-target limit.
    func testRemoteWalkDescribesLinkedFoldersPastTheLinksItDescribesInFull() throws {
        let maximum = WorkspaceFiles.maximumFiles
        let budget = WorkspaceFiles.folderWalkBudget
        defer {
            WorkspaceFiles.maximumFiles = maximum
            WorkspaceFiles.folderWalkBudget = budget
        }
        try sandbox.write(["f.txt": "x\n", "sub/g.txt": "x\n"], in: "links")
        try sandbox.sh("for i in 1 2 3 4; do ln -s f.txt file$i; ln -s sub folder$i; done; ln -s missing broken", in: "links")
        try createSkippedFolders(1...1_100, in: "links")
        WorkspaceFiles.maximumFiles = 20
        let walk = try linkedWalk("links", maximumLinks: 3)
        XCTAssertLessThan(walk.skippedFolders.count, 1_100, "The records ran out in the skipped folders")
        XCTAssertFalse(walk.partial, "Every file was read")
        let links = walk.symbolicLinks
        let full = links.filter { !$0.value.target.isEmpty }
        XCTAssertEqual(full.count, 3, "\(links)")
        XCTAssertTrue(full.allSatisfy { $0.value.target == ($0.value.isDirectory ? "sub" : $0.key == "broken" ? "missing" : "f.txt") },
                      "\(full)")
        let folders = (1...4).map { "folder\($0)" }
        XCTAssertEqual(Set(links.filter(\.value.isDirectory).keys), Set(folders), "Every linked folder is described")
        XCTAssertEqual(Set(links.keys).subtracting(full.keys), Set(folders).subtracting(full.keys),
                       "Only folders are described past the first three")

        WorkspaceFiles.folderWalkBudget = 0
        let rootOnly = try linkedWalk("links", maximumLinks: 3)
        XCTAssertTrue(rootOnly.partial)
        XCTAssertEqual(Set(rootOnly.symbolicLinks.filter(\.value.isDirectory).keys), Set(folders),
                       "The level deadline still leaves time to classify the links already listed")
    }

    func testRemoteWalkClassifiesLinkedFoldersBeyondTheExtraRecordBudget() throws {
        let maximum = WorkspaceFiles.maximumFiles
        defer { WorkspaceFiles.maximumFiles = maximum }
        WorkspaceFiles.maximumFiles = 1_050
        try sandbox.write(["sub/file": "x"], in: "many-links")
        for index in 1...1_060 {
            try FileManager.default.createSymbolicLink(atPath: sandbox.path("many-links/folder\(index)"),
                                                       withDestinationPath: "sub")
        }
        let walk = try linkedWalk("many-links", maximumLinks: 0)
        XCTAssertTrue(walk.truncated)
        XCTAssertEqual(walk.files.count, 1_050)
        XCTAssertEqual(Set(walk.symbolicLinks.filter(\.value.isDirectory).keys), Set(walk.files))
    }

    func testRemoteGoToFileLeavesOutLinkedFoldersAndKeepsLinkedFiles() throws {
        try sandbox.write(["plain.txt": "x", "sub/nested.txt": "y", "node_modules/dependency.js": "z"], in: "quick-links")
        try sandbox.sh("""
            ln -s sub 'directory link'
            ln -s plain.txt 'file link'
            ln -s ../sub node_modules/folder
            ln -s ../plain.txt node_modules/alias
            """, in: "quick-links")
        try sandbox.write(["shims/readlink": """
            #!/bin/sh
            : > '\(sandbox.path("readlink-called"))'
            exec /usr/bin/readlink "$@"
            """], in: ".")
        try sandbox.sh("chmod 755 shims/readlink")

        let location = remote("quick-links")
        XCTAssertEqual(try WorkspaceFiles.quickOpenFiles(at: location).files,
                       ["file link", "plain.txt", "sub/nested.txt"])
        let includingIgnored = try WorkspaceFiles.quickOpenFiles(at: location, includeIgnored: true)
        XCTAssertEqual(includingIgnored.files,
                       ["file link", "node_modules/alias", "node_modules/dependency.js", "plain.txt", "sub/nested.txt"])
        XCTAssertEqual(includingIgnored.ignored, ["node_modules/alias", "node_modules/dependency.js"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("readlink-called")))
    }

    /// As the first test of its process, a test may find the main thread blocked for 6 to 8 s, from the first time that it lets the run loop turn.
    /// Why is not known (#551). It is not what a test here checks, so its own waits start once the main thread has answered at once for a while.
    /// Throws if that does not come, so that the test stops with that reason and not with a time of its own that ran out.
    @MainActor
    private func mainThreadAnswers() async throws {
        let start = Date()
        var inARow = 0
        while inARow < 5, Date().timeIntervalSince(start) < 30 {
            let asked = Date()
            try? await Task.sleep(for: .milliseconds(50))
            inARow = Date().timeIntervalSince(asked) < 0.25 ? inARow + 1 : 0
        }
        let waited = String(format: "%.1f", Date().timeIntervalSince(start))
        guard inARow >= 5 else {
            throw NSError(domain: "WorkspaceFilesRemoteTests", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "The main thread never answered at once five times in a row in \(waited) s, so the test did not begin (#551)"])
        }
        if Date().timeIntervalSince(start) > 1 { print("The main thread kept \(name) waiting for \(waited) s (#551)") }
    }

    /// Opening an unclassified linked folder closes its file tab and shows it as a folder in
    /// the explorer, including in later listings.
    @MainActor
    func testALinkedFolderOpenedAsAFileShowsAsAFolder() async throws {
        try sandbox.write(["f.txt": "x\n", "sub/g.txt": "x\n"], in: "undescribed")
        try sandbox.sh("ln -s sub folder", in: "undescribed")
        let location = remote("undescribed")
        let store = WorkspaceDocumentStore(persistence: nil)
        try await mainThreadAnswers()
        let posted = expectation(forNotification: WorkspaceFiles.folderOpenedAsFile, object: nil) {
            $0.object as? String == location.identity && $0.userInfo?["path"] as? String == "folder"
        }
        store.open(.file, path: "folder", at: location, preview: true)
        await fulfillment(of: [posted], timeout: 5)
        XCTAssertTrue(store.documents.isEmpty, "The tab of the folder is closed")

        let model = WorkspaceExplorerModel()
        defer { model.stopMonitoring() }
        model.readListing = { _ in
            WorkspaceFileListing(files: ["f.txt", "folder", "sub/g.txt"], changes: [], hasGit: false, totalFiles: 3)
        }
        await model.loadListing(at: location)?.value
        await model.showLinkedFolder("folder", atLocation: location.identity)?.value
        XCTAssertEqual(model.ignoredContents["folder"]?.files, ["folder/g.txt"])
        XCTAssertTrue(model.tree.expanded.contains("\(location.identity)|files|folder"))
        WorkspaceFiles.forgetRecentResults()
        await model.loadListing(at: location)?.value
        XCTAssertEqual(model.listing?.symbolicLinks["folder"]?.isDirectory, true, "Still a folder after a reload")
        XCTAssertEqual(model.ignoredContents["folder"]?.files, ["folder/g.txt"], "Read again, as it is open")
    }

    /// The timeout returns the files and stops the worker and its interruptible children.
    func testRemoteWalkStopsTheStalledLinkWorker() throws {
        let budget = WorkspaceFiles.folderWalkLinkBudget
        defer { WorkspaceFiles.folderWalkLinkBudget = budget }
        WorkspaceFiles.folderWalkLinkBudget = 1
        try sandbox.write(["f.txt": "x\n"], in: "hung")
        try sandbox.sh("ln -s f.txt fine; ln -s f.txt hung", in: "hung")
        // The readlink subprocess resists TERM and would produce a side effect if left running.
        let stalled = sandbox.path("stalled.pid")
        let completed = sandbox.path("stalled.completed")
        try sandbox.write(["shims/readlink": """
            #!/bin/sh
            case "$1" in
                *hung) trap '' TERM; echo $$ > '\(stalled)'; sleep 2; : > '\(completed)';;
            esac
            exec /usr/bin/readlink "$@"
            """], in: ".")
        try sandbox.sh("chmod 755 shims/readlink")
        let start = Date()
        let listing = try WorkspaceFiles.listing(at: remote("hung"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 4, "The walk must not wait for the stalled link")
        XCTAssertEqual(Set(listing.files), ["f.txt", "fine", "hung"])
        XCTAssertTrue(listing.symbolicLinks["hung"]?.target.isEmpty ?? true, "The stalled link is not described")
        XCTAssertTrue(FileManager.default.fileExists(atPath: stalled), "The worker reached the simulated stall")
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: completed), "The readlink subprocess was stopped")
    }

    /// The walk's `tr` runs in the C locale: in a UTF-8 one, BSD `tr` stops at a name that is not
    /// UTF-8, and the records after it would run together.
    func testRemoteWalkPassesNamesThatAreNotUTF8() throws {
        try sandbox.write(["a.txt": "x\n", "z/b.txt": "x\n", "node_modules/m.js": "x\n"], in: "odd")
        // APFS refuses such names, so a stand-in `find` prints one among the root's files.
        try sandbox.write(["shims/find": """
            #!/bin/sh
            case " $* " in *" -type f "*) printf './bad\\377name\\0';; esac
            exec /usr/bin/find "$@"
            """], in: ".")
        try sandbox.sh("chmod 755 shims/find")
        let walk = try linkedWalk("odd", maximumLinks: 3, environment: "LC_ALL=en_US.UTF-8 ")
        XCTAssertEqual(walk.files.sorted(), ["a.txt", "z/b.txt"], "The name that is not UTF-8 is left out, as locally")
        XCTAssertEqual(walk.skippedFolders, ["node_modules"])
        XCTAssertFalse(walk.truncated || walk.partial)
    }

    /// Once `head` cut the walk, the next `find` ends it, even in the folder being read: a write
    /// into the pipe may not fail for a while, since `tr` buffers it. Here the `find` of files does
    /// not end before the walk is cut, and every `find` of folders to read leaves a line: after the
    /// cut there must be none. A walk that is not cut within 10 s leaves "not cut", and is not
    /// waited for again. No time is measured: the first SSH command of a Mac can take seconds.
    func testRemoteWalkStopsSoonAfterItIsCut() throws {
        let maximum = WorkspaceFiles.maximumFiles
        let budget = WorkspaceFiles.folderWalkBudget
        defer {
            WorkspaceFiles.maximumFiles = maximum
            WorkspaceFiles.folderWalkBudget = budget
        }
        WorkspaceFiles.maximumFiles = 5
        WorkspaceFiles.folderWalkBudget = 30
        try sandbox.write(Dictionary(uniqueKeysWithValues: (0..<3_000).map { ("f\($0).txt", "x\n") }), in: "deep")
        try sandbox.sh("mkdir -p a/b/c", in: "deep")
        let log = sandbox.path("walk.log")
        try sandbox.write(["shims/find": """
            #!/bin/sh
            case " $* " in
            *" ( -name node_modules "*) ;;
            *" -type d "*) echo folders >> '\(log)';;
            *" -type f "*)
                /usr/bin/find "$@"
                grep -q "not cut" '\(log)' 2>/dev/null && exit 0
                n=0; while [ ! -e "$t/cut" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
                if [ -e "$t/cut" ]; then echo cut >> '\(log)'; else echo "not cut" >> '\(log)'; fi
                exit 0;;
            esac
            exec /usr/bin/find "$@"
            """], in: ".")
        try sandbox.sh("chmod 755 shims/find")
        for includeIgnored in [true, false] {
            try? FileManager.default.removeItem(atPath: log)
            XCTAssertTrue(try WorkspaceFiles.quickOpenFiles(at: remote("deep"), includeIgnored: includeIgnored).truncated)
            XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8), "cut\n", "Ignored: \(includeIgnored)")
        }
    }

    func testRemoteGoToFileDoesNotScanTheRootSeparatelyForLinks() throws {
        let maximum = WorkspaceFiles.maximumFiles
        defer { WorkspaceFiles.maximumFiles = maximum }
        WorkspaceFiles.maximumFiles = 5
        try sandbox.write(Dictionary(uniqueKeysWithValues: (0..<1_200).map { ("file-\($0).txt", "x") }), in: "capped")
        let extraScan = sandbox.path("link-only-find")
        try sandbox.write(["shims/find": """
            #!/bin/sh
            case " $* " in
                *" -type f "*) exec /usr/bin/find "$@";;
                *" -type l "*) : > '\(extraScan)'; exit 0;;
            esac
            exec /usr/bin/find "$@"
            """], in: ".")
        try sandbox.sh("chmod 755 shims/find")

        let listing = try WorkspaceFiles.quickOpenFiles(at: remote("capped"))
        XCTAssertTrue(listing.truncated)
        XCTAssertEqual(listing.files.count, 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: extraScan))
    }

    func testRemoteGoToFileKeepsFilesWithCanonicallyEquivalentFolderLinkNames() {
        // This can occur on a remote filesystem even when the Mac running the test
        // cannot store both forms side by side.
        let file = "node_modules/caf\u{E9}.txt"
        let folder = "node_modules/cafe\u{301}.txt"
        XCTAssertEqual(file, folder)
        XCTAssertNotEqual(Data(file.utf8), Data(folder.utf8))

        let output = Data("wooloo-link-kinds\0df\0./\(folder)\0./\(file)\0wooloo-end\0".utf8)
        let walk = WorkspaceFiles.folderWalk(linkedScriptOutput: output, readingSkipped: true,
                                             excludingLinkedFolders: true)

        XCTAssertEqual(walk.files.map { Data($0.utf8) }, [Data(file.utf8)])
        XCTAssertEqual(Set(walk.ignoredFiles.map { Data($0.utf8) }), [Data(file.utf8)])
    }

    func testRemoteWalkByteLimitKeepsCompleteFilesForExplorerAndQuickOpen() throws {
        let limit = WorkspaceFiles.folderWalkMaximumBytes
        defer { WorkspaceFiles.folderWalkMaximumBytes = limit }
        WorkspaceFiles.folderWalkMaximumBytes = 400
        let names = (0..<30).map { "file-\($0)-" + String(repeating: "é", count: 30) + ".txt" }
        try sandbox.write(Dictionary(uniqueKeysWithValues: names.map { ($0, "x") }), in: "byte-limit")
        for ignored in [false, true] {
            let listing = try WorkspaceFiles.quickOpenFiles(at: remote("byte-limit"), includeIgnored: ignored)
            XCTAssertTrue(listing.truncated)
            XCTAssertFalse(listing.files.isEmpty)
            XCTAssertTrue(Set(listing.files).isSubset(of: Set(names)))
        }
        let explorer = try WorkspaceFiles.listing(at: remote("byte-limit"))
        XCTAssertTrue(explorer.truncated)
        XCTAssertFalse(explorer.files.isEmpty)
        XCTAssertTrue(Set(explorer.files).isSubset(of: Set(names)))
    }

    func testByteCutKeepsCompleteRecordsInEveryWalkSection() {
        let limit = WorkspaceFiles.folderWalkMaximumBytes
        defer { WorkspaceFiles.folderWalkMaximumBytes = limit }
        let files = "./é.txt\0./with\nnewline\0"
        let skipped = files + "wooloo-end\0wooloo-skipped\0./node_modules\0"
        let metadata = skipped + "\0wooloo-files\0wooloo-symbolic-links\0é.txt\0target\0f\0"
        let output = Data((metadata + "second\0other-target\0d\0").utf8)
        for count in 1...output.count {
            WorkspaceFiles.folderWalkMaximumBytes = count
            let prefix = Data(output.prefix(count))
            let walk = WorkspaceFiles.folderWalk(linkedScriptOutput: prefix)
            XCTAssertTrue(walk.truncated)
            let expected = ["é.txt", "with\nnewline"].filter { name in
                prefix.range(of: Data(("./" + name + "\0").utf8)) != nil
            }
            let filesEnded = prefix.range(of: Data("wooloo-end\0".utf8)) != nil
            XCTAssertEqual(walk.files, (filesEnded ? expected : Array(expected.dropLast())).sorted(), "Cut at byte \(count)")
            let skippedEnded = prefix.range(of: Data("wooloo-files\0".utf8)) != nil
            XCTAssertEqual(walk.skippedFolders, skippedEnded ? ["node_modules"] : [])
            if count >= metadata.utf8.count {
                XCTAssertEqual(walk.symbolicLinks["é.txt"]?.target, "target")
            } else {
                XCTAssertTrue(walk.symbolicLinks.isEmpty, "Incomplete metadata must not become a link")
            }
        }
        WorkspaceFiles.folderWalkMaximumBytes = output.count + 1
        XCTAssertFalse(WorkspaceFiles.folderWalk(linkedScriptOutput: output).truncated)
    }

    func testByteCutCannotTurnATimeLimitedNameIntoAFile() {
        let limit = WorkspaceFiles.folderWalkMaximumBytes
        defer { WorkspaceFiles.folderWalkMaximumBytes = limit }
        for suffix in ["", "wooloo-p", "wooloo-partial\0"] {
            let prefix = Data(("./valid\0./incomplete\0" + suffix).utf8)
            WorkspaceFiles.folderWalkMaximumBytes = prefix.count
            XCTAssertEqual(WorkspaceFiles.folderWalk(scriptOutput: prefix, readingSkipped: false).files, ["valid"])
        }
    }

    func testLinkedFolderFlagsStayAlignedAcrossInvalidNamesAndTheByteCut() {
        let previousLimit = WorkspaceFiles.folderWalkMaximumBytes
        defer { WorkspaceFiles.folderWalkMaximumBytes = previousLimit }
        let output = Data("wooloo-link-kinds\0fdfd\0./plain\0./invalid".utf8) + [0xFF]
            + Data("\0./other\0./new\nline\0wooloo-end\0wooloo-skipped\0".utf8)
        for count in 1...output.count {
            WorkspaceFiles.folderWalkMaximumBytes = count
            let walk = WorkspaceFiles.folderWalk(linkedScriptOutput: Data(output.prefix(count)))
            let expected: Set<String> = walk.files.contains("new\nline") ? ["new\nline"] : []
            XCTAssertEqual(Set(walk.symbolicLinks.keys), expected, "Cut at byte \(count)")
        }
    }

    func testRemoteWalkBoundsLinkMetadataAndCleansItsTemporaryDirectory() throws {
        let limit = WorkspaceFiles.folderWalkMaximumBytes
        defer { WorkspaceFiles.folderWalkMaximumBytes = limit }
        try sandbox.write(["f": "x"], in: "byte-links")
        try sandbox.sh("for i in $(seq 1 30); do ln -s f link$i; done", in: "byte-links")
        try FileManager.default.createDirectory(atPath: sandbox.path("walk-tmp"), withIntermediateDirectories: true)
        // Files fit; link metadata makes the combined output exceed this budget.
        WorkspaceFiles.folderWalkMaximumBytes = 450
        let words = ["sh", "-c", WorkspaceFiles.folderWalkScript(readingSkipped: false, links: true), "sh", sandbox.path("byte-links")]
        let output = try WorkspaceFiles.remoteOutput(machine,
            script: "TMPDIR=" + WorkspaceFiles.quote(sandbox.path("walk-tmp")) + " " + words.map(WorkspaceFiles.quote).joined(separator: " "),
            label: "walk", limit: 450)
        XCTAssertEqual(output.count, 450)
        let walk = WorkspaceFiles.folderWalk(linkedScriptOutput: output)
        XCTAssertEqual(walk.files.count, 31)
        XCTAssertTrue(walk.truncated)
        XCTAssertTrue(walk.symbolicLinks.count < 30)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("walk-tmp")), [])
    }

    func testWalkRecordsDropOnlyANameCutShortByTheTimeLimit() {
        func records(_ text: String) -> [String] { WorkspaceFiles.folderWalkRecords(Data(text.utf8)) }
        XCTAssertEqual(records("./a\0./b\0\0wooloo-partial\0"), ["./a", "./b", "wooloo-partial"])
        XCTAssertEqual(records("./a\0./b/cu\0wooloo-partial\0\0wooloo-partial\0"), ["./a", "wooloo-partial", "wooloo-partial"])
        XCTAssertEqual(records("./a\0./node_mod\0wooloo-partial\0"), ["./a", "wooloo-partial"])
        var invalid = Data("./a\0./b".utf8)
        invalid.append(contentsOf: [0xE2, 0x82])
        invalid.append(contentsOf: Data("\0wooloo-partial\0".utf8))
        XCTAssertEqual(WorkspaceFiles.folderWalkRecords(invalid), ["./a", "wooloo-partial"],
                       "A name cut inside a character is not UTF-8 and left out")

        // Skipped folders follow the files; the last one, cut short by the time limit, is dropped.
        let walk = WorkspaceFiles.folderWalk(scriptOutput: Data(
            "./a\0./c\0./d/cu\0wooloo-partial\0wooloo-end\0wooloo-skipped\0./node_modules\0./b/.venv\0./d/__pyc\0wooloo-files\0".utf8
        ), readingSkipped: false)
        XCTAssertEqual(walk.files, ["a", "c"])
        XCTAssertEqual(walk.skippedFolders, ["b/.venv", "node_modules"])
        XCTAssertTrue(walk.partial)
        XCTAssertFalse(walk.truncated)
        let whole = WorkspaceFiles.folderWalk(scriptOutput: Data("./a\0wooloo-end\0wooloo-skipped\0./node_modules\0\0wooloo-files\0".utf8),
                                              readingSkipped: false)
        XCTAssertEqual(whole.skippedFolders, ["node_modules"])
        XCTAssertFalse(whole.partial || whole.truncated)
        // Skipped folders cut at the maximum records, without their `wooloo-files`: partial.
        let cutSkipped = WorkspaceFiles.folderWalk(scriptOutput: Data("./a\0wooloo-end\0wooloo-skipped\0./n1\0./n2\0".utf8),
                                                   readingSkipped: false)
        XCTAssertEqual(cutSkipped.files, ["a"])
        XCTAssertEqual(cutSkipped.skippedFolders, ["n1"])
        XCTAssertFalse(cutSkipped.partial || cutSkipped.truncated)
        // Past `maximumFiles` files the walk is truncated, not partial, as locally.
        let maximum = WorkspaceFiles.maximumFiles
        defer { WorkspaceFiles.maximumFiles = maximum }
        WorkspaceFiles.maximumFiles = 2
        let over = WorkspaceFiles.folderWalk(scriptOutput: Data("./a\0./b\0./c\0\0wooloo-partial\0wooloo-end\0".utf8),
                                             readingSkipped: false)
        XCTAssertTrue(over.truncated)
        XCTAssertFalse(over.partial)
        XCTAssertTrue(WorkspaceFiles.folderWalk(scriptOutput: Data("./a\0./b\0\0wooloo-partial\0wooloo-end\0".utf8),
                                                readingSkipped: false).partial)

        // Cut at the maximum before `wooloo-end`: truncated, and the last name, which the time
        // limit may have cut short, is dropped; the skipped folders are kept.
        let cut = WorkspaceFiles.folderWalk(scriptOutput: Data("./a\0./b\0./c\0wooloo-skipped\0./node_modules\0\0wooloo-files\0".utf8),
                                            readingSkipped: false)
        XCTAssertEqual(cut.files, ["a", "b"])
        XCTAssertEqual(cut.skippedFolders, ["node_modules"])
        XCTAssertTrue(cut.truncated)
        XCTAssertEqual(WorkspaceFiles.folderWalk(scriptOutput: Data("./a\0./b\0".utf8), readingSkipped: false).files, ["a"])
    }

    /// Link metadata follows the walk's records as printed: a link or target named like a marker,
    /// or a target that is not UTF-8, is not taken for one.
    func testWalkSectionsKeepLinkMetadataAsPrinted() {
        let metadata = Data("to-marker\0wooloo-partial\0f\0odd\0".utf8) + [0xFF] + Data("\0f\0".utf8)
        let sections = WorkspaceFiles.folderWalkSections(
            Data("./a\0./to-marker\0\0wooloo-partial\0wooloo-symbolic-links\0".utf8) + metadata)
        XCTAssertEqual(sections.records, ["./a", "./to-marker", "wooloo-partial"])
        XCTAssertEqual(sections.linkMetadata, metadata)
        XCTAssertEqual(WorkspaceFiles.folderWalkSections(Data("./a\0".utf8)).records, ["./a"])
        XCTAssertEqual(WorkspaceFiles.folderWalkSections(Data("./a\0wooloo-symbolic-links".utf8)).linkMetadata, Data())
    }

    func testRemoteIgnoredFoldersAreListedAndRead() throws {
        try sandbox.repository("repo", files: [".gitignore": "build/\n"])
        try sandbox.write(["build/out/app": "a", "build/.hidden": "h", "build/it's here.o": "o"], in: "repo")
        try sandbox.sh("ln -s out build/latest", in: "repo")
        let location = remote("repo")
        XCTAssertEqual(try WorkspaceFiles.listing(at: location).ignored.directories, ["build"])
        let contents = try WorkspaceFiles.folderContents("build", at: location)
        XCTAssertEqual(contents.directories.sorted(), ["build/latest", "build/out"])
        XCTAssertEqual(contents.files.sorted(), ["build/.hidden", "build/it's here.o"])
        XCTAssertEqual(contents.symbolicLinks["build/latest"], WorkspaceSymbolicLink(target: "out", isDirectory: true))
        XCTAssertEqual(try WorkspaceFiles.folderContents("build/latest", at: location).files, ["build/latest/app"])
        XCTAssertEqual(try WorkspaceFiles.folderContents("build/out", at: location).files, ["build/out/app"])
        try sandbox.sh("ln -s .. up", in: "repo/build")
        XCTAssertThrowsError(try WorkspaceFiles.folderContents("../..", at: location))
        XCTAssertThrowsError(try WorkspaceFiles.folderContents("build/up/..", at: location))
    }

    func testRemoteListingShowsNestedRepositoriesAsFolders() throws {
        try sandbox.repository("repo", files: ["a.txt": "one\n", ".gitignore": "ignored/\n"])
        try sandbox.write(["nested repo/f.txt": "f\n", "ignored/inner/g.txt": "g\n"], in: "repo")
        try sandbox.sh("git init -q 'nested repo' && git init -q ignored/inner && git init -q ünï"
                       + " && mkdir -p .claude/worktrees && git worktree add -q -b feature '.claude/worktrees/feature x'",
                       in: "repo")
        let listing = try WorkspaceFiles.listing(at: remote("repo"))
        let local = try WorkspaceFiles.listing(at: sandbox.location("repo"))
        XCTAssertEqual(listing.files, [".gitignore", "a.txt"])
        XCTAssertEqual(listing.nestedRepositories, [".claude/worktrees/feature x", "nested repo", "ünï"])
        XCTAssertEqual(listing.nestedRepositories, local.nestedRepositories)
        XCTAssertEqual(listing.ignored, local.ignored)
        XCTAssertEqual(listing.symbolicLinks, local.symbolicLinks)
        XCTAssertEqual(listing.changes.map(\.path), local.changes.map(\.path))
        XCTAssertEqual(try WorkspaceFiles.folderContents("nested repo", at: remote("repo")).files, ["nested repo/f.txt"])
        for includeIgnored in [false, true] {
            XCTAssertEqual(try WorkspaceFiles.quickOpenFiles(at: remote("repo"), includeIgnored: includeIgnored),
                           try WorkspaceFiles.quickOpenFiles(at: sandbox.location("repo"), includeIgnored: includeIgnored))
            XCTAssertEqual(try WorkspaceFiles.quickOpenFiles(at: remote("repo"), includeIgnored: includeIgnored)
                .files.filter { $0.hasSuffix("/") }, [])
        }
    }

    func testRemoteFolderWithoutGitIsListedWithFind() throws {
        try sandbox.write(["plain/a.txt": "a", "plain/sub/c.txt": "c", "plain/.git/config": "not a repo"], in: ".")
        try sandbox.sh("ln -s sub alias && ln -s missing broken", in: "plain")
        let listing = try WorkspaceFiles.listing(at: remote("plain"))
        XCTAssertFalse(listing.hasGit)
        XCTAssertEqual(listing.files, ["a.txt", "alias", "broken", "sub/c.txt"])
        XCTAssertEqual(listing.symbolicLinks["alias"], WorkspaceSymbolicLink(target: "sub", isDirectory: true))
    }

    func testRemoteLinksPreserveNamesTargetsAndSaveTheTarget() throws {
        try sandbox.repository("repo", files: ["dir/a.txt": "a\n", "-target\n.txt": "t\n"])
        try sandbox.write(["outside/file.txt": "external\n"], in: ".")
        try sandbox.sh("ln -s dir alias && ln -s ../outside external && ln -s missing broken && ln -s . loop", in: "repo")
        let name = "-$(touch pwned) it's\nlink"
        let target = "-target\n.txt"
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("repo/" + name), withDestinationPath: target)
        let location = remote("repo")
        let listing = try WorkspaceFiles.listing(at: location)
        XCTAssertEqual(listing.symbolicLinks[name], WorkspaceSymbolicLink(target: target, isDirectory: false))
        XCTAssertEqual(listing.symbolicLinks["broken"], WorkspaceSymbolicLink(target: "missing", isDirectory: false))
        XCTAssertEqual(listing.symbolicLinks["alias"], WorkspaceSymbolicLink(target: "dir", isDirectory: true))
        XCTAssertThrowsError(try WorkspaceFiles.folderContents("external", at: location))
        XCTAssertThrowsError(try WorkspaceFiles.read("external/file.txt", at: location))
        XCTAssertThrowsError(try WorkspaceFiles.save("escape", path: "external/file.txt",
                                                    expectedVersion: WorkspaceFiles.gitBlobHash(Data("external\n".utf8)), at: location))
        XCTAssertEqual(try sandbox.read("outside/file.txt", in: "."), "external\n")
        XCTAssertThrowsError(try WorkspaceFiles.folderContents("loop", at: location))
        for path in [name, "alias/a.txt"] {
            let file = try WorkspaceFiles.read(path, at: location)
            _ = try WorkspaceFiles.save("new\n", path: path, expectedVersion: file.version, at: location)
            XCTAssertEqual(try WorkspaceFiles.read(path, at: location).text, "new\n")
        }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.path("repo/" + name)), target)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.path("repo/external")), "../outside")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/pwned")))
        XCTAssertThrowsError(try WorkspaceFiles.read("broken", at: location))
    }

    /// Commit messages travel on stdin and paths as quoted words, so neither reaches the shell as code.
    /// The fake ssh starts in the sandbox, so an injected `touch pwned` would create it there.
    func testRemoteGitOperationsQuoteTheirArguments() throws {
        try sandbox.repository("repo")
        let location = remote("repo")
        let marker = sandbox.path("pwned")
        try sandbox.write(["$(touch pwned) it's.txt": "x\n"], in: "repo")
        try WorkspaceFiles.stage("$(touch pwned) it's.txt", at: location)
        let message = "Add '$(touch pwned)' and \"`touch pwned`\""
        try WorkspaceFiles.commit(message: message, mode: .staged, at: location)
        XCTAssertEqual(try sandbox.shownCommits(at: location).first?.subject, message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))

        try sandbox.sh("echo more >> a.txt && git add a.txt && echo again >> a.txt", in: "repo")
        let patches = try WorkspaceFiles.diff("a.txt", at: location)
        XCTAssertEqual(Set(patches.keys), [.all, .staged, .unstaged])
        XCTAssertFalse(patches[.all]!.contains("WARNING"))
    }

    func testRemoteFileOperationsRunOverSSH() throws {
        try sandbox.repository("repo")
        let repo = remote("repo")
        try WorkspaceFiles.createFile("it's/new.txt", at: repo)
        XCTAssertEqual(try WorkspaceFiles.renameItem("it's/new.txt", to: "-renamed.txt", at: repo), "it's/-renamed.txt")
        XCTAssertEqual(try WorkspaceFiles.paste([sandbox.path("repo/a.txt")], into: "it's", move: false, at: repo),
                       ["it's/a.txt"])
        XCTAssertEqual(try sandbox.read("it's/a.txt", in: "repo"), "one\n")
        try WorkspaceFiles.moveItem("it's/a.txt", to: "back/-a.txt", at: repo)
        XCTAssertEqual(try sandbox.read("back/-a.txt", in: "repo"), "one\n")
        XCTAssertThrowsError(try WorkspaceFiles.moveItem("back/-a.txt", to: "a.txt", at: repo), "a.txt is in the way")
        try WorkspaceFiles.delete("it's", at: repo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/it's")))
        XCTAssertThrowsError(try WorkspaceFiles.trash("a.txt", at: repo))
    }

    @MainActor
    func testRemotePDFReadsBinaryBytesWithSpaceBoundariesAndSizeLimits() throws {
        try sandbox.repository("repo")
        let bytes = try PDFFixtures.data()
        let path = "it's a preview.PDF"
        try bytes.write(to: URL(fileURLWithPath: sandbox.path("repo/" + path)))
        let contents = try WorkspacePDF.read(path, at: remote("repo"))
        XCTAssertEqual(contents.document.pageCount, 3)
        XCTAssertEqual(contents.version, WorkspaceFiles.gitBlobHash(bytes))
        XCTAssertEqual(try WorkspaceFiles.readData(path, at: remote("repo"), limit: bytes.count), bytes)
        XCTAssertThrowsError(try WorkspaceFiles.readData(path, at: remote("repo"), limit: bytes.count - 1))
        XCTAssertThrowsError(try WorkspacePDF.read("../repo/" + path, at: remote("repo")))
        try bytes.write(to: URL(fileURLWithPath: sandbox.path("outside.pdf")))
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("repo/link.pdf"),
                                                   withDestinationPath: sandbox.path("outside.pdf"))
        XCTAssertThrowsError(try WorkspacePDF.read("link.pdf", at: remote("repo")))
    }

    func testRemoteImagePreviewDecodesBinaryBytesAndRejectsEscapingPaths() throws {
        try sandbox.repository("repo")
        let bytes = try ImageFixtures.data()
        let path = "it's a preview.PNG"
        try bytes.write(to: URL(fileURLWithPath: sandbox.path("repo/" + path)))
        let contents = try WorkspaceImage.read(path, at: remote("repo"))
        XCTAssertEqual(contents.size, CGSize(width: 120, height: 80))
        XCTAssertEqual(contents.version, WorkspaceFiles.gitBlobHash(bytes))
        XCTAssertThrowsError(try WorkspaceFiles.readData(path, at: remote("repo"), limit: bytes.count - 1))
        XCTAssertThrowsError(try WorkspaceImage.read("../repo/" + path, at: remote("repo")))
        try bytes.write(to: URL(fileURLWithPath: sandbox.path("outside.png")))
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("repo/link.png"),
                                                 withDestinationPath: sandbox.path("outside.png"))
        XCTAssertThrowsError(try WorkspaceImage.read("link.png", at: remote("repo")))
    }

    func testFilesOfThisMacAreSentToTheMachine() throws {
        try sandbox.repository("repo")
        try sandbox.write(["-notes/todo.txt": "todo\n", "-notes/deep/x.txt": "x\n", "a.txt": "mine\n"], in: "mac")
        let repo = remote("repo")
        XCTAssertEqual(try WorkspaceFiles.importItems([sandbox.path("mac/-notes"), sandbox.path("mac/a.txt")],
                                                      into: "", at: repo),
                       ["-notes", "a copy.txt"], "A taken name gets a copy name")
        XCTAssertEqual(try sandbox.read("-notes/deep/x.txt", in: "repo"), "x\n")
        XCTAssertEqual(try sandbox.read("a copy.txt", in: "repo"), "mine\n")
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo"), "one\n")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: sandbox.path("repo")).filter { $0.hasPrefix(".wooloo") }
        XCTAssertEqual(leftovers, [], "The unpacking folder is removed")
        XCTAssertThrowsError(try WorkspaceFiles.importItems([sandbox.path("mac/a.txt")], into: "../out", at: repo))
    }

    private let otherMachine = HerdrMachineProfile(id: "dev2", label: "Second box", target: "ssh://dev@second.test:2222",
                                                   session: "default", enabled: true)

    func testItemsOfTheMachineAreCopiedToThisMac() throws {
        try sandbox.write(["-notes/todo.txt": "todo\n", "-notes/deep/x.txt": "x\n", "a.txt": "remote\n"], in: "box")
        try sandbox.write(["a.txt": "mine\n"], in: "mac")
        let results = try WorkspaceFiles.exportItems([sandbox.path("box/-notes"), sandbox.path("box/a.txt")],
                                                     from: machine, into: sandbox.path("mac"))
        XCTAssertEqual(results, [sandbox.path("mac/-notes"), sandbox.path("mac/a copy.txt")], "A taken name gets a copy name")
        XCTAssertEqual(try sandbox.read("-notes/deep/x.txt", in: "mac"), "x\n")
        XCTAssertEqual(try sandbox.read("a copy.txt", in: "mac"), "remote\n")
        XCTAssertEqual(try sandbox.read("a.txt", in: "mac"), "mine\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("mac")).sorted(),
                       ["-notes", "a copy.txt", "a.txt"], "The unpacking folder is removed")
        XCTAssertEqual(try sandbox.read("a.txt", in: "box"), "remote\n", "The originals stay")
        XCTAssertEqual(try invocations().count, 2)

        let again = try WorkspaceFiles.exportItems([sandbox.path("box/a.txt/")], from: machine, into: sandbox.path("mac/"))
        XCTAssertEqual(again, [sandbox.path("mac/a copy 2.txt")])
    }

    func testExportRefusesBadSourcesAndDestinationsAndLeavesNothingBehind() throws {
        try sandbox.write(["a.txt": "remote\n"], in: "box")
        try sandbox.write(["keep.txt": "k\n"], in: "mac")
        for source in ["a.txt", "/", "", sandbox.path("box/missing.txt"), sandbox.path("box/..")] {
            XCTAssertThrowsError(try WorkspaceFiles.exportItems([source], from: machine, into: sandbox.path("mac")), source)
        }
        XCTAssertThrowsError(try WorkspaceFiles.exportItems([sandbox.path("box/a.txt")], from: machine, into: sandbox.path("nowhere")))
        XCTAssertThrowsError(try WorkspaceFiles.exportItems([sandbox.path("box/a.txt")], from: machine, into: "mac"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("mac")), ["keep.txt"])
    }

    func testExportRefusesAnItemOverTheSizeLimit() throws {
        try sandbox.write(["big.bin": String(repeating: "0123456789", count: 10_000)], in: "box")
        try sandbox.write(["small.txt": "s\n"], in: "box")
        try sandbox.write(["keep.txt": "k\n"], in: "mac")
        let saved = WorkspaceFiles.maximumImportBytes
        WorkspaceFiles.maximumImportBytes = 30_000
        defer { WorkspaceFiles.maximumImportBytes = saved }
        XCTAssertThrowsError(try WorkspaceFiles.exportItems([sandbox.path("box/big.bin")], from: machine, into: sandbox.path("mac"))) {
            XCTAssertEqual($0.localizedDescription, "big.bin is too large to copy from Dev box")
        }
        XCTAssertEqual(try WorkspaceFiles.exportItems([sandbox.path("box/small.txt")], from: machine, into: sandbox.path("mac")),
                       [sandbox.path("mac/small.txt")])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("mac")).sorted(), ["keep.txt", "small.txt"])
    }

    /// A machine that sends an archive with other paths than the item asked for must not write
    /// outside the destination, or anything but the item.
    func testExportRefusesAnArchiveWithPathsOutsideTheItem() throws {
        try sandbox.write(["inner/x.txt": "x\n", "outside.txt": "evil\n", "abs.txt": "evil\n"], in: "hostile")
        try sandbox.write(["a.txt": "remote\n", "b.txt": "b\n"], in: "box")
        try sandbox.write(["keep.txt": "k\n"], in: "dest/deep")
        // The folder the fake machine's tar runs in, and its arguments.
        let archives = [
            ("hostile/inner", "-P -f - ../outside.txt"),
            ("hostile", "-P -f - \(WorkspaceFiles.quote(sandbox.path("hostile/abs.txt")))"),
            ("box", "-f - ./a.txt ./b.txt"),
            ("box", "-P -f - ./a.txt ../hostile/outside.txt"),
        ]
        for (folder, arguments) in archives {
            try sandbox.write(["shims/tar": "#!/bin/sh\ncd \(WorkspaceFiles.quote(sandbox.path(folder))) && exec /usr/bin/tar -c \(arguments)\n"],
                              in: ".")
            try sandbox.sh("chmod 755 shims/tar")
            XCTAssertThrowsError(try WorkspaceFiles.exportItems([sandbox.path("box/a.txt")], from: machine,
                                                                into: sandbox.path("dest/deep")), arguments)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("dest/deep")), ["keep.txt"], arguments)
            XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("dest/outside.txt")), arguments)
        }
    }

    func testArchiveListingsRefuseOnlyPathsThatLeaveTheFolder() throws {
        XCTAssertNoThrow(try WorkspaceFiles.validateArchiveEntries("./a b/\n./a b/c\n./a b/.hidden\n./caf\\303\\251.txt\n./x..y/z\n",
                                                                   name: "a b"))
        XCTAssertNoThrow(try WorkspaceFiles.validateArchiveEntries("", name: "a.txt"), "What is unpacked is checked after")
        for bad in ["../a.txt\n", "/etc/passwd\n", "./a.txt/../../x\n", "./a.txt\n/a.txt\n", "a.txt/..\n"] {
            XCTAssertThrowsError(try WorkspaceFiles.validateArchiveEntries(bad, name: "a.txt"), bad)
        }
    }

    /// An app started from Finder has no LANG, and tar then lists and unpacks non-ASCII names badly.
    func testNamesWithAccentsAndCJKCharactersAreCopiedWithoutALocale() throws {
        let names = ["café.txt", "日本語.txt", "データ"]
        try sandbox.write(["café.txt": "c\n", "日本語.txt": "j\n", "データ/メモ.md": "m\n"], in: "box")
        try sandbox.write(["keep.txt": "k\n"], in: "mac")
        let keys: [String] = ["LANG", "LC_ALL", "LC_CTYPE"]
        let saved: [(String, String?)] = keys.map { key in (key, getenv(key).map { String(cString: $0) }) }
        for (key, _) in saved { unsetenv(key) }
        defer { for (key, value) in saved { if let value { setenv(key, value, 1) } else { unsetenv(key) } } }

        let results = try WorkspaceFiles.exportItems(names.map { sandbox.path("box/" + $0) }, from: machine,
                                                     into: sandbox.path("mac"))
        XCTAssertEqual(results, names.map { sandbox.path("mac/" + $0) })
        XCTAssertEqual(try sandbox.read("café.txt", in: "mac"), "c\n")
        XCTAssertEqual(try sandbox.read("日本語.txt", in: "mac"), "j\n")
        XCTAssertEqual(try sandbox.read("データ/メモ.md", in: "mac"), "m\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("mac")).sorted(), (names + ["keep.txt"]).sorted())
        // Again: the names are taken, and get copy names.
        XCTAssertEqual(try WorkspaceFiles.exportItems([sandbox.path("box/café.txt")], from: machine, into: sandbox.path("mac")),
                       [sandbox.path("mac/café copy.txt")])
    }

    /// An archive that makes `a.txt` a link out of the folder and then holds `a.txt/x` must not
    /// write through it.
    func testExportDoesNotWriteThroughASymbolicLinkOfTheArchive() throws {
        try sandbox.write(["outside/keep": "k\n"], in: "hostile")
        try sandbox.write(["w/b/x": "evil\n"], in: "hostile")
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("hostile/w/a.txt"),
                                                   withDestinationPath: sandbox.path("hostile/outside"))
        try sandbox.write(["a.txt": "remote\n"], in: "box")
        try sandbox.write(["keep.txt": "k\n"], in: "mac")
        // Without recursion the archive holds the link `./a.txt` and `./a.txt/x` (renamed from
        // `./b/x`), and no entry for a folder `a.txt`, so unpacking has to go through the link.
        try sandbox.write(["shims/tar": "#!/bin/sh\ncd \(WorkspaceFiles.quote(sandbox.path("hostile/w"))) && "
                           + "exec /usr/bin/tar -c -n -f - -s '|^./b/x|./a.txt/x|' ./a.txt ./b/x\n"], in: ".")
        try sandbox.sh("chmod 755 shims/tar")
        XCTAssertThrowsError(try WorkspaceFiles.exportItems([sandbox.path("box/a.txt")], from: machine, into: sandbox.path("mac")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("hostile/outside")), ["keep"],
                       "Nothing was written through the link")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("mac")), ["keep.txt"])
    }

    func testPasteAcrossMachinesCopiesFromAndToThisMac() async throws {
        try sandbox.write(["a.txt": "mine\n", "dir/f.txt": "f\n"], in: "mac")
        try sandbox.write(["a.txt": "remote\n"], in: "box")
        try sandbox.write(["keep.txt": "k\n"], in: "box/sub")
        // This Mac to a machine.
        let up = try await WorkspaceFiles.copyAcrossMachines([sandbox.path("mac/a.txt"), sandbox.path("mac/dir")], from: nil,
                                                             into: "sub", at: remote("box"))
        XCTAssertEqual(up, ["sub/a.txt", "sub/dir"])
        XCTAssertEqual(try sandbox.read("sub/dir/f.txt", in: "box"), "f\n")
        // A machine to a Space on this Mac, in a folder, with a free name.
        let down = try await WorkspaceFiles.copyAcrossMachines([sandbox.path("box/a.txt")], from: machine, into: "dir",
                                                               at: sandbox.location("mac"))
        XCTAssertEqual(down, ["dir/a.txt"])
        let again = try await WorkspaceFiles.copyAcrossMachines([sandbox.path("box/a.txt")], from: machine, into: "",
                                                                at: sandbox.location("mac"))
        XCTAssertEqual(again, ["a copy.txt"], "The Space's own a.txt is taken")
        XCTAssertEqual(try sandbox.read("a copy.txt", in: "mac"), "remote\n")

        // A linked folder cannot take the items out of the Space.
        try sandbox.write(["x": "x\n"], in: "outside")
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("mac/link"), withDestinationPath: sandbox.path("outside"))
        do {
            _ = try await WorkspaceFiles.copyAcrossMachines([sandbox.path("box/a.txt")], from: machine, into: "link",
                                                            at: sandbox.location("mac"))
            XCTFail("The link leads out of the Space")
        } catch {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("outside")), ["x"])
        }
        do {
            _ = try await WorkspaceFiles.copyAcrossMachines([sandbox.path("box/a.txt")], from: machine, into: "../up",
                                                            at: sandbox.location("mac"))
            XCTFail("A path above the Space")
        } catch {}
    }

    func testPasteBetweenTwoMachinesRelaysThroughATemporaryFolderOnThisMac() async throws {
        let staging = sandbox.path("staging")
        try FileManager.default.createDirectory(atPath: staging, withIntermediateDirectories: true)
        let saved = WorkspaceFiles.transferStagingRoot
        WorkspaceFiles.transferStagingRoot = staging + "/"
        defer { WorkspaceFiles.transferStagingRoot = saved }
        try sandbox.write(["-notes/todo.txt": "todo\n", "a.txt": "from a\n"], in: "box")
        try sandbox.write(["a.txt": "taken\n"], in: "other")
        let target = remote("other", machine: otherMachine)

        let results = try await WorkspaceFiles.copyAcrossMachines([sandbox.path("box/-notes"), sandbox.path("box/a.txt")],
                                                                  from: machine, into: "", at: target)
        XCTAssertEqual(results, ["-notes", "a copy.txt"])
        XCTAssertEqual(try sandbox.read("-notes/todo.txt", in: "other"), "todo\n")
        XCTAssertEqual(try sandbox.read("a copy.txt", in: "other"), "from a\n")
        XCTAssertEqual(try sandbox.read("a.txt", in: "other"), "taken\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging), [], "The relay folder is removed")
        let targets = try invocations().map { $0.last ?? "" }
        XCTAssertTrue(targets.contains { $0.contains("tar -c") }, "Read from the first machine")
        XCTAssertTrue(targets.contains { $0.contains("wooloo-import") }, "Written to the second")

        do {
            _ = try await WorkspaceFiles.copyAcrossMachines([sandbox.path("box/missing.txt")], from: machine, into: "", at: target)
            XCTFail("The item is missing")
        } catch {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging), [], "Also removed after a failure")
        }
    }

    /// A repository with staged, unstaged, untracked and ignored files, a second branch and a worktree.
    private func busyRepository() throws {
        try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n", ".gitignore": "build/\n"])
        try sandbox.sh("""
            git branch feature && git worktree add -q ../wt feature
            echo staged >> a.txt && git add a.txt && echo more >> a.txt
            echo new > c.txt && mkdir -p build && echo o > build/out.o && rm b.txt
            """, in: "repo")
    }

    /// Everything a refresh shows, as text, so local and SSH results compare field by field.
    private func refresh(_ location: WorkspaceFileLocation) throws -> [String] {
        WorkspaceFiles.forgetRecentResults()
        let listing = try WorkspaceFiles.listing(at: location)
        let bar = try WorkspaceFiles.gitBar(at: location)
        let repository = try WorkspaceFiles.repository(at: location)
        return [String(describing: listing), String(describing: bar.status),
                String(describing: bar.repository), String(describing: repository)]
    }

    /// Over SSH, the listing, the Git bar and the repository panel read one remote script; the
    /// results match a local refresh.
    func testRefreshOverSSHRunsOneScriptWithTheLocalResults() throws {
        try busyRepository()
        let local = try refresh(sandbox.location("repo"))
        let before = try invocations().count
        let (remoteResult, processes) = try WorkspaceProcessLog.collect { try refresh(remote("repo")) }
        XCTAssertEqual(remoteResult, local)
        XCTAssertEqual(try invocations().count - before, 1)
        XCTAssertEqual(processes.map(\.label), ["git batch"])
        XCTAssertTrue(local[0].contains("c.txt") && local[0].contains("build"), local[0])
        XCTAssertTrue(local[3].contains("feature") && local[3].contains("/wt"), local[3])

        // The Git bar and repository panel reuse a recent batch; the listing, which follows
        // saves and file operations, reads afresh, and the root it reuses spares the root check.
        let (_, again) = try WorkspaceProcessLog.collect {
            _ = try WorkspaceFiles.gitBar(at: remote("repo"))
            _ = try WorkspaceFiles.repository(at: remote("repo"))
            _ = try WorkspaceFiles.listing(at: remote("repo"))
        }
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(try invocations().last?.last?.contains("--show-toplevel"), false, "The listing skips the root check")

        // Forgetting, as Git operations and an explicit refresh do, makes the next load read again.
        WorkspaceFiles.forgetRecentResults()
        let (_, forgotten) = try WorkspaceProcessLog.collect { _ = try WorkspaceFiles.gitBar(at: remote("repo")) }
        XCTAssertEqual(forgotten.count, 1)
    }

    func testAnUnmergedBranchIsCheckedAndDeletedOverSSH() throws {
        try sandbox.repository("repo")
        try sandbox.sh("""
            git worktree add -q -b topic "../it's linked" && cd "../it's linked" && git commit -q --allow-empty -m one
            """, in: "repo")
        let repo = remote("repo")
        let tree = try XCTUnwrap(WorkspaceFiles.repository(at: repo).worktrees.first { $0.branch == "topic" })
        XCTAssertEqual(WorkspaceFiles.worktreeRemoval(tree, at: repo).commits, WorkspaceUnmergedCommits(count: 1, unique: 1))
        try WorkspaceFiles.removeWorktree(at: repo, path: tree.path)

        let deletion = try WorkspaceFiles.unmergedDeletion(of: Data("refs/heads/topic".utf8), at: repo)
        XCTAssertEqual(deletion.unmerged, WorkspaceUnmergedCommits(count: 1, unique: 1))
        try WorkspaceFiles.deleteBranch(deletion, at: repo)
        XCTAssertThrowsError(try sandbox.sh("git show-ref --verify refs/heads/topic", in: "repo"))
    }

    /// Runs `body` on another thread; the returned group is done when it returns.
    private func inBackground(_ body: @escaping () -> Void) -> DispatchGroup {
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { body() }
        return group
    }

    /// A refresh starts the listing and the repository panel together, in no set order, and
    /// the Git bar once the listing arrives: whichever starts first, the others share its script.
    func testLoadsStartedTogetherOverSSHShareOneScript() throws {
        try busyRepository()
        let expected = try refresh(remote("repo"))
        try sandbox.write(["slow": ""], in: ".")
        for listingFirst in [true, false] {
            WorkspaceFiles.forgetRecentResults()
            let before = try invocations().count
            var first: String?
            var second: String?
            let started = inBackground {
                first = listingFirst ? self.outcome { try WorkspaceFiles.listing(at: self.remote("repo")) }
                                     : self.outcome { try WorkspaceFiles.repository(at: self.remote("repo")) }
            }
            Thread.sleep(forTimeInterval: 0.1)
            second = listingFirst ? outcome { try WorkspaceFiles.repository(at: remote("repo")) }
                                  : outcome { try WorkspaceFiles.listing(at: remote("repo")) }
            started.wait()
            let bar = outcome { try WorkspaceFiles.gitBar(at: remote("repo")) }
            let (listing, repository) = listingFirst ? (first, second) : (second, first)
            XCTAssertEqual(listing, expected[0], "listing first: \(listingFirst)")
            XCTAssertEqual(repository, expected[3], "listing first: \(listingFirst)")
            XCTAssertTrue(bar.contains(expected[1]), bar)
            XCTAssertEqual(try invocations().count - before, 1, "listing first: \(listingFirst)")
        }
    }

    /// A batch that a forget overtakes is returned to its callers but not kept for the next load.
    func testBatchOvertakenByAForgetIsNotReused() throws {
        try busyRepository()
        try sandbox.write(["slow": ""], in: ".")
        WorkspaceFiles.forgetRecentResults()
        let before = try invocations().count
        let running = inBackground { _ = try? WorkspaceFiles.listing(at: self.remote("repo")) }
        Thread.sleep(forTimeInterval: 0.1)
        WorkspaceFiles.forgetRecentResults()
        running.wait()
        _ = try WorkspaceFiles.gitBar(at: remote("repo"))
        XCTAssertEqual(try invocations().count - before, 2)
    }

    /// Locally, the work tree root is checked once per refresh instead of by both the listing and the repository load.
    func testLocalRefreshChecksTheRootOnce() throws {
        try busyRepository()
        let (_, processes) = try WorkspaceProcessLog.collect { try refresh(sandbox.location("repo")) }
        XCTAssertEqual(processes.filter { $0.label == "git rev-parse" }.count, 2, "One root check and one Space prefix lookup")
        XCTAssertEqual(processes.filter { $0.label == "git status" }.count, 2, "The listing's and the Git bar's")
    }

    /// A load's result or error, as text.
    private func outcome<T>(_ load: () throws -> T) -> String {
        do { return String(describing: try load()) } catch { return "error: " + error.localizedDescription }
    }

    /// Outside a repository the batch stops after the root check, and every load reports what it did before.
    func testRemoteLoadsOutsideARepositoryMatchLocalOnes() throws {
        try sandbox.write(["plain/a.txt": "a", "plain/sub/c.txt": "c"], in: ".")
        try sandbox.sh("git init -q -b main empty")
        for name in ["plain", "empty"] {
            let local = sandbox.location(name)
            let ssh = remote(name)
            WorkspaceFiles.forgetRecentResults()
            XCTAssertEqual(String(describing: try WorkspaceFiles.listing(at: ssh)),
                           String(describing: try WorkspaceFiles.listing(at: local)), name)
            WorkspaceFiles.forgetRecentResults()
            XCTAssertEqual(outcome { try WorkspaceFiles.repository(at: ssh) },
                           outcome { try WorkspaceFiles.repository(at: local) }, name)
            XCTAssertEqual(outcome { try WorkspaceFiles.gitBar(at: ssh) }, outcome { try WorkspaceFiles.gitBar(at: local) }, name)
        }
        // Outside a repository the script lists the folder itself: a refresh is still one round trip.
        let before = try invocations().count
        _ = try refreshOutcomes(remote("plain"))
        XCTAssertEqual(try invocations().count - before, 1)
        XCTAssertEqual(try refreshOutcomes(remote("plain")), try refreshOutcomes(sandbox.location("plain")))
        XCTAssertEqual(try refreshOutcomes(remote("empty")), try refreshOutcomes(sandbox.location("empty")))

        WorkspaceFiles.forgetRecentResults()
        XCTAssertThrowsError(try WorkspaceFiles.repository(at: remote("plain"))) {
            XCTAssertTrue($0.localizedDescription.contains("not a git repository"), $0.localizedDescription)
        }
        XCTAssertEqual(try WorkspaceFiles.repository(at: remote("empty")).branches.count, 0)
        XCTAssertEqual(try sandbox.shownCommits(at: remote("empty")).count, 0)
    }

    /// Every load of a refresh, in the order the UI runs them, as results or errors.
    private func refreshOutcomes(_ location: WorkspaceFileLocation) throws -> [String] {
        WorkspaceFiles.forgetRecentResults()
        return [outcome { try WorkspaceFiles.listing(at: location) }, outcome { try WorkspaceFiles.gitBar(at: location) },
                outcome { try WorkspaceFiles.repository(at: location) }]
    }

    /// A damaged index fails the listing and the branch status but not the repository; each
    /// load reports the same over SSH as locally.
    func testRefreshWithFailingCommandsMatchesLocal() throws {
        try sandbox.repository("repo")
        try sandbox.sh("printf 'junk' > .git/index", in: "repo")
        let local = try refreshOutcomes(sandbox.location("repo"))
        XCTAssertTrue(local[0].hasPrefix("error: ") && local[1].hasPrefix("error: "), "\(local)")
        XCTAssertFalse(local[2].hasPrefix("error: "), local[2])
        let before = try invocations().count
        XCTAssertEqual(try refreshOutcomes(remote("repo")), local)
        XCTAssertEqual(try invocations().count - before, 1)
    }

    /// Each command of a batch keeps its own status, output and errors, and output that looks
    /// like a section header is still read as output.
    func testRemoteBatchKeepsEachCommandsOutcome() throws {
        try sandbox.repository("repo", files: ["fake.txt": "wooloo-section 0 3 0\nabc\n"])
        let results = try WorkspaceFiles.gitBatch(remote("repo"), [
            .init(["cat-file", "-p", "HEAD:fake.txt"], limit: 1_000),
            .init(["no-such-command"], limit: 1_000),
            .init(["cat-file", "-p", "HEAD:fake.txt"], limit: 5),
            .root,
        ])
        XCTAssertEqual(try results[0].get(), Data("wooloo-section 0 3 0\nabc\n".utf8))
        XCTAssertThrowsError(try results[1].get()) {
            XCTAssertTrue($0.localizedDescription.contains("not a git command"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try results[2].get()) {
            XCTAssertEqual($0.localizedDescription, "Output is too large")
            XCTAssertEqual($0 as? WorkspaceFileError, .outputTooLarge)
        }
        XCTAssertEqual(String(decoding: try results[3].get(), as: UTF8.self).trimmingCharacters(in: .newlines),
                       sandbox.path("repo"))

        try sandbox.write(["plain/a.txt": "a"], in: ".")
        let before = try invocations().count
        let stopped = try WorkspaceFiles.gitBatch(remote("plain"), [.root, .init(["status"], limit: 1_000)])
        XCTAssertEqual(try invocations().count - before, 1)
        for result in stopped {
            XCTAssertThrowsError(try result.get()) {
                XCTAssertTrue($0.localizedDescription.contains("not a git repository"), $0.localizedDescription)
            }
        }
        XCTAssertNil(try? stopped[0].get())
    }

    /// The batch script from before its commands ran at once, one after another: the reference
    /// `remoteBatchScript` must print the same sections as, except that a failing last command
    /// failed the whole script.
    private static func sequentialBatchScript(_ commands: [(words: [String], gate: Bool)], otherwise: [String]?) -> String {
        var lines = [
            #"d=$(mktemp -d) || exit 1"#,
            #"trap 'rm -rf "$d"' EXIT"#,
            #"trap 'exit 1' HUP INT TERM"#,
            #"section() { "$@" >"$d/o" 2>"$d/e"; r=$?; "#
                + #"printf 'wooloo-section %s %s %s\n' "$r" $(wc -c <"$d/o") $(wc -c <"$d/e"); "#
                + #"cat "$d/o" "$d/e"; return $r; }"#,
        ]
        let quote = WorkspaceFiles.quote
        let stop = otherwise.map { " || { section " + $0.map(quote).joined(separator: " ") + "; exit 0; }" } ?? " || exit 0"
        for command in commands {
            lines.append("section " + command.words.map(quote).joined(separator: " ") + (command.gate ? stop : ""))
        }
        return (lines + ["exit 0"]).joined(separator: "\n") + "\n"
    }

    /// The sections `script` prints when `shell` runs it through the fake ssh, in the folder `name`.
    private func batchSections(_ name: String, _ script: String, shell: String = "sh") throws -> [String] {
        let command = "cd " + WorkspaceFiles.quote(sandbox.path(name)) + " && " + shell + " -c " + WorkspaceFiles.quote(script)
        let output = try WorkspaceFiles.remoteOutput(machine, script: command, label: "batch", limit: 1_000_000)
        return try WorkspaceFiles.parseBatchOutput(output).map {
            "\($0.status) " + String(decoding: $0.output, as: UTF8.self) + " | " + String(decoding: $0.errors, as: UTF8.self)
        }
    }

    /// Run at once, a batch prints the same sections in the same order as one after another:
    /// failures, a passed gate, a failed gate with and without its fallback, and a failing
    /// last command, which no longer fails the whole batch. Checked with the system `sh` and
    /// with dash, the `sh` of Debian and Ubuntu remotes.
    func testConcurrentBatchMatchesSequentialOne() throws {
        try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n"])
        try sandbox.write(["repo/a.txt": "changed\n", "repo/new.txt": "new\n", "plain/c.txt": "c"], in: ".")
        let git = ["env", "GIT_OPTIONAL_LOCKS=0", "git"]
        let commands: [(words: [String], gate: Bool)] = [
            (git + ["status", "--porcelain=v2", "--branch"], false),
            (git + ["no-such-command"], false),
            (["sh", "-c", "sleep 0.1; echo late; echo warn >&2; exit 3"], false),
            (git + ["rev-parse", "--show-toplevel"], true),
            (git + ["ls-files", "--cached", "--others", "--exclude-standard", "-z"], false),
            (git + ["status", "--porcelain=v1", "-z", "--untracked-files=all"], false),
            (git + ["log", "--format=%s"], false),
            (git + ["cat-file", "-p", "HEAD:missing.txt"], false),
        ]
        let shells = ["sh"] + (FileManager.default.isExecutableFile(atPath: "/bin/dash") ? ["/bin/dash"] : [])
        for shell in shells {
            for name in ["repo", "plain"] {
                for otherwise in [nil, ["ls"]] as [[String]?] {
                    let sequential = try batchSections(name, Self.sequentialBatchScript(commands, otherwise: otherwise))
                    let concurrent = try batchSections(name, WorkspaceFiles.remoteBatchScript(commands, otherwise: otherwise),
                                                       shell: shell)
                    XCTAssertEqual(concurrent, sequential, "\(shell) in \(name)")
                    XCTAssertEqual(sequential.count, name == "repo" ? commands.count : 4 + (otherwise == nil ? 0 : 1))
                }
            }
            XCTAssertEqual(try batchSections("repo", WorkspaceFiles.remoteBatchScript([]), shell: shell), [])
            XCTAssertEqual(try batchSections("repo", WorkspaceFiles.remoteBatchScript([(git + ["no-such-command"], false)]),
                                             shell: shell).count, 1)
            // The account may export variables of the names the script uses; with two commands it never sets `c` itself.
            XCTAssertEqual(try batchSections("repo", WorkspaceFiles.remoteBatchScript([(["echo", "a"], false), (["echo", "b"], false)]),
                                             shell: "env d=/none p=1 sig=1 cleaning=1 c=1 n='1 2' " + shell),
                           ["0 a\n | ", "0 b\n | "], shell)
        }
    }

    /// The commands of a batch run at once, on both sides of a gate: each waits until all three
    /// have started, which one after another would never happen, and gives up after 10 s.
    func testRemoteBatchRunsItsCommandsAtOnce() throws {
        try sandbox.repository("repo")
        let names = ["one", "two", "three"]
        let meeting = WorkspaceFiles.quote(sandbox.path("meeting"))
        try FileManager.default.createDirectory(atPath: sandbox.path("meeting"), withIntermediateDirectories: true)
        let sections = names.map { name in
            WorkspaceFiles.GitSection([], limit: 100, script: "cd \(meeting) && touch \(name) && n=0; "
                + "while [ ! -e one ] || [ ! -e two ] || [ ! -e three ]; do "
                + "n=$((n + 1)); [ $n -le 200 ] || exit 1; sleep 0.05; done; echo \(name)")
        }
        let results = try WorkspaceFiles.gitBatch(remote("repo"), [sections[0], .root, sections[1], sections[2]])
        XCTAssertEqual(results.map { (try? String(decoding: $0.get(), as: UTF8.self)) ?? "failed" },
                       ["one\n", sandbox.path("repo") + "\n", "two\n", "three\n"])
    }

    /// On a remote with one processor, where more at once only adds memory, a batch runs two
    /// commands at a time: each counts the commands running while it sleeps.
    func testRemoteBatchRunsTwiceItsProcessorCountAtOnce() throws {
        try sandbox.repository("repo")
        try sandbox.write(["shims/nproc": "#!/bin/sh\necho 1\n"], in: ".")
        try sandbox.sh("chmod 755 shims/nproc && mkdir running")
        let running = WorkspaceFiles.quote(sandbox.path("running"))
        let sections = (1...5).map { index in
            WorkspaceFiles.GitSection([], limit: 100, script: "touch \(running)/\(index); sleep 0.3; "
                + "ls \(running) | wc -l; rm \(running)/\(index)")
        }
        let counts = try WorkspaceFiles.gitBatch(remote("repo"), sections).map {
            Int(String(decoding: try $0.get(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        XCTAssertEqual(counts.compactMap { $0 }.count, 5)
        XCTAssertEqual(counts.compactMap { $0 }.max(), 2, "\(counts)")
    }

    /// A batch with at most two commands in the background, such as most Git operations, never
    /// reaches the cap and does not look up the processors.
    func testSmallRemoteBatchDoesNotLookUpTheProcessors() throws {
        try sandbox.repository("repo")
        let marker = sandbox.path("looked-up")
        try sandbox.write(["shims/nproc": "#!/bin/sh\ntouch \(WorkspaceFiles.quote(marker))\necho 1\n"], in: ".")
        try sandbox.sh("chmod 755 shims/nproc")
        let section = WorkspaceFiles.GitSection(["rev-parse", "HEAD"], limit: 100)
        _ = try WorkspaceFiles.gitBatch(remote("repo"), [section, .root, section])
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        _ = try WorkspaceFiles.gitBatch(remote("repo"), [section, section, section])
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker))
    }

    /// The script removes its temporary folder when the connection closes before it printed
    /// everything, which it learns from SIGPIPE, or when it is stopped while its commands run.
    /// Stopped at once, as the first command shows it started: a job forked as the signal
    /// arrives, or one that has not yet opened its files, must not leave one behind (#517).
    func testBatchScriptCleansUpWhenCutShort() throws {
        try sandbox.repository("repo")
        let started = WorkspaceFiles.quote(sandbox.path("started"))
        let script = WorkspaceFiles.remoteBatchScript([
            // More than a pipe holds, so writing it blocks until the reader goes away.
            (["sh", "-c", ": > \(started); sleep 0.2; yes line | head -n 100000"], false),
            (["git", "rev-parse", "--show-toplevel"], true),
            (["sh", "-c", "sleep 0.3; echo late"], false),
        ])
        try FileManager.default.createDirectory(atPath: sandbox.path("tmp"), withIntermediateDirectories: true)
        let shells = ["sh"] + (FileManager.default.isExecutableFile(atPath: "/bin/dash") ? ["/bin/dash"] : [])
        for shell in shells {
            let tmp = WorkspaceFiles.quote(sandbox.path("tmp"))
            // The account exports `sig`, `p` and `cleaning`, which the script uses: it must set them itself.
            let run = "sig=1 p=1 cleaning=1 TMPDIR=" + tmp + " " + shell + " -c " + WorkspaceFiles.quote(script)
            // The reader goes away after ten bytes.
            try sandbox.sh("cd repo && " + run + " | head -c 10 > /dev/null")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("tmp")), [], shell)
            // A TERM as soon as a command started, followed at once by a HUP and a TERM, twenty times:
            // each time at another point of the script. bash can lose a signal that arrives as it changes a
            // trap, and then ends normally, so not every round has to fail, but each removes the folder.
            try sandbox.sh("cd repo; stopped=0; i=0; while [ $i -lt 20 ]; do i=$((i + 1)); rm -f \(started); "
                           + run + " > /dev/null 2>&1 & pid=$!; n=0; "
                           + "while [ ! -e \(started) ] && [ $n -lt 2000 ]; do sleep 0.005; n=$((n + 1)); done; "
                           + "[ -e \(started) ]; kill $pid; kill -HUP $pid 2>/dev/null || true; kill $pid 2>/dev/null || true; "
                           + "wait $pid || stopped=$((stopped + 1)); "
                           + "[ -z \"$(ls -A \(tmp))\" ] || exit 1; done; [ $stopped -gt 0 ]")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("tmp")), [], shell)
        }
    }

    /// A job that does not die when told to must not keep the script, nor the connection, which
    /// closes once nobody holds its output: the script exits without waiting for it and removes
    /// its folder, though the signal comes again, as when wooloo cancels and the channel then drops.
    /// Here the jobs' own shells ignore TERM, which no command can arrange, so the script is edited to.
    func testBatchScriptDoesNotWaitForAJobThatIgnoresTerm() throws {
        let started = WorkspaceFiles.quote(sandbox.path("started"))
        var script = WorkspaceFiles.remoteBatchScript([
            (["sh", "-c", ": > \(started); trap '' TERM; sleep 6"], false),
            (["sh", "-c", "trap '' TERM; sleep 6"], false),
        ])
        let before = script
        script = script.replacingOccurrences(of: "run() { ", with: "run() { trap '' TERM; ")
        XCTAssertNotEqual(script, before, "the test edits the script's run function")
        try FileManager.default.createDirectory(atPath: sandbox.path("tmp"), withIntermediateDirectories: true)
        let shells = ["sh"] + (FileManager.default.isExecutableFile(atPath: "/bin/dash") ? ["/bin/dash"] : [])
        for shell in shells {
            let run = "TMPDIR=" + WorkspaceFiles.quote(sandbox.path("tmp")) + " " + shell + " -c " + WorkspaceFiles.quote(script)
            // The reader of `channel` ends once the script and its jobs let go of it, as sshd does. TERM
            // when a command started, then HUP. The jobs last 6 s; the time is in whole seconds, so at most
            // 3 means under 4.
            try sandbox.sh("rm -f \(started) channel; mkfifo channel; cat channel > /dev/null & reader=$!; "
                           + run + " > channel 2>&1 & pid=$!; n=0; "
                           + "while [ ! -e \(started) ] && [ $n -lt 200 ]; do sleep 0.05; n=$((n + 1)); done; "
                           + "[ -e \(started) ]; t0=$(date +%s); kill $pid; kill -HUP $pid 2>/dev/null || true; "
                           + "status=0; wait $pid || status=$?; [ $status -ne 0 ]; wait $reader; [ $(($(date +%s) - t0)) -le 3 ]")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("tmp")), [], shell)
        }
    }

    /// Two `git status` and the rest of a refresh run at once in a repository whose index is
    /// out of date, many times over and from several refreshes at once: none fails on
    /// `index.lock`, all read the same status, and no lock is left behind.
    func testConcurrentRefreshesTakeNoIndexLock() throws {
        var files: [String: String] = [:]
        for index in 0..<200 { files["dir\(index % 10)/file\(index).txt"] = "\(index)\n" }
        try sandbox.repository("repo", files: files)
        try sandbox.write(["repo/dir0/file0.txt": "changed\n", "repo/new.txt": "new\n"], in: ".")
        let location = remote("repo")
        let expected = try WorkspaceFiles.listing(at: location).changes.map(\.path)
        XCTAssertEqual(Set(expected), ["dir0/file0.txt", "new.txt"])
        let lock = NSLock()
        var outcomes: [String] = []
        for _ in 0..<5 {
            // A changed modification time leaves every index entry out of date for `git status`.
            try sandbox.sh("find . -path ./.git -prune -o -type f -exec touch {} +", in: "repo")
            DispatchQueue.concurrentPerform(iterations: 4) { _ in
                WorkspaceFiles.forgetRecentResults(at: location)
                let listing = outcome { try WorkspaceFiles.listing(at: location).changes.map(\.path) }
                let bar = outcome { try WorkspaceFiles.gitBar(at: location).status.branch ?? "detached" }
                lock.withLock { outcomes += [listing, bar] }
            }
        }
        XCTAssertEqual(outcomes.count, 40)
        XCTAssertFalse(outcomes.contains { $0.hasPrefix("error: ") }, "\(outcomes.filter { $0.hasPrefix("error: ") })")
        XCTAssertEqual(Set(outcomes), [String(describing: expected), "main"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("repo/.git/index.lock")))
    }

    func testBatchOutputIsSplitByItsLengths() throws {
        let output = Data("wooloo-section 0 3 0\na\nbwooloo-section 128 0 5\nfatal".utf8)
        let sections = try WorkspaceFiles.parseBatchOutput(output)
        XCTAssertEqual(sections.map(\.status), [0, 128])
        XCTAssertEqual(sections.map(\.output), [Data("a\nb".utf8), Data()])
        XCTAssertEqual(sections.map(\.errors), [Data(), Data("fatal".utf8)])
        for malformed in ["wooloo-section 0 9 0\nshort", "garbage\n", "wooloo-section 0 1", "wooloo-section 0 -1 0\n"] {
            XCTAssertThrowsError(try WorkspaceFiles.parseBatchOutput(Data(malformed.utf8)), malformed)
        }
        XCTAssertEqual(try WorkspaceFiles.parseBatchOutput(Data()).count, 0)
    }

    /// A failed SSH command is recorded with its exit status; its stderr goes to the log
    /// without credentials.
    func testFailedSSHCommandsRecordTheirStatus() throws {
        let (_, processes) = WorkspaceProcessLog.collect {
            _ = try? WorkspaceFiles.remoteOutput(machine, script: "echo partial; echo oops >&2; exit 7", label: "probe")
        }
        XCTAssertEqual(processes.map(\.label), ["probe"])
        XCTAssertEqual(processes.map(\.status), [7])
        XCTAssertEqual(processes.map(\.succeeded), [false])
        XCTAssertEqual(processes.map(\.remote), [true])
        XCTAssertEqual(WorkspaceProcessLog.summary(of: "fatal: unable to access 'https://me:s3cret@git.example/x.git/'\n"),
                       "fatal: unable to access 'https://<redacted>@git.example/x.git/'")
        XCTAssertEqual(WorkspaceProcessLog.summary(of: (1...20).map(String.init).joined(separator: "\n")),
                       (13...20).map(String.init).joined(separator: " | "))
    }

    func testRemoteSearch() throws {
        try sandbox.repository("repo", files: ["src/a.swift": "let foo = 1\n", "b.txt": "no match\n"])
        let result = try WorkspaceSearch.search(WorkspaceSearchOptions(query: "foo"), at: remote("repo"))
        XCTAssertEqual(result.files.map(\.path), ["src/a.swift"])
        XCTAssertEqual(result.matchCount, 1)
    }

    func testRemoteWorkspaceSymbolIndexerContainsSymlinksHandlesDashNamesAndReportsTruncation() async throws {
        try sandbox.write(["outside.md": "# Outside Secret\n"], in: ".")
        _ = try sandbox.repository("repo", files: [
            "-dash.md": "# Dash Heading\n",
            "App.swift": "struct RemoteApp {\n    func launch() {}\n}\n",
            "big.md": "# Oversized\n" + String(repeating: "x", count: 400) + "\n"
        ])
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.path("repo/escape.md"),
            withDestinationPath: sandbox.path("outside.md")
        )
        let location = remote("repo")

        let listing = try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceSymbolIndexer.index(paths: ["-dash.md", "escape.md", "App.swift"], at: location)
        }
        XCTAssertFalse(listing.truncated)
        let names = listing.symbols.map(\.symbol.symbol.name)
        XCTAssertTrue(names.contains("Dash Heading"), "Dash-prefixed files must be read safely, got: \(names)")
        XCTAssertTrue(names.contains("RemoteApp"), "Got: \(names)")
        XCTAssertTrue(names.contains("launch"), "Got: \(names)")
        XCTAssertFalse(names.contains("Outside Secret"), "Symlinks outside the Space must not be indexed")

        let perFileTruncated = try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceSymbolIndexer.index(paths: ["big.md"], at: location, maximumFileBytes: 128)
        }
        XCTAssertTrue(perFileTruncated.symbols.isEmpty)
        XCTAssertTrue(perFileTruncated.truncated)

        let totalTruncated = try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceSymbolIndexer.index(paths: ["-dash.md", "App.swift"], at: location, maximumTotalBytes: 24)
        }
        XCTAssertTrue(totalTruncated.truncated)
        XCTAssertEqual(totalTruncated.symbols.map(\.symbol.symbol.name), ["Dash Heading"])
    }
}

/// The Herdr command that lists SSH machines and reads their snapshots, replaced by a script
/// that logs its arguments and prints canned JSON.
final class WorkspaceHerdrCommandTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var savedCandidates: [String] = []

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        let snapshot = try JSONSerialization.data(withJSONObject: fakeSnapshot(label: "remote project"))
        try sandbox.write([
            "bin/herdr": """
                #!/bin/sh
                echo "$@" > '\(sandbox.path("herdr.log"))'
                case "$1" in
                machine) cat '\(sandbox.path("machines.json"))' ;;
                --machine) cat '\(sandbox.path("snapshot.json"))' ;;
                *) echo "unknown command" >&2; exit 2 ;;
                esac
                """,
            "machines.json": """
                [{"id": "dev", "label": "Dev box", "target": "dev@example.test", "session": "default", "enabled": true},
                 {"id": "old", "label": "Old box", "target": "old.test", "session": "default", "enabled": false}]
                """,
            "snapshot.json": String(decoding: snapshot, as: UTF8.self),
        ], in: ".")
        try sandbox.sh("chmod 755 bin/herdr")
        savedCandidates = WorkspaceFiles.herdrCandidates
        WorkspaceFiles.herdrCandidates = [sandbox.path("missing/herdr"), sandbox.path("bin/herdr")]
    }

    override func tearDown() {
        WorkspaceFiles.herdrCandidates = savedCandidates
        sandbox.tearDown()
    }

    private func loggedArguments() throws -> String {
        try sandbox.read("herdr.log", in: ".").trimmingCharacters(in: .newlines)
    }

    func testMachinesListsOnlyEnabledProfiles() throws {
        XCTAssertEqual(try WorkspaceFiles.machines().map(\.id), ["dev"])
        XCTAssertEqual(try loggedArguments(), "machine list --json")
    }

    func testAdministrationIncludesDisabledProfiles() throws {
        XCTAssertEqual(try WorkspaceFiles.machines(includeDisabled: true).map(\.id), ["dev", "old"])
    }

    func testMachineAdministrationDelegatesToHerdr() throws {
        try WorkspaceFiles.manageMachine(["add", "dev@example.test", "--remote-session", "project", "--label", "Dev box"])
        XCTAssertEqual(try loggedArguments(), "machine add dev@example.test --remote-session project --label Dev box")
        try WorkspaceFiles.manageMachine(["disable", "dev"])
        XCTAssertEqual(try loggedArguments(), "machine disable dev")
        try WorkspaceFiles.manageMachine(["rename", "dev", "--label", "Build host"])
        XCTAssertEqual(try loggedArguments(), "machine rename dev --label Build host")
        try WorkspaceFiles.manageMachine(["remove", "dev"])
        XCTAssertEqual(try loggedArguments(), "machine remove dev")
    }

    func testRemoteSnapshotAsksTheMachinesHerdr() throws {
        let machine = HerdrMachineProfile(id: "dev", label: "Dev box", target: "dev@example.test",
                                          session: "default", enabled: true)
        let snapshot = try WorkspaceFiles.remoteSnapshot(machine)
        XCTAssertEqual(snapshot.workspaces.map(\.label), ["remote project"])
        XCTAssertEqual(try loggedArguments(), "--machine dev api snapshot")
    }

    func testMissingOrFailingHerdrIsReported() throws {
        try sandbox.write(["machines.json": "not json"], in: ".")
        XCTAssertThrowsError(try WorkspaceFiles.machines())

        WorkspaceFiles.herdrCandidates = [sandbox.path("missing/herdr")]
        XCTAssertThrowsError(try WorkspaceFiles.machines()) { error in
            XCTAssertEqual(error.localizedDescription, "Herdr executable was not found")
        }
    }

    /// Processes started inside `collect` are returned with their outcome; others are not kept.
    func testProcessLogCollectsOnlyDuringTheBody() throws {
        _ = try WorkspaceFiles.machines()
        let (ids, processes) = try WorkspaceProcessLog.collect {
            let ids = try WorkspaceFiles.machines().map(\.id)
            WorkspaceFiles.herdrCandidates = [sandbox.path("missing/herdr")]
            return ids
        }
        XCTAssertEqual(ids, ["dev"])
        XCTAssertEqual(processes.map(\.label), ["herdr"])
        XCTAssertEqual(processes.map(\.succeeded), [true])
        XCTAssertEqual(processes.map(\.remote), [false])
        XCTAssertGreaterThan(processes[0].bytes, 0)
    }

    func testChangeKindsAndGitActionsHaveLabels() {
        let kinds: [WorkspaceFileChange.Kind] = [.untracked, .renamed, .modified, .added, .deleted, .conflicted]
        XCTAssertEqual(kinds.map(\.label), ["U", "R", "M", "A", "D", "!"])

        let syncs: [WorkspaceGitSync] = [.fetch, .pull, .pullRebase, .push, .forcePush, .publish(remote: "origin", branch: "main")]
        XCTAssertEqual(syncs.map(\.title), ["Fetch", "Pull", "Pull (Rebase)", "Push", "Force Push", "Publish"])
        XCTAssertEqual(syncs.map(\.icon), ["arrow.triangle.2.circlepath", "arrow.down", "arrow.down",
                                           "arrow.up", "arrow.up", "icloud.and.arrow.up"])
        XCTAssertTrue(syncs.allSatisfy { NSImage(systemSymbolName: $0.icon, accessibilityDescription: nil) != nil })

        let modes: [WorkspaceCommitMode] = [.staged, .tracked, .all, .amend]
        XCTAssertEqual(modes.map(\.title), ["Commit", "Commit Tracked", "Commit All", "Amend"])
    }
}
