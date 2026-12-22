#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

extension CrewPlanTerminal {
    /// The terminals `connection`'s core lists now, all sessions' crews included. Blocks on the
    /// connection: call it inside `WorkspaceFiles.blocking`.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func list(on connection: CoreConnection) throws -> [CrewPlanTerminal] {
        try connection.call("terminal.list", [:], as: CrewPlanTerminal.List.self).terminals
    }

    /// The terminals `connection`'s core lists now, those of the crew `crew` read in full
    /// (`terminal.get`: the foreground and its pid, which the list may leave out), and so is a live
    /// one of another crew or of none whose program the list leaves out, for the names in use. One
    /// that ended since the list is left out. Blocks on the connection.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(on connection: CoreConnection, crew: String, machines: Set<String> = []) throws -> [CrewPlanTerminal] {
        var terminals: [CrewPlanTerminal] = []
        for listed in try list(on: connection) {
            let machine = CrewPlanner.machine(of: listed.address)
            guard listed.state == "live", CrewPlanner.crewOf(listed, is: crew), machine.map(machines.contains) ?? true else {
                // The names in use come from the program in front of each live terminal here: a list
                // that leaves it out is completed with the terminal's own record.
                guard listed.state == "live", !listed.address.contains("/"), listed.foreground?.argv == nil else {
                    terminals.append(listed)
                    continue
                }
                do {
                    terminals.append(try connection.call("terminal.get", ["terminal": listed.address], as: CrewPlanTerminal.self))
                } catch CoreProtocolError.remote(kind: "not_found", _) {}
                continue
            }
            do {
                terminals.append(try connection.call("terminal.get", ["terminal": listed.address], as: CrewPlanTerminal.self))
            } catch CoreProtocolError.remote(kind: "not_found", _) {
            } catch where listed.address.contains("/") {
                // A machine that cannot be reached does not stop the plan of the crew: its role stays as the list shows it,
                // marked, so that the plan leaves it alone instead of planning from what the list lacks.
                var unread = listed
                unread.unread = true
                terminals.append(unread)
            }
        }
        return terminals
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
        let (manifest, text) = try load(root: root)
        return try preview(manifest, manifestText: text, terminals: terminals, appSpace: appSpace) {
            try CrewPlanInputs.environment(for: manifest, host: host, fresh: fresh)
        }
    }

    /// The manifest of the crew at `root`, with its text: refused as the helper refuses a missing
    /// or invalid one, or one that would write outside the checkout.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func load(root: String) throws -> (manifest: CrewManifest, text: String) {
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
        if let problem = manifest.generatedPathProblem() { throw Failure(problem.message) }
        return (manifest, text)
    }

    /// The hub's role of the crew `crew`, for one of its terminals whose labels do not say that it was the hub: nil unless its hosts file
    /// places a role on a machine. `directory` is where core started the terminal, which typing in it does not change; it is believed only
    /// if the project it belongs to is this crew's, whose label is a digest of its folder. Nil also when anything cannot be read. It is asked as a
    /// tab closes, so it runs no process, and for a crew with no hosts file it only looks for that file.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func hubRoleOfPlacedCrew(_ crew: String, startedIn directory: String) -> String? {
        guard let root = mainCheckout(of: directory), case .hosts(let hosts) = CrewHostsStore.load(path: root + "/.git/" + CrewHosts.file),
              !hosts.isEmpty, crewID(root: root) == crew else { return nil }
        if let hub = hosts.hub { return hub }
        guard let manifest = try? load(root: root).manifest else { return nil }
        return hosts.hubRole(writer: manifest.board.writer, roles: manifest.roles.map(\.name))
    }

    /// The main checkout of the repository that `directory` is in, read from its files as Git does: the nearest `.git` above it, which is the
    /// common directory, or in a worktree a file that names the worktree's own (`gitdir:`), which names the common one (`commondir`). Nil for a
    /// repository whose common directory is not the `.git` of a checkout. What it returns is not checked here.
    private static func mainCheckout(of directory: String) -> String? {
        func firstLine(_ path: String) -> String? {
            var status = stat()
            guard stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= 8192,
                  let data = FileManager.default.contents(atPath: path) else { return nil }
            return String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init)
        }
        func resolved(_ path: String, in folder: String) -> String {
            ((path.hasPrefix("/") ? path : folder + "/" + path) as NSString).standardizingPath
        }
        guard directory.hasPrefix("/") else { return nil }
        var folder = (directory as NSString).standardizingPath
        while true {
            let git = folder == "/" ? "/.git" : folder + "/.git"
            var status = stat()
            if stat(git, &status) == 0 {
                if status.st_mode & S_IFMT == S_IFDIR { return folder }
                guard let line = firstLine(git), line.hasPrefix("gitdir:") else { return nil }
                let own = resolved(line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces), in: folder)
                guard let named = firstLine(own + "/commondir") else { return nil }
                let common = resolved(named, in: own)
                return common.hasSuffix("/.git") ? String(common.dropLast("/.git".count)) : nil
            }
            guard folder != "/" else { return nil }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }
}
