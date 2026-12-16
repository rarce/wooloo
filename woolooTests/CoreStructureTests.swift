import XCTest
@testable import wooloo

/// wooloo's arrangement of herdr-core terminals: the `wooloo` document, reconciliation with the
/// terminals Core reports, pane trees and their layout.
final class CoreStructureTests: XCTestCase {
    func testCrewSymbolsRecognizePresetRolesAndExtraInstances() {
        let roles = ["lead", "reviewer", "dev", "designer", "research", "custom"]
        XCTAssertEqual(Set(roles.map { CrewRoleSymbol.name(for: $0) }).count, roles.count)
        XCTAssertEqual(CrewRoleSymbol.name(for: "my-project-dev-a-2"), CrewRoleSymbol.name(for: "developer"))
        XCTAssertEqual(CrewRoleSymbol.name(for: "my-project-research-b"), CrewRoleSymbol.name(for: "research"))
        XCTAssertEqual(CrewRoleSymbol.name(for: "my-project-leader"), CrewRoleSymbol.name(for: "lead"))
    }

    func testCrewRuntimeKeepsLaunchedVersionsExecutableAcrossBundleMovesAndUpdates() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        let bundled = temp.appendingPathComponent("Original Helper")
        let moved = temp.appendingPathComponent("Moved Helper")
        let support = temp.appendingPathComponent("Application Support")
        func write(_ value: String, to file: URL) throws {
            try Data("#!/bin/sh\necho \(value)\n".utf8).write(to: file)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try write("first", to: bundled)
        let first = try CrewRuntime.executable(from: bundled, in: support)
        try fm.moveItem(at: bundled, to: moved)
        XCTAssertEqual(try CrewRuntime.executable(from: moved, in: support), first)
        try write("second", to: moved)
        let second = try CrewRuntime.executable(from: moved, in: support)
        try fm.removeItem(at: moved)
        for (path, expected) in [(first, "first"), (second, "second")] {
            let data = try WorkspaceFiles.run(path.path, [], environment: ["PATH": "/nonexistent"], limit: 1024, timeout: 5)
            XCTAssertEqual(String(decoding: data, as: UTF8.self), expected + "\n")
        }
    }

    @MainActor
    func testSkillReviewShowsBothRemovedAndAddedLines() {
        let copy = CrewReply.Skill(existing: "same\ncustom\nend", template: "same\nupdated\nend", revision: "test")
        XCTAssertEqual(CrewSpaceView.skillDiff(copy), "  same\n- custom\n+ updated\n  end")
    }

    @MainActor
    func testSkillDiffLinesCarryTheirKindForColouring() {
        let copy = CrewReply.Skill(existing: "same\ncustom\nend", template: "same\nupdated\nend", revision: "test")
        XCTAssertEqual(CrewSpaceView.skillDiffLines(copy).map(\.kind), [.unchanged, .removed, .added, .unchanged])
        XCTAssertEqual(CrewSpaceView.skillDiffLines(copy).map(\.text), ["  same", "- custom", "+ updated", "  end"])
        let new = CrewReply.Skill(existing: nil, template: "a\nb", revision: "test")
        XCTAssertEqual(CrewSpaceView.skillDiffLines(new).map(\.text), ["a", "b"], "A new skill is shown as it is")
        XCTAssertEqual(CrewSpaceView.skillDiff(new), "a\nb")
    }

    private typealias Node = CoreStructure.Node

    private func terminal(_ address: String, space: String? = nil, state: String = "live") -> CoreTerminal {
        CoreTerminal(address: address, labels: space.map { [CoreStructure.spaceLabel: $0] } ?? [:], state: state)
    }

    @MainActor
    func testCrewColdCoverageRevalidatesAndWarmContinuousReturnDoesNot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func reply(_ path: String = "first.json") throws -> CrewReply {
            let payload: [String: Any] = ["version": 1, "root": root.path, "crew": "fixture",
                "supported": true, "roles": [], "warnings": [], "instances": [], "actions": [],
                "board": ["state": "missing", "watchPath": root.appendingPathComponent(path).path]]
            return try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let model = CrewBoardModel()
        defer { model.stop() }
        let identity = ["local", "A", root.path]
        var boards = 0
        var inspections = 0
        let first = try reply()
        model.start(identity: identity) { boards += 1; return first }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(boards, 2, "Cold SinceNow coverage needs exactly one revalidation")
        _ = try await model.inspect(identity: identity) { inspections += 1; return first }
        XCTAssertEqual(inspections, 1, "Board has already installed continuous coverage")
        model.start(identity: ["local", "B", root.path]) { boards += 1; return first }
        model.start(identity: identity) { boards += 1; return first }
        _ = try await model.inspect(identity: identity) { inspections += 1; return first }
        XCTAssertEqual(boards, 2)
        XCTAssertEqual(inspections, 1)
        let changed = try reply("second.json")
        model.start(identity: identity) { boards += 1; return changed }
        model.refresh()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(boards, 4, "Changing watchPath, even within the same directory, revalidates once")
    }

