import XCTest
@testable import wooloo

/// Phase 1 of `crew-remote-hosts` changes nothing for a crew that has no role on another machine
/// (tasks 1.3 and 1.4): the crew's id and labels, the plan, the parameters of a launch, the terminals a plan
/// reads and the files on disk are what they were, whether the hosts file is absent, holds a placed role
/// or is unreadable, and reading it creates nothing.
///
/// The recorded behavior of the planner and the launcher against herdr-crew is `CrewPlannerTests` and
/// `CrewLauncherTests`'s (golden fixtures under `Fixtures/Crew`); this file compares the same code with
/// itself across the hosts states, with the random parts of a start (conversation ids, launch nonces,
/// time) fixed so that the outputs can be equal, and pins what the launch asks of core by key.
final class CrewHostsNoChangeTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Crew")

    private var directories: [URL] = []
    private var connections: [CoreConnection] = []

    override func tearDown() {
        for connection in connections { connection.close() }
        connections = []
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    // MARK: Scaffolding

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
    }

    private struct Project {
        let base: String
        let root: String
        let common: String
        let core: FakeCore
        let connection: CoreConnection
        let cli: URL
        let runtime: URL
        let tools: CrewLauncher.Tools

        var hostsPath: String { common + "/" + CrewHosts.file }

        func plan() throws -> CrewReply {
            try CrewPlanner.planReply(root: root, appSpace: nil, fresh: false, freshRoles: [], on: connection, host: tools.host)
        }

        func start(preview: String?) throws -> CrewReply {
            try CrewLauncher.start(root: root, space: "space-1", appSpace: nil, preview: preview, revision: nil, acceptedOptions: nil,
                                   freshRoles: [], on: connection, hc: "/usr/local/bin/hc", session: "crew-test", crewCLI: cli,
                                   runtimeRoot: runtime, cancellation: nil, tools: tools)
        }
    }

    @discardableResult
    private static func git(_ directory: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", directory] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"] { environment[key] = nil }
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let problem = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CrewBoardReader.Failure("git \(arguments.joined(separator: " ")) failed: \(String(decoding: problem, as: UTF8.self))")
        }
        let text = String(decoding: data, as: UTF8.self)
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    private func realDirectory(_ prefix: String) throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return try XCTUnwrap(realpath(url.path, nil).map { String(cString: $0) })
    }

    /// A repository with the `start` fixtures' crew, a core, and a start whose random parts are counted.
    private func project() throws -> Project {
        let base = try realDirectory("wooloo-hosts-nochange")
        let root = base + "/repo"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try Self.git(root, ["init", "-q", "-b", "main"])
        try Self.git(root, ["config", "user.email", "t@example.com"])
        try Self.git(root, ["config", "user.name", "T"])
        try Self.git(root, ["commit", "-q", "--allow-empty", "-m", "first"])
        try FileManager.default.createDirectory(atPath: root + "/.herdr", withIntermediateDirectories: true)
        let manifest = try String(contentsOf: Self.fixtures.appendingPathComponent("start/files-start/.herdr/crew.toml"), encoding: .utf8)
        try manifest.write(toFile: root + "/.herdr/crew.toml", atomically: true, encoding: .utf8)
        let cli = URL(fileURLWithPath: base + "/wooloo-crew")
        try "#!/bin/sh\nexit 0\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)

        let core = FakeCore()
        core.tracksShells = true
        let connection = CoreConnection(transport: core.connect())
        try connection.open()
        connections.append(connection)
        var tools = CrewLauncher.Tools(
            host: CrewBoardHost(
                validate: { root, relative, kind in
                    switch CrewManifest.validatePath(root: root, relative: relative, kind: kind == .file ? .file : .directory) {
                    case .success(let path): .success(path)
                    case .failure(let problem): .failure(CrewBoardReader.Failure(problem.message))
                    }
                },
                git: { directory, arguments in try Self.git(directory, arguments) },
                parseManifest: { _, _ in .failure(CrewBoardReader.Failure("unused")) }),
            git: { directory, arguments, _, _ in
                do { return try Self.git(directory, arguments) } catch let failure as CrewBoardReader.Failure {
                    throw CrewLauncher.Failure(failure.message)
                }
            },
            shell: { "/bin/zsh" })
        tools.timing = CrewLauncher.Timing(shellWait: 1, readyWait: 2, exitGrace: 0.05, poll: 0.001, lockWait: 0.3, fetch: 20, worktree: 20)
        let uuids = Counter(), nonces = Counter()
        tools.uuid = { String(format: "00000000-0000-4000-8000-%012ld", uuids.next()) }
        tools.hex = { count in String(format: "%0\(count * 2)llx", nonces.next()) }
        tools.now = { "2026-12-21T00:00:00Z" }
        let realRoot = try XCTUnwrap(realpath(root, nil).map { String(cString: $0) })
        let common = try Self.git(realRoot, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        return Project(base: base, root: realRoot, common: common, core: core, connection: connection, cli: cli,
                       runtime: URL(fileURLWithPath: base + "/runtime"), tools: tools)
    }

    /// The hosts file of a crew with the lead's `fx-dev` placed on a machine.
    private func placedFile() throws -> String {
        try CrewHosts(hub: "fx-lead").placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo", session: "crew-test").encode()
    }

    /// What is in the project's common Git directory that is Crew's, by name, with the bytes of each file.
    private func crewFiles(_ project: Project) throws -> [String: Data] {
        var found: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: project.common).sorted()
        where name.contains("crew") && name != CrewHosts.file {
            found[name] = FileManager.default.contents(atPath: project.common + "/" + name) ?? Data()
        }
        return found
    }

    /// Everything a start leaves under the checkout (not `.git`), as text with the paths of this project
    /// replaced, so that two projects can be compared.
    private func files(_ project: Project) throws -> [String: String] {
        var found: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(atPath: project.root)
        while let relative = enumerator?.nextObject() as? String {
            if relative == ".git" || relative.hasPrefix(".git/") { continue }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: project.root + "/" + relative, isDirectory: &isDirectory), !isDirectory.boolValue
            else { continue }
            let data = FileManager.default.contents(atPath: project.root + "/" + relative) ?? Data()
            found[relative] = normalize(String(decoding: data, as: UTF8.self), project)
        }
        return found
    }

    private func normalize(_ text: String, _ project: Project) -> String {
        text.replacingOccurrences(of: project.root, with: "{ROOT}").replacingOccurrences(of: project.base, with: "{BASE}")
    }

    private func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// What the plan says, without the token that hashes the checkout's path.
    private func words(_ reply: CrewReply) -> [String] {
        ["crew=\(reply.crew)", "supported=\(reply.supported)", "roles=\(reply.roles.map(\.name))",
         "actions=\(reply.actions.map { "\($0.role):\($0.action)" })", "steps=\(reply.steps ?? [])", "warnings=\(reply.warnings)",
         "instances=\(reply.instances.map { "\($0.role):\($0.address):\($0.session ?? "-")" })", "preview=\(reply.preview != nil)"]
    }

    private struct Observation: Equatable {
        var plan: [String]
        var start: [String]
        var runs: [String]
        var sent: [String]
        var terminals: [String]
        var files: [String: String]
        var crewFiles: [String: Data]
    }

    private func observe(_ project: Project) throws -> Observation {
        let plan = try project.plan()
        let reply = try project.start(preview: plan.preview)
        let terminals = project.core.lock.withLock { project.core.terminals }
        let sent = project.core.lock.withLock { project.core.sent }
        return Observation(
            plan: words(plan), start: words(reply),
            runs: project.core.callsTo("terminal.run").map { normalize(json($0.params), project) },
            sent: sent.keys.sorted().flatMap { address in (sent[address] ?? []).map { normalize("\(address): \($0)", project) } },
            terminals: terminals.map { normalize("\($0.address) \(json($0.labels))", project) },
            files: try files(project), crewFiles: try crewFiles(project))
    }

    // MARK: 1.4: the same with and without a hosts file

    func testAStartIsTheSameWithNoHostsFileAPlacedRoleOrAFileThatCannotBeRead() throws {
        let plain = try project()
        let placed = try project()
        try placedFile().write(toFile: placed.hostsPath, atomically: true, encoding: .utf8)
        let broken = try project()
        try "{ not the format".write(toFile: broken.hostsPath, atomically: true, encoding: .utf8)

        let baseline = try observe(plain)
        XCTAssertEqual(baseline.start.first, "crew=\(CrewPlanner.crewID(root: plain.root))")
        XCTAssertEqual(try observe(placed), baseline, "a role placed in the hosts file changes nothing yet")
        XCTAssertEqual(try observe(broken), baseline)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plain.hostsPath), "a start never creates the hosts file")
        XCTAssertEqual(try String(contentsOfFile: placed.hostsPath, encoding: .utf8), try placedFile(), "nor rewrites it")
        XCTAssertEqual(try String(contentsOfFile: broken.hostsPath, encoding: .utf8), "{ not the format")
    }

    func testAPlanDoesNotChangeWhenAHostsFileAppearsAndCreatesNothing() throws {
        let project = try project()
        let before = try words(project.plan())
        let token = try project.plan().preview
        let listing = try FileManager.default.contentsOfDirectory(atPath: project.common).sorted()
        XCTAssertFalse(listing.contains(CrewHosts.file))

        try placedFile().write(toFile: project.hostsPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(try words(project.plan()), before)
        XCTAssertEqual(try project.plan().preview, token, "the token of a plan, which a start checks, is the same")
        try "garbage".write(toFile: project.hostsPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(try words(project.plan()), before)

        try FileManager.default.removeItem(atPath: project.hostsPath)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project.common).sorted(), listing,
                       "planning left nothing behind: no hosts file, no lock")
    }

    func testReadingTheHostsFileCreatesNothing() throws {
        let project = try project()
        _ = try project.start(preview: project.plan().preview)
        let listing = try FileManager.default.contentsOfDirectory(atPath: project.common).sorted()
        XCTAssertEqual(CrewHostsStore.read(root: project.root, host: project.tools.host), CrewHosts())
        XCTAssertEqual(CrewHostsStore.read(path: project.hostsPath), CrewHosts())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project.common).sorted(), listing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.hostsPath))
        // Through the project's own Git: the file written in the common directory is the one it reads.
        try placedFile().write(toFile: project.hostsPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewHostsStore.read(root: project.root, host: project.tools.host).machine(of: "fx-dev"), "build-box")
    }

    func testTheLaunchAsksCoreForALocalKeptShellAndNothingOfAMachine() throws {
        let project = try project()
        try placedFile().write(toFile: project.hostsPath, atomically: true, encoding: .utf8)
        _ = try project.start(preview: project.plan().preview)
        let runs = project.core.callsTo("terminal.run")
        XCTAssertEqual(runs.count, 2)
        for run in runs {
            XCTAssertEqual(Set(run.params.keys), ["argv", "cwd", "keep", "labels", "no_notify", "no_parent"], "no `on`, `caller` or `parent`")
            XCTAssertEqual(run.params["no_parent"] as? Bool, true)
            XCTAssertEqual(run.params["keep"] as? Bool, true)
            XCTAssertEqual(run.params["no_notify"] as? Bool, true)
            XCTAssertEqual(run.params["cwd"] as? String, project.root)
        }
        for terminal in project.core.lock.withLock({ project.core.terminals }) {
            XCTAssertTrue(terminal.labels.keys.allSatisfy { !$0.hasPrefix("crew.hub") && !$0.hasPrefix("crew.machine") }, "\(terminal.labels)")
            XCTAssertFalse(terminal.address.contains("/"), "every role runs on this core")
        }
    }

    // MARK: 1.3: the crew's id

    func testTheCrewIdIsTheHashOfTheCheckoutsPathAsItWas() {
        // herdr-crew's `space_id`: "crew-" and the FNV-1a of the canonical path, 16 hex digits.
        XCTAssertEqual(CrewPlanner.crewID(root: "/wooloo-nonexistent/clone-a"), "crew-61c843655b471433")
        XCTAssertEqual(CrewPlanner.crewID(root: "/wooloo-nonexistent/clone-b"), "crew-61c844655b4715e6")
        XCTAssertEqual(CrewRoot.crewID(root: "/wooloo-nonexistent/clone-a"), CrewPlanner.crewID(root: "/wooloo-nonexistent/clone-a"))
        XCTAssertEqual(CrewManifestTransition.crewID(root: "/wooloo-nonexistent/clone-a"), "crew-61c843655b471433")
    }

    func testTwoClonesOfARepositoryKeepDifferentIdsAndAHostsFileDoesNotChangeEither() throws {
        let one = try project(), two = try project()
        let (idOne, idTwo) = (CrewPlanner.crewID(root: one.root), CrewPlanner.crewID(root: two.root))
        XCTAssertNotEqual(idOne, idTwo)
        try placedFile().write(toFile: one.hostsPath, atomically: true, encoding: .utf8)
        try placedFile().write(toFile: two.hostsPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewPlanner.crewID(root: one.root), idOne)
        XCTAssertEqual(CrewPlanner.crewID(root: two.root), idTwo)
        // The id is the hash of the path alone: nothing the hosts file says enters it.
        XCTAssertEqual(idOne, "crew-" + CrewRoot.shortKey(one.root))
    }

    func testALinkToACheckoutHasTheCheckoutsId() throws {
        let project = try project()
        let link = project.base + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: project.root)
        XCTAssertEqual(CrewPlanner.crewID(root: link), CrewPlanner.crewID(root: project.root))
    }

    func testTheLabelsAStartGivesAreTheCrewsIdAndTheCrewTerminalsOfAPlanAreTheSameWithAHostsFile() throws {
        let project = try project()
        _ = try project.start(preview: project.plan().preview)
        let crew = CrewPlanner.crewID(root: project.root)
        let listed = project.core.lock.withLock { project.core.terminals }.map { CrewPlanTerminal(address: $0.address, labels: $0.labels) }
        XCTAssertEqual(listed.compactMap { $0.label("crew.project") }, [crew, crew])
        let before = CrewPlanner.crewTerminals(listed, crew: crew)
        XCTAssertEqual(before.count, 2)
        try placedFile().write(toFile: project.hostsPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewPlanner.crewTerminals(listed, crew: crew), before)
        // Terminals of another machine, an address with a `/`, are not read by a plan, as before.
        let remote = listed + [CrewPlanTerminal(address: "build-box/t1", labels: ["crew.project": crew])]
        XCTAssertEqual(CrewPlanner.crewTerminals(remote, crew: crew), before)
        // One made before the `crew.project` label is the crew of the Space named after the project.
        let older = CrewPlanTerminal(address: "t9", labels: ["herdr.space": crew])
        XCTAssertEqual(CrewPlanner.crew(of: older), crew)
    }
}
