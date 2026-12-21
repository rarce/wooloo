import Foundation

/// Whether `claude` is ready for a native crew: found, new enough, with the options the roles' start
/// lines use, and signed in. Everything runs in `BlockingWork`, from `/`, with timeouts and capped
/// output, and nothing it reads is kept except what `Report` holds: of `claude auth status` only
/// the boolean `loggedIn` is read, never an email, organisation or plan.
///
/// The result is cached for the app run and refreshed on request (`checkAgain`). A plan preview
/// never waits for the login check (`forPreview`): its warnings are added to the reply after the
/// planner made its token, so they are not part of the token and a start, which never reads them,
/// cannot disagree with its preview.
enum CrewClaudeAvailability {
    /// The first Claude Code release in which `--append-system-prompt-file` works in an interactive
    /// session, from its official changelog. A floor, not a proof: a version that is newer can still
    /// lack a flag, which `--help` tells, and one that cannot be read is "unknown", not an error.
    static let minimumVersion = Version(2, 1, 69)

    /// The flags every start line carries: a new conversation (`--session-id`) or a resumed one
    /// (`--resume`), its name, and the role's prompt. `--append-system-prompt-file` is covered by the
    /// version floor and is not asked of `--help`.
    static let baseFlags: Set<String> = ["--session-id", "--resume", "--name"]

    /// What `--help` is asked about: the base flags and every one the roles' lines can add.
    static let knownFlags: Set<String> = baseFlags.union([
        "--model", "--effort", "--fallback-model", "--permission-mode", "--allowed-tools", "--disallowed-tools",
        "--tools", "--add-dir", "--agent",
    ])

    /// Spellings that mean the same flag.
    private static let aliases: [String: [String]] = ["--name": ["-n"]]

    // MARK: Version

    struct Version: Comparable, Hashable, Sendable, CustomStringConvertible {
        let major, minor, patch: Int

        init(_ major: Int, _ minor: Int, _ patch: Int) {
            self.major = major
            self.minor = minor
            self.patch = patch
        }

        /// The leading semantic version of the first line, such as `2.1.69 (Claude Code)` or `v2.1.70-beta`;
        /// nil for anything else.
        init?(parsing text: String) {
            guard let line = text.split(whereSeparator: \.isNewline).first(where: { !$0.allSatisfy(\.isWhitespace) }) else { return nil }
            var rest = Substring(line.drop(while: \.isWhitespace))
            if rest.first == "v" || rest.first == "V" { rest = rest.dropFirst() }
            var numbers: [Int] = []
            for index in 0..<3 {
                let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
                guard !digits.isEmpty, digits.count <= 6, let number = Int(digits) else { return nil }
                numbers.append(number)
                rest = rest.dropFirst(digits.count)
                if index < 2 {
                    guard rest.first == "." else { return nil }
                    rest = rest.dropFirst()
                }
            }
            // `2.1.69.1` or `2.1.699` after digits cannot reach here; a fourth number is not a semver.
            if rest.first == ".", rest.dropFirst().first?.isNumber == true { return nil }
            self.init(numbers[0], numbers[1], numbers[2])
        }

        var description: String { "\(major).\(minor).\(patch)" }

        static func < (left: Version, right: Version) -> Bool {
            (left.major, left.minor, left.patch) < (right.major, right.minor, right.patch)
        }
    }

    // MARK: Report

    enum Login: Equatable, Sendable {
        case signedIn, signedOut
        /// The check ran and said nothing usable.
        case unknown
        /// The check did not run (yet).
        case notChecked
    }

    enum Severity: Equatable, Sendable {
        /// Something the person should fix before roles can start well.
        case problem
        /// Something that could not be told.
        case unknown
    }

    enum Problem: Equatable, Sendable {
        case missing
        case tooOld(found: Version, minimum: Version)
        case versionUnknown
        case missingFlags([String])
        case flagsUnknown
        case signedOut
        case loginUnknown

        var severity: Severity {
            switch self {
            case .missing, .tooOld, .missingFlags, .signedOut: .problem
            case .versionUnknown, .flagsUnknown, .loginUnknown: .unknown
            }
        }

