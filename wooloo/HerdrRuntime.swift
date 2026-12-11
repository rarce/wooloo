import CryptoKit
import Darwin
import Foundation
import SwiftUI

enum HerdrRuntimePaths {
    static let version = "0.9.5"
    static let completedKey = "HerdrSetupCompleted"
    static let executableKey = "HerdrSetupExecutable"
    static let managedSessionKey = "HerdrManagedSession"

    static var configRoot: URL {
        if let path = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: path).appendingPathComponent("herdr")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/herdr")
    }

    static var supportRoot: URL {
        if let path = ProcessInfo.processInfo.environment["WOOLOO_RUNTIME_ROOT"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wooloo")
    }

    static var bundledExecutable: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/herdr")
    }

    static func installedExecutable(in root: URL) -> URL {
        root.appendingPathComponent("runtime/herdr/\(version)/herdr")
    }

    static var externalCandidates: [String] {
        [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/herdr").path,
         "/opt/homebrew/bin/herdr", "/usr/local/bin/herdr"]
    }

    static var executableCandidates: [String] {
        let chosen = UserDefaults.standard.string(forKey: executableKey).map { [$0] } ?? []
        return chosen + externalCandidates + [installedExecutable(in: supportRoot).path, bundledExecutable.path]
    }

    static func validateSession(_ name: String) throws {
        guard HerdrSessionName.isValid(name) else {
            throw HerdrRuntimeError.message("Use 1–64 letters, numbers, dots, hyphens, or underscores for the session name.")
        }
    }

    static func socket(in root: URL, session: String) -> String {
        let directory = session == "default" ? root : root.appendingPathComponent("sessions/\(session)")
        return directory.appendingPathComponent("herdr.sock").path
    }

    /// Folders macOS asks about before an app, or a terminal it starts, may read them.
    static func isPrivacyProtected(_ folder: URL,
                                   home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let path = folder.standardizedFileURL.path
        return ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"].contains { name in
            let protected = home.appendingPathComponent(name).standardizedFileURL.path
            return path == protected || path.hasPrefix(protected + "/")
        }
    }
}

enum HerdrRuntimeError: LocalizedError {
    case message(String)
    /// The server did not answer in time; `log` is where it writes why.
    case notReady(log: URL)
    /// macOS refused to start the background job; `reason` is what `launchctl` said.
    case launchFailed(reason: String, log: URL)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        case .notReady: return "Herdr didn't start within 12 seconds. Its log may say why; then try again."
        case .launchFailed(let reason, _):
            var line = reason.split(whereSeparator: \.isNewline).first.map(String.init) ?? reason
            line = line.trimmingCharacters(in: .whitespaces)
            while line.hasSuffix(".") { line.removeLast() }
            return "macOS couldn't start Herdr in the background: \(line). Its log may say why; then try again."
        }
    }

    /// The server log worth showing with the error.
    var log: URL? {
        switch self {
        case .message: return nil
        case .notReady(let log), .launchFailed(_, let log): return log
        }
    }
}

/// What `ensureServer` is doing, for setup's progress line.
enum HerdrSetupStep: Sendable {
    case starting, creatingSpace
}

/// What setup preselects from the Herdr already on this Mac.
enum HerdrSetupSuggestion {
    /// The sessions known to be running, in the order Herdr lists them.
    static func running(_ sessions: [HerdrLocalSession]) -> [String] {
        sessions.filter { $0.running && $0.connectionError == nil }.map(\.name)
    }

    /// The user's own Herdr and its `default` or first running session, when there is one;
    /// otherwise the included Herdr.
    static func choose(externalExecutable: URL?,
                       sessions: [HerdrLocalSession]) -> (existing: Bool, session: String?) {
        let running = running(sessions)
        guard externalExecutable != nil, let first = running.first else { return (false, nil) }
        return (true, running.contains("default") ? "default" : first)
    }
}

