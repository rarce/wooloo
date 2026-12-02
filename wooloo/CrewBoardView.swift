import SwiftUI

struct CrewBoard: Decodable, Sendable {
    enum State: String, Decodable { case ready, invalid, missing, noManifest, wiki }
    struct Session: Decodable {
        let role, state, now: String
        let next: [String]
        let note, updatedAt: String?
    }
    struct Owner: Decodable { let urgent, beforeMain, optional: [String] }
    struct Activity: Decodable { let at, text: String }
    struct Content: Decodable {
        let updatedAt: String
        let sessions: [Session]
        let owner: Owner
        let recent: [Activity]
    }
    let state: State
    let path, watchPath, writer, error: String?
    let content: Content?
}

@MainActor
final class CrewBoardModel: ObservableObject {
    @Published private(set) var board: CrewBoard?
    @Published private(set) var lastRead: Date?
    @Published private(set) var message: String?
    @Published private(set) var crew: String?
    private var watcher: WorkspaceFileWatcher?
    private var watchedDirectories: Set<String> = []
    private var watchedFiles: Set<String> = []
    private var read: (() async throws -> CrewReply)?
    private var pending: Task<Void, Never>?
    private var again = false
    private var generation = 0

    func start(read: @escaping () async throws -> CrewReply) {
        stop()
        board = nil
        lastRead = nil
        message = nil
        crew = nil
        self.read = read
        refresh()
    }

    func stop() {
        generation += 1
        pending?.cancel()
        pending = nil
        again = false
        read = nil
        watcher?.stop()
        watcher = nil
        watchedDirectories = []
        watchedFiles = []
    }