        /// One plain sentence, for a plan's warning and for the assistant's row.
        var message: String {
            switch self {
            case .missing:
                "claude was not found on this Mac, so no role can start. Install Claude Code, then check again."
            case .tooOld(let found, let minimum):
                "claude \(found) is older than \(minimum), the first version that supports the prompt file the roles start with. "
                    + "Update Claude Code, then check again."
            case .versionUnknown:
                "Could not tell which version of claude is installed; the roles need \(CrewClaudeAvailability.minimumVersion) or newer."
            case .missingFlags(let flags):
                "claude does not list \(flags.joined(separator: ", ")) in its help, which this crew's start lines use. "
                    + "Update Claude Code, then check again."
            case .flagsUnknown:
                "Could not read claude's help to check that it has the options this crew's start lines use."
            case .signedOut:
                "claude is signed out, so the roles will ask to sign in. Sign in to Claude Code in a terminal, then check again."
            case .loginUnknown:
                "Could not tell whether claude is signed in."
            }
        }
    }

    /// What was found. It holds nothing about the account but whether it is signed in.
    struct Report: Equatable, Sendable {
        /// Where `claude` is; nil when it was not found.
        var path: String?
        /// Nil with a path: unknown.
        var version: Version?
        var login: Login
        /// Every flag `--help` lists; nil when it could not be read.
        var helpFlags: Set<String>?
        var checkedAt: Date
        /// The flags the crew's lines use, which decide the `missingFlags` problem.
        var required: Set<String> = CrewClaudeAvailability.baseFlags
        /// The choices `--permission-mode` lists in the help; nil when they could not be read.
        var permissionModes: Set<String>?

        /// Whether `auto` can be passed to this `claude`: unknown when the help lists no choices.
        var autoMode: CrewClaudeOptions.AutoMode {
            guard let permissionModes else { return .unknown }
            return permissionModes.contains(CrewClaudeOptions.PermissionMode.auto.rawValue) ? .offered : .notOffered
        }

        /// The same facts judged against another crew's flags.
        func requiring(_ flags: Set<String>) -> Report {
            var copy = self
            copy.required = flags
            return copy
        }

        /// In the order a person fixes them; `missing` alone when there is no claude.
        var problems: [Problem] {
            guard path != nil else { return [.missing] }
            var found: [Problem] = []
            if let version {
                if version < CrewClaudeAvailability.minimumVersion {
                    found.append(.tooOld(found: version, minimum: CrewClaudeAvailability.minimumVersion))
                }
            } else {
                found.append(.versionUnknown)
            }
            if let helpFlags {
                let missing = required.filter { !CrewClaudeAvailability.lists($0, in: helpFlags) }.sorted()
                if !missing.isEmpty { found.append(.missingFlags(missing)) }
            } else {
                found.append(.flagsUnknown)
            }
            switch login {
            case .signedOut: found.append(.signedOut)
            case .unknown: found.append(.loginUnknown)
            case .signedIn, .notChecked: break
            }
            return found
        }

        /// Nothing to fix and nothing that could not be told. A login that was not checked does not count.
        var isReady: Bool { problems.isEmpty }
    }

    /// The warnings of a plan: the problems, not the unknowns, which are the assistant's row to show.
    static func warnings(_ report: Report) -> [String] {
        report.problems.filter { $0.severity == .problem }.map(\.message)
    }

    /// Whether `flag` (or an alias of it) is among the flags `--help` lists.
    static func lists(_ flag: String, in listed: Set<String>) -> Bool {
        listed.contains(flag) || (aliases[flag] ?? []).contains { listed.contains($0) }
    }

    // MARK: What this crew needs

    /// The flags `claude` is started with by this crew: the base ones and those of its roles' options.
    static func requiredFlags(manifest: CrewManifest, options: CrewClaudeOptions) -> Set<String> {
        var environment = CrewPlanner.Environment()
        environment.claude = options
        // A role in a worktree gets `--add-dir` when the project holds wooloo's skill; count it either way.
        environment.skillInstalled = true
        var flags = baseFlags
        for role in manifest.roles where role.kind == .claude {
            for word in CrewPlanner.agentArguments(manifest, environment, role.name) where knownFlags.contains(word) {
                flags.insert(word)
            }
        }
        return flags
    }