/// One actor serializes installation and launch across all windows. Socket and process work
/// never runs on the main actor. launchd owns the server after the app exits.
///
/// The actor runs on a serial queue of its own instead of Swift's cooperative threads, since
/// its work blocks: copying the helper, `launchctl`, and socket requests to a server that may
/// still be starting. Its blocking steps are synchronous methods, which the async `ensureServer`
/// calls between its waits.
actor HerdrRuntimeService {
    typealias Launcher = @Sendable (URL, String, [String: String], URL, URL) throws -> Void
    private let queue = DispatchSerialQueue(label: "dev.wooloo.herdr-runtime", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    let supportRoot: URL
    let configRoot: URL
    let bundledExecutable: URL
    private let environment: [String: String]
    private let readyTimeout: TimeInterval
    private let launcher: Launcher

    /// A server that takes connections may own live terminals, so it is never replaced.
    private static let notAnswering = HerdrRuntimeError.message(
        "Herdr is running for this session but isn't answering. Wait a moment and try again. wooloo won't restart it, so its terminals keep running.")
    /// `HerdrSocket.request`'s errors for a server that accepts a connection and sends nothing back.
    private static let silentSocketErrors: Set<String> = ["Herdr socket closed or timed out",
                                                         "Failed to write to Herdr socket"]

    private enum ServerState {
        case answering, stopped
        /// Still starting, or hung.
        case silent
    }

    // The not-ready message says "12 seconds", the default `readyTimeout`; only tests change it.
    init(supportRoot: URL = HerdrRuntimePaths.supportRoot,
         configRoot: URL = HerdrRuntimePaths.configRoot,
         bundledExecutable: URL = HerdrRuntimePaths.bundledExecutable,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         readyTimeout: TimeInterval = 12,
         launcher: @escaping Launcher = { try HerdrRuntimeService.launchServer(executable: $0, session: $1,
                                                                              environment: $2, configRoot: $3, supportRoot: $4) }) {
        self.supportRoot = supportRoot
        self.configRoot = configRoot
        self.bundledExecutable = bundledExecutable
        self.environment = environment
        self.readyTimeout = readyTimeout
        self.launcher = launcher
    }

    func installBundledExecutable() throws -> URL {
        let manager = FileManager.default
        guard manager.isExecutableFile(atPath: bundledExecutable.path) else {
            throw HerdrRuntimeError.message("This copy of wooloo is missing its bundled Herdr. Rebuild or reinstall wooloo.")
        }
        let source = try Data(contentsOf: bundledExecutable, options: .mappedIfSafe)
        let destination = HerdrRuntimePaths.installedExecutable(in: supportRoot)
        if let installed = try? Data(contentsOf: destination, options: .mappedIfSafe),
           SHA256.hash(data: installed) == SHA256.hash(data: source) {
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
            return destination
        }
        let folder = destination.deletingLastPathComponent()
        // Copy through a temporary sibling, retaining the helper's embedded code signature.
        let temporary = folder.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: temporary) }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try manager.copyItem(at: bundledExecutable, to: temporary)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporary.path)
            guard rename(temporary.path, destination.path) == 0 else {
                throw HerdrRuntimeError.message(String(cString: strerror(errno)))
            }
        } catch {
            throw HerdrRuntimeError.message("Couldn't install Herdr in \(folder.path): \(error.localizedDescription)")
        }
        return destination
    }

    static func validateHealth(_ data: Data) throws {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = response["result"] as? [String: Any], result["type"] as? String == "pong",
              let capabilities = result["capabilities"] as? [String: Any],
              capabilities["endpoint_protocol_generation"] as? Int == 1 else {
            throw HerdrRuntimeError.message("This Herdr server does not support wooloo's terminal endpoint. Update it and restart the session when its terminals can be stopped.")
        }
    }

    func ensureServer(executable: URL, session: String, folder: URL? = nil, mayStart: Bool = true,
                      onStep: @escaping @Sendable (HerdrSetupStep) -> Void = { _ in }) async throws {
        try HerdrRuntimePaths.validateSession(session)
        let selectedFolder = try folder.map(Self.validateFolder)
        let path = HerdrRuntimePaths.socket(in: configRoot, session: session)
        var server = try probe(path)
        if server == .silent { throw Self.notAnswering }
        if server == .stopped {
            guard mayStart else {
                throw HerdrRuntimeError.message("Session “\(session)” isn't running. Start it with `herdr --session \(session) server`, then connect, or use the included Herdr.")
            }
            try Task.checkCancellation()
            onStep(.starting)
            try launch(executable, session: session, path: path)
            let deadline = Date().addingTimeInterval(readyTimeout)
            var nextLaunchCheck = Date().addingTimeInterval(1)
            while Date() < deadline {
                try Task.checkCancellation()
                // A server still starting may take a connection before it can answer.
                server = try probe(path)
                if server == .answering { break }
                if server == .stopped, Date() >= nextLaunchCheck {
                    // A previous job may have been exiting when setup began. Recheck without
                    // killing it, and bootstrap the current helper only once it has exited.
                    try launcher(executable, session, serverEnvironment(executable: executable), configRoot, supportRoot)
                    nextLaunchCheck = Date().addingTimeInterval(1)
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            if server == .silent { throw Self.notAnswering }
            guard server == .answering else {
                throw HerdrRuntimeError.notReady(log: Self.logURL(supportRoot: supportRoot, configRoot: configRoot,
                                                                  session: session))
            }
        }
        try createFirstSpace(path: path, folder: selectedFolder, onStep: onStep)
    }

    /// Whether a compatible server answers on `path`. Throws for a server wooloo cannot use.
    private func probe(_ path: String) throws -> ServerState {
        do {
            let health = try HerdrSocket.request(path: path, method: "ping")
            try Self.validateHealth(health)
            return .answering
        } catch HerdrSocketError.notRunning {
            return .stopped
        } catch HerdrSocketError.message(let text) where Self.silentSocketErrors.contains(text) {
            return .silent
        }
    }

    /// Whether the session's server answers and has a Space already.
    func hasSpaces(session: String) -> Bool {
        let path = HerdrRuntimePaths.socket(in: configRoot, session: session)
        return (try? HerdrSocket.snapshot(path: path))?.workspaces.isEmpty == false
    }

    private func launch(_ executable: URL, session: String, path: String) throws {
        // A reachable but unresponsive server may still own live terminals. Never replace it.
        do {
            let fd = try HerdrSocket.open(path: path)
            close(fd)
            throw Self.notAnswering
        } catch HerdrSocketError.notRunning { /* Only a verified absent listener may be started. */ }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw HerdrRuntimeError.message("The Herdr executable is missing. Run setup again to repair it.")
        }
        try createInitialConfig()
        try launcher(executable, session, serverEnvironment(executable: executable), configRoot, supportRoot)
    }

    private func createFirstSpace(path: String, folder: URL?,
                                  onStep: @Sendable (HerdrSetupStep) -> Void) throws {
        let snapshot = try HerdrSocket.snapshot(path: path)
        if snapshot.workspaces.isEmpty, let folder {
            try Task.checkCancellation()
            onStep(.creatingSpace)
            _ = try HerdrSocket.createWorkspace(path: path, sourceWorkspaceID: nil,
                                               cwd: folder.path, label: folder.lastPathComponent)
            _ = try HerdrSocket.snapshot(path: path)
        }
    }

    static func validateFolder(_ folder: URL) throws -> URL {
        let resolved = folder.standardizedFileURL.resolvingSymlinksInPath()
        var directory: ObjCBool = false
        guard resolved.isFileURL, resolved.path.hasPrefix("/"), !resolved.path.contains("\0"),
              FileManager.default.fileExists(atPath: resolved.path, isDirectory: &directory), directory.boolValue,
              FileManager.default.isReadableFile(atPath: resolved.path) else {
            throw HerdrRuntimeError.message("Choose an existing, readable folder for your first Space.")
        }
        return resolved
    }

    private func createInitialConfig() throws {
        let path = environment["HERDR_CONFIG_PATH"].map { URL(fileURLWithPath: $0) }
            ?? configRoot.appendingPathComponent("config.toml")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(path.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if fd < 0 {
            if errno == EEXIST { return }
            throw HerdrRuntimeError.message("Could not create Herdr's configuration: \(String(cString: strerror(errno)))")
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // The native wizard handles first-run setup; managed binaries update with wooloo.
        try file.write(contentsOf: Data("onboarding = false\n[update]\nversion_check = false\n".utf8))
        try file.close()
    }

    func serverEnvironment(executable: URL) -> [String: String] {
        var result: [String: String] = [:]
        for key in ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "SSH_AUTH_SOCK",
                    "XDG_CONFIG_HOME", "XDG_STATE_HOME", "HERDR_CONFIG_PATH"] {
            if let value = environment[key] { result[key] = value }
        }
        let shell = environment["SHELL"] ?? getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? "/bin/sh"
        result["SHELL"] = FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/sh"
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [executable.deletingLastPathComponent().path, home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                     environment["PATH"] ?? "", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        result["PATH"] = paths.filter { !$0.isEmpty }.joined(separator: ":")
        return result
    }

    /// The launchd label of a session's server, one per config root and session.
    static func jobLabel(configRoot: URL, session: String) -> String {
        let identity = SHA256.hash(data: Data((configRoot.path + "|" + session).utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        return "dev.wooloo.herdr.\(identity)"
    }

    /// Where a session's server writes its output.
    static func logURL(supportRoot: URL, configRoot: URL, session: String) -> URL {
        supportRoot.appendingPathComponent("runtime/logs/\(jobLabel(configRoot: configRoot, session: session)).log")
    }

    static func launchServer(executable: URL, session: String, environment: [String: String],
                             configRoot: URL, supportRoot: URL) throws {
        let manager = FileManager.default
        let services = supportRoot.appendingPathComponent("runtime/services")
        let logs = supportRoot.appendingPathComponent("runtime/logs")
        try manager.createDirectory(at: services, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.createDirectory(at: logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let label = jobLabel(configRoot: configRoot, session: session)
        let domain = "gui/\(getuid())"
        let plist = services.appendingPathComponent(label + ".plist")
        let log = logURL(supportRoot: supportRoot, configRoot: configRoot, session: session)
        let properties: [String: Any] = [
            "Label": label, "ProgramArguments": [executable.path, "--session", session, "server"],
            "EnvironmentVariables": environment, "RunAtLoad": true,
            "WorkingDirectory": manager.homeDirectoryForCurrentUser.path,
            "StandardOutPath": log.path, "StandardErrorPath": log.path, "Umask": 0o077
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0)
        try data.write(to: plist, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plist.path)
        let job = domain + "/" + label
        if let status = try? WorkspaceFiles.run("/bin/launchctl", ["print", job], limit: 64_000) {
            if String(decoding: status, as: UTF8.self).contains("state = running") {
                return // Another launch may still be becoming ready. Leave its processes alone.
            }
            // Unload only an exited job so the next start uses the current versioned helper.
            _ = try WorkspaceFiles.run("/bin/launchctl", ["bootout", job], limit: 16_000)
        }
        do {
            _ = try WorkspaceFiles.run("/bin/launchctl", ["bootstrap", domain, plist.path], limit: 16_000)
        } catch {
            throw HerdrRuntimeError.launchFailed(reason: error.localizedDescription, log: log)
        }
    }
}

/// A server that could not be started, kept with its session so another one never shows it.
struct HerdrStartFailure: Equatable {
    let session: String
    let message: String
    var log: URL?
}

@MainActor
final class HerdrRuntimeModel: ObservableObject {
    static let shared = HerdrRuntimeModel()
    @Published var showsSetup: Bool
    @Published private(set) var isBusy = false
    @Published private(set) var progress = ""
    @Published private(set) var error: String?
    /// The server log behind `error`, when it names one.
    @Published private(set) var errorLog: URL?
    @Published private(set) var connectedSession: String?
    @Published private(set) var isStartingServer = false
    @Published private(set) var serverStartFailure: HerdrStartFailure?
    /// Setup closed with nothing chosen, so windows go back to what they showed.
    private(set) var setupDismissed = false
    private let defaults: UserDefaults
    private let service: HerdrRuntimeService
    private var startup: Task<Bool, Never>?
    private var setupTask: Task<Void, Never>?
    /// Sessions already started or checked since wooloo launched: opening another window does
    /// not restart a server the user has stopped since.
    private var resumedSessions: Set<String> = []
    /// Which `finish` a progress step belongs to.
    private var attempt = 0

    init(defaults: UserDefaults = .standard, service: HerdrRuntimeService = HerdrRuntimeService()) {
        self.defaults = defaults
        self.service = service
        // Preserve the session of existing installations. Fresh installs get the wizard.
        showsSetup = !defaults.bool(forKey: HerdrRuntimePaths.completedKey)
            && (defaults.string(forKey: "HerdrLastSession") ?? "").isEmpty
            && defaults.string(forKey: Self.coreSessionKey) == nil
    }

    /// The herdr-core session chosen instead of setting up the Herdr TUI (preview).
    static let coreSessionKey = "WoolooSetupCoreSession"
    var chosenCoreSession: String? { defaults.string(forKey: Self.coreSessionKey) }

    /// Skips the Herdr TUI setup and connects the window to herdr-core instead. Nothing is
    /// installed or started: the core is the one the user installed (`HerdrCoreSupport`).
    func chooseCore(session: String = "default") {
        defaults.set(session, forKey: Self.coreSessionKey)
        error = nil
        connectedSession = nil
        setupDismissed = false
        showsSetup = false
    }

    /// The session wooloo set up with its included Herdr, and so keeps running.
    var managedSession: String? { defaults.string(forKey: HerdrRuntimePaths.managedSessionKey) }

    var managedSessionName: String {
        managedSession ?? ProcessInfo.processInfo.environment["WOOLOO_SETUP_SESSION"] ?? "wooloo"
    }

    var canDismissSetup: Bool {
        defaults.bool(forKey: HerdrRuntimePaths.completedKey)
            || !(defaults.string(forKey: "HerdrLastSession") ?? "").isEmpty
            || chosenCoreSession != nil
    }

    /// Shows setup again, for another Herdr or to repair the included one.
    func reopenSetup() {
        guard !showsSetup else { return }
        error = nil
        errorLog = nil
        connectedSession = nil
        setupDismissed = false
        showsSetup = true
    }

    func dismissSetup() {
        setupDismissed = true
        showsSetup = false
    }

    /// Whether the managed session is running with Spaces, so setup has no folder to ask for.
    func managedSessionHasSpaces() async -> Bool {
        guard let session = managedSession else { return false }
        return await service.hasSpaces(session: session)
    }

    /// Starts the managed session's server, with the Herdr this wooloo ships, when wooloo opens
    /// and finds it stopped, once per launch. Other sessions are left alone. A failure is
    /// reported where the session shows, never by reopening setup.
    @discardableResult
    func resumeManagedSession(_ session: String) async -> Bool {
        guard !showsSetup, session == managedSession else { return true }
        if let startup { return await startup.value }
        guard !resumedSessions.contains(session) else { return true }
        guard !isBusy, !isStartingServer else { return false }
        resumedSessions.insert(session)
        beginStarting()
        let operation = Task { () -> Bool in
            defer { isStartingServer = false; startup = nil }
            do {
                try await startManagedServer(session)
                return true
            } catch {
                reportStartFailure(error, session: session)
                return false
            }
        }
        startup = operation
        return await operation.value
    }

    /// Starts a session whose server is not running: the managed one with the included Herdr,
    /// others with the user's Herdr or else the included one. launchd keeps it running after
    /// wooloo quits; the store reconnects on its own.
    @discardableResult
    func startServer(session: String) async -> Bool {
        // Opening wooloo may already be starting the managed session.
        if let startup, session == managedSession { return await startup.value }
        guard !isBusy, !isStartingServer else { return false }
        beginStarting()
        defer { isStartingServer = false }
        do {
            if session == managedSession {
                resumedSessions.insert(session)
                try await startManagedServer(session)
                return true
            }
            let bundled = HerdrRuntimePaths.bundledExecutable.path
            let executable: URL
            if let path = HerdrRuntimePaths.executableCandidates.first(where: {
                $0 != bundled && FileManager.default.isExecutableFile(atPath: $0)
            }) {
                executable = URL(fileURLWithPath: path)
            } else {
                executable = try await service.installBundledExecutable()
            }
            try await service.ensureServer(executable: executable, session: session)
            return true
        } catch {
            reportStartFailure(error, session: session)
            return false
        }
    }

    private func beginStarting() {
        isStartingServer = true
        serverStartFailure = nil
    }

    private func startManagedServer(_ session: String) async throws {
        // An update of wooloo ships a newer Herdr than the one recorded at setup.
        let executable = try await service.installBundledExecutable()
        try await service.ensureServer(executable: executable, session: session)
        // Setup may have chosen another Herdr while this one was starting.
        guard session == managedSession else { return }
        defaults.set(executable.path, forKey: HerdrRuntimePaths.executableKey)
    }

    private func reportStartFailure(_ error: Error, session: String) {
        serverStartFailure = HerdrStartFailure(session: session, message: error.localizedDescription,
                                               log: (error as? HerdrRuntimeError)?.log)
    }

    /// `finish` in a task that `cancelSetup` can stop.
    func startSetup(useBundled: Bool, executable: URL?, session: String, folder: URL?) {
        guard !isBusy, setupTask == nil else { return }
        setupTask = Task {
            await finish(useBundled: useBundled, executable: executable, session: session, folder: folder)
            setupTask = nil
        }
    }

    /// Stops setup and records nothing. A server already started keeps running, and the next
    /// attempt reuses it.
    func cancelSetup() {
        setupTask?.cancel()
    }

    func finish(useBundled: Bool, executable: URL?, session: String, folder: URL?) async {
        guard !isBusy else { return }
        attempt += 1
        let current = attempt
        isBusy = true
        error = nil
        errorLog = nil
        progress = useBundled ? "Installing Herdr…" : "Checking your Herdr…"
        defer {
            isBusy = false
            progress = ""
        }
        do {
            try Task.checkCancellation()
            try HerdrRuntimePaths.validateSession(session)
            let selected: URL
            if useBundled {
                if let folder {
                    _ = try HerdrRuntimeService.validateFolder(folder)
                } else {
                    // A session that already has Spaces needs no folder for a first one.
                    guard await service.hasSpaces(session: session) else {
                        throw HerdrRuntimeError.message("Choose a folder for your first Space.")
                    }
                }
                selected = try await service.installBundledExecutable()
            } else {
                guard let executable, FileManager.default.isExecutableFile(atPath: executable.path) else {
                    throw HerdrRuntimeError.message("Choose your Herdr executable.")
                }
                selected = executable
                // Exercise the selected binary without starting or stopping any session.
                _ = try await BlockingWork.run {
                    try WorkspaceFiles.run(executable.path, ["api", "schema", "--json"], limit: 8_000_000)
                }
            }
            try Task.checkCancellation()
            if !useBundled { progress = "Connecting to “\(session)”…" }
            try await service.ensureServer(executable: selected, session: session,
                                           folder: useBundled ? folder : nil, mayStart: useBundled,
                                           onStep: { [weak self] step in
                Task { @MainActor [weak self] in self?.report(step, attempt: current) }
            })
            try Task.checkCancellation()
            defaults.set(selected.path, forKey: HerdrRuntimePaths.executableKey)
            defaults.set(useBundled ? session : nil, forKey: HerdrRuntimePaths.managedSessionKey)
            defaults.set(session, forKey: "HerdrLastSession")
            defaults.set(true, forKey: HerdrRuntimePaths.completedKey)
            if useBundled { resumedSessions.insert(session) }
            connectedSession = session
            setupDismissed = false
            showsSetup = false
        } catch {
            // A cancelled attempt has nothing to report.
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
            errorLog = (error as? HerdrRuntimeError)?.log
        }
    }

    private func report(_ step: HerdrSetupStep, attempt reported: Int) {
        guard isBusy, reported == attempt else { return }
        switch step {
        case .starting: progress = "Starting Herdr…"
        case .creatingSpace: progress = "Creating your first Space…"
        }
    }
}