    func refresh() {
        guard let read else { return }
        if pending != nil { again = true; return }
        let token = generation
        pending = Task { [self] in
            repeat {
                again = false
                do {
                    let result = try await read()
                    guard generation == token else { return }
                    guard let incoming = result.board else { throw WorkspaceFileError.message("Missing board response.") }
                    crew = result.crew
                    let manifest = URL(fileURLWithPath: result.root).appendingPathComponent(".herdr/crew.toml").path
                    let files = Set([manifest, incoming.watchPath ?? incoming.path ?? board?.path].compactMap { $0 })
                    if watchedFiles != files { again = true }
                    watchedFiles = files
                    // Watch the nearest existing parents, including when .herdr or a custom
                    // board directory has not been created. Narrow the stream as they appear.
                    let directories = Set(watchedFiles.map { file in
                        var directory = URL(fileURLWithPath: file).deletingLastPathComponent()
                        while directory.path != result.root && directory.path != "/"
                                && !FileManager.default.fileExists(atPath: directory.path) {
                            directory.deleteLastPathComponent()
                        }
                        return directory.path
                    })
                    if watchedDirectories != directories || watcher == nil {
                        let caseSensitive = (try? URL(fileURLWithPath: result.root).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == true
                        watcher = WorkspaceFileWatcher(paths: Array(directories)) { [weak self] events in
                            guard let self else { return }
                            if events.contains(where: { event in
                                event.requiresRescan || self.watchedFiles.contains { path in
                                    let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
                                    return path.compare(event.path, options: options) == .orderedSame
                                        || path.range(of: event.path + "/", options: options.union(.anchored)) != nil
                                }
                            }) { refresh() }
                        }
                        watchedDirectories = directories
                        // Close the gap between the initial read and installing the directory stream.
                        again = watcher != nil
                    }
                    message = nil
                    if incoming.state == .invalid {
                        message = incoming.error ?? "Invalid board."
                        if board?.state != .ready || (incoming.path != nil && incoming.path != board?.path) {
                            board = nil
                            lastRead = nil
                        }
                    } else {
                        board = incoming
                        lastRead = incoming.state == .ready ? Date() : nil
                    }
                    if watcher == nil { message = [message, "Automatic refresh unavailable."].compactMap { $0 }.joined(separator: " ") }
                } catch {
                    guard generation == token else { return }
                    message = error.localizedDescription
                }
            } while again
            pending = nil
        }
    }
}

struct CrewBoardView: View {
    let space: CrewSpace
    @StateObject var model = CrewBoardModel()
    @Environment(\.dismiss) private var dismiss
    @State private var terminals: [CoreTerminal] = []
    @State private var terminalError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Crew Board").font(.title2.bold())
                    Text(space.label).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let message = model.message {
                        Text(message).foregroundStyle(.orange)
                        if let date = model.lastRead { Text("Last valid read: \(date.formatted(date: .abbreviated, time: .standard))") }
                    }
                    if let board = model.board {
                        if let path = board.path { Text(path).font(.caption).foregroundStyle(.secondary) }
                        switch board.state {
                        case .ready:
                            if let content = board.content {
                                Text("Updated by \(board.writer ?? "") · \(content.updatedAt)").font(.caption)
                                ForEach(content.sessions, id: \.role) { role in
                                    Divider()
                                    Text(role.role).font(.headline)
                                    Text("Declared state: \(role.state)").font(.caption)
                                    if let date = role.updatedAt { Text(date).font(.caption).foregroundStyle(.secondary) }
                                    Text(role.now)
                                    items("Next", role.next)
                                    if let note = role.note { Text(note).foregroundStyle(.secondary) }
                                }
                                Divider()
                                Text("Pending decisions").font(.headline)
                                let owner = content.owner
                                if owner.urgent.isEmpty && owner.beforeMain.isEmpty && owner.optional.isEmpty { Text("No pending decisions.") }
                                items("Urgent", owner.urgent)
                                items("Before main", owner.beforeMain)
                                items("Optional", owner.optional)
                                if !content.recent.isEmpty {
                                    Divider()
                                    Text("Recent activity").font(.headline)
                                    ForEach(Array(content.recent.enumerated()), id: \.offset) { _, entry in
                                        Text("\(entry.at) · \(entry.text)")
                                    }
                                }
                            }
                        case .missing: Text("The crew board has not been created yet.")
                        case .noManifest: Text("This Space has no crew manifest.")
                        case .wiki: Text("This crew uses a wiki board. Open its wiki to view tasks.")
                        case .invalid: EmptyView()
                        }
                    } else if model.message == nil { ProgressView() }
                    if model.crew != nil {
                        Divider()
                        Text("Core terminals").font(.headline)
                        if let terminalError { Text(terminalError).foregroundStyle(.secondary) }
                        else if terminals.isEmpty { Text("No live crew terminals.") }
                        ForEach(terminals, id: \.address) { terminal in
                            Text("\(terminal.labels["crew.tab"] ?? terminal.address) · \(terminal.address) · \(terminal.state)")
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
        }.padding().frame(minWidth: 570, idealWidth: 650, minHeight: 430, idealHeight: 540)
        .onAppear {
            model.start {
                let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/herdr-crew")
                return try await space.backend.crew(.board, root: space.root, space: space.id, helper: helper)
            }
        }
        .onDisappear { model.stop() }
        .task(id: model.crew) {
            guard let crew = model.crew else { return }
            while !Task.isCancelled {
                do {
                    let records = try await BlockingWork.run {
                        try space.backend.connectedCrewSession().call("terminal.list", ["labels": ["herdr.space": crew]], as: CoreListResult.self).terminals
                    }
                    guard !Task.isCancelled else { return }
                    terminals = records.filter { !$0.address.contains("/") && $0.state == "live" && $0.labels["crew.tab"] != nil }
                    terminalError = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    terminals = []
                    terminalError = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    @ViewBuilder private func items(_ title: String, _ values: [String]) -> some View {
        if !values.isEmpty {
            Text(title).font(.subheadline.bold())
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in Text("• " + value) }
        }
    }
}