    /// Without a crew to read, the flags every start line has.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func requiredFlags(root: String) -> Set<String> {
        guard let (manifest, _) = try? CrewPlanner.load(root: root),
              let options = try? CrewClaudeOptions.load(root: root, manifest: manifest, autoMode: autoMode()) else { return baseFlags }
        return requiredFlags(manifest: manifest, options: options)
    }

    /// Whether the `claude` of this Mac offers `auto`, from what is cached (checked first if nothing is known);
    /// the plan and the start read the same answer, so that they cannot disagree about the lines.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func autoMode() -> CrewClaudeOptions.AutoMode { Store.shared.autoMode() }

    // MARK: Probe

    struct Limits: Equatable, Sendable {
        var version: TimeInterval = 5
        var help: TimeInterval = 5
        /// Long, because Claude Code signs out when a short command ends in the middle of a token refresh.
        var login: TimeInterval = 30
        var shell: TimeInterval = 5
        var output = 256_000
        static let standard = Limits()
    }

    /// The folders `claude` is looked for in after the app's own PATH: Claude Code's installers and the
    /// package managers' bins.
    static func standardDirectories(environment: [String: String]) -> [String] {
        let home = environment["HOME"] ?? NSHomeDirectory()
        var directories = ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        if let prefix = environment["NPM_CONFIG_PREFIX"], !prefix.isEmpty { directories.append(prefix + "/bin") }
        directories.append("\(home)/.npm-global/bin")
        return directories
    }

    /// The folders searched for `claude`: the app's PATH, then `extraDirectories` (the standard folders unless
    /// given, as tests do).
    private static func searchDirectories(environment: [String: String], extraDirectories: [String]?) -> [String] {
        var directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        directories += extraDirectories ?? standardDirectories(environment: environment)
        return directories.filter { $0.hasPrefix("/") }
    }

    /// What `claude` is run with: the folder it is in first, since it starts `node` from the PATH it is given,
    /// and nothing that makes it update or colour its output.
    private static func childEnvironment(path: String, directories: [String]) -> [String: String] {
        let folder = (path as NSString).deletingLastPathComponent
        let searched = [folder] + directories.filter { $0 != folder }
        return ["PATH": searched.joined(separator: ":"), "DISABLE_AUTOUPDATER": "1", "NO_COLOR": "1"]
    }

    /// Checks `claude` on this Mac. `login` also asks whether it is signed in (up to `limits.login`).
    /// `extraDirectories` replaces the standard folders searched after PATH (tests pass none).
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func probe(environment: [String: String] = ProcessInfo.processInfo.environment,
                      extraDirectories: [String]? = nil, login: Bool, required: Set<String> = baseFlags,
                      limits: Limits = .standard) -> Report {
        let directories = searchDirectories(environment: environment, extraDirectories: extraDirectories)
        guard let path = find(in: directories) ?? findThroughShell(environment: environment, limits: limits) else {
            return Report(path: nil, version: nil, login: .notChecked, helpFlags: nil, checkedAt: Date(), required: required)
        }
        let child = childEnvironment(path: path, directories: directories)
        var report = Report(path: path, version: nil, login: .notChecked, helpFlags: nil, checkedAt: Date(), required: required)
        if case .output(let text) = run(path, ["--version"], environment: child, timeout: limits.version, limit: limits.output) {
            report.version = Version(parsing: text)
        }
        if case .output(let text) = run(path, ["--help"], environment: child, timeout: limits.help, limit: limits.output) {
            let flags = optionNames(in: text)
            report.helpFlags = flags.isEmpty ? nil : flags
            report.permissionModes = permissionModes(in: text)
        }
        if login { report.login = loginState(path: path, environment: child, limits: limits) }
        return report
    }

    /// Only the version of `claude`: where it is (the folder searched as `probe` does) and `--version`, nothing else.
    /// nil when it is not found or says nothing readable.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func probeVersion(environment: [String: String] = ProcessInfo.processInfo.environment,
                             extraDirectories: [String]? = nil, limits: Limits = .standard) -> Version? {
        let directories = searchDirectories(environment: environment, extraDirectories: extraDirectories)
        guard let path = find(in: directories) ?? findThroughShell(environment: environment, limits: limits) else { return nil }
        guard case .output(let text) = run(path, ["--version"], environment: childEnvironment(path: path, directories: directories),
                                           timeout: limits.version, limit: limits.output) else { return nil }
        return Version(parsing: text)
    }

    /// Only the login check, for a report that already knows where `claude` is.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func probeLogin(of report: Report, environment: [String: String] = ProcessInfo.processInfo.environment,
                           extraDirectories: [String]? = nil, limits: Limits = .standard) -> Report {
        guard let path = report.path else { return report }
        let directories = searchDirectories(environment: environment, extraDirectories: extraDirectories)
        var copy = report
        copy.login = loginState(path: path, environment: childEnvironment(path: path, directories: directories), limits: limits)
        copy.checkedAt = Date()
        return copy
    }

    /// `claude` in the first of `directories` that holds an executable regular file of that name.
    static func find(in directories: [String]) -> String? {
        directories.lazy.map { "\($0)/claude" }.first(where: isExecutableFile)
    }

    /// An absolute path to an executable regular file (links followed).
    static func isExecutableFile(_ path: String) -> Bool {
        var status = stat()
        return path.hasPrefix("/") && stat(path, &status) == 0 && status.st_mode & S_IFMT == S_IFREG && access(path, X_OK) == 0
    }

    /// Role terminals run the user's shell as an interactive login shell, so a `claude` that only a profile
    /// or `.zshrc` puts on the PATH (nvm, npm setups) is reachable there. Asked once, only when the search
    /// came up empty, with a timeout (an interactive shell ignores SIGTERM, so one that hangs is stopped by
    /// the SIGKILL 2 s later).
    ///
    /// The shell's own output is thrown away and its answer goes to a file: a profile that leaves a
    /// background process holding the shell's output would otherwise keep a reader waiting long after the
    /// shell was stopped, and whatever a profile or a logout script prints could be taken for the answer.
    /// The file is in a private folder made for the occasion, and its path reaches the shell as
    /// `$WOOLOO_CLAUDE_ANSWER`, which sh, bash, zsh and fish all expand (fish has no `$1`); the shell makes
    /// the file itself, so a `noclobber` from its rc file does not apply. It is read after the shell exited
    /// or was stopped, and what it holds must be an absolute path to an executable file named `claude` (an
    /// alias is no path). The folder and the file are removed. The shell is not given a process group of its
    /// own, since that would change the runner every caller shares; a background process a profile starts
    /// is left running, as it is in a role's terminal.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func findThroughShell(environment: [String: String], limits: Limits) -> String? {
        guard let shell = environment["SHELL"], isExecutableFile(shell) else { return nil }
        var template = Array(((NSTemporaryDirectory() as NSString).appendingPathComponent("wooloo-claude-XXXXXX")).utf8CString)
        guard mkdtemp(&template) != nil else { return nil }
        let directory = String(cString: template)
        let answer = directory + "/answer"
        defer {
            unlink(answer)
            // Fails if a profile left something else in the folder: an empty-looking folder of ours stays
            // in the temporary directory, which the system clears. Never removed recursively.
            rmdir(directory)
        }
        _ = try? WorkspaceFiles.run(
            "/bin/sh", ["-c", #"cd / || exit 1; exec "$0" "$@" >/dev/null 2>&1"#, shell, "-i", "-l", "-c",
                        #"command -v claude > "$WOOLOO_CLAUDE_ANSWER""#],
            environment: ["WOOLOO_CLAUDE_ANSWER": answer],
            limit: limits.output, timeout: limits.shell, label: "claude-check")
        // Never through a link, never more than a path, and only a regular file: non-blocking, so that a
        // FIFO a profile made in its place (`mkfifo`) cannot hang the open or the read.
        let descriptor = open(answer, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return nil }
        var buffer = [UInt8](repeating: 0, count: 4_096)
        let count = read(descriptor, &buffer, buffer.count)
        guard count > 0 else { return nil }
        let text = String(decoding: buffer[0..<count], as: UTF8.self)
        guard let line = text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty }), isExecutableFile(line), (line as NSString).lastPathComponent == "claude" else { return nil }
        return line
    }

    /// The option names a help text lists: `--name`, `-n`, `--effort`, but not `--effort-level` for `--effort`.
    static func optionNames(in help: String) -> Set<String> {
        guard let expression = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_-])(--?[A-Za-z][A-Za-z0-9-]*)"#) else { return [] }
        let range = NSRange(help.startIndex..., in: help)
        var names: Set<String> = []
        for match in expression.matches(in: help, range: range) {
            if let found = Range(match.range(at: 1), in: help) { names.insert(String(help[found])) }
        }
        return names
    }

    /// The choices the help gives for `--permission-mode`, as in `(choices: "acceptEdits", "auto", ...)`, which may
    /// wrap onto the next lines; nil when the option is not described that way. Only the option's own entry is
    /// read: it ends where the next option's begins.
    static func permissionModes(in help: String) -> Set<String>? {
        let option = #"(?m)^[ \t]+(?:-[A-Za-z],[ \t]+)?"#
        guard let start = try? NSRegularExpression(pattern: option + #"--permission-mode\b"#),
              let found = start.firstMatch(in: help, range: NSRange(help.startIndex..., in: help)),
              let begin = Range(found.range, in: help) else { return nil }
        var entry = String(help[begin.upperBound...])
        if let next = try? NSRegularExpression(pattern: option + #"--?[A-Za-z]"#),
           let following = next.firstMatch(in: entry, range: NSRange(entry.startIndex..., in: entry)),
           let end = Range(following.range, in: entry) {
            entry = String(entry[..<end.lowerBound])
        }
        guard let marker = entry.range(of: "choices:"), let close = entry[marker.upperBound...].firstIndex(of: ")") else { return nil }
        let list = String(entry[marker.upperBound..<close])
        guard let quoted = try? NSRegularExpression(pattern: #""([^"]+)""#) else { return nil }
        var modes: Set<String> = []
        for match in quoted.matches(in: list, range: NSRange(list.startIndex..., in: list)) {
            if let name = Range(match.range(at: 1), in: list) { modes.insert(String(list[name])) }
        }
        return modes.isEmpty ? nil : modes
    }

    /// `loggedIn` of `claude auth status --json`, and nothing else: it is decoded into one optional
    /// Boolean, so the rest of the answer is never held. The exit status does not matter (a signed-out
    /// Claude can exit non-zero with the answer on its output).
    static func loginState(path: String, environment: [String: String], limits: Limits) -> Login {
        let text: String
        switch run(path, ["auth", "status", "--json"], environment: environment, timeout: limits.login, limit: limits.output) {
        case .output(let output), .failed(let output): text = output
        case .unavailable: return .unknown
        }
        return loggedIn(in: text).map { $0 ? .signedIn : .signedOut } ?? .unknown
    }

    private struct AuthStatus: Decodable {
        let loggedIn: Bool?
    }

    static func loggedIn(in text: String) -> Bool? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func decode(_ text: String) -> AuthStatus? { try? JSONDecoder().decode(AuthStatus.self, from: Data(text.utf8)) }
        if let status = decode(trimmed) { return status.loggedIn }
        // A notice before or after the JSON.
        if let open = trimmed.firstIndex(of: "{"), let close = trimmed.lastIndex(of: "}"), open < close,
           let status = decode(String(trimmed[open...close])) { return status.loggedIn }
        return nil
    }

    enum Outcome: Equatable {
        /// Exited zero.
        case output(String)
        /// Exited non-zero (or was stopped) after printing this, which may be the answer.
        case failed(String)
        /// Could not be started.
        case unavailable
    }

    /// Runs `executable` from `/`, with its stderr discarded, so that what a failed command reports is
    /// its output and nothing about the machine is left in a message. `exec` keeps one process, so the
    /// timeout stops it.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func run(_ executable: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval,
                    limit: Int) -> Outcome {
        do {
            let data = try WorkspaceFiles.run(
                "/bin/sh", ["-c", #"cd / || exit 1; exec "$0" "$@" 2>/dev/null"#, executable] + arguments,
                environment: environment, limit: limit, timeout: timeout, label: "claude-check")
            return .output(String(decoding: data, as: UTF8.self))
        } catch WorkspaceFileError.outputTooLarge {
            return .unavailable
        } catch WorkspaceFileError.message(let output) {
            return output == "Command failed" ? .unavailable : .failed(output)
        } catch {
            return .unavailable
        }
    }

    // MARK: Cache

    /// What is known this app run. `probe` is replaced by tests.
    final class Store: @unchecked Sendable {
        /// Probes `claude`; given what is known, it runs only what is missing from it.
        typealias Probe = @Sendable (_ known: Report?, _ login: Bool) -> Report

        static let shared = Store(probe: { known, login in
            if let known, known.path != nil, login, known.login == .notChecked {
                return CrewClaudeAvailability.probeLogin(of: known)
            }
            return CrewClaudeAvailability.probe(login: login)
        })

        /// How long a problem is believed in a plan preview before it is looked at again.
        static let staleAfter: TimeInterval = 60

        private let lock = NSLock()
        private let probe: Probe
        private var report: Report?
        private var running: Task<Void, Never>?
        private var generation = 0
        private var warming = false

        init(probe: @escaping Probe, versionProbe: @escaping @Sendable () -> Version? = { CrewClaudeAvailability.probeVersion() },
             now: @escaping @Sendable () -> Date = { Date() }) {
            self.probe = probe
            self.versionProbe = versionProbe
            self.now = now
        }

        // MARK: The installed version, with its own age

        /// How long the installed version is believed before it is read again: `claude` updates itself in the background,
        /// so the report of the app run goes stale, and `claude --version` is not for every refresh of the roster.
        static let versionMaxAge: TimeInterval = 300

        private let versionProbe: @Sendable () -> Version?
        private let now: @Sendable () -> Date
        private var installed: (version: Version?, at: Date)?
        private var versionTask: Task<Version?, Never>?
        private var versionGeneration = 0

        /// What was read last, without any work.
        var knownInstalledVersion: Version? { lock.withLock { installed?.version } }

        /// The installed version: what was read within `maxAge`, else read now (`claude --version` only, off the main
        /// thread). Callers that arrive while it is read share that read. A read that fails keeps the last version known.
        /// `force` reads again whatever its age (after a restart, and for "Check Again").
        func installedVersion(maxAge: TimeInterval = Store.versionMaxAge, force: Bool = false) async -> Version? {
            enum Step { case known(Version?), wait(Task<Version?, Never>) }
            let step: Step = lock.withLock {
                if !force, let installed, now().timeIntervalSince(installed.at) < maxAge { return .known(installed.version) }
                if !force, let versionTask { return .wait(versionTask) }
                versionGeneration += 1
                let generation = versionGeneration
                let task = Task<Version?, Never> {
                    let read = (try? await BlockingWork.run { self.versionProbe() }) ?? nil
                    return self.lock.withLock {
                        // A read forced since this one began has already replaced it.
                        guard self.versionGeneration == generation else { return self.installed?.version }
                        self.versionTask = nil
                        let kept = read ?? self.installed?.version
                        self.installed = (kept, self.now())
                        return kept
                    }
                }
                versionTask = task
                return .wait(task)
            }
            switch step {
            case .known(let version): return version
            case .wait(let task): return await task.value
            }
        }

        /// What is known now, without any work.
        var known: Report? { lock.withLock { report } }

        private enum Step {
            case ready(Report)
            case wait(Task<Void, Never>)
        }

        private func step(needLogin: Bool) -> Step {
            lock.withLock {
                if let running { return .wait(running) }
                if let report, !needLogin || report.login != .notChecked || report.path == nil { return .ready(report) }
                let generation = generation
                let known = report
                let task = Task<Void, Never> {
                    let result = (try? await BlockingWork.run { self.probe(known, needLogin) })
                    self.lock.withLock {
                        // A check requested again since this one began has already replaced it.
                        guard self.generation == generation else { return }
                        self.running = nil
                        guard let result else { return }
                        // What was known when this probe began may be older than what is known now (a preview
                        // that looked again). A probe that began with nothing known is taken whole if there is
                        // still nothing; otherwise only its login counts, and only for the same `claude`.
                        if var current = self.report {
                            guard current.path == result.path, result.login != .notChecked else { return }
                            current.login = result.login
                            self.report = current
                        } else {
                            self.report = result
                        }
                    }
                }
                running = task
                return .wait(task)
            }
        }

        /// The report, probing if nothing is known, or the login is wanted and was not checked. Callers
        /// that arrive meanwhile share the probe that runs.
        func current(login: Bool, required: Set<String>) async -> Report {
            // A probe whose work was cancelled produces nothing: after a few tries, what is known is all there is.
            for _ in 0..<3 {
                switch step(needLogin: login) {
                case .ready(let report): return report.requiring(required)
                case .wait(let task): await task.value
                }
            }
            return (known ?? Report(path: nil, version: nil, login: .notChecked, helpFlags: nil, checkedAt: Date())).requiring(required)
        }

        /// Forgets what is known and checks again.
        func checkAgain(login: Bool, required: Set<String>) async -> Report {
            lock.withLock {
                generation += 1
                report = nil
                running = nil
                warming = false
                installed = nil
                versionTask = nil
                versionGeneration += 1
            }
            return await current(login: login, required: required)
        }

        /// Stores `report` if what is known is still `old`; returns what is known then.
        private func replace(with report: Report, ifStill old: Report?) -> Report {
            lock.withLock {
                if self.report == old { self.report = report }
                return self.report ?? report
            }
        }

        /// What this `claude` offers of `auto`, from the cache or a probe without the login check. Only an
        /// `offered` is believed for the whole run: a `notOffered` or `unknown` older than `staleAfter` is looked at
        /// again, as a problem is in a preview, so that updating `claude` takes effect without relaunching wooloo.
        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        func autoMode() -> CrewClaudeOptions.AutoMode {
            var result = known ?? replace(with: probe(nil, false), ifStill: nil)
            if result.autoMode != .offered, Date().timeIntervalSince(result.checkedAt) > Self.staleAfter {
                var fresh = probe(nil, false)
                if fresh.path == result.path { fresh.login = result.login }
                result = replace(with: fresh, ifStill: result)
            }
            return result.autoMode
        }

        /// What a plan preview shows: what is cached, or a probe without the login check, which a preview
        /// never waits for. The login check is started in the background, once, for the next preview.
        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        func forPreview(required: Set<String>) -> Report {
            var result = known ?? replace(with: probe(nil, false), ifStill: nil)
            // A problem that was there a minute ago may have been fixed since; the person has no button
            // for it in the plan, so a stale one is looked at again (what is known of the login stays).
            let stale = result.requiring(required).problems.contains {
                switch $0 {
                case .missing, .tooOld, .missingFlags: true
                default: false
                }
            } && Date().timeIntervalSince(result.checkedAt) > Self.staleAfter
            if stale {
                var fresh = probe(nil, false)
                if fresh.path == result.path { fresh.login = result.login }
                result = replace(with: fresh, ifStill: result)
            }
            if result.path != nil, result.login == .notChecked {
                let start = lock.withLock { () -> Bool in
                    guard !warming, running == nil else { return false }
                    warming = true
                    return true
                }
                if start {
                    Task {
                        _ = await self.current(login: true, required: required)
                        // Whether or not it brought a login (it may have been dropped, or `claude` may have
                        // changed meanwhile), the next preview warms again if there is still none.
                        self.lock.withLock { self.warming = false }
                    }
                }
            }
            return result.requiring(required)
        }
    }

    /// The report cached for the app run, checked first if nothing is known. With `login`, also whether
    /// `claude` is signed in, which can take up to 30 s; callers that must not wait use `forPreview`.
    static func current(login: Bool = true, required: Set<String> = baseFlags) async -> Report {
        await Store.shared.current(login: login, required: required)
    }

    /// What is known now, without any work.
    static func cached(required: Set<String> = baseFlags) -> Report? { Store.shared.known?.requiring(required) }

    /// The installed version, read again when it is older than `maxAge` (see `Store.installedVersion`).
    static func installedVersion(maxAge: TimeInterval = Store.versionMaxAge, force: Bool = false) async -> Version? {
        await Store.shared.installedVersion(maxAge: maxAge, force: force)
    }

    /// "Check Again": forgets the cache and checks anew.
    static func checkAgain(login: Bool = true, required: Set<String> = baseFlags) async -> Report {
        await Store.shared.checkAgain(login: login, required: required)
    }

    /// For a plan preview, in `BlockingWork`: never waits for the login check.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func forPreview(required: Set<String> = baseFlags) -> Report {
        Store.shared.forPreview(required: required)
    }
}
