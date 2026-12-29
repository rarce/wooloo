import Foundation
import XCTest
@testable import wooloo

/// Disposable directories and Git repositories under /private/tmp for tests that run real git.
/// Git reads no global or system config while it exists, so the user's signing, hooks or diff
/// settings cannot change the results.
final class WorkspaceGitSandbox {
    /// The git that wooloo runs. macOS's `/usr/bin/git` only looks for the real one, which takes longer than most commands of a test.
    static let git = WorkspaceFiles.localGit ?? "/usr/bin/git"

    let base: String
    private let savedEnvironment: [String: String?]

    /// `name` is the sandbox folder; a fixed one keeps paths shown in snapshots stable.
    init(name: String = UUID().uuidString) throws {
        base = "/private/tmp/wooloo-tests/\(name)"
        try? FileManager.default.removeItem(atPath: base)
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        let isolated = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
        savedEnvironment = isolated.keys.reduce(into: [:]) { $0.updateValue(ProcessInfo.processInfo.environment[$1], forKey: $1) }
        for (key, value) in isolated { setenv(key, value, 1) }
        WorkspaceFiles.forgetRecentResults()
    }

    func tearDown() {
        for (key, value) in savedEnvironment {
            if let value { setenv(key, value, 1) } else { unsetenv(key) }
        }
        try? FileManager.default.removeItem(atPath: base)
    }

    func path(_ name: String) -> String { base + "/" + name }

    func location(_ name: String) -> WorkspaceFileLocation {
        WorkspaceFileLocation(machine: nil, session: "test", workspaceID: name, workspaceLabel: name, root: path(name))
    }

    /// Runs a shell script in `name` (the sandbox itself when nil) and returns its output.
    @discardableResult
    func sh(_ script: String, in name: String? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let directory = name.map(path) ?? base
        // Enter the fixture in the child shell so the runner's working directory stays independent.
        process.arguments = ["-c", "set -e\ncd \"$1\"\nshift\n" + script, "/bin/sh", directory]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let data = try process.runAndWait()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw WorkspaceFileError.message("Script failed (\(process.terminationStatus)) in \(directory): \(text)")
        }
        // Changes made here bypass WorkspaceFiles, so shared loads must not hide them.
        WorkspaceFiles.forgetRecentResults()
        return text
    }

    /// Creates a repository on branch `main` with the given files committed as "Initial".
    @discardableResult
    func repository(_ name: String, files: [String: String] = ["a.txt": "one\n"]) throws -> WorkspaceFileLocation {
        try sh("git init -q -b main \(WorkspaceFiles.quote(name))")
        try configure(name)
        try write(files, in: name)
        try sh("git add -A && git commit -q -m Initial", in: name)
        return location(name)
    }

    func configure(_ name: String) throws {
        try sh("git config user.name 'Test Author' && git config user.email test@example.com", in: name)
    }

    func write(_ files: [String: String], in name: String) throws {
        for (file, contents) in files {
            let url = URL(fileURLWithPath: path(name)).appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: false, encoding: .utf8)
        }
    }

    /// The commits that Explorer > History shows for `location`, from top to bottom.
    func shownCommits(at location: WorkspaceFileLocation) throws -> [HistoryCommit] {
        guard let reading = try WorkspaceFiles.history(at: location) else { return [] }
        return HistoryGraph(reading).rows().compactMap { row in
            if case .commit(let commit, _) = row.content { commit } else { nil }
        }
    }

    func read(_ file: String, in name: String) throws -> String {
        try String(contentsOfFile: path(name) + "/" + file, encoding: .utf8)
    }
}

extension Process {
    /// Runs the process, writes `input` to its standard input pipe, and returns what its standard
    /// output pipe received once it exits. It waits through the termination handler, not
    /// `waitUntilExit()`, which on the test's main thread notices the exit 60–140 ms late.
    @discardableResult
    func runAndWait(writing input: Data? = nil) throws -> Data {
        let exited = DispatchSemaphore(value: 0)
        terminationHandler = { _ in exited.signal() }
        try run()
        if let input, let pipe = standardInput as? Pipe {
            pipe.fileHandleForWriting.write(input)
            try pipe.fileHandleForWriting.close()
        }
        let data = (standardOutput as? Pipe)?.fileHandleForReading.readDataToEndOfFile() ?? Data()
        exited.wait()
        return data
    }
}
