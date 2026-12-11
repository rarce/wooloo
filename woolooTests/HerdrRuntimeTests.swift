import XCTest
import CryptoKit
@testable import wooloo

final class HerdrRuntimeTests: XCTestCase {
    private var root: URL!
    private var helper: URL!
    private var servers: [FakeHerdrServer] = []

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/private/tmp/xh-runtime-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        helper = root.appendingPathComponent("bundled-herdr")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
    }

    override func tearDownWithError() throws {
        servers.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: root)
    }

    private func service(readyTimeout: TimeInterval = 12,
                         launcher: @escaping HerdrRuntimeService.Launcher = { _, _, _, _, _ in
        XCTFail("A live server must not be launched again")
    }) -> HerdrRuntimeService {
        HerdrRuntimeService(supportRoot: root.appendingPathComponent("support"), configRoot: root.appendingPathComponent("config"),
                            bundledExecutable: helper, environment: ["PATH": "", "SHELL": "/bin/sh"],
                            readyTimeout: readyTimeout, launcher: launcher)
    }

    private var installedHelper: URL { HerdrRuntimePaths.installedExecutable(in: root.appendingPathComponent("support")) }

    private var sessionLog: URL {
        HerdrRuntimeService.logURL(supportRoot: root.appendingPathComponent("support"),
                                   configRoot: root.appendingPathComponent("config"), session: "wooloo-ui-test")
    }

    /// A launcher whose server answers at once, as launchd's would shortly after.
    private func servingLauncher(_ box: RuntimeLaunchBox) -> HerdrRuntimeService.Launcher {
        let path = socketPath
        return { executable, _, _, _, _ in
            box.launches += 1
            box.executable = executable
            box.server = try FakeHerdrServer(path: path) { method, _ in
                method == "ping" ? ["result": ["type": "pong", "capabilities": ["endpoint_protocol_generation": 1]]]
                    : fakeSnapshot()
            }
        }
    }

    private func isolatedDefaults() -> UserDefaults {
        let suite = "wooloo-setup-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return defaults
    }

    /// Settings of an install whose setup chose the included Herdr.
    private func managedDefaults() -> UserDefaults {
        let defaults = isolatedDefaults()
        defaults.set(true, forKey: HerdrRuntimePaths.completedKey)
        defaults.set("wooloo-ui-test", forKey: HerdrRuntimePaths.managedSessionKey)
        defaults.set(root.appendingPathComponent("old-version/herdr").path, forKey: HerdrRuntimePaths.executableKey)
        return defaults
    }

    @MainActor
    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition(), what)
    }

    private var socketPath: String { HerdrRuntimePaths.socket(in: root.appendingPathComponent("config"), session: "wooloo-ui-test") }

    private func server(generation: Int = 1, snapshot: [String: Any] = fakeSnapshot()) throws -> FakeHerdrServer {
        let server = try FakeHerdrServer(path: socketPath) { method, _ in
            if method == "ping" { return self.health(generation: generation) }
            if method == "session.snapshot" { return snapshot }
            return ["error": ["message": "Unexpected request: \(method)"]]
        }
        servers.append(server)
        return server
    }

    private func health(generation: Int = 1) -> [String: Any] {
        ["result": ["type": "pong", "capabilities": ["endpoint_protocol_generation": generation]]]
    }

    func testSessionDiscoveryDoesNotInterpretConnectionErrorsAsStoppedServers() throws {
        let json = Data(#"[{"name":"blocked","running":false,"connection_error":"Permission denied"},{"name":"stopped","running":false},{"name":"live","running":true}]"#.utf8)
        let sessions = try JSONDecoder().decode([HerdrLocalSession].self, from: json)
        XCTAssertFalse(sessions[0].isVerifiedStopped)
        XCTAssertEqual(sessions[0].status, "State not verified")
        XCTAssertTrue(sessions[1].isVerifiedStopped)
        XCTAssertFalse(sessions[2].isVerifiedStopped)
        XCTAssertTrue(HerdrSessionName.isValid("release.1"))
        XCTAssertFalse(HerdrSessionName.isValid(".."))
        XCTAssertFalse(HerdrSessionName.isValid("../default"))
    }

    func testInstallRepairsModifiedBinaryAndPreservesExecutablePermissions() async throws {
        let runtime = service()
        let installed = try await runtime.installBundledExecutable()
        XCTAssertEqual(try Data(contentsOf: installed), try Data(contentsOf: helper))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installed.path))
        let before = try FileManager.default.attributesOfItem(atPath: installed.path)[.modificationDate] as? Date
        _ = try await runtime.installBundledExecutable()
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: installed.path)[.modificationDate] as? Date, before)
        try Data("corrupt".utf8).write(to: installed)
        _ = try await runtime.installBundledExecutable()
        XCTAssertEqual(try Data(contentsOf: installed), try Data(contentsOf: helper))
    }

    func testMissingBundledBinaryReportsRepairInsteadOfInstallingAnExternalBinary() async throws {
        try FileManager.default.removeItem(at: helper)
        do {
            _ = try await service().installBundledExecutable()
            XCTFail("Missing binary should fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("missing its bundled Herdr"))
        }
    }

    func testHealthyExistingServerIsReusedWithoutDuplicatingItsWorkspace() async throws {
        let running = try server()
        try await service().ensureServer(executable: helper, session: "wooloo-ui-test", folder: root)
        XCTAssertEqual(running.requests.map(\.method), ["ping", "session.snapshot"])
    }

    func testIncompatibleServerIsNeverReplaced() async throws {
        let running = try server(generation: 2)
        do {
            try await service().ensureServer(executable: helper, session: "wooloo-ui-test", folder: root)
            XCTFail("Incompatible endpoint should fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("terminal endpoint"))
        }
        XCTAssertEqual(running.requests.map(\.method), ["ping"])
    }

    /// Setup blocks on sockets, files and `launchctl`, so it runs on the service's own queue
    /// rather than Swift's cooperative threads.
    func testSetupRunsOnTheServicesOwnQueue() async throws {
        let label = Locked<String?>(nil)
        let runtime = service(launcher: { _, _, _, _, _ in
            label.value = String(cString: __dispatch_queue_get_label(nil))
            throw HerdrRuntimeError.message("stop here")
        })
        do {
            try await runtime.ensureServer(executable: helper, session: "wooloo-ui-test")
            XCTFail("The launcher's error ends setup")
        } catch {
            XCTAssertEqual(error.localizedDescription, "stop here")
        }
        XCTAssertEqual(label.value, "dev.wooloo.herdr-runtime")
    }

    func testUnverifiableSocketDoesNotStartAnotherServer() async throws {
        let runtime = HerdrRuntimeService(supportRoot: root.appendingPathComponent("support"),
            configRoot: root.appendingPathComponent(String(repeating: "x", count: 120)), bundledExecutable: helper,
            launcher: { _, _, _, _, _ in XCTFail("An invalid socket is not a verified stopped server") })
        do {
            try await runtime.ensureServer(executable: helper, session: "test")
            XCTFail("The socket error must be surfaced")
        } catch { XCTAssertTrue(error.localizedDescription.contains("socket path is too long")) }
    }

    func testExistingModeNotRunningErrorNamesTheStartCommand() async throws {
        do {
            try await service().ensureServer(executable: helper, session: "wooloo-ui-test", mayStart: false)
            XCTFail("Absent server should fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Session “wooloo-ui-test” isn't running. Start it with "
                           + "`herdr --session wooloo-ui-test server`, then connect, or use the included Herdr.")
        }
    }

    func testJobLabelIsStablePerSessionAndMatchesLaunchServerLog() {
        let config = root.appendingPathComponent("config")
        let label = HerdrRuntimeService.jobLabel(configRoot: config, session: "wooloo-ui-test")
        let identity = SHA256.hash(data: Data((config.path + "|wooloo-ui-test").utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(label, "dev.wooloo.herdr.\(identity)")
        XCTAssertNotEqual(label, HerdrRuntimeService.jobLabel(configRoot: config, session: "other"))
        XCTAssertEqual(sessionLog.path, root.appendingPathComponent("support/runtime/logs/\(label).log").path)
    }

    func testNotReadyErrorPointsAtTheSessionLog() async throws {
        let runtime = service(readyTimeout: 0.3, launcher: { _, _, _, _, _ in })
        do {
            try await runtime.ensureServer(executable: helper, session: "wooloo-ui-test")
            XCTFail("Nothing answers")
        } catch let error as HerdrRuntimeError {
            XCTAssertEqual(error.log?.path, sessionLog.path)
            XCTAssertEqual(error.localizedDescription,
                           "Herdr didn't start within 12 seconds. Its log may say why; then try again.")
        }
    }

    func testLaunchAndInstallFailuresSayWhatHappened() async throws {
        let refused = HerdrRuntimeError.launchFailed(reason: "Bootstrap failed: 5: Input/output error\nMore detail.",
                                                     log: sessionLog)
        XCTAssertEqual(refused.localizedDescription, "macOS couldn't start Herdr in the background: "
                       + "Bootstrap failed: 5: Input/output error. Its log may say why; then try again.")
        XCTAssertEqual(refused.log, sessionLog)

        // A file where the support folder belongs.
        try Data().write(to: root.appendingPathComponent("support"))
        do {
            _ = try await service().installBundledExecutable()
            XCTFail("There is nowhere to install")
        } catch {
            let folder = installedHelper.deletingLastPathComponent().path
            XCTAssertTrue(error.localizedDescription.hasPrefix("Couldn't install Herdr in \(folder): "),
                          error.localizedDescription)
        }
    }

    /// A starting server can take connections before it answers; that is not the end of the wait.
    func testAServerSilentWhileStartingIsWaitedFor() async throws {
        let box = RuntimeLaunchBox()
        defer { box.server?.stop() }
        let path = socketPath
        let pings = Locked(0)
        let runtime = service { _, _, _, _, _ in
            box.launches += 1
            box.server = try FakeHerdrServer(path: path) { method, _ in
                guard method == "ping" else { return fakeSnapshot() }
                let ping = pings.withLock { count -> Int in
                    count += 1
                    return count
                }
                // Closing without a reply is what a client sees of a server not yet answering.
                return ping < 3 ? nil
                    : ["result": ["type": "pong", "capabilities": ["endpoint_protocol_generation": 1]]]
            }
        }
        try await runtime.ensureServer(executable: helper, session: "wooloo-ui-test")
        XCTAssertEqual(pings.value, 3)
        XCTAssertEqual(box.launches, 1, "A server taking connections is not launched again")
    }

    func testAHungServerIsReportedAndLeftRunning() async throws {
        let notAnswering = "Herdr is running for this session but isn't answering. Wait a moment and try again. "
            + "wooloo won't restart it, so its terminals keep running."
        let hung = try FakeHerdrServer(path: socketPath) { _, _ in nil }
        do {
            try await service().ensureServer(executable: helper, session: "wooloo-ui-test")
            XCTFail("Nothing answers")
        } catch {
            XCTAssertEqual(error.localizedDescription, notAnswering)
        }
        hung.stop()

        // One that never answers after being launched says the same once the wait is over.
        let box = RuntimeLaunchBox()
        defer { box.server?.stop() }
        let path = socketPath
        let runtime = service(readyTimeout: 0.3) { _, _, _, _, _ in
            box.server = try FakeHerdrServer(path: path) { _, _ in nil }
        }
        do {
            try await runtime.ensureServer(executable: helper, session: "wooloo-ui-test")
            XCTFail("Nothing answers")
        } catch {
            XCTAssertEqual(error.localizedDescription, notAnswering)
        }
    }

    @MainActor
    func testResumeRunsOncePerLaunchAndStartStillWorks() async throws {
        let box = RuntimeLaunchBox()
        defer { box.server?.stop() }
        let model = HerdrRuntimeModel(defaults: managedDefaults(), service: service(launcher: servingLauncher(box)))
        _ = await model.resumeManagedSession("wooloo-ui-test")
        XCTAssertEqual(box.launches, 1)
        // The user stops the server; another window opens.
        box.server?.stop()
        box.server = nil
        let again = await model.resumeManagedSession("wooloo-ui-test")
        XCTAssertTrue(again)
        XCTAssertEqual(box.launches, 1)
        let started = await model.startServer(session: "wooloo-ui-test")
        XCTAssertTrue(started)
        XCTAssertEqual(box.launches, 2)
    }

    @MainActor
    func testASessionWithSpacesNeedsNoFolder() async throws {
        let running = try server()
        let model = HerdrRuntimeModel(defaults: isolatedDefaults(), service: service())
        let before = await model.managedSessionHasSpaces()
        XCTAssertFalse(before, "Nothing is managed before setup")
        await model.finish(useBundled: true, executable: nil, session: "wooloo-ui-test", folder: root)
        model.reopenSetup()
        let withSpaces = await model.managedSessionHasSpaces()
        XCTAssertTrue(withSpaces)
        await model.finish(useBundled: true, executable: nil, session: "wooloo-ui-test", folder: nil)
        XCTAssertNil(model.error)
        XCTAssertFalse(model.showsSetup)
        XCTAssertFalse(running.requests.contains { $0.method == "workspace.create" })

        // Setup already started it, so a window opened after the user stops it leaves it stopped.
        running.stop()
        servers.removeAll { $0 === running }
        let resumed = await model.resumeManagedSession("wooloo-ui-test")
        XCTAssertTrue(resumed)
        let stopped = await model.managedSessionHasSpaces()
        XCTAssertFalse(stopped)
    }

    func testSetupReportsCreatingSpaceStep() async throws {
        var empty = fakeSnapshot()
        var result = try XCTUnwrap(empty["result"] as? [String: Any])
        var body = try XCTUnwrap(result["snapshot"] as? [String: Any])
        body["workspaces"] = [Any]()
        result["snapshot"] = body
        empty["result"] = result
        let snapshot = empty
        let running = try FakeHerdrServer(path: socketPath) { method, _ in
            switch method {
            case "ping": return self.health()
            case "session.snapshot": return snapshot
            default: return ["result": ["workspace": ["workspace_id": "w1"]]]
            }
        }
        servers.append(running)
        let steps = Locked<[HerdrSetupStep]>([])
        try await service().ensureServer(executable: helper, session: "wooloo-ui-test", folder: root) { step in
            steps.withLock { $0.append(step) }
        }
        XCTAssertEqual(steps.value, [.creatingSpace], "Nothing had to start")
    }

    func testPrivacyProtectedFolders() {
        let home = URL(fileURLWithPath: "/Users/someone")
        for path in ["Desktop", "Documents/project", "Downloads/a/b",
                     "Library/Mobile Documents/com~apple~CloudDocs/project"] {
            XCTAssertTrue(HerdrRuntimePaths.isPrivacyProtected(home.appendingPathComponent(path), home: home), path)
        }
        for path in ["Developer/project", "DocumentsArchive", "Library/Mobile", "src/Desktop"] {
            XCTAssertFalse(HerdrRuntimePaths.isPrivacyProtected(home.appendingPathComponent(path), home: home), path)
        }
        XCTAssertFalse(HerdrRuntimePaths.isPrivacyProtected(home, home: home))
    }

    func testLocalSessionsAreListedByTheChosenHerdr() async throws {
        let herdr = root.appendingPathComponent("other-herdr")
        let json = #"{"sessions":[{"name":"work","running":true},{"name":"bad name","running":true}]}"#
        try Data("#!/bin/sh\necho '\(json)'\n".utf8).write(to: herdr)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: herdr.path)
        let sessions = try await BlockingWork.run { try WorkspaceFiles.localSessions(executable: herdr.path) }
        XCTAssertEqual(sessions.map(\.name), ["work"])
    }

    @MainActor
    func testResumeStartsStoppedManagedSessionWithCurrentBundledHerdr() async throws {
        let box = RuntimeLaunchBox()
        defer { box.server?.stop() }
        let defaults = managedDefaults()
        let model = HerdrRuntimeModel(defaults: defaults, service: service(launcher: servingLauncher(box)))
        async let first = model.resumeManagedSession("wooloo-ui-test")
        async let second = model.resumeManagedSession("wooloo-ui-test")
        let results = await [first, second]
        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(box.launches, 1)
        XCTAssertEqual(box.executable?.path, installedHelper.path)
        XCTAssertEqual(defaults.string(forKey: HerdrRuntimePaths.executableKey), installedHelper.path)
        XCTAssertFalse(model.isStartingServer)
        XCTAssertNil(model.serverStartFailure)
        let again = await model.resumeManagedSession("wooloo-ui-test")
        XCTAssertTrue(again)
        XCTAssertEqual(box.launches, 1, "A running server is left as it is")
    }

    @MainActor
    func testResumeIgnoresUnmanagedSessions() async {
        let other = await HerdrRuntimeModel(defaults: managedDefaults(), service: service())
            .resumeManagedSession("someone-elses")
        XCTAssertTrue(other)
        let existing = isolatedDefaults()
        existing.set(true, forKey: HerdrRuntimePaths.completedKey)
        let unmanaged = await HerdrRuntimeModel(defaults: existing, service: service())
            .resumeManagedSession("wooloo-ui-test")
        XCTAssertTrue(unmanaged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installedHelper.path), "Nothing was installed")
    }

    @MainActor
    func testResumeFailureReportsInPlaceWithoutReopeningSetup() async {
        let model = HerdrRuntimeModel(defaults: managedDefaults(), service: service(launcher: { _, _, _, _, _ in
            throw HerdrRuntimeError.message("no luck")
        }))
        let resumed = await model.resumeManagedSession("wooloo-ui-test")
        XCTAssertFalse(resumed)
        XCTAssertEqual(model.serverStartFailure, HerdrStartFailure(session: "wooloo-ui-test", message: "no luck"))
        XCTAssertFalse(model.showsSetup)
        XCTAssertNil(model.error)
        XCTAssertFalse(model.isStartingServer)
    }

    @MainActor
    func testStartServerForManagedSessionUsesCurrentBundledVersion() async throws {
        let box = RuntimeLaunchBox()
        defer { box.server?.stop() }
        let defaults = managedDefaults()
        let old = root.appendingPathComponent("old-version/herdr")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: helper, to: old)
        let model = HerdrRuntimeModel(defaults: defaults, service: service(launcher: servingLauncher(box)))
        let started = await model.startServer(session: "wooloo-ui-test")
        XCTAssertTrue(started)
        XCTAssertEqual(box.executable?.path, installedHelper.path)
        XCTAssertEqual(defaults.string(forKey: HerdrRuntimePaths.executableKey), installedHelper.path)
    }

    @MainActor
    func testReopenedSetupIsDismissibleAndKeepsCompletion() async throws {
        _ = try server()
        let defaults = isolatedDefaults()
        let model = HerdrRuntimeModel(defaults: defaults, service: service())
        await model.finish(useBundled: true, executable: nil, session: "wooloo-ui-test", folder: root)
        XCTAssertFalse(model.showsSetup)

        model.reopenSetup()
        XCTAssertTrue(model.showsSetup)
        XCTAssertTrue(model.canDismissSetup)
        XCTAssertNil(model.connectedSession, "Cancelling returns to what the window showed")
        await model.finish(useBundled: true, executable: nil, session: "wooloo-ui-test", folder: helper)
        XCTAssertNotNil(model.error)
        XCTAssertTrue(defaults.bool(forKey: HerdrRuntimePaths.completedKey))
        XCTAssertEqual(defaults.string(forKey: HerdrRuntimePaths.managedSessionKey), "wooloo-ui-test")
        model.dismissSetup()
        XCTAssertFalse(model.showsSetup)
        XCTAssertTrue(model.setupDismissed)

        model.reopenSetup()
        XCTAssertNil(model.error)
        XCTAssertFalse(model.setupDismissed)
    }

    @MainActor
    func testCancelledSetupRecordsNothingAndCanRetry() async throws {
        let launches = Locked(0)
        let defaults = isolatedDefaults()
        let model = HerdrRuntimeModel(defaults: defaults, service: service(launcher: { _, _, _, _, _ in
            launches.withLock { $0 += 1 }
        }))
        model.startSetup(useBundled: true, executable: nil, session: "wooloo-ui-test", folder: root)
        try await wait("waiting for the server") { launches.value > 0 && model.progress == "Starting Herdr…" }
        model.cancelSetup()
        try await wait("cancelled") { !model.isBusy }
        XCTAssertNil(model.error)
        XCTAssertEqual(model.progress, "")
        XCTAssertTrue(model.showsSetup)
        XCTAssertFalse(defaults.bool(forKey: HerdrRuntimePaths.completedKey))
        XCTAssertNil(defaults.string(forKey: HerdrRuntimePaths.managedSessionKey))
        XCTAssertNil(defaults.string(forKey: HerdrRuntimePaths.executableKey))

        _ = try server()
        model.startSetup(useBundled: true, executable: nil, session: "wooloo-ui-test", folder: root)
        try await wait("set up") { !model.showsSetup }
        XCTAssertTrue(defaults.bool(forKey: HerdrRuntimePaths.completedKey))
    }

    func testColdStartCreatesFirstWorkspaceAndPreservesExistingConfiguration() async throws {
        let config = root.appendingPathComponent("config/config.toml")
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = "[terminal]\ndefault_shell = '/bin/sh'\n"
        try Data(original.utf8).write(to: config)
        let box = RuntimeLaunchBox()
        defer { box.server?.stop() }
        let path = socketPath
        let steps = Locked<[HerdrSetupStep]>([])
        let runtime = service { executable, name, environment, _, _ in
            box.launches += 1
            XCTAssertEqual(name, "wooloo-ui-test")
            XCTAssertTrue(environment["PATH"]?.hasPrefix(executable.deletingLastPathComponent().path) == true)
            box.server = try FakeHerdrServer(path: path) { method, params in
                switch method {
                case "ping": return ["result": ["type": "pong", "capabilities": ["endpoint_protocol_generation": 1]]]
                case "session.snapshot":
                    var snapshot = fakeSnapshot()
                    if !box.created {
                        var result = snapshot["result"] as! [String: Any]
                        var body = result["snapshot"] as! [String: Any]
                        body["workspaces"] = []
                        result["snapshot"] = body
                        snapshot["result"] = result
                    }
                    return snapshot
                case "workspace.create":
                    box.created = true
                    XCTAssertEqual(params["cwd"] as? String, self.root.resolvingSymlinksInPath().path)
                    return ["result": ["workspace": ["workspace_id": "w1"]]]
                default: return nil
                }
            }
        }
        for _ in 0..<2 {
            try await runtime.ensureServer(executable: helper, session: "wooloo-ui-test", folder: root) { step in
                steps.withLock { $0.append(step) }
            }
        }
        XCTAssertEqual(steps.value, [.starting, .creatingSpace], "A running server with a Space needs neither")
        XCTAssertEqual(box.launches, 1)
        XCTAssertEqual(box.server?.requests.filter { $0.method == "workspace.create" }.count, 1)
        XCTAssertEqual(try String(contentsOf: config), original)
    }

    func testInvalidFolderAndSessionFailBeforeStartingServer() async throws {
        for name in ["", "../default", "two words", String(repeating: "a", count: 65)] {
            XCTAssertThrowsError(try HerdrRuntimePaths.validateSession(name))
        }
        XCTAssertNoThrow(try HerdrRuntimePaths.validateSession("wooloo-ui-test"))
        do {
            try await service().ensureServer(executable: helper, session: "wooloo-ui-test", folder: helper)
            XCTFail("A file is not a workspace folder")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("readable folder"))
        }
    }

    /// Opt-in check of the packaged binary and a real launchd job, always in temporary roots.
    func testBundledRuntimeLaunchesWithoutExternalToolsAndReconnects() async throws {
        guard ProcessInfo.processInfo.environment["WOOLOO_RUNTIME_E2E"] == "1" else {
            throw XCTSkip("Set WOOLOO_RUNTIME_E2E=1 to check the bundled runtime with launchd")
        }
        let configRoot = root.appendingPathComponent("herdr")
        let support = root.appendingPathComponent("support")
        let session = "wooloo-ui-test"
        let socket = HerdrRuntimePaths.socket(in: configRoot, session: session)
        let identity = SHA256.hash(data: Data((configRoot.path + "|" + session).utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        let job = "gui/\(getuid())/dev.wooloo.herdr.\(identity)"
        let cleanUp = {
            _ = try? HerdrSocket.request(path: socket, method: "server.stop")
            _ = try? WorkspaceFiles.run("/bin/launchctl", ["bootout", job], limit: 16_000)
        }
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: configRoot, withIntermediateDirectories: true)
        try Data("onboarding = false\n[terminal]\ndefault_shell = '/bin/sh'\nshell_mode = 'non_login'\n[update]\nversion_check = false\n".utf8)
            .write(to: configRoot.appendingPathComponent("config.toml"))
        let runtime = HerdrRuntimeService(supportRoot: support, configRoot: configRoot,
                                         environment: ["XDG_CONFIG_HOME": root.path, "XDG_STATE_HOME": root.appendingPathComponent("state").path,
                                                       "PATH": "", "SHELL": "/bin/sh"])
        let installed = try await runtime.installBundledExecutable()
        try await runtime.ensureServer(executable: installed, session: session, folder: root)
        let snapshot = try await BlockingWork.run { try HerdrSocket.snapshot(path: socket) }
        let pane = try XCTUnwrap(snapshot.panes.first?.paneID)
        try await BlockingWork.run {
            try HerdrSocket.sendInput(path: socket, paneID: pane, text: "printf 'WOOLOO_RUNTIME_%s\\n' OK\n")
        }
        var output = ""
        for _ in 0..<30 {
            output = try await BlockingWork.run { try HerdrSocket.paneText(path: socket, paneID: pane) }
            if output.contains("WOOLOO_RUNTIME_OK") { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(output.contains("WOOLOO_RUNTIME_OK"))
        // All client sockets above have closed. A new service attaches to the same pane.
        let reopened = HerdrRuntimeService(supportRoot: support, configRoot: configRoot)
        try await reopened.ensureServer(executable: installed, session: session)
        let reattached = try await BlockingWork.run { try HerdrSocket.snapshot(path: socket) }
        XCTAssertEqual(reattached.panes.first?.paneID, pane)
        let jobInfo = try await BlockingWork.run { try WorkspaceFiles.run("/bin/launchctl", ["print", job], limit: 64_000) }
        XCTAssertTrue(String(decoding: jobInfo, as: UTF8.self).contains("state = running"))
        // An explicit stop leaves an exited launchd job loaded. Opening wooloo again must
        // start a fresh server instead of leaving that job stuck on its previous binary.
        _ = try await BlockingWork.run { try HerdrSocket.request(path: socket, method: "server.stop") }
        for _ in 0..<50 {
            if await BlockingWork.run({ try? HerdrSocket.request(path: socket, method: "ping") }) == nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try await runtime.ensureServer(executable: installed, session: session)
        let restarted = try await BlockingWork.run { try HerdrSocket.snapshot(path: socket) }
        XCTAssertFalse(restarted.workspaces.isEmpty)
    }

    @MainActor
    func testFreshInstallShowsWizardAndExistingInstallPreservesSession() throws {
        let suite = "wooloo-setup-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(HerdrRuntimeModel(defaults: defaults, service: service()).showsSetup)
        defaults.set("my-existing-session", forKey: "HerdrLastSession")
        XCTAssertFalse(HerdrRuntimeModel(defaults: defaults, service: service()).showsSetup)
        XCTAssertEqual(defaults.string(forKey: "HerdrLastSession"), "my-existing-session")
    }

    @MainActor
    func testFailedSetupIsRetryableAndDoesNotRecordCompletion() async throws {
        let suite = "wooloo-setup-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = HerdrRuntimeModel(defaults: defaults, service: service())
        await model.finish(useBundled: true, executable: nil, session: "wooloo-ui-test", folder: nil)
        XCTAssertTrue(model.showsSetup)
        XCTAssertFalse(model.isBusy)
        XCTAssertNotNil(model.error)
        XCTAssertFalse(defaults.bool(forKey: HerdrRuntimePaths.completedKey))
        _ = try server()
        await model.finish(useBundled: true, executable: nil, session: "wooloo-ui-test", folder: root)
        XCTAssertFalse(model.showsSetup)
        XCTAssertTrue(defaults.bool(forKey: HerdrRuntimePaths.completedKey))
        XCTAssertEqual(defaults.string(forKey: HerdrRuntimePaths.managedSessionKey), "wooloo-ui-test")
        XCTAssertEqual(model.connectedSession, "wooloo-ui-test")
    }
}

final class HerdrSetupSuggestionTests: XCTestCase {
    private let herdr = URL(fileURLWithPath: "/opt/homebrew/bin/herdr")

    private func session(_ name: String, running: Bool = true, error: String? = nil) -> HerdrLocalSession {
        HerdrLocalSession(name: name, running: running, connectionError: error)
    }

    private func expect(_ sessions: [HerdrLocalSession], executable: URL?, existing: Bool, session expected: String?,
                        line: UInt = #line) {
        let suggestion = HerdrSetupSuggestion.choose(externalExecutable: executable, sessions: sessions)
        XCTAssertEqual(suggestion.existing, existing, line: line)
        XCTAssertEqual(suggestion.session, expected, line: line)
    }

    func testWithoutAHerdrOfTheirOwnTheIncludedOneStays() {
        expect([session("default")], executable: nil, existing: false, session: nil)
    }

    func testARunningDefaultSessionIsPreferred() {
        expect([session("work"), session("default")], executable: herdr, existing: true, session: "default")
    }

    func testOtherwiseTheFirstRunningSessionIsSuggested() {
        expect([session("default", running: false), session("work")], executable: herdr,
               existing: true, session: "work")
    }

    func testNothingRunningKeepsTheIncludedHerdr() {
        expect([session("default", running: false)], executable: herdr, existing: false, session: nil)
    }

    func testASessionThatCannotBeVerifiedIsIgnored() {
        let blocked = session("default", error: "Permission denied")
        expect([blocked], executable: herdr, existing: false, session: nil)
        expect([blocked, session("work")], executable: herdr, existing: true, session: "work")
        XCTAssertEqual(HerdrSetupSuggestion.running([blocked, session("work")]), ["work"])
    }
}

private final class RuntimeLaunchBox: @unchecked Sendable {
    var executable: URL?
    var server: FakeHerdrServer?
    var launches = 0
    var created = false
}