    @MainActor
    func testCrewReturningAcrossDistinctRootsKeepsContinuousCoverage() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let a = parent.appendingPathComponent("A"), b = parent.appendingPathComponent("B")
        let linked = a.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        func reply(_ root: URL) throws -> CrewReply {
            try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject:
                ["version": 1, "root": root.path, "crew": root.lastPathComponent, "supported": true,
                 "roles": [], "warnings": [], "instances": [], "actions": [], "board": ["state": "noManifest"]]))
        }
        let model = CrewBoardModel()
        defer { model.stop() }
        let first = try reply(a), second = try reply(b)
        var readsA = 0, readsB = 0
        model.start(identity: ["local", "A", a.path]) { readsA += 1; return first }
        try await Task.sleep(for: .milliseconds(250))
        model.start(identity: ["local", "B", b.path]) { readsB += 1; return second }
        try await Task.sleep(for: .milliseconds(250))
        model.start(identity: ["local", "A", a.path]) { readsA += 1; return first }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(readsA, 2)
        XCTAssertEqual(readsB, 2)
        XCTAssertEqual(model.crew, "A")
        model.start(identity: ["local", "linked", linked.path]) { readsA += 1; return first }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(readsA, 3, "A newly resolved worktree uses continuous canonical coverage without a revalidation")
        model.start(identity: ["local", "A", a.path]) { readsA += 1; return first }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(readsA, 3)
        model.stop()
        model.start(identity: ["local", "A", a.path]) { readsA += 1; return first }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(readsA, 5, "Stopped coverage requires a fresh read and one revalidation")
    }

    @MainActor
    func testCrewVisibleRosterAndBoardBurstLaunchesNeitherOperation() async throws {
        let model = CrewBoardModel()
        defer { model.stop() }
        var boards = 0
        var inspections = 0
        for index in 0..<4 {
            let identity = ["local", "\(index)", "/private/tmp/crew-burst-\(index)"]
            model.start(identity: identity) {
                boards += 1
                throw CancellationError()
            }
            let roster = Task {
                try await model.inspect(identity: identity) {
                    inspections += 1
                    throw CancellationError()
                }
            }
            try await Task.sleep(for: .milliseconds(10))
            roster.cancel()
            _ = try? await roster.value
        }
        model.stop()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(boards, 0)
        XCTAssertEqual(inspections, 0)
    }

    @MainActor
    func testCrewInspectColdCoverageClosesManifestRace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = CrewBoardModel()
        defer { model.stop() }
        var calls = 0
        let reply = try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject:
            ["version": 1, "root": root.path, "crew": "fixture", "supported": true, "roles": [],
             "warnings": [], "instances": [], "actions": []]))
        let inspected = try await model.inspect(identity: ["local", "A", root.path]) {
            calls += 1
            if calls == 1 {
                let directory = root.appendingPathComponent(".herdr")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try "version = 1".write(to: directory.appendingPathComponent("crew.toml"), atomically: true, encoding: .utf8)
                return reply
            }
            return try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject:
                ["version": 1, "root": root.path, "crew": "after-manifest", "supported": true, "roles": [],
                 "warnings": [], "instances": [], "actions": []]))
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(inspected.crew, "after-manifest", "The manifest created before SinceNow coverage must be observed")
    }

    @MainActor
    func testCrewBoardWatchesAtomicReplacementsAndKeepsLastValidRead() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("tasks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await BlockingWork.run { try WorkspaceFiles.run("/usr/bin/git", ["-C", root.path, "init", "-q"], limit: 4096) }
        let configuration = root.appendingPathComponent(".herdr")
        try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)
        let manifest = configuration.appendingPathComponent("crew.toml")
        let definition = """
        version=1
        [workspace]
        label="fixture"
        [board]
        writer="lead"
        tab="status"
        file="tasks/current.json"
        [[roles]]
        name="lead"
        prompt="Coordinate."
        """
        let board = folder.appendingPathComponent("current.json")
        let content = #"{"version":1,"updatedAt":"2026-10-01T12:00:00Z","updatedBy":"lead","sessions":[{"role":"lead","state":"working","now":"Review","next":["Ship"]}],"owner":{"urgent":["Approve"],"beforeMain":[],"optional":[]},"recent":[]}"#
        let model = CrewBoardModel()
        defer { model.stop() }
        let backend = CoreSessionBackend(target: .local(hc: "/unused", session: "board-test"))
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/herdr-crew")
        func wait(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(15)
            while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(condition(), model.message ?? "Timed out waiting for board")
        }
        model.start { try await backend.crew(.board, root: root.path, space: "fixture", helper: helper) }
        try await wait { model.board?.state == .noManifest }
        try FileManager.default.createDirectory(at: board, withIntermediateDirectories: false)
        try definition.write(to: manifest, atomically: true, encoding: .utf8)
        try await wait { model.message?.contains("must be a regular file") == true }
        try FileManager.default.removeItem(at: board)
        try await wait { model.board?.state == .missing }
        try content.write(to: board, atomically: true, encoding: .utf8)
        try await wait { model.board?.content?.sessions.first?.now == "Review" }
        XCTAssertEqual(model.board?.content?.owner.urgent, ["Approve"])
        let timestamp = model.lastRead
        try content.replacingOccurrences(of: #""updatedBy":"lead""#, with: #""updatedBy":"other""#)
            .write(to: board, atomically: true, encoding: .utf8)
        try await wait { model.message?.contains("updatedBy") == true }
        XCTAssertEqual(model.lastRead, timestamp)
        XCTAssertEqual(model.board?.content?.sessions.first?.now, "Review")
        try Data(repeating: 32, count: 4 * 1024 * 1024 + 1).write(to: board, options: .atomic)
        try await wait { model.message?.contains("4 MiB") == true }
        XCTAssertEqual(model.lastRead, timestamp)
        try "{".write(to: board, atomically: true, encoding: .utf8)
        try await wait { model.message?.contains("line") == true }
        try content.replacingOccurrences(of: "Review", with: "Finished").write(to: board, atomically: true, encoding: .utf8)
        try await wait { model.message == nil && model.board?.content?.sessions.first?.now == "Finished" }
        if try folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == false {
            try FileManager.default.removeItem(at: board)
            let mixedCase = folder.appendingPathComponent("Current.json")
            try content.write(to: mixedCase, atomically: true, encoding: .utf8)
            try await wait { model.board?.content?.sessions.first?.now == "Review" }
            try content.replacingOccurrences(of: "Review", with: "Replaced").write(to: mixedCase, atomically: true, encoding: .utf8)
            try await wait { model.board?.content?.sessions.first?.now == "Replaced" }
        }
        try (definition + "\n[memory]\nmode='wiki'\n").write(to: manifest, atomically: true, encoding: .utf8)
        try await wait { model.board?.state == .wiki }
        XCTAssertNil(model.lastRead)
    }

    @MainActor
    func testSwitchingCrewBoardsDiscardsAnOlderRead() async throws {
        func reply(_ crew: String) throws -> CrewReply {
            let payload: [String: Any] = ["version": 1, "root": NSTemporaryDirectory(), "crew": crew,
                                          "supported": true, "roles": [], "warnings": [], "instances": [], "actions": [],
                                          "board": ["state": "noManifest"]]
            return try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let old = try reply("first"), new = try reply("second")
        let model = CrewBoardModel()
        defer { model.stop() }
        var delayed: CheckedContinuation<CrewReply, Never>?
        let started = expectation(description: "First space read started")
        model.start {
            await withCheckedContinuation { delayed = $0; started.fulfill() }
        }
        await fulfillment(of: [started], timeout: 2)
        model.start { new }
        delayed?.resume(returning: old)
        for _ in 0..<50 where model.crew != "second" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.crew, "second")
    }

    private let arranged = CoreStructure(spaces: [
        .init(id: "s1", name: "api", folder: "/src/api", tabs: [
            .init(id: "a", name: "server", root: .split(.right, ratio: 0.5, first: .terminal("t1"), second: .terminal("t2"))),
            .init(id: "b", name: nil, root: .terminal("t3")),
        ]),
        .init(id: "s2", name: "docs", folder: nil, tabs: [.init(id: "c", name: nil, root: .terminal("t4"))]),
    ])

    func testRootTerminalForegroundDirectoryUpdatesAutomaticSpaceNameAndExplorer() throws {
        let data = Data(#"{"address":"t1","cwd":"/start","foreground":{"cwd":"/src/project"}}"#.utf8)
        let root = try JSONDecoder().decode(CoreTerminal.self, from: data)
        var structure = arranged
        structure.spaces[0].automaticName = true
        func snapshot() -> HerdrSnapshot {
            CoreSessionBackend.snapshot(of: structure, terminals: [root, terminal("t2")], core: nil)
        }
        XCTAssertEqual(snapshot().workspaces.first?.label, "project")
        XCTAssertEqual(WorkspaceFiles.location(snapshot: snapshot(), workspaceID: "s1",
                                              session: "test", machine: nil)?.root, "/src/project")
        structure.spaces[0].automaticName = false
        XCTAssertEqual(snapshot().workspaces.first?.label, "api")
    }

    private func automaticSpaceName(_ terminal: CoreTerminal, folders: CoreFolders = .local) -> String? {
        let structure = CoreStructure(spaces: [.init(id: "s1", name: "x", folder: nil, automaticName: true,
                                                     tabs: [.init(id: "a", name: nil, root: .terminal(terminal.address))])])
        return CoreSessionBackend.snapshot(of: structure, terminals: [terminal], core: nil, folders: folders)
            .workspaces.first?.label
    }

    func testAutomaticSpaceNameUsesTheCheckoutTop() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let checkout = root.appendingPathComponent("feature")
        try FileManager.default.createDirectory(at: checkout.appendingPathComponent("src/deep"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let terminal = CoreTerminal(address: "t1", cwd: checkout.path + "/src/deep")
        XCTAssertEqual(automaticSpaceName(terminal), "deep")
        // A worktree's `.git` is a file.
        try Data("gitdir: /elsewhere\n".utf8).write(to: checkout.appendingPathComponent(".git"))
        XCTAssertEqual(automaticSpaceName(terminal), "feature")
    }

    func testAnSSHMachinesCheckoutTopArrivesLater() async throws {
        let sandbox = try WorkspaceGitSandbox()
        let previousSSH = WorkspaceFiles.sshExecutable
        defer {
            WorkspaceFiles.sshExecutable = previousSSH
            sandbox.tearDown()
        }
        let repository = try sandbox.repository("repo", files: ["sub/a.txt": "one\n"])
        try sandbox.write(["bin/ssh": """
            #!/bin/sh
            for command; do :; done
            exec /bin/sh -c "$command"
            """], in: ".")
        try sandbox.sh("chmod 755 bin/ssh")
        WorkspaceFiles.sshExecutable = sandbox.path("bin/ssh")
        let folders = CoreFolders.remote(HerdrMachineProfile(id: "dev", label: "Dev", target: "host.test",
                                                             session: "default", enabled: true))
        let folder = repository.root + "/sub"
        XCTAssertNil(folders.top(folder), "Nothing is known before the machine answers")
        for _ in 0..<500 where folders.version() == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(folders.top(folder), repository.root)
        XCTAssertNotNil(folders.home())
    }

    func testAutomaticSpaceNameIsTildeAtHome() {
        let folders = CoreFolders(home: { "/Users/me" }, top: { _ in nil })
        XCTAssertEqual(automaticSpaceName(CoreTerminal(address: "t1", cwd: "/Users/me"), folders: folders), "~")
        XCTAssertEqual(automaticSpaceName(CoreTerminal(address: "t1", cwd: ""), folders: folders), "~")
        XCTAssertEqual(automaticSpaceName(CoreTerminal(address: "box/t1", cwd: "/Users/me"), folders: folders), "me",
                       "This machine's home says nothing about another's")
    }

    func testFolderNameMatchesHerdr() {
        let cases = [("/home/can", "~"), ("/home/can/", "~"), ("/Users/can/Projects/herdr", "herdr"), ("/", "/"),
                     ("", "~"), (#"C:\Users\can\src\api"#, "api"), (#"\\?\C:\Users\can\src\api\"#, "api"),
                     ("C:/Users/can/src/web", "web")]
        for (path, name) in cases {
            XCTAssertEqual(CoreNaming.folderName(path, home: "/home/can"), name, path)
        }
        XCTAssertEqual(CoreNaming.folderName("/", home: nil), "/")
    }

    func testUnnamedTabLabelMatchesHerdrTabBar() throws {
        func terminal(_ argv: [String], app: String? = nil, title: String? = nil, address: String = "t1") -> CoreTerminal {
            CoreTerminal(address: address, argv: argv,
                         status: app.map { CoreStatus(state: "working", app: $0, msg: nil, title: nil) }, title: title)
        }
        func label(_ terminals: CoreTerminal..., name: String? = nil) -> String {
            CoreNaming.tabLabel(name: name, terminals: terminals)
        }
        XCTAssertEqual(label(terminal(["/bin/zsh"], title: "Working hard")), "zsh", "Only agents show titles")
        XCTAssertEqual(label(terminal(["-zsh"])), "zsh")
        XCTAssertEqual(label(terminal([])), "Shell")
        XCTAssertEqual(label(terminal(["vi", "x"])), "Vim")
        XCTAssertEqual(label(terminal(["mytool"])), "mytool")
        XCTAssertEqual(label(terminal(["node", "/x/node_modules/.bin/vite", "dev"])), "Vite")
        XCTAssertEqual(label(terminal(["python3", "-m", "http.server"])), "Python")
        XCTAssertEqual(label(terminal(["/bin/zsh", "-lic", "\"$@\"; exec \"$0\" -li", "/bin/zsh", "cursor-agent"])),
                       "Cursor")
        func claude(_ title: String?) -> CoreTerminal { terminal(["claude"], app: "claude-code", title: title) }
        XCTAssertEqual(label(claude("✳ Fix the login")), "Fix the login")
        XCTAssertEqual(label(claude("[ ! ] Review changes")), "Review changes")
        for dull in [nil, "✳ Claude Code", "claude", "~/src/app", "me@host: ~"] {
            XCTAssertEqual(label(claude(dull)), "Claude Code", dull ?? "no title")
        }
        XCTAssertEqual(label(claude("Plan"), name: "server"), "server")
        XCTAssertEqual(label(claude("Plan"), name: "Claude Code"), "Plan")
        XCTAssertEqual(label(terminal(["x"], app: "newagent")), "newagent")
        XCTAssertEqual(label(terminal(["zsh"]), terminal(["claude"], app: "claude", title: "Plan", address: "t2")),
                       "Plan", "An agent's pane leads")
        XCTAssertEqual(label(), "Terminal")
        let data = Data(#"{"address":"t1","argv":["/bin/zsh"],"foreground":{"argv":["nvim"]}}"#.utf8)
        let running = try JSONDecoder().decode(CoreTerminal.self, from: data)
        XCTAssertEqual(label(running), "Neovim")
        XCTAssertEqual(CoreNaming.shownTitle("π ⠋ working"), "π working")
        XCTAssertEqual(CoreNaming.shownTitle("✓ build"), "✓ build")
    }

    func testLegacyNameMatchingTheFolderSurvivesADirectoryChange() throws {
        var saved = arranged.encoded(over: nil)
        var spaces = try XCTUnwrap(saved["spaces"] as? [[String: Any]])
        spaces[0].removeValue(forKey: "automaticName")
        saved["spaces"] = spaces
        let decoded = try XCTUnwrap(CoreStructure.decode(saved))
        let terminal = CoreTerminal(address: "t1", cwd: "/src/other")
        let snapshot = CoreSessionBackend.snapshot(of: decoded, terminals: [terminal], core: nil)
        XCTAssertEqual(snapshot.workspaces.first?.label, "api")
    }

    func testCrewClaimSurvivesRestartAndPreservesManualMoves() throws {
        let crew = "crew-project"
        let role = CoreTerminal(address: "t5", labels: ["crew.core": "instance", "herdr.space": crew])
        let live = [terminal("t1"), terminal("t4"), role]
        var layout = arranged.reconciled(with: live)
        layout.spaces[1].folder = layout.spaces[0].folder
        XCTAssertEqual(layout.spaces[try XCTUnwrap(layout.space(of: "t5"))].id, CoreStructure.unfiledID)
        try layout.claimCrew(crew, in: "s2", terminals: live)
        XCTAssertThrowsError(try layout.claimCrew(crew, in: "s1", terminals: live))
        let saved = try XCTUnwrap(CoreStructure.decode(layout.encoded(over: nil)))
        let newRole = CoreTerminal(address: "t6", labels: ["crew.core": "second", "herdr.space": crew])
        layout = saved.reconciled(with: live + [newRole])
        XCTAssertEqual(layout.spaces[try XCTUnwrap(layout.space(of: "t6"))].id, "s2")
        let moved = layout.spaces[1].tabs.removeLast()
        layout.spaces[0].tabs.append(moved)
        let afterMove = layout.reconciled(with: live + [newRole])
        XCTAssertEqual(afterMove.spaces[try XCTUnwrap(afterMove.space(of: "t6"))].id, "s1")
        XCTAssertEqual(afterMove.spaces.flatMap(\.tabs).flatMap(\.root.terminals).filter { $0 == "t6" }.count, 1)
    }

    func testCrewTerminalsAreFiledByTheirProjectWhereverTheirLabelSaysTheyAre() throws {
        let labels = ["crew.core": "instance", "crew.project": "crew-project", "herdr.space": "s1"]
        let role = CoreTerminal(address: "t5", labels: labels)
        XCTAssertEqual(role.crewID, "crew-project")
        var layout = arranged
        try layout.claimCrew("crew-project", in: "s2", terminals: [])
        let result = layout.reconciled(with: [terminal("t1"), terminal("t4"), role])
        XCTAssertEqual(result.spaces[try XCTUnwrap(result.space(of: "t5"))].id, "s2")
    }

    func testIncomingCrewRetainsSpaceWhenItsLastSavedTerminalExits() throws {
        var layout = arranged
        try layout.claimCrew("crew-project", in: "s2", terminals: [])
        let member = CoreTerminal(address: "t6", labels: ["crew.core": "instance", "herdr.space": "crew-project"])
        let live = [terminal("t1"), member]
        let recovered = layout.reconciled(with: live, app: appDocument)
        let saved = try XCTUnwrap(CoreStructure.decode(recovered.encoded(over: nil)))
        XCTAssertEqual(saved.crewSpaces["crew-project"], "s2")
        XCTAssertEqual(saved.spaces[try XCTUnwrap(saved.space(of: "t6"))].id, "s2")
    }

    func testUnfiledClaimOnlyRetainsCrewMembersAcrossAppPlacement() throws {
        let member = CoreTerminal(address: "t5", labels: ["crew.core": "instance", "herdr.space": "crew-project"])
        let other = CoreTerminal(address: "t6", labels: ["herdr.space": "s2"])
        let live = [member, other]
        var layout = CoreStructure().reconciled(with: live)
        try layout.claimCrew("crew-project", in: CoreStructure.unfiledID, terminals: live)
        CoreSessionBackend.leaveOutAppTerminalsInUnfiled(&layout, terminals: live)
        XCTAssertEqual(layout.terminals, ["t5"])
        let recovered = layout.reconciled(with: live, app: appDocument)
        XCTAssertEqual(recovered.spaces[try XCTUnwrap(recovered.space(of: "t6"))].id, "app:s2")
        XCTAssertEqual(recovered.spaces[try XCTUnwrap(recovered.space(of: "t5"))].id, CoreStructure.unfiledID)
    }

    func testEmptyUnfiledClaimSurvivesUntilFirstCrewTerminalArrives() throws {
        let other = CoreTerminal(address: "t6", labels: ["herdr.space": "s2"])
        var layout = CoreStructure().reconciled(with: [other])
        try layout.claimCrew("crew-project", in: CoreStructure.unfiledID, terminals: [other])
        CoreSessionBackend.leaveOutAppTerminalsInUnfiled(&layout, terminals: [other])
        let saved = try XCTUnwrap(CoreStructure.decode(layout.encoded(over: nil)))
        var competing = saved.reconciled(with: [other], app: appDocument)
        XCTAssertEqual(competing.spaces[try XCTUnwrap(competing.space(of: "t6"))].id, "app:s2")
        competing.removeEmptySpaces()
        try competing.claimCrew("different-project", in: "app:s2", terminals: [other])
        XCTAssertThrowsError(try competing.claimCrew("crew-project", in: "app:s2", terminals: [other]))
        let member = CoreTerminal(address: "t5", labels: ["crew.core": "instance", "herdr.space": "crew-project"])
        let recovered = competing.reconciled(with: [other, member], app: appDocument)
        XCTAssertEqual(recovered.spaces[try XCTUnwrap(recovered.space(of: "t5"))].id, CoreStructure.unfiledID)
    }

    func testAppReplacingLastTabPreservesItsCrewClaim() throws {
        let other = CoreTerminal(address: "t6", labels: ["herdr.space": "s2"])
        var layout = CoreStructure(spaces: [.init(id: "app:s2", name: "notes", folder: nil,
                                                  tabs: [.init(id: "old", name: nil, root: .terminal("old"))])])
        try layout.claimCrew("crew-project", in: "app:s2", terminals: [])
        let refreshed = layout.reconciled(with: [other], app: appDocument)
        XCTAssertEqual(CoreStructure.decode(refreshed.encoded(over: nil))?.crewSpaces["crew-project"], "app:s2")
    }

    func testMovingLastRoleTabToUnfiledOutlivesItsOwner() throws {
        let member = CoreTerminal(address: "t6", labels: ["crew.core": "instance", "herdr.space": "crew-project"])
        let core = FakeCore()
        core.terminals = [member, terminal("t7")]
        var layout = CoreStructure(spaces: [
            .init(id: "owner", name: "owner", folder: nil,
                  tabs: [.init(id: "tab-t6", name: nil, root: .terminal("t6"))])
        ]).reconciled(with: core.terminals)
        try layout.claimCrew("crew-project", in: "owner", terminals: core.terminals)
        core.documents["wooloo"] = (layout.encoded(over: nil), 1)
        core.documents["herdr-app"] = (appDocument, 1)
        let backend = CoreSessionBackend(target: .local(hc: "/fake", session: "test"), layoutStore: { .wooloo },
                                         makeTransport: { _ in core.connect() })
        defer { backend.disconnect() }
        _ = try backend.moveTab("tab-t6", toSpace: CoreStructure.unfiledID, lastTabWasChecked: true, checkpoint: {})
        try backend.mutate { _, _ in () }
        let reopened = try XCTUnwrap(CoreStructure.decode(core.documents["wooloo"]?.value))
        XCTAssertNil(reopened.crewSpaces["crew-project"])
        XCTAssertEqual(reopened.spaces[try XCTUnwrap(reopened.space(of: "t6"))].id, CoreStructure.unfiledID)
    }

    func testConflictingCrewClaimKeepsTheWinningSpace() throws {
        let core = FakeCore()
        core.terminals = [terminal("t1"), terminal("t4")]
        core.documents["wooloo"] = (arranged.encoded(over: nil), 1)
        let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "isolated"),
                                         layoutStore: { .wooloo },
                                         makeTransport: { _ in core.connect() })
        defer { backend.disconnect() }
        var attempts = 0
        XCTAssertThrowsError(try backend.mutate { structure, terminals in
            attempts += 1
            if attempts == 1 {
                // Another window claims this project after doc.get and before doc.set.
                var winner = structure
                try winner.claimCrew("crew-project", in: "s1", terminals: terminals)
                core.lock.withLock { core.documents["wooloo"] = (winner.encoded(over: nil), 2) }
            }
            try structure.claimCrew("crew-project", in: "s2", terminals: terminals)
        })
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(CoreStructure.decode(core.documents["wooloo"]?.value)?.crewSpaces["crew-project"], "s1")
    }

    func testCrewPreviewUsesTheSelectedConnectionAndPinnedHelper() async throws {
        let core = FakeCore()
        let backend = CoreSessionBackend(target: .local(hc: "/selected/hc", session: "second"),
                                         makeTransport: { _ in core.connect() })
        _ = try backend.connection()
        defer { backend.disconnect() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("crew helper")
        let script = """
        #!/bin/sh
        [ "$1" = wooloo-v1 ] && [ "$HC_SESSION" = second ] && [ "$CREW_HC_BIN" = /selected/hc ] || exit 2
        cat > "$0.request"
        echo '{"version":1,"root":"/main","crew":"crew-test","supported":true,"roles":[],"actions":[],"warnings":[],"instances":[]}'
        """
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let result = try await backend.crew(.plan, root: "/linked/worktree", space: "s2", helper: helper, runtimeRoot: folder,
                                          engine: .helper)
        XCTAssertEqual(result.crew, "crew-test")
        let runtime = try CrewRuntime.executable(from: helper, in: folder)
        let data = try Data(contentsOf: URL(fileURLWithPath: runtime.path + ".request"))
        let input = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(input["operation"] as? String, "plan")
        XCTAssertEqual(input["space"] as? String, "s2")
        XCTAssertEqual(input["root"] as? String, "/main")
        XCTAssertEqual(input["appSpace"] as? String, "s2")
        XCTAssertTrue(core.callsTo("doc.set").isEmpty)
    }

    private func fakeHelper(_ script: String, in folder: URL) throws -> URL {
        let helper = folder.appendingPathComponent("crew helper")
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        return helper
    }

    func testCancellingACrewStartStopsTheHelperAtOnce() async throws {
        let core = FakeCore()
        core.terminals = [terminal("t1"), terminal("t4")]
        core.documents["wooloo"] = (arranged.encoded(over: nil), 1)
        let backend = CoreSessionBackend(target: .local(hc: "/selected/hc", session: "second"),
                                         layoutStore: { .wooloo }, makeTransport: { _ in core.connect() })
        _ = try backend.connection()
        defer { backend.disconnect() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Answers an inspection; a start announces itself and sleeps, as a slow Claude start does.
        let helper = try fakeHelper("""
        #!/bin/sh
        input=$(cat)
        case "$input" in
          *'"operation":"start"'*) touch "$0.started"; exec sleep 60 ;;
        esac
        echo '{"version":1,"root":"/main","crew":"crew-test","supported":true,"roles":[],"actions":[],"warnings":[],"instances":[]}'
        """, in: folder)
        let marker = try CrewRuntime.executable(from: helper, in: folder).path + ".started"
        let cancellation = ProcessCancellation()
        Task.detached {
            for _ in 0..<500 where !FileManager.default.fileExists(atPath: marker) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            cancellation.cancel()
        }
        let began = Date()
        do {
            _ = try await backend.crew(.start, root: "/main", space: "s1", helper: helper, preview: "reviewed",
                                       runtimeRoot: folder, cancellation: cancellation, engine: .helper)
            XCTFail("A cancelled start fails")
        } catch {
            XCTAssertFalse(error is CancellationError, "It was running: the helper was stopped")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker), "The helper had started")
        XCTAssertLessThan(Date().timeIntervalSince(began), 20, "It did not wait out the sleep")
        XCTAssertTrue(cancellation.isCancelled)
        XCTAssertEqual(CoreStructure.decode(core.documents["wooloo"]?.value)?.crewSpaces["crew-test"], "s1",
                       "The claim stays, so starting again recovers the roles")
    }

    func testACrewStartCancelledBeforeItBeginsNeverRunsTheHelper() async throws {
        let core = FakeCore()
        core.terminals = [terminal("t1"), terminal("t4")]
        core.documents["wooloo"] = (arranged.encoded(over: nil), 1)
        let backend = CoreSessionBackend(target: .local(hc: "/selected/hc", session: "second"),
                                         layoutStore: { .wooloo }, makeTransport: { _ in core.connect() })
        _ = try backend.connection()
        defer { backend.disconnect() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = try fakeHelper("""
        #!/bin/sh
        input=$(cat)
        case "$input" in *'"operation":"start"'*) touch "$0.started" ;; esac
        echo '{"version":1,"root":"/main","crew":"crew-test","supported":true,"roles":[],"actions":[],"warnings":[],"instances":[]}'
        """, in: folder)
        let marker = try CrewRuntime.executable(from: helper, in: folder).path + ".started"
        let cancellation = ProcessCancellation()
        cancellation.cancel()
        do {
            _ = try await backend.crew(.start, root: "/main", space: "s1", helper: helper, preview: "reviewed",
                                       runtimeRoot: folder, cancellation: cancellation, engine: .helper)
            XCTFail("A cancelled start does not run")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        XCTAssertNil(CoreStructure.decode(core.documents["wooloo"]?.value)?.crewSpaces["crew-test"], "No claim was made")
    }

    func testACrewKnowsItsOwningSpaceAndNamesItInTheRefusal() async throws {
        let core = FakeCore()
        core.terminals = ["t1", "t2", "t3", "t4"].map { terminal($0) }
        var structure = arranged
        try structure.claimCrew("crew-x", in: "s2", terminals: [])
        core.documents["wooloo"] = (structure.encoded(over: nil), 1)
        let backend = CoreSessionBackend(target: .local(hc: "/selected/hc", session: "second"),
                                         layoutStore: { .wooloo }, makeTransport: { _ in core.connect() })
        _ = try backend.connection()
        defer { backend.disconnect() }
        let owner = try await backend.crewOwner(of: "crew-x")
        XCTAssertEqual(owner, "s2")
        let none = try await backend.crewOwner(of: "crew-y")
        XCTAssertNil(none)
        do {
            try structure.claimCrew("crew-x", in: "s1", terminals: [])
            XCTFail("Another Space cannot claim it")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This crew runs in Space “docs”. Start it from there.")
        }
        var unnamed = structure
        unnamed.spaces[1].name = ""
        unnamed.spaces[1].folder = "/src/handbook"
        XCTAssertEqual(unnamed.label(ofSpace: "s2"), "handbook", "Its folder names it when it has no name")
        unnamed.spaces[1].folder = nil
        XCTAssertEqual(unnamed.label(ofSpace: "s2"), "another Space")
        XCTAssertEqual(unnamed.label(ofSpace: "gone"), "another Space")
    }

    func testARoleThatKeepsItsSpaceSaysWhyBeforeADropOnUnfiled() {
        func role(_ address: String, _ labels: [String: String]) -> CoreTerminal {
            CoreTerminal(address: address, labels: ["crew.core": "i", HerdrAppStructure.spaceLabel: "sp1"].merging(labels) { $1 })
        }
        let codex = role("t1", ["crew.project": "p", "crew.kind": "codex"])
        let older = role("t2", ["herdr.space": "legacy"])
        let claude = role("t3", ["crew.project": "p2", "crew.kind": "claude"])
        let unplaced = role("t4", ["crew.project": "p", "crew.kind": "codex", HerdrAppStructure.spaceLabel: ""])
        let reasons = CoreSessionBackend.unfileRefusals([codex, older, claude, unplaced])
        XCTAssertEqual(reasons["t1"], CoreLayoutRefusal.codexRole.errorDescription)
        XCTAssertEqual(reasons["t2"], CoreLayoutRefusal.olderCrewRole.errorDescription)
        XCTAssertNil(reasons["t3"], "A Claude role of a current crew can go to Unfiled")
        XCTAssertNil(reasons["t4"], "With no Space label there is nothing for the app to take back")
        XCTAssertTrue(reasons["t1"]?.contains("another Space") == true, "It says what to do")
        let structure = CoreStructure(spaces: [
            .init(id: "s1", name: "api", folder: nil, tabs: [.init(id: "a", name: nil, root: .terminal("t1")),
                                                              .init(id: "b", name: nil, root: .terminal("t3"))]),
        ])
        let terminals = [codex, claude]
        let shared = CoreSessionBackend.snapshot(of: structure, terminals: terminals, core: nil, shared: true)
        XCTAssertEqual(shared.tabs.map(\.unfileRefusal), [CoreLayoutRefusal.codexRole.errorDescription, nil])
        let own = CoreSessionBackend.snapshot(of: structure, terminals: terminals, core: nil, shared: false)
        XCTAssertEqual(own.tabs.map(\.unfileRefusal), [nil, nil], "Only the shared layout is taken back by the app")
        let session = shared.session(backend: BackendID.core(coreID: "c", session: "default"))
        XCTAssertEqual(session.tabs.map(\.unfileRefusal), [CoreLayoutRefusal.codexRole.errorDescription, nil])
    }

    func testCrewTerminalsAreLabelledOnlyWithSpacesTheAppHas() {
        func backend(_ store: CoreLayoutStore) -> CoreSessionBackend {
            CoreSessionBackend(target: .local(hc: "/unused", session: "isolated"), layoutStore: { store })
        }
        XCTAssertEqual(backend(.shared).appSpaceID(of: "sp1"), "sp1")
        XCTAssertNil(backend(.shared).appSpaceID(of: CoreStructure.unfiledID))
        XCTAssertEqual(backend(.wooloo).appSpaceID(of: "app:sp1"), "sp1")
        XCTAssertNil(backend(.wooloo).appSpaceID(of: "0F6C-own"))
        XCTAssertNil(backend(.wooloo).appSpaceID(of: CoreStructure.unfiledID))
    }

    func testDisconnectedCrewPreviewCannotStartCore() async {
        let backend = CoreSessionBackend(target: .local(hc: "/unused", session: "isolated"), makeTransport: { _ in
            XCTFail("Preview opened a transport")
            throw CoreProtocolError.closed
        })
        do {
            _ = try await backend.crew(.plan, root: "/project", space: "s1", helper: URL(fileURLWithPath: "/unused"))
            XCTFail("Disconnected preview should fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Connect"))
        }
    }

    func testTheDocumentRoundTripsAndKeepsUnknownFields() throws {
        let previous: [String: Any] = ["schema": 1, "spaces": [], "future": ["keep": true]]
        let encoded = arranged.encoded(over: previous)
        XCTAssertEqual((encoded["future"] as? [String: Bool])?["keep"], true)
        let data = try JSONSerialization.data(withJSONObject: encoded)
        XCTAssertEqual(CoreStructure.decode(try JSONSerialization.jsonObject(with: data)), arranged)
    }

    func testWorktreeCheckoutsAreKeptOnlyForSpacesThatExist() throws {
        var structure = arranged
        structure.worktrees = ["s1": "/src/api", "gone": "/src/old"]
        let encoded = structure.encoded(over: ["schema": 1, "spaces": [], "worktrees": ["stale": "/src/x"]])
        XCTAssertEqual(encoded["worktrees"] as? [String: String], ["s1": "/src/api"])
        let data = try JSONSerialization.data(withJSONObject: encoded)
        XCTAssertEqual(CoreStructure.decode(try JSONSerialization.jsonObject(with: data))?.worktrees, ["s1": "/src/api"])
        XCTAssertNil(arranged.encoded(over: ["schema": 1, "spaces": [], "worktrees": ["s1": "/src/x"]])["worktrees"],
                     "An arrangement without worktrees removes the field")
        let later = arranged.encoded(over: ["schema": 1, "spaces": [],
                                            "worktrees": ["s2": ["path": "/src/docs"], "gone": ["path": "/src/old"]]])
        XCTAssertEqual((later["worktrees"] as? [String: Any])?["s2"] as? [String: String], ["path": "/src/docs"],
                       "A later build's entry of a remaining Space is kept")
        XCTAssertNil((later["worktrees"] as? [String: Any])?["gone"])
        XCTAssertEqual(CoreStructure.decode(later)?.worktrees, [:], "and not read as a checkout")
        let richer: [String: Any] = ["schema": 1, "spaces": [["id": "s2", "name": "docs", "folder": "/src/docs", "tabs": [Any]()]],
                                     "worktrees": ["s2": ["path": "/src/docs"]]]
        let foreign = try XCTUnwrap(CoreStructure.decode(richer))
        XCTAssertEqual(foreign.foreignWorktrees, ["s2"])
        XCTAssertFalse(CoreSessionBackend.adoptable(foreign.spaces[0], checkout: "/src/docs", in: foreign),
                       "A Space with a checkout this build cannot read is not adopted")

        // A build before worktrees rewrote the Spaces and kept the top-level field.
        let older: [String: Any] = ["schema": 1, "spaces": [["id": "s1", "name": "api", "tabs": []],
                                                            ["id": "s2", "name": "docs", "tabs": []]],
                                    "worktrees": ["s1": "/src/api", "s2": "relative", "s4": 7, "": "/a", "s9": "/src/s9"]]
        XCTAssertEqual(CoreStructure.decode(["schema": 1, "spaces": []])?.worktrees, [:])
        XCTAssertEqual(CoreStructure.decode(older)?.worktrees, ["s1": "/src/api"], "Only absolute paths of known Spaces are kept")

        structure.worktrees = ["s2": "/src/docs"]
        let live = structure.reconciled(with: [terminal("t1"), terminal("t4")])
        XCTAssertEqual(live.worktrees, ["s2": "/src/docs"])
        XCTAssertEqual(CoreSessionBackend.snapshot(of: live, terminals: [terminal("t1"), terminal("t4")], core: nil)
                           .workspaces.map(\.worktree?.checkoutPath), [nil, "/src/docs"])
        XCTAssertEqual(structure.reconciled(with: [terminal("t1")]).worktrees, [:], "Space s2 lost its only terminal")
    }

    func testUntrustedDocumentsAreReadDefensively() {
        XCTAssertNil(CoreStructure.decode(nil))
        XCTAssertNil(CoreStructure.decode(["schema": 2, "spaces": []]))
        XCTAssertNil(CoreStructure.decode(["schema": 1, "spaces": "no"]))
        let hostile: [String: Any] = ["schema": 1, "spaces": [
            ["id": "s1", "name": "ok", "folder": "relative/path", "tabs": [
                ["id": "a", "root": ["terminal": "t1"]],
                ["id": "b", "root": ["split": "sideways", "first": ["terminal": "t2"], "second": ["terminal": "t3"]]],
                ["id": "c", "root": ["split": "down", "ratio": 7.0, "first": ["terminal": "t4"], "second": ["terminal": "t5"]]],
            ]],
            ["name": "no id", "tabs": []],
        ]]
        let decoded = CoreStructure.decode(hostile)
        XCTAssertEqual(decoded?.spaces.count, 1)
        XCTAssertNil(decoded?.spaces.first?.folder, "Only absolute folders are kept")
        XCTAssertEqual(decoded?.spaces.first?.tabs.map(\.id), ["a", "c"])
        XCTAssertEqual(decoded?.spaces.first?.tabs.last?.root,
                       .split(.down, ratio: 0.95, first: .terminal("t4"), second: .terminal("t5")))
    }

    func testGoneTerminalsLeaveTheTreeAndLooseOnesAreFiled() {
        let terminals = [terminal("t2"), terminal("t4"), terminal("t5", space: "s1"), terminal("t6"),
                         terminal("t7", space: "gone"), terminal("t8", state: "finished"), terminal("box/t1")]
        let result = arranged.reconciled(with: terminals)
        XCTAssertEqual(result.spaces.map(\.id), ["s1", "s2", CoreStructure.unfiledID])
        XCTAssertEqual(result.spaces[0].tabs.map(\.id), ["a", "tab-t5"], "Tab b lost its only terminal")
        XCTAssertEqual(result.spaces[0].tabs[0].root, .terminal("t2"), "A split left with one side becomes that side")
        XCTAssertEqual(result.spaces[0].tabs[0].name, "server")
        XCTAssertEqual(result.spaces[2].tabs.map(\.root), [.terminal("t6"), .terminal("t7")])
        XCTAssertEqual(result.spaces[2].name, "Unfiled")
    }

    func testALostDocumentRebuildsFromLabels() {
        let result = CoreStructure().reconciled(with: [terminal("t1", space: "s1"), terminal("t2")])
        XCTAssertEqual(result.spaces.map(\.id), [CoreStructure.unfiledID])
        XCTAssertEqual(result.terminals, ["t1", "t2"])
    }

    func testTreeEdits() {
        let tree = Node.terminal("t1")
        let split = tree.splitting("t1", with: "t2", direction: .down)
        XCTAssertEqual(split, .split(.down, ratio: 0.5, first: .terminal("t1"), second: .terminal("t2")))
        XCTAssertEqual(tree.splitting("t1", with: "t2", direction: .right, newFirst: true),
                       .split(.right, ratio: 0.5, first: .terminal("t2"), second: .terminal("t1")))
        let nested = split.splitting("t2", with: "t3", direction: .right)
        XCTAssertEqual(nested.terminals, ["t1", "t2", "t3"])
        XCTAssertEqual(nested.settingRatio(0.3, at: [true][...]),
                       .split(.down, ratio: 0.5, first: .terminal("t1"),
                              second: .split(.right, ratio: 0.3, first: .terminal("t2"), second: .terminal("t3"))))
        XCTAssertEqual(nested.swapping("t1", "t3").terminals, ["t3", "t2", "t1"])
        XCTAssertNil(tree.filtered { _ in false })
    }

    func testLayoutLeavesABorderBetweenSides() {
        let tree = Node.split(.right, ratio: 0.5, first: .terminal("t1"),
                              second: .split(.down, ratio: 0.5, first: .terminal("t2"), second: .terminal("t3")))
        let area = HerdrRect(x: 0, y: 0, width: 81, height: 25)
        let panes = CoreLayout.panes(tree, in: area)
        XCTAssertEqual(panes.map(\.terminal), ["t1", "t2", "t3"])
        XCTAssertEqual(panes[0].rect, HerdrRect(x: 0, y: 0, width: 40, height: 25))
        XCTAssertEqual(panes[1].rect, HerdrRect(x: 41, y: 0, width: 40, height: 12))
        XCTAssertEqual(panes[2].rect, HerdrRect(x: 41, y: 13, width: 40, height: 12))
        let splits = CoreLayout.splits(tree, in: area)
        XCTAssertEqual(splits.map(\.position), [40, 12])
        XCTAssertEqual(splits.map(\.path), [[], [true]])
        XCTAssertEqual(CoreLayout.panes(tree, in: HerdrRect(x: 0, y: 0, width: 2, height: 2)).map(\.terminal), ["t1"],
                       "A pane too small to split shows its first side")
        XCTAssertEqual(CoreLayout.visible(tree, zoomed: "t3"), .terminal("t3"))
        XCTAssertEqual(CoreLayout.visible(tree, zoomed: "gone"), tree, "A zoom on a pane that left the tab shows the tab")
    }

    func testSnapshotsShowTheArrangement() {
        let terminals = [CoreTerminal(address: "t1", argv: ["/bin/zsh"], cols: 81, rows: 25, cwd: "/src/api"),
                         CoreTerminal(address: "t2", argv: ["claude"], cols: 81, rows: 25, cwd: "/src/api",
                                      labels: ["herdr.seen": "2"],
                                      status: CoreStatus(state: "done", app: "claude", msg: nil, title: nil), turn: 3),
                         CoreTerminal(address: "t3", cwd: "/src/api"), CoreTerminal(address: "t4")]
        let structure = arranged.reconciled(with: terminals)
        let snapshot = CoreSessionBackend.snapshot(of: structure, terminals: terminals, core: nil,
                                                   focus: (space: "s1", tab: "a", pane: "t2"))
        XCTAssertEqual(snapshot.workspaces.map(\.label), ["api", "docs"])
        XCTAssertEqual(snapshot.tabs.map(\.label), ["server", "Shell", "Shell"])
        XCTAssertEqual(snapshot.panes.filter { $0.tabID == "a" }.map(\.paneID), ["t1", "t2"])
        XCTAssertEqual(snapshot.layouts.first?.panes.map(\.rect.width), [40, 40])
        XCTAssertEqual(snapshot.agents.first?.agentStatus, "done", "Turn 3 is past the seen turn 2")
        XCTAssertEqual(snapshot.focusedPaneID, "t2")
    }

    func testAgentStatesFollowTheSeenLabel() {
        func state(_ reported: String, turn: UInt64, seen: String?) -> String? {
            CoreSessionBackend.agentState(CoreTerminal(address: "t", labels: seen.map { ["herdr.seen": $0] } ?? [:],
                                                       status: CoreStatus(state: reported, app: nil, msg: nil, title: nil),
                                                       turn: turn))
        }
        XCTAssertEqual(state("done", turn: 4, seen: "4"), "idle")
        XCTAssertEqual(state("idle", turn: 5, seen: "4"), "done")
        XCTAssertEqual(state("done", turn: 4, seen: nil), "done")
        XCTAssertEqual(state("blocked", turn: 9, seen: "9"), "blocked")
        XCTAssertEqual(state("working", turn: 1, seen: "0"), "working")
        XCTAssertNil(CoreSessionBackend.agentState(CoreTerminal(address: "t")))
    }

    // MARK: The official app's document

    private let appDocument: [String: Any] = ["version": 9, "spaces": [
        ["id": "s1", "name": "", "folder": "/src/web", "tabs": [
            ["id": "a", "name": "dev", "root": ["type": "row", "children": [
                ["type": "block", "content": ["terminal": "t1"], "size": ["weight": 3.0]],
                ["type": "column", "size": ["weight": 1.0], "children": [
                    ["type": "block", "content": ["terminal": "t2"]],
                    ["type": "block", "content": ["terminal": "t3"]],
                    ["type": "block", "content": ["terminal": "gone"]],
                    ["type": "webview", "content": ["url": "https://example.com"]],
                ]],
            ], "floating": [["content": ["terminal": "t4"]], ["content": ["mod": "clock"]]]]],
            ["id": "b", "root": ["type": "block", "content": ["terminal": "t1"]]],
            ["id": "a", "root": ["type": "block", "content": ["terminal": "t5"]]],
        ]],
        ["id": "s2", "name": "notes", "tabs": [["id": "c", "root": ["type": "block", "content": ["terminal": "t6"]]]]],
        ["id": "s3", "name": "empty", "tabs": []],
        "not a space",
    ]]

    func testTheAppsDocumentIsReadDefensively() {
        let spaces = HerdrAppStructure.spaces(in: appDocument, live: ["t1", "t2", "t3", "t4", "t5", "t6"])
        XCTAssertEqual(spaces.map(\.id), ["app:s1", "app:s2"], "Spaces with no live terminal are left out")
        XCTAssertEqual(spaces[0].name, "web", "An unnamed Space is named after its folder")
        XCTAssertEqual(spaces[0].tabs.map(\.id), ["app:s1:a"], "A terminal shows once; a repeated tab id is skipped")
        XCTAssertEqual(spaces[0].tabs[0].name, "dev")
        XCTAssertEqual(spaces[0].tabs[0].root,
                       .split(.right, ratio: 0.5,
                              first: .split(.right, ratio: 0.75, first: .terminal("t1"),
                                            second: .split(.down, ratio: 0.5, first: .terminal("t2"), second: .terminal("t3"))),
                              second: .terminal("t4")),
                       "Weights become ratios, columns stack, floating terminals join the tab, other content is skipped")
        XCTAssertTrue(HerdrAppStructure.spaces(in: ["spaces": "no"], live: ["t1"]).isEmpty)
        XCTAssertTrue(HerdrAppStructure.spaces(in: nil, live: ["t1"]).isEmpty)
    }

    func testWoolooKeepsItsOwnAndTheAppFilesTheRest() {
        let mine = CoreStructure(spaces: [.init(id: "w", name: "mine", folder: nil, tabs: [.init(id: "x", name: nil, root: .terminal("t1"))])])
        let terminals = ["t1", "t2", "t3", "t6", "t7", "t8"].map { terminal($0) }
            + [CoreTerminal(address: "t9", labels: [HerdrAppStructure.spaceLabel: "s2"], state: "live")]
        let result = mine.reconciled(with: terminals, app: appDocument)
        XCTAssertEqual(result.spaces.map(\.id), ["w", "app:s1", "app:s2", CoreStructure.unfiledID])
        XCTAssertEqual(result.spaces[0].tabs.first?.root, .terminal("t1"), "wooloo's document wins for a terminal it holds")
        XCTAssertEqual(result.spaces[1].tabs.first?.root.terminals, ["t2", "t3"])
        XCTAssertEqual(result.spaces[2].tabs.map(\.root), [.terminal("t6"), .terminal("t9")], "The app's label files t9")
        XCTAssertEqual(result.spaces[3].tabs.map(\.root), [.terminal("t7"), .terminal("t8")])
    }

    func testSharedReconciliationReadsHerdrAppWithoutPrefixAndFilesLooseTerminals() throws {
        let terminals = ["t1", "t2", "t3", "t6", "t7"].map { terminal($0) }
            + [CoreTerminal(address: "t9", labels: [HerdrAppStructure.spaceLabel: "s2"], state: "live"),
               CoreTerminal(address: "t10", labels: ["crew.core": "lead", "herdr.space": "crew-x"], state: "live")]
        let metadata: [String: Any] = [
            "schema": 1,
            "worktrees": ["s1": "/src/web-wt", "gone": "/src/gone"],
            "crewSpaces": ["crew-x": "s2", "crew-gone": "gone"],
        ]
        let (result, visible, _, _) = CoreStructure.reconciledShared(app: appDocument, metadata: metadata,
                                                                     terminals: terminals)
        XCTAssertEqual(visible.map(\.id), ["s1", "s2"])
        XCTAssertEqual(result.spaces.map(\.id), ["s1", "s2", CoreStructure.unfiledID])
        XCTAssertEqual(result.spaces[0].tabs.map(\.id), ["a"])
        XCTAssertEqual(result.spaces[1].tabs.map(\.id), ["c", "adopt:tb:t9", "tab-t10"])
        XCTAssertEqual(result.spaces[2].tabs.map(\.root), [.terminal("t7")])
        XCTAssertEqual(result.worktrees, ["s1": "/src/web-wt"])
        XCTAssertEqual(result.crewSpaces, ["crew-x": "s2"])
    }

    func testSharedMetadataRoundTripsAndFiltersUnknownFields() throws {
        var structure = arranged
        structure.worktrees = ["s1": "/src/api", "gone": "/src/old"]
        structure.crewSpaces = ["crew-a": "s1", "crew-b": "gone"]
        let encoded = structure.encodedSharedMetadata(over: [
            "schema": 1,
            "future": ["keep": true],
            "worktrees": ["s2": ["nested": "/src/docs"], "gone": ["nested": "/src/old"]],
        ])
        XCTAssertEqual((encoded["future"] as? [String: Bool])?["keep"], true)
        XCTAssertEqual((encoded["worktrees"] as? [String: Any])?["s1"] as? String, "/src/api")
        XCTAssertEqual((encoded["worktrees"] as? [String: Any])?["s2"] as? [String: String], ["nested": "/src/docs"])
        XCTAssertNil((encoded["worktrees"] as? [String: Any])?["gone"])
        XCTAssertEqual(encoded["crewSpaces"] as? [String: String], ["crew-a": "s1"])

        let decoded = CoreStructure.decodeSharedMetadata(encoded, validSpaceIDs: ["s1", "s2"])
        XCTAssertEqual(decoded.worktrees, ["s1": "/src/api"])
        XCTAssertEqual(decoded.foreignWorktrees, ["s2"])
        XCTAssertEqual(decoded.crewSpaces, ["crew-a": "s1"])
        XCTAssertEqual(CoreStructure.decodeSharedMetadata(["schema": 2], validSpaceIDs: nil).worktrees, [:])
    }

    func testHerdrAppEncodeRoundTripsAndPreservesForeignEntries() throws {
        let previous: [String: Any] = [
            "version": 9,
            "extraTop": "keep",
            "spaces": [
                [
                    "id": "s1",
                    "name": "",
                    "folder": "/src/web",
                    "extraSpace": true,
                    "tabs": [
                        [
                            "id": "a",
                            "name": "dev",
                            "extraTab": 42,
                            "root": [
                                "id": "a",
                                "type": "row",
                                "children": [
                                    ["id": "p-t1", "type": "block", "content": ["terminal": "t1", "extra": 1], "size": ["weight": 0.5]],
                                    ["id": "p-t2", "type": "block", "content": ["terminal": "t2"], "size": ["weight": 0.5]],
                                ],
                                "floating": [["content": ["mod": "clock"]]],
                            ],
                        ],
                        [
                            "id": "webview-tab",
                            "name": "docs",
                            "root": ["type": "webview", "content": ["url": "https://example.com"]],
                        ],
                    ],
                ],
                [
                    "id": "remote-space",
                    "name": "vps",
                    "tabs": [["id": "r1", "root": ["type": "block", "content": ["terminal": "vps/t1"]]]],
                ],
                [
                    "id": "s2",
                    "name": "notes",
                    "tabs": [["id": "c", "root": ["type": "block", "content": ["terminal": "t3"]]]],
                ],
            ],
        ]

        let live: Set<String> = ["t1", "t2", "t3", "t4"]
        let (reconciled, visible, _, _) = CoreStructure.reconciledShared(app: previous, metadata: nil,
                                                                   terminals: live.map { terminal($0) })
        var edited = reconciled
        // Keep s1 tab a untouched, split s2 tab c with t4, and omit untouched Unfiled.
        edited.spaces[1].tabs[0].root = .split(.down, ratio: 0.25, first: .terminal("t3"), second: .terminal("t4"))
        edited.spaces.removeAll { $0.id == CoreStructure.unfiledID }

        let encoded = try HerdrAppStructure.encode(edited, over: previous, visibleBefore: visible)
        XCTAssertEqual(encoded["extraTop"] as? String, "keep")
        let spaces = try XCTUnwrap(encoded["spaces"] as? [[String: Any]])
        XCTAssertEqual(spaces.map { $0["id"] as? String }, ["s1", "remote-space", "s2"],
                       "Remote space keeps its slot between s1 and s2")
        XCTAssertEqual(spaces[0]["extraSpace"] as? Bool, true)
        XCTAssertEqual(spaces[0]["name"] as? String, "", "Automatic name stays empty string for Herdr app")
        let s1Tabs = try XCTUnwrap(spaces[0]["tabs"] as? [[String: Any]])
        XCTAssertEqual(s1Tabs.map { $0["id"] as? String }, ["a", "webview-tab"], "Webview tab is preserved")
        XCTAssertEqual(s1Tabs[0]["extraTab"] as? Int, 42)
        let s1Root = try XCTUnwrap(s1Tabs[0]["root"] as? [String: Any])
        XCTAssertNotNil(s1Root["floating"], "Untouched tab keeps its root verbatim")

        let roundTripped = HerdrAppStructure.spaces(in: encoded, live: live, idPrefix: "")
        XCTAssertEqual(roundTripped.map(\.id), ["s1", "s2"])
        XCTAssertEqual(roundTripped[0].tabs[0].root, edited.spaces[0].tabs[0].root)
        XCTAssertEqual(roundTripped[1].tabs[0].root, .split(.down, ratio: 0.25, first: .terminal("t3"), second: .terminal("t4")))

        // Closing s2's terminal tab removes s2, while closing s1's terminal tab keeps s1 because webview-tab remains.
        var afterClose = edited
        afterClose.spaces.removeAll { $0.id == "s2" }
        afterClose.spaces[0].tabs.removeAll()
        let encodedAfterClose = try HerdrAppStructure.encode(afterClose, over: encoded, visibleBefore: roundTripped)
        let spacesAfterClose = try XCTUnwrap(encodedAfterClose["spaces"] as? [[String: Any]])
        XCTAssertEqual(spacesAfterClose.map { $0["id"] as? String }, ["s1", "remote-space"])
    }

    func testHerdrAppEncodePreservesNonAbsoluteFolderOnExistingSpace() throws {
        let previous: [String: Any] = [
            "spaces": [
                [
                    "id": "s1",
                    "name": "tilde",
                    "folder": "~/project",
                    "tabs": [["id": "a", "root": ["id": "a", "type": "row", "children": [["id": "p1", "type": "block", "content": ["terminal": "t1"]]]]]],
                ],
            ],
        ]
        let (reconciled, visible, _, _) = CoreStructure.reconciledShared(app: previous, metadata: nil,
                                                                   terminals: [terminal("t1")])
        XCTAssertNil(reconciled.spaces[0].folder)
        let encoded = try HerdrAppStructure.encode(reconciled, over: previous, visibleBefore: visible)
        let spaces = try XCTUnwrap(encoded["spaces"] as? [[String: Any]])
        XCTAssertEqual(spaces[0]["folder"] as? String, "~/project")
    }

    func testLeaveOutTransientLooseTabsSkipsUntouchedInFlightTabsAndKeepsClaimedCrew() throws {
        let app: [String: Any] = [
            "spaces": [
                [
                    "id": "s1",
                    "name": "api",
                    "tabs": [["id": "tb-persisted", "root": ["id": "tb-persisted", "type": "row", "children": [["id": "p1", "type": "block", "content": ["terminal": "t1"]]]]]],
                ],
                [
                    "id": "s2",
                    "name": "web",
                    "tabs": [["id": "tb-2", "root": ["id": "tb-2", "type": "row", "children": [["id": "p2", "type": "block", "content": ["terminal": "t2"]]]]]],
                ],
            ],
        ]
        let inFlight = CoreTerminal(address: "t3", labels: [CoreStructure.spaceLabel: "s1"], state: "live")
        let claimedCrew = CoreTerminal(address: "t4", labels: ["crew.core": "lead", HerdrAppStructure.spaceLabel: "crew-s1"], state: "live")
        let metadata: [String: Any] = ["schema": 1, "crewSpaces": ["crew-s1": "s1"]]
        let terminals = [terminal("t1"), terminal("t2"), inFlight, claimedCrew]

        var (reconciled, visible, _, _) = CoreStructure.reconciledShared(app: app, metadata: metadata,
                                                                         terminals: terminals)
        XCTAssertEqual(reconciled.spaces[0].tabs.map(\.id), ["tb-persisted", "tab-t3", "tab-t4"])

        HerdrAppStructure.leaveOutTransientLooseTabs(&reconciled, visibleBefore: visible, terminals: terminals)
        XCTAssertEqual(reconciled.spaces[0].tabs.map(\.id), ["tb-persisted", "tab-t4"],
                       "In-flight loose tab is dropped while persisted and claimed crew tabs remain")

        // A renamed or explicitly filed loose tab is kept.
        var (edited, visible2, _, _) = CoreStructure.reconciledShared(app: app, metadata: metadata, terminals: terminals)
        edited.spaces[0].tabs[1].name = "custom"
        HerdrAppStructure.leaveOutTransientLooseTabs(&edited, visibleBefore: visible2, terminals: terminals)
        XCTAssertEqual(edited.spaces[0].tabs.map(\.id), ["tb-persisted", "tab-t3", "tab-t4"])
    }

    func testACrewClaimFollowsItsOldestRoleToTheSpaceItIsLabelledWith() throws {
        func space(_ id: String, _ terminal: String) -> [String: Any] {
            let block: [String: Any] = ["id": "p-" + terminal, "type": "block", "content": ["terminal": terminal]]
            return ["id": id, "tabs": [["id": "tb-" + id, "root": ["id": "tb-" + id, "type": "row", "children": [block]]]]]
        }
        func role(_ address: String, space: String, created: UInt64) -> CoreTerminal {
            var role = CoreTerminal(address: address, labels: ["crew.core": address, "crew.project": "crew-x",
                                                               "herdr.space": space])
            role.createdMs = created
            return role
        }
        // The app may hold a Space under the crew's own id, which a claim must not follow.
        let app: [String: Any] = ["spaces": [space("s1", "t1"), space("s2", "t2"), space("crew-x", "t3")]]
        let metadata: [String: Any] = ["schema": 1, "crewSpaces": ["crew-x": "s1"]]
        let others = [terminal("t1"), terminal("t2"), terminal("t3")]
        func claim(after roles: [CoreTerminal]) throws -> (claim: String?, newest: String?) {
            let result = CoreStructure.reconciledShared(app: app, metadata: metadata, terminals: others + roles).structure
            let newest = try XCTUnwrap(roles.last?.address)
            return (result.crewSpaces["crew-x"], result.space(of: newest).map { result.spaces[$0].id })
        }

        // The oldest role was moved to s2, so the helper labels the next one s2.
        let moved = try claim(after: [role("t5", space: "s2", created: 1), role("t4", space: "s2", created: 2)])
        XCTAssertEqual(moved.claim, "s2")
        XCTAssertEqual(moved.newest, "s2")
        for label in ["crew-x", "gone"] {
            let stayed = try claim(after: [role("t4", space: label, created: 1)])
            XCTAssertEqual(stayed.claim, "s1", label)
            XCTAssertEqual(stayed.newest, "s1", label)
        }
        let newer = try claim(after: [role("t5", space: "s2", created: 2), role("t4", space: "s1", created: 1)])
        XCTAssertEqual(newer.claim, "s1", "A newer role moved away does not take the claim")
    }

    // MARK: Adopting labelled terminals

    private func labelled(_ address: String, space: String, tab: String? = nil) -> CoreTerminal {
        var labels = [HerdrAppStructure.spaceLabel: space]
        labels[HerdrAppStructure.tabLabel] = tab
        return CoreTerminal(address: address, cwd: "/src/x", labels: labels)
    }

    private func oneTab(_ root: [String: Any]) -> [String: Any] {
        ["spaces": [["id": "s", "name": "", "folder": "/src/x", "tabs": [["id": "tb", "name": "", "root": root]]]]]
    }

    private func block(_ id: String, _ address: String, _ size: [String: Any]? = nil) -> [String: Any] {
        var value: [String: Any] = ["id": id, "type": "block", "content": ["terminal": address]]
        value["size"] = size
        return value
    }

    func testSharedAdoptionCreatesTheLabelledSpaceAndTab() throws {
        let terminals = [labelled("t2", space: "X", tab: "Y"), labelled("t1", space: "X", tab: "Y")]
        let reading = CoreStructure.reconciledShared(app: nil, metadata: nil, terminals: terminals)
        XCTAssertEqual(reading.adopted, ["t1", "t2"], "In address order")
        let space = try XCTUnwrap(reading.structure.spaces.first)
        XCTAssertEqual(reading.structure.spaces.count, 1)
        XCTAssertEqual(space.id, "X")
        XCTAssertEqual(space.name, "x")
        XCTAssertEqual(space.folder, "/src/x")
        XCTAssertTrue(space.automaticName)
        XCTAssertEqual(space.tabs.map(\.id), ["Y"])
        XCTAssertEqual(space.tabs.first?.root, .split(.right, ratio: 0.5, first: .terminal("t1"), second: .terminal("t2")))
        // What the app writes for the same two terminals.
        let expected: [String: Any] = ["spaces": [["id": "X", "name": "", "folder": "/src/x", "tabs": [
            ["id": "Y", "name": "", "root": ["id": "Y", "type": "row", "children": [
                block("adopt:p:t1", "t1", ["weight": 0.5]), block("adopt:p:t2", "t2", ["weight": 0.5]),
            ]]],
        ]]]]
        let written = try HerdrAppStructure.documents(for: reading.structure, over: reading.document,
                                                      visibleBefore: reading.visibleAppSpaces, metadata: nil).app
        XCTAssertEqual(written as NSDictionary, expected as NSDictionary)
    }

    func testSharedAdoptionSplitsIntoAnExistingLabelledTab() {
        let inRow = oneTab(["id": "tb", "type": "row", "children": [block("p1", "t1"), block("p2", "t2", ["weight": 3.0])]])
        let beside = CoreStructure.reconciledShared(
            app: inRow, metadata: nil, terminals: [terminal("t1"), terminal("t2"), labelled("t3", space: "s", tab: "tb")])
        let halved = oneTab(["id": "tb", "type": "row", "children": [
            block("p1", "t1"), block("p2", "t2", ["weight": 1.5]), block("adopt:p:t3", "t3", ["weight": 1.5]),
        ]])
        XCTAssertEqual(beside.document as? NSDictionary, halved as NSDictionary)

        // In a column, a new row takes the last pane's place and size.
        let inColumn = oneTab(["id": "tb", "type": "column", "children": [block("p1", "t1"), block("p2", "t2", ["px": 200])]])
        let wrapped = CoreStructure.reconciledShared(
            app: inColumn, metadata: nil, terminals: [terminal("t1"), terminal("t2"), labelled("t3", space: "s", tab: "tb")])
        let expected = oneTab(["id": "tb", "type": "column", "children": [
            block("p1", "t1"),
            ["id": "adopt:s:t3", "type": "row", "size": ["px": 200], "children": [block("p2", "t2"), block("adopt:p:t3", "t3")]],
        ]])
        XCTAssertEqual(wrapped.document as? NSDictionary, expected as NSDictionary)
    }

    func testSharedAdoptionIdsAreDeterministic() {
        let document = oneTab(["id": "tb", "type": "row", "children": [block("adopt:p:t2", "t1")]])
        let terminals = [terminal("t1"), labelled("t2", space: "new")]
        let reading = CoreStructure.reconciledShared(app: document, metadata: nil, terminals: terminals)
        XCTAssertEqual(reading.structure.spaces.map(\.id), ["s", "new"])
        XCTAssertEqual(reading.structure.spaces.last?.tabs.map(\.id), ["adopt:tb:t2"])
        let again = CoreStructure.reconciledShared(app: document, metadata: nil, terminals: terminals.reversed())
        XCTAssertEqual(reading.document as? NSDictionary, again.document as? NSDictionary)
        let panes = HerdrAppStructure.adopting(reading.document, terminals: terminals)
        XCTAssertTrue(panes.adopted.isEmpty, "Adopting twice adds nothing")
        let json = (try? JSONSerialization.data(withJSONObject: reading.document ?? [:]))
            .map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(json?.contains("adopt:p:t2:1"), true, "A taken id gets a number")
    }

    func testUnfiledIsNeverWrittenToHerdrApp() throws {
        let terminals = [terminal("t1"), terminal("t2"), terminal("t3")]
        let first = CoreStructure.reconciledShared(app: nil, metadata: nil, terminals: terminals)
        let document = first.document, visible = first.visibleAppSpaces
        var structure = first.structure
        let untouched = try HerdrAppStructure.documents(for: structure, over: document, visibleBefore: visible,
                                                        metadata: nil)
        XCTAssertNil(untouched.metadata["unfiled"])
        structure.spaces[0].name = "scratch"
        structure.spaces[0].tabs.removeAll { $0.id == "tab-t2" }
        structure.spaces[0].tabs[0].root = .split(.down, ratio: 0.25, first: .terminal("t1"), second: .terminal("t2"))
        let written = try HerdrAppStructure.documents(for: structure, over: document, visibleBefore: visible,
                                                      metadata: nil)
        XCTAssertEqual((written.app["spaces"] as? [Any])?.count, 0)
        let reading = CoreStructure.reconciledShared(app: written.app, metadata: written.metadata, terminals: terminals)
        XCTAssertEqual(reading.structure.spaces.map(\.name), ["scratch"])
        XCTAssertEqual(reading.structure.spaces[0].tabs.map(\.root), structure.spaces[0].tabs.map(\.root))
    }

    func testHiddenPanesStayInTheDocumentUnlessAnAgentRunsThere() throws {
        var hidden = block("p2", "t2")
        hidden["hidden"] = true
        let document = oneTab(["id": "tb", "type": "row", "children": [block("p1", "t1"), hidden]])
        let quiet = CoreStructure.reconciledShared(app: document, metadata: nil,
                                                   terminals: [terminal("t1"), terminal("t2")])
        XCTAssertEqual(quiet.structure.terminals, ["t1"], "Neither shown nor filed in Unfiled")
        var renamed = quiet.structure
        renamed.spaces[0].tabs[0].root = .split(.down, ratio: 0.5, first: .terminal("t1"), second: .terminal("t3"))
        let written = try HerdrAppStructure.documents(for: renamed, over: quiet.document,
                                                      visibleBefore: quiet.visibleAppSpaces, metadata: nil,
                                                      open: ["t1", "t2", "t3"]).app
        XCTAssertEqual(HerdrAppStructure.addresses(in: written), ["t1", "t2", "t3"])
        let agent = CoreTerminal(address: "t2", status: CoreStatus(state: "working", app: "claude", msg: nil, title: nil))
        let working = CoreStructure.reconciledShared(app: document, metadata: nil, terminals: [terminal("t1"), agent])
        XCTAssertEqual(working.structure.terminals, ["t1", "t2"], "An agent stays reachable")
    }

    func testCrewClaimTakesTerminalsAdoptedUnderTheCrewsID() throws {
        let member = CoreTerminal(address: "t2", labels: ["crew.core": "instance", "herdr.space": "crew-x"])
        let document = oneTab(["id": "tb", "type": "row", "children": [block("p1", "t1")]])
        let terminals = [terminal("t1"), member]
        let reading = CoreStructure.reconciledShared(app: document, metadata: nil, terminals: terminals)
        XCTAssertEqual(reading.structure.spaces.map(\.id), ["s", "crew-x"])
        var claimed = reading.structure
        try claimed.claimCrew("crew-x", in: "s", terminals: terminals)
        XCTAssertEqual(claimed.spaces.map(\.id), ["s"])
        let written = try HerdrAppStructure.documents(for: claimed, over: reading.document,
                                                      visibleBefore: reading.visibleAppSpaces, metadata: nil).app
        XCTAssertEqual((written["spaces"] as? [Any])?.count, 1)
        XCTAssertEqual(HerdrAppStructure.addresses(ofSpace: "s", in: written), ["t1", "t2"])
    }

    func testAnOverlongNameDoesNotLoseTheSpaceInWoolooDocument() throws {
        var structure = arranged
        structure.spaces[0].name = String(repeating: "n", count: 600)
        let decoded = try XCTUnwrap(CoreStructure.decode(structure.encoded(over: nil)))
        XCTAssertEqual(decoded.spaces.map(\.id), arranged.spaces.map(\.id))
        XCTAssertEqual(decoded.spaces[0].name.count, 512)
    }

    // MARK: Keeping the app's layout

    private let appSpaceID = "sp" + String(repeating: "a", count: 32)
    private let appTabID = "tb" + String(repeating: "b", count: 32)
    private let otherTabID = "tb" + String(repeating: "c", count: 32)

    private func appID(_ prefix: String, _ digit: Character) -> String { prefix + String(repeating: digit, count: 32) }

    private func appPane(_ digit: Character, _ content: [String: Any], _ more: [String: Any] = [:]) -> [String: Any] {
        more.merging(["id": appID("p", digit), "type": "block", "content": content]) { $1 }
    }

    private func appTerminal(_ digit: Character, _ address: String, _ more: [String: Any] = [:]) -> [String: Any] {
        appPane(digit, ["terminal": address], more)
    }

    private var modPane: [String: Any] {
        appPane("9", ["mod": "markdown", "props": ["path": "/src/notes.md"]], ["size": ["weight": 1.0]])
    }

    private func appTab(_ id: String, _ children: [[String: Any]], _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "name": "", "root": more.merging(["id": id, "type": "row", "children": children]) { $1 }]
    }

    private func appLayout(_ tabs: [[String: Any]]) -> [String: Any] {
        ["spaces": [["id": appSpaceID, "name": "", "folder": "/src", "tabs": tabs]]]
    }

    /// What a write makes of `document` after `change` to the shared arrangement of `live`.
    private func rewrite(_ document: [String: Any], live: [String],
                         _ change: (inout CoreStructure) -> Void) throws -> [String: Any] {
        let terminals = live.map { terminal($0) }
        let shared = CoreStructure.reconciledShared(app: document, metadata: nil, terminals: terminals)
        var structure = shared.structure
        change(&structure)
        HerdrAppStructure.leaveOutTransientLooseTabs(&structure, visibleBefore: shared.visibleAppSpaces,
                                                     terminals: terminals)
        let written = try HerdrAppStructure.encode(structure, over: document, visibleBefore: shared.visibleAppSpaces)
        assertNoDuplicates(written)
        return written
    }

    /// Every node of the written tabs, depth first.
    private func nodes(of document: [String: Any]) -> [[String: Any]] {
        func walk(_ node: [String: Any]) -> [[String: Any]] {
            var below = node["children"] as? [[String: Any]] ?? []
            below += node["floating"] as? [[String: Any]] ?? []
            return [node] + below.flatMap(walk)
        }
        let spaces = document["spaces"] as? [[String: Any]] ?? []
        let tabs = spaces.flatMap { $0["tabs"] as? [[String: Any]] ?? [] }
        return tabs.compactMap { $0["root"] as? [String: Any] }.flatMap(walk)
    }

    /// No node id and no terminal appears twice.
    private func assertNoDuplicates(_ document: [String: Any]) {
        let all = nodes(of: document)
        let ids = all.compactMap { $0["id"] as? String }
        let terminals = all.compactMap { ($0["content"] as? [String: Any])?["terminal"] as? String }
        XCTAssertEqual(ids.count, Set(ids).count, "Duplicate node ids: \(ids)")
        XCTAssertEqual(terminals.count, Set(terminals).count, "Duplicate terminals: \(terminals)")
    }

    private func tabs(of document: [String: Any], space: Int = 0) throws -> [[String: Any]] {
        let spaces = try XCTUnwrap(document["spaces"] as? [[String: Any]])
        return try XCTUnwrap(spaces[space]["tabs"] as? [[String: Any]])
    }

    private func root(of document: [String: Any], tab: Int = 0) throws -> [String: Any] {
        try XCTUnwrap(try tabs(of: document)[tab]["root"] as? [String: Any])
    }

    /// The node with `id` anywhere under `node`.
    private func find(_ id: String, in node: [String: Any]) -> [String: Any]? {
        if node["id"] as? String == id { return node }
        let below = (node["children"] as? [[String: Any]] ?? []) + (node["floating"] as? [[String: Any]] ?? [])
        return below.lazy.compactMap { self.find(id, in: $0) }.first
    }

    private func assertEqual(_ node: [String: Any]?, _ expected: [String: Any], file: StaticString = #filePath,
                             line: UInt = #line) {
        XCTAssertEqual(node.map { $0 as NSDictionary }, expected as NSDictionary, file: file, line: line)
    }

    private func shownRoot(_ document: [String: Any], _ live: Set<String>, tab: Int = 0) -> CoreStructure.Node? {
        HerdrAppStructure.spaces(in: document, live: live, idPrefix: "").first?.tabs[tab].root
    }

    private func split(_ direction: CoreStructure.Direction, _ first: CoreStructure.Node,
                       _ second: CoreStructure.Node, ratio: Double = 0.5) -> CoreStructure.Node {
        .split(direction, ratio: ratio, first: first, second: second)
    }

    func testHerdrAppEncodeKeepsModPanesWhenTheTabIsSplit() throws {
        let document = appLayout([appTab(appTabID, [appTerminal("1", "t1", ["size": ["weight": 1.0]]), modPane])])
        for direction in [CoreStructure.Direction.right, .down] {
            let after = split(direction, .terminal("t1"), .terminal("t2"))
            let written = try rewrite(document, live: ["t1"]) { $0.spaces[0].tabs[0].root = after }
            assertEqual(find(appID("p", "9"), in: try root(of: written)), modPane)
            XCTAssertNotNil(find(appID("p", "1"), in: try root(of: written)), "The split pane keeps its id")
            XCTAssertEqual(shownRoot(written, ["t1", "t2"]), after)
        }
    }

    func testHerdrAppEncodeKeepsPxSizesAndUnknownNodeFields() throws {
        let fixed = appPane("9", ["mod": "board"], ["size": ["px": 320.0], "future": "pane"])
        let column: [String: Any] = [
            "id": appID("s", "7"), "type": "column", "future": "column", "size": ["weight": 2.0],
            "children": [appTerminal("1", "t1"), appTerminal("2", "t2", ["title": "logs"])],
        ]
        let document = appLayout([appTab(appTabID, [column, fixed], ["future": "root"])])
        let after = split(.down, .terminal("t1"), split(.right, .terminal("t2"), .terminal("t3")))
        let written = try rewrite(document, live: ["t1", "t2"]) { $0.spaces[0].tabs[0].root = after }
        XCTAssertEqual(try root(of: written)["future"] as? String, "root")
        let kept = find(appID("s", "7"), in: try root(of: written))
        XCTAssertEqual(kept?["future"] as? String, "column")
        XCTAssertEqual(kept?["size"] as? [String: Double], ["weight": 2])
        assertEqual(find(appID("p", "9"), in: try root(of: written)), fixed)
        XCTAssertEqual(find(appID("p", "2"), in: try root(of: written))?["title"] as? String, "logs")
        XCTAssertEqual(shownRoot(written, ["t1", "t2", "t3"]), after)

        let resized = try rewrite(written, live: ["t1", "t2", "t3"]) {
            $0.spaces[0].tabs[0].root = $0.spaces[0].tabs[0].root.settingRatio(0.3, at: [])
        }
        assertEqual(find(appID("p", "9"), in: try root(of: resized)), fixed)
        XCTAssertEqual(find(appID("s", "7"), in: try root(of: resized))?["future"] as? String, "column")
        XCTAssertEqual(shownRoot(resized, ["t1", "t2", "t3"]),
                       split(.down, .terminal("t1"), split(.right, .terminal("t2"), .terminal("t3")), ratio: 0.3))
    }

    func testHerdrAppEncodeKeepsAPanesFixedSizeAndRefusesToDragIt() throws {
        let document = appLayout([appTab(appTabID, [appTerminal("1", "t1"),
                                                    appTerminal("2", "t2", ["size": ["px": 320.0]])])])
        let written = try rewrite(document, live: ["t1", "t2"]) {
            $0.spaces[0].tabs[0].root = $0.spaces[0].tabs[0].root.splitting("t2", with: "t3", direction: .down)
        }
        let container = try XCTUnwrap((try root(of: written)["children"] as? [[String: Any]])?.last)
        XCTAssertEqual(container["size"] as? [String: Double], ["px": 320], "The split takes the pane's place and size")
        XCTAssertThrowsError(try rewrite(document, live: ["t1", "t2"]) {
            $0.spaces[0].tabs[0].root = $0.spaces[0].tabs[0].root.settingRatio(0.3, at: [])
        }) { XCTAssertEqual($0 as? CoreLayoutRefusal, .fixedSize) }
    }

    func testHerdrAppEncodeKeepsFloatingPanesAndRefusesToSplitOne() throws {
        let float: [String: Any] = ["id": appID("p", "2"), "content": ["terminal": "t2"], "edge": "left"]
        let document = appLayout([appTab(appTabID, [appTerminal("1", "t1")], ["floating": [float]])])
        let written = try rewrite(document, live: ["t1", "t2"]) {
            $0.spaces[0].tabs[0].root = $0.spaces[0].tabs[0].root.splitting("t1", with: "t3", direction: .down)
        }
        assertEqual(find(appID("p", "2"), in: try root(of: written)), float)
        XCTAssertThrowsError(try rewrite(document, live: ["t1", "t2"]) {
            $0.spaces[0].tabs[0].root = $0.spaces[0].tabs[0].root.splitting("t2", with: "t3", direction: .down)
        }) { XCTAssertEqual($0 as? CoreLayoutRefusal, .floating) }
    }

    func testMovingAPaneWithinATabOfThreeKeepsEveryPane() throws {
        let document = appLayout([appTab(appTabID, [appTerminal("1", "t1"), appTerminal("2", "t2"),
                                                    appTerminal("3", "t3"), modPane])])
        let before = try XCTUnwrap(shownRoot(document, ["t1", "t2", "t3"]))
        let after = try XCTUnwrap(before.filtered { $0 != "t1" }).splitting("t3", with: "t1", direction: .right,
                                                                           newFirst: true)
        let written = try rewrite(document, live: ["t1", "t2", "t3"]) { $0.spaces[0].tabs[0].root = after }
        XCTAssertEqual(shownRoot(written, ["t1", "t2", "t3"])?.terminals, ["t2", "t1", "t3"])
        assertEqual(find(appID("p", "9"), in: try root(of: written)), modPane)
        let blocks = nodes(of: written).filter { $0["type"] as? String == "block" }
        XCTAssertEqual(Set(blocks.compactMap { $0["id"] as? String }),
                       Set(["1", "2", "3", "9"].map { appID("p", Character($0)) }))
        XCTAssertEqual(blocks.count, 4)
        for container in nodes(of: written).dropFirst() where container["type"] as? String != "block" {
            let id = try XCTUnwrap(container["id"] as? String)
            XCTAssertEqual(id.count, 33, "A new row or column takes an id like the app's")
            XCTAssertTrue(id.hasPrefix("s"))
        }
    }

    func testARemovedPanesShareGoesToItsNeighbour() throws {
        let document = appLayout([appTab(appTabID, [appTerminal("1", "t1"), appTerminal("2", "t2"),
                                                    appTerminal("3", "t3")])])
        for (closed, weights) in [("t3", [1.0, 2.0]), ("t2", [2.0, 1.0]), ("t1", [2.0, 1.0])] {
            let written = try rewrite(document, live: ["t1", "t2", "t3"]) {
                $0.spaces[0].tabs[0].root = $0.spaces[0].tabs[0].root.filtered { $0 != closed } ?? .terminal(closed)
            }
            let children = try XCTUnwrap(try root(of: written)["children"] as? [[String: Any]])
            XCTAssertEqual(children.map { ($0["size"] as? [String: Double])?["weight"] ?? 1 }, weights, closed)
        }
    }

    func testMovingTheLastTerminalOutLeavesTheTabsModPanes() throws {
        let document = appLayout([appTab(appTabID, [appTerminal("1", "t1"), modPane]),
                                  appTab(otherTabID, [appTerminal("2", "t2")])])
        let written = try rewrite(document, live: ["t1", "t2"]) {
            $0.spaces[0].tabs.remove(at: 0)
            $0.spaces[0].tabs[0].root = $0.spaces[0].tabs[0].root.splitting("t2", with: "t1", direction: .right)
        }
        XCTAssertEqual(try tabs(of: written).map { $0["id"] as? String }, [appTabID, otherTabID])
        let left = try XCTUnwrap(try root(of: written)["children"] as? [[String: Any]])
        XCTAssertEqual(left.count, 1)
        var wider = modPane
        wider["size"] = ["weight": 2.0]
        assertEqual(left.first, wider)
        XCTAssertNotNil(find(appID("p", "1"), in: try root(of: written, tab: 1)), "The moved pane keeps its id")

        let closed = try rewrite(document, live: ["t1", "t2"]) { $0.spaces[0].tabs.remove(at: 0) }
        XCTAssertEqual(try tabs(of: closed).map { $0["id"] as? String }, [otherTabID], "Closing a tab closes it whole")
    }

    func testEmptyingASpaceKeepsTheTabsWoolooDoesNotShow() throws {
        let mods = appTab(otherTabID, [modPane])
        var document = appLayout([appTab(appTabID, [appTerminal("1", "t1")]), mods])
        let second: [String: Any] = ["id": appID("sp", "d"), "name": "", "tabs": [appTab(appID("tb", "e"), [appTerminal("2", "t2")])]]
        document["spaces"] = (document["spaces"] as? [[String: Any]] ?? []) + [second]

        let closed = try rewrite(document, live: ["t1", "t2"]) { $0.spaces[0].tabs.removeAll() }
        XCTAssertEqual(try tabs(of: closed).map { $0["id"] as? String }, [otherTabID])

        let moved = try rewrite(document, live: ["t1", "t2"]) {
            let tab = $0.spaces[0].tabs.remove(at: 0)
            $0.spaces[1].tabs.append(tab)
            $0.removeEmptySpaces()
        }
        XCTAssertEqual(try tabs(of: moved).map { $0["id"] as? String }, [otherTabID])
        XCTAssertEqual(try tabs(of: moved, space: 1).map { $0["id"] as? String }, [appID("tb", "e"), appTabID])

        let spaceClosed = try rewrite(document, live: ["t1", "t2"]) { $0.spaces.remove(at: 0) }
        XCTAssertEqual((spaceClosed["spaces"] as? [[String: Any]])?.map { $0["id"] as? String }, [appID("sp", "d")])
    }

    func testOverlongNamesSurviveUnrelatedWrites() throws {
        let long = String(repeating: "n", count: 600)
        var first = appTab(appTabID, [appTerminal("1", "t1")])
        first["name"] = long
        var document = appLayout([first, appTab(otherTabID, [appTerminal("2", "t2")])])
        var spaces = try XCTUnwrap(document["spaces"] as? [[String: Any]])
        spaces[0]["name"] = long
        document["spaces"] = spaces

        let written = try rewrite(document, live: ["t1", "t2"]) { $0.spaces[0].tabs[1].name = "logs" }
        XCTAssertEqual((written["spaces"] as? [[String: Any]])?.first?["name"] as? String, long)
        XCTAssertEqual(try tabs(of: written).map { $0["name"] as? String }, [long, "logs"])

        let renamed = try rewrite(document, live: ["t1", "t2"]) {
            $0.spaces[0].name = "short"
            $0.spaces[0].automaticName = false
        }
        XCTAssertEqual((renamed["spaces"] as? [[String: Any]])?.first?["name"] as? String, "short")
    }

    func testOnlyAnEmptyOrWellFormedHerdrAppDocumentIsWritten() {
        for readable in [nil, NSNull(), [String: Any](), ["spaces": [Any]()]] as [Any?] {
            XCTAssertTrue(HerdrAppStructure.isReadable(readable), "\(String(describing: readable))")
        }
        for broken in ["no", [1], ["spaces": "no"], ["spaces": NSNull()]] as [Any] {
            XCTAssertFalse(HerdrAppStructure.isReadable(broken), "\(broken)")
            XCTAssertThrowsError(try HerdrAppStructure.encode(CoreStructure(), over: broken, visibleBefore: [])) {
                XCTAssertEqual($0 as? CoreLayoutRefusal, .unreadable)
            }
        }
    }
}
