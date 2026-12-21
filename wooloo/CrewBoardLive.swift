import Foundation

extension CrewManifest: CrewBoardManifest {
    var boardWriter: String { board.writer }
    var boardFile: String { board.file }
    func boardSessionOrder(_ name: String) -> (index: Int, instance: Int)? { sessionOrder(name) }
}

extension CrewBoardSchema.Input {
    /// What `status.schema.json` says of `manifest`.
    init(_ manifest: CrewManifest) {
        self.init(
            roles: manifest.roles.map(\.name), extras: manifest.roles.filter(\.extra).map(\.name),
            writer: manifest.board.writer, file: manifest.board.file, isTree: manifest.isTree)
    }
}

extension CrewBoardHost {
    /// The app's: `CrewManifest`'s parsing and path checks, and the shared local Git runner.
    static var live: CrewBoardHost {
        CrewBoardHost(
            validate: { root, relative, kind in
                switch CrewManifest.validatePath(root: root, relative: relative, kind: kind == .file ? .file : .directory) {
                case .success(let path): return .success(path)
                case .failure(let problem): return .failure(CrewBoardReader.Failure(problem.message))
                }
            },
            git: { directory, arguments in
                let location = WorkspaceFileLocation(machine: nil, session: "", workspaceID: "", workspaceLabel: "", root: directory)
                do {
                    let output = String(decoding: try WorkspaceFiles.git(location, arguments, limit: 64_000), as: UTF8.self)
                    return output.hasSuffix("\n") ? String(output.dropLast()) : output
                } catch {
                    throw CrewBoardReader.Failure("git \(arguments.joined(separator: " ")) failed: \(error.localizedDescription)")
                }
            },
            parseManifest: { text, root in
                switch CrewManifest.parse(text: text, root: root) {
                case .success(let manifest): return .success(manifest)
                case .failure(let errors):
                    // `Error`'s display in herdr-crew: the whole path of the manifest, after its name.
                    let file = CrewBoardPath.join(root, CrewManifest.file)
                    return .failure(CrewBoardReader.Failure(errors.errors.map { error in
                        let place = error.line.flatMap { line in error.column.map { ":\(line):\($0)" } } ?? ""
                        return "herdr-crew: \(file)\(place): \(error.message)"
                    }.joined(separator: "\n")))
                }
            },
            // What the `claude` this Mac starts the roles with offers, as the plan and the start both read it.
            autoMode: { CrewClaudeAvailability.autoMode() })
    }
}

extension CrewBoardReader {
    /// The board of the checkout `root` (its main checkout), read off the main thread.
    static func read(root: String) async throws -> CrewBoard {
        let json = try await WorkspaceFiles.blocking(on: nil) { read(root: root, host: .live) }
        return try JSONDecoder().decode(CrewBoard.self, from: Data(json.compact.utf8))
    }
}
