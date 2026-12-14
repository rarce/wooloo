import Foundation

extension CrewPlanTerminal {
    /// The terminals `connection`'s core lists now, all sessions' crews included. Blocks on the
    /// connection: call it inside `WorkspaceFiles.blocking`.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func list(on connection: CoreConnection) throws -> [CrewPlanTerminal] {
        try connection.call("terminal.list", [:], as: CrewPlanTerminal.List.self).terminals
    }
}

extension CrewPlanner {
    /// The plan of the crew at `root` (its main checkout), with its files read off the main thread.
    /// `terminals` are all the live terminals of the core. Nothing is written.
    static func preview(root: String, terminals: [CrewPlanTerminal], appSpace: String?,
                        fresh: Bool = false) async throws -> Preview {
        try await WorkspaceFiles.blocking(on: nil) {
            try previewBlocking(root: root, terminals: terminals, appSpace: appSpace, fresh: fresh, host: .live)
        }
    }

    /// The same, for a thread that may block, and any host.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func previewBlocking(root: String, terminals: [CrewPlanTerminal], appSpace: String?, fresh: Bool,
                                host: CrewBoardHost) throws -> Preview {
        guard let text = try CrewManifestStore.read(root: root).text else { throw Failure("No crew manifest") }
        let manifest: CrewManifest
        switch CrewManifest.parse(text: text, root: root) {
        case .success(let parsed): manifest = parsed
        case .failure(let errors):
            throw Failure(errors.errors.map { error in
                let place = error.line.flatMap { line in error.column.map { ":\(line):\($0)" } } ?? ""
                return "herdr-crew: \(CrewBoardPath.join(root, CrewManifest.file))\(place): \(error.message)"
            }.joined(separator: "\n"))
        }
        // `files::validate_config`: every file a start writes must be inside the checkout.
        var paths: [(String, CrewManifest.PathKind)] = [
            (manifest.board.file, .file), (CrewPlanner.schemaFile, .file), (CrewPlanner.promptsDirectory, .directory),
        ]
        paths += manifest.roles.map { ("\(CrewPlanner.promptsDirectory)/\($0.name).txt", .file) }
        if let worktrees = manifest.worktrees { paths.append((worktrees.dir, .directory)) }
        for (relative, kind) in paths {
            if case .failure(let problem) = CrewManifest.validatePath(root: root, relative: relative, kind: kind) {
                throw Failure(problem.message)
            }
        }
        return try preview(manifest, manifestText: text, terminals: terminals, appSpace: appSpace) {
            try CrewPlanInputs.environment(for: manifest, host: host, fresh: fresh)
        }
    }
}
