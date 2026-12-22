import XCTest
@testable import wooloo

/// Phase 1 of `crew-remote-hosts` changes nothing for a crew that has no role on another machine
/// (tasks 1.3 and 1.4): the crew's id and labels, the plan, the parameters of a launch, the terminals a plan
/// reads and the files on disk are what they were, whether the hosts file is absent or places nothing, and
/// reading it creates nothing. One that is there and cannot be read stops a plan and a start.
///
/// The recorded behavior of the planner and the launcher against herdr-crew is `CrewPlannerTests` and
/// `CrewLauncherTests`'s (golden fixtures under `Fixtures/Crew`); this file compares the same code with
/// itself across the hosts states, in **one project** (so its id, its paths and its files are the same in every
/// run and nothing is normalized), with the random parts of a start (conversation ids, launch nonces, time)
/// fixed and a fresh core for each run, and pins what the launch asks of core by key.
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

    /// A repository with the `start` fixtures' crew. Every run in it starts from the same files.
    private struct Project {
        let base: String
        let root: String
        let common: String
        let cli: URL
        let runtime: URL
        var hostsPath: String { common + "/" + CrewHosts.file }
    }

    /// A core and a start's tools with the random parts counted from zero: what one run does, in the project.
    private struct Run {
        let project: Project
        let core: FakeCore
        let connection: CoreConnection
        let tools: CrewLauncher.Tools

        func plan() throws -> CrewReply {
            try CrewPlanner.planReply(root: project.root, appSpace: nil, fresh: false, freshRoles: [], session: "crew-test", on: connection, host: tools.host)
        }

        /// Starts as the Crew sheet does: with the token of `plan` and the fingerprint of its Claude options, which the person
        /// confirms (every Claude crew has some: the default mode is Auto, #502).
        func start(_ plan: CrewReply) throws -> CrewReply {
            try CrewLauncher.start(root: project.root, space: "space-1", appSpace: nil, preview: plan.preview, revision: nil,
                                   acceptedOptions: plan.claude?.fingerprint, freshRoles: [], on: connection, hc: "/usr/local/bin/hc", session: "crew-test",
                                   crewCLI: project.cli, runtimeRoot: project.runtime, cancellation: nil, tools: tools)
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
        let realRoot = try XCTUnwrap(realpath(root, nil).map { String(cString: $0) })
        let common = try Self.git(realRoot, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        return Project(base: base, root: realRoot, common: common, cli: cli, runtime: URL(fileURLWithPath: base + "/runtime"))
    }

    /// A fresh core, connection and counters for one run in `project`.
    private func run(_ project: Project) throws -> Run {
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
        return Run(project: project, core: core, connection: connection, tools: tools)
    }

    /// Takes away what a start made, so that the next run in the project starts as the first did: the crew's own
    /// files in the checkout and in the common directory, apart from the manifest and from the hosts file.
    private func reset(_ project: Project) throws {
        let fileManager = FileManager.default
        for name in try fileManager.contentsOfDirectory(atPath: project.root + "/.herdr") where name != "crew.toml" {
            try fileManager.removeItem(atPath: project.root + "/.herdr/" + name)
        }
        for name in try fileManager.contentsOfDirectory(atPath: project.common) where name.contains("crew") && name != CrewHosts.file {
            try fileManager.removeItem(atPath: project.common + "/" + name)
        }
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

    /// Everything a start leaves under the checkout (not `.git`), by path, with its text.
    private func files(_ project: Project) throws -> [String: String] {
        var found: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(atPath: project.root)
        while let relative = enumerator?.nextObject() as? String {
            if relative == ".git" || relative.hasPrefix(".git/") { continue }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: project.root + "/" + relative, isDirectory: &isDirectory), !isDirectory.boolValue
            else { continue }
            found[relative] = String(decoding: FileManager.default.contents(atPath: project.root + "/" + relative) ?? Data(), as: UTF8.self)
        }
        return found
    }

    private func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// What the plan says, token included: the project is the same, so the token is too.
    private func words(_ reply: CrewReply) -> [String] {
        ["crew=\(reply.crew)", "supported=\(reply.supported)", "roles=\(reply.roles.map(\.name))",
         "actions=\(reply.actions.map { "\($0.role):\($0.action)" })", "steps=\(reply.steps ?? [])", "warnings=\(reply.warnings)",
         "instances=\(reply.instances.map { "\($0.role):\($0.address):\($0.session ?? "-")" })", "preview=\(reply.preview ?? "-")"]
    }

    private struct Observation: Equatable {
        var plan: [String]
        /// What the person confirms before the start: the same in every state of the hosts file.
        var confirmed: String?
        var start: [String]
        var runs: [String]
        var sent: [String]
        var terminals: [String]
        var files: [String: String]
        var crewFiles: [String: Data]
    }

    /// Plans, starts with that plan's token and records what the run did and left.
    private func observe(_ project: Project) throws -> Observation {
        let run = try run(project)
        let plan = try run.plan()
        let reply = try run.start(plan)
        let terminals = run.core.lock.withLock { run.core.terminals }
        let sent = run.core.lock.withLock { run.core.sent }
        return Observation(
            plan: words(plan), confirmed: plan.claude?.fingerprint, start: words(reply),
            runs: run.core.callsTo("terminal.run").map { json($0.params) },
            sent: sent.keys.sorted().flatMap { address in (sent[address] ?? []).map { "\(address): \($0)" } },
            terminals: terminals.map { "\($0.address) \(json($0.labels))" },
            files: try files(project), crewFiles: try crewFiles(project))
    }

    // MARK: 1.4: the same with and without a hosts file

    /// What the hosts file holds in a run, and what that run must leave of it.
    private enum State {
        case absent
        case text(String)
    }

    private func apply(_ state: State, _ project: Project) throws {
        switch state {
        case .absent: try? FileManager.default.removeItem(atPath: project.hostsPath)
        case .text(let text): try text.write(toFile: project.hostsPath, atomically: true, encoding: .utf8)
        }
    }

    /// One project, run again and again through every state of the hosts file, written, rewritten and removed
    /// between the runs, each with a fresh core: nothing a start does or says differs from the first run.
    func testAStartIsTheSameWhateverTheHostsFileHolds() throws {
        let project = try project()
        let baseline = try observe(project)
        XCTAssertNotNil(baseline.confirmed, "a Claude crew always has options to confirm: the default mode")
        XCTAssertEqual(baseline.start.first, "crew=\(CrewPlanner.crewID(root: project.root))")
        XCTAssertEqual(baseline.start.last?.hasPrefix("preview=-"), true, "a start leaves no plan to confirm")
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.hostsPath), "a start never creates the hosts file")

        let hubOnly = CrewHosts(hub: "fx-lead").encode()
        let states: [(String, State)] = [
            // A file that places a role on a machine is not here: since phase 2 it changes a plan, on purpose, and
            // `testAPlacedRoleIsTheOnlyThingThatChangesAPlan` says exactly how.
            // The long-lived regression of 1.4: a hub chosen and nothing placed is a crew with no remote role.
            ("a hub and no placement", .text(hubOnly)),
            // One that cannot be read is not here either: `testAHostsFileThatCannotBeReadPlansAndStartsNothing`.
            ("removed", .absent),
        ]
        for (name, state) in states {
            try reset(project)
            try apply(state, project)
            let held = FileManager.default.contents(atPath: project.hostsPath)
            XCTAssertEqual(try observe(project), baseline, name)
            XCTAssertEqual(FileManager.default.contents(atPath: project.hostsPath), held, "\(name): a start neither writes nor creates it")
        }
    }

    /// Phase 2: a role the hosts file places on a machine is the one thing that changes a plan. With a machine this core does
    /// not know, the lead is planned and started as it was, and the role is left alone with the reason, which `hc machine add` fixes.
    func testAPlacedRoleIsTheOnlyThingThatChangesAPlan() throws {
        let project = try project()
        let baseline = try observe(project)
        try reset(project)
        try apply(.text(try placedFile()), project)
        let run = try run(project)
        run.core.update { $0.version = "0.1.23" }
        let plan = try run.plan()
        XCTAssertEqual(plan.actions.map(\.role), ["fx-lead", "fx-dev"])
        XCTAssertEqual(plan.actions.map(\.action), ["create", "skip"])
        XCTAssertEqual(plan.warnings.count, 1)
        XCTAssertTrue(plan.warnings.first?.contains("build-box is not among the machines of this core") == true, "\(plan.warnings)")
        XCTAssertNil(plan.consents, "Nothing is asked for a role that does not start")
        _ = try run.start(plan)
        XCTAssertEqual(run.core.callsTo("terminal.run").map { json($0.params) }, [baseline.runs[0]],
                       "The lead's terminal is made exactly as before")
        XCTAssertEqual(run.core.callsTo("terminal.run").count, 1)
    }

    func testAPlanDoesNotChangeWhenAHostsFileAppearsAndCreatesNothing() throws {
        let project = try project()
        let run = try run(project)
        let before = try words(run.plan())
        let listing = try FileManager.default.contentsOfDirectory(atPath: project.common).sorted()
        XCTAssertFalse(listing.contains(CrewHosts.file))

        // A file that places a role is not here: it changes a plan, on purpose (`testAPlacedRoleIsTheOnlyThingThatChangesAPlan`).
        for state in [State.text(CrewHosts(hub: "fx-lead").encode()), .absent] {
            try apply(state, project)
            XCTAssertEqual(try words(run.plan()), before, "the plan, with the token a start checks, is the same")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project.common).sorted(), listing,
                       "planning left nothing behind: no hosts file, no lock")
    }

    /// Nobody can tell which roles it places, so nothing is planned or started, and nothing is written; without it all is as before.
    func testAHostsFileThatCannotBeReadPlansAndStartsNothing() throws {
        let project = try project()
        let run = try run(project)
        let plan = try run.plan()
        let listing = try FileManager.default.contentsOfDirectory(atPath: project.common).sorted()
        for text in ["garbage", "", "{ not the format", #"{"format":2,"machines":{}}"#] {
            try apply(.text(text), project)
            XCTAssertThrowsError(try run.plan(), text) { XCTAssertTrue($0 is CrewHostsStore.Unreadable, "\(text): \($0)") }
            XCTAssertThrowsError(try run.start(plan), text) { XCTAssertTrue($0 is CrewHostsStore.Unreadable, "\(text): \($0)") }
            XCTAssertEqual(FileManager.default.contents(atPath: project.hostsPath), Data(text.utf8), "it is left as it is")
            XCTAssertEqual(run.core.callsTo("terminal.run").count, 0, text)
        }
        try apply(.absent, project)
        XCTAssertEqual(try words(run.plan()), try words(plan))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project.common).sorted().filter { $0 != CrewProjectLock.fileName },
                       listing.filter { $0 != CrewProjectLock.fileName })
    }

    func testReadingTheHostsFileCreatesNothing() throws {
        let project = try project()
        let run = try run(project)
        _ = try run.start(run.plan())
        let listing = try FileManager.default.contentsOfDirectory(atPath: project.common).sorted()
        XCTAssertEqual(try CrewHostsStore.readable(root: project.root, host: run.tools.host), CrewHosts())
        XCTAssertEqual(CrewHostsStore.read(path: project.hostsPath), CrewHosts())
        XCTAssertEqual(CrewHostsStore.load(path: project.hostsPath), .missing)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project.common).sorted(), listing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.hostsPath))
        // Through the project's own Git: the file written in the common directory is the one it reads.
        try placedFile().write(toFile: project.hostsPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(try CrewHostsStore.readable(root: project.root, host: run.tools.host).machine(of: "fx-dev"), "build-box")
    }

    func testTheLaunchAsksCoreForALocalKeptShellAndNothingOfAMachine() throws {
        let project = try project()
        // A hub chosen and nothing placed: a crew with no role on a machine.
        try CrewHosts(hub: "fx-lead").encode().write(toFile: project.hostsPath, atomically: true, encoding: .utf8)
        let run = try run(project)
        _ = try run.start(run.plan())
        let runs = run.core.callsTo("terminal.run")
        XCTAssertEqual(runs.count, 2)
        for call in runs {
            XCTAssertEqual(Set(call.params.keys), ["argv", "cwd", "keep", "labels", "no_notify", "no_parent"], "no `on`, `caller` or `parent`")
            XCTAssertEqual(call.params["no_parent"] as? Bool, true)
            XCTAssertEqual(call.params["keep"] as? Bool, true)
            XCTAssertEqual(call.params["no_notify"] as? Bool, true)
            XCTAssertEqual(call.params["cwd"] as? String, project.root)
        }
        for terminal in run.core.lock.withLock({ run.core.terminals }) {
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
        let run = try run(project)
        _ = try run.start(run.plan())
        let crew = CrewPlanner.crewID(root: project.root)
        let listed = run.core.lock.withLock { run.core.terminals }.map { CrewPlanTerminal(address: $0.address, labels: $0.labels) }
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
