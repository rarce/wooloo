import Foundation

/// The app's way into a manifest, through `WorkspaceFiles`. `wooloo-crew` leaves this file out.
extension CrewManifest {
    /// Reads and validates `<root>/.herdr/crew.toml` off the main thread; nil when there is none.
    static func read(root: String) async throws -> Result<CrewManifest, CrewManifestErrors>? {
        try await WorkspaceFiles.blocking(on: nil) { try readBlocking(root: root) }
    }

    /// The main checkout of the project `directory` belongs to, where the manifest lives,
    /// resolved as herdr-crew does (`git::main_root`): a linked worktree maps to its main checkout,
    /// a main checkout or a submodule to its own top level. Local directories only.
    static func mainRoot(of directory: String) async throws -> String {
        try await WorkspaceFiles.blocking(on: nil) { try mainRootBlocking(of: directory) }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func mainRootBlocking(of directory: String) throws -> String {
        do {
            return try CrewRoot.main(of: directory, git: workspaceGit)
        } catch let problem as CrewRoot.Problem {
            throw WorkspaceFileError.message(problem.message)
        }
    }

    /// `CrewRoot.Git` over the app's Git.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func workspaceGit(_ directory: String, _ args: [String]) throws -> String {
        let location = WorkspaceFileLocation(machine: nil, session: "", workspaceID: "", workspaceLabel: "", root: directory)
        let data = try WorkspaceFiles.git(location, args, limit: 64_000)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}

extension CrewProjectLock {
    /// Takes the lock of the project at `root`, giving up the wait when `cancellation` is cancelled.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    convenience init(root: String, wait: TimeInterval = CrewProjectLock.wait,
                     cancellation: ProcessCancellation? = nil) throws {
        try self.init(commonDirectory: CrewRoot.commonDirectory(of: root, git: CrewManifest.workspaceGit),
                      wait: wait, isCancelled: { cancellation?.isCancelled == true })
    }
}
