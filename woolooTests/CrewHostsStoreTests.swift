import XCTest
@testable import wooloo

/// Reading and writing `wooloo-crew-hosts.json` in a common Git directory: absent when unreadable, nothing
/// created by reading, one writer at a time under the project lock, a rename in place.
final class CrewHostsStoreTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    private func common() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-hosts-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return try XCTUnwrap(realpath(url.path, nil).map { String(cString: $0) })
    }

    private func names(_ directory: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
    }

    private func place(_ role: String, on machine: String, root: String = "/home/ci/wooloo") -> (CrewHosts) throws -> CrewHosts {
        { try $0.placing(role: role, on: machine, root: root) }
    }

    func testReadingWhatIsNotThereCreatesNothingAndTakesNoLock() throws {
        let directory = try common()
        let path = directory + "/" + CrewHosts.file
        XCTAssertEqual(CrewHostsStore.read(path: path), CrewHosts())
        XCTAssertEqual(try names(directory), [], "no hosts file and no lock file")
    }

    func testAWrittenFileIsReadBackAndLeavesNoTemporary() throws {
        let directory = try common()
        let written = try CrewHostsStore.update(commonDirectory: directory, place("dev-2", on: "build-box"))
        XCTAssertEqual(CrewHostsStore.read(path: directory + "/" + CrewHosts.file), written)
        XCTAssertEqual(written.machine(of: "dev-2"), "build-box")
        XCTAssertEqual(try names(directory), [CrewHosts.file, CrewProjectLock.fileName].sorted())
        let text = try String(contentsOfFile: directory + "/" + CrewHosts.file, encoding: .utf8)
        XCTAssertEqual(text, written.encode())
    }

    func testAnUpdateThatChangesNothingWritesNothing() throws {
        let directory = try common()
        try CrewHostsStore.update(commonDirectory: directory, place("dev-2", on: "build-box"))
        let path = directory + "/" + CrewHosts.file
        // Stamp the file in the past: a rewrite would move it.
        let past = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: path)
        try CrewHostsStore.update(commonDirectory: directory, place("dev-2", on: "build-box"))
        let date = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
        XCTAssertEqual(date.timeIntervalSince1970, past.timeIntervalSince1970, accuracy: 1)
    }

    func testARefusedChangeLeavesTheFileAsItWas() throws {
        let directory = try common()
        let held = try CrewHostsStore.update(commonDirectory: directory, place("dev-2", on: "build-box"))
        let path = directory + "/" + CrewHosts.file
        let before = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertThrowsError(try CrewHostsStore.update(commonDirectory: directory, place("dev", on: "build-box"))) {
            XCTAssertEqual($0 as? CrewHosts.Failure, .machineTaken(machine: "build-box", role: "dev-2"))
        }
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), before)
        XCTAssertEqual(CrewHostsStore.read(path: path), held)
    }

    func testTakingEveryPlacementAwayRemovesTheFile() throws {
        let directory = try common()
        try CrewHostsStore.update(commonDirectory: directory, place("dev-2", on: "build-box"))
        let emptied = try CrewHostsStore.update(commonDirectory: directory) { $0.removing(machine: "build-box") }
        XCTAssertTrue(emptied.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory + "/" + CrewHosts.file), "a crew with no remote role has no file")
    }

    func testTheSendLockOfARoleGoesWithItsPlacementUnlessASendHoldsIt() throws {
        let directory = try common()
        func lockFiles() throws -> [String] { try names(directory).filter { $0.hasPrefix("wooloo-crew-send-") } }
        try CrewHostsStore.update(commonDirectory: directory) { try $0.placing(role: "dev-2", on: "build-box", root: "/srv/a").placing(role: "qa", on: "other-box", root: "/srv/a") }
        XCTAssertEqual(try lockFiles(), [], "only a send makes one")
        for role in ["dev-2", "qa"] { try CrewSendLock(commonDirectory: directory, role: role, wait: 0).release() }
        XCTAssertEqual(try lockFiles().count, 2)
        // A role that moves keeps its lock.
        try CrewHostsStore.update(commonDirectory: directory) { try $0.removing(machine: "build-box").placing(role: "dev-2", on: "third-box", root: "/srv/a") }
        XCTAssertEqual(try lockFiles().count, 2)
        try CrewHostsStore.update(commonDirectory: directory) { $0.removing(role: "dev-2") }
        XCTAssertEqual(try lockFiles(), ["wooloo-crew-send-qa.lock"])
        // A message that a Revoke still has to tell of keeps the file for ten minutes.
        let now = UInt64(Date().timeIntervalSince1970)
        for (at, kept) in [(now, true), (now - 601, false)] {
            try CrewHostsStore.update(commonDirectory: directory) { try $0.placing(role: "dev-2", on: "third-box", root: "/srv/a") }
            let left = try CrewSendLock(commonDirectory: directory, role: "dev-2", wait: 0)
            try left.write([.init(id: "00000001", machine: "third-box", terminal: "third-box/t1", at: at)])
            left.release()
            try CrewHostsStore.update(commonDirectory: directory) { $0.removing(role: "dev-2") }
            XCTAssertEqual(try lockFiles().contains("wooloo-crew-send-dev-2.lock"), kept)
        }
        let send = try CrewSendLock(commonDirectory: directory, role: "qa", wait: 0)
        defer { send.release() }
        let started = Date()
        try CrewHostsStore.update(commonDirectory: directory) { $0.removing(role: "qa") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "a save waits for no send")
        XCTAssertEqual(try lockFiles(), ["wooloo-crew-send-qa.lock"], "it is held: it stays")
    }

    func testAHubWithNoPlacementIsKeptSinceItIsAChoice() throws {
        let directory = try common()
        try CrewHostsStore.update(commonDirectory: directory) { var next = $0; next.hub = "lead"; return next }
        XCTAssertEqual(CrewHostsStore.read(path: directory + "/" + CrewHosts.file).hub, "lead")
    }

    // MARK: Unreadable counts as absent

    func testAFileThatCannotBeReadIsAbsent() throws {
        let directory = try common()
        let path = directory + "/" + CrewHosts.file
        for text in ["", "garbage", #"{"format":2,"machines":{}}"#, #"{"format":1,"machines":{"box":{"role":"dev","root":"x"}}}"#] {
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            XCTAssertEqual(CrewHostsStore.read(path: path), CrewHosts(), text)
        }
    }

    func testAFileOverTheLimitIsAbsent() throws {
        let directory = try common()
        let path = directory + "/" + CrewHosts.file
        let big = #"{"format":1,"machines":{}}"# + String(repeating: " ", count: CrewHosts.maxFile)
        try big.write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewHostsStore.read(path: path), CrewHosts())
    }

    func testALinkOrADirectoryInItsPlaceIsAbsentAndNotFollowed() throws {
        let directory = try common()
        let path = directory + "/" + CrewHosts.file
        let real = directory + "/real.json"
        try CrewHosts().placing(role: "dev", on: "box", root: "/x").encode().write(toFile: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: real)
        XCTAssertEqual(CrewHostsStore.read(path: path), CrewHosts())
        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        XCTAssertEqual(CrewHostsStore.read(path: path), CrewHosts())
    }

    /// What may start a role needs to know where the file would be: without that, nothing says that there is none.
    func testAProjectWhoseGitDoesNotAnswerIsNotOneWithoutTheFile() throws {
        let directory = try common()
        func host(_ git: @escaping @Sendable () throws -> String) -> CrewBoardHost {
            CrewBoardHost(validate: { _, _, _ in .failure(CrewBoardReader.Failure("unused")) }, git: { _, _ in try git() },
                          parseManifest: { _, _ in .failure(CrewBoardReader.Failure("unused")) })
        }
        XCTAssertEqual(try CrewHostsStore.readable(root: "/x", host: host { directory }), CrewHosts())
        XCTAssertThrowsError(try CrewHostsStore.readable(root: "/x", host: host { throw CrewBoardReader.Failure("not a git repository") })) {
            XCTAssertEqual($0.localizedDescription, "Git did not say where the project keeps wooloo-crew-hosts.json, so wooloo doesn't know which roles run on "
                + "other machines: not a git repository")
        }
    }

    func testAnUpdateOverSomethingThatIsNotAFileIsRefused() throws {
        let directory = try common()
        let path = directory + "/" + CrewHosts.file
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        XCTAssertThrowsError(try CrewHostsStore.update(commonDirectory: directory, place("dev", on: "box")))
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    /// A machine in a file we cannot read may still hold access to the hub's terminal (`afar`), and Revoke's warnings
    /// depend on knowing it: an update refuses to write over it, and the file stays as it was, byte for byte.
    func testAnUpdateRefusesToWriteOverAFileItCouldNotRead() throws {
        let directory = try common()
        let path = directory + "/" + CrewHosts.file
        let big = #"{"format":1,"machines":{}}"# + String(repeating: " ", count: CrewHosts.maxFile)
        for text in ["garbage", "", #"{"format":2,"machines":{"box":{"role":"dev","root":"/x"}}}"#,
                     #"{"format":1,"machines":{"box":{"role":"dev","root":"x"}}}"#, big] {
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try CrewHostsStore.update(commonDirectory: directory, place("dev", on: "box", root: "/x")), text) {
                XCTAssertEqual(($0 as? CrewPlanSessions.WriteFailure)?.message,
                               "wooloo-crew-hosts.json cannot be read. \(CrewHostsStore.Unreadable.advice)")
            }
            XCTAssertEqual(FileManager.default.contents(atPath: path), Data(text.utf8), "the file is unchanged")
            XCTAssertEqual(CrewHostsStore.read(path: path), CrewHosts(), "reading still counts it as absent")
        }
        XCTAssertEqual(try names(directory), [CrewHosts.file, CrewProjectLock.fileName].sorted(), "no temporary left")
    }

    func testRemovingEverythingFromAnUnreadableFileIsRefusedToo() throws {
        let directory = try common()
        let path = directory + "/" + CrewHosts.file
        try "garbage".write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CrewHostsStore.update(commonDirectory: directory) { $0.removing(machine: "box") })
        XCTAssertEqual(FileManager.default.contents(atPath: path), Data("garbage".utf8), "it is not removed either")
    }

    func testALinkInItsPlaceIsRefusedAndNotFollowed() throws {
        let directory = try common()
        let path = directory + "/" + CrewHosts.file
        let real = directory + "/real.json"
        try "kept".write(toFile: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: real)
        XCTAssertThrowsError(try CrewHostsStore.update(commonDirectory: directory, place("dev", on: "box")))
        XCTAssertEqual(try String(contentsOfFile: real, encoding: .utf8), "kept")
    }

    // MARK: The project lock

    func testAnotherCommandHoldingTheProjectLockMakesAnUpdateWaitAndGiveUp() throws {
        let directory = try common()
        let lock = try CrewProjectLock(commonDirectory: directory)
        defer { lock.release() }
        XCTAssertThrowsError(try CrewHostsStore.update(commonDirectory: directory, wait: 0.3, place("dev", on: "box"))) {
            XCTAssertEqual($0 as? CrewSaveError, .busy)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory + "/" + CrewHosts.file))
        lock.release()
        XCTAssertNoThrow(try CrewHostsStore.update(commonDirectory: directory, wait: 0.3, place("dev", on: "box")))
    }

    func testTheLockIsReleasedAfterARefusedChange() throws {
        let directory = try common()
        XCTAssertThrowsError(try CrewHostsStore.update(commonDirectory: directory, place("dev", on: "bad name")))
        XCTAssertNoThrow(try CrewProjectLock(commonDirectory: directory, wait: 0.3))
    }

    // MARK: The lock of a Revoke

    func testTheLockOfARevokeIsSeenWhileItIsHeldAndLookingMakesNoFile() throws {
        let directory = try common(), path = directory + "/" + CrewRevokeLock.fileName
        XCTAssertFalse(CrewRevokeLock.isTaken(in: directory))
        XCTAssertEqual(try names(directory), [])
        let lock = try XCTUnwrap(CrewRevokeLock.take(in: directory))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
        XCTAssertTrue(CrewRevokeLock.isTaken(in: directory))
        XCTAssertTrue(CrewRevokeLock.isTaken(in: directory), "looking takes it from nobody")
        XCTAssertNil(CrewRevokeLock.take(in: directory), "another Revoke goes on without it")
        lock.release()
        XCTAssertFalse(CrewRevokeLock.isTaken(in: directory), "the file stays, and says nothing")
        XCTAssertNotNil(CrewRevokeLock.take(in: directory))
    }

    func testALinkInThePlaceOfTheLockOfARevokeIsNotFollowedAndStopsNoStart() throws {
        let directory = try common(), elsewhere = try common() + "/target"
        try FileManager.default.createSymbolicLink(atPath: directory + "/" + CrewRevokeLock.fileName, withDestinationPath: elsewhere)
        XCTAssertNil(CrewRevokeLock.take(in: directory))
        XCTAssertFalse(CrewRevokeLock.isTaken(in: directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: elsewhere))
    }

    // MARK: The hub's role, from a closed terminal

    /// What a closed terminal says is its crew and the folder core started it in: the hosts file then says whether that role was the hub.
    func testTheHubRoleOfAClosedTerminalComesFromItsOwnProjectsFiles() throws {
        let repo = try common(), worktree = try common() + "/dev", git = CrewRoot.processGit
        _ = try git(repo, ["init", "-q"])
        _ = try git(repo, ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "one"])
        _ = try git(repo, ["worktree", "add", "-q", "--detach", worktree])
        try FileManager.default.createDirectory(atPath: repo + "/.herdr", withIntermediateDirectories: true)
        let manifest = "version = 1\nstart_message = \"Hello.\"\n\n[workspace]\nlabel = \"wt\"\n\n[board]\ntab = \"wt-status\"\nwriter = \"lead\"\n"
            + ["lead", "two", "dev"].map { "\n[[roles]]\nname = \"\($0)\"\nprompt = \"\($0).\"\n" }.joined()
        try manifest.write(toFile: repo + "/" + CrewManifest.file, atomically: true, encoding: .utf8)
        let crew = CrewRoot.crewID(root: repo), file = repo + "/.git/" + CrewHosts.file
        func role(_ directory: String, crew id: String? = nil) -> String? {
            CrewPlanner.hubRoleOfPlacedCrew(id ?? crew, startedIn: directory)
        }
        XCTAssertNil(role(repo), "no role on a machine: nothing to look for")

        try CrewHosts().placing(role: "dev", on: "build-box", root: "/home/ci/wooloo").encode().write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(role(repo), "lead", "the board's writer")
        XCTAssertEqual(role(repo + "/.herdr"), "lead")
        XCTAssertEqual(role(worktree), "lead", "a role with a checkout of its own")
        XCTAssertNil(role(repo, crew: "crew-9999"), "another project's terminal, started here")
        XCTAssertEqual(role(repo + "/gone/since"), "lead", "a folder that was removed is still one of the project's")
        for elsewhere in ["/", "relative", "", repo + "-other", repo + "/../nowhere"] { XCTAssertNil(role(elsewhere), elsewhere) }
        // A worktree whose files say where the rest is in a relative way, as Git can write them, and one that says nothing usable.
        let own = try String(contentsOfFile: worktree + "/.git", encoding: .utf8)
        let name = try XCTUnwrap(own.split(separator: "/").last).trimmingCharacters(in: .whitespacesAndNewlines)
        try FileManager.default.createDirectory(atPath: repo + "/inside", withIntermediateDirectories: true)
        try "gitdir: ../.git/worktrees/\(name)\n".write(toFile: repo + "/inside/.git", atomically: true, encoding: .utf8)
        XCTAssertEqual(role(repo + "/inside"), "lead")
        for text in ["", "nonsense", "gitdir: /gone", "gitdir:"] {
            try text.write(toFile: repo + "/inside/.git", atomically: true, encoding: .utf8)
            XCTAssertNil(role(repo + "/inside"), text)
        }

        try CrewHosts(hub: "two").placing(role: "dev", on: "build-box", root: "/home/ci/wooloo").encode().write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(role(repo), "two")
        try "{".write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertNil(role(repo), "a file that cannot be read says nothing")
        try CrewHosts().placing(role: "dev", on: "build-box", root: "/home/ci/wooloo").encode().write(toFile: file, atomically: true, encoding: .utf8)
        try "nonsense".write(toFile: repo + "/" + CrewManifest.file, atomically: true, encoding: .utf8)
        XCTAssertNil(role(repo), "nor does a manifest")
    }
}
