import Foundation

/// herdr-crew's `validate_transition`: a manifest edit must not change what a running role was
/// told. While a role has a live terminal, in this core session or in another one, the roster,
/// the board writer and its prompt stay as they are.
enum CrewManifestTransition {
    /// Why the current board would no longer be valid under `manifest`; nil when it still is.
    typealias BoardCheck = @Sendable (_ board: Data, _ manifest: CrewManifest) -> String?

    /// Largest board file that is read, as herdr-crew's readers limit it.
    static let maxBoardBytes = 4 << 20

    /// The project's crew id.
    static func crewID(root: String) -> String { CrewRoot.crewID(root: root) }

    /// What the check of a save cannot see, for the editor to say beside Save. herdr-core tells wooloo neither
    /// where a session keeps its state nor which other sessions exist, so the sessions beyond the selected one
    /// are those found under `stateDirectory`, which follows wooloo's own environment. wooloo starts the cores
    /// it connects to with that same environment, so only a core someone else started can differ.
    static let stateLimit = "The check covers the sessions in wooloo's state directory; a core running with an "
        + "XDG_STATE_HOME or HOME wooloo doesn't have is invisible, so close its terminals by hand before "
        + "changing prompts, roster or board writer."

    /// Whether the editor says `stateLimit` beside Save: only for the built-in engine, whose saves go through
    /// this check (the helper's go to herdr-crew), and only for changes the check can refuse.
    static func showsStateLimit(engine: CrewEngine, exists: Bool, draft: CrewDraft?, saved: CrewDraft?) -> Bool {
        guard engine == .native, exists, let draft, let saved else { return false }
        return draft.changesWhatTheSaveChecks(from: saved)
    }

    /// Where herdr-core keeps its sessions' terminal records.
    static func stateDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let state = environment["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? ((environment["HOME"] ?? NSHomeDirectory()) as NSString).appendingPathComponent(".local/state")
        return URL(fileURLWithPath: state).appendingPathComponent("herdr-core")
    }

    /// Checks the edit from `old` to `new`. `terminals` are those of `session`, the one being
    /// edited from, as its core lists them now; other sessions are read from their records under
    /// `stateDirectory`, so that checking them never starts their core. Anything that cannot be
    /// inspected refuses the edit.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func check(from old: CrewManifest, to new: CrewManifest, terminals: [CoreTerminal], session: String,
                      stateDirectory: URL, board: BoardCheck) throws {
        let same = CrewManifestEditor.same
        let rosterChanged = Set(old.roles.map(\.name)) != Set(new.roles.map(\.name))
        let writerChanged = !same(old.board.writer, new.board.writer)
        func promptChanged(_ role: CrewManifest.Role) -> Bool {
            new.role(role.name).map { !same($0.prompt, role.prompt) } ?? true
        }
        func checkTerminal(_ label: String, _ session: String) throws {
            guard let role = old.sessionRole(label), rosterChanged || writerChanged || promptChanged(role) else { return }
            throw CrewSaveError.refused("Close the terminal for \(label) in session \(session) before changing "
                + "its instructions, peers or board writer.")
        }

        let crew = crewID(root: old.root)
        // An address with a `/` belongs to another machine.
        for terminal in terminals where terminal.state == "live" && terminal.crewID == crew && !terminal.address.contains("/") {
            if let label = terminal.labels["crew.tab"] { try checkTerminal(label, session) }
        }
        if rosterChanged || writerChanged || old.roles.contains(where: promptChanged) {
            try checkOtherSessions(crew: crew, selected: session, in: stateDirectory, checkTerminal)
        }
        guard rosterChanged || writerChanged,
              let data = try CrewManifestStore.readFile(new.board.file, root: new.root, limit: maxBoardBytes) else { return }
        if let reason = board(data, new) {
            throw CrewSaveError.refused("The current board would be invalid: \(reason). "
                + "Update the board before changing these roles.")
        }
    }

    /// Terminals kept by a stopped core can resume their role, so their records count too. A missing
    /// state directory means herdr-core never ran here, so no other session is running.
    @available(*, noasync)
    private static func checkOtherSessions(crew: String, selected: String, in directory: URL,
                                           _ check: (String, String) throws -> Void) throws {
        let sessions: [String]
        do {
            sessions = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        } catch {
            // herdr-core never ran on this Mac: there are no other sessions.
            var status = stat()
            if lstat(directory.path, &status) != 0 && errno == ENOENT { return }
            throw CrewSaveError.refused("Cannot inspect local sessions at \(directory.path): \(error.localizedDescription)")
        }
        for session in sessions where !CrewManifestEditor.same(session, selected) {
            let folder = directory.appendingPathComponent(session).path
            var status = stat()
            guard lstat(folder, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { continue }
            let path = folder + "/terminals.json"
            let data: Data
            do {
                data = try Data(contentsOf: URL(fileURLWithPath: path))
            } catch {
                if stat(path, &status) != 0 && errno == ENOENT { continue }
                throw CrewSaveError.refused("Cannot inspect \(path): \(error.localizedDescription)")
            }
            guard let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let terminals = saved["terminals"] as? [String: Any] else {
                throw CrewSaveError.refused("Unrecognized terminal records at \(path)")
            }
            for case let terminal as [String: Any] in terminals.values where terminal["state"] as? String == "live" {
                let labels = terminal["labels"] as? [String: Any] ?? [:]
                let project = (labels["crew.project"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? labels["herdr.space"] as? String
                if project == crew, let label = labels["crew.tab"] as? String { try check(label, session) }
            }
        }
    }
}
